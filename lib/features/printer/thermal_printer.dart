import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:printing/printing.dart';

import '../../core/storage/secure_store.dart';
import '../documents/pdf_documents.dart' show LabelSize;
import 'tspl.dart';

/// A Bluetooth device the phone is paired with.
typedef BtDevice = ({String name, String mac});

/// The phone's Bluetooth, as far as label printing needs it.
abstract class BtPort {
  /// Asks for the Bluetooth permission when Android needs it; true when granted.
  Future<bool> permission();
  Future<bool> enabled();
  Future<List<BtDevice>> paired();
  Future<bool> connect(String mac);
  Future<bool> write(List<int> bytes);

  /// Opens the phone's Bluetooth settings, where printers are paired.
  Future<void> openBluetoothSettings();

  /// Opens Saarthi's own page in the phone's settings, where permissions are allowed.
  Future<void> openAppSettings();
}

class PluginBtPort implements BtPort {
  static const _settings = MethodChannel('branch_ops/settings');

  @override
  Future<bool> permission() => PrintBluetoothThermal.isPermissionBluetoothGranted;
  @override
  Future<bool> enabled() => PrintBluetoothThermal.bluetoothEnabled;
  @override
  Future<List<BtDevice>> paired() async => [
    for (final d in await PrintBluetoothThermal.pairedBluetooths) (name: d.name, mac: d.macAdress),
  ];
  @override
  Future<bool> connect(String mac) => PrintBluetoothThermal.connect(macPrinterAddress: mac);
  @override
  // The Android plugin takes only a plain list: a Uint8List arrives there as a byte array,
  // which it refuses without sending anything.
  Future<bool> write(List<int> bytes) => PrintBluetoothThermal.writeBytes([...bytes]);
  @override
  Future<void> openBluetoothSettings() => _settings.invokeMethod('bluetooth');
  @override
  Future<void> openAppSettings() => _settings.invokeMethod('app');
}

final btPortProvider = Provider<BtPort>((_) => PluginBtPort());

/// Turns each PDF page into a 1-bit page at the printer's [dpi].
typedef PdfToMono = Future<List<MonoBitmap>> Function(Uint8List pdf, double dpi);

final pdfToMonoProvider = Provider<PdfToMono>(
  (_) =>
      (pdf, dpi) async => [
        await for (final r in Printing.raster(pdf, dpi: dpi)) MonoBitmap.fromRgba(r.width, r.height, r.pixels),
      ],
);

/// The label printer this phone prints on, remembered between prints.
typedef PrinterChoice = ({String name, String mac, bool upsideDown});

class PrinterException implements Exception {
  const PrinterException(this.message, {this.needsPermission = false});
  final String message;

  /// Android's Nearby devices permission is refused; it can be allowed in the app's settings.
  final bool needsPermission;
  @override
  String toString() => message;
}

/// Prints sticker labels on a TSPL label printer (DCode 4B-2043PB, DC MP30) over Bluetooth.
class ThermalPrinter {
  ThermalPrinter(this._ref);
  final Ref _ref;

  static const _key = 'thermal_printer';

  /// 203 dpi print head.
  static const dpi = 203.0;

  /// Time a sticker takes to print and feed, on the slow side (50 mm a second). Labels sent faster
  /// than they print pile up in the printer's memory, and a full one drops labels without a word.
  static Duration feedTime(int heightMm) => Duration(milliseconds: heightMm * 20);

  BtPort get _bt => _ref.read(btPortProvider);

  Future<PrinterChoice?> saved() async {
    final v = await _ref.read(secureStoreProvider).readValue(_key);
    final parts = v?.split('\n');
    if (parts == null || parts.length < 3) return null;
    return (mac: parts[0], upsideDown: parts[1] == '1', name: parts.sublist(2).join('\n'));
  }

  Future<void> openBluetoothSettings() => _bt.openBluetoothSettings();
  Future<void> openAppSettings() => _bt.openAppSettings();

  Future<void> save(PrinterChoice p) =>
      _ref.read(secureStoreProvider).writeValue(_key, '${p.mac}\n${p.upsideDown ? 1 : 0}\n${p.name}');

  Future<void> _ready() async {
    if (!await _bt.permission()) {
      throw const PrinterException(
        'Allow Nearby devices (Bluetooth) for Saarthi to print labels.',
        needsPermission: true,
      );
    }
    if (!await _bt.enabled()) throw const PrinterException('Turn on Bluetooth to print labels.');
  }

  /// Paired devices, likely label printers first.
  Future<List<BtDevice>> paired() async {
    await _ready();
    final all = await _bt.paired();
    bool printer(BtDevice d) => RegExp(r'^4B-|MP30|print|label|dcode|tsc', caseSensitive: false).hasMatch(d.name);
    return [...all.where(printer), ...all.where((d) => !printer(d))];
  }

  /// Prints every page of [pdf] ([size] stickers) on [p]; returns how many were sent.
  /// [onSending] is told which label (1-based) is going out, and of how many.
  Future<int> printLabels(
    Uint8List pdf,
    PrinterChoice p,
    LabelSize size, {
    void Function(int n, int total)? onSending,
  }) async {
    final roll = size.roll!;
    await _ready();
    final pages = await _ref.read(pdfToMonoProvider)(pdf, dpi);
    if (pages.isEmpty) throw const PrinterException('Nothing to print.');
    if (!await _bt.connect(p.mac)) {
      throw PrinterException('Could not connect to ${p.name}. Check it is on, near the phone, and paired.');
    }
    // One label at a time: the plugin sends on the app's main thread.
    for (final (i, page) in pages.indexed) {
      if (i > 0) await Future<void>.delayed(feedTime(roll.heightMm));
      onSending?.call(i + 1, pages.length);
      final job = tsplJob([page], widthMm: roll.widthMm, heightMm: roll.heightMm, gapMm: 3, upsideDown: p.upsideDown);
      if (!await _bt.write(job)) {
        throw PrinterException(
          i == 0
              ? '${p.name} stopped answering. Print again.'
              : '${p.name} stopped answering after $i of ${pages.length} labels.',
        );
      }
    }
    return pages.length;
  }
}

final thermalPrinterProvider = Provider<ThermalPrinter>(ThermalPrinter.new);
