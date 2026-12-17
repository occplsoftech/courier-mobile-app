import '../../../core/format.dart';

/// What cash in hand may be spent on (server V206), in the order shown. Same codes and names as the web.
const expenseCategories = <(String code, String label)>[
  ('PETROL', 'Petrol / Fuel'),
  ('REFRESHMENTS', 'Tea & Refreshments'),
  ('STATIONERY', 'Stationery'),
  ('LOCAL_CONVEYANCE', 'Local Conveyance'),
  ('REPAIRS', 'Repairs & Maintenance'),
  ('UTILITIES', 'Electricity / Phone'),
  ('OTHER', 'Other'),
];

/// Everyday spends the server approves on saving.
const instantExpenses = {'PETROL', 'REFRESHMENTS'};

const handoverModes = <(String code, String label)>[('CASH', 'Cash'), ('BANK_DEPOSIT', 'Bank deposit'), ('UPI', 'UPI')];

String expenseLabel(String? code) => expenseCategories.where((c) => c.$1 == code).firstOrNull?.$2 ?? 'Other';

String modeLabel(String? code) => handoverModes.where((m) => m.$1 == code).firstOrNull?.$2 ?? (code ?? 'Cash');

/// Monday of the week holding [day], at midnight.
DateTime weekStart(DateTime day) {
  final d = DateTime(day.year, day.month, day.day);
  return d.subtract(Duration(days: d.weekday - DateTime.monday));
}

/// One user's cash figures from `GET /branch-wallet/user-performance` (web `UserPerformanceRow`).
class CashRow {
  const CashRow({
    required this.userId,
    required this.openingOutstanding,
    required this.cashCollected,
    required this.handedOver,
    required this.expenses,
    required this.closingOutstanding,
    required this.awaitingApproval,
  });

  final String? userId;
  final num openingOutstanding;
  final num cashCollected;
  final num handedOver;

  /// Approved expenses in the window; older servers leave it out.
  final num expenses;

  /// Cash in hand now: every collection since tracking began, less approved handovers and expenses.
  final num closingOutstanding;

  /// Sent, not decided yet: still in hand.
  final num awaitingApproval;

  /// What can still be handed over or spent: in hand less what already waits for approval.
  num get free => closingOutstanding - awaitingApproval > 0 ? closingOutstanding - awaitingApproval : 0;

  factory CashRow.fromJson(Map<String, dynamic> j) => CashRow(
    userId: jStr(j['userId']),
    openingOutstanding: jNum(j['openingOutstanding']) ?? 0,
    cashCollected: jNum(j['cashCollected']) ?? 0,
    handedOver: jNum(j['handedOver']) ?? 0,
    expenses: jNum(j['expenses']) ?? 0,
    closingOutstanding: jNum(j['closingOutstanding']) ?? 0,
    awaitingApproval: jNum(j['awaitingApproval']) ?? 0,
  );

  static const empty = CashRow(
    userId: null,
    openingOutstanding: 0,
    cashCollected: 0,
    handedOver: 0,
    expenses: 0,
    closingOutstanding: 0,
    awaitingApproval: 0,
  );
}

/// The report for the caller's branch: rows the server lets them see and what they may approve.
class PettyReport {
  const PettyReport({required this.rows, required this.canApproveHandover, required this.canApproveExpense});

  final List<CashRow> rows;

  /// Approves or rejects other users' handovers to the branch desk.
  final bool canApproveHandover;

  /// Approves or rejects expenses: company admin, finance or accounts (not a branch manager).
  final bool canApproveExpense;

  CashRow own(String userId) => rows.where((r) => r.userId == userId).firstOrNull ?? CashRow.empty;

  factory PettyReport.fromJson(Map<String, dynamic> j) => PettyReport(
    rows: jList(j['rows']).map(CashRow.fromJson).toList(),
    canApproveHandover: j['canApproveHandover'] == true,
    canApproveExpense: j['canApproveExpense'] == true,
  );
}

/// One line behind a report figure (`/user-performance/details`).
class DetailRow {
  const DetailRow({
    required this.day,
    required this.at,
    required this.reference,
    required this.type,
    required this.status,
    required this.amount,
  });

  final String day;
  final DateTime? at;
  final String reference;
  final String type;
  final String status;
  final num amount;

  factory DetailRow.fromJson(Map<String, dynamic> j) => DetailRow(
    day: jStr(j['day']) ?? '',
    at: jTime(j['at']),
    reference: jStr(j['reference']) ?? '',
    type: jStr(j['type']) ?? '',
    status: jStr(j['status']) ?? '',
    amount: jNum(j['amount']) ?? 0,
  );
}

enum CashShipmentStatus { collected, notPaid, cancelled }

/// A shipment whose cash the user took: paid at the booking counter, or collected on delivery.
class CashShipment {
  const CashShipment({
    required this.reference,
    required this.when,
    required this.atBooking,
    required this.type,
    required this.status,
    required this.amount,
    this.online = false,
  });

  final String reference;
  final DateTime when;
  final bool atBooking;

  /// The customer paid online (Razorpay QR): no cash reached the user, so it is in no cash total.
  final bool online;
  final String type;
  final CashShipmentStatus status;
  final num amount;

