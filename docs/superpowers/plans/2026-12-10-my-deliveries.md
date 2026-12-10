# My Deliveries Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Delivery boys see Pending / Delivered (7 days) / POD tabs on My Work and can upload a missing or rejected POD after delivery.

**Architecture:** Server: one read-only `GET /api/v1/me/deliveries` built by a new `MyDeliveriesService` in the shipment module, plus a narrow relaxation of `PodVerificationServiceImpl.verify` for DELIVERED shipments. App: repository call + Riverpod provider, a `MyDeliveriesTabs` widget (Design A) on My Work, and an after-delivery mode on `PodPage`.

**Tech Stack:** Spring Boot / Java 21, JUnit 5 + Mockito (`mvn -o test`); Flutter / Riverpod / go_router (`~/development/flutter/bin/flutter test --no-pub --timeout 60s`).

**Spec:** docs/superpowers/specs/2026-12-10-my-deliveries-design.md

Repos: server worktree `/Users/softech/software/courier-service-mydeliv` (branch `feat/my-deliveries` from origin/main 1437b954); app `/Users/softech/software/courier-mobile-app-rider` (branch `feat/my-deliveries` from `feat/operator-is-delivery-boy`).

## Global Constraints

- Delivered window: last 7 days, `[now − 7 days, now)`.
- Colours: Pending `#B43D05`, Delivered `#0D7030`, POD `#6D28D9`; Call blue `#1849C6`, Map teal `#0A6D67`.
- podState values: `NONE | CHECKING | APPROVED | REJECTED | NOT_NEEDED`.
- Refusals (exact): "POD already uploaded for <shipmentNumber>." and "POD after delivery is only for your own deliveries of the last 7 days."
- Who may call `verify` does not change (no new roles).
- Commits end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. No push.

## Review Focus

1. Rider asks for deliveries — must never include another rider's assignments (query by caller id only).
2. POD after delivery by someone other than the assignment's delivery user (e.g. office OPERATOR on a DELIVERED shipment) — refused.
3. Delivered 8 days ago — refused upload; not listed.
4. Shipment with POD override reason and no POD — NOT_NEEDED, not in podPending.
5. Lost network after after-delivery upload — POD page must not call deliver; re-open shows "already uploaded".

---

### Task 1: Server — `GET /api/v1/me/deliveries`

**Files:**
- Create: `src/main/java/com/courier/modules/shipment/application/MyDeliveriesService.java`
- Modify: `src/main/java/com/courier/modules/shipment/api/MyWorkController.java` (new constructor param, new GET)
- Test: `src/test/java/com/courier/modules/shipment/application/MyDeliveriesServiceTest.java`, `MyWorkControllerTest.java`

**Interfaces:**
- Produces: `MyDeliveriesService.MyDeliveries mine()`; records `MyDeliveries(List<Item> pending, List<Item> delivered, List<Item> podPending, Counts counts)`, `Counts(int pending, int delivered, int podPending, int podRejected)`, `Item(UUID shipmentId, String trackingNumber, String drsNumber, String receiverName, String receiverAddress, String receiverContact, BigDecimal codAmount, Instant assignedAt, Instant deliveredAt, String podState, String podReason)`.
- Uses `DeliveryAssignmentRepository.findOpenForUsers`, `findDeliveredForUsersBetween`, `ShipmentRepository.findAllByCompanyIdAndIdIn`, `PodVerificationRepository.findAllByShipmentIdInWithinCompany` (repository, not service: the service's READERS guard is fine but keep one load path), injected `Clock`.

- [ ] Step 1: failing tests in `MyDeliveriesServiceTest`: `pendingIsOwnOpenAssignmentsNewestFirst` (repo called with `Set.of(caller)` only); `deliveredIsLastSevenDays` (from = now − 7d, to = now); `podStatesMapped` (no row → NONE, override reason → NOT_NEEDED, PENDING → CHECKING, PASS → APPROVED, FAIL → REJECTED with podReason = remark else verificationReasons); `podPendingIsNoneAndRejectedRejectedFirst`; `countsMatchLists` (podRejected = REJECTED count).
- [ ] Step 2: run `mvn -o -q test -Dtest=MyDeliveriesServiceTest` — FAIL (class missing).
- [ ] Step 3: implement `MyDeliveriesService` (`@Service`, `@Transactional(readOnly = true)`, `@PreAuthorize("hasAnyRole('DELIVERY_PERSON','DELIVERY_OPERATOR')")`).
- [ ] Step 4: controller test `deliveriesReturnsServiceResult`; add `@GetMapping("/deliveries")` returning `ApiResponse.success(service.mine())`.
- [ ] Step 5: run both tests, then commit `feat(delivery): my deliveries — pending, delivered 7 days, POD pending`.

### Task 2: Server — POD after delivery

**Files:** Modify `src/main/java/com/courier/modules/pod/application/PodVerificationServiceImpl.java` (`verify`), needs a port to read the caller's assignment — reuse `ShipmentService` method `Optional<DeliveryAssignmentView>`? Use instead new `ShipmentService.ownDeliveredWithin(UUID shipmentId, Duration window): boolean` (true when caller is the assignment's delivery user, status DELIVERED, deliveredAt within window). Test: `PodVerificationServiceImplTest`.

