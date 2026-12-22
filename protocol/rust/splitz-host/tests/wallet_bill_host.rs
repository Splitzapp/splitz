//! §14.6 for a wallet reached through `WalletBillHost`: the obligation
//! carries §8.6 `payable` recipients, or those the wallet's own reader takes.

mod support;

use splitz_core::host::{
    add_expense, create_bill, join_bill, obligation_for, set_rate, BillLog, PayerObligation,
};
use splitz_host::WalletBillHost;
use support::FakeWallet;

const ORCHARD: &str = "u1dkexuffyluxzxpxmf57xnr7m29hnregt05cgv7kcfds48qdl7pwz8q6qppqtparrmdykzh88a2x34qmmf0z4znz858pzlsy60utnnevj";
const SAPLING_ONLY_UA: &str = "u187vrwl4ampyxd5m6aj38n4ndkmj8v6gs97hkt23aps3sn5k89a0gk2smluexgdprcrtm56ezc5c7tjwlrnnl79tjtrxmqd42c5mpyz7g";
const SAPLING: &str =
    "zs17mwa3genzw087ngxjxyahwjwlpjt2xyl362h0d8trm9mugwcw2d2560l5dzgfczqgfpg7scqy6l";
const P2PKH: &str = "t1LYEqM7JNuDdrX9WJFWHjNzpUt8qAZG26W";

/// Ana owes Ben, paid at `ben_paid`, 45.00 EUR; read by `reads` when given.
fn owed(ben_paid: &str, reads: Option<&dyn Fn(&str) -> bool>) -> PayerObligation {
    let (ana, ben) = (FakeWallet::ana(), FakeWallet::new("ben", None));
    let a = match reads {
        Some(reads) => WalletBillHost::new(&ana).reading_with(reads),
        None => WalletBillHost::new(&ana),
    };
    let b = WalletBillHost::new(&ben);
    let key = splitz_host::base64url_encode(&support::seed_for("ana"));
    let mut entries = vec![create_bill(&a, "Dinner", "EUR", "equal", &key, None).unwrap()];
    ana.tick();
    ben.tick();
    entries.push(join_bill(&a, Some("Ana"), None, None, None).unwrap());
    entries.push(join_bill(&b, Some("Ben"), Some(ben_paid), None, None).unwrap());
    ana.tick();
    ben.tick();
    let split = serde_json::json!({"type": "equal", "among": ["ana", "ben"]});
    entries.push(add_expense(&b, "x1", "ben", 9000, split, None).unwrap());
    entries.push(set_rate(&a, "EUR", 50_000, None).unwrap());
    let mut log = BillLog::new(&a);
    assert!(log.add(entries).unwrap().is_empty());
    obligation_for(&a, &log.fold().unwrap()).unwrap().unwrap()
}

#[test]
fn a_wallet_that_states_no_reader_pays_only_payable_addresses() {
    let o = owed(ORCHARD, None);
    assert_eq!(o.request.payments[0].address, ORCHARD);
    assert!(o.unpayable().is_empty());
    for bad in [SAPLING_ONLY_UA, SAPLING, P2PKH] {
        let o = owed(bad, None);
        assert!(o.request.payments.is_empty(), "{bad}");
        assert_eq!(o.uri(), None, "{bad}");
        assert_eq!(o.unpayable()[0].reason, "bad_address", "{bad}");
    }
}

#[test]
fn a_wallets_own_reader_decides_in_its_place() {
    let transparent_too =
        |a: &str| splitz_core::is_payable_address(a) || splitz_core::is_transparent_address(a);
    let o = owed(P2PKH, Some(&transparent_too));
    assert_eq!(o.request.payments[0].address, P2PKH);
    let o = owed(SAPLING, Some(&transparent_too));
    assert_eq!(o.unpayable()[0].reason, "bad_address");
    let none = |_: &str| false;
    let o = owed(ORCHARD, Some(&none));
    assert_eq!(o.unpayable()[0].reason, "bad_address");
}
