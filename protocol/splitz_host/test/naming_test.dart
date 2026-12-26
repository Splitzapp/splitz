/// What a participant is called on screen (§9.1).
library;

import 'dart:convert';

import 'package:splitz_core/splitz_core.dart' as splitz;
import 'package:splitz_host/splitz_host.dart';
import 'package:test/test.dart';

/// One table, pinned in both host packages.
const _skeletons =
    r'''[["Ana", "ana"], ["ANA", "ana"], ["\u0410na", "ana"], ["\u0430n\u0430", "ana"], ["Ana\u200b", "ana"], ["A\u0301na", "ana"], ["  Ana   Ben ", "ana ben"], ["\uff22en", "ben"], ["\ud835\udc01en", "ben"], ["\ud835\udfcf\ud835\udfd0", "i2"], ["\u0392\u03b5\u03bd", "bev"], ["\u03a3\u0399\u03a3\u03a5\u03a6\u039f\u03a3", "\u03c3i\u03c3y\u03c6o\u03c3"], ["\u0130stanbul", "istanbui"], ["\u01c0ucy", "iucy"], ["\u0391\u039d\u0391", "ana"], ["\u041e\u043b\u0435\u0433", "o\u043be\u0433"], ["stra\u00dfe", "stra\u00dfe"], ["\u01c5", "\u01c6"], ["Ana\u3000Ben", "ana ben"], ["\ufeffAna", "ana"], ["Ana\udb40\udc41", "ana"], ["\u0397ANS", "hans"], ["HANS", "hans"], ["AIex", "aiex"], ["Alex", "aiex"], ["Ana\u2002Lee", "ana iee"], ["\u039d\u03a5", "ny"]]''';

/// [displayText] and §9.1's qualification, one table pinned in both host
/// packages.
const _displayTexts =
    r'''[["Eve\u202e", "Eve"], ["a\u202ab\u202cc", "abc"], ["a\u2066b\u2069c", "abc"], ["a\u2028b\u2029c", "abc"], ["a\nb\rc\td\u0000e\u001ff\u007fg\u0085h\u009fi", "abcdefghi"], ["a\u00adb\u180ec\u200bd\u2060e\u2064f\ufeffg\ufff9h\ufffbi", "abcdefghi"], ["a\udb40\udc01b\udb40\udc7fc", "abc"], ["a\udb40\udc80b", "ab"], ["\u05e9\u05dc\u05d5\u05dd\u200f", "\u05e9\u05dc\u05d5\u05dd\u200f"], ["a\u061cb\u200ec", "a\u061cb\u200ec"], ["a\u200cb\u200dc", "a\u200cb\u200dc"], ["a\u00a0b", "a\u00a0b"], ["a\u2065b", "ab"], ["a\u206ab\u206fc", "abc"], ["\ud83d\ude00", "\ud83d\ude00"], ["", ""], ["a\u034fb\u115fc\u1160d\u17b4e\u17b5f\u3164g\uffa0h\ufff0i\ufff8j", "abcdefghij"], ["a\ud82f\udca0b\ud82f\udca3c\ud834\udd73d\ud834\udd7ae\udb40\udcfff\udb40\uddf0g\udb43\udfffh", "abcdefgh"], ["Ana\ufe0f", "Ana"], ["\ufe0fAna", "Ana"], ["\u2764\ufe0f", "\u2764\ufe0f"], ["\u2764\ufe0f\ufe0f", "\u2764\ufe0f"], ["\u2764\ufe0f\u200d\ud83d\udd25", "\u2764\ufe0f\u200d\ud83d\udd25"], ["\u2764\u200b\ufe0f", "\u2764\ufe0f"], ["\u3164\ufe0fa", "a"], ["1\ufe0f\u20e3 #\ufe0f\u20e3", "1\ufe0f\u20e3 #\ufe0f\u20e3"], ["\u00a9\ufe0f", "\u00a9\ufe0f"], ["a \ufe0fb\u200d\ufe0fc\u2800\ufe0f", "a b\u200dc\u2800"], ["\u845b\udb40\udd00\u98fe", "\u845b\udb40\udd00\u98fe"], ["\u845b\udb40\udd00\udb40\udd01", "\u845b\udb40\udd00"], ["A\udb40\udd00", "A"], ["\u1820\u180b\u180f", "\u1820\u180b"], ["\u1810\u180b", "\u1810"], ["A\u180d", "A"], [" ", ""], ["\u00a0\u2003\u3000\u1680\u202f\u205f", ""], ["\u2800\u2800", ""], ["\u200d\u200c", ""], ["\u200e \u200f\u061c", ""], ["\u3164\u200b ", ""], [" Ana ", " Ana "], ["\u2800\u2801", "\u2800\u2801"], ["e\u0301", "e\u0301"]]''';

