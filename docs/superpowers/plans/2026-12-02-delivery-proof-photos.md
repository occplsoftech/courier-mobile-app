# Delivery Proof Photos Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On the app's POD screen, alongside the required POD photo, delivery people (and other staff) can take up to 5
optional, stamped proof photos per delivery attempt; the server stores them with their capture fields, and the web shows
them on the shipment.

**Architecture:** courier-service stores proof photos as `ShipmentAsset(POD, "PROOF")` rows, with new capture columns on
`shipment_asset`, behind two endpoints next to the POD verification endpoints. The Flutter POD page gets a "Proof photos"
section that reuses the existing capture path (fresh fix, off-thread stamp, progress). courier-web's POD card lists them.

**Tech Stack:** Java 21 / Spring Boot 3 / Flyway / MySQL 8; Flutter 3.47.7 + Riverpod + Dio; Angular + Vitest.

**Spec:** `docs/superpowers/specs/2026-12-01-delivery-proof-photos-design.md` (this repo).

## Global Constraints

- Branch `feat/proof-photos` in each repo, from `main` (which already has delivery-person Release 1).
- Proof photos are optional. They never satisfy the POD rule and never change `podPhotoUrl`.
- Camera only for delivery people. Each photo is stamped and stored with `capturedAt` (required), `latitude`,
  `longitude`, `accuracyM`, `locationAvailable`.
- At most **5** proof photos per delivery attempt, meaning uploaded after the current dispatch. A 6th gets exactly:
  `Up to 5 proof photos per delivery.`
