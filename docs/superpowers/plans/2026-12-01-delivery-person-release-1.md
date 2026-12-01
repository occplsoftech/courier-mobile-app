# Delivery Person — Release 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Delivery people sign in to the mobile app (email or mobile number), see only their own DRS runs and THCs, and can
close a delivery only after uploading a camera POD stamped with date, time and GPS; office staff can deliver without POD
only with a recorded override reason.

**Architecture:** courier-service gets a new `DELIVERY_PERSON` system role, digit-based mobile login, `/api/v1/me/*`
reads, POD capture fields on `pod_verifications`, and a role-based POD rule in `ShipmentServiceImpl.deliver`.
courier-web asks for an override reason when delivering without POD and shows overrides and capture data. The Flutter
app gets a delivery-person home and a camera-only, stamped POD capture.

**Tech Stack:** Java 21 / Spring Boot 3 / MySQL 8 / Flyway / JUnit 5 + Testcontainers (`mvn`); Angular + Vitest
(`ng test`); Flutter 3.47.7 + Riverpod + Dio, new packages `geolocator` and `image`.

**Spec:** `docs/superpowers/specs/2026-12-01-delivery-person-design.md` (this repo). Release 2 (duty, tracking, live map)
gets its own plan after this ships.

## Global Constraints

- Three repos, one branch each, named `feat/delivery-person-r1`:
  - courier-service and courier-web start from `main`.
  - courier-mobile-app starts from `claude/adapt-courier-service`, because the app's adaptation work is not merged yet.
- Flyway: new migrations number after the latest one when built (V205 today, so start at V206). Forward-only. Backfill
  existing companies the way `V5__role_management.sql` and `V138__tariff_zones.sql` do (`INSERT … SELECT … WHERE NOT EXISTS`).
- Role code `DELIVERY_PERSON`, name "Delivery Person". Its permissions, exactly: `COMPANY_READ`, `BRANCH_READ`,
  `MENU_READ`, `SHIPMENT_READ`, `MANIFEST_READ`, `DELIVERY_READ`, `DELIVERY_DELIVER`, `DELIVERY_UPLOAD`,
  `TRACKING_CREATE`, `DASHBOARD_READ`.
- Clock mismatch threshold: 5 minutes. GPS wait at POD capture: 15 s. Override reasons: `PHONE_BROKEN`,
  `UPLOAD_FAILED`, `OTHER` (note required for `OTHER`, max 255).
- Ambiguous mobile login message, exactly: `This number belongs to more than one account; sign in with email`.
- Override display text, exactly: `Delivered without POD — office override by <name>, <time>`.
- No location is collected outside POD capture in Release 1.
- Commit only after its task's tests pass. Commit messages end with
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **Delivery person calls the API directly with `overrideReason`** to skip the POD. Expected: refused. Only callers
   without `DELIVERY_PERSON` may override (Task 5 test `deliveryPersonCannotOverride`).
2. **POD uploaded from the gallery or an old app**, which sends no `capturedAt`. Expected: a delivery person's deliver
   is refused (Task 5 test `deliveryPersonPodWithoutCaptureIsRefused`).
3. **A rejected POD (`FAIL`) is the only one on file.** Expected: it does not count toward the POD rule (Task 5 test
   `failedPodDoesNotCount`).
4. **The phone has no GPS fix, or the person denied location.** Expected: upload goes through with
   `locationAvailable=false` and the stamp reads "Location not available" (Task 8 test
   `stampWithoutLocation` and Task 4 test `noLocationStored`).
5. **The same mobile number is saved as `+91 98765 43210` on one active user and `9876543210` on another.** Expected:
   login is refused with the ambiguous message, and no account is picked (Task 2 test `ambiguousMobileRefused`).

---

## courier-service (`/Users/softech/software/courier-service`)

### Task 1: `DELIVERY_PERSON` role

**Files:**
- Modify: `src/main/java/com/courier/modules/company/domain/DefaultRoleCatalog.java`. Add the constant, a
  `RoleDefinition` after `DELIVERY_OPERATOR` (`RoleType.OPERATIONS`, not default), and add it to `BRANCH_ROLE_CODES`.
- Modify: `src/main/java/com/courier/shared/security/Roles.java`. Add `DELIVERY_PERSON`.
- Create: `src/main/resources/db/migration/V206__delivery_person_role.sql`. Insert the role for every existing company
  that lacks it, plus its grants.
