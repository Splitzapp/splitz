//! §14.6: the obligation of a host that says nothing of the addresses it pays
//! carries only §8.6 `payable` recipients. The same cases as
//! `dart/test/host/payable_reader_test.dart`.

use serde_json::json;
use splitz_core::host::{
    add_expense, base64url_no_pad, create_bill, join_bill, obligation_for, set_rate, BillHost,
    BillLog, PayerObligation, Sent, CREATOR_KEY_BYTES,
};

/// `vectors/address.json`, by case name: one address a request may carry,
/// alone or beside others, and one of each kind it may not.
const CARRIED: [&str; 2] = [
    "unified_orchard_main",
    "zip316_vector_p2pkh_sapling_orchard",
];
const LEFT_OUT: [&str; 6] = [
    "sapling_main",
    "zip316_vector_sapling",
    "zip316_vector_p2pkh_sapling",
    "p2pkh_main",
    "p2sh_main",
    "tex_main",
];

fn address(name: &str) -> String {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../../vectors/address.json");
    let file: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
    file["cases"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| c["name"] == name)
        .unwrap_or_else(|| panic!("no case {name}"))["address"]
        .as_str()
        .unwrap()
        .to_owned()
}

/// States only what the trait requires.
struct Silent(&'static str, u32);

impl BillHost for Silent {
    fn me(&self) -> &str {
        self.0
    }
    fn now(&self) -> String {
        format!("2026-10-28T19:{:02}:00.000Z", 30 + self.1)
    }
    fn random_bytes(&self, byte_count: usize) -> Vec<u8> {
        (0..byte_count).map(|i| i as u8).collect()
    }
    fn broadcast(&self, _: &str) -> Sent {
        unreachable!("nothing is sent")
    }
}

/// Pays whatever a bill names.
struct Every(Silent);

impl BillHost for Every {
    fn me(&self) -> &str {
        self.0.me()
    }
    fn now(&self) -> String {
        self.0.now()
    }
    fn random_bytes(&self, byte_count: usize) -> Vec<u8> {
        self.0.random_bytes(byte_count)
    }
    fn broadcast(&self, uri: &str) -> Sent {
        self.0.broadcast(uri)
    }
    fn reads_address(&self, _: &str) -> bool {
        true
    }
}

/// Ana owes Ben, paid at `ben`, and Cai, paid at `cai`, 10.00 each.
fn owed(host: &dyn BillHost, ben: &str, cai: &str) -> PayerObligation {
    let key = base64url_no_pad(&(0..CREATOR_KEY_BYTES as u8).collect::<Vec<u8>>());
    let spent = |id: &'static str, who: &'static str| {
        let split = json!({"type": "exact", "amounts": {"ana": 1000}});
        add_expense(&Silent(who, 4), id, who, 1000, split, None).unwrap()
    };
    let join = |who: &'static str, name: &str, at: &str| {
        join_bill(&Silent(who, 2), Some(name), Some(at), None, None).unwrap()
    };
    let mut log = BillLog::new(host);
    let refused = log
        .add(vec![
            create_bill(&Silent("ana", 0), "Trip", "EUR", "equal", &key, None).unwrap(),
            join_bill(&Silent("ana", 1), Some("Ana"), None, None, None).unwrap(),
            join("ben", "Ben", ben),
            join("cai", "Cai", cai),
            spent("x1", "ben"),
            spent("x2", "cai"),
            set_rate(&Silent("ana", 5), "EUR", 50_000, None).unwrap(),
        ])
        .unwrap();
    assert!(refused.is_empty(), "{refused:?}");
    obligation_for(host, &log.fold().unwrap()).unwrap().unwrap()
}

#[test]
fn a_host_that_says_nothing_carries_only_payable_addresses() {
    let good = address(CARRIED[0]);
    for name in LEFT_OUT {
        let bad = address(name);
        let o = owed(&Silent("ana", 9), &bad, &good);
        assert_eq!(o.request.payments.len(), 1, "{name}");
        assert_eq!(o.request.payments[0].address, good, "{name}");
        let out: Vec<_> = o.unpayable().iter().map(|u| (&*u.id, u.reason)).collect();
        assert_eq!(out, [("ben", "bad_address")], "{name}");
        assert!(!o.uri().unwrap().contains(&bad), "{name}");
    }
}

#[test]
fn an_orchard_receiver_is_carried_alone_or_beside_others() {
    let [one, beside] = CARRIED.map(address);
    let o = owed(&Silent("ana", 9), &one, &beside);
    assert_eq!(o.request.payments.len(), 2);
    assert!(o.unpayable().is_empty());
}

#[test]
fn a_host_that_pays_every_address_is_handed_them() {
    for name in LEFT_OUT {
        let bad = address(name);
        let o = owed(&Every(Silent("ana", 9)), &bad, &address(CARRIED[0]));
        assert!(o.unpayable().is_empty(), "{name}");
        assert!(o.uri().unwrap().contains(&bad), "{name}");
    }
}
