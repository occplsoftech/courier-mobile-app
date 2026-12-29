import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../booking/presentation/photo_crop_page.dart';

/// What the person chose on the crop page.
sealed class PodCrop {
  const PodCrop();
}

/// Use this photo (the kept part, or the whole photo when nothing was cut).
class PodCropUse extends PodCrop {
  const PodCropUse(this.photo);

  final Uint8List photo;
}

/// Take (or choose) the photo again.
class PodCropRetake extends PodCrop {
  const PodCropRetake();
}

/// Shows [photo] to crop before the location stamp is burned in, so the stamp is never cut off.
/// Null when the page is closed: keep no photo.
typedef PodPhotoCropper = Future<PodCrop?> Function(BuildContext context, Uint8List photo, {required bool camera});

/// Overridable in tests (the crop page needs real image decoding).
final podPhotoCropperProvider = Provider<PodPhotoCropper>((ref) => cropPodPhoto);

Future<PodCrop?> cropPodPhoto(BuildContext context, Uint8List photo, {required bool camera}) async {
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final codec = await ui.instantiateImageCodec(photo);
  final ui.Image image;
  try {
    image = (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
  // An earlier message would cover the crop page's buttons.
  messenger?.clearSnackBars();
  final result = await navigator.push<CropResult>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => PhotoCropPage(
        image: image,
        retakeLabel: camera ? 'Retake' : 'Choose another',
        useLabel: 'Use photo',
        useIcon: Icons.check,
      ),
    ),
  );
  try {
    switch (result) {
      case null:
        return null;
      case CropRetake():
        return const PodCropRetake();
      case CropDone(image: final kept):
        try {
          // Lossless: the stamp step decodes it and makes the one JPEG that is uploaded.
          final png = await kept.toByteData(format: ui.ImageByteFormat.png);
          if (png == null) throw const FormatException('Photo could not be read.');
          return PodCropUse(png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes));
        } finally {
          if (!identical(kept, image)) kept.dispose();
        }
    }
  } finally {
    image.dispose();
  }
}
