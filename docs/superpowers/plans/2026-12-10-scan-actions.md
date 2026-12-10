# Scan, then act — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Scan button in the bottom bar for every user; after a scan or typed number a sheet shows the shipment and only the actions this user may take on it.

**Architecture:** A pure rule function maps (who, shipment, rider DRS check) to actions. A flow function scans, looks the shipment up with existing calls, and shows a result sheet whose buttons route to existing screens, which now accept a pre-filled number. The shell gains a bar for delivery people.

**Tech Stack:** Flutter, Riverpod, go_router, flutter_test widget tests with `pumpSignedInApp` + `FakeAdapter`.

**Spec:** `docs/superpowers/specs/2026-12-10-scan-actions-design.md`

## Global Constraints

- App only; no server change. Existing endpoints: `shipmentRepository.byAwb(String)`, `GET /api/v1/me/drs/check` via `myWorkRepository.checkSelfDrs(String)` (riders only).
- A delivery person may open only `/home /attendance /drs/run /drs/self /pod /petty-cash /shipments/*` (router guard): his "Track" opens `/shipments/:id`, labelled "Open shipment".
- Copy: buttons "Deliver", "Not delivered", "Take on my DRS", "Add to a DRS", "In-scan", "View POD", "Track", "Open shipment", "Scan again"; scanner action "Type no.".
- Run: `~/development/flutter/bin/flutter test --no-pub --timeout 60s`, `flutter analyze --no-pub`, `dart format lib test`.

## Review Focus

- Number not found: sheet "No shipment with this number" + Scan again, no crash. (Task 2 test)
- Network error on lookup: sheet shows the error message + Scan again. (Task 2 test)
- Rider check call fails but shipment found: fall back to Open shipment only, with the error as reason. (Task 1 test: `check == null` rider case)
- Office user without SHIPMENT_READ but with quick in-scan: Scan still offers Quick In-scan (old choice sheet). (Task 3 test)
- Off-duty rider taps Deliver: existing router redirect explains duty; no crash. (covered by router; no new test)

---

### Task 1: Rules

**Files:** Create `lib/features/scan/scan_actions.dart`; Test `test/scan_actions_test.dart`

**Interfaces — Produces:**
- `enum ScanAction { deliver, notDelivered, takeOnMyDrs, addToDrs, inScan, viewPod, track, openShipment }`
- `({List<ScanAction> actions, String? reason}) decideScanActions({required bool rider, required String status, required bool atMyBranch, SelfDrsCheck? check, required bool canInScan, required bool canMakeDrs})`

Rules (from spec):
- Rider: `DELIVERED` → [viewPod]. `check.mine && status == OUT_FOR_DELIVERY` → [deliver, notDelivered]. `check.ok` → [takeOnMyDrs]. Else [openShipment], reason `check?.reason`.
- Office: `DELIVERED` → [viewPod, track]. `DISPATCHED && canInScan` → [inScan, track]. `{IN_SCAN, BOOKED}.contains(status) && atMyBranch && canMakeDrs` → [addToDrs, track]. Else [track].

- [ ] Step 1: tests, one per rule row above plus `rider, check: null, status IN_SCAN` → [openShipment]. Assert exact action lists and reason.
- [ ] Step 2: run, expect FAIL (missing file).
- [ ] Step 3: implement.
- [ ] Step 4: run, PASS. Commit `feat(scan): rules for what a scan may do`.

### Task 2: Scan flow and result sheet

**Files:** Create `lib/features/scan/scan_and_act.dart`; Modify `lib/core/widgets/scanner_page.dart` (typing); Test `test/scan_and_act_test.dart`

**Interfaces:**
- Consumes Task 1.
- Produces `final shipmentScannerProvider = Provider<Future<String?> Function(BuildContext)>` (default `(c) => ScannerPage.scan(c, typing: true)`), and `Future<void> scanAndAct(BuildContext context, WidgetRef ref)`.
- `ScannerPage.scan(context, {String title, bool typing = false})`: when `typing`, AppBar action "Type no." opens a dialog with a field + "Find"; pops the typed value.

Flow: scan → `byAwb` → if rider, `checkSelfDrs(number)` (failure → `check = null`, reason = message) → `atMyBranch = currentLocationId == session.operatingBranchId` → sheet: number (bold), receiver name, status pill, reason line (red) if any, action buttons (first filled, rest outlined), "Scan again" text button. Haptic: medium if first action is not track/openShipment, else vibrate.
Buttons: deliver → `/pod?shipmentId=id`; notDelivered → `recordFailedDelivery(context, ref, shipmentId:, shipmentNo:)`; takeOnMyDrs → `/drs/self?number=N`; addToDrs → `/drs/new?awb=N`; inScan → `/quick-scan/in?code=N`; viewPod / openShipment → `/shipments/id`; track → `openTracking(context, N)`.

- [ ] Step 1: widget tests (override `shipmentScannerProvider` to return a code; fake server): rider on own DRS sees Deliver + Not delivered, Deliver opens POD for that id; rider free at branch sees Take on my DRS; rider other DRS sees reason + Open shipment; office DISPATCHED sees In-scan; not found → "No shipment with this number"; network error → its message; Scan again re-scans.
- [ ] Step 2: run, FAIL. Step 3: implement. Step 4: PASS. Commit `feat(scan): scan a shipment and act on it`.

### Task 3: Bottom bar

**Files:** Modify `lib/features/shell/app_shell.dart`, `lib/features/shell/scan_menu.dart`; Test `test/scan_and_act_test.dart`

- Delivery person: bar with destinations Home and Scan (Scan icon = round gradient button look); tapping Scan → `scanAndAct`.
- `ScanChoice.find` becomes title "Scan a shipment", subtitle "See it and what you can do"; its case calls `scanAndAct`. Rider choices = [find] only. One choice → straight to it (existing).
- [ ] Step 1: tests: rider home shows Scan in the bottom bar and tapping it runs the scan flow; office Scan with two choices shows "Scan a shipment" first; office with only in-scan access still gets Quick In-scan.
- [ ] Step 2: FAIL. Step 3: implement. Step 4: PASS + existing shell tests green. Commit `feat(shell): Scan in the bottom bar for delivery people too`.

### Task 4: Pre-filled targets

**Files:** Modify `lib/router.dart`, `make_my_drs_page.dart` (`initialNumber`), `new_drs_page.dart` (`initialAwb`), `quick_scan_page.dart` (`initialCode`); Tests in their existing test files.

- `/drs/self?number=` → `MakeMyDrsPage(initialNumber:)` adds it after first frame.
- `/drs/new?awb=` → `NewDrsPage(initialAwb:)` runs its add-by-AWB after load.
- `/quick-scan/in?code=` → `QuickScanPage(initialCode:)` counts it as if scanned.
- [ ] Step 1: one test each: opening the route with the param shows the shipment added / counted. Step 2: FAIL. Step 3: implement. Step 4: PASS. Commit `feat(scan): open DRS and in-scan screens with the scanned number`.

### Finish

- [ ] Full suite, analyze, format; final self-review of the branch; commit locally only (no push/PR/APK without the user).