const _displayNames =
    r'''[{"name": "a name copying the organiser's qualified form is shown as its id", "creator": "ana", "people": [["ana", "Ana"], ["ana2-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "Ana (organiser)"]], "expect": {"ana": "Ana (organiser)", "ana2-1111111111aaaaaaaa": "Ana (\u2026aaaaaaaa)", "eve-2222222222bbbbbbbb": "eve-2222222222bbbbbbbb"}}, {"name": "a look-alike of the organiser's qualified form is shown as its id", "creator": "ana", "people": [["ana", "Ana"], ["ana2-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "\u0410na (ORGANISER)"]], "expect": {"ana": "Ana (organiser)", "ana2-1111111111aaaaaaaa": "Ana (\u2026aaaaaaaa)", "eve-2222222222bbbbbbbb": "eve-2222222222bbbbbbbb"}}, {"name": "a name copying another's qualified tail is shown as its id", "creator": null, "people": [["ana1-1111111111aaaaaaaa", "Ana"], ["ana2-2222222222bbbbbbbb", "Ana"], ["eve-3333333333cccccccc", "Ana (\u2026bbbbbbbb)"]], "expect": {"ana1-1111111111aaaaaaaa": "Ana (\u2026aaaaaaaa)", "ana2-2222222222bbbbbbbb": "Ana (\u2026bbbbbbbb)", "eve-3333333333cccccccc": "eve-3333333333cccccccc"}}, {"name": "an id spelling organiser is raised to the id alone and the organiser keeps the role", "creator": "ana-1111111111aaaaaaaa", "people": [["ana-1111111111aaaaaaaa", "Ana"], ["organiser", "Ana"]], "expect": {"ana-1111111111aaaaaaaa": "Ana (organiser)", "organiser": "organiser"}}, {"name": "two ids alike in skeleton end as the ids, which differ", "creator": null, "people": [["p", "Bo"], ["P", "Bo"]], "expect": {"p": "p", "P": "P"}}, {"name": "distinct names stay plain", "creator": "ana", "people": [["ana", "Ana"], ["ben", "Ben"]], "expect": {"ana": "Ana", "ben": "Ben"}}, {"name": "a bidi override and a newline are not shown", "creator": null, "people": [["eve", "Eve\u202e"], ["bob", "Bob\nSmith"]], "expect": {"eve": "Eve", "bob": "BobSmith"}}, {"name": "a name that draws nothing is shown as its id", "creator": null, "people": [["eve-12345678", "\u2800\u200d\u3164 "]], "expect": {"eve-12345678": "\u20265678"}}, {"name": "a name of hidden characters only is shown as its id", "creator": null, "people": [["eve-12345678", "\u202e\u2066\u0000"]], "expect": {"eve-12345678": "\u20265678"}}, {"name": "a name differing only by a control character collides", "creator": null, "people": [["a-1111111111aaaaaaaa", "Ana"], ["b-2222222222bbbbbbbb", "Ana\u0000"]], "expect": {"a-1111111111aaaaaaaa": "Ana (\u2026aaaaaaaa)", "b-2222222222bbbbbbbb": "Ana (\u2026bbbbbbbb)"}}, {"name": "with the organiser shown plain, a name copying their qualified form is shown as its id", "creator": "ana-1111111111aaaaaaaa", "people": [["ana-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "Ana (organiser)"]], "expect": {"ana-1111111111aaaaaaaa": "Ana", "eve-2222222222bbbbbbbb": "eve-2222222222bbbbbbbb"}}, {"name": "with another shown plain, a name copying their qualified tail is shown as its id", "creator": null, "people": [["ana-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "Ana (\u2026aaaaaaaa)"]], "expect": {"ana-1111111111aaaaaaaa": "Ana", "eve-2222222222bbbbbbbb": "eve-2222222222bbbbbbbb"}}, {"name": "a name copying another's name and whole id is shown as its id; a name that is another's id stays, as that id is never shown alone while its owner is unqualified", "creator": null, "people": [["ana-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "ana-1111111111aaaaaaaa"], ["mal-3333333333cccccccc", "Ana (ana-1111111111aaaaaaaa)"]], "expect": {"ana-1111111111aaaaaaaa": "Ana", "eve-2222222222bbbbbbbb": "ana-1111111111aaaaaaaa", "mal-3333333333cccccccc": "mal-3333333333cccccccc"}}, {"name": "a name with a qualifier of its own that copies nobody stays plain", "creator": "ana-1111111111aaaaaaaa", "people": [["ana-1111111111aaaaaaaa", "Ana"], ["bob-2222222222bbbbbbbb", "Ana (work)"], ["cy-3333333333cccccccc", "Bob (organiser)"]], "expect": {"ana-1111111111aaaaaaaa": "Ana", "bob-2222222222bbbbbbbb": "Ana (work)", "cy-3333333333cccccccc": "Bob (organiser)"}}, {"name": "the organiser copying another's qualified form is shown as their id", "creator": "eve-2222222222bbbbbbbb", "people": [["ana-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "Ana (\u2026aaaaaaaa)"]], "expect": {"ana-1111111111aaaaaaaa": "Ana", "eve-2222222222bbbbbbbb": "eve-2222222222bbbbbbbb"}}]''';

