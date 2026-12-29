import 'dart:math';

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/state_views.dart';
import '../../../core/widgets/ui.dart';
import '../../shipments/data/shipment_models.dart';
import '../../shipments/presentation/shipment_detail_page.dart' show ServerImage, openShipmentFile;
import '../data/pod_capture.dart';
import '../data/pod_repository.dart';

/// Most POD files one shipment takes (the server refuses a 21st).
const podFileLimit = 20;

/// A photo chosen but not uploaded yet.
class PickedPodPhoto {
  PickedPodPhoto(this.bytes);

  final Uint8List bytes;

  /// Set while it is not known whether the server saved this photo (the answer was lost): the files that were there
  /// before it was sent. Null when it was surely not saved.
  Set<String>? _filesBefore;
}

/// The POD files office staff add to a delivered shipment: the ones on the server and the ones chosen to upload.
class PodFilesController extends ChangeNotifier {
  PodFilesController({required this.shipmentId, required this.userId, required this.repo});

  final String shipmentId;
  final String? userId;
  final PodRepository repo;

  /// Null until read: how many more fit is then unknown, so nothing can be added.
  List<PodFile>? uploaded;
  Object? loadError;
  final picked = <PickedPodPhoto>[];

  /// The running upload; [total] is 0 when none runs.
  int done = 0;
  int total = 0;
  bool _disposed = false;

  bool get uploading => total > 0;

  int get left => max(0, podFileLimit - (uploaded?.length ?? podFileLimit) - picked.length);

