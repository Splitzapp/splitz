# Changelog

## Unreleased

- `BillHost.readsAddress` defaults to `isPayableAddress`: only a Unified Address with
  an Orchard receiver is paid, and others are reported `bad_address` (§14.6). A wallet
  that also pays other addresses overrides it.
- `FoldResult.replacedAddresses` lists every payout that a participant with no bound
  key has replaced, by slot, asset and chain. Before, it listed only the first address
  (§10.3). Nothing changes for a participant with a bound key.
- `amendmentOf` is null for a set-aside amendment that states `id` when its target does
  not, even as `null` (§10.4).

## 1.0.0 — 2026-09-19

- First release, wire format version 1: all of `SPEC.md`.
