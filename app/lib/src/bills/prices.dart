/// Live ZEC prices, read from two markets on launch and on a person's
/// refresh, and the default currency for a new bill.
///
/// Every refresh makes the same two requests — Coinbase's exchange rates for
/// ZEC, which price every currency in one answer, and Binance's ZECUSDC
/// ticker — whatever currencies this device's bills use, so the traffic says
/// nothing about them. Creating, pricing or settling a bill makes no request;
/// each reads the snapshot the last refresh left, and only while it is
/// younger than [LivePrices.liveFor].
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart' show NumberFormat;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import '../retry.dart';

/// Coinbase's API host, as `CoinbaseZecPrices` names it
/// (splitz_host lib/src/pricing.dart, `CoinbaseZecPrices.origin`).
const coinbaseOrigin = 'https://api.coinbase.com';

/// Binance's market-data host, as `BinanceZecPrices` names it
/// (splitz_host lib/src/pricing.dart, `BinanceZecPrices.origin`).
const binanceOrigin = 'https://data-api.binance.vision';

/// The origin a price source is read from: [defined] when it is set, else
/// [fallback]. A release build takes only an https origin, as it does a
/// relay.
String choosePriceOrigin({
  required String defined,
  required String fallback,
  required bool debug,
}) {
  final given = defined.trim();
  final origin = given.isEmpty ? fallback : given;
  if (!debug && !origin.startsWith('https://')) {
    throw StateError('a release build reads prices only over https');
  }
  return origin;
}

/// A [JsonGet] over [client]: the body of a 200 answer, decoded as UTF-8.
/// Any other answer raises, as does a connection that still fails after
/// [callRetrying] has tried it again.
JsonGet httpJsonGet(http.Client client) => (url) async {
  final http.Response r;
  try {
    r = await callRetrying(() => client.get(url));
  } on Exception {
    throw ZecPriceException('no answer from ${url.host}');
  }
  if (r.statusCode != 200) {
    throw ZecPriceException('${url.host} answered ${r.statusCode}');
  }
  return utf8.decode(r.bodyBytes);
};

/// The currency a new bill defaults to for [localeTag] (such as `en_IN`):
/// the locale's currency from intl's CLDR data when the splitz_host register
/// gives it an exponent, else `USD`.
String defaultCurrency(String? localeTag) {
  if (localeTag == null || localeTag.isEmpty) return 'USD';
  try {
    final code = NumberFormat.simpleCurrency(locale: localeTag).currencyName;
    if (protocol.isCurrency(code) && currencyExponent(code!) != null) {
      return code;
    }
  } on Object {
    // intl holds no data for this locale.
  }
  return 'USD';
}

/// The ZEC price of every currency the register gives an exponent, as the
/// last [refresh] read it.
///
/// USD is held to two markets (`AgreeingZecPrices`, Coinbase first and
/// Binance second, so an agreed figure is Binance's); every other currency is
/// Coinbase's alone (SPEC.md §15.6, INTEGRATING.md "Ask both for USD").
class LivePrices extends ChangeNotifier {
  LivePrices({
    required JsonGet get,
    Uri? coinbase,
    Uri? binance,
    DateTime Function()? clock,
  }) : _get = get,
       _coinbase = coinbase ?? Uri.parse(coinbaseOrigin),
       _binance = binance ?? Uri.parse(binanceOrigin),
       _clock = clock ?? DateTime.now;

  /// How long a snapshot stands for the live price. An older one is no
  /// price: it neither becomes a bill's rate nor is a rate compared with it.
  static const liveFor = Duration(minutes: 10);

  final JsonGet _get;
  final DateTime Function() _clock;
  DateTime? _readAt;
  final Uri _coinbase;
  final Uri _binance;

  Map<String, int> _prices = const {};
  Future<void>? _running;

  /// Words for the last refresh's failure, or null when it read.
  String? error;

  /// True once a refresh has finished, read or not.
  bool refreshed = false;

  /// Minor units of [currency] one ZEC cost at the last refresh, or null
  /// when it was not priced or that refresh is older than [liveFor].
  int? of(String currency) => stale ? null : _prices[currency];

  /// Whether no refresh has read within [liveFor].
  bool get stale {
    final at = _readAt;
    return at == null || _clock().difference(at) > liveFor;
  }

  /// Where [currency]'s price came from, for a rate's `source`.
  static String sourceOf(String currency) =>
      currency == 'USD' ? 'coinbase+binance' : 'coinbase';

  /// Reads both markets once and replaces every price. A refresh asked for
  /// while one runs joins it.
  Future<void> refresh() => _running ??= _refresh().whenComplete(() {
    _running = null;
  });

  Future<void> _refresh() async {
    final answers = <Uri, Future<String>>{};
    Future<String> once(Uri url) => answers.putIfAbsent(url, () => _get(url));
    final coinbase = CoinbaseZecPrices(origin: _coinbase, get: once);
    final binance = BinanceZecPrices(origin: _binance, get: once);
    final usd = AgreeingZecPrices(coinbase, binance);
    // Both requests go out on every refresh, before anything is read.
    unawaited(once(coinbase.request).then((_) {}, onError: (_) {}));
    unawaited(once(binance.request).then((_) {}, onError: (_) {}));
    final next = <String, int>{};
    Object? failure;
    for (final currency in iso4217Exponents.keys) {
      try {
        final price = currency == 'USD'
            ? await usd.minorUnitsPerZec(currency)
            : await coinbase.minorUnitsPerZec(currency);
        if (price != null) next[currency] = price;
      } on Object catch (e) {
        failure ??= e;
      }
    }
    _prices = next;
    _readAt = _clock();
    error = failure == null ? null : 'Live prices could not be read: $failure';
    refreshed = true;
    notifyListeners();
  }
}
