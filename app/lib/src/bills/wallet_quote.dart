/// What a debt comes to in the asset it is paid in, and what the wallet's
/// swap delivers of it (zeconnect SWAP §2 `owed`, `quoted`). Decimal strings
/// throughout: digits are compared and subtracted as integers.
library;

import 'dart:convert';

import 'package:splitz_core/splitz_core.dart' show ExchangeRate;
import 'package:splitz_host/splitz_host.dart' show rateFigure;

/// A SWAP §2 amount: digits with no leading zero before another digit, then
/// optionally `.` and digits.
final _amountShape = RegExp(r'^(0|[1-9][0-9]*)(?:\.([0-9]+))?$');

/// [minor] units of [currency] as USDC owed, in whole units: `1234` USD is
/// `12.34`, a dollar owed being one USDC. Empty for any other currency: the
/// bill then says what the debt is worth in ZEC and not in dollars.
String usdcOwed(int minor, String currency) => currency == 'USD' && minor > 0
    ? rateFigure(ExchangeRate(currency: currency, minorUnitsPerZec: minor, at: ''))
    : '';

/// The [owed] and [quoted] of one swap, as sent; either is empty when unknown.
class WalletQuote {
  const WalletQuote(this.owed, this.quoted);
  final String owed;
  final String quoted;

  /// How much less than [owed] the quote delivers, or null when it delivers
  /// all of it or either amount is not known.
  String? get shortBy {
    final a = _amountShape.firstMatch(owed), b = _amountShape.firstMatch(quoted);
    if (a == null || b == null) return null;
    final (af, bf) = (a[2] ?? '', b[2] ?? '');
    final places = af.length > bf.length ? af.length : bf.length;
    BigInt scaled(Match m, String fraction) =>
        BigInt.parse('${m[1]}${fraction.padRight(places, '0')}');
    final gap = scaled(a, af) - scaled(b, bf);
    if (gap <= BigInt.zero) return null;
    final digits = '$gap'.padLeft(places + 1, '0');
    final cut = digits.length - places;
    final fraction = digits.substring(cut).replaceFirst(RegExp(r'0+$'), '');
    return fraction.isEmpty ? digits.substring(0, cut) : '${digits.substring(0, cut)}.$fraction';
  }

  String encode() => jsonEncode({'owed': owed, 'quoted': quoted});

  static WalletQuote? decode(String raw) {
    try {
      final m = jsonDecode(raw);
      if (m is! Map || m['owed'] is! String || m['quoted'] is! String) return null;
      return WalletQuote(m['owed'] as String, m['quoted'] as String);
    } on FormatException {
      return null;
    }
  }
}
