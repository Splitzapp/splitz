# Changelog

## Unreleased

- `BillHost.readsAddress` defaults to `isPayableAddress` (§14.6): an
  obligation carries only recipients with a Unified Address that has an
  Orchard receiver, and reports the rest `bad_address`. A host whose wallet
  also pays other addresses overrides it.
- `FoldResult.replacedAddresses` lists every payout an unbound participant's
  new record no longer declares, by slot, asset and chain, where it listed the
  first address alone (§10.3). A bound participant's is unchanged.
- `amendmentOf` is null for a set-aside amendment that states `id` where its
  target leaves it out, even as `null` (§10.4).

## 1.0.0 — 2026-09-19

First release, and wire format version 1.

Implements `SPEC.md` in full: the five split methods, exact integer money,
minimal settlement with coverage attribution, the append-only log, and ZIP 321
output. Every entry id is the digest of its entry (§9.5), so no re-pushed copy
can displace a genuine one.
