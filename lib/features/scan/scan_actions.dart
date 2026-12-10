import '../drs/data/my_work_repository.dart';
import '../duty/application/duty_controller.dart';

/// What the person may do with a scanned shipment.
enum ScanAction {
  deliver('Deliver'),
  notDelivered('Not delivered'),
  takeOnMyDrs('Take on my DRS'),
  addToDrs('Add to a DRS'),
  inScan('In-scan'),
  viewPod('View POD'),
  track('Track'),
  openShipment('Open shipment');

  const ScanAction(this.label);

  final String label;

  /// Only looks: nothing to do with the shipment.
  bool get looksOnly => this == track || this == openShipment;
}

/// Picks the actions for a scanned shipment from who is scanning and how it stands.
///
/// [rider] is a delivery boy / Delivery Operator; [check] is his `GET /me/drs/check`
/// answer (null when it could not be had); off duty he only looks, as his runs and POD need duty.
/// The server still guards every action.
({List<ScanAction> actions, String? reason}) decideScanActions({
  required bool rider,
  required bool onDuty,
  required String status,
  required bool atMyBranch,
  SelfDrsCheck? check,
  required bool canInScan,
  required bool canMakeDrs,
}) {
  if (rider) {
    if (status == 'DELIVERED') return (actions: const [ScanAction.viewPod], reason: null);
    if (!onDuty) return (actions: const [ScanAction.openShipment], reason: dutyRequiredMessage);
    if (check != null && check.mine && status == 'OUT_FOR_DELIVERY') {
      return (actions: const [ScanAction.deliver, ScanAction.notDelivered], reason: null);
    }
    if (check != null && check.ok) return (actions: const [ScanAction.takeOnMyDrs], reason: null);
    return (actions: const [ScanAction.openShipment], reason: check?.reason);
  }
  if (status == 'DELIVERED') return (actions: const [ScanAction.viewPod, ScanAction.track], reason: null);
  if (status == 'DISPATCHED' && canInScan) return (actions: const [ScanAction.inScan, ScanAction.track], reason: null);
  if ((status == 'IN_SCAN' || status == 'BOOKED') && atMyBranch && canMakeDrs) {
    return (actions: const [ScanAction.addToDrs, ScanAction.track], reason: null);
  }
  return (actions: const [ScanAction.track], reason: null);
}
