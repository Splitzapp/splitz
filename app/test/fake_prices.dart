// The two price sources, answering with their captured answers
// (price_fixtures.dart). Only the two requests splitz_host's clients make are
// answered; any other is refused, as the real hosts answer it with an error.
import 'package:splitz_host/splitz_host.dart';

import 'price_fixtures.dart';

export 'price_fixtures.dart';

/// `CoinbaseZecPrices.request` under its default origin.
const coinbaseRequest =
    'https://api.coinbase.com/v2/exchange-rates?currency=ZEC';

/// `BinanceZecPrices.request` under its default origin.
const binanceRequest =
    'https://data-api.binance.vision/api/v3/ticker/price?symbol=ZECUSDC';

class CapturedPrices {
  CapturedPrices({
    this.coinbase = coinbaseRatesBody,
    this.binance = binanceTickerBody,
    this.coinbaseDown = false,
    this.binanceDown = false,
  });

  final String coinbase;
  final String binance;
  final bool coinbaseDown;
  final bool binanceDown;

  /// Every URL asked for, in order.
  final List<Uri> asked = [];

  Future<String> get(Uri url) async {
    asked.add(url);
    switch (url.toString()) {
      case coinbaseRequest:
        if (coinbaseDown) throw const ZecPriceException('api.coinbase.com down');
        return coinbase;
      case binanceRequest:
        if (binanceDown) {
          throw const ZecPriceException('data-api.binance.vision down');
        }
        return binance;
      default:
        throw ZecPriceException('no such endpoint: $url');
    }
  }
}
