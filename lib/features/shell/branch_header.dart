import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/config/env.dart';
import '../../core/format.dart';
import '../../core/network/api_client.dart';
import '../../core/theme/app_theme.dart';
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

/// Top bar on the main screens: a rounded glass bar with a crimson bottom line, so it
/// reads as one system with the crimson side menu. Menu button, company logo and name,
/// branch, wallet balance.
class BranchHeader extends ConsumerWidget implements PreferredSizeWidget {
  const BranchHeader({super.key});

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight + 16);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final branch = (ref.watch(branchNamesProvider).value ?? const {})[session?.operatingBranchId];
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(22),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
              child: Container(
                height: kToolbarHeight + 4,
                decoration: BoxDecoration(
                  color: AppColors.glass,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: AppColors.border),
                ),
                child: Stack(
                  children: [
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: Container(height: 3, color: AppColors.sidebarPillFg),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 10, bottom: 3),
                      child: Row(
                        children: [
                          Builder(
                            builder: (context) => IconButton(
                              tooltip: 'Menu',
                              color: AppColors.textPrimary,
                              icon: const Icon(Icons.menu),
                              onPressed: () => Scaffold.of(context).openDrawer(),
                            ),
                          ),
                          CompanyLogo(name: session?.companyName ?? '', url: session?.companyLogo, size: 34),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  session?.companyName ?? 'Courier Pro',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                                Text(
                                  branch?.label ?? 'Your branch',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          const WalletChip(),
                        ],
                      ),
                    ),
                  ],
                ),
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
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.sidebarPillFg.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.account_balance_wallet_outlined, size: 16, color: AppColors.sidebarPillFg),
                const SizedBox(width: 6),
                Text(
                  Fmt.money(w.available),
                  style: TextStyle(
                    color: w.available < 0 ? AppColors.danger : AppColors.sidebarPillFg,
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
        child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.sidebarPillFg),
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

/// White section bar for a tab's own title (and tabs) under the branch header.
PreferredSizeWidget sectionBar(String title, {List<Widget>? actions, PreferredSizeWidget? bottom}) => AppBar(
  title: Text(
    title,
    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.indigo),
  ),
  automaticallyImplyLeading: false,
  backgroundColor: AppColors.surface,
  foregroundColor: AppColors.textPrimary,
  surfaceTintColor: Colors.transparent,
  toolbarHeight: 48,
  elevation: 0,
  shape: const Border(bottom: BorderSide(color: AppColors.border)),
  actions: actions,
  bottom: bottom,
);

/// Tab bar coloured for [sectionBar].
TabBar sectionTabs(List<Widget> tabs) => TabBar(
  labelColor: AppColors.indigo,
  unselectedLabelColor: AppColors.textSecondary,
  indicatorColor: AppColors.indigo,
  indicatorWeight: 3,
  labelStyle: const TextStyle(fontWeight: FontWeight.w700),
  tabs: tabs,
);
