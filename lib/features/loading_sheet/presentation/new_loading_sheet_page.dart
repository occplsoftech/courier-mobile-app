import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/scanner_page.dart';
import '../../../core/widgets/result_animation.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/status_badge.dart';
import '../../../core/widgets/suggest_field.dart';
import '../../auth/application/auth_controller.dart';
import '../../masters/data/masters.dart';
import '../../shipments/data/shipment_models.dart';
import '../../shipments/data/shipment_repository.dart';
import '../../thc/data/thc_repository.dart';
import '../data/loading_sheet_repository.dart';
import '../../../core/scan_code.dart';
import '../../../core/widgets/ui.dart';

class NewLoadingSheetPage extends ConsumerStatefulWidget {
  const NewLoadingSheetPage({super.key});

  @override
  ConsumerState<NewLoadingSheetPage> createState() => _NewLoadingSheetPageState();
}

class _NewLoadingSheetPageState extends ConsumerState<NewLoadingSheetPage> {
  LoadingMode _mode = LoadingMode.branch;
  String? _destinationId;
  final _selected = <String>{};
  final _scan = TextEditingController();
  final _remarks = TextEditingController();
  final _destination = TextEditingController();
  final _destinationFocus = FocusNode();

  // Pickup to my hub only: optional vehicle and driver.
  String? _vehicleId;
  final _driverName = TextEditingController();
  final _driverMobile = TextEditingController();

  List<ShipmentSummary> _eligible = const [];

  /// All loadable shipments at this branch (next-stop mode only), to offer destinations.
  List<ShipmentSummary> _routed = const [];
  bool _loading = false;
  Object? _error;
  bool _submitting = false;
  int _generation = 0;

  String get _branchId => ref.read(sessionProvider)!.operatingBranchId!;

  @override
  void dispose() {
    _scan.dispose();
    _remarks.dispose();
    _destination.dispose();
    _destinationFocus.dispose();
    _driverName.dispose();
    _driverMobile.dispose();
    super.dispose();
  }

  /// Branches whose name, code, city or pincode contains every typed word.
  List<Branch> _searchBranches(List<Branch> options, String typed) {
    if (_destinationId != null) return const [];
    final words = typed.toLowerCase().split(RegExp(r'[\s,]+')).where((w) => w.isNotEmpty);
    return options.where((b) {
      final text = '${b.name} ${b.code} ${b.city ?? ''} ${b.postalCode ?? ''}'.toLowerCase();
      return words.every(text.contains);
    }).toList();
  }

  void _changeDestination() {
    _destination.clear();
    _setDestination(null);
    _destinationFocus.requestFocus();
  }

  Future<void> _setMode(LoadingMode mode) async {
    _destination.clear();
    setState(() {
      _mode = mode;
      _destinationId = null;
      _selected.clear();
      _eligible = const [];
      _routed = const [];
      _error = null;
    });
    if (mode == LoadingMode.nextStop) await _loadRouted();
    // A pickup sheet always goes to this hub.
    if (mode == LoadingMode.pickup) await _setDestination(_branchId);
  }

  Future<void> _loadRouted() async {
    final generation = ++_generation;
    setState(() => _loading = true);
    try {
      final all = await ref
          .read(loadingSheetRepositoryProvider)
          .eligible(branchId: _branchId, mode: LoadingMode.nextStop);
      if (mounted && generation == _generation) setState(() => _routed = all);
    } catch (e) {
      if (mounted && generation == _generation) setState(() => _error = e);
    } finally {
      if (mounted && generation == _generation) setState(() => _loading = false);
    }
  }

  Future<void> _setDestination(String? id) async {
    final generation = ++_generation;
    setState(() {
      _destinationId = id;
      _selected.clear();
      _eligible = const [];
      _error = null;
      _loading = id != null;
    });
    if (id == null) return;
    try {
      final list = await ref
          .read(loadingSheetRepositoryProvider)
          .eligible(branchId: _branchId, mode: _mode, nextLocationId: _mode == LoadingMode.nextStop ? id : null);
      if (mounted && generation == _generation) setState(() => _eligible = list);
    } catch (e) {
      if (mounted && generation == _generation) setState(() => _error = e);
    } finally {
      if (mounted && generation == _generation) setState(() => _loading = false);
    }
  }

