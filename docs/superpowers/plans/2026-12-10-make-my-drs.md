# Make my DRS Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A delivery boy (Delivery Person or Delivery Operator) scans or types shipment numbers in the app and puts them on a new DRS in his own name; the server checks and enforces every rule.

**Architecture:** Server: a pure rule function decides if one shipment can be taken; `SelfDrsService` uses it for a per-number check and for the take call, then hands the ok ids to a new caller-only entry on `ShipmentService` that reuses the existing private `startDrs` path. Two endpoints on `MyWorkController`. App: repository calls on `MyWorkRepository`, a new `MakeMyDrsPage` reached from My Work.

**Tech Stack:** Spring Boot / Java 21 / JUnit 5 + Mockito (courier-service); Flutter + Riverpod + go_router + Dio (courier-mobile-app).

**Spec:** `docs/superpowers/specs/2026-12-10-make-my-drs-design.md` (this repo).

**Where:**
- Server: worktree `/Users/softech/software/courier-service-mydrs`, branch `feat/make-my-drs` (from origin/main 1437b954). Build: `mvn -o test`.
- App: worktree `/Users/softech/software/courier-mobile-app-rider`, branch `feat/operator-is-delivery-boy` (has the uncommitted Operator = delivery boy change; commit that first as its own commit). Tools: `~/development/flutter/bin/flutter analyze --no-pub`, `flutter test --no-pub --timeout 60s`, `dart format lib test`.

## Global Constraints

- Rider roles: `DELIVERY_PERSON`, `DELIVERY_OPERATOR`. Nobody else may call the new endpoints (403).
- Assignee is always the caller; no request field names a delivery user.
- Takeable = at caller's branch (user `branchId`, else `hubId`) and either (a) `localAtBookingBranch(s)` and `bookingBranchId == branch`, or (b) `status == IN_SCAN` and `deliveryBranchId == branch`. Not RTO.
- Caller must be on duty (open duty session).
- Each take call = one new DRS number. Max 100 shipment ids per call.
- UI copy: sentence case, no "please", no "successfully"; button labels "Make my DRS", "Add", "Take N on my DRS", "Confirm and go", "Back to scanning".
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Commit only on the feature branches; do not push or open PRs without the user's go-ahead.

## Review Focus

1. Number typed with spaces or lower case (" awb10231 ") — trim and upper-case before lookup; must match. (Task 2 test `checkTrimsAndUppercases`.)
2. Network drops after POST succeeded — retry must not make a second DRS; numbers already on the caller's DRS count as done. (Task 5 test `lost answer is not sent twice`.)
3. Shipment taken by another rider between scan and confirm — comes back red in outcomes, the rest go. (Task 2 test `startReportsRaceAsFailedRow`.)
4. Booking with no delivery branch addressed outstation — `localAtBookingBranch` would accept it. Builder checks how bookings set `deliveryBranchId`; if outstation can be null, stop and tell the user before shipping. (Task 1 note; no code unless confirmed.)
5. Empty list / 101 ids posted — 400 with a clear message, nothing assigned. (Task 3 test `rejectsEmptyAndOverHundred`.)

---

### Task 1: Rule function and duty port (server)

**Files:**
- Create: `src/main/java/com/courier/modules/shipment/domain/RiderDutyPort.java`
- Create: `src/main/java/com/courier/modules/shipment/infrastructure/TrackingRiderDuty.java`
- Create: `src/main/java/com/courier/modules/shipment/application/SelfDrsRules.java`
- Modify: `src/main/java/com/courier/modules/shipment/application/ShipmentServiceImpl.java:2639` — make `localAtBookingBranch` package-private static (rule reuses it).
- Test: `src/test/java/com/courier/modules/shipment/application/SelfDrsRulesTest.java`

**Interfaces:**
- Produces: `interface RiderDutyPort { boolean onDuty(UUID companyId, UUID userId); }` — adapter calls `DutyService.openSession(companyId, userId).isPresent()`.
- Produces: `final class SelfDrsRules { enum Kind { LOCAL_BOOKING, IN_SCANNED } record Verdict(Kind kind, String reason) { boolean ok() { return reason == null; } } static Verdict judge(Shipment s, UUID branchId, UUID callerId, Optional<DeliveryAssignment> current) }`.

Reasons (exact text):
- `"Not at your branch."` — neither (a) nor (b) branch match.
- `"Already on your DRS."` — `OUT_FOR_DELIVERY` and current assignment's `deliveryUserId == callerId`.
- `"Already on another DRS."` — `OUT_FOR_DELIVERY`, other assignee.
- `"Already delivered."` / `"Cancelled."` / `"Returned."` — by status.
- `"Being returned to the sender."` — `isRto()`.
- `"Not ready for delivery (" + status + ")."` — any other status, e.g. booked here but manifested.

