import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/i18n/i18n.dart';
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
      // Date and time pickers, Copy/Paste and the like come from Flutter in the same language.
      locale: ref.watch(languageProvider).locale,
      supportedLocales: [for (final l in AppLanguage.values) l.locale],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      routerConfig: ref.watch(routerProvider),
    );
  }
}
