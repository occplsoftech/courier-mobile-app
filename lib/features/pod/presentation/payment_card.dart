import 'dart:async';

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../data/delivery_collection.dart';
import '../data/pod_repository.dart';

/// How the money due at delivery was settled. Deliver sends [mode] as `collectionMode`.
sealed class PaymentChoice {
  const PaymentChoice();

  String get mode;
}

/// The delivery person took the amount in cash (or UPI to their own phone / the company's static UPI).
final class PaidCash extends PaymentChoice {
  const PaidCash(this.amount);

  final num amount;

  @override
  String get mode => 'CASH';
}

/// Razorpay confirmed the customer's payment of the QR.
final class PaidOnline extends PaymentChoice {
  const PaidOnline(this.collection);

  final DeliveryCollection collection;

  @override
  String get mode => 'ONLINE';
}

enum _View { choose, cash, online }

/// Cash or Online (UPI QR) for a To-Pay / COD delivery. Calls [onSettled] with the settled choice, or null when it is
/// no longer settled (cash unticked, switched method).
class PaymentCard extends ConsumerStatefulWidget {
  const PaymentCard({
    super.key,
    required this.shipmentId,
    required this.collection,
    required this.onSettled,
    this.now = DateTime.now,
  });

  final String shipmentId;

  /// As read by the page; [DeliveryCollection.dueNow] is true.
  final DeliveryCollection collection;
  final ValueChanged<PaymentChoice?> onSettled;
  final DateTime Function() now;

  static const pollEvery = Duration(seconds: 3);

  @override
  ConsumerState<PaymentCard> createState() => _PaymentCardState();
}

class _PaymentCardState extends ConsumerState<PaymentCard> with AutomaticKeepAliveClientMixin {
  /// The page's list disposes children scrolled out of view. This card must outlive that: the page still holds the
  /// choice, and an open QR has to keep being checked for the payment.
  @override
  bool get wantKeepAlive => true;

  late DeliveryCollection _c = widget.collection;
  late _View _view = _c.paid ? _View.online : _View.choose;
  bool _cashTaken = false;

  bool _opening = false;
  Object? _qrError;
  bool _expired = false;

  /// The last status check failed (no signal): still checking.
  bool _checkFailed = false;
  Timer? _poll;
  bool _checking = false;

  /// Bumped whenever polling stops, so a status answer still on its way for an earlier QR is dropped.
  int _pollGen = 0;

  @override
  void initState() {
    super.initState();
    if (_c.paid) WidgetsBinding.instance.addPostFrameCallback((_) => _settle(PaidOnline(_c)));
  }

  @override
  void dispose() {
    _stopPolling();
    super.dispose();
  }

  void _settle(PaymentChoice? choice) {
    if (mounted) widget.onSettled(choice);
  }

  void _stopPolling() {
    _pollGen++;
    _poll?.cancel();
    _poll = null;
  }

  bool get _pastCloseBy => _c.qrCloseBy != null && !widget.now().isBefore(_c.qrCloseBy!);

  void _chooseCash() {
    _stopPolling();
    setState(() {
      _view = _View.cash;
      _cashTaken = false;
      _qrError = null;
    });
    _settle(null);
  }

  void _backToChoice() {
    setState(() {
      _view = _View.choose;
      _cashTaken = false;
    });
    _settle(null);
  }

