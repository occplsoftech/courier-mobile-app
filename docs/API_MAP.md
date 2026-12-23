# API map — courier-service for the Branch Operations app

Source: `occplsoftech/courier-service` `main` (read 2026-10-23), controllers and DTO records.
Also compared with `itshubhamrk-eng/courier-management-backend` (`backend/`, 2026-10-23): every endpoint and DTO
field listed here is the same in both; the only differences are customer-portal endpoints and three extra
`CustomerResponse` fields in courier-service, none used by the app.
To check against the live Swagger (`/v3/api-docs`) once a dev server URL is available.

## Common shapes

Every response is wrapped:

```
ApiResponse<T> { success, message, data: T, errorCode, errors: [FieldError], timestamp, path, requestId }
PageResponse<T> { content: [T], page, size, totalElements, totalPages, first, last, hasNext }
```

- Auth header: `Authorization: Bearer <accessToken>`.
- IDs are UUIDs. Money and weight are `BigDecimal` (send as string or number, read as string to keep precision).
- Show `message` and `errors[]` from the server as-is on validation failures; log `requestId`, never tokens.

## 1. Auth (`/api/v1/auth`)

| Method | Path | Body | Returns |
|---|---|---|---|
| POST | `/login` | `LoginRequest { companyId?, companyCode?, email, password, rememberMe, deviceId, deviceName }` | `LoginResponse` |
| POST | `/refresh` | `{ refreshToken }` | `LoginResponse` (refresh token rotates every use) |
| POST | `/logout` | `{ refreshToken, allDevices }` | — |
| GET | `/me` | — | `CurrentUserResponse { id, companyId, email, displayName, phone, status, roles, companyName, companyLogo }` |
| POST | `/change-password`, `/forgot-password` | | |

`LoginResponse { accessToken, refreshToken, tokenType, expiresIn (≈900 s), refreshExpiresIn (≈7 d), sessionId,
userId, companyId, email, displayName, roles[], permissions[], branchId, hubId, companyName, companyLogo }`

- Branch and permissions come from **LoginResponse**, not `/me` (`/me` has no `branchId` / `permissions`).
  Store them with the session and reload on every refresh.
- Branch isolation is enforced by the server from the token; the app never sends another branch's ID except in
  pickers the server provides.

## 2. Dashboard

| Method | Path | Returns |
|---|---|---|
| GET | `/api/v1/dashboard/summary` | `DashboardSummaryResponse { statistics, recentShipments, recentActivity, companyOverview, branchOverview, charts }` |
| GET | `/api/v1/shipments/summary` | `ShipmentSummaryStatsResponse` (filters as query) |
| GET | `/api/v1/manifests/summary` | `ManifestSummaryStatsResponse` |
| GET | `/api/v1/shipment-movement/drs?from&to&deliveryBranchId` | `[DrsSummaryResponse]` |
| GET | `/api/v1/pod/pending-review` | `[PodVerificationResponse]` |

`statistics { todayShipments, todayBookings, delivered, inTransit, pending, pendingDelivery, todayCollection, … }`
`branchOverview { pipeline[], readyForManifest, manifestsAwaitingDispatch, pendingDelivery, delayedShipments, podOverview, rejectedPods[], toPayAwaitingDelivery, inScanPending }`

Card → source:

| Card | Source |
|---|---|
| Today's bookings | `statistics.todayBookings` |
| Pending loading sheets | `branchOverview.readyForManifest` |
| Generated loading sheets | `manifests/summary` (status `CREATED`) |
| Pending dispatches | `branchOverview.manifestsAwaitingDispatch` |
| Generated THC | `manifests/summary` (status `DISPATCHED`) |
| Pending DRS | `branchOverview.pendingDelivery` / `inScanPending` — confirm |
| Out for delivery | `shipments/summary` or `pipeline` stage `OUT_FOR_DELIVERY` |
| Delivered | `statistics.delivered` |
| Pending POD | `branchOverview.podOverview` — confirm fields |

## 3. Booking

