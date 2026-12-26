// paymentLabel against CONNECT §6.2 rule 8: 1..=96 bytes of UTF-8, no Cc
// character, no bidi embedding, override or isolate. Each output is also
// handed to the real core in bill_settle_test.dart, which refuses a label
// that breaks the rule.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_core/splitz_core.dart' as protocol;

int bytes(String s) => utf8.encode(s).length;

void main() {
  test('honest names pass unchanged', () {
    for (final n in ['Bob', 'Zoë 李', 'Ana-María O\'Neil', '😀 party']) {
      expect(paymentLabel(n), n);
    }
  });

  test('a bidi override, embedding or isolate is removed', () {
    for (final c in [0x202a, 0x202b, 0x202c, 0x202d, 0x202e, 0x2066, 0x2067, 0x2068, 0x2069]) {
      expect(paymentLabel('Bob${String.fromCharCode(c)}evil'), 'Bobevil',
          reason: 'U+${c.toRadixString(16)}');
    }
    // the ignorable characters between and after them go too
    expect(paymentLabel('a\u2065b\u206Ac'), 'abc');
  });

  test('a line or paragraph separator and every invisible character of rule 8 are removed', () {
    for (final c in [
      0x2028, 0x2029, 0xad, 0x180e, 0x200b, 0x2060, 0x2061, 0x2062, 0x2063, 0x2064, //
      0xfeff, 0xfff9, 0xfffa, 0xfffb, 0xe0000, 0xe0041, 0xe007f, 0xe0080, //
      0x034f, 0x115f, 0x3164, 0xffa0, 0xfff0, 0x1bca0, 0x1d173, 0xfe0f, 0xe0100, 0xe01f0,
    ]) {
      expect(paymentLabel('Bob${String.fromCharCode(c)}evil'), 'Bobevil',
          reason: 'U+${c.toRadixString(16)}');
    }
    // the bidi marks and joiners rule 8 allows stay
    for (final c in [0x061c, 0x200e, 0x200f, 0x200c, 0x200d, 0xfffc]) {
      final kept = 'Bob${String.fromCharCode(c)}evil';
      expect(paymentLabel(kept), kept, reason: 'U+${c.toRadixString(16)}');
    }
    // nothing left but barred characters: no label
    expect(paymentLabel('\u200b\ufeff\u2029'), isNull);
  });

  test('C0 and C1 control characters are removed; U+00A0 stays', () {
    expect(paymentLabel('a\u0000b\tc\nd\u001Fe\u007Ff\u0080g\u009Fh'), 'abcdefgh');
    expect(paymentLabel('a\u00A0b'), 'a\u00A0b');
  });

  test('an unpaired surrogate is removed, a pair is kept', () {
    expect(paymentLabel('a\uD800b'), 'ab');
    expect(paymentLabel('a\uDC00b'), 'ab');
    expect(paymentLabel('a\u{1F600}b'), 'a\u{1F600}b');
  });

  test('cut to 96 bytes at a character boundary', () {
    expect(maxLabelBytes, 96);
    final ninetySix = 'é' * 48;
    expect(bytes(ninetySix), 96);
    expect(paymentLabel(ninetySix), ninetySix);
    expect(paymentLabel('${'é' * 48}x'), ninetySix);
    // 1 + 2×48 = 97: the last é does not fit
    final odd = paymentLabel('a${'é' * 48}')!;
    expect(odd, 'a${'é' * 47}');
    expect(bytes(odd), 95);
    // three-byte and four-byte characters
    expect(bytes(paymentLabel('李' * 40)!), 96);
    expect(paymentLabel('李' * 40), '李' * 32);
    expect(paymentLabel('😀' * 25), '😀' * 24);
    expect(bytes(paymentLabel('a${'😀' * 24}')!), 93);
    for (final n in ['a' * 200, 'é' * 100, '李' * 100, '😀' * 100]) {
      final l = paymentLabel(n)!;
      expect(bytes(l), lessThanOrEqualTo(96));
      expect(utf8.decode(utf8.encode(l)), l, reason: 'whole characters only');
    }
  });

  test('a name with nothing left is no label', () {
    expect(paymentLabel(''), isNull);
    expect(paymentLabel('\u202E\u0007'), isNull);
    expect(paymentLabel('\u2800\u3164\u200d '), isNull);
    // blank up to the cut: 96 spaces, then a letter that does not fit
    expect(paymentLabel('${' ' * 96}A'), isNull);
    expect(paymentLabel('${' ' * 95}A'), '${' ' * 95}A');
  });

  test('a variation selector stays with the emoji or ideograph it varies', () {
    for (final n in ['Bo \u2764\ufe0f', '1\ufe0f\u20e3', '\u8fbb\u{E0101}']) {
      expect(paymentLabel(n), n);
    }
    expect(paymentLabel('Bo\ufe0f'), 'Bo');
    // the cut takes the selector and leaves its base
    expect(paymentLabel('${'a' * 93}\u2764\ufe0f'), '${'a' * 93}\u2764');
  });

  group('payeeLabel', () {
    protocol.Bill bill(List<(String, String)> people) => protocol.Bill(
          id: 'b',
          name: 'Trip',
          currency: 'USD',
          participants: [for (final (id, name) in people) protocol.Participant(id: id, name: name)],
        );

    test('two names alike for 96 bytes keep different labels, each within the bound', () {
      for (final long in ['A' * 94, 'A' * 200, '李' * 40, '😀' * 30]) {
        final b = bill([('one-1111111111aaaaaaaa', long), ('two-2222222222bbbbbbbb', long)]);
        final one = payeeLabel(b, 'one-1111111111aaaaaaaa')!;
        final two = payeeLabel(b, 'two-2222222222bbbbbbbb')!;
        expect(one, isNot(two), reason: long);
        expect(bytes(one), lessThanOrEqualTo(maxLabelBytes));
        expect(bytes(two), lessThanOrEqualTo(maxLabelBytes));
        expect(one, endsWith(' (…aaaaaaaa)'));
      }
      // one past the bound: 95 bytes plus the qualifier differ, cut or not
      final b = bill([('one-1111111111aaaaaaaa', '${'A' * 95}x'), ('two-2222222222bbbbbbbb', '${'A' * 95}y')]);
      expect(payeeLabel(b, 'one-1111111111aaaaaaaa'), isNot(payeeLabel(b, 'two-2222222222bbbbbbbb')));
    });

    test('a name within the bound is its shown name, qualified only on a collision', () {
      final b = bill([('ana-1111111111aaaaaaaa', 'Ana'), ('bob-2222222222bbbbbbbb', 'Bob\u202e')]);
      expect(payeeLabel(b, 'ana-1111111111aaaaaaaa'), 'Ana');
      expect(payeeLabel(b, 'bob-2222222222bbbbbbbb'), 'Bob');
      final exact = bill([('x-1111111111aaaaaaaa', 'B' * 96)]);
      expect(payeeLabel(exact, 'x-1111111111aaaaaaaa'), 'B' * 96);
      final twin = bill([('ana-1111111111aaaaaaaa', 'Ana'), ('an2-2222222222bbbbbbbb', 'Ana')]);
      expect(payeeLabel(twin, 'ana-1111111111aaaaaaaa'), 'Ana (…aaaaaaaa)');
    });
  });
}
