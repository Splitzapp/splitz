// The app reads the mailbox as it comes back to the front (main.dart
// watchLifecycle), and not while it stays hidden or inactive.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/main.dart' show start, watchLifecycle;
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_host/splitz_host.dart';

import 'counting_pairing.dart';

class _PollCounting extends CountingPairing {
  int polls = 0;
  @override
  Future<void> poll() async => polls++;
}

class _Starting extends CountingPairing {
  final did = <String>[];
  @override
  Future<void> restore() async => did.add('restore');
  @override
  Future<void> takeLaunchReturn() async => did.add('launch return');
  @override
  Future<void> open() async => did.add('open');
}

void main() {
  testWidgets('start reads the saved pairing, then the return that started the app, then opens',
      (t) async {
    final c = _Starting();
    final book = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore());
    await t.runAsync(() => start(c, book));
    expect(c.did, ['restore', 'launch return', 'open']);
    book.dispose();
    c.dispose();
  });

  testWidgets('resumed polls once; hidden, inactive and paused do not', (t) async {
    final c = _PollCounting();
    final book = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore());
    final b = t.binding;
    b.handleAppLifecycleStateChanged(AppLifecycleState.resumed); // in front, as at launch
    final l = watchLifecycle(c, book);
    b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    b.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(c.polls, 0, reason: 'going to the back reads nothing');
    b.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    b.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(c.polls, 0);
    b.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(c.polls, 1);
    l.dispose();
  });
}
