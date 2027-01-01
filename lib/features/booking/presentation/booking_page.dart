import 'dart:async';
import 'dart:convert';

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/platform.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/ui.dart';
import '../../../core/widgets/result_animation.dart';
import '../../../core/widgets/scanner_page.dart';
import '../../../core/widgets/state_views.dart';
import '../../auth/application/auth_controller.dart';
import '../../masters/data/masters.dart';
import '../application/booking_draft.dart';
import '../data/booking_repository.dart';
import '../data/party_text.dart';
import 'photo_details.dart';
import '../../shell/branch_header.dart';
import '../../shipments/data/shipment_models.dart';
import '../../vendor/data/vendor_repository.dart';

/// Destination and packages first (one step) so charges show early; sender and
/// receiver after that, then a summary to confirm.
const _steps = ['Shipment', 'Charges', 'Parties', 'Summary'];
const _stepShipment = 0, _stepCharges = 1, _stepParties = 2, _stepSummary = 3;

class BookingPage extends ConsumerStatefulWidget {
  const BookingPage({super.key});

  @override
  ConsumerState<BookingPage> createState() => _BookingPageState();
}

class _BookingPageState extends ConsumerState<BookingPage> {
  final _forms = List.generate(_steps.length, (_) => GlobalKey<FormState>());

  /// Second form on the Shipment step (packages); validated with the destination form.
  final _packagesForm = GlobalKey<FormState>();
  final _controllers = <String, TextEditingController>{};
  int _step = 0;

  BookingDraft get _draft => ref.read(bookingDraftProvider);
  void _update(BookingDraft Function(BookingDraft d) change) => ref.read(bookingDraftProvider.notifier).update(change);

  /// A controller bound to one draft field: starts from the draft, writes back on every edit.
  TextEditingController _ctl(String key, String initial, void Function(String v) write) =>
      _controllers.putIfAbsent(key, () {
        final c = TextEditingController(text: initial);
        c.addListener(() => write(c.text));
        return c;
      });

