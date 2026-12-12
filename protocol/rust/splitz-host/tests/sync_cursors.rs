//! SyncCursors: a pull after the first reads the channel from the last blob it
//! read (§15.5), and the channel read whole whenever that cannot be relied on.
//! The same cases as splitz_host's sync_cursors_test.dart.

mod support;

use std::cell::{Cell, RefCell};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime};

use serde_json::{json, Value};
use splitz_core::host::{create_bill, join_bill};
use splitz_host::{
    channel_for_bill, BillStore, HostError, HttpSplitsRelay, HttpTransport, InMemoryBillStorage,
    InMemorySecretStore, InMemorySplitsRelay, Randomness, Sealing, SplitsKeys, SplitsRelay,
    SplitsSync, SyncCursors, WalletBillHost,
};
use support::FakeWallet;

struct Counter(Cell<u8>);

impl Randomness for Counter {
    fn bytes(&self, count: usize) -> Vec<u8> {
        (0..count)
            .map(|_| {
                let next = self.0.get().wrapping_add(1);
                self.0.set(next);
                next
            })
            .collect()
    }
}

/// An in-memory relay that records how each fetch was asked for: `None` for
/// the whole channel, `Some(n)` from the nth.
#[derive(Default)]
struct Watching {
    inner: InMemorySplitsRelay,
    asked: RefCell<Vec<Option<u64>>>,
    pushed: RefCell<Vec<usize>>,
}

impl SplitsRelay for Watching {
    fn push(&self, channel: &str, blobs: &[String]) -> Result<(), HostError> {
        self.pushed.borrow_mut().push(blobs.len());
        self.inner.push(channel, blobs)
    }
    fn fetch(&self, channel: &str) -> Result<Vec<String>, HostError> {
        self.asked.borrow_mut().push(None);
        self.inner.fetch(channel)
    }
    fn fetch_from(&self, channel: &str, from: u64) -> Result<Vec<String>, HostError> {
        self.asked.borrow_mut().push(Some(from));
        self.inner.fetch_from(channel, from)
    }
}

/// A relay that answers only whole channels: `fetch_from` is the default.
#[derive(Default)]
struct WholeOnly(InMemorySplitsRelay);

impl SplitsRelay for WholeOnly {
    fn push(&self, channel: &str, blobs: &[String]) -> Result<(), HostError> {
        self.0.push(channel, blobs)
    }
    fn fetch(&self, channel: &str) -> Result<Vec<String>, HostError> {
        self.0.fetch(channel)
    }
}

struct Device {
    wallet: FakeWallet,
    storage: InMemoryBillStorage,
    secrets: InMemorySecretStore,
    random: Counter,
}

impl Device {
    fn new(id: &str, seed: u8) -> Self {
        Self {
            wallet: FakeWallet::new(id, Some(&format!("u1{id}"))),
            storage: InMemoryBillStorage::default(),
            secrets: InMemorySecretStore::default(),
            random: Counter(Cell::new(seed)),
        }
    }
    fn store(&self) -> BillStore<'_> {
        BillStore::new(&self.storage)
    }
    fn keys(&self) -> SplitsKeys<'_> {
        SplitsKeys::new(&self.secrets, &self.random)
    }
    fn host(&self) -> WalletBillHost<'_> {
        WalletBillHost::new(&self.wallet)
    }
    fn join(&self, name: &str) -> Value {
        self.wallet.tick();
        join_bill(
            &self.host(),
            Some(name),
            Some(&format!("u1{name}")),
            None,
            None,
        )
        .unwrap()
    }
}

/// Ana's bill on `relay`: its id and key, her create and join pushed.
fn bill(ana: &Device, relay: &dyn SplitsRelay) -> (String, String) {
    let keys = ana.keys();
    let key = keys.generate_key();
    let create = create_bill(&ana.host(), "Dinner", "EUR", "equal", &"A".repeat(43), None).unwrap();
    let bill_id = create["id"].as_str().unwrap().to_owned();
    keys.store_bill_key(&bill_id, &key).unwrap();
    let join = ana.join("Ana");
    ana.store().merge(&bill_id, vec![create, join]).unwrap();
    SplitsSync::new(&ana.store(), &keys, relay)
        .push(&bill_id)
        .unwrap();
    (bill_id, key)
}