- Test: `src/test/java/com/courier/modules/company/domain/DefaultRoleCatalogTest.java` (create it, or extend it if it
  exists).

**Interfaces:**
- Produces: `DefaultRoleCatalog.DELIVERY_PERSON` and `Roles.DELIVERY_PERSON`, both equal to `"DELIVERY_PERSON"`.

- [ ] **Step 1: Write failing tests**

```java
@Test void deliveryPersonHasExactlyItsPermissions() {
    var d = DefaultRoleCatalog.definitions().stream().filter(r -> r.code().equals("DELIVERY_PERSON")).findFirst().orElseThrow();
    assertThat(d.name()).isEqualTo("Delivery Person");
    assertThat(d.permissions()).containsExactlyInAnyOrder("COMPANY_READ","BRANCH_READ","MENU_READ","SHIPMENT_READ",
        "MANIFEST_READ","DELIVERY_READ","DELIVERY_DELIVER","DELIVERY_UPLOAD","TRACKING_CREATE","DASHBOARD_READ");
}
@Test void branchManagerMayAssignDeliveryPerson() {
    assertThat(DefaultRoleCatalog.isBranchAssignable("DELIVERY_PERSON", true)).isTrue();
}
```

- [ ] **Step 2:** `mvn -q test -Dtest=DefaultRoleCatalogTest`. Expected: FAIL.
- [ ] **Step 3:** Implement the catalogue entry, the `Roles` constant and the V206 migration. The migration copies the
  V5 role-insert shape and the V138 grant shape, joining `permissions` on the ten codes above.
- [ ] **Step 4:** `mvn -q test -Dtest=DefaultRoleCatalogTest`, then `mvn -q verify`. Expected: PASS, and V206 applies on
  Testcontainers MySQL.
- [ ] **Step 5:** Commit: `feat(roles): add Delivery Person system role`.

### Task 2: Mobile-number login by digits, `mobile` or `phone`

**Files:**
- Modify: `src/main/java/com/courier/modules/auth/application/AuthService.java`, in `resolveLoginEmail` and `looksLikeMobile`.
- Modify: `src/main/java/com/courier/modules/auth/domain/UserRepository.java`.
- Test: `src/test/java/com/courier/modules/auth/application/AuthServiceTest.java`, plus a repository IT
  `src/test/java/com/courier/modules/auth/domain/UserRepositoryMobileIT.java`.

**Interfaces:**
- Produces: `static String AuthService.normaliseMobile(String typed)`. It returns 10 digits, or `null` when the input
  does not reduce to 10.
- Produces: `List<User> UserRepository.findActiveByMobileDigits(UUID companyId, String last10)`. This is a native query
  over `users`. It filters on `company_id`, `deleted = 0` and `status = 'ACTIVE'`, and matches when either
  `RIGHT(REGEXP_REPLACE(mobile,'[^0-9]',''),10)` or the same expression on `phone` equals `:last10`.

`normaliseMobile` rules:
1. Strip spaces, `+`, `-`, `(` and `)`.
2. 10 digits: return them as they are.
3. 12 digits starting with `91`, or 11 digits starting with `0`: return the last 10.
4. Anything else: `null`. The caller then falls back to today's exact `findFirstByMobileOrderByCreatedAtAsc`.

`looksLikeMobile` also accepts spaces, `-`, `(` and `)`.

- [ ] **Step 1: Write failing tests**
  - `normaliseMobile`:
    - `"+91 98765 43210"` → `"9876543210"`
    - `"09876543210"` → `"9876543210"`
    - `"98765-43210"` → `"9876543210"`
    - `"12345"` → `null`
  - In `AuthServiceTest`, with the repository mocked:
    - `loginByPhoneFieldResolvesEmail`: the user has the number only in `phone`, and login authenticates with that
      user's email.
    - `ambiguousMobileRefused`: two users are returned, and login throws with the exact ambiguous message. Nothing is
      authenticated.
    - `unmatchedMobileStaysGeneric`: no user is found, and the result is today's `INVALID_CREDENTIALS`.
  - IT: save users with `mobile="+91 98765 43210"` and `phone="098765 43211"` in company A, plus a matching user in
    company B. Assert `findActiveByMobileDigits(A, "9876543210")` returns one user, and `"9876543211"` returns one.
- [ ] **Step 2:** `mvn -q test -Dtest='AuthServiceTest,UserRepositoryMobileIT'`. Expected: FAIL.
- [ ] **Step 3:** Implement. Several matches throw the existing exception type that `GlobalExceptionHandler` turns into
  a 4xx with the message shown to the user (`BusinessRuleException`), using the exact message. Count a failed login
  attempt the way the wrong-password path does.
