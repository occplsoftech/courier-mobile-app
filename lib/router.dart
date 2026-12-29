import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/auth/permissions.dart';
import 'features/petty_cash/presentation/approvals_page.dart';
import 'features/petty_cash/presentation/cash_entry_page.dart';
import 'features/petty_cash/presentation/my_petty_cash_page.dart';
import 'features/attendance/presentation/attendance_page.dart';
import 'features/auth/application/auth_controller.dart';
import 'features/auth/data/session.dart';
import 'features/auth/presentation/login_page.dart';
import 'features/auth/presentation/startup_pages.dart';
import 'features/booking/presentation/booking_done_page.dart';
import 'features/booking/presentation/booking_page.dart';
import 'features/booking/presentation/quick_booking_page.dart';
import 'features/dashboard/presentation/dashboard_page.dart';
import 'features/drs/presentation/delivery_page.dart';
import 'features/drs/presentation/drs_run_page.dart';
import 'features/drs/presentation/make_my_drs_page.dart';
import 'features/drs/presentation/new_drs_page.dart';
import 'features/drs/presentation/receive_page.dart';
import 'features/duty/application/duty_controller.dart';
import 'features/loading_sheet/presentation/loading_sheet_detail_page.dart';
import 'features/loading_sheet/presentation/loading_sheets_page.dart';
import 'features/loading_sheet/presentation/new_loading_sheet_page.dart';
import 'features/pod/presentation/pod_page.dart';
import 'features/quick_scan/presentation/quick_scan_page.dart';
import 'features/shell/app_shell.dart';
import 'features/shipments/presentation/bookings_list_page.dart';
import 'features/dashboard/presentation/paid_not_delivered_page.dart';
import 'features/shipments/presentation/shipment_detail_page.dart';
import 'features/thc/presentation/thc_page.dart';
import 'features/tracking/presentation/track_page.dart';
import 'features/wallet/presentation/recharge_report_page.dart';
import 'features/wallet/presentation/topup_pages.dart';
import 'features/wallet/presentation/wallet_page.dart';
import 'features/wallet/presentation/wallet_recharge_page.dart';
import 'features/wallet/presentation/wallet_transactions_page.dart';
import 'features/vendor/presentation/earnings_page.dart';
import 'features/vendor/presentation/pickups_page.dart';

/// Screens that need a permission. The server checks every call anyway; this
/// keeps users from landing on a screen whose actions would all be refused.
const _routePermissions = {
  '/bookings/new': Permissions.shipmentCreate,
  '/bookings/quick': Permissions.shipmentCreate,
  '/bookings/done': Permissions.shipmentCreate,
  '/bookings': Permissions.shipmentRead,
  '/shipments': Permissions.shipmentRead,
  '/track': Permissions.shipmentRead,
  '/loading-sheets/new': Permissions.manifestCreate,
  '/loading-sheets': Permissions.manifestRead,
  '/thc': Permissions.manifestDispatch,
  '/drs/new': Permissions.deliveryAssign,
  '/receive': Permissions.manifestRead,
  '/pod': Permissions.deliveryUpload,
};

/// A delivery person's whole app: Home, attendance, their run, a shipment, and POD capture.
/// Failed-attempt recording is a sheet on the run page, not a route.
const _deliveryPersonRoutes = ['/home', '/attendance', '/drs/run', '/drs/self', '/pod', '/petty-cash'];

/// Release 2: a delivery person opens a run or POD only while on duty. A POD for a shipment he already
/// delivered (`/pod?after=1`) is paperwork, not a delivery: it may be uploaded off duty.
/// Booking, for a delivery person who has been given the booking permission: a cash booking (paid to him, handed
/// over to the branch manager like his delivery cash) or a credit client's parcel.
const _deliveryPersonBookingRoutes = ['/bookings/new', '/bookings/quick', '/bookings/done'];

const _onDutyRoutes = ['/drs/run', '/drs/self', '/pod'];

/// App-wide messenger, so a redirect can explain itself.
final rootMessengerKey = GlobalKey<ScaffoldMessengerState>();

bool _allowed(Session session, String location) {
  if (session.isDeliveryPerson) {
    if (_deliveryPersonBookingRoutes.contains(location)) return session.can(Permissions.shipmentCreate);
    return _deliveryPersonRoutes.contains(location) ||
        location.startsWith('/shipments/') ||
        location.startsWith('/petty-cash/');
  }
  // A booking operator holds no POD permission but may deliver a parcel from its page.
  if (location == '/pod' && session.canDeliverFromAnyStatus) return true;
  // Make my DRS is the delivery boy's own; office staff make a DRS on New DRS.
  if (location == '/drs/self') return false;
  for (final e in _routePermissions.entries) {
    if (location == e.key || location.startsWith('${e.key}/')) return session.can(e.value);
  }
  return true;
}

String _offDutyHome() {
  WidgetsBinding.instance.addPostFrameCallback(
    (_) => rootMessengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text(dutyRequiredMessage))),
  );
  return '/home';
}

