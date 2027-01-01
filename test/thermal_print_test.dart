import 'dart:convert';

import 'package:branch_ops/core/storage/secure_store.dart';
import 'package:branch_ops/features/documents/pdf_documents.dart' show LabelSize;
import 'package:branch_ops/features/printer/thermal_print_sheet.dart';
import 'package:branch_ops/features/printer/thermal_printer.dart';
import 'package:branch_ops/features/printer/tspl.dart';
import 'package:branch_ops/core/i18n/material.dart';
import 'package:branch_ops/core/theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class FakeBt implements BtPort {
  FakeBt({this.on = true, this.devices = const [], this.connects = true, this.allowed = true});
  bool on;
  bool allowed;
  final opened = <String>[];
  List<BtDevice> devices;
  bool connects;
  String? connected;
  final written = <int>[];
  int writes = 0;

  /// Writes that succeed before the printer stops answering.
  int? stopsAfter;

  @override
  Future<bool> permission() async => allowed;
  @override
  Future<bool> enabled() async => on;
  @override
  Future<List<BtDevice>> paired() async => devices;
  @override
  Future<bool> connect(String mac) async {
    connected = mac;
    return connects;
  }

  @override
  Future<bool> write(List<int> bytes) async {
    if (writes == stopsAfter) return false;
    writes++;
    written.addAll(bytes);
    return true;
  }

  @override
  Future<void> openBluetoothSettings() async => opened.add('bluetooth');
  @override
  Future<void> openAppSettings() async => opened.add('app');
}

const printer = (name: '4B-2043PB-E305', mac: 'DC:0D:30:1F:E3:05');
const phone = (name: 'Ravi Buds', mac: '11:22:33:44:55:66');

