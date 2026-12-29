import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import 'app.dart';
import 'core/i18n/i18n.dart';
import 'core/network/auth_interceptor.dart';
import 'features/auth/application/auth_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Marathi pickers with the digits the rest of the app uses, so a typed date is understood too.
  DateFormat.useNativeDigitsByDefaultFor('mr', false);
  final language = await savedLanguage();
  runApp(
    ProviderScope(
      // Failed requests are retried by the user (Retry / pull to refresh), never silently.
      retry: (_, _) => null,
      overrides: [
        tokenSourceProvider.overrideWith((ref) => ref.watch(authControllerProvider.notifier)),
        initialLanguageProvider.overrideWithValue(language),
      ],
      child: const BranchOpsApp(),
    ),
  );
}
