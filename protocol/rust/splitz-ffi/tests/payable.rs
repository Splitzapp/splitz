//! §14.6 through the binding: `obligation_of`, `obligation_via` and
//! `combined_send` carry only recipients §8.6 answers `payable`.

use std::collections::HashMap;

use splitz_ffi::{
    add_expense_entry, close_entry_for, combined_send, create_bill_entry, identity_key_from_seed,
    join_bill_entry, obligation_of, obligation_via, parse_address, participant_id_for_key,
    set_rate_entry, HostFacts, Payout, SplitzError, SwapQuote, TradableAsset,
};

const ORCHARD: &str = "u1dkexuffyluxzxpxmf57xnr7m29hnregt05cgv7kcfds48qdl7pwz8q6qppqtparrmdykzh88a2x34qmmf0z4znz858pzlsy60utnnevj";
const SAPLING_ONLY_UA: &str = "u187vrwl4ampyxd5m6aj38n4ndkmj8v6gs97hkt23aps3sn5k89a0gk2smluexgdprcrtm56ezc5c7tjwlrnnl79tjtrxmqd42c5mpyz7g";
const P2PKH_SAPLING_UA: &str = "u1l8xunezsvhq8fgzfl7404m450nwnd76zshscn6nfys7vyz2ywyh4cc5daaq0c7q2su5lqfh23sp7fkf3kt27ve5948mzpfdvckzaect2jtte308mkwlycj2u0eac077wu70vqcetkxf";
const SAPLING: &str =
    "zs17mwa3genzw087ngxjxyahwjwlpjt2xyl362h0d8trm9mugwcw2d2560l5dzgfczqgfpg7scqy6l";
const P2PKH: &str = "t1LYEqM7JNuDdrX9WJFWHjNzpUt8qAZG26W";
const TEX: &str = "tex1r5lveeuvu63xehk8anrf9krdu552usflm06ff3";
const REFUSED: [&str; 5] = [SAPLING_ONLY_UA, P2PKH_SAPLING_UA, SAPLING, P2PKH, TEX];

struct Device {
    seed: String,
    key: String,
    me: String,
}

impl Device {
    fn new(byte: u8) -> Self {
        let seed = splitz_host::base64url_encode(&[byte; 32]);
        let key = identity_key_from_seed(seed.clone()).unwrap();
        let me = participant_id_for_key(key.clone()).unwrap();
        Self { seed, key, me }
    }

    fn facts(&self, minute: u32) -> HostFacts {
        HostFacts {
            me: self.me.clone(),
            now: format!("2026-10-28T19:{minute:02}:00.000Z"),
            nonce: vec![7; 16],
            pays_every_address: None,
        }
    }
}

fn zec(address: &str) -> Payout {
    Payout {
        kind: "zec".into(),
        address: Some(address.into()),
        asset: None,
        chain: None,
    }
}

fn usdc() -> Payout {
    Payout {
        kind: "swap".into(),
        address: Some("0xbenbase".into()),
        asset: Some("USDC".into()),
        chain: Some("base".into()),
    }
}

/// Ana owes Ben 40.00 EUR and Cai 20.00 EUR, on a closed bill.
fn bill(ben_paid: Vec<Payout>, cai_paid: &str) -> (Device, Device, Device, String, Vec<String>) {
    let (ana, ben, cai) = (Device::new(1), Device::new(90), Device::new(40));
    let create = create_bill_entry(
        ana.facts(1),
        "Trip".into(),
        "EUR".into(),
        "equal".into(),
        ana.key.clone(),
        None,
        ana.seed.clone(),
    )
    .unwrap();
    let id = serde_json::from_str::<serde_json::Value>(&create).unwrap()["id"]
        .as_str()
        .unwrap()
        .to_owned();
    let join = |d: &Device, name: &str, pay_to: Option<&str>, payouts: Vec<Payout>| {
        join_bill_entry(
            d.facts(2),
            id.clone(),
            Some(name.into()),
            pay_to.map(str::to_owned),
            Some(d.key.clone()),
            payouts,
            d.seed.clone(),
        )
        .unwrap()
    };
    let spent = |d: &Device, expense: &str, amount: i64| {
        add_expense_entry(
            d.facts(3),
            id.clone(),
            expense.into(),
            d.me.clone(),
            amount,
            serde_json::json!({"type": "equal", "among": [ana.me, d.me]}).to_string(),
            None,
            d.seed.clone(),
        )
        .unwrap()
    };
    let mut entries = vec![
        create,
        join(&ana, "Ana", None, vec![]),
        join(&ben, "Ben", None, ben_paid),
        join(&cai, "Cai", Some(cai_paid), vec![]),
        spent(&ben, "x1", 8000),
        spent(&cai, "x2", 4000),
        set_rate_entry(
            ana.facts(4),
            id.clone(),
            "EUR".into(),
            51_234,
            None,
            ana.seed.clone(),
        )
        .unwrap(),
    ];
    entries.push(
        close_entry_for(ana.facts(5), id.clone(), entries.clone(), ana.seed.clone()).unwrap(),
    );
    (ana, ben, cai, id, entries)
}

