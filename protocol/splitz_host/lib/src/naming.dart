/// What a participant is called on screen, and which names a reader cannot
/// tell apart (§9.1).
///
/// A display name is chosen by whoever joins and can be chosen twice, or
/// chosen to pass as somebody already on the bill. A collision cannot move
/// money; it can make the record of who did what unreadable. Every wallet
/// qualifies the same names the same way, so one bill reads alike on each.
library;

import 'dart:math' show min;

import 'package:splitz_core/splitz_core.dart' as splitz;

extension BillNaming on splitz.Bill {
  /// A participant's name as shown (§9.1): [displayText] of their name, made
  /// unambiguous when another participant's shown name has the same
  /// skeleton. An id not on the bill is shown by its last four characters.
  ///
  /// A display name is chosen by whoever joins and can be chosen twice — by two
  /// friends both called Ana, or by somebody who read the invite and picked a
  /// name already on the bill, or picked another's qualified form such as
  /// "Ana (organiser)". A collision cannot move money. What it can do is
  /// make the record of who did what unreadable, which is where the record's
  /// whole value is.
  ///
  /// Only a colliding name is qualified, so the ordinary case stays plain.
  String displayNameOf(String id, {String? creatorId}) {
    if (participant(id) == null) return shortId(id);
    return displayNames(creatorId: creatorId)[id]!;
  }

  /// Every participant's shown name, by id: §9.1's qualification run over
  /// the whole bill, so no two participants are shown the same string.
  ///
  /// Each participant starts at level 0 and is shown at their level as:
  /// 0, the name; 1, the name and, in parentheses, "organiser" for
  /// [creatorId] or [shortId] of eight characters for anybody else; 2, the
  /// name and the whole id in parentheses; 3, the id alone. The name is
  /// [displayText] of the participant's name, or [shortId] of four
  /// characters when that is empty. A participant whose name has the
  /// [nameSkeleton] of another's form at level 1 or 2 starts at level 3,
  /// so a name copying a qualified form such as "Ana (organiser)" shows the
  /// copier's id and the one copied keeps their plain name. Then, while any
  /// two shown names share a
  /// [nameSkeleton], each group sharing one raises by one those of its
  /// members below level 3 that are at the lowest level among them — never
  /// [creatorId] above level 0 while another member is below level 3, so a
  /// name copying the organiser's is raised past it — until every member of
  /// every such group is at level 3. Ids are unique on a bill, so the shown
  /// strings are then pairwise distinct.
  Map<String, String> displayNames({String? creatorId}) {
    final ids = [for (final p in participants) p.id];
    final names = {
      for (final p in participants)
        p.id: switch (displayText(p.name)) {
          '' => shortId(p.id),
          final shown => shown,
        },
    };
    final level = {for (final id in ids) id: 0};
    String form(String id, int at) => switch (at) {
      0 => names[id]!,
      1 =>
        '${names[id]!} (${id == creatorId ? 'organiser' : shortId(id, length: 8)})',
      2 => '${names[id]!} ($id)',
      _ => id,
    };
    String shown(String id) => form(id, level[id]!);
    final qualified = <String, Set<String>>{};
    for (final id in ids) {
      for (final at in const [1, 2]) {
        (qualified[nameSkeleton(form(id, at))] ??= {}).add(id);
      }
    }
    for (final id in ids) {
      final owners = qualified[nameSkeleton(names[id]!)];
      if (owners != null && owners.any((owner) => owner != id)) level[id] = 3;
    }
    while (true) {
      final groups = <String, List<String>>{};
      for (final id in ids) {
        (groups[nameSkeleton(shown(id))] ??= []).add(id);
      }
      final raise = <String>[];
      for (final group in groups.values) {
        if (group.length < 2) continue;
        // The organiser keeps their qualified form while anybody they
        // collide with can still be raised.
        final spared =
            group.contains(creatorId) &&
            level[creatorId]! > 0 &&
            group.any((id) => id != creatorId && level[id]! < 3);
        final candidates = [
          for (final id in group)
            if (level[id]! < 3 && !(spared && id == creatorId)) id,
        ];
        if (candidates.isEmpty) continue;
        final lowest = candidates.map((id) => level[id]!).reduce(min);
        raise.addAll(candidates.where((id) => level[id] == lowest));
      }
      if (raise.isEmpty) break;
      for (final id in raise) {
        level[id] = level[id]! + 1;
      }
    }
    return {for (final id in ids) id: shown(id)};
  }