  bool get canAdd => left > 0 && !uploading;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    loadError = null;
    _changed();
    try {
      uploaded = await repo.podFiles(shipmentId);
    } catch (e) {
      loadError = e;
    }
    _changed();
  }

  /// Adds the photos that still fit and answers how many were left out.
  int add(List<Uint8List> photos) {
    final fit = photos.take(left).toList();
    picked.addAll(fit.map(PickedPodPhoto.new));
    _changed();
    return photos.length - fit.length;
  }

  void remove(PickedPodPhoto photo) {
    if (uploading) return;
    picked.remove(photo);
    _changed();
  }

  /// Uploads the chosen photos one by one (a single request with all of them could pass the server's size limit) and
  /// answers how many. Stops at the first failure and throws it; [done] tells how many got through, the rest stay.
  Future<int> upload() async {
    if (uploading || picked.isEmpty) return 0;
    final batch = [...picked];
    done = 0;
    total = batch.length;
    _changed();
    try {
      for (final photo in batch) {
        await _send(photo);
        picked.remove(photo);
        done++;
        _changed();
      }
      return done;
    } finally {
      total = 0;
      _changed();
    }
  }

  Future<void> _send(PickedPodPhoto photo) async {
    // Sent before with the answer lost: look first, or it could be stored twice.
    if (photo._filesBefore != null && await _landed(photo)) return;
    photo._filesBefore = {for (final f in uploaded!) f.id};
    try {
      uploaded = await repo.addPodFile(shipmentId: shipmentId, jpeg: photo.bytes);
    } on ApiException catch (e) {
      if (!e.outcomeUnknown) {
        photo._filesBefore = null;
        rethrow;
      }
      bool landed;
      try {
        landed = await _landed(photo);
      } catch (_) {
        landed = false;
      }
      if (!landed) rethrow;
    }
  }

  /// Whether the server holds a new file of this user since [photo] was sent.
  Future<bool> _landed(PickedPodPhoto photo) async {
    final now = uploaded = await repo.podFiles(shipmentId);
    return now.any((f) => f.uploadedBy == userId && !photo._filesBefore!.contains(f.id));
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// "POD photos": what is uploaded, what is chosen, and the Camera and Gallery buttons (gallery: many at once).
class PodFilesSection extends ConsumerStatefulWidget {
  const PodFilesSection({super.key, required this.controller});

  final PodFilesController controller;

  @override
  ConsumerState<PodFilesSection> createState() => _PodFilesSectionState();
}

class _PodFilesSectionState extends ConsumerState<PodFilesSection> {
  bool _picking = false;

  Future<void> _pick(Future<List<Uint8List>> Function() pick) async {
    setState(() => _picking = true);
    try {
      final leftOut = widget.controller.add(await pick());
      if (leftOut > 0 && mounted) {
        showFailure(
          context,
          ApiException(
            ApiErrorKind.validation,
            '$leftOut ${leftOut == 1 ? 'photo was' : 'photos were'} left out: '
            'a shipment takes up to $podFileLimit POD files.',
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      final denied = e is PlatformException && (e.code == 'camera_access_denied' || e.code == 'photo_access_denied');
      showFailure(
        context,
        ApiException(
          ApiErrorKind.validation,
          denied
              ? 'Permission is off. Allow it in Settings, then try again.'
              : 'The photos could not be read. Try again.',
        ),
      );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final files = c.uploaded;
        final canAdd = c.canAdd && !_picking;
        return SectionCard(
          title: 'POD photos',
          icon: Icons.collections_outlined,
          color: AppColors.green,
          children: [
            if (files == null && c.loadError == null)
              const LinearProgressIndicator()
            else if (files == null) ...[
              const Text('The uploaded POD files could not be read.'),
              const SizedBox(height: 8),
              OutlinedButton.icon(onPressed: c.load, icon: const Icon(Icons.refresh), label: const Text('Retry')),
            ] else ...[
              Text(
                'Uploaded: ${files.length} of $podFileLimit',
                style: const TextStyle(color: AppColors.textSecondary),
              ),
              if (files.isNotEmpty) ...[const SizedBox(height: 8), PodFileThumbs(files: files)],
              if (c.picked.isNotEmpty) ...[
                const SizedBox(height: 14),
                const Text('Ready to upload', style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final p in c.picked)
                      _PickedThumb(key: ObjectKey(p), photo: p, onRemove: c.uploading ? null : () => c.remove(p)),
                  ],
                ),
              ],
              if (_picking) ...[const SizedBox(height: 12), const LinearProgressIndicator()],
              if (c.uploading) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(value: c.done / c.total, color: AppColors.green),
              ],
              const SizedBox(height: 12),
              Row(
                spacing: 10,
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: canAdd
                          ? () => _pick(() async => [?await ref.read(podImagePickerProvider)(ImageSource.camera)])
                          : null,
                      icon: const Icon(Icons.photo_camera_outlined),
                      label: const Text('Camera'),
                    ),
                  ),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: canAdd ? () => _pick(ref.read(podMultiImagePickerProvider)) : null,
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Gallery'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Thumbnails of uploaded POD files; a tap opens the file.
class PodFileThumbs extends ConsumerWidget {
  const PodFileThumbs({super.key, required this.files});

  final List<PodFile> files;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final f in files)
        InkWell(
          onTap: () => openShipmentFile(context, ref, ShipmentFile(label: 'POD file', url: f.url, type: 'POD')),
          child: _box(
            f.pdf
                ? const Center(child: Icon(Icons.picture_as_pdf_outlined, color: AppColors.danger))
                : ServerImage(
                    f.url,
                    fit: BoxFit.cover,
                    error: const Center(child: Icon(Icons.image_outlined)),
                  ),
          ),
        ),
    ],
  );
}

Widget _box(Widget child) => ClipRRect(
  borderRadius: BorderRadius.circular(8),
  child: SizedBox(width: 84, height: 84, child: child),
);

class _PickedThumb extends StatelessWidget {
  const _PickedThumb({super.key, required this.photo, required this.onRemove});

  final PickedPodPhoto photo;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) => _box(
    Stack(
      fit: StackFit.expand,
      children: [
        Image.memory(
          photo.bytes,
          fit: BoxFit.cover,
          cacheWidth: 252,
          errorBuilder: (_, _, _) => const Center(child: Icon(Icons.image_outlined)),
        ),
        if (onRemove != null)
          Align(
            alignment: Alignment.topRight,
            child: IconButton(
              tooltip: 'Remove photo',
              onPressed: onRemove,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
              icon: const Icon(Icons.cancel, color: Colors.white, shadows: [Shadow(blurRadius: 4)]),
            ),
          ),
      ],
    ),
  );
}
