import 'dart:typed_data' show Uint8List;

import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show MailboxRoute;

/// A controller that counts [startPairing] instead of pairing. [phase] is
/// set by the test to stand for a paired wallet that declared nothing.
class CountingPairing extends ConnectController {
  CountingPairing()
      : super(
          route: MailboxRoute(relay: 'http://127.0.0.1:1', ohttpRelay: 'http://127.0.0.1:1/', keysHash: Uint8List(32)),
          store: MemorySessionStore(),
        );
  int starts = 0;
  @override
  Future<void> startPairing() async => starts++;
}