  /// Every display name more than one participant answers to, in order,
  /// each as [displayText] shows it.
  ///
  /// Two names count as one when a reader cannot tell them apart: see
  /// [nameSkeleton].
  List<String> get sharedNames {
    final first = <String, String>{};
    final shared = <String>{};
    for (final p in participants) {
      final name = displayText(p.name);
      if (name.isEmpty) continue;
      final skeleton = nameSkeleton(name);
      final held = first[skeleton];
      if (held == null) {
        first[skeleton] = name;
      } else {
        shared
          ..add(held)
          ..add(name);
      }
    }
    // §2.3's order, so every implementation lists them alike.
    return splitz.sortedUtf8(shared);
  }

  /// The tail of an id, for a reader who needs to tell two apart: its last
  /// [length] characters, counted as Unicode scalar values (§2.3), or the
  /// whole id when that is hardly longer.
  static String shortId(String id, {int length = 4}) {
    final runes = id.runes.toList();
    if (runes.length <= length + 2) return id;
    return '…${String.fromCharCodes(runes.sublist(runes.length - length))}';
  }
}

/// [text], written by a peer, as a host shows it (§9.1): without the
/// characters zeconnect CONNECT §6.2 rule 8 bars, which break, reorder or hide
/// text on screen, and without unpaired surrogates. A variation selector stays
/// only directly after a character of its bases in what is shown. Text that
/// is then blank, holding nothing that draws, is shown as none: the result is
/// empty. So a name shown here, when it is not empty, is one a wallet accepts
/// as a payment label. Bidi marks (U+061C, U+200E, U+200F) and U+200C, U+200D
/// are kept: right-to-left text, scripts and emoji sequences use them.
String displayText(String text) {
  final out = StringBuffer();
  int? before;
  var drawn = false;
  for (final r in text.runes) {
    if (_hidden(r)) continue;
    if (_variationSelector(r) && !(before != null && _varies(before, r)))
      continue;
    out.writeCharCode(r);
    before = r;
    drawn = drawn || !_blank(r);
  }
  return drawn ? out.toString() : '';
}

/// Barred wherever it stands (rule 8), or an unpaired surrogate.
bool _hidden(int r) =>
    r <= 0x1F ||
    (r >= 0x7F && r <= 0x9F) ||
    r == 0xAD ||
    r == 0x34F ||
    (r >= 0x115F && r <= 0x1160) ||
    (r >= 0x17B4 && r <= 0x17B5) ||
    r == 0x180E ||
    r == 0x200B ||
    (r >= 0x2028 && r <= 0x202E) ||
    (r >= 0x2060 && r <= 0x206F) ||
    r == 0x3164 ||
    (r >= 0xD800 && r <= 0xDFFF) ||
    r == 0xFEFF ||
    r == 0xFFA0 ||
    (r >= 0xFFF0 && r <= 0xFFFB) ||
    (r >= 0x1BCA0 && r <= 0x1BCA3) ||
    (r >= 0x1D173 && r <= 0x1D17A) ||
    (r >= 0xE0000 && r <= 0xE00FF) ||
    (r >= 0xE01F0 && r <= 0xE0FFF);

bool _variationSelector(int r) =>
    (r >= 0x180B && r <= 0x180D) ||
    r == 0x180F ||
    (r >= 0xFE00 && r <= 0xFE0F) ||
    (r >= 0xE0100 && r <= 0xE01EF);

/// Whether [base] is one of the bases rule 8 lists for [selector].
bool _varies(int base, int selector) {
  if (selector <= 0x180F) return base >= 0x1820 && base <= 0x18AA;
  if (selector <= 0xFE0F) {
    return base == 0x23 ||
        base == 0x2A ||
        (base >= 0x30 && base <= 0x39) ||
        base == 0xA9 ||
        base == 0xAE ||
        (base >= 0x1000 && !_blank(base) && !_variationSelector(base));
  }
  return (base >= 0x3400 && base <= 0x4DBF) ||
      (base >= 0x4E00 && base <= 0x9FFF) ||
      (base >= 0xFA0E && base <= 0xFA29) ||
      (base >= 0x20000 && base <= 0x3FFFF);
}

