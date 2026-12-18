# To-Pay / COD payment at delivery: Cash or Online (Razorpay QR) — design

Date: 2026-12-17
Repos: courier-service (server), courier-mobile-app "Saarthi" (app), courier-web (web delivery screen)

## Intent

When a delivery person delivers a **To-Pay** or **COD** shipment, the customer pays there. Today the app only shows
"Collect ₹X" and every such delivery is counted as cash in the delivery person's hand, even when the customer paid
by UPI to someone's phone. The owner wants:

- the delivery person to say how the customer paid: **Cash** or **Online**;
- **Online** = a Razorpay UPI QR for exactly the amount, shown on the phone; the delivery cannot be closed until
  Razorpay confirms the money (user's decision: "Block until paid");
- **Cash** = the amount goes into the delivery person's cash in hand (petty cash), which they hand over to their
  branch manager, who approves it;
- the same for COD (user's decision: "go for both");
- user friendly: built for someone standing at a door with a customer waiting.

Success: the branch manager's cash figures match the cash actually in hand, online money is never chased as cash, and
no To-Pay/COD parcel is handed over "paid online" without the money in the company's Razorpay account.

## Goals

1. Delivery screen (app and web) asks Cash / Online for every shipment that has an amount to collect at delivery.
2. Online: server opens a single-use Razorpay UPI QR for the exact amount; the app shows it and polls; Deliver is
   locked until the payment is PAID per Razorpay.
3. Cash: one confirmation tick ("I collected ₹X cash"), then Deliver.
4. Cash in hand (user-performance / My petty cash) counts only deliveries collected in Cash. Online rows are listed,
   tagged Online, not counted.
5. Handover to branch manager: existing flow, made quicker (branch manager pre-selected, amount pre-filled).
6. Branch manager approves (Received) or rejects with a reason: existing Approvals flow.

## Non-goals

- No partial payments, no split Cash + Online for one shipment.
- No refunds from the app.
- No change to how COD money is later remitted to the shipper (online COD lands in the company's Razorpay account;
  remittance stays as today's COD settlement process).
- No Razorpay Checkout popup on the phone; QR only.
- No company static-UPI-QR option at delivery (cannot be confirmed automatically).

## Anti-goals (failure even if it "works")

- A delivery marked Online while Razorpay has not reported the money.
- Online money counted in cash in hand (manager chases money the delivery person never held).
- Razorpay secret keys in the app.
- A delivery person stuck at a door: no way out when the customer cannot pay online (must be able to switch to Cash),
  or a QR that expired with no way to get a new one.
- Old app versions breaking on the server change.

## Constraints

- Razorpay keys are per company (`CompanyPaymentGatewayResolver`); a company without Razorpay keys gets Cash only.
- Amount to collect: use the server's existing rule (`BranchUserActivityPort.Delivery.amountToCollect`: freight for
  To-Pay and counter COD, customer's COD amount for portal COD). The QR amount comes from the server, never from the
  app.
- `shipment_payments` (V170) is one row per shipment for a Paid booking's counter payment (`uk_shipment_payments_shipment`)
  so it cannot also hold the delivery collection (a Paid-freight COD shipment would need two rows).
- Flyway: next free version at build time (V274 at the time of writing; check for clashes before merging, see memory
  note on Flyway clashes).
- Server merges restart dev: warn the user first.
- App works in the browser too (`runsInBrowserProvider`); the QR is just an image, so Online works in the browser.

## Approaches considered

- **A. Server opens a Razorpay QR for the delivery (chosen).** Reuses `RazorpayPaymentGateway.createQr` /
  `fetchQrPayments` / close and the `qr_code.credited` webhook already used for Paid bookings. Payment confirmed by
  Razorpay; keys stay on the server. Cost: server + app + web work, one migration.
- B. App calls Razorpay directly. Rejected: the secret key would be in the app.
- C. Company's static UPI QR. Rejected: nobody can confirm the money, breaks "block until paid".

User picked **A**.

## Design (decided)

### Server

New table `delivery_collections` (one row per shipment):
`id, company_id, shipment_id (unique), shipment_number, branch_id, delivery_user_id, method (CASH | ONLINE),
status (PENDING | PAID), amount, gateway_qr_id, qr_image_url, qr_close_by, gateway_payment_id, paid_amount, paid_at`,
plus the standard audit columns. Kept separate from `shipment_payments` (constraint above).

Endpoints (under the shipment movement API, delivery permission, only the shipment's own delivery person or office staff):

- `GET  /shipments/{id}/collection` — what to collect: `{ amount, kind: TO_PAY | COD, onlineAvailable, collection? }`.
  `onlineAvailable` false when the company has no Razorpay keys.
- `POST /shipments/{id}/collection/qr` — opens (or returns the still-open) QR for the amount; replaces an expired
  one. Returns `{ qrImageUrl, closeBy, status }`.
- `GET  /shipments/{id}/collection/status` — asks Razorpay for the QR's payments (same as `ShipmentPaymentService.status`)
  and turns the row PAID only when captured payments add up to the amount.
- Webhook `qr_code.credited`: also settles a `delivery_collections` row found by `gateway_qr_id`.

`POST /deliver` gains `collectionMode` (`CASH` | `ONLINE`):
- shipment has nothing to collect: ignored;
- `ONLINE`: refused unless the shipment's collection row is PAID ("Payment not received yet. Wait for the customer's
  payment or take cash.");
- `CASH`: a CASH row is written PAID with the amount;
- missing (old app versions, office staff closing without the screen): treated as `CASH` — today's behaviour —
  except when the shipment's online collection is already PAID, which is recorded as `ONLINE`.
- Switching from an open QR to Cash closes the Razorpay QR. If Razorpay reports a payment on a QR after the shipment
  was delivered in Cash, the row keeps the payment id and is flagged for the branch (see "left to builder").

Cash in hand (`UserPerformanceServiceImpl`): `deliveryCash` adds `amountToCollect` only when the shipment's collection
method is CASH or there is no collection row (deliveries made before this change). Detail rows carry the method so the
app can tag Cash / Online.

Branch wallet (user's decision, 2026-12-17): online money lands in the company's Razorpay account, so the branch must
not be charged for it.
- COD, ONLINE: `ShipmentServiceImpl.deliver` must not publish (or `ShipmentDeliveryWalletListener` must skip) the
  `CodCollectedAtDelivery` debit of the delivery branch's wallet.
- To-Pay, ONLINE: the freight debited from the delivery branch at in-scan (`scanOneIn`, `ToPayReceivedAtDeliveryBranch`)
  is credited back to that branch when the online collection turns PAID and the shipment is delivered (once only,
  with its own wallet entry so it shows in the wallet statement).
- CASH: wallet unchanged from today.

Paid online but not delivered (user's decision):
- The row is per shipment, not per attempt. Once PAID it stays PAID: on any later attempt, by any delivery person,
  `GET /collection` says "Paid online" and Deliver unlocks with nothing to collect (`collectionMode` ONLINE accepted).
- A shipment going back (RTO) with a PAID online row: the branch manager sees a "Paid online, not delivered" warning
  on the shipment and in their dashboard; the office refunds it from the Razorpay dashboard. No refund in the app.
- Portal COD: the shipper is credited (`CodCollectedForCustomer`) only on delivery, as today.

### App (Saarthi)

Delivery screen (`PodPage`), when there is an amount to collect (mockups A–D, agreed by the user):
- Top: amount due, big, with what it is (To-Pay / COD and its parts).
- "How is the customer paying?": two big buttons, Cash and Online (UPI QR). Online hidden when `onlineAvailable` is
  false. Deliver button grey ("Choose payment to deliver") until settled.
- Online: QR image, amount, "Waiting for payment…", time left; polls status every few seconds; "Take cash instead"
  link. On PAID: green "₹X received online" with time and payment id, Deliver unlocks. Expired QR: "QR expired" with
  "New QR".
- Cash button reads "Cash (or UPI to you)": a customer paying by UPI to the delivery person's phone or the company's
  static UPI is Cash (user's decision); they attach the UPI screenshot as proof when handing over (existing upload).
- Cash: one tick "I collected ₹X cash from the customer" (with "adds to your cash in hand"), then Deliver.
- Deliver sends `collectionMode`.

My petty cash (mockup E): cash-in-hand total and "waiting for approval"; delivery rows tagged Cash / Online; Online
not counted. Hand over (mockup F): branch manager pre-selected, amount pre-filled with all cash not yet handed over,
editable. Approvals (mockup G): button text "Received ✓"; reject asks for a reason (existing).

No internet: Online needs the network; the screen says so and offers Cash.

### Web

Only the live delivery screen (`src/app/features/shipment-movement/delivery.ts`) gets the Cash / Online choice and QR,
against the same endpoints (user's decision). Office back-entry and whole-DRS bulk close
(`delivery-updation.ts`) stay as they are and send nothing, so the server treats them as CASH, except a shipment whose
collection is already PAID online, which the server records as ONLINE.

## Left to the builder

- Exact endpoint paths and DTO names, following the shipment movement controller's style.
- Poll interval (suggest 3 s while visible, stop when hidden) and QR lifetime (reuse `QR_LIFETIME` 30 min).
- How a late Razorpay payment on a shipment already delivered in Cash is shown (suggest: audit entry plus a line in
  the branch manager's view; no automatic money movement).
- Web delivery screen layout, matching the existing web style.
- Tests: server unit tests for each rule above (ONLINE refused when not PAID, CASH default, cash-in-hand excludes
  ONLINE, webhook settles, expired QR replaced); app widget tests for screens A–D and the tags in E.
