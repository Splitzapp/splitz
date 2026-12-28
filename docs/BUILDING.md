# Build and test

You need macOS, Flutter (Dart 3.11.4 or later), Rust, Android NDK
28.2.13676358, and Xcode for iOS. The top of `app/tool/native.sh` has the full
list.

Clone both repositories side by side:

```bash
git clone https://github.com/zeconnect/zeconnect.git
git clone https://github.com/Splitzapp/splitz.git
```

## Test

```bash
cd splitz
./ci.sh            # everything CI runs; CI_LANES='^protocol-' for some
```

Device tests are in `app/integration_test/`. Each file's header gives its
command.

## Run a debug build

It pays on testnet and uses a zeconnect mailbox on your machine. In
`zeconnect/mailbox`, run these in two terminals:

```bash
cargo run --bin zeconnect-mailbox -- 127.0.0.1:8787
cargo run --bin zeconnect-ohttp-relay -- 127.0.0.1:8788 http://127.0.0.1:8787/.well-known/ohttp-gateway
```

In `splitz/app`, with the `keys_hash` the mailbox prints:

```bash
tool/native.sh
flutter run --dart-define=SPLITZ_KEYS_HASH=<keys_hash>
```

## Make a release build

It pays on mainnet and needs its servers named. Without `SPLITZ_BILL_RELAY`,
bills travel only by scan.

```bash
PROFILE=release tool/native.sh
SPLITZ_RELAY=https://<mailbox> \
SPLITZ_OHTTP_RELAY=https://<ohttp relay>/ \
SPLITZ_KEYS_HASH=<keys_hash> \
SPLITZ_BILL_RELAY=https://<bill relay> \
  tool/release.sh apk        # or appbundle, ipa
```

The symbols needed to read a stack trace from that build are written to
`build/symbols/<target>`.

## What the tests cover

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