- [ ] Step 1: failing tests: `deliveredOwnRecentNoPodAccepted`, `deliveredOwnRejectedAccepted`, `deliveredWithPendingPodRefused` ("POD already uploaded for S-1."), `deliveredNotOwnRefused`, `deliveredEightDaysAgoRefused` (both: "POD after delivery is only for your own deliveries of the last 7 days."), `outForDeliveryUnchanged`.
- [ ] Step 2: run — FAIL.
- [ ] Step 3: implement `ownDeliveredWithin` in `ShipmentServiceImpl` (guarded like `requireOwnDelivery`), branch in `verify`.
- [ ] Step 4: run the POD and shipment service tests, then full `mvn -o test`; commit `feat(pod): rider may re-upload POD for own delivery of last 7 days`.

### Task 3: App — data

**Files:** Create `lib/features/drs/data/my_deliveries.dart` (`MyDeliveries`, `DeliveryItem`, `myDeliveriesProvider` autoDispose FutureProvider keyed on session userId; repo method `MyWorkRepository.deliveries()` → `GET /api/v1/me/deliveries`). Test `test/my_deliveries_test.dart` group 'data': parses all fields, counts.

- [ ] Steps: failing test, run (FAIL), implement, run (PASS), commit `feat(drs): my deliveries data`.

### Task 4: App — Design A tabs on My Work

**Files:** Create `lib/features/drs/presentation/my_deliveries_tabs.dart`; modify `my_work_home.dart` (tabs after DutyCard, before Make my DRS button); test `test/my_deliveries_test.dart` group 'tabs'.

Tests: 'shows three tabs with counts' (texts 'Pending', 'Delivered', 'POD' and counts); 'pending card shows Call Map Deliver' (Call hidden when no contact); 'delivered grouped by day' ('Today · 1'); 'POD tab lists rejected first with reason' ('Rejected: photo not clear' before 'No photo yet'); 'Upload again opens after-delivery POD' (pushes `/pod?shipmentId=s-9&after=1`); 'empty POD tab says All photos uploaded'.

Deliver pushes `/pod?shipmentId=<id>` and refreshes `myDeliveriesProvider` + `myRunsProvider` on return. Pull-to-refresh on My Work also invalidates `myDeliveriesProvider`.

- [ ] Steps: failing tests, run, implement, run, commit `feat(drs): My Deliveries tabs on My Work`.

### Task 5: App — POD after delivery mode

**Files:** Modify `lib/features/pod/presentation/pod_page.dart` (new `afterDelivery` flag: accept DELIVERED, skip deliver step, success "POD uploaded. The office will check it."), `lib/router.dart` (`after=1` query). Test in `test/my_deliveries_test.dart` group 'pod after': 'after-delivery upload does not call deliver'; 'normal mode still refuses delivered shipment'.

- [ ] Steps: failing tests, run, implement, run, then full `flutter test`, `flutter analyze --no-pub`, `dart format lib test`; commit `feat(pod): upload POD after delivery from My Deliveries`.
