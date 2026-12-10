import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../router.dart';
import '../../auth/application/auth_controller.dart';
import '../../duty/application/duty_controller.dart';
import '../data/pod_draft.dart';

/// Android may close the app while the camera is open for a POD photo. On the next start, once the person is signed
/// in (and on duty, for a delivery person), this reopens the POD page for that shipment, which restores the draft
/// and the photo. Checks once per app start; watched by the app root.
final podResumeProvider = Provider<void>((ref) {
  var checked = false;
  final router = ref.read(routerProvider);

  Future<void> check() async {
    if (checked || !ref.mounted) return;
    final session = ref.read(sessionProvider);
    if (session == null) return;
    if (session.isDeliveryPerson && ref.read(dutyControllerProvider) is! OnDuty) return;
    // Wait until the router has left the startup / login screens.
    final at = router.routerDelegate.currentConfiguration.uri.path;
    if (at.isEmpty || at == '/startup' || at == '/login' || at == '/no-branch') return;
    checked = true;
    try {
      final draft = await ref.read(podDraftStoreProvider).read(userId: session.userId);
      if (draft == null || !ref.mounted) return;
      unawaited(
        router.push(
          '/pod?shipmentId=${Uri.encodeQueryComponent(draft.shipmentId)}&resume=1${draft.afterDelivery ? '&after=1' : ''}',
        ),
      );
    } catch (_) {
      // No saved draft can be read: nothing to resume.
    }
  }

  void onRoute() => unawaited(check());
  router.routerDelegate.addListener(onRoute);
  ref.onDispose(() => router.routerDelegate.removeListener(onRoute));
  ref.listen(authControllerProvider, (_, _) => onRoute());
  ref.listen(dutyControllerProvider, (_, _) => onRoute());
  Future.microtask(onRoute);
});
