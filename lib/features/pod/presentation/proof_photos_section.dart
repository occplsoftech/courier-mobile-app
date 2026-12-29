import 'dart:typed_data';

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/ui.dart';
import '../data/pod_capture.dart';
import '../data/pod_repository.dart';

/// Most proof photos one delivery attempt takes (the server refuses a 6th).
const proofPhotoLimit = 5;

/// A proof photo that is still on its way to the server, or failed to get there.
class PendingProof {
  PendingProof(this.bytes, this.capture);

  final Uint8List bytes;
  final PodCapture capture;
  bool failed = false;
}

/// The proof photos of one shipment: the ones the server holds plus the uploads in flight or failed. Owned by the
/// POD page, so Deliver can ask before leaving photos behind.
class ProofPhotosController extends ChangeNotifier {
  ProofPhotosController({
    required this.shipmentId,
    required this.trackingNumber,
    required this.camera,
    required this.repo,
  });

  final String shipmentId;
  final String trackingNumber;
  final PodCamera camera;
  final PodRepository repo;

  /// Shows a failed upload (set by the section, which has a context).
  void Function(Object error)? onError;

  List<ProofPhoto> uploaded = const [];
  final pending = <PendingProof>[];
  bool _picking = false;
  bool _disposed = false;

  /// Shows the photos the server already holds for this attempt (the page was reopened). A failure is ignored:
  /// the section still works, and the server's own limit still applies.
  Future<void> load() async {
    try {
      final all = await repo.proofPhotos(shipmentId);
      final current = all.where((p) => p.currentAttempt).toList().reversed.toList();
      if (_disposed || current.length <= uploaded.length) return;
      uploaded = current;
      _changed();
    } catch (_) {}
  }

  /// Uploaded and pending photos both count towards the limit.
  int get count => uploaded.length + pending.length;

  /// Uploads still running or failed: leaving now would drop them.
  /// A capture still running counts too: its photo would upload after the delivery is closed.
  bool get hasPending => pending.isNotEmpty || _picking;

  /// "Getting location…" / "Stamping photo…" while a proof capture runs, else null.
  String? get captureStage => _picking ? camera.stage : null;

  bool get busy => _picking || camera.stage != null;

  bool get canAdd => count < proofPhotoLimit && !busy;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  /// Picks a photo and uploads it at once. [pick] is read by the caller before any await.
  Future<void> add(ImageSource source, Future<Uint8List?> Function(ImageSource) pick) async {
    if (!canAdd) return;
    _picking = true;
    _changed();
    PendingProof item;
    try {
      final bytes = await pick(source);
      if (bytes == null || _disposed) return;
      if (source == ImageSource.camera) {
        final shot = await camera.capture(bytes, trackingNumber: trackingNumber, isStale: () => _disposed);
        if (shot == null) return;
        item = PendingProof(shot.jpeg, shot.capture);
      } else {
        // A gallery pick has no fix and no stamp; it carries the pick time.
        item = PendingProof(bytes, PodCapture(capturedAt: camera.clock()));
      }
    } catch (e) {
      if (!_disposed) {
        onError?.call(
          e is ApiException
              ? e
              : const ApiException(ApiErrorKind.validation, 'Photo could not be processed. Retake it.'),
        );
      }
      return;
    } finally {
      _picking = false;
      _changed();
    }
    pending.add(item);
    _changed();
    await _send(item);
  }

  Future<void> retry(PendingProof item) async {
    if (!item.failed) return;
    await _send(item);
  }

  Future<void> _send(PendingProof item) async {
    item.failed = false;
    _changed();
    try {
      final photos = await repo.addProofPhoto(shipmentId: shipmentId, jpeg: item.bytes, capture: item.capture);
      pending.remove(item);
      // Answers may cross: keep the longer list (it is this attempt's photos, oldest first).
      if (photos.length >= uploaded.length) uploaded = photos;
    } catch (e) {
      // The server refused this photo (e.g. the 6th): retrying cannot help, so drop it. Network, timeout and 5xx
      // keep it for Retry; the same capture time is re-sent, which the server de-duplicates.
      final refused =
          e is ApiException &&
          (e.kind == ApiErrorKind.validation || e.kind == ApiErrorKind.forbidden || e.kind == ApiErrorKind.notFound);
      if (refused) {
        pending.remove(item);
      } else {
        item.failed = true;
      }
      if (!_disposed) onError?.call(e);
    }
    _changed();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// "Proof photos (optional, up to 5)": a thumbnail row and an Add photo button. Each photo uploads right away.
class ProofPhotosSection extends ConsumerStatefulWidget {
  const ProofPhotosSection({
    super.key,
    required this.controller,
    required this.cameraOnly,
    this.pick,
    this.title = 'Proof photos (optional, up to 5)',
    this.addLabel = 'Add photo',
  });

  /// Card title and camera button label (the failed-delivery form asks for a required photo).
  final String title;
  final String addLabel;

  final ProofPhotosController controller;

  /// The picker to use (the POD page's, which saves a draft while the camera is open); defaults to the plain one.
  final Future<Uint8List?> Function(ImageSource source)? pick;

  /// A delivery person gets the camera only.
  final bool cameraOnly;

  @override
  ConsumerState<ProofPhotosSection> createState() => _ProofPhotosSectionState();
}

class _ProofPhotosSectionState extends ConsumerState<ProofPhotosSection> {
  @override
  void initState() {
    super.initState();
    widget.controller.onError = (e) {
      if (mounted) showFailure(context, e);
    };
  }

  void _add(ImageSource source) => widget.controller.add(source, widget.pick ?? ref.read(podImagePickerProvider));

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListenableBuilder(
      listenable: Listenable.merge([c, c.camera]),
      builder: (context, _) => SectionCard(
        title: widget.title,
        icon: Icons.collections_outlined,
        color: AppColors.indigo,
        children: [
          if (c.count > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final p in c.uploaded) _Thumb(child: _network(p.url)),
                  for (final p in c.pending) _PendingThumb(item: p, onRetry: () => c.retry(p)),
                ],
              ),
            ),
          if (c.captureStage != null) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 4),
            Text(c.captureStage!, style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: c.canAdd ? () => _add(ImageSource.camera) : null,
                  icon: const Icon(Icons.add_a_photo_outlined),
                  label: Text(widget.addLabel),
                ),
              ),
              if (!widget.cameraOnly) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: c.canAdd ? () => _add(ImageSource.gallery) : null,
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('Add from gallery'),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _network(String url) => Image.network(
    url,
    fit: BoxFit.cover,
    errorBuilder: (_, _, _) => const Center(child: Icon(Icons.image_outlined)),
  );
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: SizedBox(width: 72, height: 72, child: child),
  );
}

class _PendingThumb extends StatelessWidget {
  const _PendingThumb({required this.item, required this.onRetry});

  final PendingProof item;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => _Thumb(
    child: Stack(
      fit: StackFit.expand,
      children: [
        Image.memory(
          item.bytes,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => const Center(child: Icon(Icons.image_outlined)),
        ),
        ColoredBox(
          color: Colors.black45,
          child: item.failed
              ? Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.error_outline, color: Colors.white),
                    InkWell(
                      onTap: onRetry,
                      child: const Padding(
                        padding: EdgeInsets.all(4),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            'Retry',
                            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ),
                  ],
                )
              : const Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                  ),
                ),
        ),
      ],
    ),
  );
}
