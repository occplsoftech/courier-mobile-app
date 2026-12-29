import 'dart:typed_data';

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/format.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/result_animation.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/ui.dart';
import '../../auth/application/auth_controller.dart';
import '../../pod/data/pod_capture.dart';
import '../../wallet/presentation/wallet_widgets.dart';
import '../application/petty_cash_state.dart';
import '../data/petty_cash_models.dart';
import '../data/petty_cash_repository.dart';
import 'petty_cash_widgets.dart';

/// Who cash can be handed to: the branch's active users, the caller left out.
final _recipientsProvider = FutureProvider.autoDispose<List<Recipient>>(
  (ref) => ref.watch(pettyCashRepositoryProvider).recipients(),
);

const maybeSentMessage = 'It may have been sent. Check My Petty Cash before sending again.';

/// Hand over cash ([expense] false) or record money spent from it ([expense] true), as the web's cash dialog does.
/// Pops `true` once saved.
class CashEntryPage extends ConsumerStatefulWidget {
  const CashEntryPage({super.key, required this.expense});

  final bool expense;

  @override
  ConsumerState<CashEntryPage> createState() => _CashEntryPageState();
}

class _CashEntryPageState extends ConsumerState<CashEntryPage> {
  final _form = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _shipment = TextEditingController();
  final _reference = TextEditingController();
  final _remarks = TextEditingController();
  final _shipmentFocus = FocusNode();

  late DateTime _date = _today;
  String _mode = 'CASH';
  String? _toUserId;

  /// The user chose the recipient (or the desk) themselves: the branch manager is no longer pre-selected.
  bool _toChosen = false;
  String? _category;
  bool _categoryMissing = false;

  Uint8List? _photo;
  String? _photoUrl;
  bool _photoMissing = false;

  ShipmentDue? _due;
  String? _dueError;
  bool _dueChecking = false;
  String _checked = '';

  bool _busy = false;

  /// The answer to a send got lost: before sending again, look whether it landed.
  bool _maybeSent = false;

  /// Cash the user can still hand over or spend; null until loaded.
  num? _free;
  bool _built = false;

  bool get _expense => widget.expense;
  DateTime get _today {
    final t = ref.read(pettyTodayProvider);
    return DateTime(t.year, t.month, t.day);
  }

  bool get _photoRequired => !_expense && _toUserId == null;
  bool get _instant => _expense && instantExpenses.contains(_category);
  Color get _color => _expense ? AppColors.orange : AppColors.primary;

