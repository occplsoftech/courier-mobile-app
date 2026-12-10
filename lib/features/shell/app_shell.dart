import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'app_drawer.dart';
import 'branch_header.dart';
import 'scan_menu.dart';
import '../auth/application/auth_controller.dart';
import '../vendor/data/vendor_repository.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/ui.dart';

/// Main screens: branch header on top, side menu on the left (like the web app),
/// bottom bar for the four most used areas, with Scan in its middle, on every screen size.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.shell});

  final StatefulNavigationShell shell;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  final _scaffold = GlobalKey<ScaffoldState>();
  bool _menuOpen = false;

  // Shell branch indexes (router.dart): home, bookings, manifests, delivery, pickups.
  static const _branchTabs = [0, 1, 2, 3];

  /// A vendor does not create or finalize manifests: its third tab is its pickups.
  static const _vendorTabs = [0, 1, 4, 3];

  @override
  Widget build(BuildContext context) {
    final shell = widget.shell;
    final deliveryPerson = ref.watch(sessionProvider.select((s) => s?.isDeliveryPerson ?? false));
    final vendor = !deliveryPerson && ref.watch(isVendorProvider);
    final tabs = vendor ? _vendorTabs : _branchTabs;
    final selected = tabs.indexOf(shell.currentIndex);
    final destinations = [
      (Icons.home_outlined, Icons.home, 'Home'),
      if (deliveryPerson)
        // Opens the side menu: a third place keeps the round Scan button over its own label.
        (Icons.menu, Icons.menu, 'Menu')
      else ...[
        (Icons.inventory_2_outlined, Icons.inventory_2, 'Bookings'),
        if (vendor)
          (Icons.local_shipping_outlined, Icons.local_shipping, 'Pickups')
        else
          (Icons.list_alt_outlined, Icons.list_alt, 'Manifests'),
        (Icons.delivery_dining_outlined, Icons.delivery_dining, 'Delivery'),
      ],
    ];
    final canScan = ref.watch(scanChoicesProvider).isNotEmpty;
    // Scan sits in the middle of the bar.
    final scanAt = deliveryPerson ? 1 : 2;
    void go(int i) {
      if (canScan && i == scanAt) {
        openScan(context, ref);
        return;
      }
      if (deliveryPerson) {
        if (i > scanAt) _scaffold.currentState?.openDrawer();
        return;
      }
      final tab = tabs[canScan && i > scanAt ? i - 1 : i];
      shell.goBranch(tab, initialLocation: tab == shell.currentIndex);
    }

    // With the keyboard up the docked button would float over the page's fields.
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    final bar = [
      for (final (icon, selectedIcon, label) in destinations)
        NavigationDestination(
          icon: Icon(icon),
          selectedIcon: Icon(selectedIcon),
          label: label,
          // The header's menu button already has the "Menu" tooltip.
          tooltip: deliveryPerson && label == 'Menu' ? '' : null,
        ),
    ];
    if (canScan) {
      // The round button sits over this place; it shows the label and takes taps beside the button.
      bar.insert(scanAt, const NavigationDestination(icon: SizedBox(height: 24), label: 'Scan', tooltip: ''));
    }
    // Android hands Back to the app only when a route asks for it, and an open drawer alone does not: without this,
    // Back with the menu open leaves the app.
    return PopScope(
      canPop: !_menuOpen,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _scaffold.currentState?.closeDrawer();
      },
      child: Scaffold(
        key: _scaffold,
        onDrawerChanged: (open) => setState(() => _menuOpen = open),
        appBar: const BranchHeader(),
        drawer: const AppDrawer(),
        drawerScrimColor: AppColors.scrim,
        body: shell,
        floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
        floatingActionButton: !canScan || typing ? null : _ScanButton(onPressed: () => openScan(context, ref)),
        // Bottom bar on every screen size, tablets included. A delivery person's shell shows Home only:
        // his bar is Home, Scan and the side menu, and without Scan he has no bar.
        bottomNavigationBar: deliveryPerson && !canScan
            ? null
            : MediaQuery.withClampedTextScaling(
                // Five places on a small phone: larger labels would break inside a word.
                maxScaleFactor: 1.1,
                child: NavigationBar(
                  // A screen outside the bar (e.g. Manifests opened from a link) leaves no tab lit.
                  selectedIndex: selected < 0
                      ? 0
                      : canScan && selected >= scanAt
                      ? selected + 1
                      : selected,
                  indicatorColor: selected < 0 ? Colors.transparent : null,
                  onDestinationSelected: go,
                  destinations: bar,
                ),
              ),
      ),
    );
  }
}

class _ScanButton extends StatelessWidget {
  const _ScanButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: 'Scan a parcel',
    child: Material(
      color: Colors.white,
      shape: const CircleBorder(),
      elevation: 6,
      shadowColor: AppColors.primary,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Ink(
          width: 58,
          height: 58,
          decoration: BoxDecoration(gradient: AppColors.gradient(AppColors.primary), shape: BoxShape.circle),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: const Icon(Icons.qr_code_scanner, color: Colors.white, size: 28, semanticLabel: 'Scan a parcel'),
          ),
        ),
      ),
    ),
  );
}

/// Stand-in for screens that arrive in a later phase.
class ComingSoonPage extends StatelessWidget {
  const ComingSoonPage({super.key, required this.title, required this.phase, this.showBack = false});

  final String title;
  final int phase;
  final bool showBack;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(flexibleSpace: const AppBarGradient(), title: Text(title), automaticallyImplyLeading: showBack),
    body: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.construction_outlined, size: 48, color: Colors.black38),
            const SizedBox(height: 12),
            Text('$title arrives in Phase $phase.', textAlign: TextAlign.center),
          ],
        ),
      ),
    ),
  );
}
