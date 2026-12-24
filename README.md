![Splitz](.github/assets/banner.png)

# Splitz

Splitz is an app for splitting bills with anyone and settling them in
shielded Zcash. It never holds your keys: your own wallet shows its
approval screen, signs and sends every payment.

https://github.com/user-attachments/assets/1d1866e9-2de1-4517-a205-1997aeec91cf

Four people share a bill. Nik pays Kamal and Tony in one shielded
transaction from Vizor, Josh pays Tony, and each payee confirms what
arrived.

## Features

- Create a bill, add expenses, and split each one among the people who
  shared it.
- Invite people by QR code or by a code they paste.
- See who owes whom, cut down to the fewest payments.
- Pay everyone you owe in one shielded transaction from a connected wallet.
  Paying in ZEC needs a wallet that supports zeconnect.
- Pay a debt owed in USDC through a NEAR Intents swap, or settle in cash.
- A payment counts once the person paid confirms it.
- Pays Unified Addresses with an Orchard receiver only (into Ironwood after
  NU6.3); transparent addresses, and Sapling addresses since NU8 (ZIP 219),
  are refused.
- Bills are stored encrypted on the device and sync through a relay that
  only holds encrypted entries.
- Release builds send all traffic over Tor.

## Connecting a Wallet

Splitz pairs with a wallet over [zeconnect](https://github.com/zeconnect/zeconnect),
an encrypted session with post-quantum key agreement (X25519 + ML-KEM-768).
Open the pairing offer in the wallet and check that both screens show the
same 6-digit code. After that, the wallet gets each payment request on its
own approval screen.

## Build From Source

Builds on macOS. Needs Flutter (Dart 3.11.4 or later), Rust with the iOS
and Android targets, Android NDK 28.2.13676358, and Xcode for iOS. The
full list is at the top of `app/tool/native.sh`. zeconnect must be checked
out next to this repository:

```bash
git clone https://github.com/zeconnect/zeconnect.git
git clone https://github.com/Splitzapp/splitz.git
```

A debug build pays on testnet and talks to a zeconnect mailbox on the
development machine. Start the mailbox and its relay, then pass the
`keys_hash` the mailbox prints:

```bash
cd zeconnect/mailbox
cargo run --bin zeconnect-mailbox -- 127.0.0.1:8787
cargo run --bin zeconnect-ohttp-relay -- 127.0.0.1:8788 http://127.0.0.1:8787/.well-known/ohttp-gateway

cd splitz/app
tool/native.sh
flutter run --dart-define=SPLITZ_KEYS_HASH=<keys_hash>
```

A release build pays on mainnet and needs its servers named. The bill relay
is optional; without it, bills travel only by scan.

```bash
PROFILE=release tool/native.sh
SPLITZ_RELAY=https://<mailbox> \
SPLITZ_OHTTP_RELAY=https://<ohttp relay>/ \
SPLITZ_KEYS_HASH=<keys_hash> \
SPLITZ_BILL_RELAY=https://<bill relay> \
  tool/release.sh apk        # or appbundle, ipa
```

`tool/release.sh` refuses a native library that is not a release build of
the current sources, and obfuscates the Dart code. The symbols needed to
read a stack trace from that build are written to `build/symbols/<target>`.

## Development

```bash
cd app && tool/test.sh
cd protocol/dart && dart test
cd protocol/splitz_host && dart test
cd protocol/rust && cargo test
./ci.sh            # every offline lane, as CI runs them; CI_LANES='^protocol-' for some
```

Device tests are in `app/integration_test/`. Each file's header gives the
command to run it.

## Testing

Every push runs `ci.sh` on GitHub: the bill protocol in Dart and Rust with
shared vectors, a differential lane between the two implementations, the
Kotlin, Dart and Node bindings, a check that every MUST in `SPEC.md` has a
vector or a test, and the app's analysis and host tests against the native
library and a local mailbox. A daily job checks the bill protocol's swap
client (`splitz_host`; the app itself pays USDC through the paired wallet's
swap) and the price sources against the live services; the swap request is sent as a dry
run, so it moves nothing.

Device tests (`app/integration_test/`) run on an Android emulator against a
release build of the native library:

- pairing with a wallet, confirming the code, settling two payees in one
  request and recording the wallet's answer
- a USD bill where you owe two people settled in one request
- sharing a bill, joining it from another device and seeing entries arrive
- a USDC debt paid by the connected wallet's swap; cash recorded by hand
- the release library over Tor in a non-debug build
- nothing left behind after a reset

End to end with a real wallet, a development build of Vizor with zeconnect
has paired with Splitz and paid from its own approval screen: on regtest, and
on mainnet with small amounts, where one shielded transaction paid every
creditor of a bill and a USDC debt was paid through the wallet's swap.

## Repository

| | |
|---|---|
| `app/` | The Flutter app. |
| `protocol/` | The bill protocol: specification, Dart and Rust implementations, and the bill relay. |
| `docs/` | `APP.md`, how the app applies the protocol; `THREAT-MODEL.md`; `PRIVACY.md`, the privacy policy. |

## Notes

- Splitz never holds spending keys. Your wallet builds, signs and sends
  every payment.
- No released wallet supports zeconnect yet. Until one does, Splitz cannot
  send a payment; cash can still be recorded.
- The post-quantum protection covers the session between Splitz and your
  wallet. Payments on chain use Zcash's own cryptography.
- Most of the code and documentation here was written with AI tools (Claude
  Code). The maintainer directs the work and is responsible for all of it.
- This code has not had an external audit. Don't use it with money you
  can't afford to lose.
- A USDC swap deposit goes to a transparent address, so its amount and
  timing are public on chain.
- The bill relay sees encrypted entries and when they arrive, not what is
  in them.

## License

MIT or Apache-2.0, at your option.
