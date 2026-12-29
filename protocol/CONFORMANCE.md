# Implementing splitz

How to write your own implementation of the protocol and check it. `SPEC.md` has
the rules. Where this page and `SPEC.md` differ, `SPEC.md` is right.

## What conformance means

An implementation must do three things.

**1. Reproduce the corpus.** `vectors/` holds 1080 cases across 24 files. Each
case has a `name`, its inputs, and `expect` (the value you must produce) or
`error` (the §12 code you must refuse with). `vectors/README.md` describes each
file.

**Refusing for the wrong reason is a failure.** "This bill is from a newer
version" and "this bill is damaged" tell a person to do different things.

**2. Keep the rules the corpus cannot test.** Check these as well:

- two implementations give the same answers to the same operations
  (`tools/differential/`);
- merging twice, or in another order, gives the same log (§10.2), on generated
  logs;
- §9.3's instants match an independent reader (`tools/oracle/`).

**3. Keep §14, the rules for the wallet.** `vectors/withholdings.json` and
`vectors/writers.json` test part of it. Without §14, an implementation can keep
§1–§12 and still ask somebody to pay a debt twice, or send money to whoever
copied an id. A wallet that does not keep §14 is not conformant.

## What the host supplies

The host is the wallet around the library. It supplies (§14.1):

| | Rule |
|---|---|
| the participant id it speaks as | §10.4 decides what that id may do |
| the address it is paid at, or none | a participant with none is reported (§8.5), never dropped |
| a clock giving §9.3 instants | never read it during a fold |
| unpredictable randomness | §9.4 makes a bill id from a nonce |
| a way to send, with three answers | built but not broadcast is neither sent nor failed (§14.3) |
| optionally, a signer and a verifier | §10.6 fixes the message they cover |

## Numbers

**Every amount MUST fit in a signed 64-bit integer** (§2.2), and so must every
total, sum and intermediate product of amounts.

**In JavaScript and TypeScript, use BigInt everywhere**, not `number`: a `number`
is exact only up to 2^53−1. `tools/web-target/run.sh` shows that the Dart
implementation refuses to compile to JavaScript for this reason.

Rust, Go, Swift, Kotlin, Java, C#, Python and native Dart need nothing special.

## Determinism

Two devices with the same entries must produce the same bill, byte for byte. So:

- compare identifiers by their UTF-8 bytes (§2.3), not with the language's own
  string comparison;
- sort by §2.3 before you go through a hash map;
- never use floating point near an amount;
- never read a clock, a locale, a random source or the disk during a fold;
- resolve §10.7 over all entries, not only the live ones.

## Running the corpus

Each case is JSON data: load it, run the inputs, and compare. Two short examples
are `dart/test/conformance_test.dart` and
`rust/splitz-core/tests/conformance.rs`. `vectors/README.md` says how to compare.

Test your harness too: remove a rule from your code and check that a case fails.
If every case still passes, the harness is not testing that rule.

## Lanes CI does not run

A lane is one check in `ci.sh`. `.github/workflows/ci.yml` runs twelve protocol
jobs and the app. It does not run these eleven, so a change that breaks one is
only found by running it by hand:

| lane | what it needs |
|---|---|
| `tools/ffi/swift.sh` | Xcode, and `tools/package/ios.sh` run first |
| `tools/ffi/swift-simulator.sh` | the same, plus a booted iOS simulator |
| `tools/ffi/aar-consumer.sh` | Gradle, the Android SDK, and the NDK |
| `tools/ffi/aar-device.sh` | the same, plus a booted emulator or a device |
| `tools/ffi/flutter.sh` | the Flutter SDK |
| `tools/regtest/run.sh` | Docker, and a chain it brings up |
| `relay-worker-store` in `ci.sh` | Node with `node:sqlite` |
| `tools/relay/cloudflare/test.sh` | the same, and wrangler |
| `tools/package/ios.sh` | Xcode and the Apple targets |
| `tools/package/android.sh` | the Android NDK; Gradle and the SDK for the AAR |
| `tools/package/npm.sh` | node and npm; it builds only for the machine it runs on |

These lanes say whether the packages can be shipped. Conformance needs only the
corpus and the differential lanes.

`tools/package/publish-preflight.sh` is not a lane. It only reads, and says
whether anything may be published yet.
