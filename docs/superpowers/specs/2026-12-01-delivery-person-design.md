# Delivery person: own runs, enforced POD, duty tracking — design

Date: 2026-12-01. Repos: `occplsoftech/courier-service` (API), `occplsoftech/courier-web` (office), `courier-mobile-app`
(Android). Dev server: `https://courier.dev.occplsoftech.com`.

## Intent

Delivery people ("delivery boys") get their own login in the mobile app. They see only the work assigned to them,
deliver it with a proof of delivery (POD) that carries date, time and GPS, and while on duty their location is visible
to their branch manager on a live map with today's route and 30 days of history.

Why: managers today cannot see where their delivery staff are or prove where a delivery happened; deliveries can be
closed without a POD.

## Goals

1. A delivery person signs in with their own account and lands on a home screen made for them.
2. They see only the DRS runs assigned to them (and, read-only, THCs on which they are the driver).
3. In the app they cannot mark a shipment delivered until its POD photo is uploaded.
4. Every POD photo carries date, time and GPS: burned onto the image and stored as fields.
5. Duty: **Start duty** on the home screen starts location tracking; **End duty** stops it. The home screen shows their
   current location while on duty.
6. A branch manager sees a live map of their own delivery people: current position, today's route, any of the last
   30 days.

## Non-goals

- Tracking outside duty. No location is collected or sent when off duty.
- Route optimisation, ETAs to customers, customer-facing live tracking.
- Changing how office staff deliver in courier-web (they keep today's behaviour, plus a recorded override).
- iOS. The app is Android-only.

## Anti-goals (would be a failure even if it works)

- A delivery person can skip the POD rule with an old app, a direct API call or a gallery photo.
- Tracking silently continues after End duty, or runs without the person knowing (no visible notification).
- A manager sees delivery people of other branches.
- A blank or frozen pin that looks like "standing still" when the phone has actually gone silent.

## Constraints

- courier-service: Java 21, Spring Boot 3, MySQL 8, Redis, Flyway migrations (current max V199; new ones number after
  whatever is latest when built). Permissions are strings in `DefaultRoleCatalog`; branch scoping already exists for DRS
  lists. No WebSocket/SSE today; `@Scheduled` jobs exist.
- courier-web: Angular; no map library today.
- App: Flutter 3.47.7, Android only; talks to courier-service through `/api/v1`. Uses `image_picker` today.
- Google Play: background location needs the "Allow all the time" permission, a prominent in-app disclosure, a
  foreground-service notification, and Play Console review (can take weeks). This is why tracking is Release 2.
- Customer and staff locations are personal data: keep only what's needed, delete on schedule.

## Approaches considered

| | How locations reach the map | Trade-off |
|---|---|---|
| **A (chosen)** | Phone batches positions about once a minute to a courier-service REST endpoint; MySQL table; nightly purge after 30 days; courier-web polls every 30 s; Leaflet + OpenStreetMap | Fits the existing stack, no new infrastructure. Map up to ~1 min behind. ~1M rows for 50 people × 10 h × 30 days, fine for MySQL |
| B | A plus server push (WebSocket/SSE) to the map | New server and nginx setup for little gain, since phones send once a minute |
| C | Separate tracking system (Traccar, Firebase) | Map/history ready-made, but another system to host, users and branch rights to keep in step, data outside the main DB |

Chosen: **A**, by the owner, 2026-12-01. Delivered in **two releases** (owner agreed): Release 2 waits on Play review,
Release 1 must not.

## What the owner decided

- Tracking is tied to **duty**, started with a button on the home screen; after starting, the home screen shows location.
- The **branch manager** sees a live map of their delivery people.
- The map shows **today's route**; history is kept **30 days**.
- The POD rule binds **delivery people in the app only**; **office staff can override** in courier-web.
- No GPS fix at POD time: **allow, flagged "location not available"**.
- **Mobile-number login is fixed in Release 1** so delivery people can sign in with their phone number however it was
  saved.

## Design

### Release 1: delivery person, own runs, enforced and stamped POD

**Role (courier-service).** New default role `DELIVERY_PERSON` ("Delivery Person") in `DefaultRoleCatalog`, narrower
than Delivery Operator: `SHIPMENT_READ`, `DELIVERY_READ`, `DELIVERY_DELIVER`, `DELIVERY_UPLOAD`, `TRACKING_CREATE`,
`DASHBOARD_READ` and the minimum reads the app needs (`COMPANY_READ`, `BRANCH_READ`, `MENU_READ`,
`MANIFEST_READ` for THC view). No booking, no assigning, no wallet. Users are created by the branch manager like other
branch staff. Existing users keep their roles.

**Mobile-number login (courier-service).** Today `AuthService` matches the typed mobile exactly against `users.mobile`.
Port the old repo's fix (`itshubhamrk-eng/courier-management-backend` commits `56ec69d`, `fdf4f9b`): compare digits
only (strip spaces, `+`, `-`; treat a leading `91`/`0` on a 12/11-digit number as the 10-digit number), and look in
`users.phone` as well as `users.mobile`, within the company. More than one active user matching the same number:
refuse with "This number belongs to more than one account; sign in with email" (no guessing). Email login unchanged.
The app sends what the person typed; no app change beyond the login hint text.

**My runs (courier-service).** `GET /api/v1/me/drs?date=` returns the DRS runs whose `DeliveryAssignment.deliveryUserId`
is the caller, with their shipments and statuses (same shape as `/shipment-movement/drs/detail`). `GET /api/v1/me/thc`
returns manifests dispatched with the caller as driver, read-only. A `DELIVERY_PERSON` calling the branch-wide DRS
endpoints gets only their own rows.

**POD rule (courier-service).** In `deliver`, when the caller has the `DELIVERY_PERSON` role, require a POD photo for
the shipment uploaded through the app capture path (see stamp below). Extends the existing
`requirePodForPartnerDelivery` check. Callers without that role keep today's rule.

**Office override (courier-service + courier-web).** Office staff can still deliver without POD; when they do, the
request carries `overrideReason` (`PHONE_BROKEN`, `UPLOAD_FAILED`, `OTHER` + note). Stored on the delivery record with
user and time, audited, and shown on the shipment as "Delivered without POD — office override by <name>, <time>".
courier-web's deliver form asks for the reason only when no POD is on file.

**POD stamp.**
- App: POD photo from the in-app camera only (`ImageSource.camera`; gallery removed for delivery people). At capture the
  app reads time and the best GPS fix available within ~15 s; burns a strip onto the image: date, time, lat/long,
  accuracy (or "Location not available"), tracking number.
- Upload (`POST /shipments/{id}/pod/verify`, multipart) gains fields `capturedAt`, `latitude`, `longitude`,
  `accuracyM`, `locationAvailable`. Stored on the POD asset (new columns on `ShipmentAsset` or a POD-capture table).
- Server compares `capturedAt` with its own clock; more than 5 minutes off (or in the future) sets
  `clockMismatch = true`. Not blocking; shown to managers.
- No fix: allowed, stored `locationAvailable = false`, shown as "Location not available" on the shipment and the photo.

**App home for delivery people.** When the signed-in user has `DELIVERY_PERSON`: home shows today's runs (from
`/me/drs`) and THCs, each run opening the existing DRS run view limited to their shipments; Deliver goes through POD
capture then deliver; "Could not deliver" stays available. Other roles' homes are unchanged.

