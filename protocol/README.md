# Splitz protocol

Splitz lets friends split a bill and settle it in Zcash. Everyone adds what
they spent. Splitz works out who owes whom in the fewest payments, and gives
each payer one Zcash payment request for everything they owe.

This is a specification and a library, not an app. A wallet builds its screens
on it and keeps its own keys, storage and sending (`SPEC.md` §13).

## Features

- Invite people by link, QR code or pasted code (§11).
- Split expenses equally, by amounts, by percentage, by shares or by item (§4).
- Settle with the fewest payments: the true minimum for up to 14 people.
- Get paid in ZEC, in another asset by swap, or in cash (§9.1).
- Pay everyone in one transaction, a swap included (§14.10).
- Close a bill for settling; a changed expense reopens it (§10.9).
- Count a payment only when the person paid confirms it (§10.5).
- Never ask for a debt twice, or for more than is still owed (§14.4).
- Merge a name typed by hand into the person who joined, or take someone off
  (§14.11, §10.8).
- Use whole smallest units, never floating point: every device gets the same
  split.
- Sync through a relay that only ever holds encrypted entries.

## Use it

- **In a wallet:** follow `INTEGRATING.md`, with samples in Dart, Rust, Kotlin and
  JavaScript. Your wallet provides seven things: sending, a secret store, storage,
  a relay, exchange rates, swaps and its account details (§15).
- **To see it run:** `cd dart && dart run example/dinner.dart` prints a shared bill,
  the fewest payments that settle it, and one payer's payment request.

## Repository

| | |
|---|---|
| `dart/`, `rust/splitz-core` | the protocol, in Dart and in Rust |
| `splitz_host/`, `rust/splitz-host` | the wallet layer: signing, storage, sync, swaps |
| `rust/splitz-ffi`, `tools/package` | the binding for Kotlin, Swift and JavaScript, and its packages |
| `tools/relay` | a local relay and its tests; the deployed Worker is `tools/relay/cloudflare` |
| `vectors/` | 1081 cases in 24 files, for any language |
| `tools/` | more checks |

The app in `../app` uses both Dart packages by path.

## Development

Needs Dart 3.11.4+ and Rust 1.88+:

```
cd dart && dart test
cd splitz_host && dart test
cd rust && cargo test
```

More checks: Dart and Rust against each other on generated inputs
(`tools/differential`), the spec's figures against the code (`tools/spec`), outside
readers (`tools/oracle`), a whole bill in Kotlin, Swift, Dart and JavaScript
(`tools/ffi`), and a real transaction on a local chain
(`tools/regtest/run.sh prove`, needs Docker).

The test cases come from a third implementation, written only from the spec. One
author wrote all three, so they catch mistakes in code better than a misreading of
the spec.

## Conformance

An implementation conforms when it reproduces every case in `vectors/` and
follows §14. `SPEC.md` §12 lists 97 reasons the library refuses something. Each
has a test case except `bill_not_scalar_values`, which each implementation tests
in its own suite. See `CONFORMANCE.md`.

## Docs

- `SPEC.md`: the protocol.
- `INTEGRATING.md`: adding Splitz bills to a wallet.
- `CONFORMANCE.md`: writing your own implementation.
- `vectors/README.md`: the test case format.

## License

MIT or Apache-2.0, at your choice. See `LICENSE-MIT` and `LICENSE-APACHE`.