- [ ] **Step 4:** Re-run the tests. Expected: PASS. Run the whole `AuthServiceTest` too: all 35+ tests pass.
- [ ] **Step 5:** Commit: `feat(auth): match mobile login by digits across mobile and phone`.

### Task 3: `/api/v1/me/drs`, `/api/v1/me/thc` and own-only DRS reads

**Files:**
- Create: `src/main/java/com/courier/modules/shipment/api/MyWorkController.java`.
- Modify: `src/main/java/com/courier/modules/shipment/application/ShipmentServiceImpl.java`, in `listDrs` (≈line 2946)
  and `getDrsDetail` (≈line 2992).
- Modify: the manifest repository and service. Add a finder by `driverUserId` and status.
- Test: `src/test/java/com/courier/modules/shipment/api/MyWorkControllerTest.java`, plus cases in `ShipmentServiceImplTest`.

**Interfaces:**
- Produces:
  - `GET /api/v1/me/drs?date=YYYY-MM-DD`. The date defaults to today in Asia/Kolkata. It returns
    `List<DrsSummaryResponse>` with `deliveryUserId == caller`.
  - `GET /api/v1/me/thc`. It returns the manifests where `driverUserId == caller` and status is `DISPATCHED`, in the
    same item shape as `GET /api/v1/manifests`.
  - Both need `DELIVERY_READ`. `/me/thc` also needs `MANIFEST_READ`.
- Rule: when the caller has `DELIVERY_PERSON`, `listDrs` ignores the branch argument and keeps only the caller's own
  runs. `getDrsDetail` for another user's run throws `ResourceNotFoundException`. It must be a 404, not a 403, so a
  delivery person can't tell whether someone else's run exists.

- [ ] **Step 1: Write failing tests**
  - `meDrsReturnsOnlyCallersRuns`: two users' runs on the same date, and only the caller's come back.
  - `meDrsDefaultsToTodayIndia`.
  - `deliveryPersonListDrsSeesOnlyOwn`.
  - `deliveryPersonOtherRunDetailIs404`.
  - `branchManagerListDrsUnchanged`.
  - `meThcReturnsDispatchedWhereDriver`: a `CREATED` manifest and someone else's manifest are both excluded.
- [ ] **Step 2:** `mvn -q test -Dtest='MyWorkControllerTest,ShipmentServiceImplTest'`. Expected: FAIL.
- [ ] **Step 3:** Implement `/me/drs` on top of `listDrs(date, date, null)` plus the caller filter.
- [ ] **Step 4:** Re-run the tests. Expected: PASS.
- [ ] **Step 5:** Commit: `feat(delivery): own runs and THCs for delivery people`.

### Task 4: POD capture fields and clock check

**Files:**
- Create: `src/main/resources/db/migration/V207__pod_capture_fields.sql`. It adds these columns to `pod_verifications`:
  `captured_at DATETIME(6) NULL`, `latitude DECIMAL(9,6) NULL`, `longitude DECIMAL(9,6) NULL`, `accuracy_m INT NULL`,
  `location_available BOOLEAN NULL` and `clock_mismatch BOOLEAN NOT NULL DEFAULT FALSE`.
- Modify: `modules/pod/domain/PodVerification.java`, `modules/pod/api/PodVerificationController.java` (the `verify`
  params), `PodVerificationService.VerifyPodCommand`, `PodVerificationServiceImpl`, and `PodVerificationResponse` plus
  its mapper.
- Test: `src/test/java/com/courier/modules/pod/application/PodVerificationServiceImplTest.java`, adding to it or
  creating it.

**Interfaces:**
- Produces: the multipart `verify` endpoint accepts these optional fields:
  - `capturedAt` (ISO instant)
  - `latitude`, `longitude` (decimal)
  - `accuracyM` (int)
  - `locationAvailable` (boolean)
- Produces: `PodVerificationResponse` gains `capturedAt`, `latitude`, `longitude`, `accuracyM`, `locationAvailable`
  and `clockMismatch`.
- Produces: `boolean PodVerification.isAppCaptured()`, true when `capturedAt != null`.
- Rule: `clockMismatch = |serverNow - capturedAt| > 5 min`. It never blocks the upload. If `locationAvailable` is false,
  the latitude, longitude and accuracy are stored as null.