| Method | Path | Notes |
|---|---|---|
| GET | `/api/v1/customers?…` | `PageResponse<CustomerSummaryResponse>` (id, customerCode, customerType, displayName, mobile, defaultPaymentMode) |
| GET | `/api/v1/customers/{id}` and `/{id}/addresses` | `CustomerAddressResponse` (ids for state/district/city/area/pincode, addressLine1/2, isDefaultPickup/Delivery) |
| GET | `/api/v1/global-masters/pincodes/lookup/{code}` | serviceability + area for a pincode |
| GET | `/api/v1/master/service-types` | paged |
| GET | `/api/v1/master/payment-modes` | paged, `cashOnDelivery` filter |
| GET | `/api/v1/branches/directory` | all active branches for pickers |
| POST | `/api/v1/shipments/preview` | Old backend only (`courier-management-backend`). courier-service answers 405, so the booking summary falls back to `/pricing/calculate` + `/district-level-freight/calculate` and shows an estimate |
| POST | `/api/v1/shipments` | `CreateShipmentRequest` → `ShipmentResponse` (`shipmentNumber`, `trackingNumber` = AWB) |
| GET | `/api/v1/shipments/{id}`, `/{id}/charges`, `/{id}/items` | detail |
| GET | `/api/v1/shipments?…` | `PageResponse<ShipmentSummaryResponse>` |
| POST | `/api/v1/shipments/{id}/cancel?remarks=` | |

`CreateShipmentRequest` key fields: `bookingBranchId, pickupPincode, deliveryPincode, sender*/receiver*
(name, address, contact), serviceTypeId, packageTypeId, paymentModeId, shipmentType (DOCUMENT|NON_DOCUMENT|CARGO),
numberOfPackages, actualWeight, length, width, height, items[], declaredValue, invoiceValue, ewayBill,
deliveryType (DOOR|OFFICE), deliveryBranchId, destinationAreaId, businessCustomerId, flowType (STANDARD|MSRTC)`.

## 4. Tracking

| Method | Path | Returns |
|---|---|---|
| GET | `/api/v1/shipments/track/{trackingNumber}` | `ShipmentResponse` (AWB lookup; used after every scan) |
| GET | `/api/v1/shipments/{id}/timeline` | step list, completed/pending with time and user |
| GET | `/api/v1/shipments/{id}/history` | `[ShipmentStatusHistoryResponse { status, previousStatus, remarks, branchId, manifestId, vehicleId, changedBy, changedAt }]` |
| GET | `/api/v1/shipments/{id}/delivery-run` | DRS the shipment is on, or null |
| GET | `ShipmentResponse.undelivered` | courier-service has no attempt list: `undelivered { attempts, reason, reasonLabel, note, at, open, returnDue }` on the shipment is the last failed attempt and the count. `returnDue` at 3 attempts; staff return it, nothing returns by itself |
| GET | `/api/v1/shipments/{id}/pod/verification` | POD photo, signature, status |
| GET | `/api/v1/hub-operations/exceptions?…` | hold / misroute / damaged / short / missing |

`ShipmentStatus`: `BOOKED, READY_FOR_MANIFEST, MANIFEST_CREATED, DISPATCHED, IN_SCAN, OUT_FOR_DELIVERY, DELIVERED, RETURNED, CANCELLED`.
`ShipmentExceptionType`: `MISSING, DAMAGED, SHORT, WRONG_DESTINATION, MISROUTED, ON_HOLD`.

## 5. Loading sheet (= manifest)

| Method | Path | Notes |
|---|---|---|
| GET | `/api/v1/manifests?status&bookingBranchId&deliveryBranchId&search&flowType` | `PageResponse<ManifestResponse>` |
| GET | `/api/v1/manifests/eligible-destinations?bookingBranchId=` | `[String]` next branch / hub |
| POST | `/api/v1/manifests` | `CreateManifestRequest { bookingBranchId, deliveryBranchId, deliveryMode (BRANCH_DELIVERY\|DIRECT_COMPANY_DELIVERY), destinationCity, shipmentIds[], remarks, hubTransfer, flowType }` |
| GET | `/api/v1/manifests/{id}`, `/{id}/shipments` | detail + shipment list |
| DELETE | `/api/v1/manifests/{id}/shipments/{shipmentId}` | remove one |
| POST | `/api/v1/hub-operations/out-scan` | `{ manifestId, hubBranchId, trackingNumbers[] }` → per-AWB `{ reference, success, message }` |

