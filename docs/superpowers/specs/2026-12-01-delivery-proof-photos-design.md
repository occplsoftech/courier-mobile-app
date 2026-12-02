# Delivery proof photos — short design

Date: 2026-12-01. Builds on Release 1 of the delivery person feature
(`2026-12-01-delivery-person-design.md`), now live on the dev server.

## Intent

The owner wants the delivery person's POD screen in the app to have two parts:
- **POD photo:** the existing single photo, required before delivering.
- **Proof photos:** a new section where the delivery person can take several photos, for example the parcel at the door,
  a damaged box, or the receiver's ID.

These are extra evidence for disputes; they don't replace the POD.

## Owner decisions (2026-12-01)

- **Optional:** proof photos are optional. The POD photo stays the only requirement for delivering.
- **Camera only, stamped:** like the POD, proof photos come from the camera only, with no gallery. Each photo gets the
  same burned-in stamp (date, time, GPS or "Location not available", tracking number) and its capture fields are stored.
- **At most 5** proof photos per delivery attempt.

## Approaches

| | Where proof photos are stored | Trade-off |
|---|---|---|
| **A (chosen)** | `shipment_asset` rows (`asset_type = POD`, `kind = PROOF`), with new nullable capture columns on `shipment_asset` | Reuses the asset store and document links already used for POD photos; one migration |
| B | A new `pod_proof_photo` table | Cleaner separation, but duplicates storage, links and access checks that the asset path already has |

A is my call: proof photos are POD-type assets, and the asset path already serves and scopes them.

## Design

**courier-service**
- New migration (number after the latest at build time). It adds these nullable columns to `shipment_asset`:
  `captured_at DATETIME(6)`, `latitude DECIMAL(9,6)`, `longitude DECIMAL(9,6)`, `accuracy_m INT` and
  `location_available BOOLEAN`.
- `POST /api/v1/shipments/{id}/pod/proof-photos`, multipart: `photo` plus `capturedAt` (required),
  `latitude`, `longitude`, `accuracyM`, `locationAvailable`.
  - Allowed for `DELIVERY_WRITERS`. A delivery person can use it only on their own shipment (404 otherwise), the same
    as POD upload.
  - The shipment must be `OUT_FOR_DELIVERY`.
  - At most 5 `PROOF` photos uploaded since the current dispatch (the same "current dispatch" time the POD rule uses).
    A 6th is refused: "Up to 5 proof photos per delivery."
  - Stored through the existing POD file store as `ShipmentAsset(POD, PROOF)` with the capture fields.
  - The response is the list of this attempt's proof photos: `{id, url, capturedAt, latitude, longitude, accuracyM,
    locationAvailable}`.
- `GET /api/v1/shipments/{id}/pod/proof-photos`: every proof photo of the shipment, newest first, in the same item
  shape plus `uploadedAt`. It uses the own-shipment scoping for delivery people.
- Proof photos never satisfy the POD rule. `POD/PHOTO` checks ignore `kind = PROOF`, and `podPhotoUrl` keeps showing
  the POD photo, not a proof photo.

**courier-mobile-app (POD page)**
- Below the POD photo, add a section **"Proof photos (optional, up to 5)"** with a row of thumbnails and an
  **Add photo** camera button.
- Each photo goes through the same capture path as the POD:
  - a fresh GPS fix, or the warm-up fix if it is under 2 minutes old;
  - the stamp, added off the UI thread;
  - the "Getting location… / Stamping photo…" progress, with the buttons locked.
- Each photo uploads as soon as it is taken, and its thumbnail shows uploading, done, or failed with a **Retry** button.
- The **Add photo** button is disabled at 5, and the section is hidden until the shipment is loaded.
- Proof photos don't block **Deliver**. If uploads are still running, Deliver waits for them or asks "Deliver without
  the remaining proof photos?".
- Other roles see the same section; a camera photo is stamped, and the gallery is allowed as it is for their POD.

**courier-web (shipment POD card)**
- Show the proof photos as thumbnails under the POD photo. Each one opens full size, with its capture time and either
  a map link or "Location not available".

## Not doing

- Deleting or replacing a proof photo once uploaded. It is evidence, so a mistaken photo stays, and a better one can be
  added while under the limit.
- Proof photos for the failed-delivery ("Could not deliver") flow.

## Left to the builder

- Thumbnail layout, and whether uploads run in parallel or one by one.
- Whether the 5-photo count is checked with a query or a counter.
- Tests at each layer, and the migration number.
