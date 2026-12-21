# Push notifications (Firebase Cloud Messaging)

The delivery boy's phone gets **"New DRS assigned"** (`DRS… · N shipments`) when the office puts shipments on a DRS
for him (QA IS019). Not for his own "Make my DRS".

Push is **off until Firebase is configured**. Without the files below the app builds and runs exactly as before.

## Turning it on

1. [Firebase console](https://console.firebase.google.com) → Add project (or use the existing one) → **Add app →
   Android**, package name **`com.softech.branch_ops`** (the app's `applicationId`). SHA-1 is not needed for push.
2. Download **`google-services.json`** and put it at **`android/app/google-services.json`**, then commit it (it holds
   no secrets; it only identifies the Firebase project). `android/app/build.gradle.kts` applies the
   `com.google.gms.google-services` plugin only when this file exists.
3. iOS (when an iOS build is added): add an iOS app in the same Firebase project, put `GoogleService-Info.plist` in
   `ios/Runner/`, enable Push Notifications + Background Modes → Remote notifications in Xcode, and upload an APNs key
   (Firebase → Project settings → Cloud Messaging). Without the plist, Firebase start fails quietly and push is off.
4. The server needs the matching service-account key; see the backend's `MEMORY/modules/push-notifications.md`
   (`FCM_CREDENTIALS_FILE`).
5. Build a new APK and install it.

## How it works (`lib/features/push`)

- `push_platform.dart`: `FirebasePushPlatform` starts Firebase in a try/catch (no config = push off), creates the
  Android channel `drs_assigned` ("New DRS", high importance), shows foreground messages with
  `flutter_local_notifications`. The browser build and tests use `DisabledPushPlatform`.
- `push_registrar.dart`: after sign-in (also a restored session) asks for notification permission (Android 13+), gets
  the FCM token and `POST /api/v1/me/devices {token, platform, app: SAARTHI}`; sends it again on token refresh; on logout
  `DELETE /api/v1/me/devices/{token}` before the session ends. Failures are ignored.
- `push_setup.dart` (watched by the app root): a `DRS_ASSIGNED` message while the app is open is shown and reloads
  `myRunsProvider` / `myDeliveriesProvider`; tapping any notification opens `/home` (the delivery home).
- When the app is in the background or closed, Android shows the server's notification itself (channel
  `drs_assigned`, set as the default channel in `AndroidManifest.xml`); tapping it opens the app at `/home`.

## Checking it

Firebase console → Messaging → **Send test message** to the token (debug builds print nothing; read it from the
`user_device_tokens` table), or assign a DRS from the web to a signed-in delivery boy.
