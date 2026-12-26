//! A pull reads a channel a page at a time (§15.5) and keeps only what opens
//! under the bill's key, however much the relay answers. The same cases as
//! splitz_host's sync_pages_test.dart.

mod support;

use std::cell::{Cell, RefCell};

use serde_json::json;
use splitz_core::host::{create_bill, join_bill};
use splitz_host::{
    channel_for_bill, BillStore, HttpSplitsRelay, HttpTransport, InMemoryBillStorage,
    InMemorySecretStore, Randomness, Sealing, SplitsKeys, SplitsRelay, SplitsSync, SyncCursors,
    WalletBillHost,
};
use support::FakeWallet;

struct Counter(Cell<u8>);

impl Randomness for Counter {
    fn bytes(&self, count: usize) -> Vec<u8> {
        (0..count)
            .map(|_| {
                self.0.set(self.0.get().wrapping_add(1));
                self.0.get()
            })
            .collect()
    }
}

type Answer = Box<dyn Fn(u64) -> serde_json::Value>;

/// A relay over HTTP holding `blobs` in one channel, three to a page, or
/// answering what `answer` writes when set.
#[derive(Default)]
struct Server {
    blobs: RefCell<Vec<String>>,
    answer: RefCell<Option<Answer>>,
    asked: RefCell<Vec<u64>>,
}

impl HttpTransport for Server {
    fn post(&self, _url: &str, _body: &str) -> Result<String, String> {
        Ok(r#"{"ok":true}"#.to_owned())
    }

    fn get(&self, url: &str) -> Result<String, String> {
        let from: u64 = url.rsplit("?from=").next().unwrap().parse().unwrap();
        self.asked.borrow_mut().push(from);
        if let Some(answer) = &*self.answer.borrow() {
            return Ok(answer(from).to_string());
        }
        let blobs = self.blobs.borrow();
        let start = (from as usize).min(blobs.len());
        let end = (start + 3).min(blobs.len());
        let mut page = json!({ "blobs": blobs[start..end] });
        if end < blobs.len() {
            page["next"] = json!(end);
        }
        Ok(page.to_string())
    }
}

struct Bill {
    wallet: FakeWallet,
    storage: InMemoryBillStorage,
    secrets: InMemorySecretStore,
    random: Counter,
    id: String,
    key: String,
    server: Server,
}

impl Bill {
    /// A create and nine joins in the channel, and a device that holds the
    /// key and none of them.
    fn new() -> Self {
        let wallet = FakeWallet::new("ana", Some("u1ana"));
        let secrets = InMemorySecretStore::default();
        let random = Counter(Cell::new(1));
        let key = SplitsKeys::new(&secrets, &random).generate_key();
        let create = create_bill(
            &WalletBillHost::new(&wallet),
            "Dinner",
            "EUR",
            "equal",
            &"A".repeat(43),
            None,
        )
        .unwrap();
        let id = create["id"].as_str().unwrap().to_owned();
        SplitsKeys::new(&secrets, &random)
            .store_bill_key(&id, &key)
            .unwrap();
        let bill = Self {
            wallet,
            storage: InMemoryBillStorage::default(),
            secrets,
            random,
            id,
            key,
            server: Server::default(),
        };
        let first = Sealing.seal(&create, &bill.key).unwrap();
        bill.server.blobs.borrow_mut().push(first);
        bill.write("p", 9);
        bill
    }

    fn sealed(&self, name: &str, n: usize) -> Vec<String> {
        (0..n)
            .map(|i| {
                self.wallet.tick();
                let name = format!("{name}{i}");
                let join = join_bill(
                    &WalletBillHost::new(&self.wallet),
                    Some(&name),
                    Some(&format!("u1{name}")),
                    None,
                    None,
                )
                .unwrap();
                Sealing.seal(&join, &self.key).unwrap()
            })
            .collect()
    }

    fn write(&self, name: &str, n: usize) {
        let blobs = self.sealed(name, n);
        self.server.blobs.borrow_mut().extend(blobs);
    }

    fn pull(&self, cursors: Option<&SyncCursors>) -> splitz_host::SyncResult {
        let relay = HttpSplitsRelay::new("https://relay.example", &self.server).unwrap();
        let store = BillStore::new(&self.storage);
        let keys = SplitsKeys::new(&self.secrets, &self.random);
        let sync = SplitsSync::new(&store, &keys, &relay);
        match cursors {
            Some(c) => sync.with_cursors(c).pull(&self.id).unwrap(),
            None => sync.pull(&self.id).unwrap(),
        }
    }

