# Changelog

## Unreleased

Breaking:

- `Invite::expiry` is `Option<i64>`, was `Option<u64>` (§11.1).
- `INVITE_VERSION` is `i64`, was `u32`. An invite whose `v` is between 2^32 and 2^63 is
  now refused with `invite_future_version`, was `invite_missing_version`.
- `render_invite` returns `Result<String>`, was `String`. It refuses an expiry that the
  parser would refuse.

Changed:

- `FoldResult::replaced_addresses` lists every payout that a participant with no bound
  key has replaced, by slot, asset and chain. Before, it listed only the first address
  (§10.3). Nothing changes for a participant with a bound key.
- A payload body nests at most 64 deep (§11.2), and its `v` has the same bound as an
  invite's (§11.1).
- Only a `splitz1:` payload carries an `invite`, and the `invite` must be an object.
- An entry whose payload cannot be decoded is set aside. Before, the whole bill could
  not be decoded.
- The package no longer contains `tests/`.

New exports from the crate root:

- the bill model: `Bill`, `Participant`, `Expense`, `PaymentRecord`, `Payout`,
  `Settlement`, `SettlementPlan`, `DirectDebt`, `Position`;
- results: `FoldResult`, `SetAside`, `ReplacedAddress`, `ScannedPayload`, `SealedFrame`;
- functions: `derive_entry_id`, `order_entries`, `confirmation_rule`,
  `canonical_instant`, `decode_rate`, `decode_participant`, `decode_expense`,
  `decode_payment`, `qchar`, `bounded_label`, `strip_scan_padding` and the UTF-8
  ordering helpers;
- every `MAX_*`, `*_VERSION` and domain constant.

## 1.0.0 — 2026-09-19

- First release, wire format version 1: all of `SPEC.md`.