/// Draws nothing by itself (rule 8): a space, the empty Braille pattern, a
/// bidi mark or a joiner.
bool _blank(int r) =>
    r == 0x20 ||
    r == 0xA0 ||
    r == 0x61C ||
    r == 0x1680 ||
    (r >= 0x2000 && r <= 0x200A) ||
    (r >= 0x200C && r <= 0x200F) ||
    r == 0x202F ||
    r == 0x205F ||
    r == 0x2800 ||
    r == 0x3000;

/// [name] as a reader sees it, for telling whether two names can be told apart.
///
/// Case folded within [_caseFolded] — Latin, Greek, Cyrillic, Armenian and Latin
/// Extended Additional, less the few pairs encoded after the rest — and
/// nowhere else, so every implementation folds a name alike whatever Unicode
/// version its library carries; invisible format characters and combining
/// marks removed; runs
/// of space collapsed; and the Cyrillic and Greek letters that render as Latin
/// ones mapped to them. A look-alike chosen to pass as somebody already on the
/// bill then collides with them, and both are qualified. Not every confusable
/// Unicode knows: the common ones a name would be forged with.
String nameSkeleton(String name) {
  final out = StringBuffer();
  var space = false;
  final folded = [
    for (final r in name.runes)
      if (_capitalLookAlike[r] case final latin?)
        latin
      else if (_caseFolded.any((range) => r >= range.$1 && r <= range.$2))
        ...String.fromCharCode(r).toLowerCase().runes
      else
        r,
  ];
  for (final rune in folded) {
    if (_invisible(rune) || _combining(rune)) continue;
    if (_whiteSpace(rune)) {
      space = out.isNotEmpty;
      continue;
    }
    if (space) {
      out.write(' ');
      space = false;
    }
    out.writeCharCode(_lookAlike(rune));
  }
  return out.toString();
}

/// The code points [nameSkeleton] lower-cases, as inclusive ranges.
const List<(int, int)> _caseFolded = [
  (0x0000, 0x024F),
  (0x0370, 0x037E),
  (0x0380, 0x0523),
  (0x0531, 0x0556),
  (0x1E00, 0x1FFF),
];

bool _invisible(int r) =>
    r == 0xAD ||
    r == 0x34F ||
    r == 0x61C ||
    (r >= 0x115F && r <= 0x1160) ||
    (r >= 0x17B4 && r <= 0x17B5) ||
    (r >= 0x180B && r <= 0x180F) ||
    (r >= 0x200B && r <= 0x200F) ||
    (r >= 0x202A && r <= 0x202E) ||
    (r >= 0x2060 && r <= 0x206F) ||
    r == 0x3164 ||
    (r >= 0xFE00 && r <= 0xFE0F) ||
    r == 0xFEFF ||
    r == 0xFFA0 ||
    (r >= 0xE0000 && r <= 0xE0FFF);

bool _combining(int r) =>
    (r >= 0x300 && r <= 0x36F) ||
    (r >= 0x1AB0 && r <= 0x1AFF) ||
    (r >= 0x1DC0 && r <= 0x1DFF) ||
    (r >= 0x20D0 && r <= 0x20FF) ||
    (r >= 0xFE20 && r <= 0xFE2F);

/// Unicode's White_Space property: every one is a gap between words.
bool _whiteSpace(int r) =>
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
    r == 0x3000;