fn ana_writes(ana: &Device, relay: &dyn SplitsRelay, bill_id: &str, name: &str) {
    let join = ana.join(name);
    ana.store().merge(bill_id, vec![join]).unwrap();
    SplitsSync::new(&ana.store(), &ana.keys(), relay)
        .sync(bill_id)
        .unwrap();
}

fn name_of(e: &Value) -> Option<&str> {
    e["participant"]["name"].as_str()
}

fn names(entries: &[Value]) -> Vec<&str> {
    entries.iter().filter_map(name_of).collect()
}

#[test]
fn a_second_pull_reads_only_what_arrived_since_the_first() {
    let relay = Watching::default();
    let ana = Device::new("ana", 1);
    let (bill_id, key) = bill(&ana, &relay);
    let ben = Device::new("ben", 90);
    let (store, keys) = (ben.store(), ben.keys());
    keys.store_bill_key(&bill_id, &key).unwrap();
    let cursors = SyncCursors::new();
    let sync = SplitsSync::new(&store, &keys, &relay).with_cursors(&cursors);
    assert_eq!(sync.pull(&bill_id).unwrap().entries.len(), 2);
    assert_eq!(cursors.count_of(&bill_id), Some(2));
    ana_writes(&ana, &relay, &bill_id, "cat");
    relay.asked.borrow_mut().clear();
    let second = sync.pull(&bill_id).unwrap();
    assert_eq!(*relay.asked.borrow(), [Some(1)]);
    assert_eq!(second.channel.len(), 1);
    assert_eq!(second.entries.len(), 3);
    let third = sync.pull(&bill_id).unwrap();
    assert_eq!(relay.asked.borrow().last(), Some(&Some(2)));
    assert!(third.channel.is_empty());
    assert_eq!(third.entries.len(), 3);
}

#[test]
fn without_cursors_every_pull_reads_the_whole_channel() {
    let relay = Watching::default();
    let ana = Device::new("ana", 1);
    let (bill_id, key) = bill(&ana, &relay);
    let ben = Device::new("ben", 90);
    let (store, keys) = (ben.store(), ben.keys());
    keys.store_bill_key(&bill_id, &key).unwrap();
    let sync = SplitsSync::new(&store, &keys, &relay);
    sync.pull(&bill_id).unwrap();
    ana_writes(&ana, &relay, &bill_id, "cat");
    relay.asked.borrow_mut().clear();
    assert_eq!(sync.pull(&bill_id).unwrap().channel.len(), 3);
    assert_eq!(*relay.asked.borrow(), [None]);
}

#[test]
fn a_push_sends_nothing_the_cursors_saw_and_what_is_new_once() {
    let relay = Watching::default();
    let ana = Device::new("ana", 1);
    let (bill_id, key) = bill(&ana, &relay);
    let ben = Device::new("ben", 90);
    let (store, keys) = (ben.store(), ben.keys());
    keys.store_bill_key(&bill_id, &key).unwrap();
    let cursors = SyncCursors::new();
    let sync = SplitsSync::new(&store, &keys, &relay).with_cursors(&cursors);
    sync.pull(&bill_id).unwrap();
    ana_writes(&ana, &relay, &bill_id, "cat");
    sync.pull(&bill_id).unwrap();
    relay.pushed.borrow_mut().clear();
    sync.push(&bill_id).unwrap();
    assert!(relay.pushed.borrow().is_empty());
    store.merge(&bill_id, vec![ben.join("Ben")]).unwrap();
    sync.push(&bill_id).unwrap();
    assert_eq!(*relay.pushed.borrow(), [1]);
}