- [ ] **Step 1: Write failing tests**
  - `captureFieldsStored`.
  - `clockMismatchWhenSixMinutesOff`, checking both past and future.
  - `noClockMismatchWithinFiveMinutes`.
  - `noLocationStored`: `locationAvailable=false`, and the coordinates are null even when sent.
  - `legacyUploadWithoutFields`: `capturedAt` is null, `clockMismatch` is false, and `isAppCaptured()` is false.
- [ ] **Step 2:** `mvn -q test -Dtest=PodVerificationServiceImplTest`. Expected: FAIL.
- [ ] **Step 3:** Implement. Use an injectable `Clock`, if the service already has one, for the mismatch test.
- [ ] **Step 4:** Re-run the tests. Expected: PASS.
- [ ] **Step 5:** Commit: `feat(pod): store capture time, location and clock check`.

### Task 5: POD rule for delivery people and the office override

**Files:**
- Create: `src/main/resources/db/migration/V208__delivery_pod_override.sql`. It adds these columns to
  `delivery_assignments`: `pod_override_reason VARCHAR(20) NULL`, `pod_override_note VARCHAR(255) NULL`,
  `pod_override_by BINARY(16) NULL` and `pod_override_at DATETIME(6) NULL`.
- Create: `modules/shipment/domain/PodOverrideReason.java`, an enum with `PHONE_BROKEN`, `UPLOAD_FAILED` and `OTHER`.
- Modify: `DeliveryAssignment.java`. Add the fields and `recordPodOverride(reason, note, userId, at)`.
- Modify: `DeliverRequest.java` and `ShipmentService.DeliverCommand`. Add `overrideReason` and `overrideNote`, and keep
  the existing short constructor.
- Modify: `ShipmentMovementController.deliver`.
- Modify: `ShipmentServiceImpl`. Replace the call at ≈line 2499 with `requirePod(shipment, companyId, command,
  assignment)`, which keeps the existing partner check inside it.
- Modify: `ShipmentResponse` and its mapper. Add `podOverride { reason, note, byUserId, byName, at }`, or null.
- Test: add to `src/test/java/com/courier/modules/shipment/application/ShipmentServiceImplTest.java`.

**Interfaces:**
- Consumes: `Roles.DELIVERY_PERSON` (Task 1) and `PodVerification.isAppCaptured()` (Task 4).
- Rules in `requirePod`:
  1. **The caller has `DELIVERY_PERSON`:**
     - If `overrideReason` is not null, throw `BusinessRuleException("Only office staff can deliver without POD.")`.
     - Otherwise, require the shipment's latest `PodVerification` to be `isAppCaptured()` with status not `FAIL`. If it
       isn't, throw `BusinessRuleException("Upload the POD photo from the app before marking %s delivered.")`, with the
       shipment number filled in.
  2. **The caller does not have `DELIVERY_PERSON`, the assignment's `deliveryUserId` user holds `DELIVERY_PERSON`, and
     no usable POD photo is on file** (usable means a POD `PHOTO` asset or a non-`FAIL` verification):
     - Require `overrideReason`, and require `overrideNote` when the reason is `OTHER`. Record both with the caller and
       the time. Write an audit entry the way other movement audits do.
  3. **Everything else:** today's behaviour, unchanged, including the Pickup-Delivery Partner rule.

- [ ] **Step 1: Write failing tests**
  - `deliveryPersonWithAppPodDelivers`.
  - `deliveryPersonWithoutPodIsRefused`.
  - `deliveryPersonPodWithoutCaptureIsRefused`: legacy upload.
  - `failedPodDoesNotCount`.
  - `deliveryPersonCannotOverride`.
  - `officeDeliversDeliveryPersonShipmentWithOverride`: the override is stored, with the caller's id.
  - `officeWithoutOverrideIsRefused`: the message names `overrideReason`.
  - `otherOverrideNeedsNote`.
  - `officeWithPodNeedsNoOverride`.
  - `operatorAssignedShipmentUnchanged`: the delivery user is not a delivery person, so no override is needed. This is
    today's behaviour.
- [ ] **Step 2:** `mvn -q test -Dtest=ShipmentServiceImplTest`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `mvn -q test`, the full suite. Expected: PASS.
- [ ] **Step 5:** Commit: `feat(delivery): enforce app POD for delivery people, record office overrides`.

---

## courier-web (`/Users/softech/software/courier-web`)

### Task 6: Override reason on deliver, override and capture shown

