import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:splitz_host/io.dart';

import 'src/backup_exclusion.dart';
import 'src/bills/bill_book.dart';
import 'src/bills/bill_relay.dart';
import 'src/bills/keychain_secrets.dart';
import 'src/bills/left_behind.dart';
import 'src/bills/prices.dart';
import 'src/bills/sealed_storage.dart';
import 'src/build_network.dart';
import 'src/connect/controller.dart';
import 'src/connect/mailbox.dart';
import 'src/connect/native.dart';
import 'src/connect/wallet_handoff.dart';
import 'src/ffi/zeconnect_ffi.dart' show BuildInfo, MailboxRoute, Network, buildInfo;
import 'src/tor_route.dart';
import 'ui/home.dart';
import 'ui/theme.dart';

/// How this app reaches the mailbox (CONNECT §2, §3.1): the directory
/// (`SPLITZ_RELAY`), the Oblivious HTTP relay in front of its gateway
/// (`SPLITZ_OHTTP_RELAY`) and the gateway key hash the mailbox prints at
/// start (`SPLITZ_KEYS_HASH`). A release build must name https URLs for
/// both; a debug build falls back to a mailbox and relay on the
/// development machine (the Android emulator reaches it at 10.0.2.2). Every
/// build needs the hash: it pins the gateway key and cannot be defaulted.
MailboxRoute mailboxRoute() => chooseRoute(
      relay: const String.fromEnvironment('SPLITZ_RELAY'),
      ohttpRelay: const String.fromEnvironment('SPLITZ_OHTTP_RELAY'),
      keysHash: const String.fromEnvironment('SPLITZ_KEYS_HASH'),
      debug: kDebugMode,
      android: Platform.isAndroid,
    );

