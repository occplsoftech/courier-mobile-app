import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/scanner_page.dart';
import '../../../core/widgets/result_animation.dart';
import '../../../core/widgets/state_views.dart';
import '../../auth/application/auth_controller.dart';
import '../../masters/data/masters.dart';
import '../../quick_scan/data/quick_scan_repository.dart';
import '../../shipments/data/shipment_repository.dart';
import '../../shipments/data/shipment_models.dart';
import '../../thc/data/thc_repository.dart';
import '../../thc/presentation/staff_picker.dart';
import '../data/drs_repository.dart';
import 'drs_widgets.dart';
import '../../../core/scan_code.dart';
import '../../documents/document_page.dart';
import '../../documents/document_service.dart';
import '../../../core/widgets/ui.dart';

/// Make a DRS: pick shipments waiting for delivery, assign a delivery partner.
class NewDrsPage extends ConsumerStatefulWidget {
  const NewDrsPage({super.key, this.initialAwb});

  /// Scanned from the bottom-bar Scan: added once the list is in.
  final String? initialAwb;

  @override
  ConsumerState<NewDrsPage> createState() => _NewDrsPageState();
}

class _NewDrsPageState extends ConsumerState<NewDrsPage> {
  DrsSource _source = DrsSource.branch;
  Future<List<ShipmentSummary>>? _ready;
  List<ShipmentSummary> _list = const [];
  final _selected = <String>{};
  final _scan = TextEditingController();
  final _fuel = TextEditingController();
  final _charge = TextEditingController();
  StaffUser? _partner;
  String? _vehicleId;
  String? _otpMasked;
  bool _otpVerified = false;
  bool _otpBusy = false;
  final _otp = TextEditingController();
  bool _submitting = false;
  BulkResult? _result;
  List<ShipmentSummary> _submitted = const [];