Future<void> pump(WidgetTester t, FakeBt bt, MemoryStore store, {LabelSize size = LabelSize.thermal72x60}) async {
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        btPortProvider.overrideWithValue(bt),
        secureStoreProvider.overrideWithValue(store),
        pdfToMonoProvider.overrideWithValue(
          (pdf, dpi) async => [
            for (var i = 0; i < 3; i++) MonoBitmap(1, 1, Uint8List.fromList([0xFF])),
          ],
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (c) => TextButton(
              onPressed: () => showThermalPrintSheet(c, Uint8List.fromList([1]), size),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('picks the label printer first, prints every label, remembers it', (t) async {
    final bt = FakeBt(devices: [phone, printer]);
    final store = MemoryStore();
    await pump(t, bt, store);

    expect(find.text('4B-2043PB-E305'), findsOneWidget);
    await t.tap(find.text('Print labels'));
    await t.pumpAndSettle();

    expect(bt.connected, printer.mac);
    final job = latin1.decode(bt.written);
    expect(job, startsWith('SIZE 72 mm,60 mm\r\nGAP 3 mm,0 mm\r\nDENSITY 10\r\nDIRECTION 0'));
    expect('PRINT 1,1'.allMatches(job).length, 3);
    expect(find.text('3 labels sent to 4B-2043PB-E305'), findsOneWidget);
    expect(store.values['v:thermal_printer'], contains(printer.mac));
  });

  testWidgets('waits for each sticker to feed before sending the next, and says which is going', (t) async {
    final bt = FakeBt(devices: [printer]);
    await pump(t, bt, MemoryStore());
    await t.tap(find.text('Print labels'));
    await t.pump();
    await t.pump();
    expect(bt.writes, 1);
    expect(find.text('Sending 1 of 3'), findsOneWidget);
    await t.pump(ThermalPrinter.feedTime(60) - const Duration(milliseconds: 10));
    expect(bt.writes, 1);
    await t.pump(const Duration(milliseconds: 20));
    expect(bt.writes, 2);
    await t.pumpAndSettle();
    expect(bt.writes, 3);
  });

  testWidgets('DC MP30 is known as a label printer: first in the list and chosen', (t) async {
    const mp30 = (name: 'MP30-0037', mac: 'DC:0D:30:00:00:37');
    final bt = FakeBt(devices: [phone, mp30]);
    await pump(t, bt, MemoryStore(), size: LabelSize.thermal75x75);
    await t.tap(find.text('Print labels'));
    await t.pumpAndSettle();
    expect(bt.connected, mp30.mac);
  });

  testWidgets('75x75 stickers: 75 mm high, within the 72 mm print head', (t) async {
    final bt = FakeBt(devices: [printer]);
    await pump(t, bt, MemoryStore(), size: LabelSize.thermal75x75);
    expect(find.text('75 × 75 mm label roll'), findsOneWidget);
    await t.tap(find.text('Print labels'));
    await t.pumpAndSettle();
    expect(latin1.decode(bt.written), startsWith('SIZE 72 mm,75 mm\r\n'));
  });

  testWidgets('72x50 stickers: the printer is told 50 mm', (t) async {
    final bt = FakeBt(devices: [printer]);
    await pump(t, bt, MemoryStore(), size: LabelSize.thermal72x50);
    expect(find.text('72 × 50 mm label roll'), findsOneWidget);
    await t.tap(find.text('Print labels'));
    await t.pumpAndSettle();
    expect(latin1.decode(bt.written), startsWith('SIZE 72 mm,50 mm\r\n'));
  });

  testWidgets('remembered printer and upside-down are used next time', (t) async {
    final bt = FakeBt(devices: [printer, phone]);
    final store = MemoryStore()..values['v:thermal_printer'] = '${phone.mac}\n1\n${phone.name}';
    await pump(t, bt, store);
    await t.tap(find.text('Print labels'));
    await t.pumpAndSettle();
    expect(bt.connected, phone.mac);
    expect(latin1.decode(bt.written), contains('DIRECTION 1'));
  });

  testWidgets('Bluetooth off: says so, prints nothing', (t) async {
    final bt = FakeBt(on: false, devices: [printer]);
    await pump(t, bt, MemoryStore());
    expect(find.text('Turn on Bluetooth to print labels.'), findsOneWidget);
    expect(bt.written, isEmpty);
  });

  testWidgets('no paired devices: tells how to pair', (t) async {
    await pump(t, FakeBt(), MemoryStore());
    expect(find.textContaining('PIN 0000'), findsOneWidget);
    expect(find.text('Print labels'), findsNothing);
  });

  testWidgets('many paired devices on a small phone: printer first and chosen, buttons in view, list scrolls', (
    t,
  ) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final others = [for (var i = 0; i < 12; i++) (name: 'Earbuds $i', mac: '00:00:00:00:00:${10 + i}')];
    final bt = FakeBt(devices: [...others, printer]);
    await pump(t, bt, MemoryStore());
    expect(find.text('Select Printer'), findsOneWidget);
    expect(find.text('4B-2043PB-E305').hitTestable(), findsOneWidget);
    expect(find.text('Print labels').hitTestable(), findsOneWidget);
    await t.scrollUntilVisible(
      find.text('Earbuds 11'),
      80,
      scrollable: find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)),
    );
    await t.tap(find.text('Print labels'));
    await t.pumpAndSettle();
    expect(bt.connected, printer.mac);
  });

  testWidgets('printer stops half way: says how many labels were sent', (t) async {
    final bt = FakeBt(devices: [printer])..stopsAfter = 2;
    await pump(t, bt, MemoryStore());
    await t.tap(find.text('Print labels'));
    await t.pumpAndSettle();
    expect(find.text('4B-2043PB-E305 stopped answering after 2 of 3 labels.'), findsOneWidget);
  });

  test('bytes reach the Android plugin as a plain list, the only form it accepts', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('groons.web.app/print');
    Object? got;
    messenger.setMockMethodCallHandler(channel, (call) async {
      got = call.arguments;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(await PluginBtPort().write(Uint8List.fromList([1, 200, 0])), isTrue);
    expect(got, [1, 200, 0]);
    expect(got, isNot(isA<Uint8List>()));
  });

  void leaveAndReturn(WidgetTester t) {
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
  }

  testWidgets('Pair printer opens Bluetooth settings; the new printer is listed on return', (t) async {
    final bt = FakeBt();
    await pump(t, bt, MemoryStore());
    await t.tap(find.text('Pair printer'));
    expect(bt.opened, ['bluetooth']);
    bt.devices = [printer];
    leaveAndReturn(t);
    await t.pumpAndSettle();
    expect(find.text('4B-2043PB-E305'), findsOneWidget);
    expect(find.text('Print labels'), findsOneWidget);
  });

  testWidgets('permission refused: opens app settings, then lists printers', (t) async {
    final bt = FakeBt(allowed: false, devices: [printer]);
    await pump(t, bt, MemoryStore());
    expect(find.textContaining('Allow Nearby devices'), findsOneWidget);
    await t.tap(find.text('Open app settings'));
    expect(bt.opened, ['app']);
    bt.allowed = true;
    leaveAndReturn(t);
    await t.pumpAndSettle();
    expect(find.text('4B-2043PB-E305'), findsOneWidget);
    expect(find.text('Pair printer'), findsOneWidget);
  });

  testWidgets('printer does not connect: error shown, sheet stays open', (t) async {
    final bt = FakeBt(devices: [printer], connects: false);
    await pump(t, bt, MemoryStore());
    await t.tap(find.text('Print labels'));
    await t.pumpAndSettle();
    expect(find.textContaining('Could not connect to 4B-2043PB-E305'), findsOneWidget);
    expect(find.text('Print labels'), findsOneWidget);
    expect(bt.written, isEmpty);
  });
}