- Section title, exactly: `Proof photos (optional, up to 5)`. Button: `Add photo`.
- No delete or replace of an uploaded proof photo. No proof photos in the "Could not deliver" flow.
- Migration: next free number when built (latest is V209 today). Forward-only, nullable columns only.
- Commit messages end with a blank line then `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- No Docker on this Mac: service unit tests only, and migrations are checked by reading.

## Review Focus

1. **Another person's shipment, or one not out for delivery:** a delivery person uploading a proof photo for someone
   else's shipment gets 404; any upload to a shipment that is not `OUT_FOR_DELIVERY` is refused (Task 1 tests
   `proofForOthersShipment404`, `proofWhenNotOutForDelivery`).
2. **The 6th photo, and a re-dispatch:** the 6th photo in one attempt is refused. After undelivered and out-for-delivery
   again, the count starts at 0 (Task 1 tests `sixthProofRefused`, `countResetsAfterRedispatch`).
3. **Proof photos must not count as POD:** a delivery person with only proof photos and no POD is still refused at
   deliver (Task 1 test `proofPhotosDoNotSatisfyPod`).
4. **Upload fails mid-way on mobile data:** the thumbnail shows failed, with a Retry button that re-sends the same
   stamped bytes and capture fields, not a new photo (Task 2 test `failedProofRetry`).
5. **Deliver tapped while proof photos are still uploading:** the app asks
   `Deliver without the remaining proof photos?` before delivering (Task 2 test `deliverWhileProofUploading`).

---

## Task 1: courier-service — proof-photo storage and endpoints

**Files:**
- Create: `src/main/resources/db/migration/V210__shipment_asset_capture_fields.sql` (or the next free number). It adds
  these columns to `shipment_asset`, all nullable: `captured_at DATETIME(6)`, `latitude DECIMAL(9,6)`,
  `longitude DECIMAL(9,6)`, `accuracy_m INT`, `location_available BOOLEAN`. Check the table name in its creating
  migration.
- Modify: `modules/shipment/domain/ShipmentAsset.java` (add the fields).
- Modify: `ShipmentService` / `ShipmentServiceImpl` (`addProofPhoto`, `proofPhotos`).
- Modify: `modules/pod/api/PodVerificationController.java` (two endpoints next to `/pod/verify`).
- Create: the response DTO `ProofPhotoResponse` (in `modules/pod/api/dto` or next to the other POD DTOs).
- Test: `ShipmentServiceImplTest`, and a controller test if the module has that pattern.

**Interfaces:**
- Produces: `POST /api/v1/shipments/{shipmentId}/pod/proof-photos`, multipart.
  - Fields: `photo` (required), `capturedAt` (ISO instant, required), `latitude`, `longitude`, `accuracyM`,
    `locationAvailable`.
  - Returns `List<ProofPhotoResponse>`: this attempt's proof photos, oldest first.
- Produces: `GET /api/v1/shipments/{shipmentId}/pod/proof-photos`. Returns `List<ProofPhotoResponse>`: all proof photos
  of the shipment, newest first.
- `ProofPhotoResponse`: `{id, url, capturedAt, latitude, longitude, accuracyM, locationAvailable, uploadedAt}`.
  - `url` uses the same signed or document link builder the POD photo URL uses.
  - `uploadedAt` is the asset's `createdAt`.
- Service: `List<ShipmentAsset> addProofPhoto(UUID shipmentId, AddProofPhotoCommand c)` and
  `List<ShipmentAsset> proofPhotos(UUID shipmentId)`.
- Rules for `addProofPhoto`:
  - Guarded by `DELIVERY_WRITERS`.
  - Calls `requireOwnDeliveryIfDeliveryPerson` first.
  - The shipment must be `OUT_FOR_DELIVERY`.
  - Counts `PROOF` assets created after `currentDispatchAt(...)`; at 5, throws `BusinessRuleException` with the exact
    message.
  - Stores the file through the existing POD file store, as `uploadPodFile` does, with kind `PROOF`.
  - If `locationAvailable == false`, saves null coordinates.
- Rules for `proofPhotos`: READERS, with own-shipment scoping for delivery people (404), the same as `getAssets`.
- Every check that looks for a POD photo (`kind == "PHOTO"`) must keep ignoring `PROOF`. Confirm `podPhotoUrl` picks
  only `PHOTO`.

- [ ] **Step 1: Write failing tests**
  - `proofPhotoStoredWithCaptureFields`.
  - `proofForOthersShipment404`.
  - `proofWhenNotOutForDelivery`.
  - `sixthProofRefused`: asserts the exact message.
  - `countResetsAfterRedispatch`.
  - `noLocationStoresNullCoords`.
  - `proofPhotosDoNotSatisfyPod`: a delivery person with only PROOF assets and no verification gets the existing POD
    refusal.
  - `podPhotoUrlIgnoresProof`.
  - `proofPhotosListNewestFirstOwnOnly`.
- [ ] **Step 2:** `mvn -q test -Dtest=ShipmentServiceImplTest`. Expected: the new tests FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `mvn -q test` (full). Expected: 0 failures.
- [ ] **Step 5:** Commit `feat(pod): proof photos per delivery attempt, stamped and capped at 5`.

## Task 2: courier-mobile-app — "Proof photos" section on the POD page

**Files:**
- Create: `lib/features/pod/presentation/proof_photos_section.dart`.
- Modify: `lib/features/pod/presentation/pod_page.dart`. Mount the section under the POD photo; Deliver asks before
  proceeding while uploads are pending.
- Modify: `lib/features/pod/data/pod_repository.dart`. Add `addProofPhoto` and `proofPhotos`.
- Test: `test/proof_photos_test.dart`, plus additions to `test/pod_test.dart`.

**Interfaces:**
- Consumes: Task 1 endpoints and `ProofPhotoResponse` JSON.
- Consumes: the existing capture helpers in `lib/features/pod/data/pod_capture.dart` and `pod_page.dart`. Factor the
  shared camera → fresh fix → stamp step into one reusable function or provider, so the POD photo and proof photos use
  the same path. Don't duplicate it.
- Produces: `class ProofPhoto { String id; String url; DateTime capturedAt; double? lat; double? lng; int? accuracyM;
  bool locationAvailable; }`.
- Produces: `PodRepository.addProofPhoto({required String shipmentId, required Uint8List jpeg,
  required PodCapture capture}) → Future<List<ProofPhoto>>`.
- Produces: `PodRepository.proofPhotos(String shipmentId) → Future<List<ProofPhoto>>`.
- Behaviour:
  - The section shows only once a shipment is loaded and it is `OUT_FOR_DELIVERY`.
  - It shows the exact title, a thumbnail row, and an `Add photo` button. The button is disabled at 5 (counting
    uploaded and pending photos) and while any capture is in progress.
  - Each photo is uploaded right away. Its thumbnail shows a spinner while uploading. If the upload fails, the
    thumbnail shows an error icon and `Retry`, which re-sends the same bytes and capture.
  - A delivery person gets the camera only. Other roles may also pick from the gallery, with no stamp and no capture
    fields. If the server requires `capturedAt`, send the pick time with `locationAvailable=false`. Decide this from
    Task 1's contract and say which you did.
  - Deliver with pending or failed proof uploads shows a dialog, `Deliver without the remaining proof photos?`, with
    `Wait` and `Deliver`.
  - A server 400 (the 6th photo) shows its message.

- [ ] **Step 1: Write failing tests**
  - `proof section hidden until out-for-delivery shipment loaded`.
  - `add photo uploads stamped bytes with capture fields`.
  - `add photo disabled at five`.
  - `failedProofRetry`.
  - `deliverWhileProofUploading`.
  - `delivery person has no gallery for proof`.
  - `server 400 message shown`.
- [ ] **Step 2:** `flutter test test/proof_photos_test.dart`. Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `flutter test && flutter analyze`. Expected: all pass, no issues.
- [ ] **Step 5:** Commit `feat(app): proof photos section on the POD page`.

## Task 3: courier-web — proof photos on the shipment POD card

**Files:**
- Modify: the POD card component added in Release 1 (`shipment-pod-card.ts` under `src/app/features/shipment`) and its
  spec.
- Modify: the POD service and model (`pod.model.ts`). Add `ProofPhoto` and `getProofPhotos(shipmentId)`.

**Interfaces:**
- Consumes: `GET /api/v1/shipments/{id}/pod/proof-photos` (Task 1).
- Behaviour:
  - Under the POD photo, a "Proof photos" row of thumbnails, newest first.
  - Clicking one opens it full size, with its capture time and either the OSM map link (same format as the POD) or
    `Location not available`.
  - Hidden when there are none. A load error is swallowed, as the POD card already does.

- [ ] **Step 1:** Write failing specs:
  - `lists proof thumbnails`.
  - `opens full size with time and map link`.
  - `hidden when none`.
- [ ] **Step 2:** `npx ng test --watch=false`. Expected: the new specs FAIL. The 8 known failures (idle-timeout,
  platform-sso, error.interceptor) fail on `main` too.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `npx ng test --watch=false && npx ng build`. Expected: no new failures, and the build is OK.
- [ ] **Step 5:** Commit `feat(shipment): show delivery proof photos on the POD card`.