### Release 2: duty, tracking, live map

**Duty (courier-service).** `POST /api/v1/me/duty/start`, `POST /api/v1/me/duty/end`, `GET /api/v1/me/duty`.
Table `duty_sessions (id, company_id, user_id, branch_id, started_at, ended_at, end_reason)`. One open session per user;
starting while open returns the open one. Sessions open more than 16 h are closed by a scheduled job
(`end_reason = AUTO`). Kept indefinitely (attendance).

**Positions (courier-service).** `POST /api/v1/me/locations` with a batch
`[{at, latitude, longitude, accuracyM, speed, battery}]` (max ~100 per call), accepted only during an open duty
session; points outside the session window are dropped. Table
`location_points (id, company_id, user_id, duty_session_id, recorded_at, lat, lng, accuracy_m, speed, battery, received_at)`,
indexed `(company_id, user_id, recorded_at)`. Nightly `@Scheduled` job deletes points with `recorded_at` older than
30 days.

**Map reads (courier-service).**
- `GET /api/v1/delivery-staff/live?branchId=` → each user with the role in scope: on duty or not, duty start, last
  point, last-seen time, current DRS number, delivered/pending counts today.
- `GET /api/v1/delivery-staff/{userId}/route?date=` → points of that day (≤ 30 days back), duty sessions, and POD
  capture points with tracking numbers.
- Branch manager: own branch only (same scoping as DRS lists). Company admin: all branches, `branchId` filter.
  New permission `DELIVERY_TRACKING_READ` on Branch Manager and Company Admin.

**App (Release 2).** Home shows **Start duty** / **End duty** and, on duty, a small map or coordinates of the current
location. Start duty: prominent disclosure screen → location permission "Allow all the time" → refuse = duty not
started (explain why). On duty: Android foreground service with a permanent notification "On duty — sharing location";
position about every 60 s while moving (less when still), queued on the phone when offline and sent when back. End
duty stops the service. Runs can be opened only while on duty.

**courier-web map page.** New page under delivery for managers: Leaflet + OpenStreetMap. Left: list of their delivery
people (on duty / off duty, duty start, last seen). Map: a pin per on-duty person at last position, refreshed every
30 s; pin grey with "last seen hh:mm" after 5 min of silence; tap → name, call, DRS, counts, duty start; today's route
line behind each pin with delivery markers at POD points. Date picker for one person's route on any of the last 30 days.

## Calls made in writing this (not decided by the owner; check)

- New `DELIVERY_PERSON` role rather than reusing Delivery Operator, which also receives manifests and dispatches.
- THCs where the person is the driver are shown read-only alongside DRS runs ("assigned DRS or manifest").
- Clock check: more than 5 min between phone and server flags the POD, does not block it.
- Duty sessions left open more than 16 h are closed automatically.
- In Release 2, runs open only while on duty, so every delivery is tracked. A person who refuses location cannot deliver
  in the app; the office can still deliver with an override.
- DRS partner pickers list `DELIVERY_PERSON` users of the branch.
- Mobile login: a number shared by several active accounts is refused (sign in with email) rather than picking one.

## Left to the builder

- Exact UI layout of the app home and web map page, within the behaviour above.
- Batch size, sampling distance/interval tuning, and battery handling of the location service.
- Whether POD capture fields live on `ShipmentAsset` or a new table.
- Flutter packages (e.g. `geolocator`, a foreground-service package, `camera` or `image_picker` camera-only), Angular
  Leaflet wrapper. OpenStreetMap tile usage policy: use a tile provider with a free tier if traffic grows.
- Play Console declaration text and the in-app disclosure wording (Release 2).
- Tests at each layer; migrations numbered after the latest at build time.
