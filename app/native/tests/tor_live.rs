//! Bootstraps Tor and fetches the Tor Project's exit check through it.
//! Needs the network, so it runs only when asked:
//!   cargo test --test tor_live -- --ignored --nocapture

use std::{
    future::Future,
    pin::pin,
    sync::Arc,
    task::{Context, Poll, Wake, Waker},
    thread::{self, Thread},
    time::Instant,
};

use splitz_native::tor::{TorError, TorRequest, TorStatus, tor_http, tor_start, tor_status};

struct Unpark(Thread);
impl Wake for Unpark {
    fn wake(self: Arc<Self>) {
        self.0.unpark();
    }
}

/// Polls a future on this thread; the library runs its work on its own
/// runtime, as it does under a foreign executor.
fn block_on<F: Future>(f: F) -> F::Output {
    let waker = Waker::from(Arc::new(Unpark(thread::current())));
    let mut cx = Context::from_waker(&waker);
    let mut f = pin!(f);
    loop {
        if let Poll::Ready(v) = f.as_mut().poll(&mut cx) {
            return v;
        }
        thread::park();
    }
}

#[test]
#[ignore = "needs the network"]
fn fetch_over_tor_reports_is_tor() {
    let get = |url: &str| block_on(tor_http(TorRequest { method: "GET".into(), url: url.into(), headers: vec![], body: vec![], circuit: String::new() }));
    assert_eq!(get("https://check.torproject.org/api/ip"), Err(TorError::NotStarted));
    assert_eq!(tor_status(), TorStatus::Off);

    let dir = format!("{}/tor-live", env!("CARGO_TARGET_TMPDIR"));
    let t = Instant::now();
    assert_eq!(block_on(tor_start(dir.clone())), Ok(TorStatus::Ready));
    println!("tor_start: {} ms", t.elapsed().as_millis());
    assert_eq!(tor_status(), TorStatus::Ready);
    assert_eq!(block_on(tor_start(dir)), Ok(TorStatus::Ready), "a second start returns at once");

    let t = Instant::now();
    let r = get("https://check.torproject.org/api/ip").expect("answer over Tor");
    let body = String::from_utf8_lossy(&r.body).into_owned();
    println!("status {} after {} ms: {body}", r.status, t.elapsed().as_millis());
    assert_eq!(r.status, 200);
    assert!(body.contains("\"IsTor\":true"), "{body}");

    // Refused before any stream is opened, also once Tor is up.
    assert!(matches!(
        get("http://check.torproject.org/api/ip"),
        Err(TorError::Refused { .. })
    ));
}
