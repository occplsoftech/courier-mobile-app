import 'dart:async';

import 'package:branch_ops/core/i18n/material.dart';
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
import '../../shipments/data/shipment_models.dart';
import '../../shipments/data/shipment_repository.dart';
import '../data/delivery_collection.dart';
import '../data/pod_repository.dart';
import 'failed_delivery.dart';
import 'payment_card.dart';
import '../../../core/widgets/ui.dart';
import '../../auth/application/auth_controller.dart';
import '../data/pod_capture.dart';
import '../data/pod_draft.dart';
import '../data/pod_stamp.dart';
import 'pod_files_section.dart';
import 'pod_photo_crop.dart';
import 'proof_photos_section.dart';

/// POD: find the shipment, upload proof, then close the delivery on the server.
class PodPage extends ConsumerStatefulWidget {
  const PodPage({super.key, this.shipmentId, this.resume = false, this.afterDelivery = false});

  final String? shipmentId;

  /// Opened for a shipment already delivered (allowed off duty). Upload only, no delivery step; a delivered shipment
  /// found by its number works the same.
  final bool afterDelivery;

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
  bool _signing = false;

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

  /// Office staff on a delivered shipment: they add POD files. The server takes a delivery photo after delivery only
  /// from the delivery person who delivered it.
  PodFilesController? _files;

  bool get _afterDelivery => widget.afterDelivery || _shipment?.status == 'DELIVERED';

  /// A parcel not out for delivery yet that office staff may deliver themselves, once they confirm.
  ShipmentDetail? _early;
  bool _taking = false;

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

  /// What is due at delivery, as the server says; null while it is read or when reading failed.
  DeliveryCollection? _collection;
  Object? _collectionError;

  /// How the money due was settled; null until it is (and while nothing is due).
  PaymentChoice? _payment;

