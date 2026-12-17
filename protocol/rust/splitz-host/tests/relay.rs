//! The optional transport (SPEC.md §15.5).

use std::cell::RefCell;

use splitz_host::{
    channel_for_bill, HostError, HttpSplitsRelay, HttpTransport, InMemorySplitsRelay, SplitsRelay,
    UnconfiguredSplitsRelay,
};

/// A channel: 64 lower-case hex digits, as a bill's is.
const CH: &str = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc";

/// A blob of the shortest length a relay takes (§15.5): `tag`, then `A`s.
fn frame(tag: &str) -> String {
    format!(
        "{tag}{}",
        "A".repeat(HttpSplitsRelay::MIN_BLOB_CHARS.saturating_sub(tag.len()))
    )
}

/// A relay server that answers from memory and records what it was asked.
#[derive(Default)]
struct FakeServer {
    channels: RefCell<Vec<(String, Vec<String>)>>,
    urls: RefCell<Vec<String>>,
    unreachable: bool,
    answer: Option<String>,
}

impl FakeServer {
    /// The channel a URL names. A page's `?from=` is ignored, so this
    /// answers every blob at once, as a relay that does not page.
    fn channel_of(url: &str) -> String {
        let path = url.split('?').next().unwrap_or_default();
        path.rsplit("/c/").next().unwrap_or_default().to_owned()
    }
}