/// Whether [url] is a relay as zeconnect's offer takes it (CONNECT §2,
/// `check_relay` in core/src/offer.rs): https, or http when [http] holds;
/// a non-empty host; an optional port of 1..=65535; no userinfo; and no
/// backslash, whitespace or control character. With [origin], as the
/// directory must be (`check_origin`), no path, query or fragment either.
bool relayShaped(String url, {required bool http, bool origin = false}) {
  final String rest;
  if (url.startsWith('https://')) {
    rest = url.substring(8);
  } else if (http && url.startsWith('http://')) {
    rest = url.substring(7);
  } else {
    return false;
  }
  if (url.runes.any((c) => c <= 0x20 || (c >= 0x7f && c <= 0x9f) ||
          c == 0x85 || c == 0xa0 || c == 0x1680 || (c >= 0x2000 && c <= 0x200a) ||
          c == 0x2028 || c == 0x2029 || c == 0x202f || c == 0x205f || c == 0x3000) ||
      rest.contains(r'\')) {
    return false;
  }
  final authority = rest.split(RegExp(r'[/?#]')).first;
  if (authority.contains('@')) return false;
  String host;
  String? port;
  if (authority.startsWith('[')) {
    final close = authority.indexOf(']');
    if (close < 0) return false;
    host = authority.substring(1, close);
    final tail = authority.substring(close + 1);
    if (tail.isNotEmpty) {
      if (!tail.startsWith(':')) return false;
      port = tail.substring(1);
    }
  } else {
    final colon = authority.indexOf(':');
    host = colon < 0 ? authority : authority.substring(0, colon);
    port = colon < 0 ? null : authority.substring(colon + 1);
  }
  final portOk = port == null ||
      (port.length <= 5 &&
          RegExp(r'^[0-9]+$').hasMatch(port) &&
          int.parse(port) >= 1 &&
          int.parse(port) <= 65535);
  if (origin && rest.contains(RegExp(r'[/?#]'))) return false;
  return host.isNotEmpty && !host.contains('[') && !host.contains(']') && portOk;
}

/// A release build takes only https URLs it was given; [keysHash] is 64
/// hex digits in every build.
MailboxRoute chooseRoute({
  required String relay,
  required String ohttpRelay,
  required String keysHash,
  required bool debug,
  required bool android,
}) {
  final host = android ? '10.0.2.2' : '127.0.0.1';
  return MailboxRoute(
    relay: _chooseUrl('SPLITZ_RELAY', relay, debug, 'http://$host:8787', origin: true),
    ohttpRelay: _chooseUrl('SPLITZ_OHTTP_RELAY', ohttpRelay, debug, 'http://$host:8788/'),
    keysHash: parseKeysHash(keysHash),
  );
}

String _chooseUrl(String name, String defined, bool debug, String fallback, {bool origin = false}) {
  final url = defined.trim();
  if (url.isNotEmpty) {
    if (!relayShaped(url, http: debug, origin: origin)) {
      throw StateError(debug
          ? '$name is not an http(s) URL with a host${origin ? ' and no path' : ''}'
          : 'a release build needs an https $name with a host${origin ? ' and no path' : ''}');
    }
    return url;
  }
  if (!debug) throw StateError('$name is not defined');
  return fallback;
}

/// The 32 bytes of a `keys_hash` written as 64 hex digits.
Uint8List parseKeysHash(String hex) {
  final h = hex.trim();
  if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(h)) {
    throw StateError('SPLITZ_KEYS_HASH must be the 64-hex-digit keys_hash the mailbox prints');
  }
  return Uint8List.fromList([for (var i = 0; i < 64; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);
}

/// The route a pairing offer names for the wallet: [route] with its
/// directory replaced by [relay] (`SPLITZ_OFFER_RELAY`) and its Oblivious
/// HTTP relay by [ohttpRelay] (`SPLITZ_OFFER_OHTTP_RELAY`) when set. In a
/// debug build they may differ from this app's own — the wallet on another
/// device reaches the same development mailbox by another address (a LAN
/// IP while this app uses 127.0.0.1 or 10.0.2.2) — and must be http(s) URLs
/// with a host. A release build refuses any other URL than its own: both
/// sides must use the one directory the app polls. The key hash is always
/// the app's own.
MailboxRoute chooseOfferRoute({
  required String relay,
  required String ohttpRelay,
  required MailboxRoute route,
  required bool debug,
}) =>
    MailboxRoute(
      relay: _chooseOfferUrl('SPLITZ_OFFER_RELAY', relay, route.relay, debug, origin: true),
      ohttpRelay: _chooseOfferUrl('SPLITZ_OFFER_OHTTP_RELAY', ohttpRelay, route.ohttpRelay, debug),
      keysHash: route.keysHash,
    );

String _chooseOfferUrl(String name, String defined, String own, bool debug, {bool origin = false}) {
  final offer = defined.trim();
  if (offer.isEmpty) return own;
  if (!debug) {
    if (offer != own) throw StateError('a release build offers only its own mailbox route');
    return offer;
  }
  if (!relayShaped(offer, http: true, origin: origin)) {
    throw StateError('$name is not an http(s) URL with a host${origin ? ' and no path' : ''}');
  }
  return offer;
}

/// The one network route this app sends on: the mailbox, the bill relay
/// and both price sources go through this client, and nothing else leaves
/// the device. Splitz asks no swap provider: a swap runs in the paired
/// wallet (docs/APP.md §9).
final http.Client route = chooseHttpRoute(debug: kDebugMode);

/// Tor ([TorRoute]) in every build that is not a debug build, with no
/// direct path and no setting that turns it off (docs/APP.md §2). A debug
/// build sends direct.
http.Client chooseHttpRoute({required bool debug}) =>
    debug ? http.Client() : TorRoute(dataDir: torDataDir);

/// Tor's state and directory cache, in the app's support directory, kept
/// out of device backups.
Future<String> torDataDir() async => excludedFromBackup(
      '${(await getApplicationSupportDirectory()).path}/tor',
      ios: !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS,
    );

/// A build that is not a debug build refuses a native library compiled for
/// development: one that accepts an http relay, or an unoptimised one.
void requireReleaseLibrary({required bool debug, required BuildInfo info}) {
  if (debug) return;
  if (info.devRelay) {
    throw StateError('the native library was built with dev-relay');
  }
  if (info.debugAssertions) {
    throw StateError('the native library is a debug build');
  }
}

ConnectController buildController() {
  loadConnectLibrary();
  requireReleaseLibrary(debug: kDebugMode, info: buildInfo());
  final mailbox = mailboxRoute();
  return ConnectController(
    route: mailbox,
    allowRegtest: kDebugMode,
    onlyNetwork: testnetBuild ? Network.test : null,
    offerRoute: chooseOfferRoute(
      relay: const String.fromEnvironment('SPLITZ_OFFER_RELAY'),
      ohttpRelay: const String.fromEnvironment('SPLITZ_OFFER_OHTTP_RELAY'),
      route: mailbox,
      debug: kDebugMode,
    ),
    store: SecureSessionStore(),
    mailbox: Mailbox(mailbox, client: route),
    handoff: WalletHandoff.forThisDevice(),
  );
}

/// Live prices over [route]. A release build reads them only over https;
/// `--dart-define=SPLITZ_COINBASE=…` / `SPLITZ_BINANCE=…` name a proxy
/// speaking the same API.
LivePrices buildPrices() => LivePrices(
  get: httpJsonGet(route),
  coinbase: Uri.parse(
    choosePriceOrigin(
      defined: const String.fromEnvironment('SPLITZ_COINBASE'),
      fallback: coinbaseOrigin,
      debug: kDebugMode,
    ),
  ),
  binance: Uri.parse(
    choosePriceOrigin(
      defined: const String.fromEnvironment('SPLITZ_BINANCE'),
      fallback: binanceOrigin,
      debug: kDebugMode,
    ),
  ),
);

/// [support]/bills, kept out of device backups ([excludedFromBackup]). The
/// files are sealed under a this-device-only key, so a backup could not open
/// them, but their names carry bill ids, transaction ids and swap
/// references. When the platform refuses the exclusion the directory is
/// still used, so the app opens; the exclusion is asked again at each start.
Future<Directory> billsDir(
  String support, {
  required bool ios,
  MethodChannel channel = storageChannel,
}) async {
  final path = '$support/bills';
  try {
    await excludedFromBackup(path, ios: ios, channel: channel);
  } on http.ClientException {
    // sealed contents; the names stay on this device until the next start asks again
  }
  return Directory(path);
}

/// Bills live in the app's support directory, encrypted under a key in the
/// keychain ([SealedBillStorage]), out of device backups ([billsDir]).
Future<BillBook> buildBillBook({LivePrices? prices}) async {
  final dir = await billsDir(
    (await getApplicationSupportDirectory()).path,
    ios: !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS,
  );
  final secrets = KeychainSecrets();
  return BillBook(
    storage: SealedBillStorage(FileBillStorage(dir), secrets),
    secrets: secrets,
    prices: prices,
    network: payNetwork(debug: kDebugMode, testnet: testnetBuild),
    relay: chooseBillRelay(
      defined: const String.fromEnvironment('SPLITZ_BILL_RELAY'),
      client: route,
      debug: kDebugMode,
    ),
  );
}

/// Wires the wallet's answers into the bills, then loads the bills before
/// the connection is opened, so a result that arrived while the app was
/// closed finds the send it answers. Once open, a held send is asked about
/// now and on [BillBook.askEvery] (to a wallet that declared `queries`).
/// Prices are read once here, in the background; a person refreshes them
/// from the bills list. Shared bills then sync on the relay's fixed
/// interval, and are pushed when the app is hidden (SPEC §15.5).
Future<void> start(ConnectController controller, BillBook book) async {
  book.attach(controller);
  try {
    await book.load();
  } on Object catch (e) {
    book.error = 'Bills could not be opened: $e';
  }
  // The saved pairing is read before Tor is up, so the screens show the
  // paired wallet rather than the unpaired ones while Tor starts.
  await controller.restore();
  await controller.takeLaunchReturn();
  // A cold Tor bootstrap outlasts callRetrying's per-call limit, so the
  // first request waits here until Tor is ready.
  final r = route;
  if (r is TorRoute) await r.readyHolding();
  final prices = book.prices;
  if (prices != null) unawaited(prices.refresh());
  await controller.open();
  book.startAsking(controller);
  book.startSync();
  watchLifecycle(controller, book);
}

/// Pushes the bills when the app is hidden (SPEC §15.5), and reads the
/// mailbox as soon as it is shown again: the wallet answered while this app
/// was behind it, and the settle screen should not wait for the next tick.
/// Polls then stay frequent for a while ([ConnectController.cameToFront]).
AppLifecycleListener watchLifecycle(ConnectController controller, BillBook book) =>
    AppLifecycleListener(
      onHide: () => unawaited(book.pushAll()),
      onResume: () => unawaited(controller.cameToFront()),
    );

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // before anything reads the keychain or writes to the support directory
  await clearKeychainLeftBehind(
      Directory((await getApplicationSupportDirectory()).path), KeychainSecrets().deleteAll);
  final controller = buildController();
  final book = await buildBillBook(prices: buildPrices());
  registerFontLicences();
  runApp(SplitzApp(controller: controller, book: book));
  await start(controller, book);
}

/// Marks every screen of a testnet build, dialogs included.
Widget testnetMark(BuildContext context, Widget? child) => Banner(
      message: 'TESTNET',
      location: BannerLocation.topEnd,
      color: const Color(0xFF8A4B00),
      child: child ?? const SizedBox.shrink(),
    );

class SplitzApp extends StatelessWidget {
  const SplitzApp({super.key, required this.controller, required this.book});
  final ConnectController controller;
  final BillBook book;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: testnetBuild ? 'Splitz Testnet' : 'Splitz',
        builder: testnetBuild ? testnetMark : null,
        theme: splitzLight(),
        darkTheme: splitzDark(),
        home: Home(
            controller: controller,
            book: book,
            handoff: controller.handoff),
      );
}