  @override
  void initState() {
    super.initState();
    // Pickup pincode defaults to the branch's own pincode.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (_draft.pickupPincode.isNotEmpty) return;
      final branchId = ref.read(sessionProvider)?.operatingBranchId;
      final branches = await ref.read(branchNamesProvider.future).catchError((_) => <String, Branch>{});
      final pin = branches[branchId]?.postalCode;
      if (pin != null && mounted && _draft.pickupPincode.isEmpty) _controllers['pickupPincode']?.text = pin;
    });
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _next() {
    final valid = _forms[_step].currentState?.validate() ?? true;
    final packagesValid = _step != _stepShipment || (_packagesForm.currentState?.validate() ?? true);
    if (!valid || !packagesValid) return;
    if (_step == _stepCharges && (_draft.serviceTypeId == null || _draft.paymentModeId == null)) {
      showFailure(
        context,
        const ApiException(ApiErrorKind.validation, 'Choose the mode of dispatch and payment mode.'),
      );
      return;
    }
    final served = _step == _stepShipment ? _serviceability(_draft)?.value : null;
    if (served != null && !served.serviceable) {
      showFailure(context, ApiException(ApiErrorKind.validation, served.message ?? _notServed));
      return;
    }
    if (_step == _stepCharges && _codAmountMissing(_draft, ref.read(paymentModesProvider).value)) {
      showFailure(context, const ApiException(ApiErrorKind.validation, 'Enter the COD amount the rider collects.'));
      return;
    }
    if (_step == _stepShipment &&
        _draft.destinationAreaId == null &&
        ref.read(_areasProvider(_draft.deliveryPincode)).value?.isNotEmpty == true) {
      showFailure(context, const ApiException(ApiErrorKind.validation, 'Pick the destination area.'));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _step++);
  }

  Future<bool> _confirmDiscard() async {
    final ok = await confirmAction(
      context,
      title: 'Leave booking?',
      message: 'What you entered is kept. Continue later from Book Shipment.',
      confirmLabel: 'Leave',
    );
    return ok;
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(bookingDraftProvider);
    return PopScope(
      canPop: _step == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _step--);
      },
      child: Scaffold(
        appBar: AppBar(
          flexibleSpace: const AppBarGradient(),
          title: const Text('Book Shipment'),
          leading: IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Close',
            onPressed: () async {
              if (await _confirmDiscard() && context.mounted) context.pop();
            },
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final ok = await confirmAction(
                  context,
                  title: 'Clear form?',
                  message: 'Everything entered for this booking will be removed.',
                  confirmLabel: 'Clear',
                );
                if (!ok || !mounted) return;
                ref.read(bookingDraftProvider.notifier).reset();
                ref.invalidate(branchWalletProvider);
                for (final c in _controllers.values) {
                  c.dispose();
                }
                setState(() {
                  _controllers.clear();
                  _step = 0;
                });
              },
              child: const Text('Clear', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
        body: ResponsiveBody(
          child: Column(
            children: [
              _StepHeader(step: _step),
              Expanded(
                child: IndexedStack(
                  index: _step,
                  children: [
                    _scroll(
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_draft.pickupNo case final no?)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 14),
                              child: InfoBanner(
                                icon: Icons.inventory_2_outlined,
                                text: 'Booking pickup $no. It is marked booked once this shipment is created.',
                              ),
                            ),
                          _businessCustomerPicker(),
                          const SizedBox(height: 14),
                          _shipmentNumberCard(),
                          const SizedBox(height: 14),
                          if (!ref.watch(runsInBrowserProvider)) ...[_photoCard(), const SizedBox(height: 14)],
                          SectionCard(
                            title: 'Destination',
                            icon: Icons.place_outlined,
                            color: AppColors.orange,
                            children: [_destinationStep()],
                          ),
                          const Padding(
                            padding: EdgeInsets.only(bottom: 12, left: 4),
                            child: SectionTitle('Packages', icon: Icons.inventory_2_outlined, color: AppColors.purple),
                          ),
                          _packagesStep(),
                        ],
                      ),
                    ),
                    const _ChargesStep(),
                    _scroll(_partiesStep()),
                    _SummaryStep(onEdit: (s) => setState(() => _step = s)),
                  ],
                ),
              ),
              if (_step < _stepSummary)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Row(
                      children: [
                        if (_step > 0) ...[
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                              onPressed: () => setState(() => _step--),
                              child: const Text('Back'),
                            ),
                          ),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          flex: 2,
                          child: FilledButton(onPressed: _next, child: const Text('Next')),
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

  Widget _scroll(Widget child) => SingleChildScrollView(padding: const EdgeInsets.all(16), child: child);

  // ---------------------------------------------------------------- step 1

  /// First on the shipment step, optional: a business customer changes the rates (customer zone
  /// pricing) and the default payment mode, and prefills the sender.
  Widget _businessCustomerPicker() => _BusinessCustomerPicker(
    selectedName: _draft.businessCustomerName,
    onPicked: (detail) {
      _update((x) => x.copyWith(businessCustomerId: detail?.id, businessCustomerName: detail?.name));
      if (detail == null) return;
      _controllers['senderName']?.text = detail.name;
      if (detail.mobile != null) _controllers['senderContact']?.text = detail.mobile!;
      final address = detail.pickupAddresses.firstOrNull ?? detail.billingAddress;
      if (address != null) _controllers['senderAddress']?.text = address;
      _applyCustomerPaymentMode(detail.defaultPaymentMode);
    },
  );

  /// Web "Shipment No. (optional)": a typed number (e.g. a pre-printed docket) is used as
  /// it is; left blank, the server generates one. The server refuses a number already in use.
  Widget _shipmentNumberCard() => SectionCard(
    title: 'Shipment No.',
    icon: Icons.confirmation_number_outlined,
    color: AppColors.indigo,
    children: [
      TextField(
        key: const ValueKey('manualShipmentNumber'),
        controller: _ctl(
          'manualShipmentNumber',
          _draft.manualShipmentNumber,
          (v) => _update((x) => x.copyWith(manualShipmentNumber: v)),
        ),
        decoration: InputDecoration(
          labelText: 'Shipment No. (optional)',
          hintText: 'Leave blank to auto-generate',
          helperText: 'Blank: generated automatically when booked',
          prefixIcon: const Icon(Icons.edit_outlined),
          // A pre-printed docket: scan its barcode instead of typing it.
          suffixIcon: IconButton(
            tooltip: 'Scan shipment no.',
            icon: const Icon(Icons.qr_code_scanner),
            onPressed: _scanShipmentNumber,
          ),
        ),
        textCapitalization: TextCapitalization.characters,
        inputFormatters: [LengthLimitingTextInputFormatter(30)],
      ),
    ],
  );

  Future<void> _scanShipmentNumber() async {
    final code = (await ref.read(bookingScannerProvider)(context))?.trim().toUpperCase();
    if (code == null || code.isEmpty || !mounted) return;
    _controllers['manualShipmentNumber']?.text = code;
  }

  /// The server's answer for the destination area picked, null until there is one to ask about.
  AsyncValue<ServiceabilityCheck>? _serviceability(BookingDraft d) {
    final areaId = d.destinationAreaId;
    if (!_isPincode(d.deliveryPincode) || areaId == null) return null;
    return ref.read(_serviceabilityProvider((d.deliveryPincode, areaId, ref.read(sessionProvider)?.operatingBranchId)));
  }

  /// On the first step too, because the photo also gives the pincode asked for here.
  Widget _photoCard() => SectionCard(
    title: 'Fill from photo (optional)',
    icon: Icons.document_scanner_outlined,
    color: AppColors.indigo,
    children: [
      const Text(
        'Photograph a label, bill or visiting card. Check the details before using them.',
        style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          for (final side in PartySide.values) ...[
            if (side == PartySide.receiver) const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => _fillFromPhoto(side),
                icon: const Icon(Icons.photo_camera_outlined),
                label: Text(side.label),
              ),
            ),
          ],
        ],
      ),
    ],
  );

  Widget _photoButton(PartySide side) => TextButton.icon(
    onPressed: () => _fillFromPhoto(side),
    icon: const Icon(Icons.photo_camera_outlined, size: 18),
    label: const Text('From photo'),
  );

  Future<void> _fillFromPhoto(PartySide side) async {
    final read = await readPartyPhoto(context, ref, side);
    if (read == null || !mounted) return;
    final found = read.parties;
    // A photo with both a From and a To part fills both, each after its own check.
    final other = side == PartySide.sender ? PartySide.receiver : PartySide.sender;
    for (final s in [side, if (found.has(other)) other]) {
      final edited = await showPartyReview(
        context,
        s,
        found.of(s),
        current: _currentParty(s),
        rawText: found.rawText,
        photo: read.photo,
      );
      if (!mounted) return;
      if (edited != null) _applyParty(s, edited);
    }
  }

  PartyDetails _currentParty(PartySide side) {
    final d = _draft;
    return side == PartySide.sender
        ? PartyDetails(name: d.senderName, contact: d.senderContact, address: d.senderAddress, pincode: d.pickupPincode)
        : PartyDetails(
            name: d.receiverName,
            contact: d.receiverContact,
            address: d.receiverAddress,
            pincode: d.deliveryPincode,
          );
  }

  void _applyParty(PartySide side, PartyDetails p) {
    final prefix = side == PartySide.sender ? 'sender' : 'receiver';
    final pinKey = side == PartySide.sender ? 'pickupPincode' : 'deliveryPincode';
    final pinChanged = p.pincode != _currentParty(side).pincode;
    _controllers['${prefix}Name']?.text = p.name;
    _controllers['${prefix}Contact']?.text = p.contact;
    _controllers['${prefix}Address']?.text = p.address;
    if (!pinChanged) return;
    _controllers[pinKey]?.text = p.pincode;
    // A new pincode changes the delivery area and the price: both are chosen on the earlier steps.
    if (_step != _stepShipment) {
      setState(() => _step = _stepShipment);
      showSuccess(context, 'Pincode changed. Check the destination area and charges again.');
    }
  }

  Widget _partiesStep() {
    final d = _draft;
    return Form(
      key: _forms[_stepParties],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionCard(
            title: 'Sender (consignor)',
            icon: Icons.north_east,
            color: AppColors.indigo,
            trailing: ref.watch(runsInBrowserProvider) ? null : _photoButton(PartySide.sender),
            children: [
              _PartyFields(
                prefix: 'sender',
                name: _ctl('senderName', d.senderName, (v) => _update((x) => x.copyWith(senderName: v))),
                contact: _ctl('senderContact', d.senderContact, (v) => _update((x) => x.copyWith(senderContact: v))),
                address: _ctl('senderAddress', d.senderAddress, (v) => _update((x) => x.copyWith(senderAddress: v))),
              ),
            ],
          ),
          SectionCard(
            title: 'Receiver (consignee)',
            icon: Icons.south_west,
            color: AppColors.green,
            trailing: ref.watch(runsInBrowserProvider) ? null : _photoButton(PartySide.receiver),
            children: [
              _PartyFields(
                prefix: 'receiver',
                name: _ctl('receiverName', d.receiverName, (v) => _update((x) => x.copyWith(receiverName: v))),
                contact: _ctl(
                  'receiverContact',
                  d.receiverContact,
                  (v) => _update((x) => x.copyWith(receiverContact: v)),
                ),
                address: _ctl(
                  'receiverAddress',
                  d.receiverAddress,
                  (v) => _update((x) => x.copyWith(receiverAddress: v)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Same mapping as the web booking screen: CREDIT → TBB, TOPAY → TOPAY/TO_PAY, PAID → PAID.
  Future<void> _applyCustomerPaymentMode(String? customerMode) async {
    final codes = const {
      'CREDIT': ['TBB'],
      'TOPAY': ['TOPAY', 'TO_PAY'],
      'PAID': ['PAID'],
    }[customerMode];
    if (codes == null) return;
    final modes = await ref.read(paymentModesProvider.future).catchError((_) => <Option>[]);
    final match = modes.where((m) => codes.contains(m.code.toUpperCase())).firstOrNull;
    if (match != null) _update((x) => x.copyWith(paymentModeId: match.id));
  }

  // ---------------------------------------------------------------- step 2

  Widget _destinationStep() {
    final d = _draft;
    final pincode = d.deliveryPincode;
    final areas = _isPincode(pincode) ? ref.watch(_areasProvider(pincode)) : null;

    return Form(
      key: _forms[_stepShipment],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _ctl('pickupPincode', d.pickupPincode, (v) => _update((x) => x.copyWith(pickupPincode: v))),
            decoration: const InputDecoration(labelText: 'Pickup pincode', prefixIcon: Icon(Icons.store_outlined)),
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            validator: (v) => _isPincode(v ?? '') ? null : 'Enter a 6-digit pincode',
          ),
          const SizedBox(height: 14),
          TextFormField(
            controller: _ctl(
              'deliveryPincode',
              d.deliveryPincode,
              (v) => _update(
                (x) => x.deliveryPincode == v
                    ? x
                    : x.copyWith(deliveryPincode: v, destinationAreaId: null, destinationAreaLabel: null),
              ),
            ),
            decoration: const InputDecoration(labelText: 'Destination pincode', prefixIcon: Icon(Icons.place_outlined)),
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
            validator: (v) {
              if (!_isPincode(v ?? '')) return 'Enter a 6-digit pincode';
              if (areas is AsyncData<List<PincodeArea>> && areas.value.isEmpty) {
                return 'This pincode is not serviceable';
              }
              return null;
            },
          ),
          const SizedBox(height: 14),
          if (areas != null)
            switch (areas) {
              AsyncData(:final value) when value.isEmpty => const Text(
                'No delivery area found for this pincode. Check the pincode or contact your administrator.',
                style: TextStyle(color: AppColors.danger),
              ),
              AsyncData(:final value) => AreaPicker(
                areas: value,
                selected: d.destinationAreaId,
                onChanged: (a) =>
                    _update((x) => x.copyWith(destinationAreaId: a.areaId, destinationAreaLabel: a.label)),
              ),
              AsyncError(:final error) => ErrorView(
                error: error,
                onRetry: () => ref.invalidate(_areasProvider(pincode)),
              ),
              _ => const LinearProgressIndicator(),
            },
          if (_isPincode(pincode) && d.destinationAreaId != null)
            _ServiceabilityLine(
              ref.watch(
                _serviceabilityProvider((pincode, d.destinationAreaId!, ref.read(sessionProvider)?.operatingBranchId)),
              ),
            ),
          if (atHubBranch(ref)) ...[
            const _Section('Booked at', meaning: 'Booked at (where)'),
            SegmentedButton<String>(
              key: const ValueKey('booked-at'),
              segments: const [
                ButtonSegment(value: 'HUB', label: Text('Hub'), icon: Icon(Icons.warehouse_outlined)),
                ButtonSegment(value: 'CUSTOMER', label: Text('Customer'), icon: Icon(Icons.storefront_outlined)),
              ],
              selected: {d.bookedAt},
              onSelectionChanged: (s) => _update((x) => x.copyWith(bookedAt: s.first)),
            ),
          ],
          const _Section('Delivery type'),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'DOOR', label: Text('Door delivery'), icon: Icon(Icons.home_outlined)),
              ButtonSegment(value: 'OFFICE', label: Text('Office collect'), icon: Icon(Icons.store_outlined)),
            ],
            selected: {d.deliveryType},
            onSelectionChanged: (s) => _update((x) => x.copyWith(deliveryType: s.first)),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- step 3

  Widget _packagesStep() {
    final d = _draft;
    final settings = ref.watch(bookingSettingsProvider).value;
    final needsEway = d.ewayBillNeeded(settings?.ewayBillThreshold);

    return Form(
      key: _packagesForm,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < d.items.length; i++)
            _ItemCard(
              key: ValueKey('item-$i-${d.items.length}'),
              index: i,
              item: d.items[i],
              canRemove: d.items.length > 1,
              onChanged: (item) => _update((x) => x.copyWith(items: [...x.items]..[i] = item)),
              onRemove: () => _update((x) => x.copyWith(items: [...x.items]..removeAt(i))),
            ),
          OutlinedButton.icon(
            onPressed: () => _update((x) => x.copyWith(items: [...x.items, const ItemDraft()])),
            icon: const Icon(Icons.add),
            label: const Text('Add another package'),
          ),
          const SizedBox(height: 14),
          SectionCard(
            title: 'Totals',
            icon: Icons.calculate_outlined,
            color: AppColors.teal,
            children: [
              if (d.multiPackage) ...[
                _ComputedField(
                  label: 'Number of packages (boxes)',
                  value: '${d.packageCount}',
                  note: 'Total quantity of all packages',
                ),
                const SizedBox(height: 14),
                _ComputedField(
                  label: 'Invoice value (₹)',
                  value: d.invoiceAmount == null ? '' : Fmt.money(d.invoiceAmount),
                  note: 'Sum of the declared values',
                ),
              ] else ...[
                _NumberField(
                  label: 'Number of packages (boxes)',
                  initial: d.numberOfPackages,
                  hint: '${d.totalQuantity}',
                  integer: true,
                  onChanged: (v) => _update((x) => x.copyWith(numberOfPackages: v?.toInt())),
                ),
                const SizedBox(height: 14),
                _NumberField(
                  label: 'Invoice value (₹)',
                  initial: d.invoiceValue,
                  onChanged: (v) => _update((x) => x.copyWith(invoiceValue: v)),
                ),
              ],
              if (needsEway) ...[
                const _Section('E-Way Bill'),
                Text(
                  'Required: invoice value is ₹${settings!.ewayBillThreshold} or more.',
                  style: const TextStyle(color: AppColors.warning),
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: _ctl(
                    'ewayInvoiceNumber',
                    d.ewayInvoiceNumber,
                    (v) => _update((x) => x.copyWith(ewayInvoiceNumber: v)),
                  ),
                  decoration: const InputDecoration(labelText: 'Invoice number'),
                  validator: (v) => (v ?? '').trim().isEmpty ? 'Invoice number is required for the E-Way Bill' : null,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _ctl(
                    'ewayConsignorGstin',
                    d.ewayConsignorGstin,
                    (v) => _update((x) => x.copyWith(ewayConsignorGstin: v)),
                  ),
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(labelText: 'Consignor GSTIN (optional)'),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _ctl(
                    'ewayConsigneeGstin',
                    d.ewayConsigneeGstin,
                    (v) => _update((x) => x.copyWith(ewayConsigneeGstin: v)),
                  ),
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(labelText: 'Consignee GSTIN (optional)'),
                ),
              ],
              const SizedBox(height: 14),
              TextFormField(
                controller: _ctl('remarks', d.remarks, (v) => _update((x) => x.copyWith(remarks: v))),
                decoration: const InputDecoration(labelText: 'Remarks (optional)'),
                maxLines: 2,
              ),
            ],
          ),
        ],
      ),
    );
  }

  static bool _isPincode(String v) => RegExp(r'^\d{6}$').hasMatch(v.trim());
}

final _areasProvider = FutureProvider.autoDispose.family<List<PincodeArea>, String>(
  (ref, pincode) => ref.watch(mastersRepositoryProvider).pincodeAreas(pincode),
);

/// Scans a pre-printed docket's shipment no. (camera); a provider so tests can answer without one.
final bookingScannerProvider = Provider<Future<String?> Function(BuildContext context)>(
  (ref) =>
      (context) => ScannerPage.scan(context, title: 'Scan shipment no.', typing: true),
);

const _notServed = 'Delivery is not available to this area.';

/// Web booking step 1: is the destination pincode and area served. Keyed (pincode, area, booking branch).
final _serviceabilityProvider = FutureProvider.autoDispose.family<ServiceabilityCheck, (String, String, String?)>(
  (ref, k) => ref.watch(bookingRepositoryProvider).serviceability(pincode: k.$1, areaId: k.$2, branchId: k.$3),
);

/// "Serviceable · Satara" or the server's reason. A failed check stops nothing: booking checks again.
class _ServiceabilityLine extends StatelessWidget {
  const _ServiceabilityLine(this.check);

  final AsyncValue<ServiceabilityCheck> check;

  @override
  Widget build(BuildContext context) {
    final (icon, color, text) = switch (check) {
      AsyncData(:final value) when value.serviceable => (
        Icons.check_circle,
        AppColors.green,
        value.cityName == null ? 'Serviceable' : 'Serviceable · ${value.cityName}',
      ),
      AsyncData(:final value) => (Icons.block, AppColors.danger, value.message ?? _notServed),
      AsyncLoading() => (Icons.hourglass_empty, AppColors.textSecondary, 'Checking serviceability…'),
      _ => (null, null, null),
    };
    if (text == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: color, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// The modes priced for one booking: keyed by the freight body without the service, so choosing a mode does not
/// ask again.
class _RatesArgs {
  _RatesArgs(this.draft, this.branchId, this.services)
    : key = '${jsonEncode(freightBody(draft, branchId, null))}|${services.map((s) => s.id).join(',')}';

  final BookingDraft draft;
  final String branchId;
  final List<Option> services;
  final String key;

  @override
  bool operator ==(Object other) => other is _RatesArgs && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

final _modeRatesProvider = FutureProvider.autoDispose.family<List<ModeRate>, _RatesArgs>(
  (ref, a) => ref.watch(bookingRepositoryProvider).modeRates(a.draft, branchId: a.branchId, services: a.services),
);

// ------------------------------------------------------------------ review

/// One server price check shared by the charges and summary steps. Keyed by the
/// booking body with placeholder sender / receiver (pricing never reads them), so
/// typing names on the parties step does not re-price.
class _PreviewArgs {
  _PreviewArgs(this.draft, this.branchId) : key = jsonEncode(previewBody(draft, branchId));

  final BookingDraft draft;
  final String branchId;
  final String key;

  @override
  bool operator ==(Object other) => other is _PreviewArgs && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

final _previewProvider = FutureProvider.autoDispose.family<BookingPreview, _PreviewArgs>(
  (ref, a) => ref.watch(bookingRepositoryProvider).preview(a.draft, branchId: a.branchId),
);

bool _isCod(BookingDraft d, List<Option>? modes) =>
    modes?.where((m) => m.id == d.paymentModeId).firstOrNull?.flags['cashOnDelivery'] == true;

/// A client's credit booking: the rider may also collect an amount for the client. Optional.
bool _isCreditCollect(BookingDraft d, List<Option>? modes) =>
    d.businessCustomerId != null &&
    modes?.where((m) => m.id == d.paymentModeId).firstOrNull?.flags['requiresCreditAccount'] == true;

/// The rider collects an amount for the sender: COD, or a credit booking with an amount typed.
bool _collects(BookingDraft d, List<Option>? modes) =>
    _isCod(d, modes) || (_isCreditCollect(d, modes) && (d.codAmount ?? 0) > 0);

bool _codAmountMissing(BookingDraft d, List<Option>? modes) => _isCod(d, modes) && (d.codAmount ?? 0) <= 0;

/// Null while something the server needs to price the booking is missing.
_PreviewArgs? _previewArgs(WidgetRef ref, BookingDraft d) {
  final branchId = ref.read(sessionProvider)?.operatingBranchId;
  if (branchId == null || d.serviceTypeId == null || d.paymentModeId == null) return null;
  if (_codAmountMissing(d, ref.watch(paymentModesProvider).value)) return null;
  return _PreviewArgs(d, branchId);
}

/// Step 3: service, payment mode, optional business customer, and the server's charges.
class _ChargesStep extends ConsumerWidget {
  const _ChargesStep();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = ref.watch(bookingDraftProvider);
    final args = _previewArgs(ref, d);
    _selectDefaults(ref, d);
    final modes = ref.watch(paymentModesProvider).value;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SectionCard(
          title: 'Package type',
          icon: Icons.inventory_2_outlined,
          color: AppColors.indigo,
          // The rate card (cash, or the business customer's) is priced per package type: Document or Parcel, as on
          // the web.
          children: [_PackageTypeButtons(draft: d)],
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Mode of dispatch',
          icon: Icons.local_shipping_outlined,
          color: AppColors.indigo,
          children: [_ModesOfDispatch(draft: d)],
        ),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Payment',
          icon: Icons.payments_outlined,
          color: AppColors.indigo,
          children: [
            if (d.businessCustomerName != null) ...[
              Text(
                'Business customer: ${d.businessCustomerName}. Their rates apply.',
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
              const SizedBox(height: 8),
            ],
            _PaymentButtons(
              options: ref.watch(paymentModesProvider),
              value: d.paymentModeId,
              onRetry: () => ref.invalidate(paymentModesProvider),
              onChanged: (v) => ref.read(bookingDraftProvider.notifier).update((x) => x.copyWith(paymentModeId: v)),
            ),
            if (_isCod(d, modes) || _isCreditCollect(d, modes)) ...[
              const SizedBox(height: 12),
              _DebouncedMoney(
                label: _isCod(d, modes) ? 'COD amount to collect (₹)' : 'Amount to collect (₹), if any',
                wholeRupees: true,
                value: d.codAmount,
                onChanged: (v) => ref.read(bookingDraftProvider.notifier).update((x) => x.copyWith(codAmount: v)),
              ),
              const SizedBox(height: 6),
              Text(
                _isCod(d, modes)
                    ? 'The rider collects this from the receiver for the sender.'
                    : 'The rider collects this from the receiver for the client. The booking stays credit.',
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
            ],
          ],
        ),
        const SizedBox(height: 16),
        if (args == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              _codAmountMissing(d, modes)
                  ? 'Enter the COD amount to see charges.'
                  : 'Choose the mode of dispatch and payment mode to see charges.',
            ),
          )
        else
          _PreviewCard(args: args, draft: d),
        const SizedBox(height: 4),
        const _ExtraCharges(),
        const SizedBox(height: 24),
      ],
    );
  }
}

/// Same defaults as the web booking form: a parcel, and the PAID payment mode (else the first one). The mode of
/// dispatch is the cheapest priced one ([_ModesOfDispatch]). Only fills an empty choice.
void _selectDefaults(WidgetRef ref, BookingDraft d) {
  final payments = ref.watch(paymentModesProvider).value;
  final types = ref.watch(packageTypesProvider).value;
  final packageType = d.packageTypeId == null && types != null ? packageTypeFor(types, document: false) : null;
  final payment = d.paymentModeId == null
      ? (payments?.where((m) => m.code.toUpperCase() == 'PAID').firstOrNull ?? payments?.firstOrNull)?.id
      : null;
  if (payment == null && packageType == null) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    ref
        .read(bookingDraftProvider.notifier)
        .update(
          (x) => x.copyWith(paymentModeId: x.paymentModeId ?? payment, packageTypeId: x.packageTypeId ?? packageType),
        );
  });
}

/// Charges from the server for [args] as a bill, with wallet / E-Way Bill warnings.
class _PreviewCard extends ConsumerWidget {
  const _PreviewCard({required this.args, required this.draft, this.onEdit, this.showNet = true});

  final _PreviewArgs args;
  final BookingDraft draft;
  final VoidCallback? onEdit;

  /// False on the summary, where the net amount sits in the confirm bar.
  final bool showNet;

  @override
  Widget build(BuildContext context, WidgetRef ref) => switch (ref.watch(_previewProvider(args))) {
    AsyncData(value: final p) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (p.walletSufficient == false)
          _Warning(
            'Branch wallet is short for this booking'
            '${p.walletAvailable != null ? ' (available ${Fmt.money(p.walletAvailable)})' : ''}. '
            'Booking will be refused until the wallet is topped up.',
          ),
        if (p.ewayBillRequired && draft.ewayInvoiceNumber.trim().isEmpty)
          _Warning('An E-Way Bill is required for this invoice value. Add it on the Shipment step.'),
        _Invoice(preview: p, onEdit: onEdit, showNet: showNet, extrasPending: !p.exact && draft.hasExtraCharges),
      ],
    ),
    AsyncError(:final error) => ErrorView(error: error, onRetry: () => ref.invalidate(_previewProvider(args))),
    _ => const Padding(
      padding: EdgeInsets.all(24),
      child: Center(child: CircularProgressIndicator()),
    ),
  };
}