`ManifestResponse { id, manifestNumber, bookingBranchId, deliveryBranchId, deliveryMode, destinationCity, vehicleId,
driverUserId, status (CREATED|DISPATCHED|COMPLETED), dispatchedAt, departureTime, fuelCost, driverAdvance,
tollAmount, otherAmount, shipmentCount, totalWeight, totalPackages, version }`

Eligible shipments (as the web Loading Sheet page): `GET /api/v1/shipments?currentLocationId=<branch>&status=BOOKED&status=READY_FOR_MANIFEST&flowType=STANDARD`
plus `unassignedDeliveryBranch=true` for To branch, or `nextLocationId=<branch>` for Next stop (hub only).
Create sends `hubTransfer=true` when the chosen branch is a hub. `eligible-destinations` is not used by the web page and not used here.

## 6. THC (= dispatch of a manifest)

| Method | Path | Body |
|---|---|---|
| GET | `/api/v1/vehicles?activeOnly=true` | `[VehicleResponse]` |
| POST | `/api/v1/vehicles/unverified` | `{ vehicleNumber }` → `VehicleResponse`: the existing vehicle with that number, or a new one saved with `verified=false` |
| POST | `/api/v1/shipment-movement/dispatch-otp/request` | `{ manifestId, driverUserId }` |
| POST | `/api/v1/shipment-movement/dispatch-otp/verify` | `{ manifestId, driverUserId, otp }` |
| POST | `/api/v1/shipment-movement/dispatch` | `{ manifestId, vehicleId, driverUserId, departureTime, fuelCost, driverAdvance, tollAmount, otherAmount }` → `DispatchManifestResponse` |

Server moves manifest `CREATED → DISPATCHED`, so a second dispatch is rejected ("already been dispatched").
The THC number is the manifest number (as on the web Trip Hire Challan page). Driver OTP is optional on web and here.
When the sheet's booking branch is a HUB, every shipment must first be out-scanned
(`POST /api/v1/hub-operations/out-scan`, `{manifestId, hubBranchId, trackingNumbers}`), or dispatch fails with
"has shipments that have not been out-scanned yet". Drivers come from `GET /api/v1/users?status=ACTIVE` (see G4).

## 7. DRS

| Method | Path | Body / params |
|---|---|---|
| POST | `/api/v1/shipment-movement/out-for-delivery` | `{ shipmentIds[], deliveryUserId, vehicleId, fuelCost, deliveryCharge }` → `BulkMovementResponse { results[], successCount, failureCount, drsNumber }` |
| GET | `/api/v1/shipment-movement/drs?from&to&deliveryBranchId` | `[DrsSummaryResponse { deliveryUserId, runDate, drsNumber, shipmentCount, deliveredCount, pendingCount, failedCount }]` |
| GET | `/api/v1/shipment-movement/drs/detail?deliveryUserId&deliveryBranchId&runDate` | `DrsDetailResponse { drsNumber, shipments[] }` |

Eligible shipments (as the web Out For Delivery page): `deliveryBranchId=<branch>&status=IN_SCAN`; at a hub, hub direct:
`currentLocationId=<hub>&unassignedDeliveryBranch=true&status=READY_FOR_MANIFEST`. In-scan, out-for-delivery and deliver need
role COMPANY_ADMIN, BRANCH_MANAGER or OPERATOR on the server.

Receiving (before DRS): incoming THCs `GET /api/v1/manifests?status=DISPATCHED&deliveryBranchId=<branch>`, then
`POST /api/v1/shipment-movement/in-scan` `{receivingBranchId, trackingNumbers[], manifestNumber, missingTrackingNumbers[], remarks, photoUrl}`
→ per-AWB results + `shortageTicketNumber`. The server refuses a shipment that is not DISPATCHED, so a repeat cannot double-receive.

