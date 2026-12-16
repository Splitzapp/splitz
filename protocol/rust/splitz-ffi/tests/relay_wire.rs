//! The relay's wire as a wallet's own client reaches it (§15.5): a channel
//! or a blob no relay takes is refused, not transient, before a body or a
//! page URL exists to send.

use splitz_ffi::{relay_channel_url, relay_page_url, relay_push_body, SplitzError};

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
