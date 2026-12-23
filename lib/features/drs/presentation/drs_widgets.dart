import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/format.dart';
import '../../masters/data/masters.dart';
import '../../thc/data/thc_repository.dart';
import '../data/drs_repository.dart';

/// "Collect ₹X (COD / To-Pay)" when the payment mode is collected at delivery, by [collectAmount].
/// [loading]: the freight is still being read.
String? collectLabel(
  String? paymentModeId, {
  required num? netAmount,
  required num? codAmount,
  required List<Option> modes,
  bool loading = false,
}) {
  final mode = modes.where((m) => m.id == paymentModeId).firstOrNull;
  if (mode == null) return null;
  final cod = mode.flags['cashOnDelivery'] == true || collectsForClient(mode, codAmount);
  if (!cod && mode.flags['collectAtDelivery'] != true) return null;
  final kind = cod ? 'COD' : 'To-Pay';
  final amount = collectAmount(mode, netAmount: netAmount, codAmount: codAmount);
  if (amount != null) return 'Collect ${Fmt.money(amount)} ($kind)';
  return loading ? 'Collect … ($kind)' : 'Collect at delivery ($kind): amount not available';
}

/// Who takes [run] out. Loads only the list that run needs.
({String name, String? phone}) watchDrsPartner(WidgetRef ref, DrsRun run) => run.partner(
  users: run.deliveryUserId == null ? const [] : ref.watch(staffUsersProvider).value ?? const [],
  branches: run.vendorBranchId == null ? const {} : ref.watch(branchNamesProvider).value ?? const {},
  coLoaders: run.coLoaderId == null ? const [] : ref.watch(coLoadersProvider).value ?? const [],
);

Future<bool> callNumber(String phone) => launchUrl(Uri(scheme: 'tel', path: phone));

/// Opens the address in Google Maps (or the browser when Maps is not installed).
Future<bool> openInMaps(String address) => launchUrl(
  Uri.https('www.google.com', '/maps/search/', {'api': '1', 'query': address}),
  mode: LaunchMode.externalApplication,
);