/// Bill layout: charge lines, then GST / discount / round off, then the net amount.
/// Every figure is the server's; nothing is added up here.
class _Invoice extends StatelessWidget {
  const _Invoice({required this.preview, this.onEdit, this.showNet = true, this.extrasPending = false});

  final BookingPreview preview;
  final VoidCallback? onEdit;
  final bool showNet;

  /// Extra charges were entered but the estimate endpoints cannot price them.
  final bool extrasPending;

  @override
  Widget build(BuildContext context) {
    final p = preview;
    const amountStyle = TextStyle(fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()]);
    Widget row(String label, num amount, {TextStyle? style}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(child: Text(label, style: style)),
          Text(Fmt.money(amount), style: style ?? amountStyle),
        ],
      ),
    );
    final meta = [
      if (p.destinationCity != null) p.destinationCity!,
      'Chargeable ${Fmt.kg(p.chargeableWeight)}',
      if (p.ratePerKg != null) '${Fmt.money(p.ratePerKg)}/kg',
      if (p.slab != null) 'Slab ${p.slab}',
    ].join(' · ');

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text('Charges', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppColors.tint(p.exact ? AppColors.success : AppColors.warning),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    p.exact ? 'Server price' : 'Estimate',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: p.exact ? AppColors.success : AppColors.warning,
                    ),
                  ),
                ),
                if (onEdit != null) TextButton(onPressed: onEdit, child: const Text('Edit')),
              ],
            ),
            Text(meta, style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            const SizedBox(height: 10),
            const Row(
              children: [
                Expanded(
                  child: Text(
                    'DESCRIPTION',
                    style: TextStyle(fontSize: 11, letterSpacing: 0.6, color: AppColors.textSecondary),
                  ),
                ),
                Text('AMOUNT', style: TextStyle(fontSize: 11, letterSpacing: 0.6, color: AppColors.textSecondary)),
              ],
            ),
            const Divider(height: 12),
            for (final l in p.charges.lines) row(l.label, l.amount),
            if (p.charges.adjustments.isNotEmpty) ...[
              const Divider(height: 14),
              for (final l in p.charges.adjustments)
                row(l.label, l.amount, style: const TextStyle(color: AppColors.textSecondary)),
            ],
            if (showNet) const Divider(height: 18, thickness: 1.4, color: AppColors.textPrimary),
            if (!showNet)
              const SizedBox.shrink()
            else if (p.exact && p.charges.netAmount != null)
              row(
                'Net amount',
                p.charges.netAmount!,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              )
            else
              const Text(
                'Net amount: calculated by the server when you book.',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            const SizedBox(height: 8),
            Text(
              extrasPending
                  ? 'Additional charges you entered are added by the server when you book.'
                  : p.exact
                  ? 'Priced by the server exactly as booking will price it.'
                  : 'Estimate from the server\'s current rates; final GST and total are set at booking.',
              style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}

/// Extra charges and options, as on the web booking form. Typed amounts are
/// sent after a short pause so the server is not asked on every keystroke.
class _ExtraCharges extends ConsumerWidget {
  const _ExtraCharges();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = ref.watch(bookingDraftProvider);
    final defaultAppointment = ref.watch(bookingSettingsProvider).value?.defaultAppointmentCharge;
    // ODA the server applies for this destination (shown, editable, in the ODA box).
    final args = _previewArgs(ref, d);
    final serverOda = args == null
        ? null
        : ref.watch(_previewProvider(args)).value?.charges.lines.where((l) => l.label == 'ODA').firstOrNull?.amount;
    void update(BookingDraft Function(BookingDraft x) f) => ref.read(bookingDraftProvider.notifier).update(f);

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionTitle('Additional charges', icon: Icons.add_card_outlined, color: AppColors.pink),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _DebouncedMoney(
                    label: 'Other (₹)',
                    value: d.otherCharges,
                    onChanged: (v) => update((x) => x.copyWith(otherCharges: v)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _DebouncedMoney(
                    label: 'ODA (₹)',
                    hint: 'As per rate',
                    value: d.odaChargeOverride,
                    // Until edited, show the ODA the server applies; editing it overrides.
                    serverValue: d.odaChargeOverride == null ? serverOda : null,
                    onChanged: (v) => update((x) => x.copyWith(odaChargeOverride: v)),
                  ),
                ),
              ],
            ),
            if (d.deliveryType == 'DOOR') ...[
              const SizedBox(height: 10),
              _DebouncedMoney(
                label: 'Door delivery charge (₹)',
                value: d.doorDeliveryCharge,
                onChanged: (v) => update((x) => x.copyWith(doorDeliveryCharge: v)),
              ),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: d.insuranceApplicable,
              onChanged: (v) => update((x) => x.copyWith(insuranceApplicable: v)),
              title: const Text('Insurance / FOV'),
              subtitle: const Text('2% of invoice value, added by the server'),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: d.appointmentDelivery,
              onChanged: (v) => update(
                (x) => x.copyWith(
                  appointmentDelivery: v,
                  appointmentDeliveryCharge: v ? (x.appointmentDeliveryCharge ?? defaultAppointment) : null,
                  appointmentDate: v ? x.appointmentDate : null,
                  appointmentTimeSlot: v ? x.appointmentTimeSlot : '',
                ),
              ),
              title: const Text('Appointment delivery'),
            ),
            if (d.appointmentDelivery) ...[
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final now = DateTime.now();
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: d.appointmentDate ?? now.add(const Duration(days: 1)),
                          firstDate: now,
                          lastDate: now.add(const Duration(days: 60)),
                        );
                        if (picked != null) update((x) => x.copyWith(appointmentDate: picked));
                      },
                      icon: const Icon(Icons.event),
                      label: Text(d.appointmentDate == null ? 'Pick date' : Fmt.date(d.appointmentDate)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _DebouncedMoney(
                      label: 'Charge (₹)',
                      value: d.appointmentDeliveryCharge,
                      onChanged: (v) => update((x) => x.copyWith(appointmentDeliveryCharge: v)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextFormField(
                initialValue: d.appointmentTimeSlot,
                decoration: const InputDecoration(labelText: 'Time slot (e.g. 10 AM – 1 PM)'),
                onChanged: (v) => update((x) => x.copyWith(appointmentTimeSlot: v)),
              ),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }
}

/// Money field that reports its value 700 ms after typing stops (each value re-prices), or at once when
/// something else is tapped, so Next sees what was typed.
class _DebouncedMoney extends StatefulWidget {
  const _DebouncedMoney({
    required this.label,
    required this.value,
    required this.onChanged,
    this.hint,
    this.serverValue,
    this.wholeRupees = false,
  });

  final String label;
  final String? hint;
  final num? value;

  /// Shown in the box (editable) while the user has not typed their own amount.
  final num? serverValue;

  /// No paise, at most 9 digits, as the web takes a COD amount.
  final bool wholeRupees;
  final void Function(num? v) onChanged;

  @override
  State<_DebouncedMoney> createState() => _DebouncedMoneyState();
}

class _DebouncedMoneyState extends State<_DebouncedMoney> {
  late final _ctl = TextEditingController(
    text: switch (widget.value ?? widget.serverValue) {
      final v? => _plain(v),
      null => '',
    },
  );
  Timer? _timer;

  /// True once the user typed here; from then on the server value no longer fills the box.
  bool _edited = false;

  @override
  void didUpdateWidget(_DebouncedMoney old) {
    super.didUpdateWidget(old);
    final server = widget.serverValue;
    if (!_edited && widget.value == null && server != old.serverValue) {
      _ctl.text = server == null ? '' : _plain(server);
    }
  }

  void _report() {
    _timer?.cancel();
    _timer = null;
    widget.onChanged(num.tryParse(_ctl.text.trim()));
  }

  static String _plain(num v) => v % 1 == 0 ? v.toInt().toString() : v.toString();

  @override
  void dispose() {
    _timer?.cancel();
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _ctl,
    keyboardType: TextInputType.numberWithOptions(decimal: !widget.wholeRupees),
    inputFormatters: widget.wholeRupees
        ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(9)]
        : [FilteringTextInputFormatter.allow(RegExp(r'[\d.]'))],
    decoration: InputDecoration(labelText: widget.label, hintText: widget.hint),
    onTapOutside: (_) {
      if (_timer != null) _report();
    },
    onChanged: (_) {
      _edited = true;
      _timer?.cancel();
      _timer = Timer(const Duration(milliseconds: 700), _report);
    },
  );
}

/// Step 5: everything entered, the server's charges, then confirm.
class _SummaryStep extends ConsumerStatefulWidget {
  const _SummaryStep({required this.onEdit});

  final void Function(int step) onEdit;

  @override
  ConsumerState<_SummaryStep> createState() => _SummaryStepState();
}

class _SummaryStepState extends ConsumerState<_SummaryStep> {
  /// True while the create request is in flight; blocks a second submit.
  bool _submitting = false;

  Future<void> _book() async {
    final branchId = ref.read(sessionProvider)?.operatingBranchId;
    if (branchId == null) return;
    final draft = ref.read(bookingDraftProvider);
    // Booked at Customer is for hub bookings only; a branch always books at the branch.
    final d = atHubBranch(ref, listen: false) ? draft : draft.copyWith(bookedAt: 'HUB');
    final ok = await confirmAction(
      context,
      title: 'Confirm booking?',
      message:
          '${d.packageCount} package(s) to ${d.destinationAreaLabel ?? d.deliveryPincode}.\n'
          '${_collects(d, ref.read(paymentModesProvider).value) ? 'The rider collects ${Fmt.money(d.codAmount)}.\n' : ''}'
          'The server calculates the final amount and generates the shipment number.',
      confirmLabel: 'Book',
    );
    if (!ok || !mounted || _submitting) return;
    setState(() => _submitting = true);
    try {
      final shipment = await ref
          .read(bookingRepositoryProvider)
          .create(d, branchId: branchId, requestKey: ref.read(bookingDraftProvider.notifier).requestKey);
      if (d.pickupId case final pickupId?) await _linkPickup(pickupId, d.pickupNo, shipment);
      ref.read(bookingDraftProvider.notifier).reset();
      ref.invalidate(branchWalletProvider);
      if (mounted) context.pushReplacement('/bookings/done/${shipment.id}');
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      if (e.outcomeUnknown) {
        await _checkBookings(
          'Booking not confirmed',
          'The answer from the server was lost. The shipment may or may not have been booked.\n\n'
              'Check the Bookings list before booking again, so the same shipment is not booked twice.',
        );
      } else if (e.errorCode == 'IDEMPOTENCY_KEY_REUSED') {
        // An earlier try was saved after all, and the form was changed since. They know now: the next
        // press books another shipment.
        ref.read(bookingDraftProvider.notifier).renewRequestKey();
        await _checkBookings(
          'Already booked',
          'Your earlier try was saved, with the details you had entered then.\n\n'
              'Open Bookings to find that shipment. Booking again from here makes a second one.',
        );
      } else {
        showSubmitFailure(context, e, title: 'Booking failed');
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  /// A collected pickup moves to Booked once its shipment exists. The booking stands even
  /// if this fails; the vendor is told to link it on the web.
  Future<void> _linkPickup(String pickupId, String? pickupNo, ShipmentDetail shipment) async {
    try {
      await ref
          .read(vendorRepositoryProvider)
          .linkShipment(pickupId, shipmentId: shipment.id, shipmentNo: shipment.shipmentNumber);
      ref.invalidate(pickupsProvider);
    } on ApiException catch (e) {
      if (mounted) {
        showSubmitFailure(
          context,
          ApiException(
            e.kind,
            'The shipment is booked, but pickup ${pickupNo ?? ''} was not marked booked (${e.message}). '
            'Link it from Pickup Requests on the web.',
          ),
          title: 'Pickup not linked',
        );
      }
    }
  }

  /// The shipment may exist already. Booking again could create a duplicate, so send the user to check first.
  Future<void> _checkBookings(String title, String message) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Stay here')),
        FilledButton(
          onPressed: () {
            Navigator.pop(context);
            context.go('/bookings');
          },
          child: const Text('Open Bookings'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final d = ref.watch(bookingDraftProvider);
    final args = _previewArgs(ref, d);
    final preview = args == null ? null : ref.watch(_previewProvider(args)).value;
    final services = ref.watch(serviceTypesProvider).value ?? const <Option>[];
    final payments = ref.watch(paymentModesProvider).value ?? const <Option>[];
    String? label(List<Option> list, String? id) => list.where((o) => o.id == id).firstOrNull?.label;

    final route = _RouteCard(
      draft: d,
      service: label(services, d.serviceTypeId),
      payment: label(payments, d.paymentModeId),
      onEdit: () => widget.onEdit(_stepShipment),
      onEditService: () => widget.onEdit(_stepCharges),
    );
    final parties = _PartiesCard(draft: d, onEdit: () => widget.onEdit(_stepParties));
    final packages = _PackagesCard(draft: d, preview: preview, onEdit: () => widget.onEdit(_stepShipment));
    final charges = args == null
        ? const SizedBox.shrink()
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_collects(d, payments)) ...[
                InfoBanner(
                  icon: Icons.payments_outlined,
                  text:
                      '${_isCod(d, payments) ? 'COD: the' : 'The'} rider collects ${Fmt.money(d.codAmount)} from the receiver.',
                ),
                const SizedBox(height: 12),
              ],
              _PreviewCard(args: args, draft: d, showNet: false, onEdit: () => widget.onEdit(_stepCharges)),
            ],
          );
    final net = preview != null && preview.exact ? preview.charges.netAmount : null;

    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, c) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: c.maxWidth >= 720
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [route, parties, packages],
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(child: charges),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [route, parties, packages, charges],
                    ),
            ),
          ),
        ),
        _ConfirmBar(net: net, submitting: _submitting, onConfirm: _submitting || args == null ? null : _book),
      ],
    );
  }
}

