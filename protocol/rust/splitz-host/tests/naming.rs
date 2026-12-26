//! What a participant is called on screen (§9.1).

use std::collections::BTreeSet;

use splitz_core::{Bill, Participant};
use splitz_host::{display_name_of, display_names, display_text, name_skeleton, shared_names};

/// One table, pinned in both host packages.
const SKELETONS: &str = r#"[["Ana", "ana"], ["ANA", "ana"], ["\u0410na", "ana"], ["\u0430n\u0430", "ana"], ["Ana\u200b", "ana"], ["A\u0301na", "ana"], ["  Ana   Ben ", "ana ben"], ["\uff22en", "ben"], ["\ud835\udc01en", "ben"], ["\ud835\udfcf\ud835\udfd0", "i2"], ["\u0392\u03b5\u03bd", "bev"], ["\u03a3\u0399\u03a3\u03a5\u03a6\u039f\u03a3", "\u03c3i\u03c3y\u03c6o\u03c3"], ["\u0130stanbul", "istanbui"], ["\u01c0ucy", "iucy"], ["\u0391\u039d\u0391", "ana"], ["\u041e\u043b\u0435\u0433", "o\u043be\u0433"], ["stra\u00dfe", "stra\u00dfe"], ["\u01c5", "\u01c6"], ["Ana\u3000Ben", "ana ben"], ["\ufeffAna", "ana"], ["Ana\udb40\udc41", "ana"], ["\u0397ANS", "hans"], ["HANS", "hans"], ["AIex", "aiex"], ["Alex", "aiex"], ["Ana\u2002Lee", "ana iee"], ["\u039d\u03a5", "ny"]]"#;

/// `display_text` and §9.1's qualification, one table pinned in both host
/// packages.
const DISPLAY_TEXTS: &str = r#"[["Eve\u202e", "Eve"], ["a\u202ab\u202cc", "abc"], ["a\u2066b\u2069c", "abc"], ["a\u2028b\u2029c", "abc"], ["a\nb\rc\td\u0000e\u001ff\u007fg\u0085h\u009fi", "abcdefghi"], ["a\u00adb\u180ec\u200bd\u2060e\u2064f\ufeffg\ufff9h\ufffbi", "abcdefghi"], ["a\udb40\udc01b\udb40\udc7fc", "abc"], ["a\udb40\udc80b", "ab"], ["\u05e9\u05dc\u05d5\u05dd\u200f", "\u05e9\u05dc\u05d5\u05dd\u200f"], ["a\u061cb\u200ec", "a\u061cb\u200ec"], ["a\u200cb\u200dc", "a\u200cb\u200dc"], ["a\u00a0b", "a\u00a0b"], ["a\u2065b", "ab"], ["a\u206ab\u206fc", "abc"], ["\ud83d\ude00", "\ud83d\ude00"], ["", ""], ["a\u034fb\u115fc\u1160d\u17b4e\u17b5f\u3164g\uffa0h\ufff0i\ufff8j", "abcdefghij"], ["a\ud82f\udca0b\ud82f\udca3c\ud834\udd73d\ud834\udd7ae\udb40\udcfff\udb40\uddf0g\udb43\udfffh", "abcdefgh"], ["Ana\ufe0f", "Ana"], ["\ufe0fAna", "Ana"], ["\u2764\ufe0f", "\u2764\ufe0f"], ["\u2764\ufe0f\ufe0f", "\u2764\ufe0f"], ["\u2764\ufe0f\u200d\ud83d\udd25", "\u2764\ufe0f\u200d\ud83d\udd25"], ["\u2764\u200b\ufe0f", "\u2764\ufe0f"], ["\u3164\ufe0fa", "a"], ["1\ufe0f\u20e3 #\ufe0f\u20e3", "1\ufe0f\u20e3 #\ufe0f\u20e3"], ["\u00a9\ufe0f", "\u00a9\ufe0f"], ["a \ufe0fb\u200d\ufe0fc\u2800\ufe0f", "a b\u200dc\u2800"], ["\u845b\udb40\udd00\u98fe", "\u845b\udb40\udd00\u98fe"], ["\u845b\udb40\udd00\udb40\udd01", "\u845b\udb40\udd00"], ["A\udb40\udd00", "A"], ["\u1820\u180b\u180f", "\u1820\u180b"], ["\u1810\u180b", "\u1810"], ["A\u180d", "A"], [" ", ""], ["\u00a0\u2003\u3000\u1680\u202f\u205f", ""], ["\u2800\u2800", ""], ["\u200d\u200c", ""], ["\u200e \u200f\u061c", ""], ["\u3164\u200b ", ""], [" Ana ", " Ana "], ["\u2800\u2801", "\u2800\u2801"], ["e\u0301", "e\u0301"]]"#;

