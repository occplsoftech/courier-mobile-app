import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/format.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/scan_code.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/scanner_page.dart';
import '../../../core/widgets/signature_pad.dart';
import '../../../core/widgets/result_animation.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/status_badge.dart';
import '../../drs/data/drs_repository.dart';
import '../../drs/data/my_work_repository.dart';
import '../../drs/presentation/drs_widgets.dart';
import '../../masters/data/masters.dart';
import '../../shipments/data/shipment_models.dart';
import '../../shipments/data/shipment_repository.dart';
import '../data/pod_repository.dart';
import 'failed_delivery.dart';
import '../../../core/widgets/ui.dart';
import '../../auth/application/auth_controller.dart';
import '../data/pod_capture.dart';
import '../data/pod_draft.dart';
import '../data/pod_stamp.dart';
import 'proof_photos_section.dart';

/// Freight to collect for a shipment (net amount of its charges).
final _freightProvider = FutureProvider.autoDispose.family<num?, String>(
  (ref, id) async => (await ref.watch(shipmentRepositoryProvider).charges(id)).netAmount,
);

/// POD: find the shipment, upload proof, then close the delivery on the server.
class PodPage extends ConsumerStatefulWidget {
  const PodPage({super.key, this.shipmentId, this.resume = false});

  final String? shipmentId;

  /// Android closed the app while the camera was open: restore the saved draft and the photo.
  final bool resume;

  @override
  ConsumerState<PodPage> createState() => _PodPageState();
}

class _PodPageState extends ConsumerState<PodPage> {
  final _awb = TextEditingController();
  final _receiver = TextEditingController();
  final _remarks = TextEditingController();
  final _signature = SignaturePadController();

  ShipmentDetail? _shipment;
  bool _loading = false;
  Object? _error;

  PodVerification? _pod;
  bool _replacing = false;
  Uint8List? _photo;
  PodCapture? _capture;
  late final PodCamera _camera;
  ProofPhotosController? _proof;
  double? _progress;
  bool _uploading = false;

  /// Bumped whenever the page switches to another (or no) shipment, so a capture that was still running for the
  /// previous one is dropped instead of landing on the new one.
  int _loadSeq = 0;

  bool _delivering = false;

  /// A delivery was sent and its answer lost: the server may have saved it, so a later refusal proves nothing.
  bool _maybeDelivered = false;
  ShipmentDetail? _done;

  /// What the camera is doing now ("Getting location…" / "Stamping photo…"); null when idle.
  String? get _capturing => _camera.stage;

  /// Installed (true) / not installed (false) for a shipment booked with installation; null until the person picks one.
  bool? _installed;

  bool get _needsInstallation => (_shipment?.installationRequired ?? false) && _shipment?.installationStatus == null;