**Files:**
- Modify: `src/app/features/shipment-movement/delivery.ts`. Today it requires a photo at line 645.
- Modify: `src/app/features/shipment-movement/delivery-updation.ts`. Its deliver call is at line 486.
- Modify: `src/app/features/shipment-movement/shipment-movement.service.ts`. Add `overrideReason` and `overrideNote` to
  the deliver body.
- Modify: `src/app/core/models/shipment.model.ts`. Add `podOverride`, and the new `PodVerificationResponse` fields.
- Modify: the shipment detail component that shows delivery and POD. Find it under `src/app/features/shipment`.
- Test: the `*.spec.ts` next to each modified component and service.

**Interfaces:**
- Consumes: the `POST /shipment-movement/deliver` body fields `overrideReason` (`PHONE_BROKEN` | `UPLOAD_FAILED` |
  `OTHER`) and `overrideNote`, the response's `podOverride`, and the POD response fields `capturedAt`, `latitude`,
  `longitude`, `accuracyM`, `locationAvailable` and `clockMismatch` (Tasks 4 and 5).
- Behaviour:
  - When there is no photo and no usable verification, the deliver form shows a "Deliver without POD" option with a
    reason select and a note. The note is required for Other, max 255.
  - With a photo, the form is unchanged.
  - Shipment detail shows the exact override text from Global Constraints.
  - The POD card shows the capture time, plus either a map link (`https://www.openstreetmap.org/?mlat=…&mlon=…`) and the
    accuracy, or "Location not available".
  - A "Phone clock was off" chip appears when `clockMismatch` is true.

- [ ] **Step 1: Write failing specs**
  - `delivers without photo only with a reason`: the body carries `overrideReason`.
  - `Other needs a note`.
  - `photo path unchanged`: no override fields are sent.
  - `shows override line`.
  - `shows Location not available`.
  - `shows clock chip`.
- [ ] **Step 2:** `npx ng test --watch=false`. Expected: the new specs FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `npx ng test --watch=false && npx ng build`. Expected: PASS, and the build succeeds.
- [ ] **Step 5:** Commit: `feat(delivery): office POD override and capture details`.

---

## courier-mobile-app (`/Users/softech/software/courier-mobile-app`)

### Task 7: Delivery-person home with own runs and THCs

**Files:**
- Modify: `lib/features/auth/data/session.dart`. Add `bool get isDeliveryPerson => roles.contains('DELIVERY_PERSON');`.
- Create: `lib/features/drs/data/my_work_repository.dart`.
- Create: `lib/features/drs/presentation/my_work_home.dart`.
- Modify: `lib/features/dashboard/presentation/dashboard_page.dart`. A delivery person gets `MyWorkHome`.
- Modify: `lib/router.dart`, in `_allowed`.
- Modify: `lib/features/shell/…`. A delivery person's shell shows Home only.
- Modify: `lib/features/auth/presentation/login_page.dart`. Hint text: `Email or mobile number`.
- Test: `test/delivery_person_test.dart`.

**Interfaces:**
- Consumes: `GET /api/v1/me/drs?date=` and `GET /api/v1/me/thc` (Task 3).
- Produces:
  - `final myWorkRepositoryProvider`.
  - `MyWorkRepository.runs(DateTime date) → Future<List<DrsRun>>`, reusing `DrsRun.fromJson`.
  - `MyWorkRepository.thcs() → Future<List<MyThc>>`, where `MyThc` has `id`, `manifestNumber`, `fromBranch`,
    `toBranch`, `vehicleNumber?` and `dispatchedAt?`.
- Behaviour:
  - Home shows "Today's runs" as cards (DRS number, counts). Tapping a card opens the existing
    `/drs/run?user=&branch=&date=`.
  - "My THCs" is a read-only list.
  - An empty day shows "No runs assigned today".
  - Pull to refresh.
  - A delivery person is redirected to `/home` from every route except `/home`, `/drs/run`, `/pod`, `/shipments/:id`
    and the failed-delivery flow.

- [ ] **Step 1: Write failing widget tests**, using `pumpSignedInApp` with `roles: ['DELIVERY_PERSON']` and the Global
  Constraints permissions:
  - `home lists own runs and opens run`.
  - `THCs read-only`: no tap target.
  - `no runs message`.
  - `booking route redirects home`.
  - `branch manager home unchanged`.
- [ ] **Step 2:** `flutter test test/delivery_person_test.dart`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `flutter test && flutter analyze`. Expected: all tests pass, with no analyzer issues.
- [ ] **Step 5:** Commit: `feat(app): delivery person home with own runs and THCs`.

