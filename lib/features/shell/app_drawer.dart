import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/i18n/language_switch.dart';
import '../../core/auth/permissions.dart';
import '../../core/format.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/state_views.dart';
import '../../core/widgets/ui.dart';
import '../attendance/application/attendance_controller.dart';
import '../auth/application/auth_controller.dart';
import '../booking/presentation/quick_booking_page.dart';
import '../duty/application/duty_controller.dart';
import '../masters/data/masters.dart';
import '../petty_cash/application/petty_cash_state.dart';
import 'branch_header.dart';
import '../wallet/application/wallet_state.dart';
import '../vendor/data/vendor_repository.dart';

class _Item {
  const _Item(
    this.title,
    this.icon,
    this.route, {
    this.permission,
    this.tab = false,
    this.color = AppColors.primary,
    this.vendor = true,
    this.roles,
  });

  final String title;
  final IconData icon;
  final String route;
  final String? permission;

  /// Only these roles see it (with [permission]); null = every role.
  final Set<String>? roles;
  final Color color;

  /// A bottom-bar tab: switched to with go(), not pushed.
  final bool tab;

  /// Shown to a vendor login too. Vendors only collect and deliver (web: PARTNER_OPERATIONS).
  final bool vendor;
}

/// Same items and order as the web app's Operations menu, filtered by permission. Booking is named Cash Booking,
/// as on the Home tiles.
const _operations = [
  _Item(
    'Cash Booking',
    Icons.add_box_outlined,
    '/bookings/new',
    permission: Permissions.shipmentCreate,
    color: AppColors.primary,
  ),
  _Item(
    'Quick Booking',
    Icons.bolt,
    '/bookings/quick',
    permission: Permissions.shipmentCreate,
    roles: quickBookingRoles,
    color: AppColors.amber,
    vendor: false,
  ),
  _Item(
    'Shipment Search',
    Icons.search,
    '/bookings',
    permission: Permissions.shipmentRead,
    tab: true,
    color: AppColors.cyan,
  ),
  _Item('Track Shipment', Icons.my_location, '/track', permission: Permissions.shipmentRead, color: AppColors.pink),
  _Item(
    'Manifest Create',
    Icons.playlist_add_check_outlined,
    '/loading-sheets',
    permission: Permissions.manifestRead,
    tab: true,
    color: AppColors.purple,
    vendor: false,
  ),
  _Item(
    'Manifest Finalize',
    Icons.local_shipping_outlined,
    '/thc',
    permission: Permissions.manifestDispatch,
    color: AppColors.indigo,
    vendor: false,
  ),
  _Item(
    'Manifest Receive (In-scan)',
    Icons.move_to_inbox_outlined,
    '/delivery',
    permission: Permissions.manifestRead,
    tab: true,
    color: AppColors.teal,
  ),
  _Item(
    'Generate DRS',
    Icons.assignment_ind_outlined,
    '/drs/new',
    permission: Permissions.deliveryAssign,
    color: AppColors.orange,
  ),
  _Item('Delivery', Icons.delivery_dining_outlined, '/delivery?tab=runs', tab: true, color: AppColors.orange),
  _Item(
    'Upload POD',
    Icons.photo_camera_outlined,
    '/pod',
    permission: Permissions.deliveryUpload,
    color: AppColors.green,
  ),
];

/// Left side menu: a floating white panel 12px off the screen edges, each job with the icon colour it has on Home.
/// Brand on crimson on top, the menu (scrolls inside the panel), and the
/// signed-in user, wallet and Sign out pinned at the bottom.
class AppDrawer extends ConsumerWidget {
  const AppDrawer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    final branch = (ref.watch(branchNamesProvider).value ?? const {})[session?.operatingBranchId];
    final wallet = ref.watch(branchWalletProvider).value;
    final location = GoRouterState.of(context).matchedLocation;
    bool can(String? p) => p == null || (session?.can(p) ?? false);
    final walletAccess = ref.watch(walletAccessProvider);
    final deliveryPerson = session?.isDeliveryPerson ?? false;
    final vendor = !deliveryPerson && ref.watch(isVendorProvider);
    final attendance = ref.watch(attendanceControllerProvider.select((s) => s.me != null));
    final screen = MediaQuery.sizeOf(context).width;
    // On a short screen the menu needs the room; branch and wallet are in the page header too.
    final short = MediaQuery.sizeOf(context).height < 700;
    final panelWidth = (screen * 0.84).clamp(0.0, 288.0);

    void go(String route, {bool tab = false}) {
      Navigator.of(context).pop();
      tab ? context.go(route) : context.push(route);
    }

