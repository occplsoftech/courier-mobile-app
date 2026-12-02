# Delivery Person — Release 2 (duty, tracking, live map) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Delivery people start and end duty in the app. While on duty the phone sends its location about once a
minute, and branch managers see a live map of their delivery people, today's route, and any day of the last 30.

**Architecture:**
- **courier-service:** a `duty_sessions` table and `/me/duty` endpoints. `location_points` takes batched
  `/me/locations` posts. Two scheduled jobs auto-close stale duty and purge points older than 30 days. Map reads at
  `/delivery-staff/live` and `/delivery-staff/{userId}/route`, behind a new `DELIVERY_TRACKING_READ` permission.
- **App:** a Start/End duty card on the delivery-person home. On duty, a geolocator position stream runs as an Android
  foreground service with a permanent notification, positions are queued on the phone, and they are flushed to the
  server.
- **courier-web:** a Leaflet + OpenStreetMap page.

**Tech Stack:** Java 21 / Spring Boot 3 / Flyway / MySQL 8; Flutter 3.47.7 + Riverpod + `geolocator` (already present)
+ `shared_preferences` (new); Angular + Vitest + `leaflet` (new).

**Spec:** `docs/superpowers/specs/2026-12-01-delivery-person-design.md`, section "Release 2", plus "What the owner
decided".

## Global Constraints

- Branch `feat/delivery-person-r2` in each repo, from `main`.
- Migrations start at **V211**. V210 is taken by the unmerged proof-photos branch, so don't use it.
- Tracking only during an open duty session. No location is collected or sent off duty. End duty stops the service at
  once.
- Location permission: **"While using the app" plus a foreground service of type `location`** with a permanent
  notification. Do not request `ACCESS_BACKGROUND_LOCATION`. If permission is refused, duty doesn't start and the app
  explains why.
- Notification text, exactly: title `On duty`, body `Sharing your location with your branch`.
- Sampling: about every **60 s** while moving, at most one point per 25 m. Batch up to **100** points per POST. Queue
  offline on the phone, keeping at most 2000 points and dropping the oldest first.
