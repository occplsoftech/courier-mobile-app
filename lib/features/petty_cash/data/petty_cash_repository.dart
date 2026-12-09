import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/format.dart';
import '../../../core/network/api_client.dart';
import 'petty_cash_models.dart';

/// `/api/v1/branch-wallet/user-performance` and `/cash-handovers`, as the web's Petty Cash uses them. The server
/// scopes everything to the caller's own branch and, without team access, to the caller.
class PettyCashRepository {
  PettyCashRepository(this._api);

  final ApiClient _api;
  static const _report = '/api/v1/branch-wallet/user-performance';
  static const _handovers = '/api/v1/branch-wallet/cash-handovers';

  Map<String, dynamic> _window(DateTime from, DateTime to) => {'from': Fmt.apiDate(from), 'to': Fmt.apiDate(to)};

  Future<PettyReport> report(DateTime from, DateTime to) =>
      _api.get(_report, query: _window(from, to), parse: (d) => PettyReport.fromJson(jMap(d)));

  /// The lines behind one figure: `COUNTER` (counter payments) or `DELIVERIES`.
  Future<List<DetailRow>> details(DateTime from, DateTime to, String userId, String metric) => _api.get(
    '$_report/details',
    query: {..._window(from, to), 'userId': userId, 'metric': metric},
    parse: (d) => jList(d).map(DetailRow.fromJson).toList(),
  );

  /// The user's handovers and expenses dated in the window, and cash handed to them.
  Future<List<CashHandover>> handovers(DateTime from, DateTime to, String userId) => _api.get(
    _handovers,
    query: {..._window(from, to), 'userId': userId},
    parse: (d) => jList(d).map(CashHandover.fromJson).toList(),
  );

  /// Everything waiting for approval that the caller can see, whatever its date.
  Future<List<CashHandover>> pending() =>
      _api.get('$_handovers/pending', parse: (d) => jList(d).map(CashHandover.fromJson).toList());

  Future<List<Recipient>> recipients() =>
      _api.get('$_handovers/recipients', parse: (d) => jList(d).map(Recipient.fromJson).toList());

  /// What is due on [shipmentNumber]; an error message says why it cannot be settled here.
  Future<ShipmentDue> shipmentDue(String shipmentNumber) => _api.get(
    '$_handovers/shipment-due',
    query: {'shipmentNumber': shipmentNumber},
    parse: (d) => ShipmentDue.fromJson(jMap(d)),
  );

  Future<String> uploadProof(Uint8List bytes, String filename) => _api.post(
    '$_handovers/upload-proof',
    body: FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: filename, contentType: DioMediaType('image', 'jpeg')),
    }),
    parse: (d) => jStr(jMap(d)['url']) ?? '',
  );

  Future<CashHandover> submit(Map<String, dynamic> body) =>
      _api.post(_handovers, body: body, parse: (d) => CashHandover.fromJson(jMap(d)));

  Future<CashHandover> approve(String id) =>
      _api.post('$_handovers/$id/approve', body: {'reason': null}, parse: (d) => CashHandover.fromJson(jMap(d)));

  Future<CashHandover> reject(String id, String reason) =>
      _api.post('$_handovers/$id/reject', body: {'reason': reason}, parse: (d) => CashHandover.fromJson(jMap(d)));
}

final pettyCashRepositoryProvider = Provider((ref) => PettyCashRepository(ref.watch(apiClientProvider)));