  String get label => atBooking
      ? switch (status) {
          CashShipmentStatus.collected => 'Paid at counter',
          CashShipmentStatus.cancelled => 'Booking cancelled',
          CashShipmentStatus.notPaid => 'Not paid yet',
        }
      : type == 'COD'
      ? 'COD collected'
      : type == 'TO_PAY'
      ? 'To-Pay collected'
      : 'Collected on delivery';
}

/// Same rule as the web's My Petty Cash: counter rows paid in cash, and deliveries that brought cash, newest first.
List<CashShipment> cashShipments(List<DetailRow> counter, List<DetailRow> deliveries) {
  DateTime when(DetailRow r) => r.at ?? DateTime.tryParse(r.day) ?? DateTime(2000);
  return [
    for (final r in counter.where((r) => r.type == 'CASH'))
      CashShipment(
        reference: r.reference,
        when: when(r),
        atBooking: true,
        type: 'CASH',
        status: r.status == 'PAID'
            ? CashShipmentStatus.collected
            : r.status == 'CANCELLED'
            ? CashShipmentStatus.cancelled
            : CashShipmentStatus.notPaid,
        amount: r.amount,
      ),
    for (final r in deliveries.where((r) => (r.status == 'DELIVERED' || r.status == 'PAID_ONLINE') && r.amount > 0))
      CashShipment(
        reference: r.reference,
        when: when(r),
        atBooking: false,
        type: r.type,
        status: CashShipmentStatus.collected,
        amount: r.amount,
        online: r.status == 'PAID_ONLINE',
      ),
  ]..sort((a, b) => b.when.compareTo(a.when));
}

/// A cash handover or an expense (`/branch-wallet/cash-handovers`).
class CashHandover {
  const CashHandover({
    required this.id,
    required this.userId,
    required this.userName,
    required this.amount,
    required this.mode,
    required this.reference,
    required this.remarks,
    required this.handoverDate,
    required this.proofImageUrl,
    required this.submittedAt,
    required this.status,
    required this.kind,
    required this.category,
    required this.categoryLabel,
    required this.decisionRemarks,
    required this.toUserId,
    required this.toUserName,
    required this.shipmentNumber,
  });

  final String id;
  final String userId;
  final String? userName;
  final num amount;
  final String? mode;
  final String? reference;
  final String? remarks;
  final DateTime? handoverDate;
  final String? proofImageUrl;
  final DateTime? submittedAt;

  /// PENDING, APPROVED, REJECTED or VOIDED.
  final String status;

  /// HANDOVER, EXPENSE or UPI_BOOKING. Older servers leave it out: a handover.
  final String kind;
  final String? category;
  final String? categoryLabel;
  final String? decisionRemarks;

  /// Handed to this colleague, who decides; null = the branch desk.
  final String? toUserId;
  final String? toUserName;
  final String? shipmentNumber;

  bool get isExpense => kind == 'EXPENSE';
  bool get isPending => status == 'PENDING';

  /// Approved on saving (petrol, tea).
  bool get isAuto => status == 'APPROVED' && isExpense && (decisionRemarks ?? '').startsWith('Auto-approved');

  String get categoryText => categoryLabel ?? expenseLabel(category);

  /// "Petrol / Fuel expense", "UPI · shipment BK-1", "QR/UPI booking ref".
  String get kindText {
    if (kind == 'UPI_BOOKING') return 'QR/UPI booking${reference == null ? '' : ' $reference'}';
    if (isExpense) return '$categoryText expense';
    return shipmentNumber == null ? modeLabel(mode) : '${modeLabel(mode)} · shipment $shipmentNumber';
  }

  DateTime get when => submittedAt ?? handoverDate ?? DateTime(2000);

  factory CashHandover.fromJson(Map<String, dynamic> j) => CashHandover(
    id: jStr(j['id']) ?? '',
    userId: jStr(j['userId']) ?? '',
    userName: jStr(j['userName']),
    amount: jNum(j['amount']) ?? 0,
    mode: jStr(j['mode']),
    reference: jStr(j['reference']),
    remarks: jStr(j['remarks']),
    handoverDate: jTime(j['handoverDate']),
    proofImageUrl: jStr(j['proofImageUrl']),
    submittedAt: jTime(j['submittedAt']),
    status: jStr(j['status']) ?? 'PENDING',
    kind: jStr(j['kind']) ?? 'HANDOVER',
    category: jStr(j['category']),
    categoryLabel: jStr(j['categoryLabel']),
    decisionRemarks: jStr(j['decisionRemarks']),
    toUserId: jStr(j['toUserId']),
    toUserName: jStr(j['toUserName']),
    shipmentNumber: jStr(j['shipmentNumber']),
  );
}

/// Someone of the branch cash can be handed to.
class Recipient {
  const Recipient(this.userId, this.name, {this.branchManager = false});

  final String userId;
  final String name;

  /// Manager of the branch: the usual person to hand cash to.
  final bool branchManager;

  factory Recipient.fromJson(Map<String, dynamic> j) =>
      Recipient(jStr(j['userId']) ?? '', jStr(j['name']) ?? '', branchManager: j['branchManager'] == true);
}

/// What is due on a shipment whose payment is pending.
class ShipmentDue {
  const ShipmentDue(this.shipmentNumber, this.amount);

  final String shipmentNumber;
  final num amount;

  factory ShipmentDue.fromJson(Map<String, dynamic> j) =>
      ShipmentDue(jStr(j['shipmentNumber']) ?? '', jNum(j['amount']) ?? 0);
}