    fn genuine(&self) -> Vec<String> {
        self.server.blobs.borrow().clone()
    }
}

#[test]
fn a_channel_of_several_pages_is_read_whole_and_its_tail_after_that() {
    let bill = Bill::new();
    let cursors = SyncCursors::new();
    let first = bill.pull(Some(&cursors));
    assert_eq!(bill.server.asked.take(), [0, 3, 6, 9]);
    assert_eq!(first.entries.len(), 10);
    assert_eq!(first.channel, bill.genuine().into_iter().collect());
    bill.write("q", 5);
    let second = bill.pull(Some(&cursors));
    assert_eq!(bill.server.asked.take(), [9, 12], "from the last blob read");
    assert_eq!((second.entries.len(), second.channel.len()), (15, 5));
}

#[test]
fn blobs_that_do_not_open_are_counted_and_not_kept() {
    let bill = Bill::new();
    let genuine = bill.genuine();
    let held = genuine.clone();
    *bill.server.answer.borrow_mut() = Some(Box::new(move |from| {
        let junk: Vec<String> = (0..50)
            .map(|i| format!("AQ{}", "Z".repeat(100 + i)))
            .collect();
        let blobs = if from == 0 { &held } else { &junk };
        let mut page = json!({ "blobs": blobs });
        if from < 1000 {
            page["next"] = json!(from + blobs.len() as u64);
        }
        page
    }));
    let pulled = bill.pull(Some(&SyncCursors::new()));
    assert_eq!(pulled.entries.len(), 10);
    assert_eq!(pulled.channel, genuine.into_iter().collect());
    assert_eq!(pulled.unopenable, (bill.server.asked.take().len() - 1) * 50);
}

#[test]
fn a_blob_of_the_bill_answered_again_on_every_page_is_kept_once() {
    let bill = Bill::new();
    let genuine = bill.genuine();
    let held = genuine.clone();
    *bill.server.answer.borrow_mut() = Some(Box::new(move |from| {
        let mut page = json!({ "blobs": held });
        if from < 1000 {
            page["next"] = json!(from + held.len() as u64);
        }
        page
    }));
    let pulled = bill.pull(None);
    assert!(bill.server.asked.take().len() > 100);
    assert_eq!(pulled.channel, genuine.into_iter().collect());
    assert_eq!((pulled.unopenable, pulled.entries.len()), (0, 10));
}

#[test]
fn a_channel_begun_again_is_noticed_on_its_first_page_then_read_whole() {
    let bill = Bill::new();
    let cursors = SyncCursors::new();
    bill.pull(Some(&cursors));
    let again = bill.sealed("r", 16);
    *bill.server.blobs.borrow_mut() = again.clone();
    bill.server.asked.take();
    let pulled = bill.pull(Some(&cursors));
    assert_eq!(bill.server.asked.take(), [9, 0, 3, 6, 9, 12, 15]);
    assert_eq!(pulled.channel, again.into_iter().collect());
    assert_eq!(pulled.entries.len(), 26);
}

#[test]
fn a_relay_that_ignores_the_index_is_read_as_the_whole_channel() {
    let bill = Bill::new();
    let cursors = SyncCursors::new();
    bill.pull(Some(&cursors));
    bill.write("late", 1);
    let all = bill.genuine();
    let held = all.clone();
    *bill.server.answer.borrow_mut() = Some(Box::new(move |_| json!({ "blobs": held })));
    bill.server.asked.take();
    let pulled = bill.pull(Some(&cursors));
    assert_eq!(bill.server.asked.take(), [9]);
    assert_eq!(pulled.channel, [all[10].clone()].into());
    assert_eq!(pulled.entries.len(), 11);
}

#[test]
fn a_page_is_asked_for_only_once_the_one_before_it_is_taken() {
    let bill = Bill::new();
    let relay = HttpSplitsRelay::new("https://relay.example", &bill.server).unwrap();
    let channel = channel_for_bill(&bill.id);
    relay
        .fetch_pages(&channel, 0, &mut |page| {
            assert_eq!(page.len(), 3);
            Ok(false)
        })
        .unwrap();
    assert_eq!(bill.server.asked.take(), [0]);
    assert_eq!(relay.fetch_from(&channel, 4).unwrap(), bill.genuine()[4..]);
}