  Future<void> _openQr() async {
    _stopPolling();
    setState(() {
      _view = _View.online;
      _opening = true;
      _qrError = null;
      _expired = false;
      _checkFailed = false;
    });
    _settle(null);
    try {
      final c = await ref.read(podRepositoryProvider).openQr(widget.shipmentId);
      if (!mounted || _view != _View.online) return;
      setState(() => _c = c);
      _afterUpdate();
    } catch (e) {
      if (mounted && _view == _View.online) setState(() => _qrError = e);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  /// Settles on PAID, shows "QR expired" once its time is over, otherwise keeps checking every [PaymentCard.pollEvery].
  void _afterUpdate() {
    if (_c.paid) {
      _stopPolling();
      _settle(PaidOnline(_c));
    } else if (_pastCloseBy) {
      _stopPolling();
      setState(() => _expired = true);
    } else {
      _poll ??= Timer.periodic(PaymentCard.pollEvery, (_) => _check());
    }
  }

  Future<void> _check() async {
    if (_checking) return;
    _checking = true;
    final gen = _pollGen;
    try {
      final c = await ref.read(podRepositoryProvider).collectionStatus(widget.shipmentId);
      if (!mounted || _view != _View.online || gen != _pollGen) return;
      setState(() {
        _c = c;
        _checkFailed = false;
      });
      _afterUpdate();
    } catch (_) {
      if (mounted && gen == _pollGen) setState(() => _checkFailed = true);
    } finally {
      _checking = false;
    }
  }

  String get _kindLabel => switch (_c.kind) {
    CollectionKind.toPay => 'To-Pay',
    CollectionKind.cod => 'COD',
    CollectionKind.none => '',
  };

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          Padding(
            padding: const EdgeInsets.all(14),
            child: switch (_view) {
              _View.choose => _choose(),
              _View.cash => _cash(),
              _View.online => _online(),
            },
          ),
        ],
      ),
    );
  }

  Widget _header() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    decoration: BoxDecoration(gradient: AppColors.gradient(AppColors.amber)),
    child: Row(
      children: [
        const Icon(Icons.payments_outlined, color: AppColors.textPrimary, size: 30),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            Fmt.money(_c.amount),
            style: const TextStyle(color: AppColors.textPrimary, fontSize: 30, fontWeight: FontWeight.w900),
          ),
        ),
        Text(
          _kindLabel,
          style: const TextStyle(color: AppColors.textPrimary, fontSize: 18, fontWeight: FontWeight.w800),
        ),
      ],
    ),
  );

  Widget _bigButton({required IconData icon, required String label, required VoidCallback onPressed}) => SizedBox(
    height: 64,
    child: FilledButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 28),
      label: Text(label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
    ),
  );

  Widget _choose() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      const Text('How is the customer paying?', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
      _bigButton(icon: Icons.currency_rupee, label: 'Cash (or UPI to you)', onPressed: _chooseCash),
      if (_c.onlineAvailable) _bigButton(icon: Icons.qr_code_2, label: 'Online (UPI QR)', onPressed: _openQr),
    ],
  );

  Widget _cash() {
    final amount = Fmt.money(_c.amount);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CheckboxListTile(
          key: const Key('cash-collected'),
          value: _cashTaken,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          onChanged: (v) {
            setState(() => _cashTaken = v ?? false);
            _settle(_cashTaken ? PaidCash(_c.amount) : null);
          },
          title: Text(
            'I collected $amount cash from the customer',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
          ),
          subtitle: Text('Adds $amount to your cash in hand. Hand it over to your branch manager.'),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(onPressed: _backToChoice, child: const Text('Change payment')),
        ),
      ],
    );
  }

  Widget _online() {
    if (_c.paid) return _paid();
    if (_opening) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: Text('Opening QR…', style: TextStyle(fontSize: 16))),
      );
    }
    final takeCash = TextButton(onPressed: _chooseCash, child: const Text('Take cash instead'));
    final error = _qrError;
    if (error != null) {
      final offline =
          error is ApiException && (error.kind == ApiErrorKind.network || error.kind == ApiErrorKind.timeout);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Text(
            offline
                ? 'Online payment needs internet. Take cash or try again when online.'
                : error is ApiException
                ? error.message
                : 'The QR could not be opened. Take cash or try again.',
            style: const TextStyle(color: AppColors.danger, fontSize: 15),
          ),
          OutlinedButton.icon(onPressed: _openQr, icon: const Icon(Icons.refresh), label: const Text('Try again')),
          takeCash,
        ],
      );
    }
    if (_expired) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          const Text(
            'QR expired',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.danger, fontSize: 18, fontWeight: FontWeight.w800),
          ),
          _bigButton(icon: Icons.qr_code_2, label: 'New QR', onPressed: _openQr),
          takeCash,
        ],
      );
    }
    final left = _c.qrCloseBy?.difference(widget.now());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        if (_c.qrImageUrl != null)
          Center(
            child: Image.network(
              _c.qrImageUrl!,
              key: ValueKey(_c.qrImageUrl),
              height: 260,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => const SizedBox(
                height: 120,
                child: Center(child: Text('QR could not be shown. Check internet.', textAlign: TextAlign.center)),
              ),
            ),
          ),
        Text(
          'Pay ${Fmt.money(_c.amount)}',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
        ),
        const Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 6,
          children: [
            Icon(Icons.hourglass_top, size: 20, color: AppColors.textSecondary),
            Flexible(
              child: Text('Waiting for payment…', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            ),
          ],
        ),
        if (left != null)
          Text(
            left.inMinutes >= 1 ? 'QR closes in ${left.inMinutes} min' : 'QR closes in less than a minute',
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.textSecondary),
          ),
        if (_checkFailed)
          const Text(
            'No connection. Still checking…',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.danger),
          ),
        takeCash,
      ],
    );
  }

  Widget _paid() => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(color: AppColors.tint(AppColors.green), borderRadius: BorderRadius.circular(12)),
    child: Row(
      children: [
        const Icon(Icons.check_circle, color: AppColors.green, size: 36),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${Fmt.money(_c.paidAmount ?? _c.amount)} received online',
                style: const TextStyle(color: AppColors.green, fontSize: 18, fontWeight: FontWeight.w900),
              ),
              if (_c.paidAt != null) Text(Fmt.dateTime(_c.paidAt)),
              if (_c.paymentId != null)
                Text('Payment ID ${_c.paymentId}', style: const TextStyle(color: AppColors.textSecondary)),
            ],
          ),
        ),
      ],
    ),
  );
}
