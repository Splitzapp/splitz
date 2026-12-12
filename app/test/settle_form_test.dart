import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/settle_form.dart';

void main() {
  test('amounts read exactly at 8 decimals', () {
    final (specs, why) = paymentSpecs([('a1', '0.29'), ('a2', '1'), ('a3', ' 0.00000001 ')]);
    expect(why, isNull);
    expect(specs!.map((s) => s.amountZat), [29000000, 100000000, 1]);
  });

  test('refused: 9 decimals, zero, negative, empty, words, thousands comma, no address', () {
    for (final (rows, words) in [
      ([('a', '0.000000001')], 'not an amount'),
      ([('a', '0')], 'not an amount'),
      ([('a', '-1')], 'not an amount'),
      ([('a', '')], 'not an amount'),
      ([('a', 'ten')], 'not an amount'),
      ([('a', '1,000')], 'not an amount'),
      ([(' ', '1')], 'no address'),
      (<(String, String)>[], 'at least one'),
      ([('a', '1'), ('b', 'x')], 'Payee 2'),
    ]) {
      final (specs, why) = paymentSpecs(rows);
      expect(specs, isNull, reason: '$rows');
      expect(why, contains(words), reason: '$rows');
    }
  });

  test('decimal comma accepted when not three digits', () {
    expect(paymentSpecs([('a', '1,5')]).$1!.single.amountZat, 150000000);
  });

  test('display', () {
    expect(zecText(150000), '0.0015 ZEC');
    expect(zecText(100000000), '1 ZEC');
  });
}