- [ ] **Step 1: Write failing tests** in `SelfDrsRulesTest`: `localBookingAtMyBranchIsOk` (BOOKED, booking=branch, no manifest → ok, LOCAL_BOOKING), `inScannedAtMyBranchIsOk` (IN_SCAN, delivery=branch → ok, IN_SCANNED), `inScannedAtOtherBranchRejected` → "Not at your branch.", `bookedElsewhereRejected`, `manifestedBookingRejected` → starts with "Not ready for delivery", `onMyDrs` → "Already on your DRS.", `onOtherDrs` → "Already on another DRS.", `rtoRejected`, `deliveredRejected` → "Already delivered.".
- [ ] **Step 2:** `mvn -o test -Dtest=SelfDrsRulesTest` → FAIL (class missing).
- [ ] **Step 3:** Implement `SelfDrsRules.judge`, `RiderDutyPort`, `TrackingRiderDuty` (`@Component`, in `shipment/infrastructure`, same as `TrackingDeliveryDirectory`).
- [ ] **Step 4:** Rerun → PASS.
- [ ] **Step 5:** Read how a booking sets `deliveryBranchId` (booking service). Write the finding in the task report (Review Focus 4). No code change unless the user agrees.
- [ ] **Step 6:** Commit `feat(drs): rule for a delivery boy taking a shipment onto his own DRS`.

### Task 2: SelfDrsService (server)

**Files:**
- Create: `src/main/java/com/courier/modules/shipment/application/SelfDrsService.java`
- Modify: `src/main/java/com/courier/modules/shipment/application/ShipmentService.java` and `ShipmentServiceImpl.java` — add `BulkMovementResult startOwnDrs(Collection<UUID> shipmentIds, UUID callerId, UUID vehicleId)` with `@Transactional` and `@PreAuthorize("hasAnyRole('DELIVERY_PERSON','DELIVERY_OPERATOR')")`; body = `startDrs(ids, callerId, vehicleId, null, null, null, null)`. Audit note: keep `drsAudit` text, append `" (self-made in app)"`.
- Test: `src/test/java/com/courier/modules/shipment/application/SelfDrsServiceTest.java`

**Interfaces:**
- Consumes: Task 1 `SelfDrsRules`, `RiderDutyPort`.
- Produces:
  - `record SelfDrsCheck(boolean ok, boolean mine, UUID shipmentId, String trackingNumber, SelfDrsRules.Kind kind, String receiverName, String area, BigDecimal codAmount, String reason)` — `mine` = already on caller's DRS.
  - `record SelfDrsResult(String drsNumber, List<Row> rows) { record Row(UUID shipmentId, String trackingNumber, boolean ok, String reason) {} }`
  - `SelfDrsCheck check(String number)` — `@Transactional(readOnly = true)`.
  - `SelfDrsResult start(List<UUID> shipmentIds, UUID vehicleId)` — `@Transactional`.
- Both: caller from `SecurityUtils.requireCurrentUser()`; must hold a rider role else `ForbiddenException`; branch = `userService.getById(caller).getBranchId()` else `getHubId()`, none → `BusinessRuleException("You are not assigned to a branch.")`; off duty → `BusinessRuleException("Go on duty first.")`.
- `check`: trim + upper-case; lookup by tracking number, then shipment number (`findAllByCompanyIdAndTrackingNumberInOrShipmentNumberIn`); not found → `ok=false, reason="No shipment with this number."`. `area` = receiver city/locality field the shipment already carries (builder picks the existing field); `codAmount` null when not COD.
- `start`: ids empty or > 100 → `BusinessRuleException("Send 1 to 100 shipments.")`. Dedupe ids. Judge each; ok ids go to `shipmentService.startOwnDrs`; rejected ones become failed rows with the rule's reason; merge rows in request order. All rejected → no DRS number made, `drsNumber` null.

- [ ] **Step 1: Failing tests:** `checkOkForLocalBooking`, `checkTrimsAndUppercases` (" awb1 " finds AWB1), `checkNotFound`, `checkMineFlag`, `offDutyRejected`, `notRiderForbidden` (BOOKING_OPERATOR), `startAssignsOnlyOkToCaller` (verify `startOwnDrs(okIds, CALLER, vehicle)`), `startReportsRaceAsFailedRow` (`startOwnDrs` returns a failed outcome → row ok=false with its reason), `startAllRejectedMakesNoDrs`, `startDedupes`.
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `feat(drs): delivery boy checks and takes shipments onto his own DRS`.

### Task 3: Endpoints (server)

**Files:**
- Modify: `src/main/java/com/courier/modules/shipment/api/MyWorkController.java`
- Create: `src/main/java/com/courier/modules/shipment/api/dto/SelfDrsRequest.java` — `record SelfDrsRequest(@NotEmpty @Size(max = 100) List<UUID> shipmentIds, UUID vehicleId)`.
- Test: `src/test/java/com/courier/modules/shipment/api/MyWorkControllerTest.java`