  @override
  void initState() {
    super.initState();
    // Providers are read once here: a location fix can arrive after the page is gone, when `ref` may not be used.
    _camera = PodCamera(
      clock: ref.read(podClockProvider),
      locate: ref.read(podLocationProvider),
      lookAround: ref.read(podSurroundingsProvider),
      stamp: ref.read(podStampRunnerProvider),
    )..addListener(_onCamera);
    if (widget.shipmentId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await _load(byId: widget.shipmentId);
        if (widget.resume) await _resume();
      });
    }
  }

  void _onCamera() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _proof?.dispose();
    _camera.dispose();
    _awb.dispose();
    _receiver.dispose();
    _remarks.dispose();
    _signature.dispose();
    super.dispose();
  }

  /// A typed shipment number, AWB or scanned label. A delivery person may not search shipments and the server's
  /// track lookup knows AWBs only, so a shipment number is also looked for on their own DRS runs.
  Future<ShipmentDetail> _byNumber(String raw) async {
    final repo = ref.read(shipmentRepositoryProvider);
    try {
      return await repo.byAwb(raw);
    } on ApiException catch (e) {
      if (e.kind != ApiErrorKind.notFound || !(ref.read(sessionProvider)?.isDeliveryPerson ?? false)) rethrow;
      final drs = ref.read(drsRepositoryProvider);
      for (final run in await ref.read(myWorkRepositoryProvider).runs(DateTime.now())) {
        final hit = (await drs.runDetail(run)).rows
            .where(
              (r) => matchesScan(trackingNumber: r.trackingNumber, shipmentNumber: r.shipmentNumber ?? '', raw: raw),
            )
            .firstOrNull;
        if (hit != null) return repo.byId(hit.shipmentId);
      }
      rethrow;
    }
  }

  Future<void> _load({String? byId, String? awb}) async {
    setState(() {
      _loadSeq++;
      _loading = true;
      _error = null;
      _shipment = null;
      _pod = null;
      _photo = null;
      _capture = null;
      _proof?.dispose();
      _proof = null;
      _camera.forgetFix();
      _replacing = false;
      _installed = null;
      _maybeDelivered = false;
      _signature.clear();
    });
    if (ref.read(sessionProvider)?.isDeliveryPerson ?? false) unawaited(_camera.warmUp());
    try {
      final repo = ref.read(shipmentRepositoryProvider);
      final s = byId != null ? await repo.byId(byId) : await _byNumber(awb!);
      if (s.status != 'OUT_FOR_DELIVERY') {
        throw ApiException(
          ApiErrorKind.validation,
          '${s.number} is ${statusStyle(s.status).label.toLowerCase()}. '
          'POD is only for shipments out for delivery.',
        );
      }
      // An earlier POD (e.g. from a lost answer) is reused instead of uploading a duplicate.
      final pod = await ref.read(podRepositoryProvider).latest(s.id);
      if (!mounted) return;
      _receiver.text = s.s('receiverName') ?? '';
      // A scanned label holds the AWB package id: show the shipment number instead.
      if (awb != null) _awb.text = s.number;
      setState(() {
        _shipment = s;
        _pod = pod;
        _proof = ProofPhotosController(
          shipmentId: s.id,
          trackingNumber: s.number,
          camera: _camera,
          repo: ref.read(podRepositoryProvider),
        );
      });
      unawaited(_proof!.load());
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = e is ApiException && e.kind == ApiErrorKind.notFound
              ? ApiException(ApiErrorKind.notFound, 'No shipment found for ${awb ?? byId}.')
              : e,
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// The picker, wrapped so that the page's state is saved while the camera is open (Android may close the app).
  /// Read before any await.
  Future<Uint8List?> Function(ImageSource) _picker(PodPhotoTarget target) {
    final pick = ref.read(podImagePickerProvider);
    final drafts = ref.read(podDraftStoreProvider);
    final userId = ref.read(sessionProvider)?.userId;
    return (source) async {
      final s = _shipment;
      if (s != null && userId != null) {
        try {
          await drafts.save(
            PodDraft(
              userId: userId,
              shipmentId: s.id,
              target: target,
              gallery: source != ImageSource.camera,
              receiver: _receiver.text,
              remarks: _remarks.text,
              savedAt: DateTime.now(),
            ),
          );
        } catch (_) {
          // Without a draft the photo is only lost if Android closes the app; still take it.
        }
      }
      try {
        return await pick(source);
      } on PlatformException catch (e) {
        throw ApiException(
          ApiErrorKind.validation,
          e.code == 'camera_access_denied' || e.code == 'photo_access_denied'
              ? 'Camera permission is off. Allow it in Settings, then try again.'
              : 'The camera could not be opened. Try again.',
        );
      } finally {
        unawaited(drafts.clear().catchError((_) {}));
      }
    };
  }

  /// Restores what the page had before Android closed the app, then the photo the camera returned.
  Future<void> _resume() async {
    final userId = ref.read(sessionProvider)?.userId;
    final drafts = ref.read(podDraftStoreProvider);
    final lostPhoto = ref.read(podLostPhotoProvider);
    PodDraft? draft;
    try {
      draft = userId == null ? null : await drafts.read(userId: userId);
      await drafts.clear();
    } catch (_) {
      return;
    }
    if (!mounted || draft == null || _shipment?.id != draft.shipmentId) return;
    if (draft.receiver.trim().isNotEmpty) _receiver.text = draft.receiver;
    _remarks.text = draft.remarks;
    Uint8List? bytes;
    try {
      bytes = await lostPhoto();
    } catch (_) {
      bytes = null;
    }
    if (!mounted) return;
    if (bytes == null) {
      showFailure(
        context,
        const ApiException(
          ApiErrorKind.validation,
          'The app was closed while the camera was open. Take the photo again.',
        ),
      );
      return;
    }
    final photo = bytes;
    final source = draft.gallery ? ImageSource.gallery : ImageSource.camera;
    if (draft.target == PodPhotoTarget.proof) {
      await _proof?.add(source, (_) async => photo);
    } else {
      await _usePhoto(photo, source);
    }
  }

  Future<void> _pick(ImageSource source) async {
    if (_capturing != null) return;
    final Uint8List? bytes;
    try {
      bytes = await _picker(PodPhotoTarget.pod)(source);
    } catch (e) {
      if (mounted) {
        showFailure(
          context,
          e is ApiException ? e : const ApiException(ApiErrorKind.validation, 'Photo could not be read. Try again.'),
        );
      }
      return;
    }
    if (bytes == null || !mounted) return;
    await _usePhoto(bytes, source);
  }

  /// Camera photos get the location stamp; gallery photos are used as picked.
  Future<void> _usePhoto(Uint8List bytes, ImageSource source) async {
    if (source != ImageSource.camera) {
      setState(() {
        _photo = bytes;
        _capture = null;
      });
      return;
    }
    final shipment = _shipment;
    final seq = _loadSeq;
    // The page moved on to another shipment (or none) while this capture ran: drop it.
    bool stale() => seq != _loadSeq || _shipment?.id != shipment?.id;
    try {
      final shot = await _camera.capture(bytes, trackingNumber: shipment?.number ?? '', isStale: stale);
      if (shot == null || !mounted) return;
      setState(() {
        _photo = shot.jpeg;
        _capture = shot.capture;
      });
    } catch (_) {
      // Any decode/encode or isolate failure (image's ImageException, RangeError, ...), not only FormatException.
      if (!mounted || stale()) return;
      setState(() {
        _photo = null;
        _capture = null;
      });
      showFailure(context, const ApiException(ApiErrorKind.validation, 'Photo could not be processed. Retake it.'));
    }
  }

  Future<void> _upload() async {
    final s = _shipment;
    if (s == null || _photo == null || _uploading) return;
    if (_receiver.text.trim().isEmpty) {
      showFailure(context, const ApiException(ApiErrorKind.validation, 'Enter who received the shipment.'));
      return;
    }
    setState(() {
      _uploading = true;
      _progress = 0;
    });
    try {
      final pod = await ref
          .read(podRepositoryProvider)
          .upload(
            shipment: s,
            photo: _photo!,
            signature: await _signature.toPng(),
            receiverName: _receiver.text.trim(),
            capture: _capture,
            onProgress: (p) {
              if (mounted) setState(() => _progress = p);
            },
          );
      if (!mounted) return;
      setState(() {
        _pod = pod;
        _replacing = false;
      });
      showSubmitSuccess(context, 'Proof of delivery is saved.', title: 'POD uploaded');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.outcomeUnknown) {
        // The upload may have landed: check before offering another try.
        final PodVerification? latest;
        try {
          latest = await ref.read(podRepositoryProvider).latest(s.id);
        } on ApiException {
          if (mounted) {
            showSubmitFailure(
              context,
              const ApiException(
                ApiErrorKind.network,
                'The connection dropped. The POD may already be saved. '
                'When you have signal, open this shipment again and check before uploading another.',
              ),
              title: 'POD not confirmed',
            );
          }
          return;
        }
        if (!mounted) return;
        final deliveryPerson = ref.read(sessionProvider)?.isDeliveryPerson ?? false;
        if (latest != null && latest.readyFor(deliveryPerson: deliveryPerson) && latest.id != _pod?.id) {
          setState(() {
            _pod = latest;
            _replacing = false;
          });
          showSubmitSuccess(context, 'Proof of delivery is saved.', title: 'POD uploaded');
          return;
        }
      }
      showSubmitFailure(context, e, title: 'POD not uploaded');
    } finally {
      if (mounted) {
        setState(() {
          _uploading = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _complete() async {
    final s = _shipment;
    if (s == null || _delivering) return;
    if (_proof?.hasPending ?? false) {
      final deliver = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Deliver without the remaining proof photos?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Wait')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Deliver')),
          ],
        ),
      );
      if (deliver != true || !mounted) return;
    }

    if (_needsInstallation && _installed == null) return;
    final installation = !_needsInstallation
        ? ''
        : _installed!
        ? ' Installation done.'
        : ' Installation not done.';
    final ok = await confirmAction(
      context,
      title: 'Complete delivery?',
      message: '${s.number} delivered to ${_receiver.text.trim()}.$installation The server confirms the status.',
      confirmLabel: 'Complete',
    );
    if (!ok || !mounted) return;
    setState(() => _delivering = true);
    try {
      final result = await ref
          .read(podRepositoryProvider)
          .deliver(
            shipmentId: s.id,
            receiverName: _receiver.text.trim(),
            remarks: _remarks.text,
            installed: _needsInstallation ? _installed : null,
          );
      if (mounted) setState(() => _done = result);
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.outcomeUnknown) _maybeDelivered = true;
      if (_maybeDelivered) {
        final ShipmentDetail fresh;
        try {
          fresh = await ref.read(shipmentRepositoryProvider).byId(s.id);
        } on ApiException {
          if (mounted) {
            showSubmitFailure(
              context,
              const ApiException(
                ApiErrorKind.network,
                'The connection dropped. The delivery may already be saved. '
                'When you have signal, open this shipment again and check its status.',
              ),
              title: 'Delivery not confirmed',
              scene: ResultScene.delivery,
            );
          }
          return;
        }
        if (!mounted) return;
        if (fresh.status == 'DELIVERED') {
          setState(() => _done = fresh);
          return;
        }
      }
      showSubmitFailure(context, e, title: 'Delivery not completed', scene: ResultScene.delivery);
    } finally {
      if (mounted) setState(() => _delivering = false);
    }
  }

  Future<void> _cannotDeliver() async {
    final s = _shipment;
    if (s == null) return;
    final attempt = await recordFailedDelivery(context, ref, shipmentId: s.id, shipmentNo: s.number);
    if (attempt == null || !mounted) return;
    // The shipment is no longer out for delivery: nothing left to do here.
    if (widget.shipmentId != null && context.canPop()) {
      context.pop(true);
    } else {
      setState(() {
        _loadSeq++;
        _shipment = null;
        _proof?.dispose();
        _proof = null;
        _pod = null;
        _photo = null;
        _capture = null;
        _awb.clear();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_done != null) return _DoneView(shipment: _done!);
    return Scaffold(
      appBar: AppBar(flexibleSpace: const AppBarGradient(), title: const Text('Proof of Delivery')),
      body: ResponsiveBody(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (widget.shipmentId == null) ...[
              TextField(
                controller: _awb,
                // No new lookup while a photo is being located/stamped for the current shipment.
                enabled: _capturing == null,
                textInputAction: TextInputAction.search,
                textCapitalization: TextCapitalization.characters,
                onSubmitted: (v) => v.trim().isEmpty ? null : _load(awb: v.trim()),
                decoration: InputDecoration(
                  hintText: 'Shipment no. of the delivered shipment',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: IconButton(
                    tooltip: 'Scan',
                    icon: const Icon(Icons.qr_code_scanner),
                    onPressed: _capturing != null
                        ? null
                        : () async {
                            final v = await ScannerPage.scan(context);
                            if (v != null && mounted) {
                              _awb.text = v;
                              await _load(awb: v);
                            }
                          },
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              ErrorView(
                error: _error!,
                onRetry: widget.shipmentId != null ? () => _load(byId: widget.shipmentId) : null,
              )
            else if (_shipment == null)
              const SizedBox(
                height: 260,
                child: EmptyView(
                  icon: Icons.photo_camera_outlined,
                  message: 'Find the shipment by shipment no. or scan its label.',
                ),
              )
            else
              ..._shipmentSection(_shipment!),
          ],
        ),
      ),
    );
  }

  List<Widget> _shipmentSection(ShipmentDetail s) {
    final modes = ref.watch(paymentModesProvider).value ?? const <Option>[];
    // The shipment reply has the COD goods amount but not our freight: that is read only when it is what to collect.
    String? label({num? freight, bool loading = false}) =>
        collectLabel(s.paymentModeId, netAmount: freight, codAmount: s.n('codAmount'), modes: modes, loading: loading);
    var collect = label();
    if (collect != null &&
        collectAmount(modes.where((m) => m.id == s.paymentModeId).firstOrNull, codAmount: s.n('codAmount')) == null) {
      final freight = ref.watch(_freightProvider(s.id));
      collect = label(freight: freight.value, loading: freight.isLoading);
    }
    final cameraOnly = ref.watch(sessionProvider.select((x) => x?.isDeliveryPerson ?? false));
    // A delivery person's POD counts only when it was taken in the app (it carries capturedAt); the server refuses
    // the delivery otherwise.
    final podReady = _pod != null && _pod!.readyFor(deliveryPerson: cameraOnly) && !_replacing;

    return [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(s.number, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  ),
                  StatusBadge(s.status),
                ],
              ),
              const SizedBox(height: 6),
              Text([s.s('receiverName'), s.s('receiverContact')].nonNulls.join(' · ')),
              if (s.s('receiverAddress') != null) Text(s.s('receiverAddress')!),
              if (collect != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    collect,
                    style: const TextStyle(color: AppColors.warning, fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 14),
      SectionCard(
        title: 'Receiver',
        icon: Icons.person_outline,
        color: AppColors.green,
        children: [
          TextField(
            controller: _receiver,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Received by', prefixIcon: Icon(Icons.person_outline)),
          ),
        ],
      ),
      if (podReady)
        _ExistingPod(
          pod: _pod!,
          onReplace: () => setState(() {
            _replacing = true;
            _photo = null;
            _capture = null;
          }),
        )
      else ...[
        if (_pod != null && _pod!.usable && !_replacing && !podReady)
          const Padding(
            padding: EdgeInsets.only(bottom: 10),
            child: Text(
              'The POD on file was not taken in the app. Take the delivery photo here to complete the delivery.',
              style: TextStyle(color: AppColors.danger),
            ),
          ),
        if (_pod != null && !_pod!.usable)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              'Previous POD was rejected${_pod!.reviewRemarks == null ? '' : ': ${_pod!.reviewRemarks}'}. Upload a new photo.',
              style: const TextStyle(color: AppColors.danger),
            ),
          ),
        SectionCard(
          title: 'Delivery photo',
          icon: Icons.photo_camera_outlined,
          color: AppColors.pink,
          children: [
            if (_photo != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.memory(
                  _photo!,
                  // The whole photo: the stamp lies on its bottom edge.
                  height: 360,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const Text('Photo could not be shown. Retake it.'),
                ),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _uploading || _capturing != null ? null : () => _pick(ImageSource.camera),
                    icon: const Icon(Icons.photo_camera_outlined),
                    label: Text(_photo == null ? 'Take photo' : 'Retake'),
                  ),
                ),
                if (!cameraOnly) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _uploading || _capturing != null ? null : () => _pick(ImageSource.gallery),
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Gallery'),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
        SectionCard(
          title: 'Signature (optional)',
          icon: Icons.draw_outlined,
          color: AppColors.indigo,
          trailing: TextButton(onPressed: _signature.clear, child: const Text('Clear')),
          children: [SignaturePad(controller: _signature)],
        ),
        if (_capturing != null) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 4),
          Text(_capturing!, style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 8),
        ],
        if (_progress != null) ...[
          LinearProgressIndicator(value: _progress),
          const SizedBox(height: 4),
          Text('Uploading ${((_progress ?? 0) * 100).round()}%', style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 8),
        ],
        FilledButton.icon(
          onPressed: _photo == null || _uploading || _capturing != null ? null : _upload,
          icon: const Icon(Icons.cloud_upload_outlined),
          label: Text(_uploading ? 'Uploading…' : 'Upload POD'),
        ),
        if (_replacing)
          TextButton(onPressed: () => setState(() => _replacing = false), child: const Text('Keep the existing POD')),
      ],
      if (s.status == 'OUT_FOR_DELIVERY' && _proof != null)
        ProofPhotosSection(
          key: ValueKey(_proof),
          controller: _proof!,
          cameraOnly: cameraOnly,
          pick: _picker(PodPhotoTarget.proof),
        ),
      if (podReady) ...[
        const SizedBox(height: 12),
        TextField(
          controller: _remarks,
          decoration: const InputDecoration(labelText: 'Delivery remarks (optional)'),
        ),
        if (_needsInstallation) ...[
          const SizedBox(height: 16),
          const Text('Installation', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          const Text(
            'The customer asked for installation. Installed adds the installation charge.',
            style: TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 8),
          SegmentedButton<bool>(
            key: const Key('installation'),
            emptySelectionAllowed: true,
            segments: const [
              ButtonSegment(value: true, label: Text('Installed'), icon: Icon(Icons.build_circle_outlined)),
              ButtonSegment(value: false, label: Text('Not installed'), icon: Icon(Icons.block)),
            ],
            selected: {?_installed},
            onSelectionChanged: (v) => setState(() => _installed = v.isEmpty ? null : v.first),
          ),
        ],
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _delivering || (_needsInstallation && _installed == null) ? null : _complete,
          icon: _delivering
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                )
              : const Icon(Icons.task_alt),
          label: Text(_delivering ? 'Completing…' : 'Complete delivery'),
        ),
      ],
      const SizedBox(height: 8),
      if (canRecordFailedDelivery(ref))
        TextButton.icon(
          onPressed: _delivering || _uploading ? null : _cannotDeliver,
          icon: const Icon(Icons.report_problem_outlined, color: AppColors.danger),
          label: const Text('Could not deliver?', style: TextStyle(color: AppColors.danger)),
        ),
    ];
  }
}

