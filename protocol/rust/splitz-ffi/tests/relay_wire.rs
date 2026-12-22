//! The relay's wire as a wallet's own client reaches it (§15.5): a channel
//! or a blob no relay takes is refused, not transient, before a body or a
//! page URL exists to send.

use splitz_ffi::{
    relay_channel_url, relay_page_url, relay_push_batches, relay_push_body, SplitzError,
};

const ORIGIN: &str = "https://relay.example";

fn not_transient<T: std::fmt::Debug>(r: Result<T, SplitzError>) -> bool {
    matches!(
        r,
        Err(SplitzError::Host {
            transient: false,
            ..
        })
    )
}

#[test]
fn a_channel_no_relay_has_is_refused() {
    let good = "c".repeat(64);
    for channel in [
        "ch",
        "",
        "../../x",
        "a=b",
        &good.to_uppercase(),
        &good[1..],
        &format!("{good}\n"),
    ] {
        assert!(
            not_transient(relay_push_body(
                channel.to_owned(),
                vec!["A".repeat(55)],
                16
            )),
            "{channel:?}"
        );
        assert!(
            not_transient(relay_push_body(channel.to_owned(), vec![], 16)),
            "{channel:?}"
        );
        assert!(
            not_transient(relay_page_url(ORIGIN.to_owned(), channel.to_owned(), 0)),
            "{channel:?}"
        );
    }
    // An origin is checked alone, as the binding's clients do at start.
    assert_eq!(
        relay_channel_url(ORIGIN.to_owned(), String::new()).unwrap(),
        "https://relay.example/c/"
    );
    assert!(relay_push_body(good.clone(), vec!["A".repeat(55)], 16)
        .unwrap()
        .is_some());
    assert_eq!(relay_push_body(good.clone(), vec![], 16).unwrap(), None);
    assert!(relay_page_url(ORIGIN.to_owned(), good, 0).is_ok());
}

#[test]
fn a_blob_no_relay_takes_is_refused() {
    let channel = "c".repeat(64);
    let at = "A".repeat(55);
    for blob in [
        String::new(),
        "A".repeat(54),
        "a=b".to_owned(),
        "../../x".to_owned(),
        format!("{at}="),
        format!("{at} "),
        "A".repeat(65537),
    ] {
        assert!(
            not_transient(relay_push_body(channel.clone(), vec![blob.clone()], 16)),
            "{} chars",
            blob.len()
        );
        assert!(not_transient(relay_push_body(
            channel.clone(),
            vec![at.clone(), blob.clone()],
            16
        )));
    }
    let body = relay_push_body(channel, vec![at.clone(), "A".repeat(1000)], 16)
        .unwrap()
        .unwrap();
    let parsed: serde_json::Value = serde_json::from_str(&body).unwrap();
    assert_eq!(parsed["blobs"][0], at);
}

// 255 blobs at the 65,536-character ceiling and a last one of `last`
// characters: stamped, the body is exactly 16 MiB at 64,725.
fn at_the_bound(last: usize) -> Vec<String> {
    let mut blobs: Vec<String> = (0..255)
        .map(|i| format!("{i:05}{}", "b".repeat(65_536 - 5)))
        .collect();
    blobs.push("L".repeat(last));
    blobs
}

#[test]
fn a_push_over_one_request_is_grouped_into_several() {
    for (last, count) in [(64_724, 1), (64_725, 1), (64_726, 2)] {
        let blobs = at_the_bound(last);
        let batches = relay_push_batches(blobs.clone()).unwrap();
        assert_eq!(batches.len(), count, "last {last}");
        assert_eq!(batches.concat(), blobs, "every blob once, in order");
    }
    // Many small blobs reach the bound as one large one does.
    let small: Vec<String> = (0..20_000)
        .map(|i| format!("{i:05}{}", "s".repeat(995)))
        .collect();
    let batches = relay_push_batches(small.clone()).unwrap();
    assert_eq!(batches.len(), 2);
    assert_eq!(batches.concat(), small);
    // An ordinary push is one group, and nothing is none.
    assert_eq!(relay_push_batches(vec!["A".repeat(55)]).unwrap().len(), 1);
    assert!(relay_push_batches(vec![]).unwrap().is_empty());
    assert!(not_transient(relay_push_batches(vec!["A".repeat(54)])));
}

#[test]
fn one_body_for_more_than_one_request_is_refused_before_it_is_stamped() {
    let channel = "c".repeat(64);
    let small: Vec<String> = (0..20_000)
        .map(|i| format!("{i:05}{}", "s".repeat(995)))
        .collect();
    // At the highest base a relay may ask, 24, a stamp for either push takes
    // about 2^38 hashes: hours on any machine. A refusal made before the stamp
    // answers within the wait however busy the machine is, and one made after
    // it never does.
    let (answers, answer) = std::sync::mpsc::channel();
    for blobs in [at_the_bound(64_726), small] {
        let (answers, channel) = (answers.clone(), channel.clone());
        std::thread::spawn(move || {
            let _ = answers.send(not_transient(relay_push_body(channel, blobs, 24)));
        });
    }
    for _ in 0..2 {
        let refused = answer
            .recv_timeout(std::time::Duration::from_secs(120))
            .expect("refused without stamping");
        assert!(refused);
    }
    // Each group of the same push is a body of its own.
    let groups = relay_push_batches(at_the_bound(64_726)).unwrap();
    assert!(relay_push_body(channel, groups[1].clone(), 16)
        .unwrap()
        .is_some());
}
