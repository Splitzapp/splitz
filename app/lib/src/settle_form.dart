/// Turns what a person typed into payment specs. Amounts are read with
/// splitz_host's integer parser at ZEC's 8 decimals; nothing here rounds.
library;

import 'package:splitz_core/splitz_core.dart' show renderAmount;
import 'package:splitz_host/splitz_host.dart' show parseMinorUnits;

import 'ffi/zeconnect_ffi.dart';

/// ZEC has 8 decimal places: 1 ZEC = 100 000 000 zatoshi.
const zecExponent = 8;

/// The specs for [rows] of (address, ZEC amount), or the words for the
/// first row that is not one.
///
/// [public] says whether the person chose to use the address of a row, by
/// its index, although it is public.
(List<PaymentSpec>?, String?) paymentSpecs(
  List<(String, String)> rows, {
  bool Function(int row)? public,
}) {
  if (rows.isEmpty) return (null, 'Add at least one payee.');
  final specs = <PaymentSpec>[];
  for (final (i, (address, amount)) in rows.indexed) {
    final a = address.trim();
    if (a.isEmpty) return (null, 'Payee ${i + 1} has no address.');
    final zat = parseMinorUnits(amount, exponent: zecExponent);
    if (zat == null || zat <= 0) {
      return (null, 'Payee ${i + 1}: "$amount" is not an amount of ZEC.');
    }
    specs.add(PaymentSpec(
      address: a,
      amountZat: zat,
      label: null,
      transparent: public?.call(i) ?? false,
    ));
  }
  return (specs, null);
}

/// [zat] as ZEC text for display.
String zecText(int zat) => '${renderAmount(zat)} ZEC';
