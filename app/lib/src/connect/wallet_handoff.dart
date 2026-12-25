/// Same-device pairing (zeconnect CONNECT §2.1): the wallets this app hands
/// its offer to, and the platform call that hands it over. Android starts
/// an explicit intent to the wallet's package; iOS opens the wallet's
/// Universal Link with the offer in the fragment, as a Universal Link only.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../build_network.dart';

/// The intent action and extra of CONNECT §2.1.
const pairAction = 'zeconnect.action.PAIR';
const offerExtra = 'zeconnect.extra.OFFER';

/// The intent action and extra a wallet returns to this app with (§2.2).
const returnAction = 'zeconnect.action.RETURN';
const returnExtra = 'zeconnect.extra.RETURN';

/// This app's `return_link` (CONNECT §2.2, §6.1), sent in a pairing handed
/// to a wallet on this device. On Android the wallet returns by an
/// explicit intent and never opens it; on iOS it is opened as a Universal
/// Link, claimed by `ios/Runner/Runner.entitlements` (applinks:splitz.fyi)
/// and the association `links/worker.mjs` serves: [iosReturnLinkConfirmed].
/// `ReturnLinks` in `ios/Runner/AppDelegate.swift` passes it here whole.
const returnLink = 'https://splitz.fyi/zeconnect/return';

/// Whether iOS opens [returnLink] in this app: the association is served at
/// splitz.fyi and a device has been seen to open the link here. Until then
/// an iOS hand-off compares codes (§2.2 is not offered).
const iosReturnLinkConfirmed = false;

/// The text of a wake (§2.2), as zeconnect's `wake_text()`: the fragment
/// of a wake link, or the extra of a wake intent. It carries nothing.
const wakeText = 'zeconnect1w';

/// The link that wakes the side claiming [link] (§2.2), as zeconnect's
/// `handoff_wake_link`.
String wakeLink(String link) => '$link#$wakeText';

/// `zeconnect1r:` and the base64url of 32 bytes, no padding (§2.2).
final _retText = RegExp(r'^zeconnect1r:[A-Za-z0-9_-]{43}$');

/// Whether [text] has the form of a §2.2 return text.
bool isReturnText(String text) => _retText.hasMatch(text);

/// A wallet this app offers same-device pairing to. Shipped with the app,
/// never learned from the network, an offer or the device.
class WalletEntry {
  const WalletEntry({
    required this.name,
    required this.androidPackage,
    required this.iosLinkPrefix,
    required this.iosLinkConfirmed,
    this.androidCertSha256 = const [],
    this.takesTurns = false,
  });

  /// Shown as "Open in [name]".
  final String name;

  /// The wallet's Android application id.
  final String androidPackage;

  /// `https://<host><path>` the wallet claims for its handoff link.
  final String iosLinkPrefix;

  /// Whether the wallet's released app handles [iosLinkPrefix] and its host
  /// serves the apple-app-site-association that claims it. The iOS button
  /// is shown only when true.
  final bool iosLinkConfirmed;

  /// SHA-256 digests, 64 lower-case hex digits each, of the signing
  /// certificates the wallet's released Android app is signed with. The
  /// offer is handed only to a package signed with one of them; with none,
  /// no Android button is shown and no offer is handed over.
  final List<String> androidCertSha256;

  /// Whether the wallet takes the pairing of §2.2, turns included: it wakes
  /// this app once message 1 is stored and reads message 2 when woken back.
  /// Only then does a hand-off to it carry [returnLink]; otherwise codes are
  /// compared (§2.1). A wallet without turns would refuse the message 0 of
  /// such a pairing.
  final bool takesTurns;
}

/// Vizor: application id `com.keplr.vizor` (android/app/build.gradle.kts
/// `applicationId`), bundle id `com.keplr.vizor` (Runner
/// PRODUCT_BUNDLE_IDENTIFIER). link.vizor.cash serves an AASA claiming every
/// path for that app; the released Vizor does not handle /zeconnect/pair.
/// Its Android signing-certificate digest is not yet known here, so Android
/// hands it no offer (`androidCertSha256` empty).
const vizor = WalletEntry(
  name: 'Vizor',
  androidPackage: 'com.keplr.vizor',
  iosLinkPrefix: 'https://link.vizor.cash/zeconnect/pair',
  iosLinkConfirmed: false,
  takesTurns: true,
);

const walletRegistry = <WalletEntry>[vizor];

/// The testnet build's wallet: an unofficial build of Vizor's code with
/// zeconnect, on testnet only. Its signing certificate is named at build time
/// ([registryForBuild]); it has no iOS build.
const testWallet = WalletEntry(
  name: 'zeconnect test wallet',
  androidPackage: 'io.github.zeconnect.testwallet',
  iosLinkPrefix: 'https://splitz.fyi/zeconnect/pair',
  iosLinkConfirmed: false,
  takesTurns: true,
);

