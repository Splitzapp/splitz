// On a simulator or emulator, no mailbox: the screen helpers the device
// lanes share act on a field only while it can be hit, and tap a button
// only while it is enabled. The screen here
// opens with its last field and button at the bottom edge, 50 px short of
// the end of the list, and grows a bottom inset over 300 ms once the list
// first stops scrolling, as a device keyboard's insets arrive after the
// scroll that follows a focus. The helper's scroll moves the list those
// 50 px; the rising inset then hides what it scrolled to.
//
//   flutter test integration_test/show_on_screen_test.dart -d <device>
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'pair_settle_test.dart' show enterShown, showOnScreen, tapShown, tapWhenEnabled;

class _Rising extends StatefulWidget {
  const _Rising({this.rises = true});
  final bool rises;
  @override
  State<_Rising> createState() => _RisingState();
}

class _RisingState extends State<_Rising> with SingleTickerProviderStateMixin {
  late final rise = AnimationController(vsync: this, duration: const Duration(milliseconds: 300));
  final last = TextEditingController();
  var tapped = 0;
  double? first;

  @override
  void dispose() {
    rise.dispose();
    last.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    return MaterialApp(
      home: AnimatedBuilder(
        animation: rise,
        builder: (context, _) => Padding(
          padding: EdgeInsets.only(bottom: rise.value * height * 0.6),
          child: Scaffold(
            // The device keyboard does not move this screen; only [rise] does.
            resizeToAvoidBottomInset: false,
            body: NotificationListener<ScrollEndNotification>(
              onNotification: (_) {
                if (widget.rises && rise.isDismissed) rise.forward();
                return false;
              },
              child: LayoutBuilder(builder: (context, box) {
                final view = first ??= box.maxHeight;
                return ListView(padding: EdgeInsets.zero, children: [
                  SizedBox(height: view - 150),
                  SizedBox(height: 50, child: TextField(key: const Key('last'), controller: last)),
                  SizedBox(
                    height: 50,
                    child: TextButton(key: const Key('below'), onPressed: () => tapped++, child: const Text('below')),
                  ),
                  const SizedBox(height: 100),
                ]);
              }),
            ),
          ),
        ),
      ),
    );
  }
}

/// The message [act] fails with, or null when it does not fail.
Future<String?> refusal(Future<void> Function() act) async {
  try {
    await act();
  } on TestFailure catch (e) {
    return e.message;
  }
  return null;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a field pushed off screen after its scroll is scrolled to again and typed into', (t) async {
    await t.pumpWidget(const _Rising());
    await enterShown(t, find.byKey(const Key('last')), 'typed');
    final s = t.state<_RisingState>(find.byType(_Rising));
    expect(s.rise.isCompleted, isTrue);
    expect(s.last.text, 'typed');
  });

  testWidgets('a button pushed off screen after its scroll is scrolled to again and tapped', (t) async {
    await t.pumpWidget(const _Rising());
    await tapShown(t, find.byKey(const Key('below')));
    await t.pump();
    final s = t.state<_RisingState>(find.byType(_Rising));
    expect(s.rise.isCompleted, isTrue);
    expect(s.tapped, 1);
  });

  testWidgets('with nothing rising, a field below the screen is scrolled to and typed into', (t) async {
    await t.pumpWidget(const _Rising(rises: false));
    await enterShown(t, find.byKey(const Key('last')), 'typed');
    final s = t.state<_RisingState>(find.byType(_Rising));
    expect(s.rise.isDismissed, isTrue);
    expect(s.last.text, 'typed');
  });

  testWidgets('a button covered for good is refused, not tapped', (t) async {
    var tapped = 0;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(children: [
          ListView(children: [
            TextButton(key: const Key('covered'), onPressed: () => tapped++, child: const Text('covered')),
          ]),
          const Positioned.fill(child: ColoredBox(color: Colors.black)),
        ]),
      ),
    ));
    expect(await refusal(() => showOnScreen(t, find.byKey(const Key('covered')))), contains('stayed off screen'));
    expect(tapped, 0);
  });

  testWidgets('a disabled button is refused, not tapped', (t) async {
    await t.pumpWidget(const MaterialApp(
      home: Scaffold(body: FilledButton(key: Key('off'), onPressed: null, child: Text('off'))),
    ));
    expect(await refusal(() => tapShown(t, find.byKey(const Key('off')))), contains('is disabled'));
  });

  testWidgets('a button enabled two seconds late is waited for and tapped', (t) async {
    var tapped = 0;
    final on = ValueNotifier(false);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ValueListenableBuilder<bool>(
          valueListenable: on,
          builder: (context, enabled, _) => FilledButton(
            key: const Key('late'),
            onPressed: enabled ? () => tapped++ : null,
            child: const Text('late'),
          ),
        ),
      ),
    ));
    Future<void>.delayed(const Duration(seconds: 2), () => on.value = true);
    await tapWhenEnabled(t, find.byKey(const Key('late')), seconds: 10);
    await t.pump();
    expect(tapped, 1);
  });

  testWidgets('a button never enabled is refused once the wait is over', (t) async {
    await t.pumpWidget(const MaterialApp(
      home: Scaffold(body: FilledButton(key: Key('never'), onPressed: null, child: Text('never'))),
    ));
    expect(await refusal(() => tapWhenEnabled(t, find.byKey(const Key('never')), seconds: 1)), contains('is disabled'));
  });
}
