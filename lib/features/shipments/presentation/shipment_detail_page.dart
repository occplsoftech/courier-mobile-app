import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/i18n/i18n.dart';
import '../../../core/auth/permissions.dart';
import '../../../core/format.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/movement_timeline.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/status_badge.dart';
import '../../../core/widgets/ui.dart';
import '../../auth/application/auth_controller.dart';
import '../../masters/data/masters.dart';
import '../../pod/data/pod_repository.dart';
import '../../vendor/data/vendor_repository.dart';
import '../../pod/presentation/pod_files_section.dart';
import '../data/shipment_repository.dart';
import '../../documents/document_page.dart';
import '../../documents/document_service.dart';

import 'package:url_launcher/url_launcher.dart';

import '../../../core/config/env.dart';
import '../../../core/network/api_exception.dart';
import '../data/shipment_models.dart';

class ShipmentDetailPage extends ConsumerWidget {
  const ShipmentDetailPage({super.key, required this.shipmentId});

  final String shipmentId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final withCharges = ref.watch(sessionProvider)?.can(Permissions.shipmentCreate) ?? false;
    final key = (id: shipmentId, withCharges: withCharges);
    final view = ref.watch(shipmentViewByIdProvider(key));
    Future<void> refresh() {
      ref.invalidate(podFilesProvider(shipmentId));
      return ref.refresh(shipmentViewByIdProvider(key).future);
    }

    final session = ref.watch(sessionProvider);
    final office = session?.canDeliverFromAnyStatus ?? false;
    final canPod = office || (session?.can(Permissions.deliveryUpload) ?? false);
    final status = view.value?.shipment.status;
    final delivered = status == 'DELIVERED';
    final early = takeableForDelivery.contains(status) && office && !ref.watch(isVendorProvider);
    return Scaffold(
      appBar: AppBar(
        flexibleSpace: const AppBarGradient(),
        title: Text(view.value?.shipment.number ?? 'Shipment'),
        actions: [
          if (view.value case final v?)
            PopupMenuButton<String>(
              tooltip: 'Print',
              icon: const Icon(Icons.print_outlined),
              onSelected: (doc) => doc == 'copy'
                  ? openShipmentCopy(context, ref, shipmentId, v.shipment.shipmentNumber)
                  : doc == 'label'
                  ? openDocument(
                      context,
                      title: 'Labels ${v.shipment.number}',
                      fileName: 'label-${v.shipment.number}.pdf',
                      build: () => ref.read(documentServiceProvider).label(shipmentId),
                    )
                  : openDocument(
                      context,
                      title: 'POD ${v.shipment.number}',
                      fileName: 'pod-${v.shipment.number}.pdf',
                      build: () => ref.read(documentServiceProvider).pod(shipmentId),
                    ),
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'copy', child: Text('Shipment copy')),
                const PopupMenuItem(value: 'label', child: Text('Shipment labels')),
                if (v.shipment.status == 'DELIVERED')
                  const PopupMenuItem(value: 'pod', child: Text('Proof of delivery')),
              ],
            ),
        ],
      ),
      floatingActionButton: canPod && (delivered || early || status == 'OUT_FOR_DELIVERY')
          ? FloatingActionButton.extended(
              onPressed: () async {
                await context.push('/pod?shipmentId=$shipmentId${delivered ? '&after=1' : ''}');
                ref.invalidate(podFilesProvider(shipmentId));
                ref.invalidate(shipmentViewByIdProvider(key));
              },
              icon: Icon(early ? Icons.task_alt : Icons.photo_camera_outlined),
              label: Text(
                delivered
                    ? 'Add POD'
                    : early
                    ? 'Mark delivered'
                    : 'POD',
              ),
            )
          : null,
      body: HeaderBand(
        child: ResponsiveBody(
          child: switch (view) {
            AsyncData(:final value) => RefreshIndicator(
              onRefresh: refresh,
              child: ShipmentViewBody(
                view: value,
                banner: _PaidNotDeliveredBanner(shipmentId: shipmentId, status: value.shipment.status),
              ),
            ),
            AsyncError(:final error) => ErrorView(error: error, onRetry: refresh),
            _ => const LoadingView(),
          },
        ),
      ),
    );
  }
}