// ------------------------------------------------------------------ widgets

class _Warning extends StatelessWidget {
  const _Warning(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Card(
    color: AppColors.tint(AppColors.warning),
    margin: const EdgeInsets.only(bottom: 12),
    child: ListTile(
      leading: const Icon(Icons.warning_amber_rounded, color: AppColors.warning),
      title: Text(text, style: const TextStyle(fontSize: 14)),
    ),
  );
}

class _StepHeader extends StatelessWidget {
  const _StepHeader({required this.step});

  final int step;

  @override
  Widget build(BuildContext context) => Container(
    color: AppColors.surface,
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    child: Row(
      children: [
        for (var i = 0; i < _steps.length; i++)
          Expanded(
            child: Column(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: i == step ? AppColors.gradient(AppColors.primary) : null,
                    color: i < step ? AppColors.success : (i > step ? AppColors.field : null),
                    boxShadow: i == step
                        ? [
                            BoxShadow(
                              color: AppColors.primary.withValues(alpha: 0.35),
                              blurRadius: 8,
                              offset: const Offset(0, 3),
                            ),
                          ]
                        : null,
                  ),
                  child: i < step
                      ? const Icon(Icons.check, size: 16, color: Colors.white)
                      : Text(
                          '${i + 1}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: i == step ? Colors.white : AppColors.textSecondary,
                          ),
                        ),
                ),
                const SizedBox(height: 4),
                Text(
                  _steps[i],
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: i == step ? FontWeight.w700 : FontWeight.w400,
                    color: i == step ? AppColors.indigo : (i < step ? AppColors.success : AppColors.textSecondary),
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );
}

/// The signed-in branch is a hub: only a hub can book a parcel as Booked at Customer. [listen] false outside build.
bool atHubBranch(WidgetRef ref, {bool listen = true}) {
  final branches = listen ? ref.watch(branchNamesProvider) : ref.read(branchNamesProvider);
  final branchId = (listen ? ref.watch(sessionProvider) : ref.read(sessionProvider))?.operatingBranchId;
  return (branches.value ?? const <String, Branch>{})[branchId]?.isHub ?? false;
}

class _Section extends StatelessWidget {
  const _Section(this.text, {this.meaning});

  final String text;

  /// See [Text.meaning].
  final String? meaning;

  static const _style = TextStyle(
    fontWeight: FontWeight.w700,
    fontSize: 12,
    letterSpacing: 0.8,
    color: AppColors.textSecondary,
  );

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 10),
    child: meaning == null
        ? Text(text.toUpperCase(), style: _style)
        : Text.meaning(text.toUpperCase(), meaning: meaning!, style: _style),
  );
}

class _PartyFields extends StatelessWidget {
  const _PartyFields({required this.prefix, required this.name, required this.contact, required this.address});

