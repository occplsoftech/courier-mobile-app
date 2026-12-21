import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme/app_theme.dart';
import 'features/pod/application/pod_resume.dart';
import 'features/push/application/push_setup.dart';
import 'router.dart';

class BranchOpsApp extends ConsumerWidget {
  const BranchOpsApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(podResumeProvider);
    ref.watch(pushSetupProvider);
    return MaterialApp.router(
      title: 'Saarthi',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: rootMessengerKey,
      theme: AppTheme.light(),
      routerConfig: ref.watch(routerProvider),
    );
  }
}