  @override
  void initState() {
    super.initState();
    _shipmentFocus.addListener(() {
      if (!_shipmentFocus.hasFocus) _checkShipment();
    });
    // A handover goes to the branch manager unless the user picks someone else.
    if (!_expense) {
      ref.listenManual(_recipientsProvider, (_, next) {
        final manager = next.value?.where((p) => p.branchManager).firstOrNull;
        if (manager == null || _toChosen || _toUserId != null || !mounted) return;
        setState(() => _toUserId = manager.userId);
      }, fireImmediately: true);
    }
    // Listening keeps the figures loaded when the form is opened straight from Home.
    ref.listenManual(pettyCashProvider, (_, next) {
      final v = next.value;
      if (v == null || _free != null) return;
      void apply() {
        _free = v.row.free;
        // A handover starts with everything held; an expense with nothing.
        if (!_expense && v.row.free > 0 && _amount.text.isEmpty) _amount.text = _plain(v.row.free);
      }

      // Already loaded: set before the first build, where setState is not allowed.
      _built ? setState(apply) : apply();
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    _amount.dispose();
    _shipment.dispose();
    _reference.dispose();
    _remarks.dispose();
    _shipmentFocus.dispose();
    super.dispose();
  }

  static String _plain(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);

  Future<void> _checkShipment() async {
    final number = _shipment.text.trim().toUpperCase();
    if (number == _checked) return;
    setState(() {
      _checked = number;
      _due = null;
      _dueError = null;
      _dueChecking = number.isNotEmpty;
    });
    if (number.isEmpty) return;
    try {
      final due = await ref.read(pettyCashRepositoryProvider).shipmentDue(number);
      if (!mounted || _checked != number) return;
      setState(() {
        _dueChecking = false;
        _due = due;
        // Raised to cover what is due; never lowered.
        if (!((num.tryParse(_amount.text) ?? 0) >= due.amount)) _amount.text = _plain(due.amount);
      });
    } on ApiException catch (e) {
      if (!mounted || _checked != number) return;
      setState(() {
        _dueChecking = false;
        _dueError = e.message;
      });
    }
  }

  Future<void> _pick(ImageSource source) async {
    final Uint8List? bytes;
    try {
      bytes = await ref.read(podImagePickerProvider)(source);
    } catch (_) {
      if (mounted) {
        showFailure(context, const ApiException(ApiErrorKind.validation, 'Photo could not be read. Try again.'));
      }
      return;
    }
    if (bytes != null && mounted) {
      setState(() {
        _photo = bytes;
        _photoUrl = null;
        _photoMissing = false;
      });
    }
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: _today.subtract(const Duration(days: 92)),
      lastDate: _today,
    );
    if (d != null) setState(() => _date = d);
  }

  Map<String, dynamic> _body() {
    final session = ref.read(sessionProvider)!;
    final remarks = _remarks.text.trim();
    return _expense
        ? {
            'branchId': session.branchId,
            'amount': num.parse(_amount.text),
            'kind': 'EXPENSE',
            'category': _category,
            'handoverDate': Fmt.apiDate(_date),
            'remarks': remarks.isEmpty ? null : remarks,
            'proofImageUrl': _photoUrl,
          }
        : {
            'branchId': session.branchId,
            'amount': num.parse(_amount.text),
            'mode': _mode,
            'handoverDate': Fmt.apiDate(_date),
            'reference': _reference.text.trim().isEmpty ? null : _reference.text.trim(),
            'remarks': remarks.isEmpty ? null : remarks,
            'proofImageUrl': _photoUrl,
            'toUserId': _toUserId,
            'shipmentNumber': _due?.shipmentNumber,
          };
  }

  /// After a lost answer: the same send among today's, matched by its photo, or by amount, kind and date.
  Future<CashHandover?> _landed() async {
    final me = ref.read(sessionProvider)!.userId;
    final list = await ref.read(pettyCashRepositoryProvider).handovers(_date, _date, me);
    final amount = num.parse(_amount.text);
    return list.where((h) {
      if (h.userId != me || h.isExpense != _expense || h.amount != amount) return false;
      final url = _photoUrl;
      if (url != null && h.proofImageUrl != null) {
        return Uri.tryParse(h.proofImageUrl!)?.pathSegments.lastOrNull == Uri.tryParse(url)?.pathSegments.lastOrNull;
      }
      return true;
    }).firstOrNull;
  }

  Future<void> _send() async {
    final valid = _form.currentState!.validate();
    setState(() {
      _photoMissing = _photoRequired && _photo == null;
      _categoryMissing = _expense && _category == null;
    });
    if (_busy || !valid || _photoMissing || _categoryMissing) return;
    if (!_expense && _shipment.text.trim().isNotEmpty && _due == null) {
      await _checkShipment();
      if (_due == null) {
        setState(() => _dueError ??= 'Wait for the shipment to be checked, then send again.');
        return;
      }
    }
    setState(() => _busy = true);
    final repo = ref.read(pettyCashRepositoryProvider);
    try {
      var saved = _maybeSent ? await _landed() : null;
      if (saved == null) {
        if (_photo != null) {
          _photoUrl ??= await repo.uploadProof(
            _photo!,
            '${_expense ? 'expense-bill' : 'handover-proof'}-${DateTime.now().millisecondsSinceEpoch}.jpg',
          );
        }
        saved = await repo.submit(_body());
      }
      if (!mounted) return;
      refreshPettyCash(ref);
      showSubmitSuccess(
        context,
        _expense
            ? '${Fmt.money(saved.amount)} ${saved.categoryText}.'
            : '${Fmt.money(saved.amount)} to ${saved.toUserName ?? 'the branch desk'}. It leaves your cash once approved.',
        title: saved.status == 'APPROVED' ? 'Expense saved and approved.' : 'Sent for approval.',
      );
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (e.outcomeUnknown) _maybeSent = true;
      });
      if (e.outcomeUnknown) refreshPettyCash(ref);
      showSubmitFailure(
        context,
        e.outcomeUnknown ? const ApiException(ApiErrorKind.network, maybeSentMessage) : e,
        title: e.outcomeUnknown ? 'Not confirmed' : (_expense ? 'Expense not sent' : 'Handover not sent'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    _built = true;
    final free = _free;
    final amount = num.tryParse(_amount.text) ?? 0;
    final over = free != null && amount > free + 0.005;
    return Scaffold(
      appBar: AppBar(flexibleSpace: const AppBarGradient(), title: Text(_expense ? 'Add Expense' : 'Cash Handover')),
      body: ResponsiveBody(
        child: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (_maybeSent)
                const Padding(
                  padding: EdgeInsets.only(bottom: 14),
                  child: InfoBanner(icon: Icons.wifi_off, text: maybeSentMessage, color: AppColors.amber),
                ),
              if (_expense) _categoryCard(),
              AmountCard(
                color: _color,
                field: AmountField(
                  controller: _amount,
                  decimals: true,
                  max: 10000000,
                  onChanged: (_) => setState(() {}),
                ),
                caption: free == null
                    ? (_expense ? 'From the cash you hold' : 'Loading the cash you hold…')
                    : _expense
                    ? 'From the ${Fmt.money(free)} cash you hold'
                    : 'You hold ${Fmt.money(free)} not yet handed over',
                warning: over ? 'More than the ${Fmt.money(free)} you hold — check before sending.' : null,
              ),
              if (!_expense) ...[_toCard(), _modeCard()],
              _detailsCard(),
              _photoCard(),
            ],
          ),
        ),
      ),
      bottomNavigationBar: BottomAction(
        child: JobButton(
          label: _busy
              ? 'Sending…'
              : _instant
              ? 'Save expense'
              : 'Send for approval',
          icon: _instant ? Icons.check : Icons.send,
          colors: _instant
              ? const [Color(0xFF15803D), Color(0xFF0D7030)]
              : const [Color(0xFFE8274F), AppColors.primaryDark],
          onPressed: _busy ? null : _send,
        ),
      ),
    );
  }

  Widget _categoryCard() => SectionCard(
    title: 'Spent on',
    icon: Icons.category_outlined,
    color: AppColors.orange,
    children: [
      LayoutBuilder(
        builder: (context, c) {
          final w = (c.maxWidth - 8) / 2;
          return Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (code, label) in expenseCategories)
                SizedBox(
                  width: code == 'OTHER' ? c.maxWidth : w,
                  child: ColourPick(
                    label: label,
                    icon: categoryLook(code).$2,
                    color: categoryLook(code).$1,
                    selected: _category == code,
                    badge: instantExpenses.contains(code) ? 'Instant' : null,
                    onTap: () => setState(() {
                      _category = code;
                      _categoryMissing = false;
                    }),
                  ),
                ),
            ],
          );
        },
      ),
      if (_categoryMissing)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('Choose what the money was spent on.', style: TextStyle(color: AppColors.danger, fontSize: 12)),
        ),
      if (_instant)
        const Padding(
          padding: EdgeInsets.only(top: 10),
          child: InfoBanner(
            icon: Icons.check_circle_outline,
            text: 'Approved automatically — no approval needed.',
            color: AppColors.green,
          ),
        ),
    ],
  );

  Widget _toCard() {
    final all = ref.watch(_recipientsProvider).value ?? const <Recipient>[];
    // Branch managers first (the sort is stable).
    final people = [...all.where((p) => p.branchManager), ...all.where((p) => !p.branchManager)];
    return SectionCard(
      title: 'Hand over to',
      icon: Icons.person_outline,
      color: AppColors.purple,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final p in people.where((p) => p.branchManager)) _person(p),
            ColourPick(
              label: 'Branch desk',
              icon: Icons.storefront_outlined,
              color: AppColors.primary,
              selected: _toUserId == null,
              onTap: () => setState(() {
                _toChosen = true;
                _toUserId = null;
              }),
            ),
            for (final p in people.where((p) => !p.branchManager)) _person(p),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          _toUserId == null
              ? 'Your branch manager or the accounts desk approves it after checking the photo.'
              : '${people.where((p) => p.userId == _toUserId).firstOrNull?.name ?? 'They'} approves it once they '
                    'have the cash; it then moves from your cash to theirs.',
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
        ),
      ],
    );
  }

  Widget _person(Recipient p) => ColourPick(
    label: p.name,
    color: personColor(p.userId),
    leading: PersonDot(p.name, color: _toUserId == p.userId ? Colors.white24 : personColor(p.userId)),
    selected: _toUserId == p.userId,
    onTap: () => setState(() {
      _toChosen = true;
      _toUserId = p.userId;
      _photoMissing = false;
    }),
  );

  Widget _modeCard() => SectionCard(
    title: 'Mode',
    icon: Icons.account_balance_wallet_outlined,
    color: AppColors.teal,
    children: [
      Row(
        children: [
          for (final (code, label) in handoverModes) ...[
            if (code != 'CASH') const SizedBox(width: 8),
            Expanded(
              child: ColourPick(
                label: label,
                icon: modeLook(code).$2,
                color: modeLook(code).$1,
                selected: _mode == code,
                vertical: true,
                onTap: () => setState(() => _mode = code),
              ),
            ),
          ],
        ],
      ),
    ],
  );

  Widget _detailsCard() => SectionCard(
    title: 'Details',
    icon: Icons.edit_note,
    color: AppColors.indigo,
    children: [
      InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: _pickDate,
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: _expense ? 'Expense date' : 'Handover date',
            suffixIcon: const Icon(Icons.calendar_month_outlined, color: AppColors.indigo),
          ),
          child: Text(Fmt.date(_date)),
        ),
      ),
      if (!_expense) ...[
        const SizedBox(height: 12),
        TextFormField(
          controller: _shipment,
          focusNode: _shipmentFocus,
          maxLength: 40,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.done,
          onFieldSubmitted: (_) => _checkShipment(),
          onChanged: (v) {
            if (v.trim().toUpperCase() != _checked) setState(() => _due = _dueError = null);
          },
          decoration: InputDecoration(
            labelText: 'Shipment no. (optional)',
            hintText: 'For a shipment whose payment is pending',
            counterText: '',
            suffixIcon: _dueChecking
                ? const Padding(padding: EdgeInsets.all(14), child: CircularProgressIndicator(strokeWidth: 2))
                : null,
          ),
        ),
        if (_due != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '${Fmt.money(_due!.amount)} due on ${_due!.shipmentNumber} — marked Paid once this handover is approved.',
              style: const TextStyle(color: AppColors.success, fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        if (_dueError != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(_dueError!, style: const TextStyle(color: AppColors.danger, fontSize: 12)),
          ),
        const SizedBox(height: 12),
        TextFormField(
          controller: _reference,
          maxLength: 100,
          decoration: InputDecoration(
            labelText: 'Reference (optional)',
            hintText: _mode == 'CASH' ? null : 'Deposit slip no. / UPI UTR',
            counterText: '',
          ),
        ),
      ],
      const SizedBox(height: 12),
      TextFormField(
        controller: _remarks,
        maxLength: 500,
        decoration: InputDecoration(
          labelText: _expense ? 'Note' : 'Remarks',
          hintText: _expense
              ? (_category == 'OTHER' ? 'What was it for? (required for Other)' : 'Optional, e.g. bike MH12 AB 1234')
              : 'Optional note',
          counterText: '',
        ),
        validator: (v) =>
            _expense && _category == 'OTHER' && (v ?? '').trim().isEmpty ? 'Write what the money was spent on.' : null,
      ),
    ],
  );

  Widget _photoCard() {
    final hint = _expense
        ? 'Optional: a photo of the bill or receipt, when there is one.'
        : _toUserId != null
        ? 'Optional: they confirm the cash themselves.'
        : switch (_mode) {
            'BANK_DEPOSIT' => 'Photo of the stamped deposit slip. Required.',
            'UPI' => 'Screenshot of the UPI payment showing the UTR. Required.',
            _ => 'Photo of the counted cash, or the receipt the receiver signed. Required.',
          };
    return SectionCard(
      title: _expense ? 'Bill photo' : 'Proof of handover',
      icon: Icons.photo_camera_outlined,
      color: AppColors.pink,
      children: [
        Text(hint, style: const TextStyle(color: AppColors.textSecondary, fontSize: 12)),
        const SizedBox(height: 10),
        if (_photo != null)
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.memory(_photo!, height: 200, fit: BoxFit.cover),
          ),
        if (_photoMissing)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Attach a proof photo before sending.',
              style: TextStyle(color: AppColors.danger, fontSize: 12),
            ),
          ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: ColourPick(
                label: _photo == null ? 'Take photo' : 'Retake',
                icon: Icons.photo_camera_outlined,
                color: AppColors.pink,
                selected: false,
                onTap: _busy ? () {} : () => _pick(ImageSource.camera),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: ColourPick(
                label: 'Gallery',
                icon: Icons.photo_library_outlined,
                color: AppColors.indigo,
                selected: false,
                onTap: _busy ? () {} : () => _pick(ImageSource.gallery),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
