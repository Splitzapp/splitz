/// Client for the mailbox directory over Oblivious HTTP (docs/CONNECT.md
/// §3, §3.1; gateway answers in mailbox/src/lib.rs `handle_http`).
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../ffi/zeconnect_ffi.dart';
import '../retry.dart';

/// Every frame on the wire is exactly this many bytes (§3).
const int frameLen = 4096;

/// The gateway's well-known path on the directory (§3.1, RFC 9540 §5).
const String gatewayPath = '/.well-known/ohttp-gateway';

class MailboxException implements Exception {
  MailboxException(this.status, this.what, {required this.cause});

  /// HTTP status of the mailbox answer, or 0 when no mailbox answer arrived
  /// (no connection, or an answer that did not open: §3.1 treats it as a
  /// lost answer).
  final int status;
  final String what;

  /// Why no usable answer arrived, in words that carry no id, frame or
  /// address: `no answer in 15 s`, `no connection`, `directory answered N`,
  /// `answer did not open (relay N)`, `mailbox answered N`, `keys do not
  /// match the offer`, or `frame of N bytes`.
  final String cause;

  /// A PUT refused because other bytes hold its id (CONNECT §3): the frame
  /// can never be stored, however often it is sent.
  bool get idTaken => status == 409;

  @override
  String toString() => 'mailbox $what failed ($status): $cause';
}