  /// Scanned or typed AWB: select it if eligible, otherwise say why not.
  Future<void> _addByAwb(String raw) async {
    final awb = raw.trim();
    if (awb.isEmpty) return;
    _scan.clear();
    final local = _eligible
        .where((s) => matchesScan(trackingNumber: s.trackingNumber, shipmentNumber: s.shipmentNumber, raw: awb))
        .firstOrNull;
    if (local != null) {
      if (_selected.contains(local.id)) {
        showSuccess(context, '${local.number} is already selected.');
      } else {
        setState(() => _selected.add(local.id));
        showSuccess(context, '${local.number} added.');
      }
      return;
    }
    try {
      final detail = await ref.read(shipmentRepositoryProvider).byAwb(awb);
      if (!mounted) return;
      final s = ShipmentSummary.fromJson(detail.raw);
      final why = loadingIneligibility(s, branchId: _branchId, mode: _mode, destinationId: _destinationId);
      if (why == null && _destinationId != null && !_eligible.any((e) => e.id == s.id)) {
        // Loadable but not in the list: booked after the list was loaded. Add it rather than refuse it.
        setState(() {
          _eligible = [..._eligible, s];
          _selected.add(s.id);
        });
        showSuccess(context, '${s.number} added.');
        return;
      }
      final reason = why ?? 'Not in the eligible list for this destination.';
      showFailure(context, ApiException(ApiErrorKind.validation, '${s.number} cannot be loaded: $reason'));
    } on ApiException catch (e) {
      if (!mounted) return;
      showFailure(
        context,
        e.kind == ApiErrorKind.notFound ? ApiException(ApiErrorKind.notFound, 'No shipment found for $awb.') : e,
      );
    }
  }

  Future<void> _scanAwb() async {
    final value = await ScannerPage.scan(context);
    if (value != null && mounted) await _addByAwb(value);
  }