class _ExistingPod extends StatelessWidget {
  const _ExistingPod({required this.pod, required this.onReplace});

  final PodVerification pod;
  final VoidCallback onReplace;

  @override
  Widget build(BuildContext context) => Card(
    color: AppColors.primaryLight,
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.verified_outlined, color: AppColors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  pod.status == 'PASS' ? 'POD approved' : 'POD uploaded, waiting for company review',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          if (pod.photoUrl != null) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.network(
                pod.photoUrl!,
                height: 160,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => const Text('Photo stored on server.'),
              ),
            ),
          ],
          if (pod.reasons.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final r in pod.reasons) Text('• $r', style: const TextStyle(fontSize: 12)),
          ],
          TextButton(onPressed: onReplace, child: const Text('Upload a different photo')),
        ],
      ),
    ),
  );
}

class _DoneView extends StatelessWidget {
  const _DoneView({required this.shipment});

  final ShipmentDetail shipment;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      flexibleSpace: const AppBarGradient(),
      title: const Text('Proof of Delivery'),
      automaticallyImplyLeading: false,
    ),
    body: ResponsiveBody(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const SizedBox(height: 18),
          ResultSceneView(
            ResultScene.delivery,
            shipment.status == 'DELIVERED' ? ResultKind.success : ResultKind.warning,
          ),
          const SizedBox(height: 26),
          Text(
            shipment.number,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          Center(child: StatusBadge(shipment.status)),
          const SizedBox(height: 6),
          Text(
            'Status confirmed by the server${shipment.t('deliveredAt') == null ? '' : ' at ${Fmt.dateTime(shipment.t('deliveredAt'))}'}.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          FilledButton(onPressed: () => context.pop(), child: const Text('Done')),
          TextButton(
            onPressed: () => context.pushReplacement('/shipments/${shipment.id}'),
            child: const Text('View shipment'),
          ),
        ],
      ),
    ),
  );
}
