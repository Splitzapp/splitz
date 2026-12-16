import 'package:splitz_core/splitz_core.dart';
import 'package:test/test.dart';

/// Every code point [decodeUtf8] reads from [bytes].
List<int> runes(List<int> bytes, {bool allowMalformed = false}) =>
    decodeUtf8(bytes, allowMalformed: allowMalformed).runes.toList();

void main() {
  group('decodeUtf8 keeps every character (§2.3)', () {
    test('a leading byte order mark is a character', () {
      expect(runes([0xEF, 0xBB, 0xBF, 0x41]), [0xFEFF, 0x41]);
    });

    test('alone, twice, or before malformed bytes', () {
      expect(runes([0xEF, 0xBB, 0xBF]), [0xFEFF]);
      expect(runes([0xEF, 0xBB, 0xBF, 0xEF, 0xBB, 0xBF, 0x41]),
          [0xFEFF, 0xFEFF, 0x41]);
      expect(runes([0xEF, 0xBB, 0xBF, 0xFF], allowMalformed: true),
          [0xFEFF, 0xFFFD]);
      expect(() => decodeUtf8([0xEF, 0xBB, 0xBF, 0xFF]),
          throwsA(isA<FormatException>()));
      // Two bytes of the mark are not the mark.
      expect(runes([0xEF, 0xBB, 0x41], allowMalformed: true), [0xFFFD, 0x41]);
    });

    test('text without a leading mark reads as utf8 reads it', () {
      expect(runes([]), <int>[]);
      expect(runes([0x41, 0xEF, 0xBB, 0xBF]), [0x41, 0xFEFF]);
      expect(runes([0xC3, 0xA9]), [0xE9]);
    });
  });
}
