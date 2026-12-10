# My Deliveries — design

Date: 2026-12-10. Status: for approval.

## Why

A delivery operator (Delivery Person or Delivery Operator role, "delivery boy") today sees his work only run by
run. He cannot see at a glance what is still with him, what he delivered this week, or which deliveries still
need a POD photo. Missing and rejected PODs block his commission and the office's POD checks, so they must be
impossible to miss.

## Goals

- His home screen (My Work) shows three colour tabs with counts: **Pending**, **Delivered**, **POD**.
- Pending: every shipment still out with him, any day.
- Delivered: his deliveries of the last 7 days (user's choice), grouped by day.
- POD: his deliveries of the last 7 days with no POD photo yet, or whose POD was rejected.
- Colourful, simple, big touch targets (user's words: "colourful and user friendly").

## Non-goals

- No change for office users, vendors or managers.
- No date picker; 7 days is fixed.
- No new POD camera: the existing `/pod?shipmentId=` screen is reused.
- No change to how delivery or POD checking work. POD upload changes only as in "POD after delivery" below
  (user approved, 2026-12-10).

## Anti-goals

- Home must not get slow: one network call for all three tabs, not one per run or per day.
- A delivery boy must never see another rider's shipments.

## Approaches considered

1. **New server call (picked by user).** One `GET /api/v1/me/deliveries` returns the three lists with POD
   state. Exact counts, one trip, rejected reasons shown. Cost: server deploy before the app works.
2. **App-only.** 7 calls to the runs list plus one per run. 15–30 calls per open, and no POD state at all
   (riders cannot read POD verification lists). Rejected: cannot deliver the POD tab.

## Look (Design A, picked by user)

My Work, top to bottom: duty card; row of three solid colour tabs, each with icon, big count and label —
Pending (orange `#B43D05`, truck icon), Delivered (green `#0D7030`, check icon), POD (purple `#6D28D9`, camera
icon); the selected tab has a dark outline. Under the tabs, the selected tab's cards. Make my DRS button below
the list. His runs list stays reachable (below Make my DRS, as today).

Cards (white, left colour bar in the tab's colour):
- **Pending:** receiver name (bold), COD chip with amount (orange) or "Prepaid" chip (green); tracking number ·
  DRS number; pin icon + full address; buttons **Call** (blue), **Map** (teal), **Deliver** (solid orange).
  Deliver opens the existing delivery screen for that shipment (needs duty, as today). Call hidden when no
  phone; Map hidden when no address. A shipment out since before today gets a small "since <date>" note.
- **Delivered:** grouped under "Today · N", "Yesterday · N", then "Mon 8 Dec · N". Card: receiver, tracking
  number, delivered time, POD chip — Approved (green), Checking (blue), Rejected (red), No photo (purple),
  Not needed (grey, when the office recorded a POD override). Read only.
- **POD:** rejected first (red bar, "Rejected: <reason>", button **Upload again**), then missing photo (purple,
  "No photo yet", button **Upload POD**), newest delivery first within each. Button opens `/pod?shipmentId=`.
  After a successful upload the list and counts refresh, so the card leaves.

Empty tab: a friendly line with an icon ("Nothing pending — well done", "No deliveries in the last 7 days",
"All photos uploaded"). Counts refresh on pull-down, on return from Deliver or POD upload, and on duty change.

## Server: `GET /api/v1/me/deliveries`

Guard: delivery roles only (same as other `/me` rider endpoints). Scope: the signed-in user only, his company.

Response:
```
{ "pending":   [Item], "delivered": [Item], "podPending": [Item],
  "counts": { "pending": n, "delivered": n, "podPending": n, "podRejected": n } }
Item = { shipmentId, trackingNumber, drsNumber, runDate, receiverName, receiverAddress, receiverContact,
         codAmount, assignedAt, deliveredAt, podState, podReason }
podState = NONE | CHECKING | APPROVED | REJECTED | NOT_NEEDED   (null on pending items)
```
Rules:
- pending = his open assignments (existing `findOpenForUsers` with his id), newest assigned first.
- delivered = his assignments delivered in `[now − 7 days, now)` (existing `findDeliveredForUsersBetween`),
  newest first.
- POD state from `PodVerificationService.latestByShipmentIds` on the delivered ids: no row → NONE (or NOT_NEEDED
  when the assignment has a POD override reason); PENDING → CHECKING; PASS → APPROVED; FAIL → REJECTED with
  `podReason` = the verification's reasons/remark.
- podPending = delivered items with state NONE or REJECTED; REJECTED first, then newest.
- Read only; no writes. Shipment details (receiver, address, contact, COD) come from the shipment rows in one
  batch load.

## POD after delivery (user approved)

Today the server refuses a POD upload unless the shipment is OUT_FOR_DELIVERY, so a delivered shipment with no
or a rejected POD cannot be fixed by the rider. New rule in `PodVerificationServiceImpl.verify`: also accept a
DELIVERED shipment when all hold —
- the caller is the delivery user on its assignment;
- it was delivered less than 7 days ago;
- its latest POD is missing or FAIL (rejected). PENDING or PASS: refuse "POD already uploaded for <number>.".
Refusal text otherwise: "POD after delivery is only for your own deliveries of the last 7 days.". The new POD
starts PENDING like any other; the shipment status does not change. Who may call `verify` does not change.

App: the POD screen gets an after-delivery mode, opened from the POD tab as `/pod?shipmentId=<id>&after=1`.
In this mode it accepts a DELIVERED shipment, uploads the photo, and does not call the deliver step. Button text
"Upload POD"; success message "POD uploaded. The office will check it.".

## Left to the builder

Exact widget split, provider names, test file layout, how "since <date>" is worded, and day-group headings
format beyond the examples above.