- History is kept **30 days** (nightly purge). Duty sessions are kept indefinitely, as attendance.
- A duty session open more than **16 h** is closed by a job with `end_reason = AUTO`.
- On the map, a pin turns grey with `last seen hh:mm` after **5 min** without a point. The map refreshes every **30 s**.
- A branch manager sees only their own branch. A company admin sees all branches, with a `branchId` filter.
- Release 2 rule: a delivery person can open a run or the POD page only while on duty.
- Commit messages end with a blank line then `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- No Docker on this Mac: service unit tests only, and migrations are checked by reading.

## Review Focus

1. **The phone is offline for an hour and then comes back:** queued points from the session are accepted, and points
   from before duty start or after duty end are dropped (Task 2 test `pointsOutsideSessionDropped`).
2. **The app is killed while on duty, or the phone restarts:** on reopen, the home screen reads `GET /me/duty`, shows
   "On duty" and restarts the service. It must not show "Off duty" while the server still has the session open (Task 4
   test `reopenWhileOnDutyRestartsTracking`).
3. **Start duty is tapped twice, or a second phone starts duty:** it returns the same open session and never creates two
   (Task 1 test `startWhileOpenReturnsSame`).
4. **A manager asks for another branch's person or route:** the answer is 404 for a branch manager. A company admin is
   allowed (Task 3 tests `branchManagerOtherBranch404`, `companyAdminAnyBranch`).
5. **A delivery person with location services switched off taps Start duty:** duty doesn't start, and the message says
   to turn location on (Task 4 test `locationOffBlocksDuty`).

---

## Task 1: courier-service — duty sessions

**Files:**
- Create: `src/main/resources/db/migration/V211__duty_sessions.sql`. Table `duty_sessions`: `id BINARY(16) PK`,
  `company_id`, `user_id`, `branch_id` (BINARY(16)), `started_at DATETIME(6) NOT NULL`, `ended_at DATETIME(6) NULL`,
  `end_reason VARCHAR(10) NULL` (`USER` | `AUTO`), plus the usual audit columns as other tables have them. Index
  `(company_id, user_id, started_at)`.
- Create: a `modules/tracking` package (follow an existing module's api/application/domain layout): `DutySession`,
  `DutySessionRepository`, `DutyService`, `DutyServiceImpl`, `MyDutyController`, `DutyAutoCloseJob`.
- Test: `src/test/java/com/courier/modules/tracking/application/DutyServiceImplTest.java`.

**Interfaces:**
- Produces: `POST /api/v1/me/duty/start`, `POST /api/v1/me/duty/end` and `GET /api/v1/me/duty`.
  - Each returns `DutyResponse {id, startedAt, endedAt, endReason, branchId}`.
  - `GET` returns `data: null` when there is no open session.
  - Callable only by `DELIVERY_PERSON`; other roles get 403.
- Produces: `Optional<DutySession> DutyService.openSession(UUID companyId, UUID userId)` and
  `List<DutySession> DutyService.sessionsOn(UUID companyId, UUID userId, LocalDate dayIst)`. Tasks 2 and 3 use them.
- Rules:
  - `start` while a session is open returns that session, with no new row.
  - `end` with no open session returns 200 with `data: null`.
  - `DutyAutoCloseJob`:
    - Runs every 10 min (follow `FollowUpSweepJob` for the multi-company pattern).
    - Closes sessions with `started_at` more than 16 h ago, setting `ended_at = started_at + 16h` and `AUTO`.

- [ ] **Step 1: Write failing tests**
  - `startCreatesSession`
  - `startWhileOpenReturnsSame`
  - `endClosesWithUser`
  - `endWithoutOpenIsNull`
  - `getReturnsNullOffDuty`
  - `nonDeliveryPersonForbidden`
  - `autoCloseAfter16h` (with an injectable `Clock`)
  - `autoCloseLeavesYoungSessions`
- [ ] **Step 2:** `mvn -q test -Dtest=DutyServiceImplTest`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `mvn -q test`. Expected: 0 failures.
- [ ] **Step 5:** Commit `feat(tracking): duty sessions with auto-close after 16 h`.

## Task 2: courier-service — location ingest and 30-day purge

**Files:**
- Create: `V212__location_points.sql`. Table `location_points`: `id BINARY(16) PK`, `company_id`, `user_id`,
  `duty_session_id` (BINARY(16)), `recorded_at DATETIME(6)`, `lat DECIMAL(9,6)`, `lng DECIMAL(9,6)`, `accuracy_m INT
  NULL`, `speed DECIMAL(6,2) NULL`, `battery INT NULL`, `received_at DATETIME(6)`. Index
  `(company_id, user_id, recorded_at)`. No soft-delete or version columns, because this is append-only telemetry; say
  so in a comment.
- Create in `modules/tracking`: `LocationPoint`, `LocationPointRepository`, `LocationService`,
  `MyLocationsController` (or add to `MyDutyController`), `LocationPurgeJob`.
- Test: `LocationServiceImplTest`.

**Interfaces:**
- Consumes: `DutyService.openSession` (Task 1).
- Produces: `POST /api/v1/me/locations`.
  - Body: `{points: [{at, latitude, longitude, accuracyM?, speed?, battery?}]}`, 1–100 points.
  - Returns `{accepted, dropped}`.
  - `DELIVERY_PERSON` only.
- Rules:
  - With no open session, the answer is 409 with the message `Not on duty`. The app clears its queue on this.
  - Points with `at` before the session start, or more than 2 min in the future, are dropped.
  - Points with lat outside ±90 or lng outside ±180 are dropped.
  - Points are stored with the open session's id.
  - More than 100 points gets a 400.
- Produces: `List<LocationPoint> LocationService.pointsOn(UUID companyId, UUID userId, LocalDate dayIst)`, oldest
  first, for Task 3.
- `LocationPurgeJob`:
  - Runs nightly at 02:30 Asia/Kolkata (cron with `zone`).
  - Deletes rows with `recorded_at < now - 30 days`, in batches of 10 000 to avoid long locks.

- [ ] **Step 1: Write failing tests**
  - `acceptsBatchDuringDuty`
  - `notOnDuty409`
  - `pointsOutsideSessionDropped`
  - `badCoordinatesDropped`
  - `over100Rejected`
  - `purgeDeletesOlderThan30Days`
  - `purgeKeepsRecent`
  - `nonDeliveryPersonForbidden`
- [ ] **Step 2:** Run the new tests. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `mvn -q test`. Expected: 0 failures.
- [ ] **Step 5:** Commit `feat(tracking): batched location ingest during duty, 30-day purge`.

## Task 3: courier-service — live and route reads, permission

**Files:**
- Modify: `DefaultPermissionCatalog` and `PermissionModule`. Add a `DELIVERY_TRACKING` module with `READ`, giving
  `DELIVERY_TRACKING_READ`.
- Modify: `DefaultRoleCatalog`. Grant `DELIVERY_TRACKING_READ` to BRANCH_MANAGER; COMPANY_ADMIN gets it through
  ALL_PERMISSION_CODES. Check how COMPANY_ADMIN's set is built.
- Create: `V213__delivery_tracking_permission.sql`. Insert the permission row and backfill grants to existing
  BRANCH_MANAGER and COMPANY_ADMIN roles (same pattern as V207 and V138).
- Create: `DeliveryStaffController` and `DeliveryStaffQueryService` in `modules/tracking`.
- Test: `DeliveryStaffQueryServiceTest`, plus the catalog test.

**Interfaces:**
- Consumes: Task 1 `sessionsOn` and `openSession`; Task 2 `pointsOn`. It also uses the existing DRS/assignment data for
  the current DRS number and today's delivered/pending counts, and the POD verification capture points
  (`capturedAt`, lat/lng from Release 1) for delivery markers.
- Produces: `GET /api/v1/delivery-staff/live?branchId=`, returning a list of `LiveStaffResponse`:
  - `userId`, `name`, `mobile`, `branchId`, `onDuty`, `dutyStartedAt`
  - `lastPoint{at, latitude, longitude, accuracyM}` or null
  - `lastSeenAt`, `currentDrsNumber`, `deliveredToday`, `pendingToday`
  - It lists every active user with the DELIVERY_PERSON role in scope.
- Produces: `GET /api/v1/delivery-staff/{userId}/route?date=YYYY-MM-DD`. Date defaults to today IST; up to 30 days
  back, otherwise 400. Returns `RouteResponse`:
  - `points[{at, latitude, longitude}]`
  - `dutySessions[{startedAt, endedAt, endReason}]`
  - `podPoints[{trackingNumber, capturedAt, latitude, longitude}]`
- Both need `DELIVERY_TRACKING_READ`.
- Scope:
  - A branch manager sees only their own branch. A `branchId` for another branch, or a userId in another branch,
    gets 404.
  - A company admin sees any branch, all branches when `branchId` is omitted.
  - Delivery people get 403.

- [ ] **Step 1: Write failing tests**
  - `liveListsDeliveryPeopleOfBranch`
  - `liveShowsLastPointAndCounts`
  - `branchManagerOtherBranch404`
  - `companyAdminAnyBranch`
  - `routeReturnsPointsSessionsAndPods`
  - `routeOlderThan30Days400`
  - `deliveryPersonForbidden`
  - `branchManagerHasTrackingRead` (catalog)
- [ ] **Step 2:** Run the new tests. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `mvn -q test`. Expected: 0 failures.
- [ ] **Step 5:** Commit `feat(tracking): live staff list and day route for branch managers`.

## Task 4: courier-mobile-app — duty, foreground tracking, offline queue, runs gated on duty

**Files:**
- Modify: `pubspec.yaml`. Add `shared_preferences`.
- Modify: `android/app/src/main/AndroidManifest.xml`.
  - Add the permissions `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_LOCATION` and `POST_NOTIFICATIONS`.
  - Add the geolocator foreground service declaration with `foregroundServiceType="location"`, as geolocator_android
    documents.
  - No background location.
- Create: `lib/features/duty/data/duty_repository.dart`.
  - `start()`, `end()`, `current()` return `Duty?` (`id`, `startedAt`).
  - `sendLocations(List<QueuedPoint>)` returns `({int accepted, int dropped})`.
- Create: `lib/features/duty/data/location_queue.dart`. Persistent queue on `shared_preferences`.
  - `add(QueuedPoint)`, `takeBatch(int max)`, `remove(n)`, `clear()`, `length`.
  - Capped at 2000, dropping the oldest first.
- Create: `lib/features/duty/application/duty_controller.dart`. Riverpod state `OffDuty | Starting | OnDuty(Duty, lastFix?) | DutyError(message)`.
  - Start:
    1. Show the disclosure screen.
    2. Check location services, then the while-in-use permission, then notifications (Android 13+).
    3. Call `POST /me/duty/start`.
    4. Start the position stream with `AndroidSettings(intervalDuration: 60 s, distanceFilter: 25,
       foregroundNotificationConfig: ForegroundNotificationConfig(notificationTitle: 'On duty',
       notificationText: 'Sharing your location with your branch', enableWakeLock: true))`.
  - Each position is queued. The queue is flushed every 60 s or at 20 points, and on start, resume and end.
  - A 409 `Not on duty` clears the queue and moves to `OffDuty`.
  - End: flush, call `POST /me/duty/end`, cancel the stream, clear.
  - On app start for a delivery person: `GET /me/duty`. If on duty, restart the stream.
- Create: `lib/features/duty/presentation/duty_card.dart` (on the delivery-person home, above the runs) and
  `duty_disclosure_page.dart`.
  - Off duty: a `Start duty` button.
  - On duty: `On duty since hh:mm`, the last fix as lat/lng with ±accuracy and its time (or `Waiting for location…`),
    queued count when more than 0, and an `End duty` button with a confirm dialog.
  - The disclosure screen explains that location is shared with the branch only while on duty, that a notification
    shows while it is on, and that End duty stops it. It has `Continue` and `Not now` buttons.
- Modify: `lib/router.dart` and `my_work_home.dart`. For a delivery person, opening `/drs/run` or `/pod` while off duty
  redirects home with a snackbar `Start duty to open your runs.`
- Test: `test/duty_test.dart`. Geolocator and the clock go behind providers, so there are no platform channels in
  tests.

**Interfaces:**
- Consumes: the Task 1 and Task 2 endpoints and JSON.

- [ ] **Step 1: Write failing tests**
  - `startDutyShowsDisclosureThenOnDuty`
  - `permissionDeniedDutyNotStarted`
  - `locationOffBlocksDuty`
  - `positionsQueuedAndFlushedInBatches`
  - `offlineKeepsQueueThenFlushes`
  - `queueCapDropsOldest`
  - `notOnDuty409ClearsQueue`
  - `endDutyFlushesThenEnds`
  - `reopenWhileOnDutyRestartsTracking`
  - `runBlockedOffDuty`
  - `branchManagerHomeUnchanged`
- [ ] **Step 2:** `flutter test test/duty_test.dart`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `flutter test && flutter analyze`, then `flutter build apk --debug --dart-define=API_BASE_URL=https://courier.dev.occplsoftech.com --dart-define=APP_ENV=dev`.
  Expected: all pass, and the APK builds.
