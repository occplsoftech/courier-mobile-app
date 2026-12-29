import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/app_theme.dart';
import 'i18n.dart';
import 'material.dart';

/// English | मराठी: changes the whole app at once and is remembered on this phone.
class LanguageSwitch extends ConsumerWidget {
  const LanguageSwitch({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chosen = ref.watch(languageProvider);
    return Material(
      color: AppColors.surface,
      shape: const StadiumBorder(side: BorderSide(color: AppColors.primary)),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final language in AppLanguage.values)
              Semantics(
                selected: language == chosen,
                button: true,
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: () => ref.read(languageProvider.notifier).choose(language),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44, minWidth: 76),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      color: language == chosen ? AppColors.primary : null,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      language.name,
                      style: TextStyle(
                        color: language == chosen ? Colors.white : AppColors.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
