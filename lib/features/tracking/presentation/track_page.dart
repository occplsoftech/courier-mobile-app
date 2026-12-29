import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/permissions.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/widgets/scanner_page.dart';
import '../../../core/widgets/state_views.dart';
import '../../auth/application/auth_controller.dart';
import '../../documents/document_page.dart';
import '../../documents/document_service.dart';
import '../../shipments/data/shipment_repository.dart';
import '../../shipments/presentation/shipment_detail_page.dart';
import '../../../core/widgets/ui.dart';

class TrackPage extends ConsumerStatefulWidget {
  const TrackPage({super.key, this.initialAwb});

  final String? initialAwb;

  @override
  ConsumerState<TrackPage> createState() => _TrackPageState();
}

class _TrackPageState extends ConsumerState<TrackPage> {
  final _awb = TextEditingController();
  ShipmentView? _view;
  Object? _error;
  bool _loading = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialAwb != null) {
      _awb.text = widget.initialAwb!;
      WidgetsBinding.instance.addPostFrameCallback((_) => _search());
    }
  }

  @override
  void dispose() {
    _awb.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final awb = _awb.text.trim();
    if (awb.isEmpty) return;
    FocusScope.of(context).unfocus();
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final repo = ref.read(shipmentRepositoryProvider);
      final withCharges = ref.read(sessionProvider)?.can(Permissions.shipmentCreate) ?? false;
      final view = await repo.view(await repo.byAwb(awb), withCharges: withCharges);
      if (mounted && request == _request) {
        // A scanned label holds the AWB package id: show the shipment number instead.
        _awb.text = view.shipment.number;
        setState(() => _view = view);
      }
    } catch (e) {
      if (mounted && request == _request) {
        setState(() {
          _view = null;
          _error = e is ApiException && e.kind == ApiErrorKind.notFound
              ? ApiException(ApiErrorKind.notFound, 'No shipment found for $awb.')
              : e;
        });
      }
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  Future<void> _scan() async {
    final value = await ScannerPage.scan(context);
    if (value == null || !mounted) return;
    _awb.text = value;
    await _search();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(flexibleSpace: const AppBarGradient(), title: const Text('Track Shipment')),
    body: HeaderBand(
      fixed: true,
      child: ResponsiveBody(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: TextField(
                controller: _awb,
                textInputAction: TextInputAction.search,
                textCapitalization: TextCapitalization.characters,
                onSubmitted: (_) => _search(),
                decoration: InputDecoration(
                  hintText: 'Shipment number',
                  fillColor: AppColors.surface,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: IconButton(tooltip: 'Scan', icon: const Icon(Icons.qr_code_scanner), onPressed: _scan),
                ),
              ),
            ),
            Expanded(
              child: _loading
                  ? const LoadingView(message: 'Looking up shipment…')
                  : _error != null
                  ? ErrorView(error: _error!, onRetry: _search)
                  : _view != null
                  ? Column(
                      children: [
                        _PrintBar(view: _view!),
                        Expanded(
                          child: RefreshIndicator(
                            onRefresh: _search,
                            child: ShipmentViewBody(view: _view!),
                          ),
                        ),
                      ],
                    )
                  : const EmptyView(
                      icon: Icons.qr_code_2,
                      message: 'Type or scan a shipment number to see where the shipment is.',
                    ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Web Track page's print buttons: Shipment Copy and Print Labels.
class _PrintBar extends ConsumerWidget {
  const _PrintBar({required this.view});

  final ShipmentView view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = view.shipment;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => openShipmentCopy(context, ref, s.id, s.shipmentNumber),
              icon: const Icon(Icons.description_outlined, size: 18),
              label: const Text('Shipment copy'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => openDocument(
                context,
                title: 'Labels ${s.number}',
                fileName: 'label-${s.number}.pdf',
                build: () => ref.read(documentServiceProvider).label(s.id),
              ),
              icon: const Icon(Icons.print_outlined, size: 18),
              label: const Text('Print labels'),
            ),
          ),
        ],
      ),
    );
  }
}