/// Warns that the customer already paid online while the parcel is still not delivered.
class _PaidNotDeliveredBanner extends ConsumerWidget {
  const _PaidNotDeliveredBanner({required this.shipmentId, required this.status});

  final String shipmentId;
  final String status;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(shipmentCollectionProvider(shipmentId)).value;
    if (c == null || !c.moneyReceivedOnline || status == 'DELIVERED') return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: AppColors.tint(AppColors.amber), borderRadius: BorderRadius.circular(16)),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: AppColors.onTint(AppColors.amber), size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Paid online, not delivered',
                    style: TextStyle(
                      color: AppColors.onTint(AppColors.amber),
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                  Text(
                    '${Fmt.money(c.paidAmount ?? c.amount)} received'
                    '${c.paidAt == null ? '' : ' on ${Fmt.dateTime(c.paidAt)}'}'
                    '${c.paymentId == null ? '' : ' · ${c.paymentId}'}',
                    style: TextStyle(color: AppColors.onTint(AppColors.amber), fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shipment details, charges, POD and movement timeline. Shared by the
/// detail screen and Track Shipment.
class ShipmentViewBody extends ConsumerWidget {
  const ShipmentViewBody({super.key, required this.view, this.banner});

  final ShipmentView view;

  /// Shown above everything else.
  final Widget? banner;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = view.shipment;
    final branches = ref.watch(branchNamesProvider).value ?? const {};
    final paymentModes = ref.watch(paymentModesProvider).value ?? const [];
    final serviceTypes = ref.watch(serviceTypesProvider).value ?? const [];
    String? branch(String? id) => id == null ? null : branches[id]?.label;
    final session = ref.watch(sessionProvider);
    // A delivery person cannot open manifest sheets (the route redirects home).
    final canSheets = (session?.can(Permissions.manifestRead) ?? false) && !(session?.isDeliveryPerson ?? false);
    String? option(List<Option> list, String? id) => list.where((o) => o.id == id).firstOrNull?.label;
    // Credit (TBB) customers are billed later: no amount on screen.
    final credit = isCreditMode(paymentModes.where((o) => o.id == s.paymentModeId).firstOrNull);

    final timeline = _timeline(view, branch);
    final podFiles = s.status == 'DELIVERED'
        ? ref.watch(podFilesProvider(s.id)).value ?? const <PodFile>[]
        : const <PodFile>[];

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        ?banner,
        HeroCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'SHIPMENT NO',
                          style: TextStyle(fontSize: 12, color: Colors.white, letterSpacing: 1),
                        ),
                        SelectableText(
                          s.number,
                          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: Colors.white),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(child: _HeroStatus(s.status, now: DeliveryAttempt.currentOf(s))),
                ],
              ),
              if (s.awaitingPickup) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
                    child: const StatusBadge('OUT_FOR_PICKUP', label: 'At customer'),
                  ),
                ),
              ],
              const SizedBox(height: 18),
              RouteStrip(
                from: s.s('fromCity') ?? branch(s.bookingBranchId) ?? '–',
                fromSub: s.s('pickupPincode'),
                to: s.s('toCity') ?? branch(s.deliveryBranchId) ?? '–',
                toSub: s.s('deliveryPincode'),
                onDark: true,
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  _HeroFact(Icons.event_outlined, 'Booked', Fmt.date(s.t('bookingDate'))),
                  _HeroFact(Icons.flag_outlined, 'Expected', Fmt.date(s.t('expectedDeliveryDate'))),
                ],
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Row(
            children: [
              Expanded(
                child: MetricTile(
                  icon: Icons.inventory_2_outlined,
                  value: '${s.n('numberOfPackages') ?? '–'}',
                  label: 'Packages',
                  color: AppColors.indigo,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: MetricTile(
                  icon: Icons.scale_outlined,
                  value: Fmt.kg(s.n('chargeableWeight')),
                  label: 'Chargeable',
                  color: AppColors.teal,
                ),
              ),
              if (!credit) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: MetricTile(
                    icon: Icons.currency_rupee,
                    value: Fmt.money(view.charges?.netAmount ?? s.n('netAmount')),
                    label: 'Net amount',
                    color: AppColors.orange,
                  ),
                ),
              ],
            ],
          ),
        ),
        SectionCard(
          title: 'Branches',
          icon: Icons.store_mall_directory_outlined,
          color: AppColors.cyan,
          children: [
            InfoRow('Booked at', branch(s.bookingBranchId)),
            InfoRow('Current location', branch(s.currentLocationId)),
            InfoRow('Delivery branch', branch(s.deliveryBranchId)),
          ],
        ),
        SectionCard(
          title: 'Sender',
          icon: Icons.north_east,
          color: AppColors.indigo,
          children: [
            InfoRow('Name', s.s('senderName')),
            InfoRow('Contact', s.s('senderContact')),
            InfoRow('Address', s.s('senderAddress')),
          ],
        ),
        SectionCard(
          title: 'Receiver',
          icon: Icons.south_west,
          color: AppColors.green,
          children: [
            InfoRow('Name', s.s('receiverName')),
            InfoRow('Contact', s.s('receiverContact')),
            InfoRow('Address', s.s('receiverAddress')),
            InfoRow('Delivery', s.s('deliveryType') == 'OFFICE' ? 'Office collection' : 'Door delivery'),
          ],
        ),
        SectionCard(
          title: 'Package',
          icon: Icons.inventory_2_outlined,
          color: AppColors.purple,
          children: [
            InfoRow('Actual weight', Fmt.kg(s.n('actualWeight'))),
            InfoRow('Volumetric weight', Fmt.kg(s.n('volumetricWeight'))),
            InfoRow('Chargeable weight', Fmt.kg(s.n('chargeableWeight'))),
            InfoRow('Declared value', Fmt.money(s.n('declaredValue'))),
            InfoRow('Service', option(serviceTypes, s.serviceTypeId)),
            InfoRow('Payment', option(paymentModes, s.paymentModeId)),
            for (final i in s.items)
              InfoRow(
                i.name ?? 'Item',
                [
                  '${i.quantity ?? 1} pc',
                  Fmt.kg(i.weight),
                  if (i.length != null) '${i.length}×${i.width}×${i.height} cm',
                ].join(' · '),
              ),
          ],
        ),
        if (view.charges case final c? when !credit)
          SectionCard(
            title: 'Charges',
            icon: Icons.receipt_long_outlined,
            color: AppColors.orange,
            children: [
              for (final l in [...c.lines, ...c.adjustments]) InfoRow(l.label, Fmt.money(l.amount)),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.tint(AppColors.orange),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: InfoRow('Net amount', Fmt.money(c.netAmount), bold: true),
              ),
            ],
          ),
        if (view.sheets.isNotEmpty || view.deliveryRun?.drsNumber != null)
          SectionCard(
            title: 'Manifest and DRS',
            icon: Icons.local_shipping_outlined,
            color: AppColors.teal,
            children: [
              for (final sh in view.sheets)
                _LinkTile(
                  icon: sh.isOpen ? Icons.list_alt_outlined : Icons.local_shipping_outlined,
                  // A dispatched manifest is its finalization (same number, as on the web).
                  title: '${sh.isOpen ? 'Manifest' : 'Manifest Finalize'} ${sh.number}',
                  subtitle: [
                    statusStyle(sh.status).label,
                    '${branch(sh.bookingBranchId) ?? '–'} → ${branch(sh.deliveryBranchId) ?? '–'}',
                    Fmt.dateTime(sh.dispatchedAt ?? sh.createdAt),
                  ].join(' · '),
                  onTap: canSheets ? () => context.push('/loading-sheets/${sh.id}') : null,
                ),
              if (view.deliveryRun case final d? when d.drsNumber != null)
                _LinkTile(
                  icon: Icons.delivery_dining_outlined,
                  title: 'DRS ${d.drsNumber}',
                  subtitle: [
                    ?d.status,
                    'Assigned ${Fmt.dateTime(d.assignedAt)}',
                    if (d.deliveredAt != null) 'Delivered ${Fmt.dateTime(d.deliveredAt)}',
                    if (d.receiverName != null) 'Received by ${d.receiverName}',
                    ?d.remarks,
                  ].join(' · '),
                  onTap: d.deliveryUserId != null && d.deliveryBranchId != null && d.assignedAt != null
                      ? () => context.push(
                          Uri(
                            path: '/drs/run',
                            queryParameters: {
                              'user': d.deliveryUserId!,
                              'branch': d.deliveryBranchId!,
                              'date': Fmt.apiDate(d.assignedAt!.toUtc()),
                              'drs': d.drsNumber!,
                            },
                          ).toString(),
                        )
                      : null,
                ),
            ],
          ),
        if (view.files.isNotEmpty)
          SectionCard(
            title: 'Documents',
            icon: Icons.folder_open_outlined,
            color: AppColors.cyan,
            children: [
              for (final f in view.files)
                _LinkTile(
                  icon: f.isImage ? Icons.image_outlined : Icons.description_outlined,
                  title: f.label,
                  subtitle: [?f.remarks, if (f.addedAt != null) Fmt.dateTime(f.addedAt)].join(' · '),
                  onTap: () => openShipmentFile(context, ref, f),
                ),
            ],
          ),
        if (view.pod case final p?)
          SectionCard(
            title: 'Proof of delivery',
            icon: Icons.verified_outlined,
            color: AppColors.green,
            children: [
              InfoRow('Status', [p.entryStatus, p.verificationStatus].nonNulls.join(' · ')),
              InfoRow('Delivery date', Fmt.date(p.deliveryDate)),
              if (p.remark != null) InfoRow('Remark', p.remark),
              if (p.photoUrl case final url?)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: ServerImage(
                      url,
                      height: 200,
                      fit: BoxFit.cover,
                      error: const Text('POD image could not be loaded.'),
                    ),
                  ),
                ),
              if (p.signatureUrl case final url?)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: ServerImage(
                    url,
                    height: 100,
                    fit: BoxFit.contain,
                    error: const Text('Signature could not be loaded.'),
                  ),
                ),
            ],
          ),
        if (podFiles.isNotEmpty)
          SectionCard(
            title: 'POD files (${podFiles.length})',
            icon: Icons.collections_outlined,
            color: AppColors.green,
            children: [PodFileThumbs(files: podFiles)],
          ),
        if (view.lastFailedAttempt case final a?)
          SectionCard(
            title: 'Delivery attempts',
            icon: Icons.event_repeat,
            color: AppColors.warning,
            children: [
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  a.returnDue ? Icons.keyboard_return : Icons.event_repeat,
                  color: a.returnDue ? AppColors.danger : AppColors.warning,
                ),
                title: Text(
                  '${a.attempts} failed ${a.attempts == 1 ? 'attempt' : 'attempts'} · last: ${a.reasonLabel}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  [
                    Fmt.dateTime(a.attemptedAt),
                    if (a.returnDue) 'Due for return' else if (a.open) 'Back for next DRS',
                    ?a.note,
                  ].join(' · '),
                ),
              ),
            ],
          ),
        SectionCard(
          title: 'Movement',
          icon: Icons.timeline,
          color: AppColors.primary,
          children: [
            if (timeline.isEmpty) const Text('No movement recorded yet.') else MovementTimeline(entries: timeline),
          ],
        ),
      ],
    );
  }

  /// Status history and hub exceptions, merged newest first. Only recorded events.
  static List<TimelineEntry> _timeline(ShipmentView v, String? Function(String?) branch) {
    final entries = [
      for (final h in v.history)
        TimelineEntry(
          // The colour of the step: red for a failed attempt and a return.
          status: switch (h.step) {
            'UNDELIVERED' => 'NOT_DELIVERED',
            'RTO_STARTED' || 'RTO_MOVING' || 'RTO_RECEIVED' => 'RTO',
            _ => h.status,
          },
          title: h.title,
          at: h.at,
          location: branch(h.branchId),
          remarks: h.remarks,
        ),
      for (final e in v.exceptions) ...[
        TimelineEntry(status: e.type, at: e.raisedAt, location: branch(e.hubBranchId), remarks: e.remarks),
        if (e.resolvedAt != null)
          TimelineEntry(
            status: 'RESOLVED',
            at: e.resolvedAt!,
            location: branch(e.hubBranchId),
            remarks: [e.type.replaceAll('_', ' ').toLowerCase(), e.resolution].nonNulls.join(': '),
          ),
      ],
    ]..sort((a, b) => b.at.compareTo(a.at));
    return entries;
  }
}