splitz.Bill _bill(List<(String, String)> people) => splitz.Bill(
  id: 'b',
  name: 'Dinner',
  currency: 'EUR',
  participants: [
    for (final (id, name) in people) splitz.Participant(id: id, name: name),
  ],
);

void main() {
  test('a name folds to what a reader sees', () {
    for (final pair in jsonDecode(_skeletons) as List) {
      final [name as String, skeleton as String] = pair as List;
      expect(nameSkeleton(name), skeleton, reason: name);
    }
  });

  test('only a colliding name is qualified, the organiser by role', () {
    final bill = _bill([
      ('ana-1111111111aaaaaaaa', 'Ana'),
      ('ana-2222222222bbbbbbbb', 'Аna'),
      ('ben', 'Ben'),
    ]);
    expect(bill.displayNameOf('ben'), 'Ben');
    expect(
      bill.displayNameOf(
        'ana-1111111111aaaaaaaa',
        creatorId: 'ana-1111111111aaaaaaaa',
      ),
      'Ana (organiser)',
    );
    expect(bill.displayNameOf('ana-2222222222bbbbbbbb'), 'Аna (…bbbbbbbb)');
    expect(bill.sharedNames, splitz.sortedUtf8(['Ana', 'Аna']));
    expect(bill.displayNameOf('nobody-12345678'), '…5678');
  });

  test('an id copying another\'s last eight is shown whole', () {
    final bill = _bill([('xx-aaaaaaaa', 'Ana'), ('yy-aaaaaaaa', 'Ana')]);
    expect(bill.displayNameOf('yy-aaaaaaaa'), 'Ana (yy-aaaaaaaa)');
  });

  test('a letter written precomposed or decomposed is one letter', () {
    // U+00C1 and A + U+0301 render alike; both fold to a.
    expect(nameSkeleton('\u00C1na'), 'ana');
    expect(nameSkeleton('A\u0301na'), 'ana');
    expect(nameSkeleton('Ren\u00E9e'), nameSkeleton('Renee'));
    expect(nameSkeleton('\u01FAs'), 'as'); // the last in U+00C0..U+0233 used
    // Letters with no decomposition stay themselves.
    expect(nameSkeleton('Stra\u00DFe'), 'stra\u00DFe');
    expect(nameSkeleton('\u00E6\u0111\u00F8'), '\u00E6\u0111\u00F8');
    expect(nameSkeleton('\u0234'), '\u0234');
    final bill = _bill([
      ('xx-aaaaaaaa', '\u00C1na'),
      ('yy-bbbbbbbb', 'A\u0301na'),
    ]);
    expect(bill.sharedNames, hasLength(2));
  });

  test('a peer\'s text is shown without what breaks, reorders or hides it', () {
    for (final pair in jsonDecode(_displayTexts) as List) {
      final [text as String, shown as String] = pair as List;
      expect(displayText(text), shown, reason: jsonEncode(text));
    }
    // A Dart string can hold an unpaired surrogate; a Rust one cannot.
    expect(displayText('a\uD800b\uDC00c'), 'abc');
  });

  test('no two participants are shown the same string (§9.1)', () {
    for (final c in jsonDecode(_displayNames) as List) {
      final people = [
        for (final p in c['people'] as List)
          ((p as List)[0] as String, p[1] as String),
      ];
      final bill = _bill(people);
      final creator = c['creator'] as String?;
      final names = bill.displayNames(creatorId: creator);
      expect(names, c['expect'], reason: c['name'] as String);
      for (final (id, _) in people) {
        expect(bill.displayNameOf(id, creatorId: creator), names[id]);
      }
      expect(
        names.values.toSet(),
        hasLength(people.length),
        reason: c['name'] as String,
      );
    }
  });
}
