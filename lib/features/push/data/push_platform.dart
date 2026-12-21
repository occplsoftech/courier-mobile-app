import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// A push notification as the app sees it.
class PushNotice {
  const PushNotice({this.type, this.drsNumber, this.title, this.body});

  /// `DRS_ASSIGNED` for "New DRS assigned".
  final String? type;
  final String? drsNumber;
  final String? title;
  final String? body;

  bool get isDrsAssigned => type == drsAssignedType;

  static const drsAssignedType = 'DRS_ASSIGNED';
}

/// The phone's push service. [init] answers false when push is not set up on this build (no google-services.json, a
/// browser, a test): then nothing else is called.
abstract class PushPlatform {
  Future<bool> init();

  /// Android 13+ / iOS: asks once; later calls return the saved answer.
  Future<void> requestPermission();

  Future<String?> token();

  /// `ANDROID` or `IOS`, as the server stores it.
  String get platformName;

  Stream<String> get tokenRefresh;

  /// Messages arriving while the app is open (Android does not show these by itself).
  Stream<PushNotice> get foreground;

  /// A notification the person tapped (system or local).
  Stream<PushNotice> get opened;

  /// The notification that started the app, if any.
  Future<PushNotice?> initialOpened();

  /// Shows [notice] in the notification shade (foreground messages).
  Future<void> show(PushNotice notice);
}

/// Push off: the browser build, tests.
class DisabledPushPlatform implements PushPlatform {
  const DisabledPushPlatform();

  @override
  Future<bool> init() async => false;

  @override
  Future<void> requestPermission() async {}

  @override
  Future<String?> token() async => null;

  @override
  String get platformName => 'ANDROID';

  @override
  Stream<String> get tokenRefresh => const Stream.empty();

  @override
  Stream<PushNotice> get foreground => const Stream.empty();

  @override
  Stream<PushNotice> get opened => const Stream.empty();

  @override
  Future<PushNotice?> initialOpened() async => null;

  @override
  Future<void> show(PushNotice notice) async {}
}

/// Firebase Cloud Messaging plus local notifications for messages that arrive while the app is open.
class FirebasePushPlatform implements PushPlatform {
  static const _channel = AndroidNotificationChannel(
    'drs_assigned',
    'New DRS',
    description: 'A DRS was assigned to you',
    importance: Importance.high,
  );

  final _local = FlutterLocalNotificationsPlugin();
  final _localTaps = StreamController<PushNotice>.broadcast();
  var _shown = 0;

  @override
  Future<bool> init() async {
    if (kIsWeb) return false;
    try {
      // Reads android/app/google-services.json (ios/Runner/GoogleService-Info.plist); throws when there is none.
      await Firebase.initializeApp();
    } catch (e) {
      debugPrint('Push off: Firebase is not configured ($e)');
      return false;
    }
    try {
      await _local.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
        onDidReceiveNotificationResponse: (r) => _localTaps.add(_fromPayload(r.payload)),
      );
      await _local
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(_channel);
    } catch (e) {
      debugPrint('Local notifications unavailable: $e');
    }
    return true;
  }

  @override
  Future<void> requestPermission() async {
    await FirebaseMessaging.instance.requestPermission();
  }

  @override
  // The classic FCM registration token, which the server sends to (HTTP v1 `message.token`). The newer register() /
  // onRegistered flow needs "registration by FID" switched on in the app; not used yet.
  // ignore: deprecated_member_use
  Future<String?> token() => FirebaseMessaging.instance.getToken();

  @override
  String get platformName => defaultTargetPlatform == TargetPlatform.iOS ? 'IOS' : 'ANDROID';

  @override
  // ignore: deprecated_member_use
  Stream<String> get tokenRefresh => FirebaseMessaging.instance.onTokenRefresh;

  @override
  Stream<PushNotice> get foreground => FirebaseMessaging.onMessage.map(_fromMessage);

  @override
  Stream<PushNotice> get opened =>
      StreamGroupLite.merge([FirebaseMessaging.onMessageOpenedApp.map(_fromMessage), _localTaps.stream]);

  @override
  Future<PushNotice?> initialOpened() async {
    final m = await FirebaseMessaging.instance.getInitialMessage();
    if (m != null) return _fromMessage(m);
    final launch = await _local.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp ?? false) return _fromPayload(launch?.notificationResponse?.payload);
    return null;
  }

  @override
  Future<void> show(PushNotice notice) => _local.show(
    id: _shown++,
    title: notice.title ?? 'Saarthi',
    body: notice.body,
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        _channel.id,
        _channel.name,
        channelDescription: _channel.description,
        importance: Importance.high,
        priority: Priority.high,
      ),
      iOS: const DarwinNotificationDetails(),
    ),
    payload: '${notice.type ?? ''}|${notice.drsNumber ?? ''}',
  );

  static PushNotice _fromMessage(RemoteMessage m) => PushNotice(
    type: m.data['type']?.toString(),
    drsNumber: m.data['drsNumber']?.toString(),
    title: m.notification?.title,
    body: m.notification?.body,
  );

  static PushNotice _fromPayload(String? payload) {
    final parts = (payload ?? '').split('|');
    String? at(int i) => i < parts.length && parts[i].isNotEmpty ? parts[i] : null;
    return PushNotice(type: at(0), drsNumber: at(1));
  }
}

/// Merges broadcast streams (no extra package for one use).
class StreamGroupLite {
  static Stream<T> merge<T>(List<Stream<T>> streams) {
    late StreamController<T> out;
    final subs = <StreamSubscription<T>>[];
    out = StreamController<T>.broadcast(
      onListen: () {
        for (final s in streams) {
          subs.add(s.listen(out.add, onError: out.addError));
        }
      },
      onCancel: () async {
        for (final s in subs) {
          await s.cancel();
        }
        subs.clear();
      },
    );
    return out.stream;
  }
}
