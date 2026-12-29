/// A payment request made from "Pay addresses directly": not on any bill,
/// kept so it is still listed after the app restarts, with what the wallet
/// answered.
library;

import 'dart:convert';

import '../connect/controller.dart';
import '../connect/payee.dart';
import 'bill_book.dart' show bytesOfHex;
import '../ffi/zeconnect_ffi.dart';

/// One direct payment request as stored: what it asked the wallet to pay,
/// when it was sealed, the pairing it went out over, and the last state the
/// app tracked for it. Stored as JSON, version 1.
class DirectPay {
  DirectPay({
    required this.id,
    required this.at,
    required this.payments,
    this.session,
    this.code,
    this.state = RequestPhase.waiting,
    this.txid,
    this.reason = '',
  });

  /// The request id, 32 lower-case hex digits.
  final String id;

  /// When the request was sealed, in Unix seconds.
  final int at;

  final List<PaymentSpec> payments;

  /// The pairing ([ConnectController.sessionId]) it went out over.
  final String? session;

  /// The request code (CONNECT §6.2.1), when the session computed one.
  final String? code;

  final RequestPhase state;

  /// The transaction id, 64 lower-case hex digits, when the wallet gave one.
  final String? txid;

  /// The wallet's reason, as given.
  final String reason;

  /// This record with [r]'s state, txid and reason.
  DirectPay withState(TrackedRequest r) => DirectPay(
    id: id,
    at: at,
    payments: payments,
    session: session,
    code: code ?? r.code,
    state: r.state,
    txid: r.txid == null ? null : hexOf(r.txid!),
    reason: r.reason,
  );

  /// The request as the home screen lists it.
  TrackedRequest toTracked() => TrackedRequest(bytesOfHex(id), payments)
    ..state = state
    ..txid = txid == null ? null : bytesOfHex(txid!)
    ..reason = reason
    ..code = code
    ..sentAt = DateTime.fromMillisecondsSinceEpoch(at * 1000);

  String encode() => jsonEncode({
    'v': 1,
    'id': id,
    'at': at,
    'payments': [
      for (final p in payments)
        {'address': p.address, 'zat': p.amountZat, 'label': ?p.label},
    ],
    'session': ?session,
    'code': ?code,
    'state': state.name,
    'txid': ?txid,
    'reason': reason,
  });

  /// The record in [raw]; throws [FormatException] for anything else.
  static DirectPay decode(String raw) {
    final m = jsonDecode(raw);
    if (m is! Map || m['v'] != 1) {
      throw const FormatException('direct payment version');
    }
    final id = m['id'], at = m['at'], list = m['payments'], txid = m['txid'];
    if (id is! String || !_hex(id, 32)) {
      throw const FormatException('direct payment id');
    }
    if (at is! int || at < 0) throw const FormatException('direct payment time');
    if (list is! List || list.isEmpty) {
      throw const FormatException('direct payment payees');
    }
    if (txid != null && (txid is! String || !_hex(txid, 64))) {
      throw const FormatException('direct payment txid');
    }
    final state = RequestPhase.values
        .where((s) => s.name == m['state'])
        .firstOrNull;
    if (state == null) throw const FormatException('direct payment state');
    return DirectPay(
      id: id,
      at: at,
      payments: [
        for (final p in list)
          if (p is Map &&
              p['address'] is String &&
              p['zat'] is int &&
              (p['zat'] as int) > 0 &&
              (p['label'] == null || p['label'] is String))
            reviewedPayment(
              p['address'] as String,
              p['zat'] as int,
              p['label'] as String?,
            )
          else
            throw const FormatException('direct payment payee'),
      ],
      session: _optString(m['session']),
      code: _optString(m['code']),
      state: state,
      txid: txid as String?,
      reason: m['reason'] is String ? m['reason'] as String : '',
    );
  }
}

String? _optString(Object? v) {
  if (v == null) return null;
  if (v is! String) throw const FormatException('direct payment field');
  return v;
}

bool _hex(String s, int length) =>
    s.length == length && RegExp(r'^[0-9a-f]+$').hasMatch(s);
