import 'dart:typed_data';

import 'package:branch_ops/core/i18n/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../documents/pdf_documents.dart' show LabelSize;
import 'thermal_printer.dart';

/// Bottom sheet that prints a label PDF of [size] stickers on a paired Bluetooth label printer.
/// [onOtherPrinter] offers the phone's own print screen as well (Wi-Fi printers, save as PDF).
Future<void> showThermalPrintSheet(
  BuildContext context,
  Uint8List pdf,
  LabelSize size, {
  VoidCallback? onOtherPrinter,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => ThermalPrintSheet(pdf: pdf, size: size, onOtherPrinter: onOtherPrinter),
);

class ThermalPrintSheet extends ConsumerStatefulWidget {
  const ThermalPrintSheet({super.key, required this.pdf, required this.size, this.onOtherPrinter});
  final Uint8List pdf;
  final LabelSize size;
  final VoidCallback? onOtherPrinter;

  @override
  ConsumerState<ThermalPrintSheet> createState() => _ThermalPrintSheetState();
}

class _ThermalPrintSheetState extends ConsumerState<ThermalPrintSheet> {
  List<BtDevice>? _devices;
  String? _mac;
  bool _upsideDown = false;
  bool _busy = false;

  /// The label being sent, and how many there are.
  (int, int)? _sending;
  String? _error;
  bool _needsPermission = false;

  /// Set while the user is in the phone's settings; the list is read again when they come back.
  bool _inSettings = false;
  late final AppLifecycleListener _lifecycle;

  ThermalPrinter get _printer => ref.read(thermalPrinterProvider);

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (!_inSettings) return;
        _inSettings = false;
        _load();
      },
    );
    _load();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _openSettings() async {
    _inSettings = true;
    await (_needsPermission ? _printer.openAppSettings() : _printer.openBluetoothSettings());
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _needsPermission = false;
      _devices = null;
    });
    try {
      final saved = await _printer.saved();
      final devices = await _printer.paired();
      if (!mounted) return;
      setState(() {
        _devices = devices;
        _upsideDown = saved?.upsideDown ?? false;
        _mac = devices.any((d) => d.mac == saved?.mac) ? saved!.mac : devices.firstOrNull?.mac;
      });
    } on PrinterException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _needsPermission = e.needsPermission;
          _devices = const [];
        });
      }
    }
  }

  Future<void> _print() async {
    final d = _devices!.firstWhere((d) => d.mac == _mac);
    final choice = (name: d.name, mac: d.mac, upsideDown: _upsideDown);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _printer.save(choice);
      final n = await _printer.printLabels(
        widget.pdf,
        choice,
        widget.size,
        onSending: (n, total) {
          if (mounted) setState(() => _sending = (n, total));
        },
      );
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop();
      messenger.showSnackBar(
        SnackBar(content: Text(n == 1 ? '1 label sent to ${d.name}' : '$n labels sent to ${d.name}')),
      );
    } on PrinterException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _sending = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final devices = _devices;
    final theme = Theme.of(context);
    return PopScope(
      // Stays open while sending, so an error is not missed.
      canPop: !_busy,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Select Printer', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text('${widget.size.title} label roll', style: theme.textTheme.bodySmall),
              const SizedBox(height: 8),
              if (devices == null)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (devices.isEmpty && _error == null)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'No paired printer. Turn the printer on, tap Pair printer, choose it in the '
                    'Bluetooth list (PIN 0000), then come back here.',
                  ),
                )
              else
                // Phones often have many paired devices: the list scrolls, the buttons stay in view.
                Flexible(
                  child: RadioGroup<String>(
                    groupValue: _mac,
                    onChanged: (v) => _busy ? null : setState(() => _mac = v),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final d in devices)
                          RadioListTile<String>(
                            value: d.mac,
                            title: Text(d.name),
                            subtitle: Text(d.mac),
                            contentPadding: EdgeInsets.zero,
                          ),
                      ],
                    ),
                  ),
                ),
              if (devices != null && devices.isNotEmpty)
                SwitchListTile(
                  value: _upsideDown,
                  onChanged: _busy ? null : (v) => setState(() => _upsideDown = v),
                  title: const Text('Print upside down'),
                  subtitle: const Text('Turn on if labels come out the wrong way round'),
                  contentPadding: EdgeInsets.zero,
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                ),
              const SizedBox(height: 8),
              if (devices != null)
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton.icon(
                      // The app's buttons are full width; this one shares its row.
                      style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                      onPressed: _busy ? null : _openSettings,
                      icon: Icon(_needsPermission ? Icons.settings_outlined : Icons.bluetooth_searching),
                      label: Text(_needsPermission ? 'Open app settings' : 'Pair printer'),
                    ),
                    TextButton(onPressed: _busy ? null : _load, child: const Text('Refresh')),
                    if (widget.onOtherPrinter != null)
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () {
                                Navigator.of(context).pop();
                                widget.onOtherPrinter!();
                              },
                        child: const Text('Other printer'),
                      ),
                  ],
                ),
              const SizedBox(height: 8),
              if (devices != null && devices.isNotEmpty)
                FilledButton.icon(
                  onPressed: _busy || _mac == null ? null : _print,
                  icon: _busy
                      ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.print),
                  label: Text(switch (_sending) {
                    (final n, final total) => 'Sending $n of $total',
                    null => 'Print labels',
                  }),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
