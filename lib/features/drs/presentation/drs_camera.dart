import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../core/theme/app_theme.dart';

/// Builds the live camera strip of Make my DRS; [onCode] gets each read barcode / QR value.
/// Overridable in tests (there is no camera there).
typedef DrsCameraBuilder = Widget Function(void Function(String code) onCode);

final drsCameraProvider = Provider<DrsCameraBuilder>(
  (ref) =>
      (onCode) => LiveScanStrip(onCode: onCode),
);

/// A short camera window with a barcode box and scan line. The camera runs while it is shown.
class LiveScanStrip extends StatefulWidget {
  const LiveScanStrip({super.key, required this.onCode});

  final void Function(String code) onCode;

  @override
  State<LiveScanStrip> createState() => _LiveScanStripState();
}

class _LiveScanStripState extends State<LiveScanStrip> {
  final _controller = MobileScannerController(detectionSpeed: DetectionSpeed.noDuplicates);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    final value = capture.barcodes.map((b) => b.rawValue?.trim()).nonNulls.where((v) => v.isNotEmpty).firstOrNull;
    if (value != null) widget.onCode(value);
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      MobileScanner(
        controller: _controller,
        fit: BoxFit.cover,
        onDetect: _onDetect,
        errorBuilder: (context, error) => ColoredBox(
          color: Colors.black,
          child: Center(
            child: Text(
              error.errorCode == MobileScannerErrorCode.permissionDenied
                  ? 'Camera permission is off. Allow it in Settings, or tap Type no.'
                  : 'The camera could not start. Tap Type no.',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ),
      ),
      Center(
        child: FractionallySizedBox(
          widthFactor: 0.7,
          heightFactor: 0.6,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white, width: 2),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Center(
              child: SizedBox(
                height: 2,
                width: double.infinity,
                child: ColoredBox(color: AppColors.danger),
              ),
            ),
          ),
        ),
      ),
      Positioned(
        top: 4,
        right: 4,
        child: IconButton(
          tooltip: 'Torch',
          color: Colors.white,
          icon: const Icon(Icons.flash_on),
          onPressed: _controller.toggleTorch,
        ),
      ),
    ],
  );
}