  final String prefix;
  final TextEditingController name;
  final TextEditingController contact;
  final TextEditingController address;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      _CustomerSuggestField(controller: name, contact: contact),
      const SizedBox(height: 10),
      TextFormField(
        controller: contact,
        keyboardType: TextInputType.phone,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(10)],
        decoration: const InputDecoration(labelText: 'Mobile number', prefixIcon: Icon(Icons.phone_outlined)),
        validator: (v) => RegExp(r'^\d{10}$').hasMatch(v ?? '') ? null : 'Enter a 10-digit mobile number',
      ),
      const SizedBox(height: 10),
      TextFormField(
        controller: address,
        maxLines: 2,
        decoration: const InputDecoration(labelText: 'Address', prefixIcon: Icon(Icons.home_outlined)),
        validator: (v) => (v ?? '').trim().length < 5 ? 'Enter the full address' : null,
      ),
    ],
  );
}

/// Name field that suggests existing customers (by name or mobile) as you type.
class _CustomerSuggestField extends ConsumerStatefulWidget {
  const _CustomerSuggestField({required this.controller, required this.contact});

  final TextEditingController controller;
  final TextEditingController contact;

  @override
  ConsumerState<_CustomerSuggestField> createState() => _CustomerSuggestFieldState();
}

class _CustomerSuggestFieldState extends ConsumerState<_CustomerSuggestField> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Autocomplete<CustomerHit>(
    textEditingController: widget.controller,
    focusNode: _focus,
    displayStringForOption: (c) => c.name,
    optionsBuilder: (value) async {
      final q = value.text.trim();
      if (q.length < 2) return const [];
      try {
        return await ref.read(bookingRepositoryProvider).searchCustomers(q);
      } on ApiException {
        return const [];
      }
    },
    onSelected: (c) {
      if (c.mobile != null) widget.contact.text = c.mobile!;
    },
    optionsViewBuilder: (context, onSelected, options) => Align(
      alignment: Alignment.topLeft,
      child: Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 240, maxWidth: 360),
          child: ListView(
            padding: EdgeInsets.zero,
            shrinkWrap: true,
            children: [
              for (final c in options)
                ListTile(
                  dense: true,
                  title: Text(c.name),
                  subtitle: Text([c.mobile, c.code].nonNulls.join(' · ')),
                  onTap: () => onSelected(c),
                ),
            ],
          ),
        ),
      ),
    ),
    fieldViewBuilder: (context, ctl, focus, onSubmit) => TextFormField(
      controller: ctl,
      focusNode: focus,
      textCapitalization: TextCapitalization.words,
      decoration: const InputDecoration(labelText: 'Name', prefixIcon: Icon(Icons.person_outline)),
      validator: (v) => (v ?? '').trim().isEmpty ? 'Enter the name' : null,
    ),
  );
}

