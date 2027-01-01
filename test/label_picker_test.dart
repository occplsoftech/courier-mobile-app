import 'package:branch_ops/features/documents/document_page.dart';
import 'package:branch_ops/features/documents/label_picker.dart';
import 'package:branch_ops/core/i18n/material.dart';
import 'package:branch_ops/core/theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<List<List<int>?>> open(WidgetTester t, {int packages = 20, List<int>? chosen}) async {
    final got = <List<int>?>[];
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (c) => TextButton(
              onPressed: () async => got.add(await showLabelPicker(c, packages: packages, chosen: chosen)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    return got;
  }

  test('ranges read like a person writes them', () {
    expect(labelRanges([18, 19, 20]), '18-20');
    expect(labelRanges([3, 7, 18, 19, 20]), '3, 7, 18-20');
    expect(labelRanges([5]), '5');
  });

  testWidgets('tapped numbers come back in order', (t) async {
    final got = await open(t);
    for (final n in ['12', '3', '7', '7']) {
      await t.tap(find.text(n));
      await t.pump();
    }
    await t.tap(find.text('Show 2 labels'));
    await t.pumpAndSettle();
    expect(got, [
      [3, 12],
    ]);
  });

  testWidgets('From-To adds a range, kept within the shipment', (t) async {
    final got = await open(t);
    await t.enterText(find.widgetWithText(TextField, 'From'), '18');
    await t.enterText(find.widgetWithText(TextField, 'To'), '25');
    await t.tap(find.text('Add'));
    await t.pump();
    await t.tap(find.text('Show 3 labels'));
    await t.pumpAndSettle();
    expect(got.single, [18, 19, 20]);
  });

  testWidgets('many packages on a small phone: buttons stay in view', (t) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final got = await open(t, packages: 300);
    await t.tap(find.text('All 300').hitTestable());
    await t.pumpAndSettle();
    expect(got.single!.length, 300);
  });

  testWidgets('label page remakes the PDF with the chosen labels, and all of them again', (t) async {
    final asked = <List<int>?>[];
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: DocumentPage(
          title: 'Labels',
          fileName: 'l.pdf',
          labels: LabelSize.a4,
          packages: 20,
          build: (only) async {
            asked.add(only);
            await Future<void>.delayed(const Duration(milliseconds: 10));
            throw PlatformException(code: 'no preview in tests');
          },
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('All 20 labels'), findsOneWidget);
    await t.tap(find.text('Choose labels'));
    await t.pumpAndSettle();
    await t.tap(find.text('5'));
    await t.pump();
    await t.tap(find.text('Show 1 label'));
    await t.pumpAndSettle();
    expect(find.text('Labels 5 of 20'), findsOneWidget);
    await t.tap(find.text('Choose labels'));
    await t.pumpAndSettle();
    await t.tap(find.text('All 20'));
    await t.pumpAndSettle();
    expect(asked, [
      null,
      [5],
      null,
    ]);
  });
}
