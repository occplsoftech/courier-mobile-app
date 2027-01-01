import '../../quick_scan/data/package_tally.dart';
import '../../shipments/data/shipment_models.dart';

/// Receipt of a "Pickup to my hub" sheet: every package label is scanned, nothing is ticked. A parcel is received only
/// when all its packages are in; one with none scanned is reported missing (the server also reports the part-scanned).
class PickupReceipt {
  PickupReceipt(Iterable<ShipmentSummary> onTheWay)
    : tallies = {
        for (final s in onTheWay)
          s.trackingNumber: PackageTally(
            trackingNumber: s.trackingNumber,
            shipmentNumber: s.shipmentNumber,
            quantity: s.packages ?? 1,
          ),
      };

  /// By tracking number, in the sheet's order.
  final Map<String, PackageTally> tallies;

  /// Counts a scanned or typed label against the parcel it belongs to.
  ({ScanAck ack, PackageTally? tally}) scan(String raw) {
    for (final t in tallies.values) {
      final ack = t.scan(raw);
      if (ack != ScanAck.wrongShipment) return (ack: ack, tally: t);
    }
    return (ack: ScanAck.wrongShipment, tally: null);
  }

  /// Parcels with at least one package scanned: sent as received, the server checks each is complete.
  List<String> get received => [
    for (final t in tallies.values)
      if (t.scanned.isNotEmpty) t.trackingNumber,
  ];

  /// Parcels not scanned at all.
  List<String> get missing => [
    for (final t in tallies.values)
      if (t.scanned.isEmpty) t.trackingNumber,
  ];

  /// Every scanned label, `<AWB>-NNN`.
  List<String> get scannedPackages => [
    for (final t in tallies.values) ...(t.scanned.toList()..sort()).map(t.packageId),
  ];

  int get complete => tallies.values.where((t) => t.complete).length;
  int get scannedCount => tallies.values.fold(0, (n, t) => n + t.scanned.length);
  int get totalPackages => tallies.values.fold(0, (n, t) => n + t.quantity);
}