  Future<void> _create() async {
    final dest = _destinationId;
    if (dest == null || _selected.isEmpty || _submitting) return;
    final branches = ref.read(branchNamesProvider).value ?? const {};
    final picked = _eligible.where((s) => _selected.contains(s.id)).toList();
    final pickup = _mode == LoadingMode.pickup;
    final ok = await confirmAction(
      context,
      title: 'Create manifest?',
      message: pickup
          ? '${picked.length} shipments from the customer to ${branches[dest]?.label ?? 'your hub'}.\n'
                'The manifest is dispatched at once. Receive it at Manifest Receive.'
          : '${picked.length} shipments to ${branches[dest]?.label ?? 'the selected branch'}.\n'
                'They will be reserved for this sheet.',
      confirmLabel: 'Create',
    );
    if (!ok || !mounted) return;
    setState(() => _submitting = true);
    try {
      final repo = ref.read(loadingSheetRepositoryProvider);
      final ids = picked.map((s) => s.id).toList();
      final sheet = pickup
          ? await repo.createPickup(
              hubId: _branchId,
              shipmentIds: ids,
              vehicleId: _vehicleId,
              driverName: _driverName.text,
              driverMobile: _driverMobile.text,
              remarks: _remarks.text,
            )
          : await repo.create(
              branchId: _branchId,
              destinationId: dest,
              toHub: _mode == LoadingMode.branch && (branches[dest]?.isHub ?? false),
              shipmentIds: ids,
              remarks: _remarks.text,
            );
      if (!mounted) return;
      if (pickup) {
        showSubmitSuccess(
          context,
          'Pickup manifest ${sheet.number} created and dispatched. Receive it at Manifest Receive.',
          title: 'Manifest created',
        );
      } else {
        showSubmitSuccess(context, '${sheet.number} is ready.', title: 'Manifest created');
      }
      context.pushReplacement('/loading-sheets/${sheet.id}');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      if (e.outcomeUnknown) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Not confirmed'),
            content: const Text(
              'The answer from the server was lost. The manifest may have been created.\n\n'
              'Check Open manifests before trying again.',
            ),
            actions: [
              FilledButton(
                onPressed: () {
                  Navigator.pop(context);
                  context.go('/loading-sheets');
                },
                child: const Text('Open manifests'),
              ),
            ],
          ),
        );
      } else {
        showSubmitFailure(context, e, title: 'Manifest not created');
        // Something changed on the server (e.g. another user loaded a shipment): refresh the list.
        await _setDestination(dest);
      }
    }
  }

  /// Vehicle and driver of a pickup sheet: all optional.
  Widget _pickupVehicle() {
    final vehicles = ref.watch(vehiclesProvider).value ?? const <Vehicle>[];
    return SectionCard(
      title: 'Vehicle and driver (optional)',
      icon: Icons.local_shipping_outlined,
      color: AppColors.indigo,
      children: [
        DropdownButtonFormField<String?>(
          initialValue: _vehicleId,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Vehicle (optional)'),
          items: [
            const DropdownMenuItem<String?>(child: Text('No vehicle')),
            for (final v in vehicles) DropdownMenuItem<String?>(value: v.id, child: Text(v.number)),
          ],
          onChanged: (v) => setState(() => _vehicleId = v),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _driverName,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Driver name (optional)'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _driverMobile,
          keyboardType: TextInputType.phone,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10)],
          decoration: const InputDecoration(labelText: 'Driver mobile (optional)'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final branches = ref.watch(branchNamesProvider);
    final map = branches.value ?? const <String, Branch>{};
    final atHub = map[ref.watch(sessionProvider)?.operatingBranchId]?.isHub ?? false;
    final picked = _eligible.where((s) => _selected.contains(s.id)).toList();
    final packages = picked.fold<int>(0, (s, x) => s + (x.packages ?? 0));
    final weight = picked.fold<num>(0, (s, x) => s + (x.chargeableWeight ?? 0));

    final options = switch (_mode) {
      LoadingMode.branch => map.values.where((b) => b.id != _branchId).toList(),
      LoadingMode.nextStop => {
        for (final s in _routed)
          if ((s.nextLocationId ?? s.deliveryBranchId) case final id? when id != _branchId)
            id: map[id] ?? Branch(id: id, code: '', name: id),
      }.values.toList(),
      LoadingMode.pickup => <Branch>[],
    }..sort((a, b) => a.label.compareTo(b.label));

    return Scaffold(
      appBar: AppBar(flexibleSpace: const AppBarGradient(), title: const Text('Manifest Create')),
      body: HeaderBand(
        child: ResponsiveBody(
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    SectionCard(
                      title: 'Destination',
                      icon: Icons.place_outlined,
                      color: AppColors.teal,
                      children: [
                        if (atHub) ...[
                          SegmentedButton<LoadingMode>(
                            showSelectedIcon: false,
                            segments: const [
                              ButtonSegment(value: LoadingMode.branch, label: Text('To branch')),
                              ButtonSegment(value: LoadingMode.nextStop, label: Text('Next stop')),
                              ButtonSegment(value: LoadingMode.pickup, label: Text('Pickup to my hub')),
                            ],
                            selected: {_mode},
                            onSelectionChanged: (s) => _setMode(s.first),
                          ),
                          const SizedBox(height: 14),
                        ],
                        if (_mode == LoadingMode.pickup)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const IconBadge(Icons.warehouse_outlined, color: AppColors.teal),
                            title: Text('To ${map[_branchId]?.label ?? 'your hub'} (your hub)'),
                            subtitle: const Text('Parcels booked at the customer, still to be picked up.'),
                          )
                        else if (branches.hasError)
                          ErrorView(error: branches.error!, onRetry: () => ref.invalidate(branchDirectoryProvider))
                        else
                          SuggestField<Branch>(
                            key: ValueKey(_mode),
                            controller: _destination,
                            focusNode: _destinationFocus,
                            matches: (typed) => _searchBranches(options, typed),
                            textOf: (b) => b.label,
                            tile: (b) => ListTile(
                              dense: true,
                              title: Text(b.label),
                              subtitle: Text([if (b.code.isNotEmpty) b.code, if (b.isHub) 'Hub'].join(' · ')),
                            ),
                            onSelected: (b) => _setDestination(b.id),
                            field: (_) => TextField(
                              controller: _destination,
                              focusNode: _destinationFocus,
                              // Picked: locked, so a stray key cannot drop the shipments already scanned.
                              readOnly: _destinationId != null,
                              decoration: InputDecoration(
                                labelText: 'Destination branch',
                                hintText: 'Search by name, code, city or pincode',
                                prefixIcon: const Icon(Icons.search),
                                suffixIcon: _destinationId == null
                                    ? null
                                    : IconButton(
                                        tooltip: 'Change branch',
                                        icon: const Icon(Icons.close),
                                        onPressed: _changeDestination,
                                      ),
                              ),
                            ),
                          ),
                        if (_mode == LoadingMode.nextStop && !_loading && _routed.isEmpty && _error == null)
                          const Padding(
                            padding: EdgeInsets.only(top: 8),
                            child: Text('No shipments with a next stop are waiting here.'),
                          ),
                      ],
                    ),
                    if (_destinationId != null) ...[
                      TextField(
                        controller: _scan,
                        textInputAction: TextInputAction.done,
                        onSubmitted: _addByAwb,
                        decoration: scanDecoration('Scan or type shipment no. to add', onScan: _scanAwb),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: SectionTitle(
                              'Eligible shipments (${_eligible.length})',
                              icon: Icons.inventory_2_outlined,
                              color: AppColors.purple,
                            ),
                          ),
                          if (_eligible.isNotEmpty)
                            TextButton(
                              onPressed: () => setState(() {
                                if (_selected.length == _eligible.length) {
                                  _selected.clear();
                                } else {
                                  _selected.addAll(_eligible.map((s) => s.id));
                                }
                              }),
                              child: Text(_selected.length == _eligible.length ? 'Clear all' : 'Select all'),
                            ),
                        ],
                      ),
                    ],
                    if (_loading)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (_error != null)
                      ErrorView(
                        error: _error!,
                        onRetry: () => _mode == LoadingMode.nextStop && _destinationId == null
                            ? _loadRouted()
                            : _setDestination(_destinationId),
                      )
                    else if (_destinationId != null && _eligible.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Text(
                          'No shipments are waiting to be loaded for this destination.',
                          textAlign: TextAlign.center,
                        ),
                      )
                    else
                      for (final s in _eligible)
                        PickTile(
                          selected: _selected.contains(s.id),
                          onChanged: (v) => setState(() => v ? _selected.add(s.id) : _selected.remove(s.id)),
                          title: s.number,
                          badge: StatusBadge(s.status),
                          lines: [
                            RouteStrip(from: s.fromCity ?? '–', to: s.toCity ?? '–'),
                            const SizedBox(height: 4),
                            Text(
                              '${s.packages ?? 0} pkg · ${Fmt.kg(s.chargeableWeight)}',
                              style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                            ),
                          ],
                        ),
                    if (_mode == LoadingMode.pickup && _eligible.isNotEmpty) _pickupVehicle(),
                    if (_destinationId != null && _eligible.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      TextField(
                        controller: _remarks,
                        decoration: const InputDecoration(labelText: 'Remarks (optional)'),
                      ),
                    ],
                  ],
                ),
              ),
              SafeArea(
                top: false,
                child: Container(
                  decoration: const BoxDecoration(
                    color: AppColors.surface,
                    boxShadow: [BoxShadow(color: AppColors.shadow, blurRadius: 12, offset: Offset(0, -2))],
                  ),
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          TotalChip(label: 'Shipments', value: '${picked.length}', color: AppColors.indigo),
                          TotalChip(label: 'Packages', value: '$packages', color: AppColors.purple),
                          TotalChip(label: 'Weight', value: Fmt.kg(weight), color: AppColors.teal),
                        ],
                      ),
                      const SizedBox(height: 10),
                      FilledButton.icon(
                        onPressed: picked.isEmpty || _submitting ? null : _create,
                        icon: _submitting
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                              )
                            : const Icon(Icons.playlist_add_check),
                        label: Text(_submitting ? 'Creating…' : 'Create manifest'),
                      ),
                    ],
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
