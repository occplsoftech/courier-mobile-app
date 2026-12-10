# Petty Cash on the Phone Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Staff send cash handovers and expenses, see My Petty Cash, and approve/reject pending items from the phone.

**Architecture:** New feature folder `lib/features/petty_cash/` (data, application, presentation) on the existing
`/api/v1/branch-wallet/{user-performance,cash-handovers}` endpoints. Riverpod providers load one view model; three
pages plus one form page reuse the app's wallet widgets.

**Tech Stack:** Flutter, Riverpod, go_router, Dio via `ApiClient`, `image_picker` via `podImagePickerProvider`.

**Spec:** `docs/superpowers/specs/2026-12-09-petty-cash-mobile-design.md`

## Global Constraints

- No server change. Endpoints, fields and labels exactly as the spec's API table.
- Expense categories in order: PETROL "Petrol / Fuel", REFRESHMENTS "Tea & Refreshments", STATIONERY "Stationery",
  LOCAL_CONVEYANCE "Local Conveyance", REPAIRS "Repairs & Maintenance", UTILITIES "Electricity / Phone", OTHER "Other".
  Instant: PETROL, REFRESHMENTS.
- Modes: CASH "Cash", BANK_DEPOSIT "Bank deposit", UPI "UPI".
- Dates sent as yyyy-MM-dd in IST (`Fmt.apiDate`). Week starts Monday.
- Visible to staff with `session.branchId != null` and not vendor; delivery people included.
- Checks: `flutter analyze --no-pub` clean, `flutter test --no-pub` green, `dart format lib test`.

## Review Focus

1. Payment of a shipment-linked handover: unchecked or failed shipment number must block sending.
2. Lost answer after submit: no duplicate send; message "It may have been sent. Check My Petty Cash before sending again."
3. Approve/Reject buttons only where `canDecide` is true (never own; colleague-only when `toUserId` set).
4. A user with no branch (hub-only) sees the not-placed message, not an error.
5. Old servers: `kind` missing means HANDOVER; `expenses` missing means 0.

---

### Task 1: Data layer

**Files:** Create `lib/features/petty_cash/data/petty_cash_models.dart`, `.../petty_cash_repository.dart`;
Test `test/petty_cash_test.dart`.

**Produces:**
- `class CashRow` (userId, openingOutstanding, cashCollected, handedOver, expenses, closingOutstanding, awaitingApproval; `free` = max(0, closing − awaiting)).
- `class PettyReport` (rows, canApproveHandover, canApproveExpense; `own(userId)`).
- `class DetailRow` (day, at, reference, type, status, amount).
- `class CashHandover` (id, userId, userName, amount, mode, reference, remarks, handoverDate, proofImageUrl, submittedAt, status, kind, category, categoryLabel, decisionRemarks, toUserId, toUserName, shipmentNumber; `isExpense`, `isAuto`).
- `class CashShipment` + `List<CashShipment> cashShipments(List<DetailRow> counter, List<DetailRow> deliveries)` (web rule).
- `DateTime weekStart(DateTime today)`.
- `PettyCashRepository` methods: `report(from,to)`, `details(from,to,userId,metric)`, `handovers(from,to,userId)`, `pending()`, `recipients()`, `shipmentDue(number)`, `uploadProof(bytes,name)`, `submit(Map body)`, `approve(id)`, `reject(id, reason)`.

- [ ] Tests: `cashShipments` maps CASH/PAID → collected, CANCELLED, NOT_PAID, delivered COD/TO_PAY, newest first; `weekStart` Monday; `CashHandover.fromJson` without kind = handover, auto-approved detection; repository paths and query/body.
- [ ] Run, see fail; implement; run, see pass.

### Task 2: State and access

**Files:** Create `lib/features/petty_cash/application/petty_cash_state.dart`.

**Produces:** `enum PettyPeriod {today, week, month}`, `pettyPeriodProvider`, `pettyCashAccessProvider` (bool),
`pettyCashProvider` → `PettyCashView` (row, shipments, handovers, expenses, pending, report), `bool canDecide(CashHandover, String me, PettyReport)`, `refreshPettyCash(ref)`.

- [ ] Tests: canDecide rules (own → false; toUserId → only that user; expense → canApproveExpense; handover → canApproveHandover).

### Task 3: My Petty Cash page, routes, drawer, dashboard

**Files:** Create `presentation/my_petty_cash_page.dart`, `presentation/petty_cash_widgets.dart`; modify `lib/router.dart`, `lib/features/shell/app_drawer.dart`, `lib/features/dashboard/presentation/dashboard_page.dart`.

- [ ] Widget tests: page shows cash in hand, free amount, tiles, activity rows; "2 waiting for you" card only with decidable items; drawer shows "My Petty Cash" for a delivery person; hub-only user sees not-placed message.

### Task 4: Handover and expense form

**Files:** Create `presentation/cash_entry_page.dart` (`CashEntryPage(kind)`).

- [ ] Widget tests: handover prefilled with free amount; branch desk needs a photo; colleague does not; shipment check raises amount and failed check blocks send; expense Other needs a note; instant category says "Save expense" and toast "Expense saved and approved."; submit body fields; lost answer shows "may have been sent" text and a retry reuses the uploaded URL.

### Task 5: Waiting for approval page

**Files:** Create `presentation/approvals_page.dart`.

- [ ] Widget tests: only decidable items get buttons; approve calls `/approve` after confirm; reject needs a reason and posts it; list reloads.

### Task 6: Verify

- [ ] `dart format lib test`, `flutter analyze --no-pub`, full `flutter test --no-pub`; run on the emulator against dev.
