# Changelog

## Unreleased

- `WalletBillHost(readsAddress:)` defaults to `isPayableAddress` (§14.6). A
  wallet that also pays transparent or Sapling addresses passes its own
  reader.
- `displayText` removes every character zeconnect CONNECT §6.2 rule 8 bars,
  a variation selector without its base among them, and shows text that draws
  nothing as empty (§9.1).

## 0.1.0

First release, against `splitz_core` 1.0.0.

What a wallet needs around the protocol: the seam of `SPEC.md` §15, entry
signing and verification, sealing for a relay, the store and its sync, where
bill keys and the signing identity live, swaps, and activity.