/// Zcash wallets listed on the connect screen as unable to connect: none
/// implements zeconnect.
const otherWallets = <String>['Zodl', 'Zingo', 'Zkool'];

/// The registry this build offers. A build other than release also takes
/// `--dart-define=SPLITZ_DEV_VIZOR_CERT=<64 lower-case hex digits>`, the
/// signing-certificate digest of a locally built Vizor, so a device test
/// can hand it an offer on Android; and
/// `--dart-define=SPLITZ_DEV_VIZOR_LINK=https://<host>`, the link host a
/// locally built Vizor claims (its `VIZOR_DEEPLINK_HOST`), so the iOS button
/// opens `https://<host>/zeconnect/pair` ([devVizorPairPrefix]). A release
/// build ignores both.
///
/// A [testnet] build offers [testWallet] alone, release or not, signed with
/// `--dart-define=SPLITZ_TEST_WALLET_CERT=<64 lower-case hex digits>`.
List<WalletEntry> registryForBuild({
  required bool release,
  bool testnet = false,
  String testWalletCert = _testWalletCert,
  String devVizorCert = _devVizorCert,
  String devVizorLink = _devVizorLink,
}) {
  if (testnet) {
    return [
      WalletEntry(
        name: testWallet.name,
        androidPackage: testWallet.androidPackage,
        iosLinkPrefix: testWallet.iosLinkPrefix,
        iosLinkConfirmed: testWallet.iosLinkConfirmed,
        androidCertSha256: [if (_sha256Hex.hasMatch(testWalletCert)) testWalletCert],
        takesTurns: testWallet.takesTurns,
      ),
    ];
  }
  if (release) return walletRegistry;
  final cert = _sha256Hex.hasMatch(devVizorCert) ? devVizorCert : null;
  final prefix = devVizorPairPrefix(devVizorLink);
  if (cert == null && prefix == null) return walletRegistry;
  return [
    for (final w in walletRegistry)
      if (w == vizor)
        WalletEntry(
          name: w.name,
          androidPackage: w.androidPackage,
          iosLinkPrefix: prefix ?? w.iosLinkPrefix,
          iosLinkConfirmed: prefix != null || w.iosLinkConfirmed,
          androidCertSha256: cert == null ? w.androidCertSha256 : [cert],
          takesTurns: w.takesTurns,
        )
      else
        w,
  ];
}

/// `<origin>/zeconnect/pair` when [origin] is `https://<host>` with nothing
/// after the host and the result is a link prefix ([isLinkPrefix]: lower-case
/// host, no port); null otherwise.
String? devVizorPairPrefix(String origin) {
  if (!RegExp(r'^https://[^/?#@:]+$').hasMatch(origin)) return null;
  final prefix = '$origin/zeconnect/pair';
  return isLinkPrefix(prefix) ? prefix : null;
}

/// Whether this build sends [returnLink] in an iOS hand-off: once a device
/// has opened it here ([iosReturnLinkConfirmed]), or in a build other than
/// release that names a Vizor link host ([registryForBuild]).
bool iosReturnForBuild({required bool release, String devVizorLink = _devVizorLink}) =>
    iosReturnLinkConfirmed || (!release && devVizorPairPrefix(devVizorLink) != null);

final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

const _testWalletCert = String.fromEnvironment('SPLITZ_TEST_WALLET_CERT');
const _devVizorCert = String.fromEnvironment('SPLITZ_DEV_VIZOR_CERT');
const _devVizorLink = String.fromEnvironment('SPLITZ_DEV_VIZOR_LINK');

final _linkPrefix = RegExp(
    r'^https://[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*(/[A-Za-z0-9._~-]+)+$');

/// Whether [prefix] has the §2.1 form: https, lower-case host, no port,
/// userinfo, query or fragment, a non-empty path of unreserved characters.
bool isLinkPrefix(String prefix) => _linkPrefix.hasMatch(prefix);

/// The Universal Link for [offerText]: the prefix, `#`, and the offer text
/// unencoded (every offer character is allowed in a fragment).
String handoffLink(WalletEntry w, String offerText) {
  if (!isLinkPrefix(w.iosLinkPrefix)) {
    throw ArgumentError.value(w.iosLinkPrefix, 'iosLinkPrefix');
  }
  if (!offerText.startsWith('zeconnect1:')) {
    throw ArgumentError.value('(offer)', 'offerText', 'not an offer text');
  }
  return '${w.iosLinkPrefix}#$offerText';
}