**Interfaces:**
- `GET /api/v1/me/drs/check?number=` → `ApiResponse<SelfDrsCheck>`; `@PreAuthorize("hasAnyRole('DELIVERY_PERSON','DELIVERY_OPERATOR')")`.
- `POST /api/v1/me/drs` body `SelfDrsRequest` → `ApiResponse<SelfDrsResult>`; same guard; `@Valid`.
- OpenAPI `@Operation` summaries: "Can I take this shipment on my DRS?" / "Put shipments on a new DRS in my name".

- [ ] **Step 1: Failing tests** (follow existing MyWorkControllerTest style): `checkReturnsVerdict`, `postReturnsDrsNumberAndRows`, `rejectsEmptyAndOverHundred` (400), `bookingOperatorGets403`.
- [ ] **Step 2:** Run → FAIL. **Step 3:** Implement. **Step 4:** Run → PASS.
- [ ] **Step 5:** Full suite `mvn -o test` → BUILD SUCCESS, 0 failures.
- [ ] **Step 6:** Commit `feat(drs): /me/drs/check and POST /me/drs for a self-made DRS`.

### Task 4: App data layer

**Files:**
- Modify: `lib/features/drs/data/my_work_repository.dart`
- Test: `test/make_my_drs_test.dart` (repository part)

**Interfaces:**
- Produces:
  - `class SelfDrsCheck { bool ok; bool mine; String? shipmentId; String number; String? kind /* 'LOCAL_BOOKING'|'IN_SCANNED' */; String? receiverName; String? area; num? codAmount; String? reason; factory fromJson }` — `number` = `trackingNumber` or the typed value.
  - `class SelfDrsResult { String? drsNumber; List<({String shipmentId, String number, bool ok, String? reason})> rows; }`
  - `Future<SelfDrsCheck> checkSelfDrs(String number)` → `GET /api/v1/me/drs/check` `{number}`.
  - `Future<SelfDrsResult> startSelfDrs(List<String> shipmentIds, {String? vehicleId})` → `POST /api/v1/me/drs`.

- [ ] Steps: failing test `check and start hit the right endpoints` (FakeAdapter records path, query, body) → run FAIL → implement → PASS → commit `feat(drs): repository calls for Make my DRS`.

### Task 5: Make my DRS screen

**Files:**
- Create: `lib/features/drs/presentation/make_my_drs_page.dart`
- Modify: `lib/features/drs/presentation/my_work_home.dart` (button under `DutyCard`), `lib/router.dart` (route `/drs/self`; add to `_deliveryPersonRoutes` and `_onDutyRoutes`)
- Test: `test/make_my_drs_test.dart`

**Interfaces:**
- Consumes: Task 4 repository; `ScannerPage.scanMany` (continuous scan, `lib/core/widgets/scanner_page.dart`); vehicle picker used by `NewDrsPage`; `AppColors`, `SectionCard`, `TintPill`, `BottomAction`, `JobButton` widgets.
- Behaviour: field + Add and camera both call `checkSelfDrs`; rows keyed by upper-cased number (duplicate → snackbar "Already in the list"); green row shows number, "Booked here" / "In-scanned here", receiver, area; red row shows number and reason; `mine` rows show green "Already on your DRS" and are not sent; swipe removes. Bottom "Take N on my DRS" (N = ok rows); N = 0 → snackbar "Scan a shipment first". Confirm bottom sheet: "N shipments go out with you", COD total (`Fmt.money`), optional vehicle, "Confirm and go" / "Back to scanning". Result: all ok → open the new run (`DrsRun.route` for returned `drsNumber`, user = self, today) and invalidate `myRunsProvider`; some failed → result card lists failed rows with reasons, button "Open my run". POST network failure (no response) → re-check every sent number; those now `mine` count as done; if all are `mine`, treat as success; else show error and keep list.

- [ ] **Step 1: Failing widget tests:** `my work shows Make my DRS and opens it`, `typed number shows green row`, `bad number shows red row with reason`, `duplicate scan shows Already in the list`, `confirm sends only ok ids and opens run`, `partial result lists failed rows`, `lost answer is not sent twice` (first POST throws connection error; re-check returns `mine:true`; assert exactly one POST), `route blocked when off duty`, `office user cannot open /drs/self`.
- [ ] **Step 2:** Run → FAIL. **Step 3:** Implement. **Step 4:** Run → PASS.
- [ ] **Step 5:** `dart format lib test`, `flutter analyze --no-pub` → No issues; full `flutter test --no-pub --timeout 60s` → all pass.
- [ ] **Step 6:** Commit `feat(drs): Make my DRS — scan shipments onto your own DRS`.

### Task 6: Check end to end

- [ ] Build debug APK (arm64, dev API) and run on emulator against dev **only if** the server branch is deployed to dev; otherwise report that end-to-end was not possible. Never submit a real DRS on dev without the user's OK.
- [ ] Report: commits on both branches, test counts, Review Focus 4 finding.