- [ ] **Step 5:** Commit `feat(app): duty with foreground location sharing and offline queue`.

## Task 5: courier-web — live map page

**Files:**
- Modify: `package.json`. Add `leaflet` and `@types/leaflet`, and the Leaflet CSS in `angular.json` styles.
- Create: `src/app/features/delivery-tracking/` with a page component, a service and a model.
- Modify: `app.routes.ts` (route `delivery-tracking`, guarded by `DELIVERY_TRACKING_READ` the way other routes are
  permission-guarded) and the menu entry under delivery.

**Interfaces:**
- Consumes: the Task 3 endpoints and JSON.
- Behaviour:
  - Left panel: the branch's delivery people, sorted on duty first.
    - Each shows on/off duty, `since hh:mm`, last seen and today's counts.
    - A company admin gets a branch selector.
  - Map:
    - Tiles from `https://tile.openstreetmap.org/{z}/{x}/{y}.png`, with the OSM attribution.
    - One pin per on-duty person at their last point, refreshed every 30 s.
    - A pin is grey with `last seen hh:mm` when the last point is more than 5 min old.
    - Clicking a pin or list row shows name, a `tel:` link, current DRS, counts and duty start, and loads today's
      route: a polyline plus small markers at the POD points, labelled with tracking number and time.
  - A date picker for the selected person, limited to the last 30 days, loads that day's route.
  - Refresh stops when the page is left.
  - Errors show inline and never throw.

- [ ] **Step 1: Write failing specs**
  - `lists staff on duty first`
  - `grey pin after 5 min`
  - `selecting person loads route`
  - `date picker limited to 30 days`
  - `stops polling on destroy`
- [ ] **Step 2:** `npx ng test --watch=false`. Expected: the new specs FAIL. The 8 known failures on `main` are
  idle-timeout, platform-sso and error.interceptor.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `npx ng test --watch=false`, then `npx ng build`. Expected: no new failures, and the build is OK.
- [ ] **Step 5:** Commit `feat(delivery): live map of delivery people with day routes`.