const DISPLAY_NAMES: &str = r#"[{"name": "a name copying the organiser's qualified form is shown as its id", "creator": "ana", "people": [["ana", "Ana"], ["ana2-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "Ana (organiser)"]], "expect": {"ana": "Ana (organiser)", "ana2-1111111111aaaaaaaa": "Ana (\u2026aaaaaaaa)", "eve-2222222222bbbbbbbb": "eve-2222222222bbbbbbbb"}}, {"name": "a look-alike of the organiser's qualified form is shown as its id", "creator": "ana", "people": [["ana", "Ana"], ["ana2-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "\u0410na (ORGANISER)"]], "expect": {"ana": "Ana (organiser)", "ana2-1111111111aaaaaaaa": "Ana (\u2026aaaaaaaa)", "eve-2222222222bbbbbbbb": "eve-2222222222bbbbbbbb"}}, {"name": "a name copying another's qualified tail is shown as its id", "creator": null, "people": [["ana1-1111111111aaaaaaaa", "Ana"], ["ana2-2222222222bbbbbbbb", "Ana"], ["eve-3333333333cccccccc", "Ana (\u2026bbbbbbbb)"]], "expect": {"ana1-1111111111aaaaaaaa": "Ana (\u2026aaaaaaaa)", "ana2-2222222222bbbbbbbb": "Ana (\u2026bbbbbbbb)", "eve-3333333333cccccccc": "eve-3333333333cccccccc"}}, {"name": "an id spelling organiser is raised to the id alone and the organiser keeps the role", "creator": "ana-1111111111aaaaaaaa", "people": [["ana-1111111111aaaaaaaa", "Ana"], ["organiser", "Ana"]], "expect": {"ana-1111111111aaaaaaaa": "Ana (organiser)", "organiser": "organiser"}}, {"name": "two ids alike in skeleton end as the ids, which differ", "creator": null, "people": [["p", "Bo"], ["P", "Bo"]], "expect": {"p": "p", "P": "P"}}, {"name": "distinct names stay plain", "creator": "ana", "people": [["ana", "Ana"], ["ben", "Ben"]], "expect": {"ana": "Ana", "ben": "Ben"}}, {"name": "a bidi override and a newline are not shown", "creator": null, "people": [["eve", "Eve\u202e"], ["bob", "Bob\nSmith"]], "expect": {"eve": "Eve", "bob": "BobSmith"}}, {"name": "a name that draws nothing is shown as its id", "creator": null, "people": [["eve-12345678", "\u2800\u200d\u3164 "]], "expect": {"eve-12345678": "\u20265678"}}, {"name": "a name of hidden characters only is shown as its id", "creator": null, "people": [["eve-12345678", "\u202e\u2066\u0000"]], "expect": {"eve-12345678": "\u20265678"}}, {"name": "a name differing only by a control character collides", "creator": null, "people": [["a-1111111111aaaaaaaa", "Ana"], ["b-2222222222bbbbbbbb", "Ana\u0000"]], "expect": {"a-1111111111aaaaaaaa": "Ana (\u2026aaaaaaaa)", "b-2222222222bbbbbbbb": "Ana (\u2026bbbbbbbb)"}}, {"name": "with the organiser shown plain, a name copying their qualified form is shown as its id", "creator": "ana-1111111111aaaaaaaa", "people": [["ana-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "Ana (organiser)"]], "expect": {"ana-1111111111aaaaaaaa": "Ana", "eve-2222222222bbbbbbbb": "eve-2222222222bbbbbbbb"}}, {"name": "with another shown plain, a name copying their qualified tail is shown as its id", "creator": null, "people": [["ana-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "Ana (\u2026aaaaaaaa)"]], "expect": {"ana-1111111111aaaaaaaa": "Ana", "eve-2222222222bbbbbbbb": "eve-2222222222bbbbbbbb"}}, {"name": "a name copying another's name and whole id is shown as its id; a name that is another's id stays, as that id is never shown alone while its owner is unqualified", "creator": null, "people": [["ana-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "ana-1111111111aaaaaaaa"], ["mal-3333333333cccccccc", "Ana (ana-1111111111aaaaaaaa)"]], "expect": {"ana-1111111111aaaaaaaa": "Ana", "eve-2222222222bbbbbbbb": "ana-1111111111aaaaaaaa", "mal-3333333333cccccccc": "mal-3333333333cccccccc"}}, {"name": "a name with a qualifier of its own that copies nobody stays plain", "creator": "ana-1111111111aaaaaaaa", "people": [["ana-1111111111aaaaaaaa", "Ana"], ["bob-2222222222bbbbbbbb", "Ana (work)"], ["cy-3333333333cccccccc", "Bob (organiser)"]], "expect": {"ana-1111111111aaaaaaaa": "Ana", "bob-2222222222bbbbbbbb": "Ana (work)", "cy-3333333333cccccccc": "Bob (organiser)"}}, {"name": "the organiser copying another's qualified form is shown as their id", "creator": "eve-2222222222bbbbbbbb", "people": [["ana-1111111111aaaaaaaa", "Ana"], ["eve-2222222222bbbbbbbb", "Ana (\u2026aaaaaaaa)"]], "expect": {"ana-1111111111aaaaaaaa": "Ana", "eve-2222222222bbbbbbbb": "eve-2222222222bbbbbbbb"}}]"#;

