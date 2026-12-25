// Same-device pairing (zeconnect CONNECT §2.1): the shipped registry, the
// Universal Link, the platform call and the "Open in <wallet>" buttons.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';
import 'package:splitz_app/ui/home.dart';

const offer = 'zeconnect1:AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
const cert = '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';
const confirmed = WalletEntry(
  name: 'Linked',
  androidPackage: 'org.example.linked',
  iosLinkPrefix: 'https://wallet.example/zeconnect/pair',
  iosLinkConfirmed: true,
  androidCertSha256: [cert],
  takesTurns: true,
);

/// Answers the handoff channel with [answer] and records each call.
List<MethodCall> answering(Object? Function(MethodCall) answer) {
  final calls = <MethodCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel(WalletHandoff.channelName),
          (call) async {
    calls.add(call);
    final a = answer(call);
    if (a is PlatformException) throw a;
    return a;
  });
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel(WalletHandoff.channelName), null));
  return calls;
}

Future<void> pumpButtons(WidgetTester t, WalletHandoff h) => t.pumpWidget(MaterialApp(
    home: Scaffold(body: OpenInWallet(wallets: h.wallets, open: (w) => h.open(w, offer)))));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('registry', () {
    test('Vizor: its application id and bundle id, iOS not yet confirmed, '
        'no Android certificate yet', () {
      expect(walletRegistry, [vizor]);
      expect(vizor.androidPackage, 'com.keplr.vizor');
      expect(vizor.iosLinkPrefix, 'https://link.vizor.cash/zeconnect/pair');
      expect(vizor.iosLinkConfirmed, isFalse);
      expect(vizor.androidCertSha256, isEmpty);
    });

    test('a dev Vizor certificate is taken only outside release, and only well-formed', () {
      final d = 'ab' * 32;
      final dev = registryForBuild(release: false, devVizorCert: d);
      expect(dev.single.name, 'Vizor');
      expect(dev.single.androidCertSha256, [d]);
      expect(dev.single.androidPackage, vizor.androidPackage);
      expect(registryForBuild(release: true, devVizorCert: d), same(walletRegistry));
      for (final bad in ['', 'AB' * 32, 'ab' * 31, '${'ab' * 32}0', 'zz' * 32]) {
        expect(registryForBuild(release: false, devVizorCert: bad), same(walletRegistry), reason: bad);
      }
      expect(registryForBuild(release: false), same(walletRegistry), reason: 'no define in tests');
    });

    test('a dev Vizor link host is taken only outside release, and only as a '
        'bare https origin', () {
      const host = 'https://splitz.fyi';
      final dev = registryForBuild(release: false, devVizorLink: host);
      expect(dev.single.iosLinkPrefix, 'https://splitz.fyi/zeconnect/pair');
      expect(dev.single.iosLinkConfirmed, isTrue);
      expect(dev.single.androidCertSha256, isEmpty, reason: 'the link does not stand in for a certificate');
      expect(registryForBuild(release: true, devVizorLink: host), same(walletRegistry));
      for (final bad in [
        '',
        'http://splitz.fyi',
        'https://Splitz.fyi',
        'https://splitz.fyi/',
        'https://splitz.fyi/x',
        'https://splitz.fyi:443',
        'https://user@splitz.fyi',
        'https://splitz.fyi?x',
        'https://splitz.fyi#x',
        'splitz.fyi',
      ]) {
        expect(registryForBuild(release: false, devVizorLink: bad), same(walletRegistry), reason: bad);
        expect(iosReturnForBuild(release: false, devVizorLink: bad), isFalse, reason: bad);
      }
      expect(devVizorPairPrefix('https://link-dev.vizor.cash'), 'https://link-dev.vizor.cash/zeconnect/pair');
    });

    test('a testnet build offers the test wallet alone, with its certificate '
        'only when well-formed, release or not', () {
      final d = 'ef' * 32;
      for (final release in [true, false]) {
        final r = registryForBuild(
            release: release, testnet: true, testWalletCert: d, devVizorCert: 'ab' * 32);
        expect(r.single.androidPackage, 'io.github.zeconnect.testwallet');
        expect(r.single.name, 'zeconnect test wallet');
        expect(r.single.androidCertSha256, [d]);
        expect(r.single.iosLinkConfirmed, isFalse);
        for (final bad in ['', 'EF' * 32, 'ef' * 31, '${'ef' * 32}0', '$d\n']) {
          expect(registryForBuild(release: release, testnet: true, testWalletCert: bad).single.androidCertSha256,
              isEmpty, reason: bad);
        }
      }
      expect(registryForBuild(release: true, testWalletCert: d), same(walletRegistry),
          reason: 'a mainnet build never offers the test wallet');
    });

    test('a dev Vizor certificate and link host apply together', () {
      final d = 'cd' * 32;
      final dev = registryForBuild(release: false, devVizorCert: d, devVizorLink: 'https://splitz.fyi');
      expect(dev.single.androidCertSha256, [d]);
      expect(dev.single.iosLinkPrefix, 'https://splitz.fyi/zeconnect/pair');
      expect(dev.single.takesTurns, vizor.takesTurns);
    });

    test('iOS sends the return link only outside release with a dev Vizor link', () async {
      expect(iosReturnForBuild(release: false, devVizorLink: 'https://splitz.fyi'), isTrue);
      expect(iosReturnForBuild(release: true, devVizorLink: 'https://splitz.fyi'), isFalse);
      expect(iosReturnForBuild(release: false), isFalse, reason: 'no define in tests');
      expect(await WalletHandoff(platform: HandoffPlatform.ios, iosReturn: true).handoffReturnLink(), returnLink);
      expect(await WalletHandoff(platform: HandoffPlatform.ios).handoffReturnLink(), isNull);
    });

    test('every Android certificate digest is 64 lower-case hex digits', () {
      for (final w in walletRegistry) {
        for (final c in w.androidCertSha256) {
          expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(c), isTrue, reason: '${w.name} $c');
        }
      }
    });

    test('every entry has a §2.1 link prefix and a package name', () {
      final pkg = RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z][a-zA-Z0-9_]*)+$');
      for (final w in walletRegistry) {
        expect(isLinkPrefix(w.iosLinkPrefix), isTrue, reason: w.name);
        expect(pkg.hasMatch(w.androidPackage), isTrue, reason: w.name);
      }
    });

    test('link prefixes that are not https, lower-case and with a path are refused', () {
      for (final bad in [
        'http://link.vizor.cash/zeconnect/pair',
        'https://Link.vizor.cash/zeconnect/pair',
        'https://link.vizor.cash',
        'https://link.vizor.cash/',
        'https://link.vizor.cash:443/zeconnect/pair',
        'https://u@link.vizor.cash/zeconnect/pair',
        'https://link.vizor.cash/zeconnect/pair?x',
        'https://link.vizor.cash/zeconnect/pair#',
        'https://link.vizor.cash/zeconnect/pair/',
      ]) {
        expect(isLinkPrefix(bad), isFalse, reason: bad);
      }
    });
  });

  group('link', () {
    test('is the prefix, #, and the offer text unencoded', () {
      expect(handoffLink(vizor, offer), 'https://link.vizor.cash/zeconnect/pair#$offer');
      expect(Uri.parse(handoffLink(vizor, offer)).fragment, offer);
    });

    test('refuses a non-offer and an invalid prefix', () {
      expect(() => handoffLink(vizor, 'zcash:abc'), throwsArgumentError);
      const bad = WalletEntry(
          name: 'Bad', androidPackage: 'a.b', iosLinkPrefix: 'http://x.y/p', iosLinkConfirmed: true);
      expect(() => handoffLink(bad, offer), throwsArgumentError);
    });
  });

  test('the return link is the one iOS claims, forwards and the association serves', () {
    final u = Uri.parse(returnLink);
    expect((u.scheme, u.hasQuery, u.hasFragment), ('https', false, false));
    final swift = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    expect(swift, contains('static let host = "${u.host}"'));
    expect(swift, contains('static let path = "${u.path}"'));
    final entitlements = File('ios/Runner/Runner.entitlements').readAsStringSync();
    expect(RegExp(r'<string>applinks:([^<]+)</string>').allMatches(entitlements).map((m) => m[1]),
        [u.host]);
    final worker = File('links/worker.mjs').readAsStringSync();
    expect(worker, contains('{ "/": "${u.path}"'));
    final pbx = File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
    expect('CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements;'.allMatches(pbx).length, 3,
        reason: 'Debug, Release and Profile');
  });

  group('platform call', () {
    test('Android: the package, the offer and the certificates, nothing else', () async {
      final calls = answering((_) => 'opened');
      final h = WalletHandoff(platform: HandoffPlatform.android, registry: [confirmed]);
      expect(await h.open(confirmed, offer), HandoffResult.opened);
      expect(calls.single.method, 'openAndroid');
      expect(calls.single.arguments, {
        'package': 'org.example.linked',
        'offer': offer,
        'certs': [cert],
        'name': 'Linked',
      });
    });

    test('release: Android asks the platform to end the hold; iOS and none send nothing', () async {
      final calls = answering((_) => null);
      await WalletHandoff(platform: HandoffPlatform.android, registry: [confirmed]).release();
      expect(calls.single.method, 'endHandoff');
      expect(calls.single.arguments, isNull);
      calls.clear();
      await WalletHandoff(platform: HandoffPlatform.ios, registry: [confirmed]).release();
      await WalletHandoff(platform: HandoffPlatform.none).release();
      expect(calls, isEmpty);
    });

    test('release: a platform that refuses or lacks the method is not an error', () async {
      final h = WalletHandoff(platform: HandoffPlatform.android, registry: [confirmed]);
      answering((_) => PlatformException(code: 'x'));
      await h.release();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(WalletHandoff.channelName), null);
      await h.release(); // MissingPluginException
    });

    test('Android: a wallet with no certificate digest is handed no offer', () async {
      final calls = answering((_) => 'opened');
      final h = WalletHandoff(platform: HandoffPlatform.android);
      expect(await h.open(vizor, offer), HandoffResult.untrusted);
      expect(calls, isEmpty, reason: 'the offer never reaches the platform');
    });

    test('Android: a package signed with another certificate is untrusted', () async {
      answering((_) => 'untrusted');
      final h = WalletHandoff(platform: HandoffPlatform.android, registry: [confirmed]);
      expect(await h.open(confirmed, offer), HandoffResult.untrusted);
    });

    test('iOS: a wallet with no Android digest still opens by its link', () async {
      final calls = answering((_) => 'opened');
      const linkOnly = WalletEntry(
          name: 'L', androidPackage: 'a.b', iosLinkPrefix: 'https://w.example/p', iosLinkConfirmed: true);
      final h = WalletHandoff(platform: HandoffPlatform.ios, registry: [linkOnly]);
      expect(await h.open(linkOnly, offer), HandoffResult.opened);
      expect(calls.single.method, 'openLink');
    });

    test('iOS: the Universal Link only', () async {
      final calls = answering((_) => 'opened');
      final h = WalletHandoff(platform: HandoffPlatform.ios, registry: [confirmed]);
      expect(await h.open(confirmed, offer), HandoffResult.opened);
      expect(calls.single.method, 'openLink');
      expect(calls.single.arguments, {'link': 'https://wallet.example/zeconnect/pair#$offer'});
    });

    test('not installed, an error, or an unknown answer are told apart', () async {
      final h = WalletHandoff(platform: HandoffPlatform.android, registry: [confirmed]);
      answering((_) => 'notInstalled');
      expect(await h.open(confirmed, offer), HandoffResult.notInstalled);
      answering((_) => PlatformException(code: 'x'));
      expect(await h.open(confirmed, offer), HandoffResult.failed);
      answering((_) => 'yes');
      expect(await h.open(confirmed, offer), HandoffResult.failed);
      answering((_) => null);
      expect(await h.open(confirmed, offer), HandoffResult.failed);
    });

    test('no native side: failed, not opened', () async {
      final h = WalletHandoff(platform: HandoffPlatform.android, registry: [confirmed]);
      expect(await h.open(confirmed, offer), HandoffResult.failed);
    });
  });

  group('buttons', () {
    testWidgets('Android shows a button for a wallet with a certificate digest and says '
        'when it is not installed', (t) async {
      final calls = answering((_) => 'notInstalled');
      await pumpButtons(t, WalletHandoff(platform: HandoffPlatform.android, registry: [confirmed]));
      expect(find.text('Linked'), findsOneWidget);
      expect(find.byKey(const Key('handoffProblem')), findsNothing);
      await t.tap(find.byKey(const Key('openIn-Linked')));
      await t.pump();
      expect(calls.single.arguments, {'package': 'org.example.linked', 'offer': offer, 'certs': [cert], 'name': 'Linked'});
      expect(find.text("Linked isn't installed."), findsOneWidget);
    });

    testWidgets('Android shows no Vizor button while its digest is unknown', (t) async {
      final calls = answering((_) => 'opened');
      await pumpButtons(t, WalletHandoff(platform: HandoffPlatform.android));
      expect(find.byKey(const Key('openIn-Vizor')), findsNothing);
      expect(calls, isEmpty);
    });

    testWidgets('a package signed with another certificate is named, and gets nothing', (t) async {
      answering((_) => 'untrusted');
      await pumpButtons(t, WalletHandoff(platform: HandoffPlatform.android, registry: [confirmed]));
      await t.tap(find.byKey(const Key('openIn-Linked')));
      await t.pump();
      expect(find.textContaining("isn't the real app"), findsOneWidget);
    });

    testWidgets('a wallet that opened leaves no message', (t) async {
      answering((_) => 'opened');
      await pumpButtons(t, WalletHandoff(platform: HandoffPlatform.android, registry: [confirmed]));
      await t.tap(find.byKey(const Key('openIn-Linked')));
      await t.pump();
      expect(find.byKey(const Key('handoffProblem')), findsNothing);
    });

    test('iOS hides a wallet whose link is unconfirmed and shows a confirmed one', () {
      expect(WalletHandoff(platform: HandoffPlatform.ios).wallets, isEmpty);
      expect(WalletHandoff(platform: HandoffPlatform.ios, registry: [vizor, confirmed]).wallets,
          [confirmed]);
      expect(WalletHandoff(platform: HandoffPlatform.android, registry: [vizor, confirmed]).wallets,
          [confirmed], reason: 'Android shows only a wallet with a certificate digest');
      expect(WalletHandoff(platform: HandoffPlatform.none).wallets, isEmpty);
    });
  });
}