  String get _branchId => ref.read(sessionProvider)!.operatingBranchId!;

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.initialAwb case final awb?) {
      _ready!.then((_) => mounted ? _addByAwb(awb) : null, onError: (_) {});
    }
  }

  @override
  void dispose() {
    _scan.dispose();
    _fuel.dispose();
    _charge.dispose();
    _otp.dispose();
    super.dispose();
  }

  void _load() {
    _selected.clear();
    _ready = ref.read(drsRepositoryProvider).readyForDelivery(_branchId, _source).then((l) => _list = l);
    setState(() {});
  }

  /// Adds a scanned or typed parcel. One that was dispatched to this branch but not in-scanned yet is in-scanned
  /// here first (when the user may receive), so a parcel off the truck needs one scan.
  Future<void> _addByAwb(String raw) async {
    final awb = raw.trim();
    _scan.clear();
    if (awb.isEmpty) return;
    final s = _find(awb);
    if (s != null) {
      setState(() => _selected.add(s.id));
      showSuccess(context, '${s.number} added.');
      return;
    }
    final notHere = ApiException(
      ApiErrorKind.validation,
      '$awb is not waiting for delivery here. Receive it first, or check the shipment no.',
    );
    if (_source != DrsSource.branch) {
      showFailure(context, notHere);
      return;
    }
    try {
      final detail = await ref.read(shipmentRepositoryProvider).byAwb(awb);
      if (!mounted) return;
      final found = ShipmentSummary.fromJson(detail.raw);
      if (found.awaitingPickup) {
        // Booked at the customer: it comes in on a pickup sheet, received by package scans only.
        showFailure(
          context,
          ApiException(
            ApiErrorKind.validation,
            found.status == 'BOOKED'
                ? '${found.number} is still at the customer. Bring it in on a Pickup to my hub manifest and receive it first.'
                : '${found.number} is picked up from the customer. Receive it at Manifest Receive by scanning every package label.',
          ),
        );
        return;
      }
      if (localAtBookingBranch(found, bookingBranchId: detail.bookingBranchId, branchId: _branchId)) {
        // Booked here for a local address: this branch delivers it itself, no manifest or in-scan.
        setState(() {
          if (!_list.any((x) => x.id == found.id)) _list = [..._list, found];
          _ready = Future.value(_list);
          _selected.add(found.id);
        });
        showSuccess(context, '${found.number} added (local delivery).');
        return;
      }
      if (!ref.read(quickScanAccessProvider).inScan) {
        showFailure(context, notHere);
        return;
      }
      if (!_inScannable(found.status)) {
        showFailure(
          context,
          _notDispatched.contains(found.status)
              ? ApiException(
                  ApiErrorKind.validation,
                  '${found.number} is not dispatched yet. The sending branch must finalize its manifest first.',
                )
              : notHere,
        );
        return;
      }
      final r = await ref.read(drsRepositoryProvider).inScan(branchId: _branchId, received: [found.trackingNumber]);
      if (!mounted) return;
      final outcome = r.results.firstOrNull;
      if (r.successCount < 1) {
        showFailure(
          context,
          ApiException(
            ApiErrorKind.validation,
            '${found.number} could not be in-scanned here: ${outcome?.message ?? 'refused by the server.'}',
          ),
        );
        return;
      }
      _list = await ref.read(drsRepositoryProvider).readyForDelivery(_branchId, _source);
      if (!mounted) return;
      final added = _find(awb);
      setState(() {
        _ready = Future.value(_list);
        if (added != null) _selected.add(added.id);
      });
      showSuccess(
        context,
        added != null
            ? '${added.number} in-scanned and added.'
            : '${found.number} in-scanned, but it is not on the list for delivery here.',
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      showFailure(
        context,
        e.kind == ApiErrorKind.notFound ? ApiException(ApiErrorKind.notFound, 'No shipment found for $awb.') : e,
      );
    }
  }

  ShipmentSummary? _find(String awb) => _list
      .where((x) => matchesScan(trackingNumber: x.trackingNumber, shipmentNumber: x.shipmentNumber, raw: awb))
      .firstOrNull;

  static bool _inScannable(String status) => status == 'DISPATCHED';

  /// Still at the sending branch: it must be dispatched before anyone can receive it.
  static const _notDispatched = {'BOOKED', 'READY_FOR_MANIFEST', 'MANIFEST_CREATED'};

  Future<void> _pickPartner() async {
    final u = await showModalBottomSheet<StaffUser>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const StaffPickerSheet(hint: 'Search delivery partner'),
    );
    if (u != null && u.id != _partner?.id) {
      setState(() {
        _partner = u;
        _otpMasked = null;
        _otpVerified = false;
        _otp.clear();
      });
    }
  }

  Future<void> _sendOtp() async {
    if (_partner == null) return;
    setState(() => _otpBusy = true);
    try {
      final r = await ref.read(drsRepositoryProvider).requestOtp(_partner!.id);
      if (!mounted) return;
      setState(() => _otpMasked = r.maskedMobile);
      showSuccess(context, 'OTP sent to ${r.maskedMobile}.');
    } on ApiException catch (e) {
      if (mounted) showFailure(context, e);
    } finally {
      if (mounted) setState(() => _otpBusy = false);
    }
  }

  Future<void> _verifyOtp() async {
    if (_partner == null || _otp.text.length != 4) return;
    setState(() => _otpBusy = true);
    try {
      await ref.read(drsRepositoryProvider).verifyOtp(_partner!.id, _otp.text);
      if (mounted) setState(() => _otpVerified = true);
    } on ApiException catch (e) {
      if (mounted) showFailure(context, e);
    } finally {
      if (mounted) setState(() => _otpBusy = false);
    }
  }

  Future<void> _create() async {
    if (_partner == null) {
      showFailure(context, const ApiException(ApiErrorKind.validation, 'Pick the delivery partner.'));
      return;
    }
    final picked = _list.where((s) => _selected.contains(s.id)).toList();
    if (picked.isEmpty || _submitting) return;
    final ok = await confirmAction(
      context,
      title: 'Generate DRS?',
      message: '${picked.length} shipments go out for delivery with ${_partner!.name}.',
      confirmLabel: 'Generate',
    );
    if (!ok || !mounted) return;
    setState(() => _submitting = true);
    try {
      final r = await ref
          .read(drsRepositoryProvider)
          .outForDelivery(
            shipmentIds: picked.map((s) => s.id).toList(),
            deliveryUserId: _partner!.id,
            vehicleId: _vehicleId,
            fuelCost: num.tryParse(_fuel.text.trim()),
            deliveryCharge: num.tryParse(_charge.text.trim()),
          );
      if (mounted) {
        setState(() {
          _result = r;
          _submitted = picked;
        });
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      showSubmitFailure(
        context,
        title: e.outcomeUnknown ? 'Not confirmed' : 'DRS not generated',
        scene: ResultScene.delivery,
        e.outcomeUnknown
            ? const ApiException(
                ApiErrorKind.timeout,
                'The answer from the server was lost. Check Delivery runs before trying again: '
                'shipments already out for delivery cannot be assigned twice.',
              )
            : e,
      );
      _load();
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_result != null) return _ResultPage(result: _result!, submitted: _submitted, partner: _partner!);
    final map = ref.watch(branchNamesProvider).value ?? const <String, Branch>{};
    final atHub = map[ref.watch(sessionProvider)?.operatingBranchId]?.isHub ?? false;
    final vehicles = ref.watch(vehiclesProvider).value ?? const <Vehicle>[];
    final modes = ref.watch(paymentModesProvider).value ?? const <Option>[];
    final picked = _list.where((s) => _selected.contains(s.id)).toList();

    return Scaffold(
      appBar: AppBar(flexibleSpace: const AppBarGradient(), title: const Text('New DRS')),
      body: HeaderBand(
        // At a hub the page starts with a switch, which needs a light background.
        height: atHub ? 0 : 44,
        child: ResponsiveBody(
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (atHub) ...[
                      SegmentedButton<DrsSource>(
                        segments: const [
                          ButtonSegment(value: DrsSource.branch, label: Text('Received here')),
                          ButtonSegment(value: DrsSource.hubDirect, label: Text('Hub direct')),
                        ],
                        selected: {_source},
                        onSelectionChanged: (s) {
                          _source = s.first;
                          _load();
                        },
                      ),
                      const SizedBox(height: 12),
                    ],
                    SectionCard(
                      title: 'Delivery partner',
                      icon: Icons.person_pin_circle_outlined,
                      color: AppColors.orange,
                      children: [
                        Material(
                          color: AppColors.field,
                          borderRadius: BorderRadius.circular(12),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            leading: const IconBadge(Icons.delivery_dining_outlined, color: AppColors.orange),
                            title: Text(_partner?.name ?? 'Pick delivery partner'),
                            subtitle: _partner?.mobile == null ? null : Text(_partner!.mobile!),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: _pickPartner,
                          ),
                        ),
                        if (_partner != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: _otpVerified
                                ? const Row(
                                    children: [
                                      Icon(Icons.verified, color: AppColors.success),
                                      SizedBox(width: 8),
                                      Text('Partner verified by OTP'),
                                    ],
                                  )
                                : Row(
                                    children: [
                                      Expanded(
                                        child: _otpMasked == null
                                            ? const Text(
                                                'Partner OTP (optional)',
                                                style: TextStyle(color: AppColors.textSecondary),
                                              )
                                            : TextField(
                                                controller: _otp,
                                                keyboardType: TextInputType.number,
                                                inputFormatters: [
                                                  FilteringTextInputFormatter.digitsOnly,
                                                  LengthLimitingTextInputFormatter(4),
                                                ],
                                                decoration: InputDecoration(
                                                  labelText: 'OTP sent to $_otpMasked',
                                                  isDense: true,
                                                ),
                                              ),
                                      ),
                                      TextButton(
                                        onPressed: _otpBusy ? null : _sendOtp,
                                        child: Text(_otpMasked == null ? 'Send OTP' : 'Resend'),
                                      ),
                                      if (_otpMasked != null)
                                        FilledButton(
                                          onPressed: _otpBusy ? null : _verifyOtp,
                                          child: const Text('Verify'),
                                        ),
                                    ],
                                  ),
                          ),
                        const SizedBox(height: 10),
                        DropdownButtonFormField<String>(
                          initialValue: _vehicleId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Vehicle (optional)',
                            prefixIcon: Icon(Icons.local_shipping_outlined),
                          ),
                          items: [
                            const DropdownMenuItem<String>(child: Text('None')),
                            for (final v in vehicles) DropdownMenuItem(value: v.id, child: Text(v.label)),
                          ],
                          onChanged: (v) => setState(() => _vehicleId = v),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _fuel,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(labelText: 'Fuel (₹, optional)'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _charge,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: const InputDecoration(labelText: 'Delivery charge (₹, optional)'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    TextField(
                      controller: _scan,
                      onSubmitted: _addByAwb,
                      decoration: scanDecoration(
                        'Scan or type shipment no. to add',
                        onScan: () async {
                          final v = await ScannerPage.scan(context);
                          if (v != null && mounted) await _addByAwb(v);
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                    FutureBuilder<List<ShipmentSummary>>(
                      future: _ready,
                      builder: (context, snap) {
                        if (snap.connectionState != ConnectionState.done) {
                          return const Padding(
                            padding: EdgeInsets.all(24),
                            child: Center(child: CircularProgressIndicator()),
                          );
                        }
                        if (snap.hasError) return ErrorView(error: snap.error!, onRetry: _load);
                        final list = snap.data!;
                        if (list.isEmpty) {
                          return const Padding(
                            padding: EdgeInsets.all(24),
                            child: Text('No shipments are waiting for delivery.', textAlign: TextAlign.center),
                          );
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: SectionTitle(
                                    'Waiting for delivery (${list.length})',
                                    icon: Icons.inventory_2_outlined,
                                    color: AppColors.purple,
                                  ),
                                ),
                                TextButton(
                                  onPressed: () => setState(() {
                                    if (_selected.length == list.length) {
                                      _selected.clear();
                                    } else {
                                      _selected.addAll(list.map((s) => s.id));
                                    }
                                  }),
                                  child: Text(_selected.length == list.length ? 'Clear all' : 'Select all'),
                                ),
                              ],
                            ),
                            for (final s in list)
                              PickTile(
                                selected: _selected.contains(s.id),
                                onChanged: (v) => setState(() => v ? _selected.add(s.id) : _selected.remove(s.id)),
                                title: s.number,
                                color: AppColors.orange,
                                lines: [
                                  Text(
                                    [s.receiverName, s.receiverContact].nonNulls.join(' · '),
                                    style: const TextStyle(fontWeight: FontWeight.w600),
                                  ),
                                  if (collectLabel(
                                        s.paymentModeId,
                                        netAmount: s.netAmount,
                                        codAmount: s.codAmount,
                                        modes: modes,
                                      )
                                      case final c?)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Text(
                                        c,
                                        style: const TextStyle(
                                          color: AppColors.warning,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: FilledButton.icon(
                    onPressed: picked.isEmpty || _submitting ? null : _create,
                    icon: _submitting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                          )
                        : const Icon(Icons.assignment_turned_in_outlined),
                    label: Text(_submitting ? 'Generating…' : 'Generate DRS (${picked.length})'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ResultPage extends ConsumerWidget {
  const _ResultPage({required this.result, required this.submitted, required this.partner});

  final BulkResult result;
  final List<ShipmentSummary> submitted;
  final StaffUser partner;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final failed = result.results.where((o) => !o.success).toList();
    final branchId = ref.watch(sessionProvider)?.operatingBranchId;
    return Scaffold(
      appBar: AppBar(
        flexibleSpace: const AppBarGradient(),
        title: const Text('DRS generated'),
        automaticallyImplyLeading: false,
      ),
      body: ResponsiveBody(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const SizedBox(height: 18),
            ResultSceneView(ResultScene.delivery, ResultKind.ofCounts(ok: result.successCount, failed: failed.length)),
            const SizedBox(height: 26),
            if (result.drsNumber != null) ...[
              const Text(
                'DRS number',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textSecondary),
              ),
              SelectableText(
                result.drsNumber!,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
              ),
            ],
            const SizedBox(height: 8),
            Text(
              '${result.successCount} out for delivery with ${partner.name}'
              '${failed.isEmpty ? '' : ' · ${failed.length} not assigned'}',
              textAlign: TextAlign.center,
            ),
            for (final o in failed)
              ListTile(
                leading: const Icon(Icons.error_outline, color: AppColors.danger),
                title: Text(o.reference),
                subtitle: Text(o.message ?? 'Not assigned'),
              ),
            const SizedBox(height: 16),
            FilledButton(onPressed: () => context.pop(), child: const Text('Done')),
            const SizedBox(height: 8),
            if (result.successCount > 0 && branchId != null)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                onPressed: () => openDocument(
                  context,
                  title: 'DRS ${result.drsNumber ?? ''}',
                  fileName: 'drs-${result.drsNumber ?? 'today'}.pdf',
                  build: () => ref
                      .read(documentServiceProvider)
                      .drs(
                        DrsRun(
                          deliveryUserId: partner.id,
                          deliveryBranchId: branchId,
                          runDate: DateTime.now(),
                          drsNumber: result.drsNumber,
                        ),
                      ),
                ),
                icon: const Icon(Icons.print_outlined),
                label: const Text('Print DRS'),
              ),
          ],
        ),
      ),
    );
  }
}

/// Booked at [branchId] and still there, not on a manifest or routed elsewhere: the booking branch may deliver it
/// itself on a DRS. Same rule as the server's out-for-delivery.
bool localAtBookingBranch(ShipmentSummary s, {required String? bookingBranchId, required String branchId}) {
  bool hereOrUnset(String? id) => id == null || id == branchId;
  return bookingBranchId == branchId &&
      (s.status == 'BOOKED' || s.status == 'READY_FOR_MANIFEST') &&
      s.manifestId == null &&
      hereOrUnset(s.currentLocationId) &&
      hereOrUnset(s.deliveryBranchId) &&
      hereOrUnset(s.nextLocationId);
}
