/// Reading text the way every implementation of this protocol reads it.
///
/// A character is a Unicode scalar value (§2.3), U+FEFF included: a byte order
/// mark at the start of a value is content, as it is anywhere else in it.
library;

import 'dart:convert';

/// Decodes [bytes] as UTF-8, keeping every character they encode.
///
/// `dart:convert`'s decoder drops one leading `EF BB BF`; this puts the
/// U+FEFF it encodes back, so a value read here is the value Rust's
/// `String::from_utf8` reads from the same bytes. Malformed input throws a
/// [FormatException], or with [allowMalformed] becomes U+FFFD.
String decodeUtf8(List<int> bytes, {bool allowMalformed = false}) {
  final text = utf8.decode(bytes, allowMalformed: allowMalformed);
  final leadingMark = bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF;
  return leadingMark ? '\uFEFF$text' : text;
}

/// Whether [text] holds nothing but Unicode `White_Space`: the one set every
/// implementation reads as blank, and the set Rust's `char::is_whitespace`
/// tests. U+FEFF is not in it.
bool isWhiteSpaceOnly(String text) => text.runes.every(
      (r) =>
          (r >= 0x09 && r <= 0x0D) ||
          r == 0x20 ||
          r == 0x85 ||
          r == 0xA0 ||
          r == 0x1680 ||
          (r >= 0x2000 && r <= 0x200A) ||
          r == 0x2028 ||
          r == 0x2029 ||
          r == 0x202F ||
          r == 0x205F ||
          r == 0x3000,
    );