/// Mailbox operations for one route. The gateway's key configuration is
/// fetched once, with GET on the route's `ohttpRelay`, and used only when
/// its hash is the route's `keysHash`; each operation is then POSTed,
/// sealed, to the route's `ohttpRelay` as `message/ohttp-req`.
class Mailbox {
  /// [client], when given, is borrowed: [close] leaves it open for its
  /// owner, who may share it (the app's one route serves every mailbox and
  /// the price reads).
  Mailbox(this.route, {http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  final MailboxRoute route;
  final http.Client _client;
  final bool _ownsClient;
  Uint8List? _keys;
  Future<Uint8List>? _fetchingKeys;

  /// Calls made in all when the connection fails before an answer.
  static const int attempts = connectAttempts;

  /// [callRetrying]: repeating is safe for every operation (CONNECT §3). A
  /// PUT that landed answers 409, GET and DELETE change nothing, and ids are
  /// never reused.
  Future<http.Response> _send(String what, Future<http.Response> Function() call) async {
    try {
      return await callRetrying(call);
    } on TimeoutException {
      throw MailboxException(0, what, cause: 'no answer in 15 s');
    } on Exception {
      throw MailboxException(0, what, cause: 'no connection');
    }
  }

  /// The gateway's keys, fetched once: operations that start together share
  /// one GET, and one that failed is tried again by the next operation.
  Future<Uint8List> _gatewayKeys(String what) async =>
      _keys ?? await (_fetchingKeys ??= _fetchKeys(what).whenComplete(() => _fetchingKeys = null));

  Future<Uint8List> _fetchKeys(String what) async {
    final r = await _send(
        '$what keys',
        () => sendCapped(
            _client,
            http.Request('GET', Uri.parse(route.ohttpRelay))
              ..headers['Accept'] = 'application/ohttp-keys',
            maxKeysLen));
    // Only the configuration the offer pins is used, whatever the status.
    final keys = r.bodyBytes;
    if (!_equal(ohttpKeysHash(OhttpBytes(bytes: keys)).bytes, route.keysHash)) {
      // Not the configuration the offer names: never used (§3.1).
      throw MailboxException(0, '$what keys',
          cause: r.statusCode == 200
              ? 'keys do not match the offer'
              : 'relay answered ${r.statusCode}');
    }
    return _keys = keys;
  }

  Future<MailboxAnswer> _call(MailboxOp op, Uint8List id, Uint8List frame, String what) async {
    if (id.length != 16) {
      throw ArgumentError.value(id.length, 'id', 'mailbox id must be 16 bytes');
    }
    final keys = await _gatewayKeys(what);
    final req = OhttpRequest.create(
        MailboxCall(keys: keys, keysHash: route.keysHash, op: op, id: id, frame: frame));
    final body = req.body().bytes;
    final r = await _send(
        what,
        () => sendCapped(
            _client,
            http.Request('POST', Uri.parse(route.ohttpRelay))
              ..headers['Content-Type'] = 'message/ohttp-req'
              ..bodyBytes = body,
            encapsulatedAnswerLen));
    // Whatever the relay's status, only an answer that opens under this
    // request's key is a mailbox answer (§3.1); anything else is lost.
    try {
      return req.open(OhttpBytes(bytes: r.bodyBytes));
    } on ConnectErrorException {
      throw MailboxException(0, what, cause: 'answer did not open (relay ${r.statusCode})');
    }
  }

  /// Stores [frame] at [id]. A 409 means the id already holds a frame
  /// (CONNECT §3): it is read back, and the PUT is reported as stored when
  /// the id holds these bytes (an earlier attempt landed) or none (already
  /// read and deleted). Other bytes there are another sender's, and refused.
  Future<void> put(Uint8List id, Uint8List frame) async {
    final status = await putStatus(id, frame);
    if (status == 201) return;
    if (status == 409) {
      final held = await get(id);
      if (held == null || sameBytes(held, frame)) return;
      throw MailboxException(409, 'PUT', cause: 'another frame holds this id');
    }
    throw MailboxException(status, 'PUT', cause: 'mailbox answered $status');
  }

  /// The directory's status for a PUT of [frame] at [id] (CONNECT §3).
  Future<int> putStatus(Uint8List id, Uint8List frame) async {
    if (frame.length != frameLen) {
      throw ArgumentError.value(frame.length, 'frame', 'must be $frameLen bytes');
    }
    return (await _call(MailboxOp.put, id, frame, 'PUT')).status;
  }

  /// Fetches the frame at [id], which stays in the directory until
  /// [delete]; null when there is none (CONNECT §3).
  Future<Uint8List?> get(Uint8List id) async {
    final a = await _call(MailboxOp.get_, id, Uint8List(0), 'GET');
    if (a.status == 404) return null;
    if (a.status != 200) {
      throw MailboxException(a.status, 'GET', cause: 'mailbox answered ${a.status}');
    }
    if (a.body.length != frameLen) {
      throw MailboxException(200, 'GET length', cause: 'frame of ${a.body.length} bytes');
    }
    return a.body;
  }

  /// Removes the frame at [id] once it is stored on this device. The
  /// directory answers 204 whether or not the id held a frame (CONNECT §3).
  Future<void> delete(Uint8List id) async {
    final a = await _call(MailboxOp.delete, id, Uint8List(0), 'DELETE');
    if (a.status == 204 || a.status == 404) return;
    throw MailboxException(a.status, 'DELETE', cause: 'mailbox answered ${a.status}');
  }

  /// Closes the client this mailbox created; a borrowed one stays open.
  void close() {
    if (_ownsClient) _client.close();
  }
}

bool _equal(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

/// Whether [a] and [b] hold the same bytes.
bool sameBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) {
    d |= a[i] ^ b[i];
  }
  return d == 0;
}

/// Largest gateway key configuration read (`MAX_KEYS_LEN`,
/// zeconnect core/src/ohttp.rs) and the one length of an encapsulated
/// answer (CONNECT §3.1: 32 + 4160 + 16).
const maxKeysLen = 8192;
const encapsulatedAnswerLen = 4208;

/// Sends [request] and reads at most [cap] bytes of the answer. A longer
/// body is cut off and read as empty, which neither a pinned key hash nor
/// an encapsulated answer matches.
Future<http.Response> sendCapped(http.Client client, http.BaseRequest request, int cap) async {
  final s = await client.send(request);
  final b = BytesBuilder(copy: false);
  var over = false;
  await for (final chunk in s.stream) {
    if (b.length + chunk.length > cap) {
      over = true;
      break;
    }
    b.add(chunk);
  }
  return http.Response.bytes(over ? const <int>[] : b.takeBytes(), s.statusCode,
      request: s.request, headers: s.headers);
}