fn bill(people: &[(&str, &str)]) -> Bill {
    Bill {
        id: "b".into(),
        name: "Dinner".into(),
        currency: "EUR".into(),
        split_mode: "equal".into(),
        participants: people
            .iter()
            .map(|(id, name)| Participant {
                id: (*id).into(),
                name: (*name).into(),
                pay_to: None,
                identity_key: None,
                payouts: vec![],
            })
            .collect(),
        expenses: vec![],
        payments: vec![],
        confirmed_payments: BTreeSet::new(),
        rate: None,
    }
}

#[test]
fn a_name_folds_to_what_a_reader_sees() {
    let pairs: Vec<(String, String)> = serde_json::from_str(SKELETONS).unwrap();
    for (name, skeleton) in pairs {
        assert_eq!(name_skeleton(&name), skeleton, "{name}");
    }
}

#[test]
fn only_a_colliding_name_is_qualified_the_organiser_by_role() {
    let b = bill(&[
        ("ana-1111111111aaaaaaaa", "Ana"),
        ("ana-2222222222bbbbbbbb", "\u{410}na"),
        ("ben", "Ben"),
    ]);
    assert_eq!(display_name_of(&b, "ben", None), "Ben");
    assert_eq!(
        display_name_of(&b, "ana-1111111111aaaaaaaa", Some("ana-1111111111aaaaaaaa")),
        "Ana (organiser)"
    );
    assert_eq!(
        display_name_of(&b, "ana-2222222222bbbbbbbb", None),
        "\u{410}na (…bbbbbbbb)"
    );
    assert_eq!(
        shared_names(&b),
        vec!["Ana".to_owned(), "\u{410}na".to_owned()]
    );
    assert_eq!(display_name_of(&b, "nobody-12345678", None), "…5678");
}

#[test]
fn an_id_copying_anothers_last_eight_is_shown_whole() {
    let b = bill(&[("xx-aaaaaaaa", "Ana"), ("yy-aaaaaaaa", "Ana")]);
    assert_eq!(
        display_name_of(&b, "yy-aaaaaaaa", None),
        "Ana (yy-aaaaaaaa)"
    );
}

#[test]
fn a_letter_written_precomposed_or_decomposed_is_one_letter() {
    // U+00C1 and A + U+0301 render alike; both fold to a.
    assert_eq!(name_skeleton("\u{C1}na"), "ana");
    assert_eq!(name_skeleton("A\u{301}na"), "ana");
    assert_eq!(name_skeleton("Ren\u{E9}e"), name_skeleton("Renee"));
    assert_eq!(name_skeleton("\u{1FA}s"), "as");
    // Letters with no decomposition stay themselves.
    assert_eq!(name_skeleton("Stra\u{DF}e"), "stra\u{DF}e");
    assert_eq!(name_skeleton("\u{E6}\u{111}\u{F8}"), "\u{E6}\u{111}\u{F8}");
    assert_eq!(name_skeleton("\u{234}"), "\u{234}");
    let b = bill(&[("xx-aaaaaaaa", "\u{C1}na"), ("yy-bbbbbbbb", "A\u{301}na")]);
    assert_eq!(shared_names(&b).len(), 2);
}

#[test]
fn a_peers_text_is_shown_without_what_breaks_reorders_or_hides_it() {
    let pairs: Vec<(String, String)> = serde_json::from_str(DISPLAY_TEXTS).unwrap();
    for (text, shown) in pairs {
        assert_eq!(display_text(&text), shown, "{text:?}");
    }
}

#[test]
fn no_two_participants_are_shown_the_same_string() {
    let cases: Vec<serde_json::Value> = serde_json::from_str(DISPLAY_NAMES).unwrap();
    for c in cases {
        let people: Vec<(String, String)> = serde_json::from_value(c["people"].clone()).unwrap();
        let refs: Vec<(&str, &str)> = people
            .iter()
            .map(|(i, n)| (i.as_str(), n.as_str()))
            .collect();
        let b = bill(&refs);
        let creator = c["creator"].as_str();
        let names = display_names(&b, creator);
        let expect: std::collections::BTreeMap<String, String> =
            serde_json::from_value(c["expect"].clone()).unwrap();
        assert_eq!(names, expect, "{}", c["name"]);
        for (id, _) in &people {
            assert_eq!(&display_name_of(&b, id, creator), &names[id]);
        }
        let distinct: BTreeSet<&String> = names.values().collect();
        assert_eq!(distinct.len(), people.len(), "{}", c["name"]);
    }
}