/// Greek and Cyrillic capitals that render as a Latin capital, mapped before
/// case folding: folded first, Ν and Υ become ν and υ, which render as v and
/// u, and the capital that reads as N or Y would escape the comparison.
const Map<int, int> _capitalLookAlike = {
  0x391: 0x61, // Α
  0x392: 0x62, // Β
  0x395: 0x65, // Ε
  0x396: 0x7A, // Ζ
  0x397: 0x68, // Η
  0x399: 0x69, // Ι
  0x39A: 0x6B, // Κ
  0x39C: 0x6D, // Μ
  0x39D: 0x6E, // Ν
  0x39F: 0x6F, // Ο
  0x3A1: 0x70, // Ρ
  0x3A4: 0x74, // Τ
  0x3A5: 0x79, // Υ
  0x3A7: 0x78, // Χ
  0x405: 0x73, // Ѕ
  0x406: 0x69, // І
  0x408: 0x6A, // Ј
  0x410: 0x61, // А
  0x412: 0x62, // В
  0x415: 0x65, // Е
  0x41A: 0x6B, // К
  0x41C: 0x6D, // М
  0x41D: 0x68, // Н
  0x41E: 0x6F, // О
  0x420: 0x70, // Р
  0x421: 0x63, // С
  0x422: 0x74, // Т
  0x423: 0x79, // У
  0x425: 0x78, // Х
};

/// Lower-case Cyrillic and Greek letters that render as a Latin one.
const Map<int, int> _latinLookAlike = {
  0x430: 0x61, // а
  0x432: 0x62, // в, read as a small-caps b
  0x435: 0x65, // е
  0x456: 0x69, // і
  0x458: 0x6A, // ј
  0x43A: 0x6B, // к
  0x43C: 0x6D, // м
  0x43D: 0x68, // н
  0x43E: 0x6F, // о
  0x440: 0x70, // р
  0x441: 0x63, // с
  0x442: 0x74, // т
  0x443: 0x79, // у
  0x445: 0x78, // х
  0x455: 0x73, // ѕ
  0x4CF: 0x69, // ӏ
  0x3B1: 0x61, // α
  0x3B5: 0x65, // ε
  0x3B9: 0x69, // ι
  0x3BA: 0x6B, // κ
  0x3BD: 0x76, // ν
  0x3BF: 0x6F, // ο
  0x3C1: 0x70, // ρ
  0x3C4: 0x74, // τ
  0x3C5: 0x75, // υ
  0x3C7: 0x78, // χ
  0x131: 0x69, // ı
  0x1C0: 0x69, // ǀ
  0x6C: 0x69, // l, which a sans-serif capital I renders as
  0x31: 0x69, // 1, likewise
  0x251: 0x61, // ɑ
  0x261: 0x67, // ɡ
  0x269: 0x69, // ɩ
};

/// The Latin letters U+00C0..=U+0233 that decompose to a plain letter and
/// combining marks, folded to that letter: index `r - 0xC0`, `.` where none.
/// The decomposed spelling of the same letter loses its marks in
/// [_combining], so both spellings of one name meet.
const String _precomposedBase =
    'aaaaaa.ceeeeiiii.nooooo..uuuuy..aaaaaa.ceeeeiiii.nooooo..uuuuy'
    '.yaaaaaaccccccccdd..eeeeeeeeeegggggggghh..iiiiiiiii...jjkk.lll'
    'lll....nnnnnn...oooooo..rrrrrrsssssssstttt..uuuuuuuuuuuuwwyyyz'
    'zzzzz.................................oo.............uu.......'
    '.....................aaiioouuuuuuuuuu.aaaa....ggkkoooo..j...gg'
    '..nnaa....aaaaeeeeiiiioooorrrruuuusstt..hh......aaeeooooooooyy';

/// [rune] as the plain letter or digit it renders as, when it is one.
///
/// Fullwidth forms are ASCII at another width; the mathematical alphanumerics
/// (bold, italic, script, fraktur, double-struck, sans-serif, monospace) are
/// letters in runs of 52, capitals then small, and digits in runs of 10.
int _lookAlike(int rune) {
  var r = rune;
  if (r >= 0xFF01 && r <= 0xFF5E) {
    r -= 0xFEE0;
  } else if (r >= 0x1D400 && r <= 0x1D6A3) {
    final i = (r - 0x1D400) % 52;
    r = 0x61 + (i < 26 ? i : i - 26);
  } else if (r >= 0x1D7CE && r <= 0x1D7FF) {
    r = 0x30 + (r - 0x1D7CE) % 10;
  }
  if (r >= 0x41 && r <= 0x5A) r += 0x20;
  if (r >= 0xC0 && r < 0xC0 + _precomposedBase.length) {
    final base = _precomposedBase.codeUnitAt(r - 0xC0);
    if (base != 0x2E) r = base;
  }
  return _latinLookAlike[r] ?? r;
}