#[test]
fn a_channel_dropped_and_now_shorter_is_read_whole() {
    let relay = Watching::default();
    let ana = Device::new("ana", 1);
    let (bill_id, key) = bill(&ana, &relay);
    let channel = channel_for_bill(&bill_id);
    ana_writes(&ana, &relay, &bill_id, "cat");
    let ben = Device::new("ben", 90);
    let (store, keys) = (ben.store(), ben.keys());
    keys.store_bill_key(&bill_id, &key).unwrap();
    let cursors = SyncCursors::new();
    let sync = SplitsSync::new(&store, &keys, &relay).with_cursors(&cursors);
    sync.pull(&bill_id).unwrap();
    assert_eq!(cursors.count_of(&bill_id), Some(3));
    relay.inner.drop_channel(&channel);
    let dan = Device::new("dan", 40);
    relay
        .inner
        .push(&channel, &[Sealing.seal(&dan.join("Dan"), &key).unwrap()])
        .unwrap();
    relay.asked.borrow_mut().clear();
    let again = sync.pull(&bill_id).unwrap();
    assert_eq!(*relay.asked.borrow(), [Some(2), None]);
    assert!(names(&again.entries).contains(&"Dan"));
    assert_eq!(cursors.count_of(&bill_id), Some(1));
}

#[test]
fn a_bill_forgotten_here_and_joined_again_with_the_same_key_is_read_whole() {
    let relay = Watching::default();
    let ana = Device::new("ana", 1);
    let (bill_id, key) = bill(&ana, &relay);
    let ben = Device::new("ben", 90);
    let (store, keys) = (ben.store(), ben.keys());
    keys.store_bill_key(&bill_id, &key).unwrap();
    let cursors = SyncCursors::new();
    let sync = SplitsSync::new(&store, &keys, &relay).with_cursors(&cursors);
    sync.pull(&bill_id).unwrap();
    store.forget(&bill_id).unwrap();
    relay.asked.borrow_mut().clear();
    assert_eq!(sync.pull(&bill_id).unwrap().entries.len(), 2);
    assert_eq!(*relay.asked.borrow(), [None]);
    assert_eq!(store.read(&bill_id).unwrap().len(), 2);
}

#[test]
fn a_changed_bill_key_reads_the_whole_channel_opening_what_the_old_one_could_not() {
    let relay = Watching::default();
    let ana = Device::new("ana", 1);
    let (bill_id, key) = bill(&ana, &relay);
    let channel = channel_for_bill(&bill_id);
    let other = ana.keys().generate_key();
    relay
        .inner
        .push(&channel, &[Sealing.seal(&ana.join("Eve"), &other).unwrap()])
        .unwrap();
    let ben = Device::new("ben", 90);
    let (store, keys) = (ben.store(), ben.keys());
    keys.store_bill_key(&bill_id, &key).unwrap();
    let cursors = SyncCursors::new();
    let sync = SplitsSync::new(&store, &keys, &relay).with_cursors(&cursors);
    assert_eq!(sync.pull(&bill_id).unwrap().unopenable, 1);
    keys.forget_bill(&bill_id).unwrap();
    keys.store_bill_key(&bill_id, &other).unwrap();
    relay.asked.borrow_mut().clear();
    let again = sync.pull(&bill_id).unwrap();
    assert_eq!(*relay.asked.borrow(), [None]);
    assert!(names(&again.entries).contains(&"Eve"));
    assert_eq!(again.unopenable, 2);
}

