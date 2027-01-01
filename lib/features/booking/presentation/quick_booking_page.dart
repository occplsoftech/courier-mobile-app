import 'dart:async';

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/permissions.dart';
import '../../../core/format.dart';
import '../../../core/platform.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/ui.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/data/session.dart';
import '../../masters/data/masters.dart';
import '../application/booking_draft.dart';
import '../data/booking_repository.dart';
import '../data/party_text.dart';
import 'booking_page.dart';
import 'photo_details.dart';

/// The roles that see Quick Booking on the web branch login (the counter desk and its managers), when they can book,
/// and the delivery boy who has been given the booking permission (a credit client's parcel, picked up on his round).
const quickBookingRoles = {
  'COMPANY_ADMIN',
  'BRANCH_MANAGER',
  'HUB_MANAGER',
  'BOOKING_OPERATOR',
  'DELIVERY_OPERATOR',
  'DELIVERY_PERSON',
};

bool canQuickBook(Session? s) =>
    s != null && s.can(Permissions.shipmentCreate) && s.roles.any(quickBookingRoles.contains);

/// One shipment booked on this screen, for the "Booked this session" list.
class _Booked {
  const _Booked({
    required this.id,
    required this.number,
    required this.consignee,
    required this.to,
    required this.pieces,
    required this.grams,
    this.service,
  });

  final String id;
  final String number;
  final String consignee;
  final String to;
  final int pieces;
  final int grams;
  final String? service;
}

/// Fields that can be kept for the next parcel.
enum _F { client, consignor, fromPin, type, number, pieces, weight, consignee, toPin, address, phone, value, collect }

const _labels = {
  _F.client: 'Credit client',
  _F.consignor: 'Consignor name',
  _F.fromPin: 'Sender pincode',
  _F.type: 'Parcel type',
  _F.number: 'Shipment No',
  _F.pieces: 'Pieces',
  _F.weight: 'Weight (g)',
  _F.consignee: 'Consignee name',
  _F.toPin: 'Receiver pincode',
  _F.address: 'Address',
  _F.phone: 'Phone',
  _F.value: 'Declared value (₹)',
  _F.collect: 'Amount to collect (₹)',
};

/// The batch: kept from the start, since it rarely changes within a run of parcels (as on the web).
const _batch = {_F.client, _F.consignor, _F.fromPin, _F.type};

const _noRate = 'No service has a rate for this client and destination.';

/// Quick booking, as on the web branch login: a credit client's parcels booked one after another on one screen,
/// To Be Billed to the client. The batch (client, consignor, sender pincode, parcel type) stays for every parcel;
/// any other field can be kept too. Every service is priced for the client, the cheapest is picked.
class QuickBookingPage extends ConsumerStatefulWidget {
  const QuickBookingPage({super.key});

  @override
  ConsumerState<QuickBookingPage> createState() => _QuickBookingPageState();
}

class _QuickBookingPageState extends ConsumerState<QuickBookingPage> {
  final _text = {
    for (final f in _F.values)
      if (f != _F.client && f != _F.type) f: TextEditingController(),
  };
  final _locked = {..._batch};

  CustomerDetail? _client;
  bool _document = false;

  /// HUB or CUSTOMER, for the whole batch; offered at a hub only.
  String _bookedAt = 'HUB';

  List<PincodeArea>? _areas;
  String? _areaId;
  String? _areasFor;

  List<ModeRate>? _rates;
  bool _ratesLoading = false;
  int _rateSeq = 0;
  String? _serviceId;

  String? _error;
  bool _busy = false;
  String? _key;
  final _done = <_Booked>[];

  String _v(_F f) => _text[f]!.text.trim();
  int get _pieces => int.tryParse(_v(_F.pieces)) ?? 0;
  int get _grams => int.tryParse(_v(_F.weight)) ?? 0;
  num get _value => num.tryParse(_v(_F.value)) ?? 0;

  /// Optional: what the rider collects from the receiver for the client. The booking stays To Be Billed.
  num? get _collect => switch (num.tryParse(_v(_F.collect))) {
    final n? when n > 0 => n,
    _ => null,
  };
  bool _pin(String s) => RegExp(r'^\d{6}$').hasMatch(s);

