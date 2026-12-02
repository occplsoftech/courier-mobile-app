# Delivery Person Release 1 — Follow-ups Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Close the known gaps left after Release 1 (all recorded in the Release 1 ledger and final review):
- branch-wide reads still open to delivery people;
- an unclear message for a stale POD;
- no office override in the bulk DRS update dialog;
- no failed-attempt count on DRS runs.

**Spec:** `docs/superpowers/specs/2026-12-01-delivery-person-design.md` (Release 1). Anti-goal: "a delivery person sees
only their own work".

## Global Constraints

- Branch `feat/r1-followups` in each repo, from `main`. These don't depend on the unmerged proof-photos or Release 2
  branches. Touch only the files named here, to keep merges simple.
- No migrations.
- Commit messages end with a blank line then `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- No Docker: service unit tests only.

---

## Task 1: courier-service

**Files:** `ManifestServiceImpl` (summary), the hub-operations exceptions service,
`ShipmentServiceImpl` (`requirePod`, `listDrs`, the `dispatch` count path), `ShipmentService.DrsSummary`,
`DrsSummaryResponse`, the mapper, and tests in the matching `*Test` classes.

1. **Deny DELIVERY_PERSON** on the branch-wide reads: `GET /api/v1/manifests/summary` (`ManifestController:97`) and
   the hub-operations exceptions list. Use the same `ForbiddenException` guard as `openReturns`, placed in the
   service. Also sweep for any other branch-wide list or summary GET that delivery people can reach through
   `READERS` or `MANIFEST_READ`, apart from what the app uses: `/manifests` list for `/me/thc` is not used by the app,
   which uses `/me/thc`. Deny those too, and list every one in the report. Don't deny anything the delivery-person
   app screens call. Check those calls in `courier-mobile-app/lib`.
2. **Stale POD message.** In `requirePod`'s delivery-person path:
   - When the latest app-captured, non-FAIL verification exists but was uploaded before the current dispatch, refuse
     with exactly:
     `The POD photo on file is from an earlier delivery attempt. Take a new POD photo for %s.`
     (`%s` is the shipment number.)
   - When there is no POD at all, keep the existing message.
   - Test both.
3. **Dual-role dispatch side effect.** In the controller's dispatch response count (the parked note: the dispatch
   commits, then the response count calls `search`, which now refuses DELIVERY_PERSON, so a user holding both an
   office role and DELIVERY_PERSON gets a 403 after a successful dispatch), compute the count without the
   delivery-person guard, for example with a service method that counts the manifest's shipments directly. Test it.
4. **failedCount on DRS runs.** Add `int failedCount` to `DrsSummary` and `DrsSummaryResponse`: the shipments on that
   run marked undelivered during that run (the undelivered marker on the shipment or assignment that `markUndelivered`
   sets — check which). They are not counted in `pendingCount`. Keep the old short constructors compiling. Test it.
   The app's `DrsRun.fromJson` already reads `failedCount`.

- [ ] Write failing tests → implement → `mvn -q test` (full) green → commit
  `fix(delivery): close remaining delivery-person reads, stale POD message, failed count on runs`.

## Task 2: courier-web — override in the bulk "Update DRS" dialog

**Files:** `src/app/features/shipment-movement/delivery-updation.ts` and its spec.

- In the bulk DRS update dialog, when rows are delivered without a photo, offer the same override fields as the
  single-shipment dialog: a reason select (Phone broken, Upload failed, Other) and a note (required for Other, max
  255).
- The override is applied to every photo-less row in that submit.
- The server ignores it where it isn't needed, as in Release 1.
- Rows with a photo send no override fields.
- The server's error message per row is still shown.
- Reuse `POD_OVERRIDE_REASONS` from the model.

- [ ] Write failing specs:
  - `bulk deliver without photo sends override`
  - `Other needs note`
  - `rows with photo send no override`

  Then implement, run `npx ng test --watch=false` (only the 8 known failures) and `npx ng build`, and commit
  `feat(delivery): office override in the bulk DRS update`.

## Task 3: courier-mobile-app — failed count on run cards

**Files:** `lib/features/drs/presentation/my_work_home.dart` (delivery-person run cards) and the existing run chips in
`drs_widgets.dart` / `delivery_page.dart` if they hide `failedCount`. Tests go in `test/delivery_person_test.dart`.

- Show `n failed` on a run card when `failedCount > 0`, in the same chip style as the delivered and pending chips.
- The branch DRS list already supports it. Check it now shows, since the server sends the field.
- [ ] Write a failing test (`run card shows failed count`), implement, run `flutter test && flutter analyze`, and
  commit `feat(app): show failed attempts on run cards`.