class _BusinessCustomerPicker extends ConsumerWidget {
  const _BusinessCustomerPicker({required this.selectedName, required this.onPicked});

  final String? selectedName;
  final void Function(CustomerDetail? detail) onPicked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> pick() async {
      final hit = await showModalBottomSheet<CustomerHit>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => const CustomerSearchSheet(),
      );
      if (hit == null || !context.mounted) return;
      try {
        onPicked(await ref.read(bookingRepositoryProvider).customer(hit.id));
      } on ApiException catch (e) {
        if (context.mounted) showFailure(context, e);
      }
    }

    final picked = selectedName != null;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          colors: picked
              ? [AppColors.primary, AppColors.primaryDark]
              : [AppColors.primaryLight, AppColors.primaryLight],
        ),
        border: picked ? null : Border.all(color: AppColors.primary.withValues(alpha: 0.35)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: ListTile(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          leading: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: picked ? Colors.white24 : AppColors.tint(AppColors.primary),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(Icons.business_center_outlined, color: picked ? Colors.white : AppColors.primary),
          ),
          title: Text(
            selectedName ?? 'Business customer (optional)',
            style: TextStyle(fontWeight: FontWeight.w700, color: picked ? Colors.white : AppColors.textPrimary),
          ),
          subtitle: Text(
            picked ? 'Business booking · customer rates' : 'Pick to use their address and pricing',
            style: TextStyle(color: picked ? Colors.white : AppColors.textSecondary),
          ),
          trailing: picked
              ? IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => onPicked(null),
                )
              : const Icon(Icons.chevron_right, color: AppColors.primary),
          onTap: pick,
        ),
      ),
    );
  }
}

class CustomerSearchSheet extends ConsumerStatefulWidget {
  const CustomerSearchSheet({super.key});

  @override
  ConsumerState<CustomerSearchSheet> createState() => _CustomerSearchSheetState();
}

class _CustomerSearchSheetState extends ConsumerState<CustomerSearchSheet> {
  Timer? _debounce;
  Future<List<CustomerHit>>? _results;