  @override
  void dispose() {
    for (final c in _text.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Any change makes it another booking, and may change the price.
  void _changed() {
    _key = null;
    setState(() => _error = null);
    unawaited(_loadAreas());
    unawaited(_price());
  }

  Future<void> _loadAreas() async {
    final pin = _v(_F.toPin);
    if (pin == _areasFor) return;
    _areasFor = pin;
    setState(() {
      _areas = null;
      _areaId = null;
    });
    if (!_pin(pin)) return;
    try {
      final areas = await ref.read(mastersRepositoryProvider).pincodeAreas(pin);
      if (!mounted || _areasFor != pin) return;
      setState(() {
        _areas = areas;
        _areaId = (areas.where((a) => a.primary).firstOrNull ?? areas.firstOrNull)?.areaId;
      });
      unawaited(_price());
    } catch (e) {
      if (mounted && _areasFor == pin) setState(() => _areas = const []);
    }
  }

  String? get _packageTypeId {
    final types = ref.read(packageTypesProvider).value;
    return types == null ? null : packageTypeFor(types, document: _document);
  }

  BookingDraft _draft({String? serviceTypeId, String? paymentModeId}) {
    final c = _client;
    final kg = _grams / 1000;
    final mobile = (c?.mobile ?? '').replaceAll(RegExp(r'\D'), '');
    return BookingDraft(
      bookedVia: 'QUICK',
      // Booked at Customer is for hub bookings only.
      bookedAt: atHubBranch(ref, listen: false) ? _bookedAt : 'HUB',
      businessCustomerId: c?.id,
      businessCustomerName: c?.name,
      manualShipmentNumber: _v(_F.number),
      senderName: _v(_F.consignor),
      senderContact: mobile.length > 10 ? mobile.substring(mobile.length - 10) : mobile,
      senderAddress: c?.billingAddress ?? _v(_F.fromPin),
      receiverName: _v(_F.consignee),
      receiverContact: _v(_F.phone),
      receiverAddress: _v(_F.address),
      pickupPincode: _v(_F.fromPin),
      deliveryPincode: _v(_F.toPin),
      destinationAreaId: _areaId,
      deliveryType: 'DOOR',
      items: [ItemDraft(name: _document ? 'Document' : 'Parcel', quantity: _pieces, weight: kg, declaredValue: _value)],
      numberOfPackages: _pieces,
      serviceTypeId: serviceTypeId,
      packageTypeId: _packageTypeId,
      paymentModeId: paymentModeId,
      codAmount: _collect,
      remarks: 'Quick Booking',
    );
  }

  /// Prices every service for this parcel once the client, destination, pieces and weight are in.
  Future<void> _price() async {
    final branchId = ref.read(sessionProvider)?.operatingBranchId;
    final ready =
        _client != null && _pin(_v(_F.toPin)) && _areaId != null && _pieces > 0 && _grams > 0 && branchId != null;
    final seq = ++_rateSeq;
    if (!ready) {
      setState(() {
        _rates = null;
        _ratesLoading = false;
        _serviceId = null;
      });
      return;
    }
    setState(() => _ratesLoading = true);
    try {
      final services = await ref.read(serviceTypesProvider.future);
      await ref.read(packageTypesProvider.future);
      final rates = await ref
          .read(bookingRepositoryProvider)
          .modeRates(_draft(), branchId: branchId, services: services);
      if (!mounted || seq != _rateSeq) return;
      setState(() {
        _rates = rates;
        _ratesLoading = false;
        if (!rates.any((r) => r.serviceTypeId == _serviceId)) _serviceId = rates.firstOrNull?.serviceTypeId;
      });
    } catch (e) {
      if (!mounted || seq != _rateSeq) return;
      setState(() {
        _rates = null;
        _ratesLoading = false;
        _error = 'Could not get the rates. Check the connection and try again.';
      });
    }
  }

  Future<void> _pickClient() async {
    final hit = await showModalBottomSheet<CustomerHit>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const CustomerSearchSheet(),
    );
    if (hit == null || !mounted) return;
    CustomerDetail client;
    try {
      client = await ref.read(bookingRepositoryProvider).customer(hit.id);
    } catch (e) {
      if (mounted) showFailure(context, e);
      return;
    }
    if (!mounted) return;
    final consignor = _text[_F.consignor]!;
    // The consignor is the client unless another name was typed.
    if (consignor.text.trim().isEmpty || consignor.text.trim() == _client?.name) consignor.text = client.name;
    _client = client;
    _changed();
  }

  /// A photo of the address label or bill fills the consignee: name, phone, address and pincode, after a check.
  Future<void> _fromPhoto() async {
    final read = await readPartyPhoto(context, ref, PartySide.receiver);
    if (read == null || !mounted) return;
    final edited = await showPartyReview(
      context,
      PartySide.receiver,
      read.parties.of(PartySide.receiver),
      current: PartyDetails(
        name: _v(_F.consignee),
        contact: _v(_F.phone),
        address: _v(_F.address),
        pincode: _v(_F.toPin),
      ),
      rawText: read.parties.rawText,
      photo: read.photo,
    );
    if (edited == null || !mounted) return;
    final phone = edited.contact.replaceAll(RegExp(r'\D'), '');
    _text[_F.consignee]!.text = edited.name;
    // The last 10 digits: a mobile number without its +91 or 0.
    _text[_F.phone]!.text = phone.length > 10 ? phone.substring(phone.length - 10) : phone;
    _text[_F.address]!.text = edited.address;
    _text[_F.toPin]!.text = edited.pincode;
    _changed();
  }

  Future<void> _scan() async {
    final code = (await ref.read(bookingScannerProvider)(context))?.trim().toUpperCase();
    if (code == null || code.isEmpty || !mounted) return;
    _text[_F.number]!.text = code;
    _changed();
  }

  String? _missing() {
    if (_client == null) return 'Choose the credit client.';
    if (_v(_F.consignor).isEmpty) return 'Consignor name is required.';
    if (!_pin(_v(_F.fromPin))) return 'Sender pincode must be 6 digits.';
    if (_pieces <= 0) return 'Pieces is required.';
    if (_grams <= 0) return 'Weight is required.';
    if (_v(_F.consignee).isEmpty) return 'Consignee name is required.';
    if (!_pin(_v(_F.toPin))) return 'Receiver pincode must be 6 digits.';
    if (_areas != null && _areas!.isEmpty) return 'Receiver pincode ${_v(_F.toPin)} is not in the pincode list.';
    if (_areaId == null) return 'Getting the receiver area… try again in a moment.';
    if (_v(_F.address).isEmpty) return 'Address is required.';
    if (!RegExp(r'^\d{10}$').hasMatch(_v(_F.phone))) return 'Phone must be 10 digits.';
    if (_value <= 0) return 'Declared value is required.';
    if (_ratesLoading || _rates == null) return 'Getting the rates… try again in a moment.';
    if (_rates!.isEmpty) return _noRate;
    if (_serviceId == null) return 'Choose a service.';
    return null;
  }

  Future<void> _book() async {
    if (_busy) return;
    final missing = _missing();
    if (missing != null) {
      setState(() => _error = missing);
      return;
    }
    final branchId = ref.read(sessionProvider)?.operatingBranchId;
    if (branchId == null) {
      setState(() => _error = 'Your user has no booking branch.');
      return;
    }
    final modes = await ref.read(paymentModesProvider.future).catchError((_) => <Option>[]);
    final tbb = modes.where((m) => m.code.toUpperCase() == 'TBB').firstOrNull;
    if (tbb == null) {
      setState(() => _error = 'The payment-mode list has no To Be Billed (TBB) mode. Add it under Masters.');
      return;
    }
    final draft = _draft(serviceTypeId: _serviceId, paymentModeId: tbb.id);
    final service = _rates!.where((r) => r.serviceTypeId == _serviceId).firstOrNull?.name;
    setState(() {
      _busy = true;
      _error = null;
    });
    final key = _key ??= newRequestKey();
    try {
      final created = await ref.read(bookingRepositoryProvider).create(draft, branchId: branchId, requestKey: key);
      if (!mounted) return;
      final city = _areas?.where((a) => a.areaId == _areaId).firstOrNull?.label;
      _done.insert(
        0,
        _Booked(
          id: created.id,
          number: created.number,
          consignee: _v(_F.consignee),
          to: [city, _v(_F.toPin)].nonNulls.join(' · '),
          pieces: _pieces,
          grams: _grams,
          service: service,
        ),
      );
      _nextParcel();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Booked ${created.number}.')));
    } catch (e) {
      // The key is kept: booking the same parcel again returns the first shipment if this one was saved.
      if (mounted) showFailure(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Clears what is not kept, ready for the next parcel.
  void _nextParcel() {
    for (final e in _text.entries) {
      if (!_locked.contains(e.key)) e.value.clear();
    }
    if (!_locked.contains(_F.client)) _client = null;
    if (!_locked.contains(_F.type)) _document = false;
    _changed();
  }

  void _toggleLock(_F f) => setState(() => _locked.contains(f) ? _locked.remove(f) : _locked.add(f));

  Widget _lock(_F f) {
    final on = _locked.contains(f);
    return IconButton(
      tooltip: on ? 'Clear ${_labels[f]} after booking' : 'Keep ${_labels[f]} for the next parcel',
      icon: Icon(on ? Icons.lock : Icons.lock_open, size: 20, color: on ? AppColors.primary : AppColors.textSecondary),
      onPressed: () => _toggleLock(f),
    );
  }

  Widget _field(
    _F f, {
    int digits = 0,
    String? hint,
    String? suffixText,
    Widget? extra,
    int maxLines = 1,
    TextCapitalization caps = TextCapitalization.none,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      controller: _text[f],
      maxLines: maxLines,
      textCapitalization: caps,
      keyboardType: digits > 0 ? TextInputType.number : null,
      inputFormatters: digits > 0
          ? [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(digits)]
          : null,
      onChanged: (_) => _changed(),
      decoration: InputDecoration(
        labelText: _labels[f],
        hintText: hint,
        suffixText: suffixText,
        suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [?extra, _lock(f)]),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final kg = _grams > 0 ? Fmt.kg(_grams / 1000) : null;
    final totalGrams = _done.fold<int>(0, (s, b) => s + b.grams);
    final count = '${_done.length} ${_done.length == 1 ? 'parcel' : 'parcels'} · ${Fmt.kg(totalGrams / 1000)}';
    return Scaffold(
      appBar: AppBar(
        title: const Text('Quick booking'),
        actions: [
          if (_done.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: Text(count, style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
        ],
      ),
      // One form, built whole, so a kept field and the Book button are always there to reach.
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionCard(
              title: 'Batch · kept for every parcel',
              icon: Icons.lock_outline,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const IconBadge(Icons.business_center_outlined, color: AppColors.primary),
                        title: Text(_client?.name ?? 'Choose credit client'),
                        subtitle: Text(_client == null ? 'Booked To Be Billed to this client' : 'Credit client · TBB'),
                        onTap: _busy ? null : _pickClient,
                      ),
                    ),
                    _lock(_F.client),
                  ],
                ),
                const SizedBox(height: 8),
                _field(_F.consignor, caps: TextCapitalization.words),
                _field(_F.fromPin, digits: 6),
                Row(
                  children: [
                    Expanded(
                      child: SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: false, label: Text('Parcel'), icon: Icon(Icons.inventory_2_outlined)),
                          ButtonSegment(value: true, label: Text('Document'), icon: Icon(Icons.description_outlined)),
                        ],
                        selected: {_document},
                        onSelectionChanged: (v) {
                          _document = v.first;
                          _changed();
                        },
                      ),
                    ),
                    _lock(_F.type),
                  ],
                ),
                if (atHubBranch(ref)) ...[
                  const SizedBox(height: 10),
                  Text.meaning(
                    'Booked at',
                    meaning: 'Booked at (where)',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  const SizedBox(height: 6),
                  SegmentedButton<String>(
                    key: const ValueKey('booked-at'),
                    segments: const [
                      ButtonSegment(value: 'HUB', label: Text('Hub'), icon: Icon(Icons.warehouse_outlined)),
                      ButtonSegment(value: 'CUSTOMER', label: Text('Customer'), icon: Icon(Icons.storefront_outlined)),
                    ],
                    selected: {_bookedAt},
                    onSelectionChanged: _busy ? null : (v) => setState(() => _bookedAt = v.first),
                  ),
                ],
              ],
            ),
            SectionCard(
              title: 'This parcel',
              icon: Icons.inventory_2_outlined,
              children: [
                // Reading text from a photo needs the phone app.
                if (!ref.watch(runsInBrowserProvider)) ...[
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _fromPhoto,
                    icon: const Icon(Icons.document_scanner_outlined),
                    label: const Text('Consignee from photo'),
                  ),
                  const SizedBox(height: 12),
                ],
                _field(
                  _F.number,
                  hint: 'Auto if empty',
                  extra: IconButton(
                    tooltip: 'Scan shipment no.',
                    icon: const Icon(Icons.qr_code_scanner),
                    onPressed: _scan,
                  ),
                ),
                _field(_F.pieces, digits: 5),
                _field(_F.weight, digits: 9, suffixText: kg),
                _field(_F.consignee, caps: TextCapitalization.words),
                _field(_F.toPin, digits: 6),
                if ((_areas?.length ?? 0) > 1)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: AreaPicker(
                      key: ValueKey(_areasFor),
                      areas: _areas!,
                      selected: _areaId,
                      onChanged: (a) {
                        if (a.areaId == _areaId) return;
                        _areaId = a.areaId;
                        _changed();
                      },
                    ),
                  ),
                if (_areas != null && _areas!.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      'Receiver pincode ${_v(_F.toPin)} is not in the pincode list.',
                      style: const TextStyle(color: AppColors.danger),
                    ),
                  ),
                _field(_F.address, maxLines: 2, caps: TextCapitalization.sentences),
                _field(_F.phone, digits: 10),
                _field(_F.value, digits: 9),
                _field(_F.collect, digits: 9, hint: 'Only if the receiver pays'),
              ],
            ),
            SectionCard(title: 'Service', icon: Icons.local_shipping_outlined, children: [_services()]),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  _error!,
                  style: const TextStyle(color: AppColors.danger, fontWeight: FontWeight.w600),
                ),
              ),
            FilledButton.icon(
              onPressed: _busy ? null : _book,
              icon: const Icon(Icons.bolt),
              label: Text(_busy ? 'Booking…' : 'Book shipment'),
            ),
            const SizedBox(height: 20),
            SectionCard(
              title: 'Booked this session',
              icon: Icons.history,
              children: [
                if (_done.isEmpty)
                  const Text('Each shipment you book is listed here.', style: TextStyle(color: AppColors.textSecondary))
                else
                  for (final b in _done)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(b.number, style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text(
                        [
                          b.consignee,
                          b.to,
                          ?b.service?.toUpperCase(),
                          '${b.pieces} pcs · ${Fmt.kg(b.grams / 1000)}',
                        ].join(' · '),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => context.push('/shipments/${b.id}'),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _services() {
    if (_ratesLoading) return const LinearProgressIndicator();
    final rates = _rates;
    if (rates == null) {
      return const Text(
        'Enter the client, receiver pincode, pieces and weight to see the services.',
        style: TextStyle(color: AppColors.textSecondary),
      );
    }
    if (rates.isEmpty) return const Text(_noRate, style: TextStyle(color: AppColors.danger));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final r in rates)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _ServiceTile(
              rate: r,
              selected: r.serviceTypeId == _serviceId,
              onTap: () => setState(() => _serviceId = r.serviceTypeId),
            ),
          ),
      ],
    );
  }
}

class _ServiceTile extends StatelessWidget {
  const _ServiceTile({required this.rate, required this.selected, required this.onTap});

  final ModeRate rate;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? AppColors.tint(AppColors.primary) : Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: selected ? AppColors.primary : AppColors.textSecondary.withValues(alpha: 0.3)),
    ),
    child: ListTile(
      onTap: onTap,
      leading: Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off, color: AppColors.primary),
      title: Text(rate.name.toUpperCase(), style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(
        [
          'Freight ${Fmt.money(rate.freight)}',
          if (rate.days != null) '${rate.days} ${rate.days == 1 ? 'day' : 'days'}',
        ].join(' · '),
      ),
    ),
  );
}
