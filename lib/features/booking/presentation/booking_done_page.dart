import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/format.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/result_animation.dart';
import '../../../core/widgets/state_views.dart';
import '../../masters/data/masters.dart';
import '../../shipments/data/shipment_repository.dart';
import '../../documents/document_page.dart';
import '../../documents/document_service.dart';
import '../../../core/widgets/ui.dart';

/// After booking: the server's AWB and its final charges.
class BookingDonePage extends ConsumerWidget {
  const BookingDonePage({super.key, required this.shipmentId});

  final String shipmentId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = (id: shipmentId, withCharges: true);
    final view = ref.watch(shipmentViewByIdProvider(key));

    return Scaffold(
      appBar: AppBar(
        flexibleSpace: const AppBarGradient(),
        title: const Text('Booked'),
        automaticallyImplyLeading: false,
      ),
      body: HeaderBand(
        child: ResponsiveBody(
          child: switch (view) {
            AsyncData(:final value) => ListView(
              padding: const EdgeInsets.all(16),
              children: [
                HeroCard(
                  color: AppColors.green,
                  child: Column(
                    children: [
                      const SizedBox(height: 18),
                      const ResultMark(ResultKind.success, size: 64, onDark: true),
                      const SizedBox(height: 22),
                      const Text(
                        'Shipment booked',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Colors.white),
                      ),
                      const SizedBox(height: 16),
                      const Text('SHIPMENT NO', style: TextStyle(color: Colors.white, fontSize: 12, letterSpacing: 1)),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SelectableText(
                            value.shipment.number,
                            style: const TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1,
                              color: Colors.white,
                            ),
                          ),
                          IconButton(
                            tooltip: 'Copy shipment no.',
                            icon: const Icon(Icons.copy, color: Colors.white),
                            onPressed: () async {
                              await Clipboard.setData(ClipboardData(text: value.shipment.number));
                              if (context.mounted) showSuccess(context, 'Shipment no. copied');
                            },
                          ),
                        ],
                      ),
                      if (value.charges?.netAmount != null &&
                          !isCreditMode(
                            ref
                                .watch(paymentModesProvider)
                                .value
                                ?.where((m) => m.id == value.shipment.paymentModeId)
                                .firstOrNull,
                          )) ...[
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(24)),
                          child: Text(
                            'Net amount  ${Fmt.money(value.charges!.netAmount)}',
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: AppColors.primary),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                GridView.count(
                  crossAxisCount: gridColumns(pageContentWidth(context), count: 6, minTileWidth: 200),
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 1.6,
                  children: [
                    _Action(
                      'View shipment',
                      Icons.receipt_long_outlined,
                      AppColors.indigo,
                      () => context.pushReplacement('/shipments/$shipmentId'),
                    ),
                    _Action(
                      'Print labels',
                      Icons.print_outlined,
                      AppColors.purple,
                      () => openDocument(
                        context,
                        title: 'Labels ${value.shipment.number}',
                        fileName: 'label-${value.shipment.number}.pdf',
                        build: () => ref.read(documentServiceProvider).label(shipmentId),
                      ),
                    ),
                    _Action(
                      'Shipment copy',
                      Icons.description_outlined,
                      AppColors.primary,
                      () => openShipmentCopy(context, ref, shipmentId, value.shipment.shipmentNumber),
                    ),
                    _Action(
                      'Track shipment',
                      Icons.location_searching,
                      AppColors.cyan,
                      () => context.push('/track?awb=${Uri.encodeQueryComponent(value.shipment.number)}'),
                    ),
                    _Action(
                      'Book another',
                      Icons.add_box_outlined,
                      AppColors.teal,
                      () => context.pushReplacement('/bookings/new'),
                    ),
                    _Action('Done', Icons.home_outlined, AppColors.orange, () => context.go('/home')),
                  ],
                ),
              ],
            ),
            AsyncError(:final error) => Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'The shipment was booked, but its details could not be loaded.',
                    textAlign: TextAlign.center,
                  ),
                ),
                ErrorView(error: error, onRetry: () => ref.invalidate(shipmentViewByIdProvider(key))),
                TextButton(onPressed: () => context.go('/bookings'), child: const Text('Open Bookings')),
              ],
            ),
            _ => const LoadingView(),
          },
        ),
      ),
    );
  }
}

class _Action extends StatelessWidget {
  const _Action(this.label, this.icon, this.color, this.onTap);

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.tint(color),
    borderRadius: BorderRadius.circular(16),
    child: InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(14)),
            child: Icon(icon, color: Colors.white),
          ),
          const SizedBox(height: 8),
          Text(
            label,
            style: TextStyle(fontWeight: FontWeight.w700, color: color),
          ),
        ],
      ),
    ),
  );
}