#[test]
fn a_day_after_the_channel_was_read_whole_it_is_read_whole_again() {
    let relay = Watching::default();
    let ana = Device::new("ana", 1);
    let (bill_id, key) = bill(&ana, &relay);
    let channel = channel_for_bill(&bill_id);
    ana_writes(&ana, &relay, &bill_id, "cat");
    ana_writes(&ana, &relay, &bill_id, "dan");
    let ben = Device::new("ben", 90);
    let (store, keys) = (ben.store(), ben.keys());
    keys.store_bill_key(&bill_id, &key).unwrap();
    let now = Arc::new(Mutex::new(
        SystemTime::UNIX_EPOCH + Duration::from_secs(1_800_000_000),
    ));
    let clock = now.clone();
    let cursors = SyncCursors::with_clock(move || *clock.lock().unwrap());
    let sync = SplitsSync::new(&store, &keys, &relay).with_cursors(&cursors);
    sync.pull(&bill_id).unwrap();
    assert_eq!(cursors.count_of(&bill_id), Some(4));
    let cat_blob = relay.inner.fetch(&channel).unwrap()[2].clone();
    // dropped, and begun again with Eve's entry where cat's was: index 3
    // holds the blob Ben read last
    relay.inner.drop_channel(&channel);
    let log = ana.store().read(&bill_id).unwrap();
    let eve = Device::new("eve", 50);
    let mut regrown: Vec<Value> = log
        .iter()
        .filter(|e| !matches!(name_of(e), Some("cat") | Some("dan")))
        .cloned()
        .collect();
    regrown.push(eve.join("eve"));
    regrown.push(
        log.iter()
            .find(|e| name_of(e) == Some("dan"))
            .unwrap()
            .clone(),
    );
    let blobs: Vec<String> = regrown
        .iter()
        .map(|e| Sealing.seal(e, &key).unwrap())
        .collect();
    relay.inner.push(&channel, &blobs).unwrap();
    *now.lock().unwrap() += Duration::from_secs(24 * 3600 - 60);
    relay.asked.borrow_mut().clear();
    let within = sync.sync(&bill_id).unwrap();
    assert_eq!(*relay.asked.borrow(), [Some(3)]);
    assert!(!names(&within.entries).contains(&"eve"));
    assert!(!relay.inner.fetch(&channel).unwrap().contains(&cat_blob));
    *now.lock().unwrap() += Duration::from_secs(60);
    relay.asked.borrow_mut().clear();
    let whole = sync.sync(&bill_id).unwrap();
    assert_eq!(*relay.asked.borrow(), [None]);
    for n in ["Ana", "cat", "dan", "eve"] {
        assert!(names(&whole.entries).contains(&n), "{n}");
    }
    assert!(relay.inner.fetch(&channel).unwrap().contains(&cat_blob));
    relay.asked.borrow_mut().clear();
    sync.pull(&bill_id).unwrap();
    assert!(relay.asked.borrow()[0].is_some());
}

#[test]
fn what_a_whole_read_reports_a_pull_from_the_last_blob_reports_too() {
    let relay = Watching::default();
    let ana = Device::new("ana", 1);
    let (bill_id, key) = bill(&ana, &relay);
    let channel = channel_for_bill(&bill_id);
    let (ben, cat) = (Device::new("ben", 90), Device::new("cat", 60));
    let (bs, bk, cs, ck) = (ben.store(), ben.keys(), cat.store(), cat.keys());
    bk.store_bill_key(&bill_id, &key).unwrap();
    ck.store_bill_key(&bill_id, &key).unwrap();
    let cursors = SyncCursors::new();
    let with_cursor = SplitsSync::new(&bs, &bk, &relay).with_cursors(&cursors);
    let whole = SplitsSync::new(&cs, &ck, &relay);
    relay
        .inner
        .push(&channel, &["not-a-frame".to_owned()])
        .unwrap();
    let refused = |r: &[splitz_core::SetAside]| {
        r.iter()
            .map(|s| format!("{}/{}", s.id, s.code))
            .collect::<Vec<_>>()
    };
    for id in ["zz", "mm", "aa"] {
        let bad = json!({"v": 1, "id": id, "kind": "joinBill"});
        relay
            .inner
            .push(&channel, &[Sealing.seal(&bad, &key).unwrap()])
            .unwrap();
        let (a, b) = (
            with_cursor.pull(&bill_id).unwrap(),
            whole.pull(&bill_id).unwrap(),
        );
        assert_eq!(a.unopenable, b.unopenable);
        assert_eq!(a.too_new, b.too_new);
        assert_eq!(a.entries, b.entries);
        assert_eq!(refused(&a.refused), refused(&b.refused));
    }
    let last = with_cursor.pull(&bill_id).unwrap();
    assert_eq!(
        last.refused
            .iter()
            .map(|r| r.id.as_str())
            .collect::<Vec<_>>(),
        ["aa", "mm", "zz"]
    );
    assert!(relay.asked.borrow().iter().any(Option::is_some));
}

