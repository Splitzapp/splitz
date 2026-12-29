# Changelog

## Unreleased

- `WalletBillHost(readsAddress:)` defaults to `isPayableAddress` (§14.6). A wallet that
  also pays transparent or Sapling addresses passes its own reader.
- `displayText` removes every character that zeconnect CONNECT §6.2 rule 8 bars,
  including a variation selector without its base. Text that draws nothing is shown as
  empty (§9.1).

## 0.1.0

- First release, for `splitz_core` 1.0.0.