enum HandoffPlatform { android, ios, none }

enum HandoffResult { opened, notInstalled, untrusted, failed }

/// What a wallet handed back (§2.2): on Android the return text from the
/// intent extra, on iOS the Universal Link this app was opened with.
sealed class WalletReturn {
  const WalletReturn();
}

final class ReturnText extends WalletReturn {
  const ReturnText(this.text);
  final String text;
}

final class ReturnLinkOpened extends WalletReturn {
  const ReturnLinkOpened(this.url);
  final String url;
}

/// The return text [r] carries, or null when its link carries none.
String? returnTextOf(WalletReturn r) {
  final text = switch (r) {
    ReturnText(:final text) => text,
    ReturnLinkOpened(:final url) =>
      url.startsWith('$returnLink#') ? url.substring(returnLink.length + 1) : '',
  };
  return isReturnText(text) ? text : null;
}

/// Hands an offer to a wallet through the platform.
class WalletHandoff {
  WalletHandoff({
    required this.platform,
    this.registry = walletRegistry,
    this.iosReturn = iosReturnLinkConfirmed,
    MethodChannel channel = const MethodChannel(channelName),
  }) : _channel = channel {
    if (platform != HandoffPlatform.none) {
      _channel.setMethodCallHandler(_fromPlatform);
    }
  }

  factory WalletHandoff.forThisDevice() => WalletHandoff(
        platform: kIsWeb
            ? HandoffPlatform.none
            : switch (defaultTargetPlatform) {
                TargetPlatform.android => HandoffPlatform.android,
                TargetPlatform.iOS => HandoffPlatform.ios,
                _ => HandoffPlatform.none,
              },
        registry: registryForBuild(release: kReleaseMode, testnet: testnetBuild),
        iosReturn: iosReturnForBuild(release: kReleaseMode),
      );

  static const channelName = 'app.splitz/wallet_handoff';

  final HandoffPlatform platform;
  final List<WalletEntry> registry;

  /// Whether an iOS hand-off carries [returnLink] ([iosReturnForBuild]).
  final bool iosReturn;
  final MethodChannel _channel;

  /// Told of each return a wallet hands back (§2.2).
  void Function(WalletReturn r)? onReturn;

  /// Told of each wake a wallet sends (§2.2): it is this app's turn to read
  /// the mailbox. A wake carries nothing and anyone can send one; it is
  /// never a return.
  void Function()? onWake;

  Future<Object?> _fromPlatform(MethodCall call) async {
    final a = call.arguments;
    final woken = switch ((call.method, a)) {
      ('wake', String t) => t == wakeText,
      ('returnLink', String u) => u == wakeLink(returnLink),
      _ => false,
    };
    if (woken) {
      onWake?.call();
      return null;
    }
    final r = switch ((call.method, a)) {
      ('returnText', String t) when isReturnText(t) => ReturnText(t),
      ('returnLink', String u) when u.startsWith('$returnLink#') =>
        ReturnLinkOpened(u),
      _ => null,
    };
    if (r != null) onReturn?.call(r);
    return null;
  }

