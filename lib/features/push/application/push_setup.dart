import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../router.dart';
import '../../auth/application/auth_controller.dart';
import '../../drs/data/my_deliveries.dart';
import '../../drs/data/my_work_repository.dart';
import '../data/device_token_api.dart';
import '../data/push_platform.dart';
import 'push_registrar.dart';

/// Firebase on phones; off in the browser build. Overridden in tests.
final pushPlatformProvider = Provider<PushPlatform>(
  (ref) => kIsWeb ? const DisabledPushPlatform() : FirebasePushPlatform(),
);

final pushRegistrarProvider = Provider<PushRegistrar>((ref) {
  final registrar = PushRegistrar(ref.watch(pushPlatformProvider), ref.watch(deviceTokenApiProvider));
  ref.onDispose(registrar.dispose);
  return registrar;
});

/// Push notifications for the signed-in user ("New DRS assigned", QA IS019). Watched by the app root.
///
/// - Signed in (also a restored session, or another person): register this phone's token.
/// - A DRS_ASSIGNED message while the app is open: show it and reload the delivery boy's runs and deliveries.
/// - A tapped notification: open the delivery home.
///
/// Nothing happens when Firebase is not configured on this build (no google-services.json).
final pushSetupProvider = Provider<void>((ref) {
  final registrar = ref.read(pushRegistrarProvider);
  final subs = <StreamSubscription<Object?>>[];
  ref.onDispose(() {
    for (final s in subs) {
      unawaited(s.cancel());
    }
  });

  void openHome() {
    if (!ref.mounted || ref.read(sessionProvider) == null) return;
    ref.read(routerProvider).go('/home');
  }

  void refreshRuns() {
    ref.invalidate(myRunsProvider);
    ref.invalidate(myDeliveriesProvider);
  }

  Future<void> listen() async {
    if (!await registrar.ready() || !ref.mounted) return;
    final platform = ref.read(pushPlatformProvider);
    subs.add(
      platform.foreground.listen((notice) {
        if (!notice.isDrsAssigned) return;
        unawaited(platform.show(notice).catchError((Object _) {}));
        refreshRuns();
      }),
    );
    subs.add(
      platform.opened.listen((notice) {
        if (notice.isDrsAssigned) refreshRuns();
        openHome();
      }),
    );
    try {
      final first = await platform.initialOpened();
      if (first != null && ref.mounted) {
        // The router sends a signed-out person to login first; /home is where they land anyway.
        if (first.isDrsAssigned) refreshRuns();
        openHome();
      }
    } catch (_) {
      // No launch notification.
    }
  }

  String? registeredFor;
  void onAuth(AuthState state) {
    final userId = state is AuthSignedIn ? state.session.userId : null;
    if (userId == null || userId == registeredFor) {
      if (state is AuthSignedOut) registeredFor = null;
      return;
    }
    registeredFor = userId;
    unawaited(registrar.signedIn());
  }

  ref.listen<AuthState>(authControllerProvider, (_, next) => onAuth(next));
  unawaited(
    Future.microtask(() async {
      if (!ref.mounted) return;
      onAuth(ref.read(authControllerProvider));
      await listen();
    }),
  );
});