  /// Deliver must wait: the collection is not read yet (or could not be), or money is due and not settled.
  bool get _paymentPending => !_afterDelivery && (_collection == null || (_collection!.dueNow && _payment == null));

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
    )..addListener(_refresh);
    if (widget.shipmentId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await _load(byId: widget.shipmentId);
        if (widget.resume) await _resume();
      });
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _proof?.dispose();
    _files?.dispose();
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
      _early = null;
      _pod = null;
      _photo = null;
      _capture = null;
      _proof?.dispose();
      _proof = null;
      _files?.dispose();
      _files = null;
      _camera.forgetFix();
      _replacing = false;
      _installed = null;
      _collection = null;
      _collectionError = null;
      _payment = null;
      _maybeDelivered = false;
      _signature.clear();
      _signing = false;
    });
    if (ref.read(sessionProvider)?.isDeliveryPerson ?? false) unawaited(_camera.warmUp());
    try {
      final repo = ref.read(shipmentRepositoryProvider);
      final s = byId != null ? await repo.byId(byId) : await _byNumber(awb!);
      if (takeableForDelivery.contains(s.status) && (ref.read(sessionProvider)?.canDeliverFromAnyStatus ?? false)) {
        if (!mounted) return;
        if (awb != null) _awb.text = s.number;
        setState(() => _early = s);
        return;
      }
      if (s.status != 'OUT_FOR_DELIVERY' && s.status != 'DELIVERED') {
        throw ApiException(
          ApiErrorKind.validation,
          '${s.number} is ${statusStyle(s.status).label.toLowerCase()}. '
          'POD is only for shipments out for delivery or delivered.',
        );
      }
      // An earlier POD (e.g. from a lost answer) is reused instead of uploading a duplicate.
      final pod = await ref.read(podRepositoryProvider).latest(s.id);
      if (!mounted) return;
      _receiver.text = s.s('receiverName') ?? '';
      // A scanned label holds the AWB package id: show the shipment number instead.
      if (awb != null) _awb.text = s.number;
      final session = ref.read(sessionProvider);
      final officeFiles = s.status == 'DELIVERED' && !(session?.isDeliveryPerson ?? false);
      setState(() {
        _shipment = s;
        _pod = pod;
        if (officeFiles) {
          _files = PodFilesController(shipmentId: s.id, userId: session?.userId, repo: ref.read(podRepositoryProvider))
            ..addListener(_refresh);
          return;
        }
        _proof = ProofPhotosController(
          shipmentId: s.id,
          trackingNumber: s.number,
          camera: _camera,
          repo: ref.read(podRepositoryProvider),
        );
      });
      if (officeFiles) {
        unawaited(_files!.load());
        return;
      }
      unawaited(_proof!.load());
      if (!_afterDelivery) unawaited(_loadCollection(s.id));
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

  /// A failed read blocks Deliver with a retry: it must never read as "nothing to collect".
  Future<void> _loadCollection(String shipmentId) async {
    final seq = _loadSeq;
    setState(() {
      _collection = null;
      _collectionError = null;
      _payment = null;
    });
    try {
      final c = await ref.read(podRepositoryProvider).collection(shipmentId);
      if (mounted && seq == _loadSeq) setState(() => _collection = c);
    } catch (e) {
      if (mounted && seq == _loadSeq) setState(() => _collectionError = e);
    }
  }

  /// The picker, wrapped so that the page's state is saved while the camera is open (Android may close the app),
  /// then the crop page: the photo can be cut down before the location stamp is burned in. Read before any await.
  Future<Uint8List?> Function(ImageSource) _picker(PodPhotoTarget target) {
    final pick = ref.read(podImagePickerProvider);
    final drafts = ref.read(podDraftStoreProvider);
    final crop = ref.read(podPhotoCropperProvider);
    final userId = ref.read(sessionProvider)?.userId;
    Future<Uint8List?> pickOnce(ImageSource source) async {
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
              afterDelivery: _afterDelivery,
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
    }

    return (source) async {
      while (true) {
        final photo = await pickOnce(source);
        if (photo == null || !mounted) return null;
        switch (await crop(context, photo, camera: source == ImageSource.camera)) {
          case PodCropUse(:final photo):
            return photo;
          case PodCropRetake():
            if (!mounted) return null;
          case null:
            return null;
        }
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

  String get _savedText => _afterDelivery ? 'POD uploaded. The office will check it.' : 'Proof of delivery is saved.';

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
      showSubmitSuccess(context, _savedText, title: 'POD uploaded');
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
          showSubmitSuccess(context, _savedText, title: 'POD uploaded');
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

  Future<void> _takeForDelivery(ShipmentDetail s) async {
    final ok = await confirmAction(
      context,
      title: 'Deliver ${s.number} now?',
      message:
          'It is ${statusStyle(s.status).label.toLowerCase()}. It will go out for delivery in your name, and any '
          'payment due is booked to the delivering branch. Then add the POD and complete the delivery.',
      confirmLabel: 'Deliver now',
    );
    if (!ok || !mounted) return;
    setState(() => _taking = true);
    try {
      await ref.read(podRepositoryProvider).takeForDelivery(s.id);
      if (mounted) await _load(byId: s.id);
    } on ApiException catch (e) {
      // After a lost answer the parcel is read again: it opens for delivery if the server did take it.
      if (mounted && e.outcomeUnknown) await _load(byId: s.id);
      if (mounted && _shipment == null) showSubmitFailure(context, e, title: 'Not out for delivery');
    } finally {
      if (mounted) setState(() => _taking = false);
    }
  }

  Widget _earlyCard(ShipmentDetail s) => SectionCard(
    title: s.number,
    icon: Icons.local_shipping_outlined,
    color: AppColors.green,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(s.s('receiverName') ?? '', style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
          StatusBadge(s.status),
        ],
      ),
      const SizedBox(height: 8),
      const Text('Not out for delivery yet. If the receiver has the parcel, deliver it from here.'),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: _taking ? null : () => _takeForDelivery(s),
        icon: const Icon(Icons.task_alt),
        label: Text(_taking ? 'Please wait…' : 'Mark delivered'),
      ),
    ],
  );

  Future<void> _uploadFiles(PodFilesController files) async {
    final count = files.picked.length;
    try {
      final done = await files.upload();
      if (mounted) {
        showSubmitSuccess(context, '$done POD ${done == 1 ? 'photo' : 'photos'} uploaded.', title: 'POD uploaded');
      }
    } catch (e) {
      if (!mounted) return;
      final reason = e is ApiException ? e.message : 'Something went wrong.';
      showSubmitFailure(
        context,
        ApiException(ApiErrorKind.unknown, count == 1 ? reason : '${files.done} of $count uploaded. $reason'),
        title: 'POD not uploaded',
      );
    }
  }

  Future<void> _complete() async {
    final s = _shipment;
    if (s == null || _delivering) return;
    if (_receiver.text.trim().isEmpty) {
      showFailure(context, const ApiException(ApiErrorKind.validation, 'Enter who received the shipment.'));
      return;
    }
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
    if (_paymentPending) return;
    final payment = _payment;
    final paid = switch (payment) {
      PaidCash(:final amount) => ' ${Fmt.money(amount)} collected in cash.',
      PaidOnline(:final collection) => ' ${Fmt.money(collection.paidAmount ?? collection.amount)} paid online.',
      null => '',
    };
    final installation = !_needsInstallation
        ? ''
        : _installed!
        ? ' Installation done.'
        : ' Installation not done.';
    final ok = await confirmAction(
      context,
      title: 'Complete delivery?',
      message: '${s.number} delivered to ${_receiver.text.trim()}.$paid$installation The server confirms the status.',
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
            collectionMode: payment?.mode,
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
      // Any refusal while money was due (paid online meanwhile, charges rose, part paid): read again what is due
      // now and how it was paid, so the card shows the server's state rather than the stale choice.
      if (payment != null || (_collection?.dueNow ?? false)) unawaited(_loadCollection(s.id));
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
    final s = _loading || _error != null ? null : _shipment;
    return Scaffold(
      appBar: AppBar(
        flexibleSpace: const AppBarGradient(),
        title: TwoLineTitle(above: s?.number, title: s?.s('receiverName') ?? 'Proof of Delivery'),
      ),
      bottomNavigationBar: s == null ? null : BottomAction(child: _finishButton()),
      body: HeaderBand(
        child: ResponsiveBody(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              if (widget.shipmentId == null) ...[
                Card(
                  child: TextField(
                    controller: _awb,
                    // No new lookup while a photo is being located/stamped for the current shipment.
                    enabled: _capturing == null && !_taking && !(_files?.uploading ?? false),
                    textInputAction: TextInputAction.search,
                    textCapitalization: TextCapitalization.characters,
                    onSubmitted: (v) => v.trim().isEmpty ? null : _load(awb: v.trim()),
                    decoration: InputDecoration(
                      hintText: 'Shipment no. of the delivered shipment',
                      fillColor: AppColors.surface,
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: IconButton(
                        tooltip: 'Scan',
                        icon: const Icon(Icons.qr_code_scanner),
                        onPressed: _capturing != null || _taking || (_files?.uploading ?? false)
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
              else if (_early case final early?)
                _earlyCard(early)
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
      ),
    );
  }

  /// A delivery person's POD counts only when it was taken in the app (it carries capturedAt); the server refuses
  /// the delivery otherwise. After delivery any POD not rejected stands: the server takes no other photo.
  bool get _podReady {
    final deliveryPerson = ref.read(sessionProvider)?.isDeliveryPerson ?? false;
    return _pod != null && _pod!.readyFor(deliveryPerson: deliveryPerson && !_afterDelivery) && !_replacing;
  }

  /// The company does not require the POD photo (Company Settings → Shipment): Deliver is offered before a photo.
  /// Unknown until the collection is read, and never after delivery (that page only uploads a missing POD).
  bool get _podOptional => !_afterDelivery && _collection != null && !_collection!.podPhotoRequired;

  /// Deliver can be offered: the POD is on file, or the photo is optional and none is waiting to be uploaded.
  bool get _canDeliver => _podReady || (_podOptional && _photo == null);

  /// The next step, always in the same place. When it cannot be taken yet, it says what is missing.
  Widget _finishButton() {
    if (_files case final files?) {
      final n = files.picked.length;
      if (n == 0) {
        return JobButton.deliver(onPressed: () => context.pop(), icon: Icons.check, label: 'Done');
      }
      return FilledButton.icon(
        onPressed: files.uploading ? null : () => _uploadFiles(files),
        icon: const Icon(Icons.cloud_upload_outlined),
        label: Text(
          files.uploading
              ? 'Uploading ${files.done + 1} of ${files.total}…'
              : 'Upload $n ${n == 1 ? 'photo' : 'photos'}',
        ),
      );
    }
    if (_podReady && _afterDelivery) {
      return JobButton.deliver(onPressed: () => context.pop(), icon: Icons.check, label: 'Done');
    }
    if (_canDeliver && !_afterDelivery) {
      final missing = _needsInstallation && _installed == null;
      final unpaid = _paymentPending;
      return JobButton.deliver(
        onPressed: _delivering || missing || unpaid ? null : _complete,
        icon: Icons.task_alt,
        label: _delivering
            ? 'Completing…'
            : unpaid
            ? _collectionError != null
                  ? 'Payment details not loaded'
                  : _collection == null
                  ? 'Checking payment…'
                  : 'Choose payment to deliver'
            : missing
            ? 'Choose installation to finish'
            : _podReady
            ? 'Complete delivery'
            : 'Mark delivered',
      );
    }
    return FilledButton.icon(
      // With no photo yet the button takes it: the photo card may be scrolled out of sight.
      onPressed: _uploading || _capturing != null
          ? null
          : _photo == null
          ? () => _pick(ImageSource.camera)
          : _upload,
      icon: Icon(_photo == null ? Icons.photo_camera_outlined : Icons.cloud_upload_outlined),
      label: Text(
        _uploading
            ? 'Uploading…'
            : _photo == null
            ? 'Take a photo to finish'
            : 'Upload POD',
      ),
    );
  }

  Widget _photoArea({required bool cameraOnly}) {
    final busy = _uploading || _capturing != null;
    final gallery = OutlinedButton.icon(
      onPressed: busy ? null : () => _pick(ImageSource.gallery),
      icon: const Icon(Icons.photo_library_outlined),
      label: const Text('Gallery'),
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_photo == null)
            InkWell(
              key: const Key('take-photo'),
              onTap: busy ? null : () => _pick(ImageSource.camera),
              child: Ink(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 36),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFFE3FAEA), Color(0xFFDCF3FF)],
                  ),
                ),
                child: Column(
                  children: [
                    Container(
                      width: 96,
                      height: 96,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: AppColors.gradient(AppColors.green),
                        border: Border.all(color: Colors.white, width: 5),
                      ),
                      child: const Icon(Icons.photo_camera_outlined, color: Colors.white, size: 44),
                    ),
                    const SizedBox(height: 14),
                    const Text('Take delivery photo', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                    const SizedBox(height: 2),
                    const Text('Time and place are added', style: TextStyle(color: AppColors.textSecondary)),
                  ],
                ),
              ),
            )
          else
            Image.memory(
              _photo!,
              // The whole photo: the stamp lies on its bottom edge.
              height: 360,
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) =>
                  const Padding(padding: EdgeInsets.all(16), child: Text('Photo could not be shown. Retake it.')),
            ),
          if (_capturing != null || _progress != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  LinearProgressIndicator(value: _capturing == null ? _progress : null, color: AppColors.green),
                  const SizedBox(height: 4),
                  Text(_capturing ?? 'Uploading ${((_progress ?? 0) * 100).round()}%'),
                ],
              ),
            ),
          if (_photo != null || !cameraOnly)
            Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                spacing: 10,
                children: [
                  if (_photo != null)
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: busy ? null : () => _pick(ImageSource.camera),
                        icon: const Icon(Icons.photo_camera_outlined),
                        label: const Text('Retake'),
                      ),
                    ),
                  if (!cameraOnly) Expanded(child: gallery),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _signatureCard() => Card(
    margin: const EdgeInsets.only(bottom: 14),
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        InkWell(
          onTap: _signing ? null : () => setState(() => _signing = true),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                const IconBadge(Icons.draw_outlined, color: AppColors.purple, size: 44),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Signature', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
                      Text('Optional', style: TextStyle(color: AppColors.textSecondary)),
                    ],
                  ),
                ),
                if (_signing)
                  TextButton(onPressed: _signature.clear, child: const Text('Clear'))
                else
                  const Icon(Icons.add, color: AppColors.textPrimary),
              ],
            ),
          ),
        ),
        if (_signing)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: SignaturePad(controller: _signature),
          ),
      ],
    ),
  );

  List<Widget> _shipmentSection(ShipmentDetail s) {
    final cameraOnly = ref.watch(sessionProvider.select((x) => x?.isDeliveryPerson ?? false));
    final podReady = _podReady;
    final address = [s.s('receiverAddress'), s.s('receiverContact')].nonNulls.join('\n');

    return [
      // Already delivered: whatever was due was collected then.
      if (!_afterDelivery) ..._paymentSection(s),
      Card(
        margin: const EdgeInsets.only(bottom: 14),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.place_outlined, color: AppColors.indigo),
              const SizedBox(width: 10),
              Expanded(child: Text(address.isEmpty ? 'No address' : address, style: const TextStyle(fontSize: 15))),
              const SizedBox(width: 8),
              StatusBadge(s.status),
            ],
          ),
        ),
      ),
      if (_files case final files?) ...[
        if (_pod case final pod? when pod.usable) _ExistingPod(pod: pod, onReplace: null),
        PodFilesSection(key: ValueKey(files), controller: files),
      ] else
        ..._captureSection(s, podReady: podReady, cameraOnly: cameraOnly),
    ];
  }

  List<Widget> _captureSection(ShipmentDetail s, {required bool podReady, required bool cameraOnly}) {
    return [
      if (podReady)
        _ExistingPod(
          pod: _pod!,
          // After delivery the server takes a new photo only once the office rejects this one.
          onReplace: _afterDelivery
              ? null
              : () => setState(() {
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
        _photoArea(cameraOnly: cameraOnly),
        if (!_afterDelivery && _collection != null)
          Padding(
            key: const Key('pod-photo-note'),
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              _collection!.podPhotoRequired
                  ? 'POD photo required: upload it to complete the delivery.'
                  : 'POD photo optional: you can mark delivered without it.',
              style: const TextStyle(color: AppColors.textSecondary),
            ),
          ),
        if (_replacing)
          TextButton(onPressed: () => setState(() => _replacing = false), child: const Text('Keep the existing POD')),
      ],
      SectionCard(
        children: [
          TextField(
            controller: _receiver,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Received by', prefixIcon: Icon(Icons.person_outline)),
          ),
        ],
      ),
      // Days after delivery the receiver is not there to sign.
      if (!podReady && !_afterDelivery) _signatureCard(),
      // After delivery too: the server takes them for the rider's own delivery of the last 7 days.
      if ((s.status == 'OUT_FOR_DELIVERY' || _afterDelivery) && _proof != null)
        ProofPhotosSection(
          key: ValueKey(_proof),
          controller: _proof!,
          cameraOnly: cameraOnly,
          pick: _picker(PodPhotoTarget.proof),
        ),
      if (_canDeliver && !_afterDelivery) ...[
        const SizedBox(height: 12),
        TextField(
          controller: _remarks,
          decoration: const InputDecoration(labelText: 'Delivery remarks (optional)', fillColor: AppColors.surface),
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
      ],
      const SizedBox(height: 8),
      if (!_afterDelivery &&
          (canRecordFailedDelivery(ref) || (ref.read(sessionProvider)?.canDeliverFromAnyStatus ?? false)))
        TextButton.icon(
          onPressed: _delivering || _uploading ? null : _cannotDeliver,
          icon: const Icon(Icons.report_problem_outlined, color: AppColors.danger),
          label: const Text('Could not deliver?', style: TextStyle(color: AppColors.danger)),
        ),
    ];
  }

  List<Widget> _paymentSection(ShipmentDetail s) {
    final error = _collectionError;
    if (error != null) {
      return [
        Card(
          margin: const EdgeInsets.only(bottom: 14),
          color: AppColors.tint(AppColors.danger),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                const Text(
                  'Payment due could not be checked. Delivery is locked until it is.',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
                Text(error is ApiException ? error.message : 'Something went wrong.'),
                OutlinedButton.icon(
                  onPressed: () => _loadCollection(s.id),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
      ];
    }
    final c = _collection;
    if (c == null || !c.dueNow) return const [];
    return [
      PaymentCard(
        key: ValueKey(c),
        shipmentId: s.id,
        collection: c,
        onSettled: (p) {
          if (mounted) setState(() => _payment = p);
        },
      ),
    ];
  }
}

class _ExistingPod extends StatelessWidget {
  const _ExistingPod({required this.pod, required this.onReplace});

  final PodVerification pod;
  final VoidCallback? onReplace;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 14),
    color: AppColors.tint(AppColors.green),
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.verified_outlined, color: AppColors.green),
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
              // The whole photo: the location stamp lies along its bottom edge.
              child: Image.network(
                pod.photoUrl!,
                height: 320,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) => const Text('Photo stored on server.'),
              ),
            ),
          ],
          if (pod.reasons.isNotEmpty) ...[
            const SizedBox(height: 6),
            for (final r in pod.reasons) Text('• $r', style: const TextStyle(fontSize: 12)),
          ],
          if (onReplace != null) TextButton(onPressed: onReplace, child: const Text('Upload a different photo')),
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
