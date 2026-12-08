import 'package:branch_ops/core/widgets/signature_pad.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the signature is kept when the pad has left the screen', (t) async {
    final c = SignaturePadController();
    addTearDown(c.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SignaturePad(controller: c)),
      ),
    );
    await t.drag(find.byType(SignaturePad), const Offset(80, 30));
    await t.pumpWidget(const MaterialApp(home: SizedBox()));
    expect(await t.runAsync(c.toPng), isNotNull);
  });
}