### Task 8: Camera-only POD with burned-in stamp and capture fields

**Files:**
- Modify: `pubspec.yaml`. Add `geolocator` and `image`, the latest stable versions that resolve with Flutter 3.47.7.
- Modify: `android/app/src/main/AndroidManifest.xml`. Add `ACCESS_FINE_LOCATION` and `ACCESS_COARSE_LOCATION`, with no
  background permission.
- Create: `lib/features/pod/data/pod_capture.dart`.
- Modify: `lib/features/pod/presentation/pod_page.dart`. Gallery button at line 381; capture at line 373.
- Modify: `lib/features/pod/data/pod_repository.dart`, in `upload`.
- Test: `test/pod_capture_test.dart`, plus additions to `test/pod_test.dart`.

**Interfaces:**
- Produces:
  - `class PodFix { double lat, lng; int accuracyM; }`.
  - `class PodCapture { DateTime capturedAt; PodFix? fix; }`.
  - `List<String> podStampLines(PodCapture c, String trackingNumber)`. The lines are:
    1. `dd MMM yyyy, HH:mm:ss` in device local time.
    2. Either `lat, lng (6 dp) ±N m` or `Location not available`.
    3. The tracking number.
  - `Uint8List burnStamp(Uint8List jpeg, List<String> lines)`. It returns a JPEG with a dark strip of white text added
    under the photo, using `package:image`'s bitmap font.
  - `Future<PodFix?> bestFix({Duration limit = const Duration(seconds: 15)})`. It returns null when permission is denied,
    the service is off, or the limit passes.
  - `PodRepository.upload(..., PodCapture? capture)`. It sends `capturedAt` (UTC ISO), `latitude`, `longitude`,
    `accuracyM` and `locationAvailable`.
- Behaviour:
  - Start `bestFix` when the POD page opens, so the fix is usually ready by the time the photo is taken.
  - A delivery person sees only the camera button.
  - Other roles keep the gallery, and gallery uploads send no capture fields.
  - A server POD-rule refusal shows its message.

- [ ] **Step 1: Write failing tests**
  - `stampLines`: fixed time and fix give the exact three lines.
  - `stampWithoutLocation`: the second line reads `Location not available`.
  - `burnStampAddsStrip`: the output decodes, the width is equal, and the height is greater.
  - In `pod_test.dart`, upload sends the capture fields as multipart fields.
  - In `pod_test.dart`, a delivery person sees no Gallery button.
  - In `pod_test.dart`, a server 400 on deliver shows its message.
- [ ] **Step 2:** `flutter test test/pod_capture_test.dart test/pod_test.dart`. Expected: FAIL.
- [ ] **Step 3:** Implement. Use the existing permission UX: ask for location once, and on refusal carry on without a
  fix.
- [ ] **Step 4:** `flutter test && flutter analyze`. Expected: all tests pass, with no analyzer issues.
- [ ] **Step 5:** Commit: `feat(app): camera-only stamped POD with time and location`.

### Task 9: End-to-end check on the dev server

Do this after Tasks 1–6 are merged to `main`. That deploys them to `https://courier.dev.occplsoftech.com`.

- [ ] **Step 1:** In courier-web, as Branch Manager, create a test user with the Delivery Person role and the mobile
  number `+91 9XXXXXXXXX`. Build a DRS for that user with 2 shipments. Expected: the user appears in the DRS partner picker. The web
  and app pickers list `/users` with no role filter today, so no change is planned; if the user is missing, fix the
  filter there.
- [ ] **Step 2:** Run the app on `emulator-5554`:
  `flutter run -d emulator-5554 --dart-define=API_BASE_URL=https://courier.dev.occplsoftech.com --dart-define=APP_ENV=dev`.
  Sign in by typing the number as `9XXXXXXXXX`. Expected: Home shows the run.
- [ ] **Step 3:** Shipment 1: take a camera POD. Use emulator extended controls to set the location. Then deliver.
  Expected: the shipment is delivered, and the web POD card shows the time, location and stamped photo.
- [ ] **Step 4:** Shipment 2: call the deliver endpoint without a POD, using the delivery person's token. Expected: 400
  with the POD message. Then deliver it in courier-web with the reason `PHONE_BROKEN`. Expected: the override line shows.
- [ ] **Step 5:** Record the results in `docs/API_GAPS.md`. Mark the mobile-login gap resolved.