fn quote() -> SwapQuote {
    SwapQuote {
        deposit_address: "t1deposit000000000000000000000000".into(),
        recipient: Some("0xbenbase".into()),
        deposit_memo: None,
        // ceil(4000 * 10^8 / 51234)
        amount_in_zatoshi: 7_807_316,
        amount_out: "40000000".into(),
        min_amount_out: None,
        asset: TradableAsset {
            asset_id: "nep141:base-usdc".into(),
            symbol: "USDC".into(),
            chain: "base".into(),
            decimals: 6,
        },
        deadline: "2099-01-01T00:00:00.000Z".into(),
        reference: Some("intent-1".into()),
    }
}

#[test]
fn parse_address_answers_payable_by_the_orchard_receiver() {
    assert!(parse_address(ORCHARD.into()).unwrap().payable);
    for address in REFUSED {
        assert!(!parse_address(address.into()).unwrap().payable, "{address}");
    }
}

#[test]
fn an_obligation_leaves_out_an_address_that_is_not_payable() {
    for bad in REFUSED {
        let (ana, ben, _, id, entries) = bill(vec![zec(bad)], ORCHARD);
        let request = obligation_of(ana.facts(9), id, entries)
            .unwrap()
            .unwrap()
            .request;
        assert_eq!(request.payments.len(), 1, "{bad}");
        assert_eq!(request.unpayable.len(), 1, "{bad}");
        assert_eq!(request.unpayable[0].id, ben.me);
        assert_eq!(request.unpayable[0].reason, "bad_address");
        let uri = request.uri.unwrap();
        assert!(uri.contains(ORCHARD) && !uri.contains(bad), "{uri}");
    }
}

#[test]
fn a_payout_the_payer_chooses_is_held_to_the_same_rule() {
    let pays = |address: &str| {
        let (ana, ben, _, id, entries) = bill(vec![usdc(), zec(address)], ORCHARD);
        let via = HashMap::from([(ben.me.clone(), 1)]);
        obligation_via(ana.facts(9), id, entries, via)
            .unwrap()
            .unwrap()
            .request
    };
    let request = pays(SAPLING_ONLY_UA);
    assert_eq!(request.unpayable[0].reason, "bad_address");
    assert_eq!(request.payments.len(), 1);
    let request = pays(ORCHARD);
    assert!(request.unpayable.is_empty());
    assert_eq!(request.payments.len(), 2);
}

#[test]
fn one_transaction_with_a_deposit_carries_no_unpayable_address() {
    let send = |cai_paid: &str, every: bool| {
        let (ana, ben, _, id, entries) = bill(vec![usdc()], cai_paid);
        let facts = HostFacts {
            pays_every_address: Some(every),
            ..ana.facts(9)
        };
        combined_send(
            facts,
            id,
            entries,
            quote(),
            ben.me,
            4000,
            "2026-10-28T20:00:00.000Z".into(),
        )
    };
    let plan = send(ORCHARD, false).unwrap();
    assert!(plan.uri.contains(ORCHARD), "{}", plan.uri);
    for bad in REFUSED {
        match send(bad, false) {
            Err(SplitzError::Protocol { code, .. }) => assert_eq!(code, "zip321_no_payments"),
            other => panic!("{bad}: {other:?}"),
        }
    }
    assert!(send(SAPLING, true).unwrap().uri.contains(SAPLING));
}

#[test]
fn a_wallet_that_pays_every_address_is_handed_them() {
    for address in REFUSED {
        let (ana, _, _, id, entries) = bill(vec![zec(address)], ORCHARD);
        let facts = HostFacts {
            pays_every_address: Some(true),
            ..ana.facts(9)
        };
        let request = obligation_of(facts, id, entries).unwrap().unwrap().request;
        assert!(request.unpayable.is_empty(), "{address}");
        assert!(request.uri.unwrap().contains(address));
    }
}
