// A mailbox with faults put in by operation. On the wire every operation is
// the same sealed POST to the relay (CONNECT §3.1), so the operation is
// known only here.
import 'dart:async';
import 'dart:typed_data';

import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/controller.dart' show hexOf;

class FaultMailbox extends Mailbox {
  FaultMailbox(super.route);

  /// A PUT fails as a lost answer (status 0) without being sent.
  bool putsDown = false;

  /// A DELETE fails as a lost answer without being sent.
  bool deletesDown = false;

  /// Holds the next GET until completed; [getStarted] completes when it
  /// starts waiting.
  Completer<void>? getGate;
  Completer<void>? getStarted;

  /// Every PUT that reached the directory, with its status.
  final puts = <({Uint8List id, Uint8List frame, int status})>[];

  /// Ids (hex) of every DELETE that reached the directory.
  final deleted = <String>[];

  @override
  Future<int> putStatus(Uint8List id, Uint8List frame) async {
    if (putsDown) throw MailboxException(0, 'PUT', cause: 'no connection');
    final status = await super.putStatus(id, frame);
    puts.add((id: Uint8List.fromList(id), frame: Uint8List.fromList(frame), status: status));
    return status;
  }

  /// GETs started, gated or not.
  int gets = 0;

  /// GETs that pass [getGate] before it holds one.
  int gateSkip = 0;

  /// A GET fails as a lost answer, checked once past [getGate].
  bool getsDown = false;

  /// Every GET waits this long first.
  Duration getDelay = Duration.zero;

  /// GETs out now, and the most out at once.
  int getsOut = 0;
  int maxGetsOut = 0;

  @override
  Future<Uint8List?> get(Uint8List id) async {
    getsOut++;
    if (getsOut > maxGetsOut) maxGetsOut = getsOut;
    try {
      return await _get(id);
    } finally {
      getsOut--;
    }
  }

  Future<Uint8List?> _get(Uint8List id) async {
    gets++;
    if (getDelay > Duration.zero) await Future<void>.delayed(getDelay);
    final gate = getGate;
    if (gate != null && gateSkip > 0) {
      gateSkip--;
    } else if (gate != null) {
      getStarted?.complete();
      getStarted = null;
      await gate.future;
    }
    if (getsDown) throw MailboxException(0, 'GET', cause: 'no connection');
    return super.get(id);
  }

  /// Outlives the controllers that use it (a killed app and the one that
  /// reopens): a controller's dispose does not close it.
  @override
  void close() {}

  @override
  Future<void> delete(Uint8List id) async {
    if (deletesDown) throw MailboxException(0, 'DELETE', cause: 'no connection');
    await super.delete(id);
    deleted.add(hexOf(id));
  }
}
