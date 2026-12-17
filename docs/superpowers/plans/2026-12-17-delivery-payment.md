# To-Pay / COD payment at delivery (Cash or Razorpay QR) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A delivery person delivering a To-Pay or COD shipment records Cash or Online; Online shows a Razorpay UPI QR and Deliver stays locked until Razorpay confirms; only cash counts in cash in hand and the branch wallet is not charged for online money.

**Architecture:** Server: new `delivery_collections` table and `DeliveryCollectionService` (reusing the Paid-booking Razorpay QR gateway calls), `collectionMode` on `/deliver`, wallet and cash-in-hand rules keyed on it. App: a payment card on `PodPage` driven by the new endpoints; petty cash shows Cash/Online tags. Web: the same card on the live delivery screen.

**Tech Stack:** Spring Boot 3 / Java 21 / MySQL + Flyway (courier-service); Flutter + Riverpod + Dio (courier-mobile-app); Angular signals (courier-web).

**Spec:** `docs/superpowers/specs/2026-12-17-delivery-payment-design.md` (this repo, branch `feat/delivery-payment`).

## Global Constraints

- Workspaces:
  - server: new worktree `/Users/softech/software/courier-service-delivery-payment`, branch `feat/delivery-payment` from `origin/main` (never edit or switch branches in `/Users/softech/software/courier-service`);
  - web: new worktree `/Users/softech/software/courier-web-delivery-payment`, branch `feat/delivery-payment` from `origin/main` (never touch `/Users/softech/software/courier-web`);
  - app: `/Users/softech/software/courier-mobile-app-scanno`, branch `feat/delivery-payment`.
