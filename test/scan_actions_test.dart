import 'package:branch_ops/features/drs/data/my_work_repository.dart';
import 'package:branch_ops/features/scan/scan_actions.dart';
import 'package:flutter_test/flutter_test.dart';

const _mine = SelfDrsCheck(ok: false, mine: true, number: 'AWB1', shipmentId: 's1');
const _free = SelfDrsCheck(ok: true, number: 'AWB1', shipmentId: 's1');
const _other = SelfDrsCheck(ok: false, number: 'AWB1', reason: 'On another DRS.');

({List<ScanAction> actions, String? reason}) rider(String status, SelfDrsCheck? check, {bool onDuty = true}) =>
    decideScanActions(
      rider: true,
      onDuty: onDuty,
      status: status,
      atMyBranch: true,
      check: check,
      canInScan: false,
      canMakeDrs: false,
    );

({List<ScanAction> actions, String? reason}) office(
  String status, {
  bool atMyBranch = true,
  bool canInScan = true,
  bool canMakeDrs = true,
}) => decideScanActions(
  rider: false,
  onDuty: false,
  status: status,
  atMyBranch: atMyBranch,
  canInScan: canInScan,
  canMakeDrs: canMakeDrs,
);

void main() {
  group('delivery boy', () {
    test('on my DRS, out for delivery: deliver or not delivered', () {
      expect(rider('OUT_FOR_DELIVERY', _mine).actions, [ScanAction.deliver, ScanAction.notDelivered]);
    });
    test('free at my branch: take it on my DRS', () {
      expect(rider('IN_SCAN', _free).actions, [ScanAction.takeOnMyDrs]);
    });
    test('someone else\'s: open it, with the reason', () {
      final r = rider('OUT_FOR_DELIVERY', _other);
      expect(r.actions, [ScanAction.openShipment]);
      expect(r.reason, 'On another DRS.');
    });
    test('delivered: view the POD', () {
      expect(rider('DELIVERED', _other).actions, [ScanAction.viewPod]);
    });
    test('no check answer: open it only', () {
      expect(rider('IN_SCAN', null).actions, [ScanAction.openShipment]);
    });
    test('off duty: open it only, and why', () {
      for (final (status, check) in [('OUT_FOR_DELIVERY', _mine), ('IN_SCAN', _free)]) {
        final r = rider(status, check, onDuty: false);
        expect(r.actions, [ScanAction.openShipment]);
        expect(r.reason, 'Start duty to open your runs.');
      }
      expect(rider('DELIVERED', _other, onDuty: false).actions, [ScanAction.viewPod]);
    });
    test('mine but not out for delivery yet: open it only', () {
      expect(rider('IN_SCAN', _mine).actions, [ScanAction.openShipment]);
    });
  });

  group('office user', () {
    test('delivered: view POD and track', () {
      expect(office('DELIVERED').actions, [ScanAction.viewPod, ScanAction.track]);
    });
    test('arrived, not in-scanned: in-scan', () {
      expect(office('DISPATCHED').actions, [ScanAction.inScan, ScanAction.track]);
      expect(office('DISPATCHED', canInScan: false).actions, [ScanAction.track]);
    });
    test('at my branch, free: add to a DRS', () {
      expect(office('IN_SCAN').actions, [ScanAction.addToDrs, ScanAction.track]);
      expect(office('BOOKED').actions, [ScanAction.addToDrs, ScanAction.track]);
      expect(office('IN_SCAN', atMyBranch: false).actions, [ScanAction.track]);
      expect(office('IN_SCAN', canMakeDrs: false).actions, [ScanAction.track]);
    });
    test('anything else: track', () {
      expect(office('OUT_FOR_DELIVERY').actions, [ScanAction.track]);
    });
  });
}