## 8. POD and delivery

| Method | Path | Body |
|---|---|---|
| POST | `/api/v1/shipment-movement/{shipmentId}/pod-upload` | multipart `file`, `kind` = `PHOTO`\|`SIGNATURE` → `{ url }` (upload only, no status change) |
| POST | `/api/v1/shipment-movement/delivery-otp/request` / `/verify` | `{ deliveryUserId }` / OTP |
| POST | `/api/v1/shipment-movement/deliver` | `{ shipmentId, receiverName, remarks, otp, signatureUrl, photoUrl }` → `ShipmentResponse` (status change) |
| POST | `/api/v1/shipment-movement/{shipmentId}/undelivered` | `{ reason (RECEIVER_NOT_AVAILABLE\|ADDRESS_INCORRECT\|REFUSED\|PREMISES_CLOSED\|RESCHEDULE_REQUESTED\|COD_NOT_READY\|CUSTOMER_INSTRUCTION\|HOLD\|MISROUTE\|NO_SERVICE\|SHIFTED\|OTHER), note (≤255, required for OTHER) }` → `ShipmentResponse` (now IN_SCAN, with `undelivered`). OUT_FOR_DELIVERY only. Not idempotent: after a lost answer the app re-reads the shipment |
| POST | `/api/v1/pod/company-upload/{shipmentId}` | multipart `photo`, `signature?`, `receiverName`, `deliveryDate`, `deliveredBy`, `podDate`, `podTime`, `status` (DELIVERED\|NOT_DELIVERED\|RETURNED\|RTO), `remark` |
| GET | `/api/v1/shipments/{shipmentId}/pod/verification` | `PodVerificationResponse` |

Flow in the app (same as the web delivery page): `POST /shipments/{id}/pod/verify` (multipart `photo`, `signature?`,
`receiverName`, `awbNumber`, `shipmentNumber`, `deliveryDateTime`) → `PodVerificationResponse` (always PENDING for a branch;
PASS / FAIL after company review) → `POST /shipment-movement/deliver` `{shipmentId, receiverName, remarks}` → show the
returned status. Each verify call stores a new POD row, so the app reads `GET /shipments/{id}/pod/verification` first and
reuses a PENDING / PASS one. Verify and deliver need COMPANY_ADMIN, BRANCH_MANAGER or OPERATOR.

## 9. Documents

| Method | Path |
|---|---|
| GET | `/api/v1/shipments/{id}/documents` |
| POST | `/api/v1/shipments/{id}/documents` |

No PDF endpoint for label, loading sheet, THC or DRS. See `API_GAPS.md`.

## 10. Attendance and duty (`/api/v1/me`, added 2026-12-08)

| Method | Path | Body / query | Returns |
|---|---|---|---|
| GET | `/me/attendance` | `month=yyyy-MM` (default: this month) | own month, totals, the open In; 403 for anyone who is not company staff. Since V241 also `shiftEnd`, each day's `earlyMinutes` and `overtimeMinutes`, and totals `early` and `overtimeMinutes` (all optional) |
| POST | `/me/duty/start` | optional `{latitude, longitude, accuracyM, address, source: APP}` | the open session (In; Start duty for a delivery person) |
| POST | `/me/duty/end` | the same, plus `sessionId` and `at` | the closed session, or no data when none was open |
| GET | `/attendance` | `from`, `to`, `page`, `size` | staff totals and rows; needs `ATTENDANCE_READ` |
| POST | `/me/locations` | `{points: [...]}`, 1 to 100 | `{accepted, dropped}`; any company staff member who is In (2026-12-09), 409 NOT_ON_DUTY when not |

- Out works without internet: it is kept per user and sent later with its session and the time it was pressed. `at` is
  left out when it goes at once, so the server's clock counts.
- A missing location never blocks In or Out.
- Staff who are not delivery people share their position from In to Out once they accepted the notice on this phone
  (`duty.notice.<userId>`); the app resumes it when reopened while In, also after an In on the website.