  void _search(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      setState(() => _results = ref.read(bookingRepositoryProvider).searchCustomers(q.trim(), businessOnly: true));
    });
  }

  @override
  void initState() {
    super.initState();
    _results = ref.read(bookingRepositoryProvider).searchCustomers('', businessOnly: true);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.7,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              autofocus: true,
              onChanged: _search,
              decoration: const InputDecoration(hintText: 'Search business customer', prefixIcon: Icon(Icons.search)),
            ),
          ),
          Expanded(
            child: FutureBuilder<List<CustomerHit>>(
              future: _results,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) return const LoadingView();
                if (snap.hasError) return ErrorView(error: snap.error!);
                final list = snap.data ?? const [];
                if (list.isEmpty) return const EmptyView(message: 'No business customers found.');
                return ListView(
                  children: [
                    for (final c in list)
                      ListTile(
                        leading: const IconBadge(Icons.business_center_outlined, color: AppColors.primary),
                        title: Text(c.name),
                        subtitle: Text([c.code, c.mobile].nonNulls.join(' · ')),
                        onTap: () => Navigator.pop(context, c),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}

class AreaPicker extends StatelessWidget {
  const AreaPicker({super.key, required this.areas, required this.selected, required this.onChanged});

  final List<PincodeArea> areas;
  final String? selected;
  final void Function(PincodeArea area) onChanged;

  @override
  Widget build(BuildContext context) {
    // The primary area is the default, as on the web booking screen.
    final current = selected ?? areas.where((a) => a.primary).firstOrNull?.areaId;
    if (selected == null && current != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => onChanged(areas.firstWhere((a) => a.areaId == current)));
    }
    return DropdownButtonFormField<String>(
      initialValue: current,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Destination area', prefixIcon: Icon(Icons.map_outlined)),
      items: [
        for (final a in areas)
          DropdownMenuItem(
            value: a.areaId,
            child: Text(a.oda ? '${a.label} (ODA)' : a.label, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (id) => onChanged(areas.firstWhere((a) => a.areaId == id)),
      validator: (v) => v == null ? 'Pick the destination area' : null,
    );
  }
}

class _ItemCard extends StatelessWidget {
  const _ItemCard({
    super.key,
    required this.index,
    required this.item,
    required this.canRemove,
    required this.onChanged,
    required this.onRemove,
  });

  final int index;
  final ItemDraft item;
  final bool canRemove;
  final void Function(ItemDraft item) onChanged;
  final VoidCallback onRemove;

  ItemDraft _with({
    String? name,
    int? qty,
    Object? weight = _k,
    Object? l = _k,
    Object? w = _k,
    Object? h = _k,
    Object? value = _k,
  }) => ItemDraft(
    name: name ?? item.name,
    quantity: qty ?? item.quantity,
    weight: weight == _k ? item.weight : weight as num?,
    length: l == _k ? item.length : l as num?,
    width: w == _k ? item.width : w as num?,
    height: h == _k ? item.height : h as num?,
    declaredValue: value == _k ? item.declaredValue : value as num?,
  );

  static const _k = Object();

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.tint(AppColors.purple),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '${index + 1}',
                  style: const TextStyle(color: AppColors.purple, fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(width: 10),
              Text('Package ${index + 1}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              const Spacer(),
              if (canRemove)
                IconButton(tooltip: 'Remove package', icon: const Icon(Icons.delete_outline), onPressed: onRemove),
            ],
          ),
          const SizedBox(height: 10),
          TextFormField(
            initialValue: item.name,
            decoration: const InputDecoration(labelText: 'Description'),
            onChanged: (v) => onChanged(_with(name: v)),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _NumberField(
                  label: 'Quantity',
                  initial: item.quantity,
                  integer: true,
                  required: true,
                  onChanged: (v) => onChanged(_with(qty: (v ?? 1).toInt())),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _NumberField(
                  label: 'Total weight (kg)',
                  initial: item.weight,
                  required: true,
                  onChanged: (v) => onChanged(_with(weight: v)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _NumberField(
                  label: 'L (cm)',
                  initial: item.length,
                  onChanged: (v) => onChanged(_with(l: v)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _NumberField(
                  label: 'W (cm)',
                  initial: item.width,
                  onChanged: (v) => onChanged(_with(w: v)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _NumberField(
                  label: 'H (cm)',
                  initial: item.height,
                  onChanged: (v) => onChanged(_with(h: v)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _NumberField(
            label: 'Declared value (₹)',
            initial: item.declaredValue,
            required: true,
            onChanged: (v) => onChanged(_with(value: v)),
          ),
        ],
      ),
    ),
  );
}

/// A worked-out value shown like a field but not editable.
class _ComputedField extends StatelessWidget {
  const _ComputedField({required this.label, required this.value, this.note});

  final String label;
  final String value;
  final String? note;

  @override
  Widget build(BuildContext context) => InputDecorator(
    decoration: InputDecoration(
      labelText: label,
      helperText: note,
      filled: true,
      fillColor: AppColors.background,
      suffixIcon: const Icon(Icons.lock_outline, size: 18),
    ),
    child: Text(value.isEmpty ? '–' : value, style: const TextStyle(fontWeight: FontWeight.w600)),
  );
}

class _NumberField extends StatelessWidget {
  const _NumberField({
    required this.label,
    required this.onChanged,
    this.initial,
    this.hint,
    this.integer = false,
    this.required = false,
  });

  final String label;
  final num? initial;
  final String? hint;
  final bool integer;
  final bool required;
  final void Function(num? v) onChanged;

  @override
  Widget build(BuildContext context) => TextFormField(
    initialValue: initial?.toString() ?? '',
    keyboardType: TextInputType.numberWithOptions(decimal: !integer),
    inputFormatters: [FilteringTextInputFormatter.allow(integer ? RegExp(r'\d') : RegExp(r'[\d.]'))],
    decoration: InputDecoration(labelText: label, hintText: hint),
    onChanged: (v) => onChanged(num.tryParse(v)),
    validator: (v) {
      final n = num.tryParse(v ?? '');
      if (n == null) return required ? 'Required' : null;
      if (n <= 0) return 'Must be more than 0';
      return null;
    },
  );
}

/// Document / Parcel buttons, as on the web; each is the company's matching Package Type.
class _PackageTypeButtons extends ConsumerWidget {
  const _PackageTypeButtons({required this.draft});

  final BookingDraft draft;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final types = ref.watch(packageTypesProvider);
    return switch (types) {
      AsyncData(value: final list) => SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: true, label: Text('Document'), icon: Icon(Icons.description_outlined)),
          ButtonSegment(value: false, label: Text('Parcel'), icon: Icon(Icons.inventory_2_outlined)),
        ],
        selected: {draft.packageTypeId != null && draft.packageTypeId == packageTypeFor(list, document: true)},
        onSelectionChanged: (s) => ref
            .read(bookingDraftProvider.notifier)
            .update((x) => x.copyWith(packageTypeId: packageTypeFor(list, document: s.first))),
      ),
      AsyncError(:final error) => ErrorView(error: error, onRetry: () => ref.invalidate(packageTypesProvider)),
      _ => const LinearProgressIndicator(),
    };
  }
}

/// The web's Mode of Dispatch: every service type priced for this destination and weight, cheapest first, with
/// its rate and time to deliver. Modes with no charges set up are left out. The cheapest is chosen to start with.
class _ModesOfDispatch extends ConsumerWidget {
  const _ModesOfDispatch({required this.draft});

  final BookingDraft draft;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final branchId = ref.read(sessionProvider)?.operatingBranchId;
    final services = ref.watch(serviceTypesProvider);
    if (services case AsyncError(:final error)) {
      return ErrorView(error: error, onRetry: () => ref.invalidate(serviceTypesProvider));
    }
    final list = services.value;
    if (list == null || branchId == null) return const LinearProgressIndicator();
    final args = _RatesArgs(draft, branchId, list);
    final rates = ref.watch(_modeRatesProvider(args));
    void choose(String? id) => ref.read(bookingDraftProvider.notifier).update((x) => x.copyWith(serviceTypeId: id));
    return switch (rates) {
      AsyncData(value: final modes) => () {
        final keep = modes.any((m) => m.serviceTypeId == draft.serviceTypeId);
        final pick = modes.isEmpty ? null : modes.first.serviceTypeId;
        if (!keep && draft.serviceTypeId != pick) WidgetsBinding.instance.addPostFrameCallback((_) => choose(pick));
        if (modes.isEmpty) {
          return const Text(
            'No delivery mode has charges set up for this destination and weight.',
            style: TextStyle(color: AppColors.danger),
          );
        }
        return Column(
          children: [
            for (final m in modes)
              _ModeTile(
                mode: m,
                selected: m.serviceTypeId == draft.serviceTypeId,
                onTap: () => choose(m.serviceTypeId),
              ),
          ],
        );
      }(),
      AsyncError(:final error) => ErrorView(error: error, onRetry: () => ref.invalidate(_modeRatesProvider(args))),
      _ => const Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Getting rates for every mode…', style: TextStyle(color: AppColors.textSecondary)),
          SizedBox(height: 8),
          LinearProgressIndicator(),
        ],
      ),
    };
  }
}

class _ModeTile extends StatelessWidget {
  const _ModeTile({required this.mode, required this.selected, required this.onTap});

  final ModeRate mode;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final days = mode.days;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? AppColors.indigo.withValues(alpha: 0.08) : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: selected ? AppColors.indigo : AppColors.border, width: selected ? 1.5 : 1),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  selected ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: selected ? AppColors.indigo : AppColors.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(mode.name.toUpperCase(), style: const TextStyle(fontWeight: FontWeight.w700)),
                      if (days != null)
                        Text(
                          days == 1 ? '1 day' : '$days days',
                          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                        ),
                    ],
                  ),
                ),
                Text('Rate ₹${mode.freight.round()}', style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Payment mode as buttons, as on the web's Payment section.
class _PaymentButtons extends StatelessWidget {
  const _PaymentButtons({required this.options, required this.value, required this.onChanged, required this.onRetry});

  final AsyncValue<List<Option>> options;
  final String? value;
  final void Function(String id) onChanged;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => switch (options) {
    AsyncData(value: final list) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final o in list)
          ChoiceChip(label: Text(o.name), selected: o.id == value, onSelected: (_) => onChanged(o.id)),
      ],
    ),
    AsyncError(:final error) => ErrorView(error: error, onRetry: onRetry),
    _ => const LinearProgressIndicator(),
  };
}

