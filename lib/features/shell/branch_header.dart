import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/config/env.dart';
import '../../core/format.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/ui.dart';
import '../attendance/presentation/attendance_button.dart';
import '../auth/application/auth_controller.dart';
import '../masters/data/masters.dart';
import '../wallet/application/wallet_state.dart';

/// Branch wallet (`GET /api/v1/branch-wallet`: the caller's own branch).
class BranchWallet {
  const BranchWallet({required this.available, this.hold, this.currency});

  final num available;
  final num? hold;
  final String? currency;
}

/// Refreshed by pull-to-refresh on Home and after a booking (prepaid bookings debit it).
/// Delivery people never see the branch wallet, so the endpoint is not called for them.
final branchWalletProvider = FutureProvider<BranchWallet?>((ref) async {
  final userId = ref.watch(sessionProvider.select((s) => s?.userId));
  if (userId == null) return null;
  if (ref.watch(sessionProvider.select((s) => s?.isDeliveryPerson ?? false))) return null;
  return ref
      .watch(apiClientProvider)
      .get(
        '/api/v1/branch-wallet',
        parse: (d) {
          final j = jMap(d);
          final available = jNum(j['availableBalance']);
          return available == null
              ? null
              : BranchWallet(available: available, hold: jNum(j['holdBalance']), currency: jStr(j['currency']));
        },
      );
});

/// "Good morning, Mohan". An account without a name has its e-mail address there, which is not a greeting.
String greeting(DateTime now, String name) {
  final hello = now.hour < 12
      ? 'Good morning'
      : now.hour < 17
      ? 'Good afternoon'
      : 'Good evening';
  final first = name.trim().split(RegExp(r'\s+')).first;
  return first.isEmpty || first.contains('@') ? hello : '$hello, $first';
}

/// Crimson top bar on the main screens: menu button, greeting, branch, attendance, wallet balance.
class BranchHeader extends ConsumerWidget implements PreferredSizeWidget {
  const BranchHeader({super.key});

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight + 12);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final branch = (ref.watch(branchNamesProvider).value ?? const {})[session?.operatingBranchId];
    final wallet = ref.watch(branchWalletProvider);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: DecoratedBox(
        decoration: const BoxDecoration(gradient: brandGradient),
        child: Material(
          type: MaterialType.transparency,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 16, 4),
              child: Row(
                children: [
                  Builder(
                    builder: (context) => IconButton(
                      tooltip: 'Menu',
                      color: Colors.white,
                      icon: const Icon(Icons.menu),
                      onPressed: () => Scaffold.of(context).openDrawer(),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: TwoLineTitle(
                      above: greeting(DateTime.now(), session?.displayName ?? ''),
                      title: branch?.name ?? 'Your branch',
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Large text on a small phone: these shrink, the branch name keeps some room.
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.55),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        children: [
                          AttendanceButton(compact: wallet.isLoading || wallet.value != null),
                          const WalletChip(),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Wallet balance pill. Hidden when the wallet cannot be read (e.g. a hub user without one).
class WalletChip extends ConsumerWidget {
  const WalletChip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wallet = ref.watch(branchWalletProvider);
    return switch (wallet) {
      AsyncData(value: final w?) => Tooltip(
        message: 'Branch wallet: tap to open',
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () {
            ref.invalidate(branchWalletProvider);
            if (ref.read(walletAccessProvider).view) context.push('/wallet');
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.account_balance_wallet_outlined, size: 16, color: AppColors.primaryDark),
                const SizedBox(width: 6),
                Text(
                  Fmt.money(w.available),
                  style: TextStyle(
                    color: w.available < 0 ? AppColors.danger : AppColors.primaryDark,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      AsyncLoading() => const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
      ),
      _ => const SizedBox.shrink(),
    };
  }
}

/// Company logo from the session (a URL on the server), or the company's initials.
class CompanyLogo extends ConsumerWidget {
  const CompanyLogo({super.key, required this.name, this.url, this.size = 36});

  final String name;
  final String? url;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final initials = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).take(2).map((w) => w[0]).join();
    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(size * 0.3)),
      child: Text(
        initials.isEmpty ? 'CS' : initials.toUpperCase(),
        style: TextStyle(color: AppColors.primary, fontWeight: FontWeight.w800, fontSize: size * 0.38),
      ),
    );
    final raw = url;
    if (raw == null || raw.isEmpty) return fallback;
    // A path on our own server needs the base URL and the user's token.
    final sameServer = raw.startsWith('/');
    final full = sameServer ? '${Env.apiBaseUrl}$raw' : raw;
    final token = sameServer ? ref.watch(sessionProvider)?.accessToken : null;
    final headers = token == null ? null : {'Authorization': 'Bearer $token'};
    // Logos may be uploaded as SVG (the server accepts PNG/JPEG/SVG/WEBP/ICO);
    // Image.network cannot draw SVG.
    final isSvg = Uri.tryParse(full)?.path.toLowerCase().endsWith('.svg') ?? false;
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.3),
      child: Container(
        width: size,
        height: size,
        color: AppColors.surface,
        padding: const EdgeInsets.all(2),
        child: isSvg
            ? SvgPicture.network(
                full,
                fit: BoxFit.contain,
                headers: headers,
                placeholderBuilder: (_) => fallback,
                errorBuilder: (_, _, _) => fallback,
              )
            : Image.network(full, fit: BoxFit.contain, headers: headers, errorBuilder: (_, _, _) => fallback),
      ),
    );
  }
}

/// A tab's own title (and tabs), joined to the crimson branch header above it.
PreferredSizeWidget sectionBar(String title, {List<Widget>? actions, PreferredSizeWidget? bottom}) => AppBar(
  flexibleSpace: const AppBarGradient(),
  title: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
  automaticallyImplyLeading: false,
  toolbarHeight: 44,
  actions: actions,
  bottom: bottom,
);

/// Tab bar for [sectionBar].
/// A label too long for its tab (small phone, large text) shrinks instead of being cut off.
TabBar sectionTabs(List<String> labels) => TabBar(
  indicatorWeight: 3,
  labelPadding: const EdgeInsets.symmetric(horizontal: 8),
  tabs: [
    for (final label in labels)
      Tab(
        child: FittedBox(fit: BoxFit.scaleDown, child: Text(label)),
      ),
  ],
);