  /// The return (§2.2) whose intent or link started this app, given once by
  /// the platform; null when none did. A wake that started the app is none.
  Future<WalletReturn?> launchReturn() async {
    if (platform == HandoffPlatform.none) return null;
    final String? got;
    try {
      got = await _channel.invokeMethod<String>('launchReturn');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
    if (got == null) return null;
    final r = platform == HandoffPlatform.ios ? ReturnLinkOpened(got) : ReturnText(got);
    return returnTextOf(r) == null ? null : r;
  }

  /// The `return_link` to send in a pairing handed to a wallet on this
  /// device, or null when the wallet could not return here (§2.2): Android
  /// before API 34 cannot share this app's identity with the wallet, and
  /// iOS unless [iosReturn].
  Future<String?> handoffReturnLink() async {
    switch (platform) {
      case HandoffPlatform.ios:
        return iosReturn ? returnLink : null;
      case HandoffPlatform.none:
        return null;
      case HandoffPlatform.android:
        try {
          // Only `true` is a yes; an answer of any other value or type is a no.
          final Object? yes = await _channel.invokeMethod<Object?>('canReturn');
          return yes == true ? returnLink : null;
        } on PlatformException {
          return null;
        } on MissingPluginException {
          return null;
        }
    }
  }

  /// The wallets a button is shown for on this platform.
  List<WalletEntry> get wallets => switch (platform) {
        HandoffPlatform.android => [
            for (final w in registry)
              if (w.androidCertSha256.isNotEmpty) w
          ],
        HandoffPlatform.ios => [
            for (final w in registry)
              if (w.iosLinkConfirmed) w
          ],
        HandoffPlatform.none => const [],
      };

  /// The registry wallet named [name] when this platform can bring it to
  /// the front ([launch]): on Android by its application id; on iOS by its
  /// wake link (§2.2), which carries nothing and which a paired wallet
  /// takes as no more than being opened, once its link is confirmed.
  WalletEntry? launchable(String? name) {
    if (name == null) return null;
    for (final w in registry) {
      if (w.name != name) continue;
      return switch (platform) {
        HandoffPlatform.android => w,
        HandoffPlatform.ios => w.iosLinkConfirmed ? w : null,
        HandoffPlatform.none => null,
      };
    }
    return null;
  }

  /// Brings [w] to the front: Android by its own launch activity, iOS by
  /// its wake link as a Universal Link only. No offer, no
  /// data. `notInstalled` when its package has none on this device.
  Future<HandoffResult> launch(WalletEntry w) async {
    if (launchable(w.name) == null) return HandoffResult.failed;
    final Object? r;
    try {
      r = platform == HandoffPlatform.ios
          ? await _channel.invokeMethod<String>(
              'openLink', {'link': wakeLink(w.iosLinkPrefix)})
          : await _channel.invokeMethod<String>(
              'launchAndroid', {'package': w.androidPackage});
    } on PlatformException {
      return HandoffResult.failed;
    } on MissingPluginException {
      return HandoffResult.failed;
    }
    return switch (r) {
      'opened' => HandoffResult.opened,
      'notInstalled' => HandoffResult.notInstalled,
      _ => HandoffResult.failed,
    };
  }

  /// Ends what an [open] that answered `opened` holds while the wallet is
  /// in front: on Android, the service that keeps this app on the network
  /// (MainActivity `endHandoff`). A failed call is not retried; the system
  /// ends that service at its own limit.
  Future<void> release() async {
    if (platform != HandoffPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('endHandoff');
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
  }

  /// Wakes [w] once message 2 is stored (§2.2): on Android the explicit
  /// intent of [open] to the same package, checked against the same
  /// certificates, carrying [wakeText] in place of an offer; on iOS
  /// [WalletEntry.iosLinkPrefix] `#` [wakeText] as a Universal Link only.
  /// Anything but `opened` means the wallet was not reached.
  Future<HandoffResult> wake(WalletEntry w) async {
    if (platform == HandoffPlatform.android && w.androidCertSha256.isEmpty) {
      return HandoffResult.untrusted;
    }
    final Object? r;
    try {
      r = switch (platform) {
        HandoffPlatform.android => await _channel.invokeMethod<String>('wakeAndroid', {
            'package': w.androidPackage,
            'certs': w.androidCertSha256,
          }),
        HandoffPlatform.ios => await _channel.invokeMethod<String>(
            'openLink', {'link': wakeLink(w.iosLinkPrefix)}),
        HandoffPlatform.none => null,
      };
    } on PlatformException {
      return HandoffResult.failed;
    } on MissingPluginException {
      return HandoffResult.failed;
    }
    return switch (r) {
      'opened' => HandoffResult.opened,
      'notInstalled' => HandoffResult.notInstalled,
      'untrusted' => HandoffResult.untrusted,
      _ => HandoffResult.failed,
    };
  }

  /// Hands [offerText] to [w]. `notInstalled` when nothing on the device
  /// takes the explicit intent, or iOS opened no app for the link;
  /// `untrusted` when the Android package is signed with none of
  /// [WalletEntry.androidCertSha256], or the entry names none: the offer is
  /// then not handed over.
  Future<HandoffResult> open(WalletEntry w, String offerText) async {
    if (platform == HandoffPlatform.android && w.androidCertSha256.isEmpty) {
      return HandoffResult.untrusted;
    }
    final Object? r;
    try {
      r = switch (platform) {
        HandoffPlatform.android => await _channel.invokeMethod<String>('openAndroid', {
            'package': w.androidPackage,
            'offer': offerText,
            'certs': w.androidCertSha256,
            'name': w.name,
          }),
        HandoffPlatform.ios => await _channel.invokeMethod<String>(
            'openLink', {'link': handoffLink(w, offerText)}),
        HandoffPlatform.none => null,
      };
    } on PlatformException {
      return HandoffResult.failed;
    } on MissingPluginException {
      return HandoffResult.failed;
    }
    return switch (r) {
      'opened' => HandoffResult.opened,
      'notInstalled' => HandoffResult.notInstalled,
      'untrusted' => HandoffResult.untrusted,
      _ => HandoffResult.failed,
    };
  }
}