/// White summary card: small caps heading, optional Edit link, then [children].
class _SummaryPanel extends StatelessWidget {
  const _SummaryPanel({required this.title, required this.children, this.onEdit, this.trailing});

  final String title;
  final List<Widget> children;
  final VoidCallback? onEdit;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: _Caps(title)),
              ?trailing,
              if (onEdit != null) _EditLink(onEdit!),
            ],
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    ),
  );
}

class _Caps extends StatelessWidget {
  const _Caps(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    style: const TextStyle(
      fontSize: 11,
      letterSpacing: 0.8,
      fontWeight: FontWeight.w700,
      color: AppColors.textSecondary,
    ),
  );
}

class _EditLink extends StatelessWidget {
  const _EditLink(this.onTap);

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onTap,
    style: TextButton.styleFrom(
      minimumSize: const Size(44, 32),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
    ),
    child: const Text('Edit', style: TextStyle(fontSize: 13)),
  );
}

class _Tag extends StatelessWidget {
  const _Tag(this.text, this.color);

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(color: AppColors.tint(color), borderRadius: BorderRadius.circular(8)),
    child: Text(
      text,
      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
    ),
  );
}

/// Shipment number, origin → destination, service and the booking terms.
class _RouteCard extends StatelessWidget {
  const _RouteCard({
    required this.draft,
    required this.service,
    required this.payment,
    required this.onEdit,
    required this.onEditService,
  });

  final BookingDraft draft;
  final String? service;
  final String? payment;
  final VoidCallback onEdit;
  final VoidCallback onEditService;

  @override
  Widget build(BuildContext context) {
    final d = draft;
    final number = d.manualShipmentNumber.trim();
    const pin = TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: 0.5);
    const sub = TextStyle(fontSize: 12, color: AppColors.textSecondary);
    final dash = Expanded(child: Container(height: 1.5, color: AppColors.border));

    return _SummaryPanel(
      title: 'Shipment No.',
      onEdit: onEdit,
      trailing: number.isEmpty
          ? const _Tag('Auto-generate', AppColors.warning)
          : Text(number, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
      children: [
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(d.pickupPincode.isEmpty ? '–' : d.pickupPincode, style: pin),
                  const Text('Origin', style: sub),
                ],
              ),
            ),
            SizedBox(
              width: 96,
              child: Column(
                children: [
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      dash,
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 6),
                        child: Icon(Icons.local_shipping_outlined, size: 20, color: AppColors.primary),
                      ),
                      dash,
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    service ?? '–',
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(d.deliveryPincode.isEmpty ? '–' : d.deliveryPincode, style: pin),
                  Text(
                    d.destinationAreaLabel ?? 'Destination',
                    textAlign: TextAlign.right,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: sub,
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _Tag(d.deliveryType == 'OFFICE' ? 'Office collection' : 'Door delivery', AppColors.info),
            if (payment != null) _Tag(payment!, AppColors.success),
            if (d.insuranceApplicable) const _Tag('Insurance / FOV', AppColors.primary),
            if (d.appointmentDelivery)
              _Tag(
                [
                  'Appointment',
                  Fmt.date(d.appointmentDate),
                  d.appointmentTimeSlot.trim(),
                ].where((x) => x.isNotEmpty && x != '–').join(' · '),
                AppColors.warning,
              ),
            if (d.pickupNo case final no?) _Tag('Pickup $no', AppColors.neutral),
            InkWell(
              onTap: onEditService,
              borderRadius: BorderRadius.circular(8),
              child: const Padding(
                padding: EdgeInsets.all(4),
                child: Text('Change service', style: TextStyle(fontSize: 12, color: AppColors.primary)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Consignor and consignee side by side, as on the printed shipment copy.
class _PartiesCard extends StatelessWidget {
  const _PartiesCard({required this.draft, required this.onEdit});

  final BookingDraft draft;
  final VoidCallback onEdit;

  Widget _party(String title, String name, String contact, String address) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _Caps(title),
      const SizedBox(height: 4),
      Text(name.trim().isEmpty ? '–' : name.trim(), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
      if (contact.trim().isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(contact.trim(), style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
        ),
      if (address.trim().isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(address.trim(), style: const TextStyle(fontSize: 13, color: AppColors.textSecondary)),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final d = draft;
    return _SummaryPanel(
      title: 'Sender and receiver',
      onEdit: onEdit,
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: _party('Consignor', d.senderName, d.senderContact, d.senderAddress)),
              Container(width: 1, margin: const EdgeInsets.symmetric(horizontal: 12), color: AppColors.border),
              Expanded(child: _party('Consignee', d.receiverName, d.receiverContact, d.receiverAddress)),
            ],
          ),
        ),
        if (d.remarks.trim().isNotEmpty) ...[const Divider(height: 20), InfoRow('Remarks', d.remarks.trim())],
      ],
    );
  }
}

/// Count and weights as tiles, then the values.
class _PackagesCard extends StatelessWidget {
  const _PackagesCard({required this.draft, required this.preview, required this.onEdit});

  final BookingDraft draft;
  final BookingPreview? preview;
  final VoidCallback onEdit;

  Widget _tile(String value, String label) => Expanded(
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
      decoration: BoxDecoration(color: AppColors.field, borderRadius: BorderRadius.circular(10)),
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(value, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(fontSize: 11, color: AppColors.textSecondary)),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final d = draft;
    return _SummaryPanel(
      title: 'Package details',
      onEdit: onEdit,
      children: [
        Row(
          children: [
            _tile('${d.packageCount} / ${d.totalQuantity}', 'Pkgs / pcs'),
            const SizedBox(width: 8),
            _tile(Fmt.kg(d.totalActualWeight), 'Actual wt.'),
            const SizedBox(width: 8),
            _tile(Fmt.kg(preview?.chargeableWeight), 'Chargeable wt.'),
          ],
        ),
        const SizedBox(height: 6),
        if (d.businessCustomerName case final name?) InfoRow('Business customer', name),
        InfoRow('Declared value', Fmt.money(d.declaredValue)),
        if (d.invoiceAmount != null) InfoRow('Invoice value', Fmt.money(d.invoiceAmount)),
        if (d.ewayInvoiceNumber.trim().isNotEmpty) InfoRow('E-Way Bill invoice', d.ewayInvoiceNumber.trim()),
      ],
    );
  }
}

/// Stays under the summary: the amount to collect and the one action.
class _ConfirmBar extends StatelessWidget {
  const _ConfirmBar({required this.net, required this.submitting, required this.onConfirm});

  final num? net;
  final bool submitting;
  final VoidCallback? onConfirm;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      color: AppColors.surface,
      border: Border(top: BorderSide(color: AppColors.border)),
      boxShadow: [BoxShadow(color: AppColors.shadow, blurRadius: 12, offset: Offset(0, -3))],
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
        child: Row(
          children: [
            Expanded(
              flex: 5,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    net != null ? 'Net amount' : 'Amount',
                    style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      net != null ? Fmt.money(net) : 'Set at booking',
                      style: TextStyle(
                        fontSize: net != null ? 22 : 15,
                        fontWeight: FontWeight.w800,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 6,
              child: FilledButton.icon(
                onPressed: onConfirm,
                icon: submitting
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                      )
                    : const Icon(Icons.check),
                label: Text(submitting ? 'Booking…' : 'Confirm booking'),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
