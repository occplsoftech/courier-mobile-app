# Petty cash on the phone: cash handover, expenses, approvals

Date: 2026-12-09. App only (courier-mobile-app). No server change.

## Intent

Staff carry cash: counter bookings, COD and To-Pay collected on delivery. On the website they hand it over, record
what they spent from it, and approve each other's handovers. The owner wants the same on the phone ("do same as
web"), sized for a phone (approach B).

## Goals

1. **Send** a cash handover or an expense from the phone, with a photo taken by the camera or picked from the gallery.
2. **My Petty Cash** page: the user's own cash in hand and what made it up, for Today / This week / This month.
3. **Waiting for approval**: pending handovers and expenses the user may decide, with Approve and Reject.

## Non-goals (stay on the website)

- The team Petty Cash table (per-user figures, drill-downs, "Debits by"), CSV/Excel export, Void.
- Custom date range (Today / This week / This month only). *My call: date pickers add little on a phone.*
- A branch picker for company-wide users with no branch (company admin, finance): they see the website's message
  "My Petty Cash is for users placed at a branch. You are not placed at one."

## Anti-goals

- Never show amounts or buttons the server would refuse; the server decides scope and permissions.
- Never lose a typed form or photo on a failed send: the form stays filled and says why it failed.

## Server API (already live; same as the website)

Base `/api/v1/branch-wallet`.

| Use | Call |
|-----|------|
| Own figures, approval rights | `GET /user-performance?from&to` → `rows[]` (own row by `userId`), `canApproveHandover`, `canApproveExpense` |
| Cash shipments | `GET /user-performance/details?from&to&userId&metric=COUNTER` and `metric=DELIVERIES` |
| Own handovers and expenses (and cash handed to them) | `GET /cash-handovers?from&to&userId` |
| Waiting for approval | `GET /cash-handovers/pending` |
| Who cash can be handed to | `GET /cash-handovers/recipients` → `[{userId, name}]` |
| Shipment with pending payment | `GET /cash-handovers/shipment-due?shipmentNumber` → `{shipmentNumber, amount}` or error message |
| Upload photo | `POST /cash-handovers/upload-proof` multipart `file` (JPEG/PNG/WEBP/HEIC ≤ 10 MB) → `{url}` |
| Submit | `POST /cash-handovers` (body below) |
| Approve | `POST /cash-handovers/{id}/approve` `{reason: null}` |
| Reject | `POST /cash-handovers/{id}/reject` `{reason}` (required) |

Response shapes: copy the website's models in courier-web `src/app/features/reports/user-performance.service.ts`
(`UserPerformanceResult`, `UserPerformanceRow`, `PerformanceDetailRow`, `CashHandover`, `ShipmentDue`,
`HandoverRecipient`) and the mapping in `my-petty-cash.ts` (`cashShipments`, `isAuto`). Key points:

- Own row: `rows.firstWhere(r.userId == session.userId)`. Opening = `openingOutstanding`.
- `CashHandover.kind`: `HANDOVER` (missing on old servers = handover), `EXPENSE`, `UPI_BOOKING` (shown with handovers,
  label "QR/UPI booking ref").
- Status: `PENDING | APPROVED | REJECTED | VOIDED`. Auto-approved = `APPROVED`, `EXPENSE` and `decisionRemarks`
  starts with "Auto-approved".
- Handed to me: `toUserId == me` and `userId != me`. Names: `userName`, `toUserName` (null = branch desk).
- Expenses card "rejected" = sum of own `EXPENSE` rows with status `REJECTED` in the period.
- Lists are not paged; "Show all" is client-side.

The server resolves the branch to the user's own when `branchId` is left out. The app sends the session's `branchId`.

Submit body, handover: `branchId, amount, mode (CASH|BANK_DEPOSIT|UPI), handoverDate (yyyy-MM-dd), reference?,
remarks?, proofImageUrl?, toUserId?, shipmentNumber?`.
Submit body, expense: `branchId, amount, kind: EXPENSE, category, handoverDate, remarks?, proofImageUrl?`.

## Behaviour (copied from the website)

### Who sees it

Every company staff user placed at a branch, delivery people included. *My call: the website's dashboard shows the
buttons only to branch managers and operators, but its My Petty Cash page offers them to every staff user, and
delivery people hold the most cash.* Entry points:

- Side drawer: **My Petty Cash** (all staff with a branch).
- Dashboard: **Cash handover** and **Add expense** buttons for branch staff, like the website. *My call: delivery
  people reach them from My Petty Cash; their home screen is the DRS run.*

### Handover form (full-screen page)

- Amount, prefilled with cash free to hand over = own `closingOutstanding − awaitingApproval` (never below 0).
  Warning, not a block, when the amount is more than that: "More than the ₹X you hold — check before sending."
- Hand over to: "Branch desk (manager / accounts approve)" or a colleague from `recipients`.
- Mode: Cash / Bank deposit / UPI. Date: today by default, not after today (IST).
- Shipment no. (optional): checked with `shipment-due` when the field loses focus; shows "₹X due on N — marked
  Paid once this handover is approved", raises the amount to at least X; a server error is shown under the field.
  Sending waits until a named shipment is checked.
- Reference (optional; hint "Deposit slip no. / UPI UTR" unless Cash), Remarks (optional, ≤ 500).
- Photo: required for the branch desk; optional when handed to a colleague. Hint by mode: deposit slip / UPI
  screenshot / counted cash or signed receipt.
- Button "Send for approval". Success toast "Sent for approval."

### Expense form (same page, other mode)

- Spent on: Petrol / Fuel, Tea & Refreshments, Stationery, Local Conveyance, Repairs & Maintenance,
  Electricity / Phone, Other.