#[test]
fn a_relay_that_only_answers_whole_channels_gives_the_same_bill() {
    let relay = WholeOnly::default();
    let ana = Device::new("ana", 1);
    let (bill_id, key) = bill(&ana, &relay);
    let ben = Device::new("ben", 90);
    let (store, keys) = (ben.store(), ben.keys());
    keys.store_bill_key(&bill_id, &key).unwrap();
    let cursors = SyncCursors::new();
    let sync = SplitsSync::new(&store, &keys, &relay).with_cursors(&cursors);
    assert_eq!(sync.pull(&bill_id).unwrap().entries.len(), 2);
    ana_writes(&ana, &relay, &bill_id, "cat");
    let second = sync.pull(&bill_id).unwrap();
    assert_eq!(second.channel.len(), 1);
    assert_eq!(second.entries.len(), 3);
}

/// An HTTP relay over `inner`'s channels, answering `?from=` as §15.5 says
/// (pages of `page_bytes`) or, with `honours_from` false, the whole channel.
struct HttpOver<'a> {
    inner: &'a InMemorySplitsRelay,
    honours_from: bool,
    page_bytes: usize,
    asked: RefCell<Vec<String>>,
}

impl HttpTransport for HttpOver<'_> {
    fn post(&self, _url: &str, _body: &str) -> Result<String, String> {
        Ok(r#"{"ok":true}"#.to_owned())
    }
    fn get(&self, url: &str) -> Result<String, String> {
        self.asked.borrow_mut().push(url.to_owned());
        let (path, from) = url.split_once("?from=").unwrap_or((url, "0"));
        let blobs = self.inner.fetch(path.rsplit('/').next().unwrap()).unwrap();
        if !self.honours_from {
            return Ok(json!({ "blobs": blobs }).to_string());
        }
        let from: usize = from.parse().unwrap();
        let (mut taken, mut size, mut end) = (Vec::new(), 0, from);
        while end < blobs.len() {
            let cost = blobs[end].len() + 3;
            if !taken.is_empty() && size + cost > self.page_bytes {
                break;
            }
            taken.push(blobs[end].clone());
            size += cost;
            end += 1;
        }
        Ok(if end < blobs.len() {
            json!({ "blobs": taken, "next": end })
        } else {
            json!({ "blobs": taken })
        }
        .to_string())
    }
}

#[test]
fn over_http_a_relay_is_asked_once_per_pull_whether_or_not_it_honours_the_index() {
    for honours_from in [true, false] {
        let relay = InMemorySplitsRelay::default();
        let ana = Device::new("ana", 1);
        let (bill_id, key) = bill(&ana, &relay);
        let channel = channel_for_bill(&bill_id);
        let server = HttpOver {
            inner: &relay,
            honours_from,
            page_bytes: 200,
            asked: RefCell::new(Vec::new()),
        };
        let http = HttpSplitsRelay::new("https://relay.example", &server).unwrap();
        let ben = Device::new("ben", 90);
        let (store, keys) = (ben.store(), ben.keys());
        keys.store_bill_key(&bill_id, &key).unwrap();
        let cursors = SyncCursors::new();
        let sync = SplitsSync::new(&store, &keys, &http).with_cursors(&cursors);
        sync.pull(&bill_id).unwrap();
        for name in ["cat", "dan"] {
            ana_writes(&ana, &relay, &bill_id, name);
            server.asked.borrow_mut().clear();
            let r = sync.pull(&bill_id).unwrap();
            let from = format!("?from={}", cursors.count_of(&bill_id).unwrap() - 2);
            assert!(
                server.asked.borrow()[0].ends_with(&from),
                "{honours_from}: {:?}",
                server.asked.borrow()
            );
            if !honours_from {
                assert_eq!(
                    server.asked.borrow().len(),
                    1,
                    "the whole channel, read once"
                );
            }
            assert_eq!(r.channel.len(), 1);
            assert!(names(&r.entries).contains(&name));
        }
        assert_eq!(
            cursors.count_of(&bill_id),
            Some(relay.fetch(&channel).unwrap().len() as u64)
        );
    }
}
