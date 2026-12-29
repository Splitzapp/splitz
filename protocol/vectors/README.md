# Conformance vectors

1080 cases across 24 files. An implementation is conformant when it reproduces
all of them and keeps `SPEC.md` §14.

## Shape

```json
{ "description": "…", "count": 18, "cases": [ … ] }
```

Every case has a `name`, its inputs, and one of:

- `"expect": <value>`: the implementation MUST produce this value;
- `"error": "<code>"`: the implementation MUST refuse the input with this code
  from `SPEC.md` §12. Another code is a failure: each code tells a person to do
  something different.

Rules for comparing:

- Amounts are whole minor units. Instants are canonical (§9.3).
- Compare objects keyed by participant id by content, not by key order.
- A log with refused entries still folds. Their codes are in `expect.setAside`
  (§10.3).
- Two cases in `zip321.json` give `repeatPayment` and `paymentCount` instead of a
  list of ten thousand payments: build the list yourself. One of them gives
  `expectLength` and `expectLastIndex` instead of its long URI.

`withholdings.json` and `writers.json` test rules for the wallet (§14). Without
those rules a wallet can ask somebody to pay a debt twice.

## Files

| File | Input | Expected |
|---|---|---|
| `allocation.json` | `total`, `weights` | the parts |
| `split-methods.json` | `total`, `split` | owed minor units per id |
| `balances.json` | `bill` | net positions, creditors, debtors, direct debts |
| `settlement.json` | `balances`, `exactLimit` | the plan |
| `coverage.json` | a `bill` or bare `balances`, `exactLimit` | the plan, each payment with the debts it discharges |
| `rate.json` | `rate`, `minorUnits` or `zatoshi`, `rounding` | the conversion |
| `zip321.json` | `payments`, `includeFiat` | the URI |
| `obligations.json` | `settlements`, `participants`, `rate`, `skipUnpayable`, `via` | one payer's request, and who it leaves out (§8.5) |
| `request.json` | `uri`, and `outputs` for a proposal | the payments read back, or what the proposal is missing and adds |
| `address.json` | `address` | its `network`, `kind`, `receivers`, `canReceiveMemo` and `payable` |
| `bill-json.json` | `json` | the decoded bill |
| `log.json` | `log` and `billId`, or `entry`, or `left` and `right` | the fold, the entry's admission, or the merge |
| `authority.json` | `log`, `billId`, `verifies` (the ids whose signature is good) | which key binds to which participant (§10.7) |
| `signing.json` | `entry`, `billId` | the message a signature covers (§10.6) |
| `invite.json` | `uri` to decode, or `invite` to encode, with `base` for a link | the fields, or the URI |
| `payload.json` | `payload` to decode, or `encode` | the contents, or the string |
| `sealed.json` | `frame` | the version, nonce and body length |
| `seal.json` | `entry`, `padded` or `billId` | the plaintext and nonce it seals under, the opened plaintext, or the channel |
| `withholdings.json` | `plan`, `bill`, `payer`, `recordedBy` | what a request carries, and what is held back |
| `writers.json` | `payout` or `payment` | accepted, or the code a host refuses to write it with |
| `closing.json` | `log`, `actor`, `op` (`settle`, `expense`, `close`, `reopen`) | accepted, whether a reopening is written, or the code a host refuses with (§14.9) |
| `delta.json` | `log`, `theyHave` | nothing missing, one square, or past the cap |
| `scan.json` | `text` | a bill code read, or refused when its key is not the bill's (§9.4) |
| `messages.json` | `code` | the sentence a host may show for it |

## Where the expected values come from

`tools/corpus/` implements the computing sections of `SPEC.md` **from the
specification text** and writes every expected value. None comes from the Dart or
Rust code, so the corpus can catch a mistake those make consistently. Each
generator also checks its own output: for example, shares add up to the total and
every settlement plan leaves each participant at zero.

## An outside check

`rust/splitz-core/tests/oracle.rs` compares the Rust code with crates from
librustzcash:

- **`zip321`:** both render the same payment and must match byte for byte, except
  cases with `fiat`, which that crate cannot express. The crate also parses every
  URI in `zip321.json` and `obligations.json`, and must read the same recipients
  and amounts. It ignores `fiat`, as §8.4 expects.
- **`zip321` memos:** the crate refuses exactly the payments that `zip321.json`
  refuses with `zip321_memo_undeliverable`.
- **`zcash_address`:** it reads every case in `address.json` and must agree on
  network, kind, receivers, memo support and `payable`. §8.6 is stricter in five
  ways: nothing is trimmed, Bech32 padding bits must be zero, a revision 0 Unified
  Address must carry Sapling or Orchard and no MUST-understand typecode, and Sprout
  is refused. The test names the eleven cases those rules refuse.

## One rule no case pins

`allocation.json`'s `product_overflows` expects `allocation_overflow` (§3), but
does not prove your code has step 4: on a 64-bit runtime step 6 refuses the same
input with the same code. Implement step 4 anyway: another runtime may wrap
differently.