impl HttpTransport for FakeServer {
    fn post(&self, url: &str, body: &str) -> Result<String, String> {
        self.urls.borrow_mut().push(url.to_owned());
        if self.unreachable {
            return Err("connection refused".to_owned());
        }
        if let Some(answer) = &self.answer {
            return Ok(answer.clone());
        }
        let incoming: serde_json::Value = serde_json::from_str(body).unwrap();
        let channel = Self::channel_of(url);
        let mut held = self.channels.borrow_mut();
        if held.iter().all(|(name, _)| *name != channel) {
            held.push((channel.clone(), Vec::new()));
        }
        let slot = held.iter_mut().find(|(name, _)| *name == channel).unwrap();
        for blob in incoming["blobs"].as_array().unwrap() {
            let blob = blob.as_str().unwrap().to_owned();
            if !slot.1.contains(&blob) {
                slot.1.push(blob);
            }
        }
        Ok(r#"{"ok":true}"#.to_owned())
    }

    fn get(&self, url: &str) -> Result<String, String> {
        self.urls.borrow_mut().push(url.to_owned());
        if self.unreachable {
            return Err("connection refused".to_owned());
        }
        if let Some(answer) = &self.answer {
            return Ok(answer.clone());
        }
        let channel = Self::channel_of(url);
        let held = self.channels.borrow();
        let blobs = held
            .iter()
            .find(|(name, _)| *name == channel)
            .map(|(_, b)| b.clone())
            .unwrap_or_default();
        Ok(serde_json::json!({ "blobs": blobs }).to_string())
    }
}

#[test]
fn the_relay_never_sees_the_bill_id_only_its_hash() {
    let server = FakeServer::default();
    let relay = HttpSplitsRelay::new("https://relay.example", &server).unwrap();
    let bill_id = "a-bill-anyone-who-scanned-the-code-knows";
    let channel = channel_for_bill(bill_id);
    relay.push(&channel, &[frame("blob-1")]).unwrap();
    let asked = server.urls.borrow().join(" ");
    assert!(
        !asked.contains(bill_id),
        "the id reached the relay: {asked}"
    );
    assert!(asked.contains(&channel));
    assert_eq!(channel.len(), 64, "a SHA-256 in hex");
}

#[test]
fn pushing_the_same_blob_twice_stores_one_copy() {
    // A retry after a dropped connection must not leave a channel with two of
    // everything; §15.5 makes push idempotent.
    let server = FakeServer::default();
    let relay = HttpSplitsRelay::new("https://relay.example", &server).unwrap();
    relay.push(CH, &[frame("a"), frame("b")]).unwrap();
    relay.push(CH, &[frame("a"), frame("b")]).unwrap();
    assert_eq!(relay.fetch(CH).unwrap(), vec![frame("a"), frame("b")]);
}

#[test]
fn a_relay_that_is_not_there_is_reported_not_swallowed() {
    let server = FakeServer {
        unreachable: true,
        ..Default::default()
    };
    let relay = HttpSplitsRelay::new("https://relay.example", &server).unwrap();
    match relay.push(CH, &[frame("a")]) {
        Err(HostError::Relay { message, transient }) => {
            assert!(message.contains("Could not reach the relay"));
            assert!(transient, "a connection may come back");
        }
        other => panic!("expected a relay refusal, got {other:?}"),
    }
    assert!(relay.fetch(CH).is_err());
}

#[test]
fn an_answer_that_is_not_a_channel_is_refused() {
    for answer in ["not json", "[]", "{}", r#"{"blobs":"nope"}"#] {
        let server = FakeServer {
            answer: Some(answer.to_owned()),
            ..Default::default()
        };
        let relay = HttpSplitsRelay::new("https://relay.example", &server).unwrap();
        assert!(relay.fetch(CH).is_err(), "answer {answer:?}");
    }
}

#[test]
fn a_push_past_one_body_is_split_into_bodies_that_each_fit() {
    // 600 blobs at the per-blob cap are about 39 MB of JSON: past one body.
    let blobs: Vec<String> = (0..600)
        .map(|i| format!("{i:05}{}", "b".repeat(HttpSplitsRelay::MAX_BLOB_CHARS - 5)))
        .collect();
    let bodies = HttpSplitsRelay::push_bodies(&blobs).unwrap();
    assert!(bodies.len() > 1);
    let mut carried = Vec::new();
    for body in &bodies {
        assert!(body.len() <= HttpSplitsRelay::MAX_BODY_BYTES);
        let v: serde_json::Value = serde_json::from_str(body).unwrap();
        for b in v["blobs"].as_array().unwrap() {
            carried.push(b.as_str().unwrap().to_owned());
        }
    }
    assert_eq!(carried, blobs);
    assert!(HttpSplitsRelay::push_bodies(&[]).unwrap().is_empty());
}

#[test]
fn a_push_is_split_at_16_mib_stamp_included() {
    // 16 MiB is the most the app's Tor route carries (app/native/src/tor.rs).
    assert_eq!(HttpSplitsRelay::MAX_BODY_BYTES, 16 * 1024 * 1024);
    // 255 blobs at the ceiling and a last one of `last` characters: the
    // estimate is 44 + 255 × 65539 - 1 + 1 + (last + 2) bytes, which is
    // exactly 16 MiB at 64725.
    for (last, count) in [(64724, 1), (64725, 1), (64726, 2)] {
        let mut blobs: Vec<String> = (0..255)
            .map(|i| format!("{i:05}{}", "b".repeat(HttpSplitsRelay::MAX_BLOB_CHARS - 5)))
            .collect();
        blobs.push("L".repeat(last));
        let bodies = HttpSplitsRelay::push_bodies(&blobs).unwrap();
        assert_eq!(bodies.len(), count, "last {last}");
        let mut carried = Vec::new();
        for body in &bodies {
            let v: serde_json::Value = serde_json::from_str(body).unwrap();
            // The longest stamp a push carries: 20 digits.
            let stamped =
                serde_json::json!({ "blobs": v["blobs"], "work": "9".repeat(20) }).to_string();
            assert!(
                stamped.len() <= HttpSplitsRelay::MAX_BODY_BYTES,
                "last {last}"
            );
            for b in v["blobs"].as_array().unwrap() {
                carried.push(b.as_str().unwrap().to_owned());
            }
        }
        assert_eq!(carried, blobs);
    }
}

#[test]
fn push_batches_group_as_push_bodies_do() {
    for last in [64724, 64725, 64726] {
        let mut blobs: Vec<String> = (0..255)
            .map(|i| format!("{i:05}{}", "b".repeat(HttpSplitsRelay::MAX_BLOB_CHARS - 5)))
            .collect();
        blobs.push("L".repeat(last));
        let batches = HttpSplitsRelay::push_batches(&blobs).unwrap();
        let bodies = HttpSplitsRelay::push_bodies(&blobs).unwrap();
        assert_eq!(batches.len(), bodies.len(), "last {last}");
        for (batch, body) in batches.iter().zip(&bodies) {
            assert_eq!(&serde_json::json!({ "blobs": batch }).to_string(), body);
        }
        if batches.len() > 1 {
            match HttpSplitsRelay::push_body(CH, &blobs, 16) {
                Err(HostError::Relay { transient, .. }) => assert!(!transient),
                other => panic!("expected a refusal, got {other:?}"),
            }
        }
    }
}

#[test]
fn a_blob_over_the_cap_is_refused_before_it_is_sent() {
    let server = FakeServer::default();
    let relay = HttpSplitsRelay::new("https://relay.example", &server).unwrap();
    let too_big = "A".repeat(HttpSplitsRelay::MAX_BLOB_CHARS + 1);
    match relay.push(CH, &[too_big]) {
        Err(HostError::Relay { transient, .. }) => {
            assert!(!transient, "a blob that is too big stays too big")
        }
        other => panic!("expected a refusal, got {other:?}"),
    }
    assert!(server.urls.borrow().is_empty(), "nothing was sent");
}

#[test]
fn a_channel_no_relay_has_is_refused_before_anything_is_sent() {
    let upper = CH.to_uppercase();
    let short = &CH[1..];
    let long = format!("{CH}c");
    let newline = format!("{CH}\n");
    let bad = [
        "ch",
        "",
        "../../x",
        "a=b",
        &upper,
        short,
        &long,
        &"g".repeat(64),
        &newline,
    ];
    for channel in bad {
        let server = FakeServer::default();
        let relay = HttpSplitsRelay::new("https://relay.example", &server).unwrap();
        let refused = |r: Result<_, HostError>| {
            matches!(
                r,
                Err(HostError::Relay {
                    transient: false,
                    ..
                })
            )
        };
        assert!(
            refused(relay.push(channel, &[frame("a")]).map(|_| ())),
            "{channel:?}"
        );
        assert!(refused(relay.push(channel, &[]).map(|_| ())), "{channel:?}");
        assert!(refused(relay.fetch(channel).map(|_| ())), "{channel:?}");
        assert!(
            refused(relay.fetch_from(channel, 3).map(|_| ())),
            "{channel:?}"
        );
        assert!(refused(
            HttpSplitsRelay::push_body(channel, &[frame("a")], 16).map(|_| ())
        ));
        assert!(refused(
            HttpSplitsRelay::page_url("https://relay.example", channel, 0).map(|_| ())
        ));
        assert!(
            server.urls.borrow().is_empty(),
            "nothing was sent for {channel:?}"
        );
    }
    // A bill's channel, and any 64 lower-case hex digits, still go.
    let server = FakeServer::default();
    let relay = HttpSplitsRelay::new("https://relay.example", &server).unwrap();
    for channel in [channel_for_bill("b1"), "0123456789abcdef".repeat(4)] {
        relay.push(&channel, &[frame("a")]).unwrap();
        assert_eq!(relay.fetch(&channel).unwrap(), vec![frame("a")]);
    }
}

#[test]
fn a_blob_no_relay_takes_is_refused_before_it_is_sent() {
    // §15.5: 55 characters, the 41 bytes of the shortest frame.
    let short = "A".repeat(54);
    let padded = format!("{}=", "A".repeat(55));
    let spaced = format!("{} ", "A".repeat(55));
    let accented = format!("{}é", "A".repeat(55));
    for bad in [short, String::new(), padded, spaced, accented] {
        let server = FakeServer::default();
        let relay = HttpSplitsRelay::new("https://relay.example", &server).unwrap();
        // Alone, and after a good blob: one bad blob refuses the whole push.
        for push in [vec![bad.clone()], vec![frame("ok"), bad.clone()]] {
            assert!(
                matches!(
                    relay.push(CH, &push),
                    Err(HostError::Relay {
                        transient: false,
                        ..
                    })
                ),
                "{bad:?}"
            );
        }
        assert!(matches!(
            HttpSplitsRelay::push_body(CH, std::slice::from_ref(&bad), 16),
            Err(HostError::Relay {
                transient: false,
                ..
            })
        ));
        assert!(
            server.urls.borrow().is_empty(),
            "nothing was sent for {bad:?}"
        );
    }
    // At the bound, and every base64url character, still goes.
    let server = FakeServer::default();
    let relay = HttpSplitsRelay::new("https://relay.example", &server).unwrap();
    let every = format!(
        "{}-_",
        ('A'..='Z')
            .chain('a'..='z')
            .chain('0'..='9')
            .collect::<String>()
    );
    let least = "A".repeat(55);
    relay.push(CH, &[least.clone(), every.clone()]).unwrap();
    assert_eq!(relay.fetch(CH).unwrap(), vec![least, every]);
}

#[test]
fn a_channel_nobody_has_pushed_to_is_empty_not_an_error() {
    let server = FakeServer::default();
    let relay = HttpSplitsRelay::new("https://relay.example", &server).unwrap();
    assert!(relay.fetch(CH).unwrap().is_empty());
}

#[test]
fn an_origin_carrying_a_query_or_a_fragment_is_refused() {
    // The channel is appended to the path. An origin carrying either would put
    // it after them, addressing something else entirely.
    let server = FakeServer::default();
    for origin in ["https://relay.example?t=1", "https://relay.example#top"] {
        assert!(
            HttpSplitsRelay::new(origin, &server).is_err(),
            "origin {origin}"
        );
    }
    assert!(HttpSplitsRelay::new("https://relay.example/base", &server).is_ok());
}

#[test]
fn a_build_with_no_relay_says_so_rather_than_doing_nothing() {
    let relay = UnconfiguredSplitsRelay;
    for outcome in [
        relay.push("ch", &["a".to_owned()]).err(),
        relay.fetch("ch").err(),
    ] {
        match outcome {
            Some(HostError::Relay { message, transient }) => {
                assert!(message.contains("no bill relay"));
                assert!(!transient, "no retry will configure one");
            }
            other => panic!("expected a refusal, got {other:?}"),
        }
    }
}

#[test]
fn the_in_memory_relay_keeps_insertion_order_and_no_duplicates() {
    let relay = InMemorySplitsRelay::default();
    relay.push("ch", &["b".to_owned(), "a".to_owned()]).unwrap();
    relay.push("ch", &["b".to_owned(), "c".to_owned()]).unwrap();
    assert_eq!(
        relay.fetch("ch").unwrap(),
        vec!["b".to_owned(), "a".to_owned(), "c".to_owned()]
    );
    assert!(relay.fetch("other").unwrap().is_empty());
}

#[test]
fn the_wire_a_foreign_client_speaks_is_the_one_this_client_speaks() {
    assert_eq!(
        HttpSplitsRelay::channel_url("https://relay.example/base", "ch").unwrap(),
        "https://relay.example/base/c/ch"
    );
    assert!(matches!(
        HttpSplitsRelay::channel_url("https://relay.example?t=1", "ch"),
        Err(HostError::Relay {
            transient: false,
            ..
        })
    ));
    let channel = "a".repeat(64);
    assert_eq!(HttpSplitsRelay::push_body(&channel, &[], 16).unwrap(), None);
    let two = [frame("a"), frame("b")];
    let body: serde_json::Value = serde_json::from_str(
        &HttpSplitsRelay::push_body(&channel, &two, 16)
            .unwrap()
            .unwrap(),
    )
    .unwrap();
    assert_eq!(body["blobs"], serde_json::json!(two));
    // Two blobs are two units: one bit over the base.
    assert!(splitz_host::relay_work_holds(
        &channel,
        &two,
        body["work"].as_str().unwrap(),
        17
    ));
    // Bodies tools/relay/server.py answers with, a refusal's status aside.
    assert!(HttpSplitsRelay::push_answer(r#"{"ok": true}"#).is_ok());
    for refusal in [
        r#"{"error": "not a channel"}"#,
        r#"{"error": "the relay is full"}"#,
        "",
    ] {
        assert!(
            matches!(
                HttpSplitsRelay::push_answer(refusal),
                Err(HostError::Relay {
                    transient: true,
                    ..
                })
            ),
            "answer {refusal:?}"
        );
    }
    assert_eq!(
        HttpSplitsRelay::fetch_page(r#"{"blobs": ["a", 7, "b"]}"#, 0)
            .unwrap()
            .blobs,
        vec!["a".to_owned(), "b".to_owned()]
    );
}