- Petrol and Tea are approved at once: hint "Approved automatically — no approval needed", button "Save expense",
  toast "Expense saved and approved." Others: "Send for approval".
- Amount (empty), date, optional bill photo, Note (required for Other: "Write what the money was spent on.").

Photo upload first, then submit. Photo picked with the existing `image_picker` setup, compressed like POD photos.

### My Petty Cash page

- Period chips Today / This week (Monday, IST) / This month; default This week.
- Cards: Cash in hand now (`closingOutstanding`, "₹X free to hand over"), Cash collected (`cashCollected`, count),
  Handed over (`handedOver`, "₹X waiting" = `awaitingApproval`), Expenses (`expenses`, "₹X rejected").
- Sum line: "Opening + collected − handed over − expenses = in hand".
- Sections, newest first, 5 shown then "Show all":
  - Shipments (cash): counter rows with `type == CASH` (PAID → Collected, CANCELLED → Cancelled, else Not paid)
    and delivery rows `DELIVERED` with amount > 0 (COD / To pay).
  - Cash handovers: own handovers ("To branch desk / name") and cash handed to the user ("From name", shown
    `+₹`), with status chip and proof link.
  - Expenses: own expenses with category, note, bill link, status (auto-approved shown as "Approved (auto)").
- Buttons: Cash handover, Add expense. Pull to refresh; reload after a send or a decision.

### Waiting for approval (top of My Petty Cash, only when the list is not empty)

- Cards from `pending`: amount, "from → to", kind label (mode / "Category expense" / "shipment N"), date, reference,
  remarks, photo thumbnail that opens full screen.
- Approve / Reject only where allowed: never your own; handed to a colleague → only that colleague; else expense →
  `canApproveExpense`, handover → `canApproveHandover`.
- Approve asks to confirm ("Confirm you have checked the proof and received the money"); Reject asks for a reason
  (required, ≤ 500). Server errors shown as toasts.

### Edge rules (builder-check answers; *my calls* unless noted)

- **Placed at a branch** = `session.branchId != null`, as on the website (hub-only users get the "not placed"
  message). Company staff only: hidden for vendor sign-ins. No extra permission check: the website has none, and a
  server 403 shows as an error state.
- **Dashboard buttons**: roles `BRANCH_MANAGER` or `BRANCH_OPERATOR` with a branch (website rule).
- **Double send**: button locked while sending. The uploaded photo URL is kept, so a retry does not upload again.
  On a timeout after submit, the form says "It may have been sent. Check My Petty Cash before sending again." and
  reloads the list.
- **Offline**: no queue. The send fails, the form stays filled, the error is shown.
- **Shipment no.**: editing it clears the old check and checks again on leaving the field. The amount is not
  lowered, only raised to the due amount. Sending is blocked while a named shipment is unchecked or failed.

## Approaches considered

- A. Everything, as on the website (team table, CSV, void too): most work; wide tables do not suit a phone.
- **B. Phone-sized (chosen by the owner):** send, My Petty Cash, approve/reject. Team table, CSV, void stay on web.
- C. Send only: smallest, but approvals and colleague confirmation would still need the website.

## Left to the builder

File layout (new `lib/features/petty_cash/`), widget choices, test structure, exact wording of small hints not
quoted above. Follow existing patterns: Riverpod providers, `ApiClient`, `Fmt.money`, `SectionCard`, `showSuccess`.

## Screens (approved 2026-12-09, "add colors" version)

Built from the app's own Branch Wallet and Request Top-up pages: `AppBarGradient` red bar, `HeaderBand`,
`HeroCard`, `SectionCard`, `BalanceTile`-style tinted tiles, `NextStepCard`, wallet-row style list items, grey filled
fields, tinted Take photo / Gallery buttons, one big bottom button. Colour per kind:

- **My Petty Cash** (`/petty-cash`): purple `HeroCard` "CASH IN HAND" + "₹X free to hand over"; two gradient
  `QuickActionTile`s in a white card (Cash handover red, Add expense orange); 2×2 tinted tiles Collected (green),
  Handed over (indigo), Waiting (amber), Expenses (pink); amber `NextStepCard` "N waiting for you" when the decidable
  pending list is not empty; period chips Today / This week / Month; "Activity" list: rows with gradient icon squares
  (collected green, handover indigo, received teal, expense by category colour), status chips Waiting amber /
  Approved green / Received teal / Rejected red / Voided grey, amount coloured, + for in, − for out.
- **Cash Handover** (`/petty-cash/handover`): red amount card (amount field on it, "You hold ₹X"); "Hand over to"
  card with chips: Branch desk (red when picked) and colleagues with coloured initials; "Mode" card with three
  coloured tiles Cash (green) / Bank (indigo) / UPI (purple), the picked one in gradient; date, shipment no.,
  reference, remarks fields; "Proof of handover" card with Take photo (pink) / Gallery (blue); red gradient "Send for
  approval".
- **Add Expense** (`/petty-cash/expense`): "Spent on" card with one tinted tile per category, own colour and icon
  (Petrol orange, Tea pink, Stationery indigo, Conveyance teal, Repairs purple, Electricity / Phone cyan, Other
  grey); green note for instant ones; orange amount card; date, note, bill photo; green "Save expense" when instant,
  red "Send for approval" otherwise.
- **Waiting for Approval** (`/petty-cash/approvals`): amber summary card "N waiting · ₹X"; one card per item with a
  coloured top edge by kind, proof photo on top (tap to zoom), gradient Reject (red) and Approve (green). Reject
  opens a sheet with quick reasons (Amount wrong, Photo unclear, Not received) or typed text.
