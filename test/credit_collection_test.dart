import 'package:flutter_test/flutter_test.dart';
import 'package:branch_ops/features/drs/data/drs_repository.dart';
import 'package:branch_ops/features/drs/presentation/drs_widgets.dart';
import 'package:branch_ops/features/masters/data/masters.dart';

void main() {
  const credit = Option(id: 'tbb', code: 'TBB', name: 'To Be Billed', flags: {'requiresCreditAccount': true});

  test('a credit shipment collects only its collection amount, never its freight', () {
    expect(collectAmount(credit, netAmount: 420, codAmount: 3500), 3500);
    expect(collectAmount(credit, netAmount: 420, codAmount: null), isNull);
    expect(
      collectLabel('tbb', netAmount: null, codAmount: 3500, modes: const [credit]),
      allOf(contains('Collect'), contains('3,500')),
    );
    expect(collectLabel('tbb', netAmount: 420, codAmount: null, modes: const [credit]), isNull);
  });
}
