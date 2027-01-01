import 'dart:typed_data';

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart' show PdfPageFormat;
import 'package:printing/printing.dart';

import '../../core/platform.dart';
import '../../core/widgets/state_views.dart';
import '../../core/widgets/ui.dart';
import '../printer/thermal_print_sheet.dart';
import 'document_service.dart';
import 'label_picker.dart';
import 'pdf_documents.dart';

export 'pdf_documents.dart' show LabelSize;

/// Opens a generated PDF with the system print and share actions.
Future<void> openDocument(
  BuildContext context, {
  required String title,
  required String fileName,
  required Future<Uint8List> Function() build,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => DocumentPage(title: title, fileName: fileName, build: (_) => build()),
  ),
);

class DocumentPage extends StatefulWidget {
  const DocumentPage({
    super.key,
    required this.title,
    required this.fileName,
    required this.build,
    this.labels,
    this.packages = 1,
    this.bluetooth = false,
  });

  final String title;
  final String fileName;

  /// Makes the PDF. For labels, with the package numbers to print; null means all of them.
  final Future<Uint8List> Function(List<int>? only) build;

  /// Set for labels.
  final LabelSize? labels;

  /// How many labels there are to choose from.
  final int packages;

  /// Sticker sizes print on a Bluetooth label printer. Off in the browser, which cannot reach one.
  final bool bluetooth;

  @override
  State<DocumentPage> createState() => _DocumentPageState();
}

class _DocumentPageState extends State<DocumentPage> {
  late Future<Uint8List> _pdf = widget.build(null);

  /// Package numbers chosen to print; null prints all.
  List<int>? _only;

  Future<void> _choose() async {
    final picked = await showLabelPicker(context, packages: widget.packages, chosen: _only);
    if (picked == null || !mounted) return;
    setState(() {
      _only = picked.length == widget.packages ? null : picked;
      // ignore(): a failure is shown by the FutureBuilder, which may not be listening yet.
      _pdf = widget.build(_only)..ignore();
    });
  }

  @override
  Widget build(BuildContext context) {
    final sticker = widget.bluetooth && widget.labels?.roll != null ? widget.labels : null;
    return Scaffold(
      appBar: AppBar(flexibleSpace: const AppBarGradient(), title: Text(widget.title)),
      body: Column(
        children: [
          if (widget.labels != null && widget.packages > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      switch (_only) {
                        null => 'All ${widget.packages} labels',
                        final only => 'Labels ${labelRanges(only)} of ${widget.packages}',
                      },
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  TextButton(onPressed: _choose, child: const Text('Choose labels')),
                ],
              ),
            ),
          Expanded(
            child: FutureBuilder<Uint8List>(
              future: _pdf,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const LoadingView(message: 'Preparing document…');
                }
                if (snap.hasError) {
                  return ErrorView(error: snap.error!, onRetry: () => setState(() => _pdf = widget.build(_only)));
                }
                final bytes = snap.data!;
                return PdfPreview(
                  // The preview keeps its first PDF, so a new choice of labels needs a new one.
                  key: ObjectKey(bytes),
                  build: (_) => bytes,
                  initialPageFormat: widget.labels == LabelSize.a4 ? PdfPageFormat.a4 : null,
                  pdfFileName: widget.fileName,
                  canChangePageFormat: false,
                  canChangeOrientation: false,
                  canDebug: false,
                  // The phone's own print screen never lists a Bluetooth label printer, so for
                  // stickers the print button opens the app's printer list instead.
                  allowPrinting: sticker == null,
                  allowSharing: true,
                  actions: [
                    if (sticker != null)
                      PdfPreviewAction(
                        icon: const Icon(Icons.print),
                        onPressed: (context, _, _) => showThermalPrintSheet(
                          context,
                          bytes,
                          sticker,
                          onOtherPrinter: () => Printing.layoutPdf(name: widget.fileName, onLayout: (_) => bytes),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Web "Shipment Copy" (customer, POD and office copies on one A4 page).
Future<void> openShipmentCopy(BuildContext context, WidgetRef ref, String shipmentId, String shipmentNumber) =>
    openDocument(
      context,
      title: 'Shipment copy $shipmentNumber',
      fileName: 'shipment-copy-$shipmentNumber.pdf',
      build: () => ref.read(documentServiceProvider).shipmentCopy(shipmentId),
    );

/// Asks for the label size, then opens one label per package of a shipment. [packages] lets the user print only some
/// of them, e.g. the ones a printer missed.
Future<void> openLabels(
  BuildContext context,
  WidgetRef ref,
  String shipmentId,
  String shipmentNumber, {
  required int packages,
}) async {
  final bluetooth = !ref.read(runsInBrowserProvider);
  final size = await showModalBottomSheet<LabelSize>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => _LabelSizes(bluetooth: bluetooth),
  );
  if (size == null || !context.mounted) return;
  // Read now: the page this was opened from may be gone when the labels are made again.
  final documents = ref.read(documentServiceProvider);
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => DocumentPage(
        title: 'Labels $shipmentNumber',
        fileName: 'label-$shipmentNumber-${size.name}.pdf',
        build: (only) => documents.label(shipmentId, size: size, only: only),
        labels: size,
        packages: packages,
        bluetooth: bluetooth,
      ),
    ),
  );
}

class _LabelSizes extends StatelessWidget {
  const _LabelSizes({required this.bluetooth});
  final bool bluetooth;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('Choose label size', style: Theme.of(context).textTheme.titleMedium),
          ),
          for (final size in LabelSize.values)
            ListTile(
              leading: Icon(size.roll == null ? Icons.description_outlined : Icons.label_outline),
              title: Text(size.title),
              subtitle: Text(
                size.roll != null && bluetooth
                    ? 'Sticker, Bluetooth label printer'
                    : size.roll != null
                    ? 'Sticker'
                    : size == LabelSize.a4
                    ? 'Office printer'
                    : 'Big label, one on each page',
              ),
              onTap: () => Navigator.of(context).pop(size),
            ),
        ],
      ),
    ),
  );
}