final routerProvider = Provider<GoRouter>((ref) {
  // Re-run redirects whenever the auth state changes (login, logout, expiry).
  final authChanges = ValueNotifier<AuthState>(ref.read(authControllerProvider));
  ref.listen(authControllerProvider, (_, next) => authChanges.value = next);
  ref.onDispose(authChanges.dispose);
  // Also re-check when going on or off duty (not on every fix): leaving duty closes an open run or POD.
  final onDuty = ValueNotifier<bool>(ref.read(dutyControllerProvider) is OnDuty);
  ref.listen(dutyControllerProvider, (_, next) => onDuty.value = next is OnDuty);
  ref.onDispose(onDuty.dispose);

  final router = GoRouter(
    initialLocation: '/home',
    refreshListenable: Listenable.merge([authChanges, onDuty]),
    redirect: (context, state) {
      final auth = authChanges.value;
      final at = state.matchedLocation;
      return switch (auth) {
        AuthRestoring() || AuthRestoreFailed() => at == '/startup' ? null : '/startup',
        AuthSignedOut() => at == '/login' ? null : '/login',
        AuthSignedIn(:final session) when session.operatingBranchId == null => at == '/no-branch' ? null : '/no-branch',
        AuthSignedIn(:final session) when !_allowed(session, at) => '/home',
        AuthSignedIn(:final session)
            when session.isDeliveryPerson &&
                _onDutyRoutes.contains(at) &&
                !(at == '/pod' && state.uri.queryParameters['after'] == '1') &&
                !onDuty.value =>
          _offDutyHome(),
        AuthSignedIn() => (at == '/login' || at == '/startup' || at == '/no-branch') ? '/home' : null,
      };
    },
    routes: [
      GoRoute(path: '/startup', builder: (_, _) => const StartupPage()),
      GoRoute(path: '/login', builder: (_, _) => const LoginPage()),
      GoRoute(path: '/no-branch', builder: (_, _) => const NoBranchPage()),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => AppShell(shell: shell),
        branches: [
          StatefulShellBranch(
            routes: [GoRoute(path: '/home', builder: (_, _) => const DashboardPage())],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/bookings', builder: (_, _) => const BookingsListPage())],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/loading-sheets', builder: (_, _) => const LoadingSheetsPage())],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/delivery',
                builder: (_, state) => DeliveryPage(initialTab: state.uri.queryParameters['tab'] == 'runs' ? 1 : 0),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: '/pickups', builder: (_, _) => const PickupsPage())],
          ),
        ],
      ),
      // Quick-action targets, filled in by later phases.
      GoRoute(path: '/bookings/new', builder: (_, _) => const BookingPage()),
      GoRoute(path: '/bookings/quick', builder: (_, _) => const QuickBookingPage()),
      GoRoute(
        path: '/bookings/done/:id',
        builder: (_, state) => BookingDonePage(shipmentId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/shipments/:id',
        builder: (_, state) => ShipmentDetailPage(shipmentId: state.pathParameters['id']!),
      ),
      GoRoute(path: '/paid-not-delivered', builder: (_, _) => const PaidNotDeliveredPage()),
      GoRoute(
        path: '/track',
        builder: (_, state) => TrackPage(initialAwb: state.uri.queryParameters['awb']),
      ),
      GoRoute(path: '/loading-sheets/new', builder: (_, _) => const NewLoadingSheetPage()),
      GoRoute(
        path: '/loading-sheets/:id',
        builder: (_, state) => LoadingSheetDetailPage(sheetId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/thc',
        builder: (_, state) => ThcPage(manifestId: state.uri.queryParameters['manifestId']),
      ),
      GoRoute(
        path: '/drs/new',
        builder: (_, state) => NewDrsPage(initialAwb: state.uri.queryParameters['awb']),
      ),
      GoRoute(
        path: '/drs/self',
        builder: (_, state) => MakeMyDrsPage(add: state.uri.queryParameters['add']),
      ),
      GoRoute(
        path: '/drs/run',
        builder: (_, state) {
          final q = state.uri.queryParameters;
          return DrsRunPage(
            runKey: (
              user: q['user'],
              coLoader: q['coLoader'],
              vendor: q['vendor'],
              branch: q['branch']!,
              date: q['date']!,
              drs: q['drs'],
            ),
          );
        },
      ),
      GoRoute(
        path: '/receive/:id',
        builder: (_, state) => ReceivePage(manifestId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/pod',
        builder: (_, state) => PodPage(
          shipmentId: state.uri.queryParameters['shipmentId'],
          resume: state.uri.queryParameters['resume'] == '1',
          afterDelivery: state.uri.queryParameters['after'] == '1',
        ),
      ),
      GoRoute(
        path: '/quick-scan/in',
        builder: (_, state) =>
            QuickScanPage(mode: QuickScanMode.inScan, initialCode: state.uri.queryParameters['code']),
      ),
      GoRoute(
        path: '/quick-scan/out',
        builder: (_, _) => const QuickScanPage(mode: QuickScanMode.outScan),
      ),
      GoRoute(path: '/attendance', builder: (_, _) => const AttendancePage()),
      GoRoute(path: '/vendor/earnings', builder: (_, _) => const VendorEarningsPage()),
      GoRoute(path: '/wallet', builder: (_, _) => const WalletPage()),
      GoRoute(path: '/petty-cash', builder: (_, _) => const MyPettyCashPage()),
      GoRoute(path: '/petty-cash/handover', builder: (_, _) => const CashEntryPage(expense: false)),
      GoRoute(path: '/petty-cash/expense', builder: (_, _) => const CashEntryPage(expense: true)),
      GoRoute(path: '/petty-cash/approvals', builder: (_, _) => const PettyApprovalsPage()),
      GoRoute(path: '/wallet/recharge', builder: (_, _) => const WalletRechargePage()),
      GoRoute(path: '/wallet/transactions', builder: (_, _) => const WalletTransactionsPage()),
      GoRoute(path: '/wallet/topup/new', builder: (_, _) => const TopupRequestPage()),
      GoRoute(path: '/wallet/topup-requests', builder: (_, _) => const TopupRequestsPage()),
      GoRoute(path: '/wallet/recharge-report', builder: (_, _) => const RechargeReportPage()),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});