- Server tests: `mvn -q -o test` (no mvnw). Single class: `mvn -q -o test -Dtest=ClassName`.
- App: `~/development/flutter/bin/flutter test --no-pub --timeout 60s` (redirect output to a file), `flutter analyze --no-pub`, `dart format lib test`.
- Web: `npx ng test --watch=false` (or the repo's `npm test`), run in the web worktree.
- Flyway: the next free version on `origin/main` at build time (V274 when written). Check for a clash right before merging.
- Methods: `CASH`, `ONLINE`. Statuses: `PENDING`, `PAID`.
- QR lifetime 30 minutes (`ShipmentPaymentService.QR_LIFETIME`); app polls every 3 s while the QR is on screen.
- Copy (exact): "How is the customer paying?", "Cash (or UPI to you)", "Online (UPI QR)", "Choose payment to deliver",
  "Waiting for payment…", "Take cash instead", "₹X received online", "I collected ₹X cash from the customer",
  "Adds ₹X to your cash in hand. Hand it over to your branch manager.", "QR expired", "New QR",
  "Online payment needs internet. Take cash or try again when online.",
  server refusal "Payment not received yet. Wait for the customer's payment or take cash.",
  approvals button "Received ✓", warning "Paid online, not delivered".
- Commit locally only; commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. No push/merge without the user.

## Review Focus

1. Customer pays the old QR in the seconds before it is replaced by "New QR": the payment must still settle the row. Pinned in Task 2 (`paymentOnReplacedQrStillSettles`).
2. Two taps / two phones open the QR at once: one row, one open QR. Pinned in Task 2 (`openQrTwiceReturnsSameOpenQr`).
3. Charges recalculated after a QR was opened (amount changed, unpaid): status reopens a QR for the new amount; an underpaid QR never turns PAID. Pinned in Task 2 (`amountChangedReopensQr`, `underpaymentStaysPending`).
4. Deliver answer lost after an ONLINE delivery: retry sees the shipment delivered, nothing collected twice; the wallet credit-back happens once. Pinned in Task 3 (`toPayOnlineCreditBackOnce`) and Task 7 (`online delivery whose answer was lost resumes as delivered`).
5. Company without Razorpay keys: Online hidden, an ONLINE deliver refused. Pinned in Task 1 (`onlineUnavailableWithoutRazorpay`) and Task 3 (`onlineRefusedWhenNotPaid`).

---

## Server (courier-service worktree)

### Task 1: `delivery_collections` table, entity, amount to collect, GET collection

**Files:**
- Create: `src/main/resources/db/migration/V274__delivery_collections.sql` (renumber if taken)
- Create: `src/main/java/com/courier/modules/shipment/domain/DeliveryCollection.java`, `DeliveryCollectionRepository.java`
- Create: `src/main/java/com/courier/modules/shipment/application/DeliveryCollectionService.java`
- Create: `src/main/java/com/courier/modules/shipment/api/DeliveryCollectionController.java`, `api/dto/DeliveryCollectionResponse.java`
- Modify: `src/main/java/com/courier/modules/shipment/infrastructure/ShipmentUserActivityDirectory.java:118-133` (move the amount rule into the service and call it)
- Test: `src/test/java/com/courier/modules/shipment/application/DeliveryCollectionServiceTest.java`

**Interfaces:**
- Produces:
  - `DeliveryCollection` entity, columns per spec: `id, company_id, shipment_id (unique), shipment_number, branch_id, delivery_user_id, method, status, amount, gateway_qr_id, previous_qr_ids (VARCHAR(500), comma-separated), qr_image_url, qr_close_by, gateway_payment_id, paid_amount, paid_at` + standard audit columns; `enum Method { CASH, ONLINE }`, `enum Status { PENDING, PAID }`, `boolean isPaid()`.
  - `DeliveryCollectionRepository.findByShipmentWithinCompany(UUID shipmentId, UUID companyId): Optional<DeliveryCollection>`, `findFirstByGatewayQrId(String)`, `findByPreviousQrId(String qrId): Optional<DeliveryCollection>` (LIKE on `previous_qr_ids`), `findAllByShipmentIdIn(Collection<UUID>)`.
  - `DeliveryCollectionService.amountToCollect(Shipment s, PaymentMode mode): BigDecimal` — COD with `codAmount > 0` → codAmount; COD or TO_PAY → net charge; else ZERO (the rule now in `ShipmentUserActivityDirectory`).
  - `DeliveryCollectionService.view(UUID shipmentId): CollectionView` with `record CollectionView(BigDecimal amount, String kind /* TO_PAY|COD|NONE */, boolean onlineAvailable, DeliveryCollection collection /* nullable */)`.
  - `GET /api/v1/shipment-movement/{shipmentId}/collection` → `DeliveryCollectionResponse { amount, kind, onlineAvailable, method, status, qrImageUrl, qrCloseBy, paidAmount, paidAt, paymentId }` (method/status null when no row).
  - Access: shipment's own delivery person (assignment `deliveryUserId` = current user) or a user with `DELIVERY_DELIVER` on the shipment's branch; same pattern as `ShipmentPaymentService.requireBranchAccess`.

- [ ] **Step 1: Write failing tests** in `DeliveryCollectionServiceTest` (Mockito, like `ShipmentPaymentServiceTest`):
  - `toPayAmountIsNetCharge`: TO_PAY shipment, net 420.00 → `view(id).amount() == 420.00`, `kind == "TO_PAY"`.
  - `portalCodAmountIsCodAmount`: COD, codAmount 3500 → 3500, kind COD.
  - `prepaidHasNothingToCollect`: PAID mode → amount 0, kind NONE.
  - `onlineUnavailableWithoutRazorpay`: gateway resolver name `"NONE"` → `onlineAvailable == false`.
- [ ] **Step 2:** `mvn -q -o test -Dtest=DeliveryCollectionServiceTest` — Expected: compilation failure (classes missing).
- [ ] **Step 3:** Write migration, entity, repository, service `amountToCollect`/`view`, controller, DTO; make `ShipmentUserActivityDirectory.deliveries` call `amountToCollect`.
- [ ] **Step 4:** Same command — Expected: PASS. Then `mvn -q -o test -Dtest='UserPerformance*,ShipmentUserActivity*'` — Expected: PASS (rule unchanged).
- [ ] **Step 5:** Commit `feat(delivery): delivery_collections and what to collect at delivery`.

### Task 2: Razorpay QR for a delivery: open, status, webhook

**Files:**
- Modify: `DeliveryCollectionService.java`, `DeliveryCollectionController.java`
- Modify: `src/main/java/com/courier/modules/shipment/application/ShipmentPaymentService.java:341-352` (webhook: fall through to delivery collections)
- Test: `DeliveryCollectionServiceTest.java`

**Interfaces:**
- Consumes: Task 1 entity/repo; `PaymentGatewayPort.createQr/fetchQrPayments/closeQr`, `CompanyPaymentGatewayResolver.resolve(companyId)`.
- Produces:
  - `DeliveryCollectionService.openQr(UUID shipmentId): DeliveryCollection` — shipment must be OUT_FOR_DELIVERY with amount > 0; creates/updates the row as `ONLINE`/`PENDING` with the current `amountToCollect`; returns the open QR while `qrCloseBy` is > 60 s away and amount unchanged; otherwise refreshes the old QR first (may turn PAID), closes it, appends its id to `previous_qr_ids`, opens a new one (`QR_LIFETIME`, notes `company`, `deliveryCollection`, `shipmentNumber`). Refused if already PAID (returns the row).
  - `DeliveryCollectionService.status(UUID shipmentId): Optional<DeliveryCollection>` — refreshes from Razorpay (current and previous QR ids); PAID only when captured payments sum ≥ amount; if unpaid and `amountToCollect` changed, reopens the QR.
  - `DeliveryCollectionService.settleFromWebhook(String qrId): boolean` (true when it was a delivery QR).
  - Endpoints: `POST /api/v1/shipment-movement/{shipmentId}/collection/qr`, `GET /api/v1/shipment-movement/{shipmentId}/collection/status`, both returning `DeliveryCollectionResponse`.
  - Audit `AuditAction.DELIVERY_PAYMENT_RECEIVED` (new enum value) on PAID.

- [ ] **Step 1: Write failing tests:**
  - `openQrCreatesSingleUseQrForAmount`: verify `createQr(420.00, …, closeBy = now+30m, …)`; row ONLINE/PENDING, `qrImageUrl` set.
  - `openQrTwiceReturnsSameOpenQr`: second call → `createQr` called once.
  - `statusTurnsPaidOnCapturedFullAmount`: `fetchQrPayments` returns captured 420 → PAID, paymentId stored.
  - `underpaymentStaysPending`: captured 400 of 420 → PENDING.
  - `paymentOnReplacedQrStillSettles`: QR q1 expired, openQr makes q2; `fetchQrPayments("q1")` later returns 420 captured → `status()` PAID.
  - `amountChangedReopensQr`: amount 420 → charges now 450 → `status()` closes q1, opens QR for 450.
  - `webhookSettlesDeliveryQr`: `ShipmentPaymentService.settleFromWebhook("q1")` with no shipment payment → delivery row PAID.
- [ ] **Step 2:** run class — Expected: FAIL (methods missing).
- [ ] **Step 3:** Implement as in Interfaces.
- [ ] **Step 4:** run class and `-Dtest=ShipmentPaymentServiceTest,RazorpayWebhookControllerTest` — Expected: PASS.
- [ ] **Step 5:** Commit `feat(delivery): Razorpay UPI QR for To-Pay and COD at delivery`.

### Task 3: `collectionMode` on deliver; branch wallet rules

**Files:**
- Modify: `api/dto/DeliverRequest.java` (add `CollectionMode collectionMode`, nullable), `api/ShipmentMovementController.java:208-226`
- Modify: `application/ShipmentService.java:928` `DeliverCommand` — add component `DeliveryCollection.Method collectionMode` last, plus a constructor without it (keeps every existing caller compiling, `null`).
- Modify: `application/ShipmentServiceImpl.java` `deliver` (~3940-4020)
- Modify: `modules/finance/domain/SubTransactionType.java` — add `OPY(Direction.CREDIT, "Online Payment At Delivery")`
- Modify: `modules/finance/application/WalletService.java` / `WalletServiceImpl.java` — add `creditForOnlineToPay(CodDeliveryDebitCommand)`
- Modify: `application/event/ShipmentEvent.java` (+ `ToPayPaidOnline` record), `event/ShipmentDeliveryWalletListener.java`
- Test: `ShipmentServiceImplTest.java`, `WalletServiceImplTest.java`, `DeliveryCollectionServiceTest.java`

**Interfaces:**
- Consumes: Task 1/2 service and repo.
- Produces:
  - `DeliveryCollectionService.settleAtDelivery(Shipment s, PaymentMode mode, DeliveryCollection.Method requested): DeliveryCollection.Method` (returns the method actually recorded, or null when nothing to collect). Rules: nothing to collect → null; row PAID ONLINE → ONLINE whatever was requested; requested ONLINE and not PAID → `BusinessRuleException("Payment not received yet. Wait for the customer's payment or take cash.")`; CASH or null → row CASH/PAID with amount (an open QR is closed first).
  - `ShipmentEvent.ToPayPaidOnline(UUID shipmentId, UUID companyId, UUID deliveryBranchId, String shipmentNumber, Instant occurredAt)`.
  - `WalletService.creditForOnlineToPay(CodDeliveryDebitCommand)` — finds the settled `TPY` entry for the shipment number on that branch wallet (`findSettledByReferenceWithinCompany`), credits the same amount as `OPY`; does nothing if an `OPY` entry for that shipment already exists or no `TPY` entry exists.
  - In `deliver`: call `settleAtDelivery` before the wallet block; ONLINE + COD → no `CodCollectedAtDelivery`; ONLINE + TO_PAY (with delivery branch) → publish `ToPayPaidOnline`. `CodCollectedForCustomer` unchanged.

- [ ] **Step 1: Write failing tests:**
  - `onlineRefusedWhenNotPaid` (ShipmentServiceImplTest): ONLINE requested, row PENDING → exception message exact as above, shipment still OUT_FOR_DELIVERY.
  - `missingModeIsCash`: null mode on TO_PAY → row CASH/PAID 420.
  - `paidOnlineRowWinsOverMissingMode`: row PAID ONLINE, mode null → recorded ONLINE.
  - `codOnlineSkipsBranchDebit`: no `CodCollectedAtDelivery` published; `CodCollectedForCustomer` still published for portal COD.
  - `toPayOnlinePublishesCreditBack`: `ToPayPaidOnline` published.
  - `toPayOnlineCreditBackOnce` (WalletServiceImplTest): TPY 420 entry exists → one `OPY` credit 420; second call → no new entry.
  - `noCreditBackWithoutTpyDebit`: no TPY entry → no entry.
- [ ] **Step 2:** run the three classes — Expected: FAIL.
- [ ] **Step 3:** Implement as in Interfaces; listener handles `ToPayPaidOnline` like the TPY handler (AFTER_COMMIT, REQUIRES_NEW, log on failure).
- [ ] **Step 4:** run the three classes, then full `mvn -q -o test` — Expected: PASS.
- [ ] **Step 5:** Commit `feat(delivery): Cash or Online at deliver; no branch charge for online money`.

### Task 4: Cash in hand counts cash only; recipients mark the branch manager

**Files:**
- Modify: `modules/finance/domain/BranchUserActivityPort.java` (`Delivery` + `boolean paidOnline`), `ShipmentUserActivityDirectory.java` (fill it from `findAllByShipmentIdIn`)
- Modify: `modules/finance/application/UserPerformanceServiceImpl.java:133` and `:329` (skip `paidOnline`), `:237-247` (detail status `"PAID_ONLINE"` when `paidOnline`)
- Modify: recipients API in `BranchWalletController` / `CashHandoverService.recipients` — response gains `branchManager: boolean`
- Test: `UserPerformanceServiceImplTest.java`, the recipients test next to `CashHandoverService`

**Interfaces:**
- Produces: deliveries detail rows with status `DELIVERED` (cash) or `PAID_ONLINE`; recipients JSON `{ userId, name, branchManager }`.

- [ ] **Step 1: Failing tests:** `onlineDeliveryNotInCashInHand` (two delivered To-Pay 420 cash + 380 online → `deliveryCash == 420`, closing outstanding includes 420 only); `onlineDeliveryDetailRowIsPaidOnline`; `recipientsMarkBranchManager`.
- [ ] **Step 2:** run — Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** run, then full suite — Expected: PASS.
- [ ] **Step 5:** Commit `feat(cash): online deliveries stay out of cash in hand`.

### Task 5: Paid online, not delivered

**Files:**
- Modify: `DeliveryCollectionService.java`, `DeliveryCollectionController.java`
- Test: `DeliveryCollectionServiceTest.java`

**Interfaces:**
- Produces: `GET /api/v1/shipment-movement/collections/paid-not-delivered` (branch-scoped like other branch lists; company admin sees all) → list of `{ shipmentId, shipmentNumber, amount, paidAt, paymentId, shipmentStatus }` for PAID ONLINE rows whose shipment is not DELIVERED (includes RTO statuses). `DeliveryCollectionResponse` on GET collection already says PAID for a later attempt (no new code; test it).

- [ ] **Step 1: Failing tests:** `paidRowCarriesToNextAttempt` (shipment back to IN_SCAN then OUT_FOR_DELIVERY with another delivery user → view shows PAID, `settleAtDelivery(null)` → ONLINE); `paidNotDeliveredListed` (RTO shipment with PAID row listed; delivered one not).
- [ ] **Step 2:** run — FAIL. **Step 3:** implement. **Step 4:** run + full suite — PASS.
- [ ] **Step 5:** Commit `feat(delivery): list online payments whose parcel was not delivered`.

---

## App (courier-mobile-app-scanno, branch feat/delivery-payment)

### Task 6: Collection data layer

**Files:**
- Create: `lib/features/pod/data/delivery_collection.dart`
- Modify: `lib/features/pod/data/pod_repository.dart:192-212` (`deliver` gets `String? collectionMode`, sent as `'collectionMode': ?collectionMode`)
- Test: `test/delivery_collection_test.dart`

**Interfaces:**
- Produces:
  - `enum CollectionKind { toPay, cod, none }`, `class DeliveryCollection { num amount; CollectionKind kind; bool onlineAvailable; String? method; bool paid; String? qrImageUrl; DateTime? qrCloseBy; DateTime? paidAt; String? paymentId; bool get dueNow => amount > 0 && kind != CollectionKind.none; factory fromJson(Map) }`.
  - `PodRepository.collection(String shipmentId)`, `openQr(String shipmentId)`, `collectionStatus(String shipmentId)`: `Future<DeliveryCollection>` for the three endpoints of Tasks 1–2.
  - `PodRepository.paidNotDelivered(): Future<List<PaidNotDelivered>>` (`class PaidNotDelivered { String shipmentId, shipmentNumber; num amount; String shipmentStatus; }`).

- [ ] **Step 1:** Failing tests: JSON parsing of each response; `deliver` body contains `collectionMode: 'ONLINE'` when passed and omits it when null (fake Dio adapter as in existing repository tests).
- [ ] **Step 2:** run `flutter test --no-pub test/delivery_collection_test.dart` — FAIL. **Step 3:** implement. **Step 4:** run — PASS.
- [ ] **Step 5:** Commit `feat(pod): delivery collection data`.

### Task 7: Payment card on the delivery screen (mockups A–D)

**Files:**
- Create: `lib/features/pod/presentation/payment_card.dart`
- Modify: `lib/features/pod/presentation/pod_page.dart` (`_shipmentSection` ~770-790 replaces `CollectStrip` when `dueNow`; deliver button ~600-620 and `_deliver` ~446-470)
- Test: `test/payment_card_test.dart`, `test/pod_test.dart`

**Interfaces:**
- Consumes: Task 6.
- Produces: `PaymentCard({required String shipmentId, required ValueChanged<PaymentChoice?> onSettled})`, `sealed class PaymentChoice` with `PaidCash(num amount)` / `PaidOnline(DeliveryCollection c)`; `PodPage` enables Deliver only when `_payment != null` (or nothing due) and sends `collectionMode: 'CASH' | 'ONLINE'`.
- Behaviour (exact copy in Global Constraints): amount big with kind; two buttons (Online hidden if `!onlineAvailable`); Online → `openQr`, shows `Image.network(qrImageUrl)`, amount, "Waiting for payment…", time left from `qrCloseBy`, polls `collectionStatus` every 3 s via a `Timer` cancelled on dispose/switch; PAID → green "₹X received online" with time + paymentId, `onSettled(PaidOnline)`; expired → "QR expired" + "New QR"; "Take cash instead" switches to Cash; Cash → checkbox "I collected ₹X cash from the customer" + "Adds ₹X to your cash in hand…", ticked → `onSettled(PaidCash)`; `ApiException` network kind on openQr → "Online payment needs internet. Take cash or try again when online." Already PAID on load → straight to the paid state. Deliver button label while unsettled: "Choose payment to deliver" (disabled).

- [ ] **Step 1:** Failing widget tests (fake server like `test/pod_test.dart`):
  - `nothing due: no payment card, Deliver enabled`;
  - `cash: tick enables Deliver and sends CASH`;
  - `online: QR shown, Deliver locked until status says paid, then sends ONLINE` (fake status PENDING twice then PAID; `tester.pump(3s)` steps);
  - `online hidden when the company has no Razorpay`;
  - `take cash instead switches to cash`;
  - `expired QR offers New QR which opens another`;
  - `already paid online on a later attempt: Deliver unlocked`;
  - `online delivery whose answer was lost resumes as delivered` (deliver throws outcome-unknown, byId says DELIVERED → done screen, deliver called once).
- [ ] **Step 2:** run the two files — FAIL. **Step 3:** implement. **Step 4:** run files, then full suite and analyze — PASS / "No issues found!".
- [ ] **Step 5:** Commit `feat(pod): Cash or Online (Razorpay QR) when delivering To-Pay and COD`.

### Task 8: Cash screens: tags, branch manager first, Received ✓, paid-not-delivered warning

**Files:**
- Modify: `lib/features/petty_cash/data/petty_cash_models.dart` (`cashShipments` keeps `PAID_ONLINE` rows; `CashShipment.online` flag; label "To-Pay collected"/"COD collected" + tag), `Recipient` gains `bool branchManager`
- Modify: `lib/features/petty_cash/presentation/my_petty_cash_page.dart` (Cash / Online tag chip), `cash_entry_page.dart:371-400` (pre-select the first `branchManager` recipient instead of Branch desk when one exists; branch manager listed first), `approvals_page.dart:239` (button "Received ✓" for handovers; expenses keep "Approve")
- Modify: `lib/features/shipments/presentation/shipment_detail_page.dart` (warning banner "Paid online, not delivered" when collection PAID and status not DELIVERED), `lib/features/dashboard/presentation/dashboard_page.dart` (branch manager tile "Paid online, not delivered (N)" when list non-empty, opens the list)
- Test: `test/petty_cash_test.dart`, `test/dashboard_test.dart` (existing; add cases), `test/shipment_detail_test.dart` (create)

- [ ] **Step 1:** Failing tests: online row listed with Online tag and not added to any local cash total; cash entry pre-selects branch manager; approvals shows "Received ✓" for a handover and "Approve" for an expense; shipment detail shows the warning; dashboard tile shows count.
- [ ] **Step 2:** run — FAIL. **Step 3:** implement. **Step 4:** full suite + analyze — PASS.
- [ ] **Step 5:** Commit `feat(cash): Cash/Online tags, branch manager first, paid-online warnings`.

---

## Web (courier-web worktree)

### Task 9: Cash / Online on the live delivery screen

**Files:**
- Modify: `src/app/features/shipment-movement/shipment-movement.service.ts` (`collection`, `openQr`, `collectionStatus`; `DeliverRequest.collectionMode?: 'CASH' | 'ONLINE'`)
- Modify: `src/app/features/shipment-movement/delivery.ts` (payment block replaces the "Collect ₹" line at ~135-145; deliver buttons ~234 and ~273 disabled until settled; `deliver()` ~684 sends `collectionMode`)
- Test: `src/app/features/shipment-movement/delivery.spec.ts`
- Not modified: `delivery-updation.ts` (server defaults to CASH / already-PAID ONLINE).

- [ ] **Step 1:** Failing specs: cash tick enables Complete Delivery and sends CASH; online shows QR image, polls every 3 s, enables after PAID and sends ONLINE; online hidden when `onlineAvailable` false.
- [ ] **Step 2:** run specs — FAIL. **Step 3:** implement with signals and an `interval(3000)` subscription torn down on destroy. **Step 4:** run full web tests and build — PASS.
- [ ] **Step 5:** Commit `feat(delivery): Cash or Online (Razorpay QR) on the delivery screen`.

---

## After all tasks

Whole-branch review per the execution skill. Then stop: push, merge, Flyway clash check, dev restart warning, APK and web build happen only when the user asks.