    final petty = ref.watch(pettyCashAccessProvider);
    final finance = [
      if (petty) ('My Petty Cash', Icons.payments_outlined, '/petty-cash', AppColors.purple),
      if (walletAccess.view) ...[
        ('Branch Wallet', Icons.account_balance_wallet_outlined, '/wallet', AppColors.green),
        if (walletAccess.recharge) ('Recharge Wallet', Icons.add_card, '/wallet/recharge', AppColors.orange),
        ('Wallet Transactions', Icons.receipt_long_outlined, '/wallet/transactions', AppColors.indigo),
        ('Top-up Requests', Icons.fact_check_outlined, '/wallet/topup-requests', AppColors.purple),
        if (walletAccess.rechargeReport)
          ('Recharge Report', Icons.assessment_outlined, '/wallet/recharge-report', AppColors.cyan),
      ],
    ];

    return Drawer(
      width: panelWidth + 12,
      backgroundColor: Colors.transparent,
      elevation: 0,
      shape: const RoundedRectangleBorder(),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 0, 12),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(28),
              boxShadow: const [BoxShadow(color: AppColors.shadow, blurRadius: 40, offset: Offset(0, 10))],
            ),
            child: Material(
              type: MaterialType.transparency,
              borderRadius: BorderRadius.circular(28),
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.fromLTRB(14, 18, 14, 18),
                    decoration: const BoxDecoration(gradient: brandGradient),
                    child: _Brand(name: session?.companyName ?? 'Saarthi', logoUrl: session?.companyLogo),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: ListView(
                              padding: const EdgeInsets.only(top: 12),
                              children: [
                                _Pill(
                                  title: 'Dashboard',
                                  icon: Icons.dashboard_outlined,
                                  active: location == '/home',
                                  onTap: () => go('/home', tab: true),
                                ),
                                if (attendance)
                                  _Pill(
                                    title: 'Attendance',
                                    icon: Icons.schedule,
                                    color: AppColors.green,
                                    onTap: () => go('/attendance'),
                                  ),
                                if (vendor) ...[
                                  const _Heading('Vendor'),
                                  _Pill(
                                    title: 'Pickup Requests',
                                    icon: Icons.inventory_2_outlined,
                                    color: AppColors.indigo,
                                    active: location == '/pickups',
                                    onTap: () => go('/pickups', tab: true),
                                  ),
                                  _Pill(
                                    title: 'Earnings & Billing',
                                    icon: Icons.payments_outlined,
                                    color: AppColors.amber,
                                    active: location == '/vendor/earnings',
                                    onTap: () => go('/vendor/earnings'),
                                  ),
                                ],
                                const _Heading('Operations'),
                                for (final item in _operations.where(
                                  // A delivery person's app is Home, their run and POD capture: nothing else is reachable.
                                  (i) => deliveryPerson
                                      ? i.route == '/pod' && can(i.permission)
                                      : can(i.permission) &&
                                            (!vendor || i.vendor) &&
                                            (i.roles == null || (session?.roles.any(i.roles!.contains) ?? false)),
                                ))
                                  _Pill(
                                    title: item.title,
                                    icon: item.icon,
                                    color: item.color,
                                    active:
                                        item.tab &&
                                        location == item.route &&
                                        item.title != 'Manifest Receive (In-scan)',
                                    onTap: () => go(item.route, tab: item.tab),
                                  ),
                                if (petty && deliveryPerson)
                                  _Pill(
                                    title: 'My Petty Cash',
                                    icon: Icons.payments_outlined,
                                    color: AppColors.purple,
                                    active: location == '/petty-cash',
                                    onTap: () => go('/petty-cash'),
                                  ),
                                if (finance.isNotEmpty && !deliveryPerson) ...[
                                  const _Heading('Finance'),
                                  for (final (title, icon, route, color) in finance)
                                    _Pill(
                                      title: title,
                                      icon: icon,
                                      color: color,
                                      active: location == route,
                                      onTap: () => go(route),
                                    ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          _UserCard(
                            name: session?.displayName ?? '',
                            role: session?.roles.map(_roleLabel).firstOrNull,
                            branch: short ? null : branch?.label,
                            email: short ? null : session?.email,
                            wallet: short || wallet == null ? null : Fmt.money(wallet.available),
                          ),
                          const SizedBox(height: 6),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 10),
                            child: Row(
                              children: [
                                IconBadge(Icons.translate, color: AppColors.indigo, size: 32),
                                SizedBox(width: 12),
                                Expanded(
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerRight,
                                    child: LanguageSwitch(),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          _Pill(
                            title: 'Sign out',
                            icon: Icons.logout,
                            color: AppColors.neutral,
                            onTap: () async {
                              // On duty: end it while the token is still valid, so the server stops expecting points.
                              if (ref.read(dutyControllerProvider) is OnDuty) {
                                final ok = await confirmAction(
                                  context,
                                  title: 'End duty and sign out?',
                                  message: 'Location sharing stops and you will need your password to sign in again.',
                                  confirmLabel: 'End duty and sign out',
                                );
                                if (!ok) return;
                                final ended = await ref.read(dutyControllerProvider.notifier).end();
                                if (!ended) {
                                  if (!context.mounted) return;
                                  final anyway = await confirmAction(
                                    context,
                                    title: 'Duty not closed on the server',
                                    message:
                                        'Location sharing has stopped on this phone, but the server could not be reached. '
                                        'Your duty will be closed when you next sign in.',
                                    confirmLabel: 'Sign out anyway',
                                  );
                                  if (!anyway) return;
                                }
                                await ref.read(authControllerProvider.notifier).logout();
                                return;
                              }
                              final ok = await confirmAction(
                                context,
                                title: 'Sign out?',
                                message: 'You will need your password to sign in again.',
                                confirmLabel: 'Sign out',
                              );
                              if (ok) await ref.read(authControllerProvider.notifier).logout();
                            },
                          ),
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

/// Company logo on a white square (10px corners), or initials on a white circle.
class _Brand extends StatelessWidget {
  const _Brand({required this.name, this.logoUrl});

  final String name;
  final String? logoUrl;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: Row(
      children: [
        if (logoUrl != null && logoUrl!.isNotEmpty)
          Container(
            width: 38,
            height: 38,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(10)),
            child: CompanyLogo(name: name, url: logoUrl, size: 32),
          )
        else
          Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: const BoxDecoration(color: AppColors.surface, shape: BoxShape.circle),
            child: Text(
              _initials(name),
              style: const TextStyle(color: AppColors.primaryDark, fontWeight: FontWeight.w800, fontSize: 15),
            ),
          ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    ),
  );
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
    child: Text(
      text.toUpperCase(),
      style: const TextStyle(
        color: AppColors.textPrimary,
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 11.5 * 0.12,
      ),
    ),
  );
}

/// One menu item: a full-width pill. The active item is the only tinted pill.
class _Pill extends StatefulWidget {
  const _Pill({
    required this.title,
    required this.icon,
    required this.onTap,
    this.active = false,
    this.color = AppColors.primary,
  });

  final String title;
  final IconData icon;
  final VoidCallback onTap;
  final bool active;
  final Color color;

  @override
  State<_Pill> createState() => _PillState();
}

class _PillState extends State<_Pill> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final fg = widget.active ? AppColors.primaryDark : AppColors.textPrimary;
    final pill = StadiumBorder();
    return Padding(
      padding: EdgeInsets.zero,
      child: DecoratedBox(
        // Visible keyboard focus: 2px indigo ring, 2px outside the pill.
        decoration: ShapeDecoration(
          shape: StadiumBorder(side: BorderSide(color: _focused ? AppColors.focusRing : Colors.transparent, width: 2)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: DecoratedBox(
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(999)),
            child: Material(
              color: widget.active ? AppColors.tint(AppColors.primary) : Colors.transparent,
              shape: pill,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                customBorder: pill,
                onTap: widget.onTap,
                onFocusChange: (f) => setState(() => _focused = f),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 46),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        IconBadge(widget.icon, color: widget.color, size: 32),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            widget.title,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: fg, fontSize: 15, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Signed-in user, branch and wallet, pinned above Sign out.
class _UserCard extends StatelessWidget {
  const _UserCard({required this.name, this.role, this.branch, this.email, this.wallet});

  final String name;
  final String? role;
  final String? branch;
  final String? email;
  final String? wallet;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(color: AppColors.field, borderRadius: BorderRadius.circular(20)),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: const BoxDecoration(color: Color(0xFFFFE3EA), shape: BoxShape.circle),
              child: Text(
                _initials(name),
                style: const TextStyle(color: AppColors.primaryDark, fontWeight: FontWeight.w800, fontSize: 14),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                  if (role != null)
                    Text(
                      role!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: AppColors.textPrimary, fontSize: 12),
                    ),
                ],
              ),
            ),
          ],
        ),
        if (branch != null) _Line(Icons.store_outlined, branch!),
        if (email != null && email!.isNotEmpty) _Line(Icons.mail_outline, email!),
        if (wallet != null) _Line(Icons.account_balance_wallet_outlined, 'Wallet $wallet', bold: true),
      ],
    ),
  );
}

class _Line extends StatelessWidget {
  const _Line(this.icon, this.text, {this.bold = false});

  final IconData icon;
  final String text;
  final bool bold;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      children: [
        Icon(icon, size: 16, color: AppColors.textPrimary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 13,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ],
    ),
  );
}

String _initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  return (parts.first[0] + (parts.length > 1 ? parts.last[0] : '')).toUpperCase();
}

/// BRANCH_MANAGER -> Branch Manager.
String _roleLabel(String role) =>
    role.split('_').where((w) => w.isNotEmpty).map((w) => w[0] + w.substring(1).toLowerCase()).join(' ');
