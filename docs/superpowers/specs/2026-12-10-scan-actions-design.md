# Scan, then act — design

## Intent

Anyone on the phone scans (or types) a shipment number from a Scan button in the bottom bar. The app works out who
they are and how the shipment stands, and shows only the actions they may take on it. Main case: a delivery boy scans
a parcel on his own DRS and goes straight to Deliver (POD photo, receiver and the other POD details) or Not delivered,
without hunting for it in his run list.

## Goals

- One Scan button in the bottom bar for every signed-in user, delivery boy included.
- After the scan: a sheet with the shipment (number, receiver, area, status) and the allowed action buttons.
- Actions per user and case (agreed table):

| Scanned shipment | Delivery boy / Delivery Operator | Office user |
|---|---|---|
| On *his* DRS, out for delivery | Deliver (POD), Not delivered | Track |
| At his branch, not on any DRS | Take on my DRS | Add to a DRS, Track |
| Arrived, not in-scanned yet | Track only | In-scan |
| On someone else's DRS / other branch | Track only, with the reason | Track |
| Delivered already | View POD | View POD, Track |

## Non-goals

- No new server endpoint (approach A, chosen by the user). No change to who may do what on the server.
- No change to the POD, failed-delivery, Make my DRS, New DRS or Quick In-scan screens beyond accepting a number
  handed in from the scan.
- Office users keep their current Quick In-scan / Quick Out Scan entries (inside the sheet's choices); this design
  adds scan-then-act, it does not remove anything.

## Anti-goals

- Never offer an action the server will refuse in the normal case (e.g. Deliver on a shipment not on my DRS).
- Never deliver or fail a shipment without the existing POD / failed-delivery screens and their confirmations.

## Approaches considered

- **A · App only (chosen).** After a scan the app calls what exists: `GET` shipment by number
  (`shipmentRepository.byAwb`: status, branch ids) and, for riders, `GET /api/v1/me/drs/check` (ok / mine / reason,
  already used by Make my DRS; riders only). The app maps the answers to the table. One repo, no deploy; the server
  still guards every action, so a drifted rule shows an error, never a wrong delivery. Cost: an office user cannot be
  told exactly whose DRS a shipment is on (shipment details carry no assignee); they see the status and Track.
- **B · New server call** returning the shipment plus allowed actions. One place for the rules, exact "whose DRS",
  reusable by the web. Cost: server PR and deploy first, about twice the work. Not chosen.

## How (decided)

- **Bottom bar.** Delivery boy gets a bottom bar today absent: Home and the round Scan button (same `_ScanButton` look
  as office users). Office users keep their bar; the round button now scans first.
- **Office Scan flow.** Tapping Scan opens the camera at once (Find is no longer a separate choice); a "More" row in
  the result sheet or a long-press keeps Quick In-scan / Quick Out Scan reachable. Builder's call on the exact entry,
  as long as both stay one or two taps away.
- **Typing.** The scanner offers "Type no." so a number can be typed instead (same as Make my DRS option C).
- **Result sheet.** Shipment number, receiver, area, status pill; a red/amber reason line when nothing can be done;
  action buttons, primary one filled. Sound/haptic: OK beep when an action is available, buzz when Track only.
- **Rules (rider).** `check.mine` and status `OUT_FOR_DELIVERY` → Deliver + Not delivered. `check.ok` (at my branch,
  free) → Take on my DRS. Status `DELIVERED` → View POD. Anything else → Track, with `check.reason` shown.
- **Rules (office).** Status `DELIVERED` → View POD + Track. Not yet in-scanned at my branch and the user may in-scan
  (`quickScanAccessProvider.inScan`) → In-scan. In-scanned at my branch, not out for delivery, and the user may make a
  DRS → Add to a DRS + Track. Else Track.
- **Where each action goes.** Deliver → `/pod?shipmentId=…`. Not delivered → existing `recordFailedDelivery`.
  Take on my DRS → `/drs/self` with the number pre-added. Add to a DRS → `/drs/new` with the number pre-added.
  In-scan → `/quick-scan/in` with the number pre-scanned. View POD → `/shipments/:id`. Track → `/track?awb=…`.
- **Not found / no network.** Sheet says "No shipment with this number" or the network message, with Scan again.

## Left to the builder

- Exact widget structure, file names, and how the pre-added number is passed (query parameter is fine).
- Status strings beyond those listed: follow `shipment_models.dart`.
- Tests: widget tests per table row for both kinds of user, with fake scanner and fake server, plus the bottom bar
  showing Scan for a delivery boy.