class _HeroStatus extends StatelessWidget {
  const _HeroStatus(this.status, {this.now});

  final String status;
  final ({String code, String label})? now;

  @override
  Widget build(BuildContext context) {
    final style = statusStyle(now?.code ?? status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
      child: Text(
        now?.label ?? style.label,
        style: TextStyle(color: style.color, fontWeight: FontWeight.w700, fontSize: 12),
      ),
    );
  }
}

class _HeroFact extends StatelessWidget {
  const _HeroFact(this.icon, this.label, this.value);

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Row(
      children: [
        Icon(icon, size: 18, color: Colors.white),
        const SizedBox(width: 6),
        Flexible(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: '${tr(label)}  ',
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
                TextSpan(
                  text: tr(value),
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _LinkTile extends StatelessWidget {
  const _LinkTile({required this.icon, required this.title, required this.subtitle, this.onTap});

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    dense: true,
    leading: IconBadge(icon, size: 34),
    title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
    subtitle: subtitle.isEmpty ? null : Text(subtitle),
    trailing: onTap == null ? null : const Icon(Icons.chevron_right),
    onTap: onTap,
  );
}

/// Full URL of a file and, for one on our own server (a relative path or under [Env.apiBaseUrl]),
/// the signed-in user's token, which those downloads need.
({String url, Map<String, String>? headers}) serverFile(String raw, String? token) {
  final relative = raw.startsWith('/');
  final ours = relative || raw.startsWith(Env.apiBaseUrl);
  return (
    url: relative ? '${Env.apiBaseUrl}$raw' : raw,
    headers: ours && token != null ? {'Authorization': 'Bearer $token'} : null,
  );
}

/// An image from our API (with the Bearer token) or from anywhere else (as-is).
class ServerImage extends ConsumerWidget {
  const ServerImage(this.url, {super.key, this.height, this.fit, required this.error});

  final String url;
  final double? height;
  final BoxFit? fit;
  final Widget error;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final f = serverFile(url, ref.watch(sessionProvider)?.accessToken);
    return Image.network(f.url, headers: f.headers, height: height, fit: fit, errorBuilder: (_, _, _) => error);
  }
}

/// Opens a shipment file: images in the app, other files (PDF, ...) in the phone's viewer.
Future<void> openShipmentFile(BuildContext context, WidgetRef ref, ShipmentFile f) async {
  final sameServer = f.url.startsWith('/');
  final url = sameServer ? '${Env.apiBaseUrl}${f.url}' : f.url;
  if (f.isImage) {
    final token = sameServer ? ref.read(sessionProvider)?.accessToken : null;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(flexibleSpace: const AppBarGradient(), title: Text(f.label)),
          backgroundColor: Colors.black,
          body: InteractiveViewer(
            child: Center(
              child: Image.network(
                url,
                headers: token == null ? null : {'Authorization': 'Bearer $token'},
                errorBuilder: (_, _, _) => const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'This file could not be loaded. It may need to be opened from the web app.',
                    style: TextStyle(color: Colors.white),
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return;
  }
  final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) {
    showFailure(context, const ApiException(ApiErrorKind.unknown, 'No app on this phone can open this file.'));
  }
}
