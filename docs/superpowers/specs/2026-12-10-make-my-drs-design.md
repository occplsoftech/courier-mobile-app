# Make my DRS — delivery boy builds his own DRS by scanning

Date: 2026-12-10 · Repos: courier-service (server), courier-mobile-app (app)

## Why

Today a DRS is made by office staff on the "New DRS" screen: they tick shipments and pick the delivery boy.
The business wants the delivery boy to make his own DRS from the phone by scanning each shipment's barcode
(or typing its number), so he can leave without waiting for the office.

## Who

The "delivery boy" in the app: a user with **Delivery Person** or **Delivery Operator** role. Depends on the
app change on branch `feat/operator-is-delivery-boy` (Operator = delivery boy in the app; not yet merged).

## Goals

- From My Work, the delivery boy taps **Make my DRS**, scans or types shipment numbers, sees at once whether each
  one can go, confirms, and the shipments go out for delivery on a **new DRS in his own name**.
- Two kinds of shipment may be taken, both at **his own branch** only:
  1. **Booked here for local delivery** — booked at his branch and not sent anywhere (same rule the server already
     uses for "local delivery at booking branch").
  2. **In-scanned here** — status `IN_SCAN` with his branch as delivery branch.
- The server enforces every rule. The app's green/red is only a preview.

## Non-goals

- Manager approval of a self-made DRS (option C; later if misuse shows up).
- Adding to an existing DRS. Each confirm makes a **new DRS number** (user's choice), which is how the server
  already numbers each out-for-delivery call.
- Co-loader or vendor DRS from the phone. Removing shipments from a DRS after confirming.
- Any change to the office New DRS screen or the website.

## Anti-goals

- A delivery boy must never be able to put shipments on someone else's DRS, or take shipments of another branch,
  by any route (app, old app, direct API).
- No shipment may end up half-assigned: per-shipment outcome, each one all-or-nothing.

## Approaches considered

- **A. App only** on today's calls (look up each number, check on the phone, call `out-for-delivery` with
  himself). Fast, but rules live only in the app; the server still accepts any assignee and any branch.
- **B. New server calls for "my DRS" + app scan screen.** Server checks and assigns to the caller only. *Picked.*
- **C. B plus manager approval.** Most control, but he waits for someone; new approval screens. Deferred.

**Picked B** because the rules must hold on the server, and it reuses the existing assign logic.

## Design

### Server (courier-service)

New controller methods under `/api/v1/me/drs` (next to `GET /me/drs` in `MyWorkController`):

1. `GET /api/v1/me/drs/check?number={trackingOrShipmentNumber}` → one result:
   `{ ok, shipmentId, trackingNumber, kind: LOCAL_BOOKING | IN_SCANNED, receiverName, area, codAmount, reason }`.
   `ok=false` carries a short human reason. Reasons (exact copy is the builder's call, keep them short):
   - not found / wrong number
   - not at your branch (name the branch where it is, if known)
   - already on a DRS (name the delivery boy if known)
   - delivered / cancelled / returned / RTO
   - not ready: booked here but being sent to another branch (manifested or routed elsewhere)
2. `POST /api/v1/me/drs` body `{ shipmentIds: [...], vehicleId?: uuid }` → `{ drsNumber, outcomes: [{ shipmentId,
   trackingNumber, ok, reason }] }`. Assigns the ok ones to the **caller** (never a body field), on one new DRS
   number, via the existing `assignOutForDelivery` path so history, audit, branch arrival and DRS numbering stay
   identical. Re-checks every rule inside the transaction (someone may have taken it since the scan).

Rules for both calls (one shared check):
- Caller has role `DELIVERY_PERSON` or `DELIVERY_OPERATOR` (company-role grant or legacy role, same rule as
  `RIDER_ROLES` in `TrackingUserDirectory`) and has a branch (`branchId`, else hub).
- Caller is **on duty** (open duty session) — same as opening a run in the app.
- Shipment is in caller's company and either:
  - `localAtBookingBranch(s)` and `s.bookingBranchId == caller branch`, or
  - `s.status == IN_SCAN` and `s.deliveryBranchId == caller branch`.
- Not RTO. Not already on an open delivery assignment.
- Max 100 shipments per POST (same page size the office screen uses).
- Guard: new endpoint does **not** use `WRITERS` (`COMPANY_ADMIN`, `BRANCH_MANAGER`, `OPERATOR`); it has its own
  role check above. `assignOutForDelivery` is `@PreAuthorize(WRITERS)`, so the new service method must call the
  shared inner per-shipment logic, not the guarded public method.

Audit: DRS audit line notes "self-made by delivery boy from app".

### App (courier-mobile-app)

- **My Work**: a primary **Make my DRS** button above "Today's runs". Shown only on duty (else tapping shows the
  existing "go on duty first" message).
- **Make my DRS screen** (`/drs/self`, added to the delivery boy's allowed routes and on-duty routes):
  - Camera barcode scanner on top (reuse the scanner already used by in-scan / DRS scan-in-scan).
  - Number field with **Add** for typing.
  - Each number calls `check`; row shows green (number, "Booked here" / "In-scanned here", receiver and area) or
    red (number, reason). Duplicate scan: short "Already in the list" toast, no new row. Swipe a row to remove.
  - Bottom button **Take N on my DRS** (N = green rows). Disabled-looking only when N = 0 — keep it tappable and
    say "Scan a shipment first".
- **Confirm sheet**: count, total COD to collect, optional vehicle (same picker as office New DRS), **Confirm and
  go** / **Back to scanning**.
- After POST: show outcomes; if some came back red, list them with reasons, rest went out. Then open the new run
  (`/drs/run` for the returned `drsNumber`). Refresh My Work.
- Lost answer (network drop after POST): on retry, re-check the numbers; ones now on **his** DRS count as done
  (same idea as petty cash `_landed()`), so no double DRS.
- Colours and parts match the app (crimson header, HeroCard / SectionCard / TintPill style); phone-sized.

## Edge cases the builder must cover

- Same shipment scanned twice → one row.
- Shipment taken by someone else between scan and confirm → red in outcomes, others still go.
- Off duty mid-scan (auto-close) → POST rejected with "Go on duty first"; keep the list so he can retry.
- Booked here but addressed to another city and not yet manifested: server's `localAtBookingBranch` treats a
  shipment with no delivery branch set as local. Builder: confirm this matches how bookings set
  `deliveryBranchId`; if outstation bookings can have it null, add a check (destination pincode served by caller
  branch) — flag to user before shipping.
- No camera permission → typing still works; show how to allow camera.

## Tests

Server: rule table for `check` (each reason), POST assigns to caller only (ignores any other id), another
branch rejected, off duty rejected, race (already assigned) → per-item failure, new DRS number per call, role
guard (Booking Operator → 403).
App: scan → green/red rows, duplicate, remove, confirm sends ids, partial outcome shown, lost-answer retry does
not double, route allowed only for delivery boy and only on duty.

## Left to the builder

Exact reason wording, scanner widget reuse details, response field names beyond those above, and the audit text.
