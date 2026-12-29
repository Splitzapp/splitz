# The Splitz Bill Protocol

A shared bill is a set of expenses among a set of people, settled in the fewest
Zcash payments that clear it. This document specifies every computation and
encoding its devices must agree on.

The wire format is version 1. A reader refuses a version above the one it
implements.

Key words **MUST**, **MUST NOT**, **SHOULD**, **SHOULD NOT** and **MAY** are to
be read as in RFC 2119.

## 1. Scope and conformance

An implementation is conformant when it reproduces every case in `vectors/`.
These files each cover one part of this document; `vectors/README.md` lists the
rest:

| File | Section |
|---|---|
| `allocation.json` | 3 |
| `split-methods.json` | 4 |
| `balances.json` | 5 |
| `settlement.json` | 6 |
| `rate.json` | 7 |
| `zip321.json` | 8 |
| `obligations.json` | 8.5 |
| `bill-json.json` | 2, 9 |
| `log.json` | 9.2, 10, 10.5 |
| `signing.json` | 10.6 |
| `authority.json` | 10.7 |
| `invite.json` | 11.1 |
| `payload.json` | 11.2 |
| `sealed.json` | 11.3 |

Every case carries either an `expect` value or an `error` code. An
implementation MUST produce the stated value, or refuse the input with the
stated code from §12.

**Refusing with the wrong code is a conformance failure**, because a wallet
turns the code into advice: `payload_future_version` means update the app,
`payload_missing_body` means the data is damaged.

Transport, encryption, storage, key management, transaction construction,
signing and the decision to pay an address are the wallet's (§13). §14 states
what this protocol requires of a host. §15 specifies the interfaces a wallet
implements; conformance with §15 is a separate claim.

## 2. Money and amounts

An amount is a signed integer count of the smallest unit of one currency. **An
amount MUST NOT be a floating point value at any point in its life, including
in transit.**

### 2.1 Currency

A currency is an ISO 4217 alpha-3 code: exactly three characters, each `A` to
`Z`. A reader MUST refuse anything else, lower case included, with
`bill_bad_currency`, wherever a currency arrives: the bill document, an expense
or payment payload, an entry's own field, a rate.

**The exponent is not carried.** The number of minor units in one major unit is
the currency's ISO 4217 exponent, and this protocol never transmits it. `1234`
is €12.34 in `EUR` (exponent 2), ¥1234 in `JPY` (exponent 0) and 1.234 KWD in
`KWD` (exponent 3).

This protocol checks only the shape of a code. A reader that shows or accepts
amounts in major units MUST also refuse a code for which its own ISO 4217
register gives no exponent, such as `XAU`.

A figure a person types is read in integers, never through floating point, where
`0.29 * 100` is not 29. `parseAmountIn` / `parse_amount_in` read it at the
exponent the host's register gives, trimming only ASCII white space and reading
only ASCII digits. They refuse:

- a figure with no digit;
- more decimals than the currency has;
- a value past a signed 64-bit integer;
- a `,` followed by exactly three digits: `1,000` can mean a thousand or one;
- any code the register gives no exponent.

Arithmetic between two currencies MUST be refused with `currency_mismatch`.

### 2.2 Bounds

Every amount, and every total, sum and intermediate product formed from
amounts, MUST be representable in a signed 64-bit integer. An operation whose
result would exceed that range MUST be refused with `amount_overflow`, or with
the narrower code §3 and §7 name, and MUST NOT wrap. There are two exceptions:
the products of §3 step 4, which are formed exactly in more bits, and §14.4's
total of unconfirmed payments, which stops at the bound.

**One expense MUST carry at most `92233720368` minor units in magnitude**,
refused with `amount_too_large` after the rest of the expense payload has
decoded (§9.1). It is the largest amount §7.1 can price:
`92233720368 × 100000000` fits a signed 64-bit integer. A balance reaches the 64-bit bound only
after 100000001 expenses at this cap. A debt formed from several expenses can
exceed what one request prices (`rate_amount_too_large`, §7.1). Payments have no
cap of their own.

**A balance MUST lie within ±(2^63 − 1)**, refused with `amount_overflow`: the
magnitude of −2^63 does not fit the type. One participant alone can cause such a
balance, by confirming a payment to themselves. So the fold (§10.3) sets aside
the entry that would leave any balance there, and §5 refuses a document whose
balances reach it.

These bounds hold whatever integer type an implementation uses. A signed 64-bit
maximum has 19 digits and an unsigned one 20; an IEEE-754 double is exact only
to 2^53−1, which has 16.

### 2.3 Ordering identifiers

Wherever this document says identifiers are in **ascending** order (participant
ids, entry ids, currency codes, instants compared as text), the order is the
**lexicographic order of the UTF-8 encoding, byte by byte**. A shorter string
orders before a longer one it prefixes.

**An implementation MUST NOT use its language's native string comparison unless
that comparison is UTF-8 byte order**, or two devices pay different amounts to
different people. Rust compares UTF-8 bytes. Dart compares UTF-16 code units, in
which `"p\u{1F600}"` sorts before `"p\u{FFFD}"`; in UTF-8 it sorts after.

Every string this order is defined over MUST be a sequence of Unicode scalar
values. A document or payload carrying one that is not MUST be refused. A bill
document or an entry with a lone surrogate is refused with
`bill_not_scalar_values`, and a scanned payload with `payload_damaged` (§11.2).
Rust's JSON parser already
refuses it. Dart's and Python's accept it, so both MUST apply the check
explicitly at document and payload ingress.

U+FEFF is a scalar value like any other. **A reader decoding UTF-8 MUST keep
one that leads the bytes.** A payload body (`vectors/payload.json`) or a sealed
plaintext (§11.3) that starts with one is not JSON. An invite name, a label or a
message keeps it (`vectors/invite.json`, `vectors/zip321.json`,
`vectors/request.json`). Only §11.1's scan padding removes it, and only from the
ends of a scanned code. "Blank" in this document means Unicode `White_Space`,
which U+FEFF is not.

### 2.4 One bill, one currency

A bill has exactly one currency. Every expense and every payment on it is
denominated in that currency.

## 3. Allocation

`allocate(total, w₀…wₙ₋₁) → p₀…pₙ₋₁` distributes an integer `total` across
non-negative integer weights so that `Σpᵢ = total` exactly.

Let `W = Σwᵢ`, `s = sign(total)` and `m = |total|`.

1. **`W` MUST be greater than zero.** An empty weight list is refused with
   `empty_weights`, a negative weight with `negative_weight`, and weights
   summing to zero with `zero_weight_sum`.

2. **`W` MUST be accumulated without overflow**, refused with
   `weight_sum_overflow` otherwise. Check this before forming any product:
   a wrapped `W` gives plausible wrong parts.

3. **`total` MUST NOT be the most negative 64-bit integer**, refused with
   `allocation_overflow`.

4. **Each product `m · wᵢ` MUST be formed exactly**, in at least 126 bits: `m`
   and `wᵢ` are each below 2^63. Do not refuse a product past 64 bits: a 10% tip
   on 10,200,000,000 minor units forms one of 9.36 × 10^18. `pᵢ ≤ m` and
   `rᵢ < W`, so both fit 64 bits.

5. `pᵢ = ⌊m · wᵢ / W⌋` and `rᵢ = (m · wᵢ) mod W`.

6. `leftover = m − Σpᵢ`. Order the indices by **descending `rᵢ`, ties broken by
   ascending index**, and add one unit to each of the first `leftover`.

   `0 ≤ leftover < n` always holds for correct arithmetic. An implementation
   MUST check it, refusing with `allocation_overflow` if it does not hold.

7. If `s` is negative, negate every `pᵢ`.

`allocateEvenly(total, count)` is `allocate(total, [1] × count)`. Earlier
indices get the extra units.

## 4. Split methods

A split method turns an expense total into the minor units each participant
owes. **Every method MUST produce shares summing exactly to the expense
total.** Participants are ordered by ascending id (§2.3) before allocation, so
the leftover units of §3.6 land on the same people everywhere.

**No share may carry the sign opposite to the expense total, in any method**
(`negative_share`); a share of zero is allowed. `equal`, `percentage` and
`shares` get this from §3.1 and §3 step 7. `exact` and `itemized` MUST check it
themselves.

A refund is an expense with a negative total (§10.4), and all five methods MUST
divide one. So the rule compares signs; it does not refuse every negative share.

### 4.1 `equal`

`{"type": "equal", "among": [id, …]}`

`among` names a set: an id appearing more than once counts **once**. The
distinct ids are sorted and the total is allocated evenly across them. An empty
`among` is refused with `empty_split`.

### 4.2 `exact`

`{"type": "exact", "amounts": {id: minorUnits, …}}`

The five types in this section are the whole set. Any other `type` is refused
with `bill_unknown_split_type`.

The amounts are the shares; nothing is allocated or rounded. No amount may carry
the sign opposite to the expense total (`negative_share`). Their sum MUST be
formed without overflow (`amount_overflow`), and it MUST equal the expense
total, else `exact_total_mismatch`.

### 4.3 `percentage`

`{"type": "percentage", "basisPoints": {id: bp, …}}`

Basis points MUST be non-negative, MUST sum without overflow, and MUST sum to
exactly `10000`, else `percentage_not_full_scale`. The total is allocated with
basis points as weights.

**The overflow check comes first.** Four values of `2^62` sum to zero in a
64-bit integer, and a fifth of `10000` would then pass the full-scale check.

### 4.4 `shares`

`{"type": "shares", "shareCounts": {id: count, …}}`

The total is allocated with share counts as weights. A participant with zero
shares owes nothing; all counts zero is refused with `zero_weight_sum`.

### 4.5 `itemized`

```json
{"type": "itemized",
 "extraMinorUnits": 5000,
 "items": [{"description": "tacos", "minorUnits": 5200, "sharedBy": ["ben", "eli"]}]}
```

1. `items` MUST be non-empty (`itemized_no_items`), and every item MUST be
   assigned to at least one participant (`itemized_unassigned_item`).

2. No item cost and no `extraMinorUnits` may carry the sign opposite to the
   expense total (`negative_share`). `Σitem.minorUnits + extraMinorUnits` MUST
   be formed without overflow and MUST equal the expense total, else
   `itemized_total_mismatch`.

   **An implementation MUST apply these checks in the order listed**, so every
   implementation gives the same code.

3. Each item's cost is allocated evenly across its deduplicated, sorted
   `sharedBy`. The sum per participant is their subtotal.

4. `extraMinorUnits` (tax, tip, service) is allocated across participants with
   the **magnitudes** of their subtotals as weights, because a refund's
   subtotals are negative and §3.1 refuses a negative weight. When every
   subtotal is zero, the extra is allocated evenly.

## 5. Balances and direct debts

### 5.1 Net balances

Every participant on the bill appears, including those who net to zero. Starting
from zero for each:

- an expense adds its full amount to the payer, and subtracts each
  participant's owed share from that participant;
- a **confirmed** payment (§10.5) adds its amount to the payer and subtracts it
  from the payee.

**A payment that is recorded and not yet confirmed takes no part in this.** It
is only the debtor's claim; the debt is discharged when the person paid says the
money arrived.

Positive means the bill owes the participant. **Balances MUST sum to zero**; a
non-zero residual means the bill is inconsistent.

**The residual MUST be decided without forming a value the set does not already
contain**: a running total, or the sum of the positives, can overflow on a valid
bill. Decide it by cancellation: take the largest amount owed and the largest
amount owing, subtract the smaller magnitude from the larger, and return any
remainder to its side. The residual is zero exactly when both sides empty
together.

**A bill the fold returns always has balances §2.2 can hold.** Balances are
formed in this order: expenses in the order the fold applies them, each
crediting its payer before debiting each share, then confirmed payments in the
order the bill lists them. The fold (§10.3) applies each entry against the
balances formed so far, and sets aside with `amount_overflow`:

- an expense that would carry a balance out of range;
- every confirmation of a payment that would; the payment stays unconfirmed;
- a payment that would carry the total one participant has recorded paying
  another, confirmed or not, out of range (§14.4 sums the unconfirmed part).

`creditors` is the positive balances, most owed first, ties by ascending id.
`debtors` is the negative balances, largest debt first, ties by ascending id.

### 5.2 Direct debts

The debts before any netting: for each expense, every participant other than
the payer owes the payer their share.

Debts are added up per (debtor, creditor) pair and ordered by debtor then
creditor, both ascending. Zero-valued pairs are dropped.

**Recorded payments are not subtracted here.** §6.3 uses these debts to explain
a rerouted payment.

## 6. Settlement

### 6.1 The minimisation

Take the participants with a non-zero net balance, ordered by ascending id.
Partition them into as many groups as possible where each group's balances sum
to zero. **A group of size `k` is cleared in exactly `k−1` payments, so
maximising the number of groups minimises the total.**

Within a group, repeatedly pay the largest debtor's balance to the largest
creditor, transferring `min(|debt|, credit)`. Where two participants tie on
magnitude, the one earlier in ascending id order is chosen.

The resulting settlements are sorted by payer then payee, both ascending.

### 6.2 The exact limit

**A subset sum that cannot be formed in a signed 64-bit integer is not zero,
and the subset is not a group.** The search MUST track, for each subset, whether
its sum is exact, and MUST NOT read an inexact one as zero. It MUST NOT wrap,
and MUST NOT refuse the bill for such a subset. One bound over the whole set is
not enough: whether a running total overflows depends on the order of
participants.

Balances reaching the search MUST also satisfy §5.1. A set passed directly to
§6 whose residual is not zero is refused with `balances_nonzero_residual`.

The partition search allocates `2ⁿ` entries and costs `3ⁿ`. An implementation
MUST solve exactly when the number of non-zero participants is at most
`exactLimit`, whose default is **14**, and MUST report `isOptimal: false` when
it falls back to treating the whole set as one group. It may not claim to be
optimal when that was not established.

**`exactLimit` MUST NOT exceed 20**, refused with `exact_limit_too_large`. At
26 the search does not finish; at 64 the shift `1 << n` overflows, and the
search returns an empty plan marked optimal.

### 6.3 Coverage

Netting can ask a participant to pay someone they never transacted with. Each
settlement therefore carries the original debts it discharges.

A payer's direct debts (§5.2, in their existing order) are consumed against
that payer's settlements in order, each settlement taking as much of each
remaining debt as it needs. Only a positive debt row is consumed; a negative
pair is a credit. Debts left uncovered are offset by what the payer is owed, not
unpaid.

A settlement is **rerouted** when the covered amounts naming a creditor other
than `to` sum above zero, even when the payee also appears in the coverage.

**A settlement may also carry more than its coverage explains, and the excess
MUST be reported.** A settlement whose covered amounts sum below its own amount
states the difference as `unexplained`. One cause is a refund somebody else
attributed to the payer (§10.4).

**`unexplained` is not evidence of a refund.** An expense corrected downward
after it was paid leaves the reverse settlement unexplained too. A host names a
refund as the cause only when negative expenses on the bill account for the
unexplained part (`refundsBehind` / `refunds_behind`). Otherwise it says only
that no debt the bill records explains it.

**Coverage requires the bill.** An implementation planning from balances MUST
leave coverage empty; one planning from a bill MUST populate it. In a plan
computed from balances, every settlement reports as direct and is wholly
unexplained.

## 7. Rates

A bill is denominated in fiat; settlement happens in ZEC. **The rate is part of
the bill's shared state, fixed by a `setRate` entry (§10.1), not looked up per
device.** Different rates would give each device a different amount.

A rate is `{currency, minorUnitsPerZec, at, source?}`, where `minorUnitsPerZec`
is the price of one ZEC in the currency's minor units: a ZEC worth US$512.34 is
`51234`.

### 7.1 Fiat to zatoshi

One ZEC is `100000000` zatoshi.

```
numerator = minorUnits × 100000000
zatoshi   = numerator / minorUnitsPerZec        (integer division)
remainder = numerator mod minorUnitsPerZec
```

**Multiply before dividing**, or a small amount at a high ZEC price becomes
zero.

When `remainder` is non-zero the last zatoshi is decided by the rounding mode:

| Mode | Result |
|---|---|
| `up` | `quotient + 1` |
| `down` | `quotient` |
| `nearest` | `quotient + 1` when `remainder ≥ minorUnitsPerZec − remainder`, else `quotient` |

Do not write the half-way test as `remainder × 2`: it wraps when the remainder
reaches 2^62.

**Settlement amounts MUST default to `up`.** A debt rounded down leaves a small
balance unpaid.

`minorUnitsPerZec` MUST be positive (`rate_not_positive`), in both directions
of conversion. The amount MUST be non-negative (`negative_amount`) and in the
rate's currency (`rate_currency_mismatch`).

`numerator` MUST fit a signed 64-bit integer, which bounds the amount at
**92233720368** minor units. A larger amount is refused with
`rate_amount_too_large`.

### 7.2 Zatoshi to fiat

`⌊zatoshi × minorUnitsPerZec / 100000000⌉`, rounding halves up. `zatoshi` MUST
be non-negative, the price positive, and the product MUST NOT overflow.

**This is for display only.** An implementation MUST NOT let its result reach a
settlement amount.

### 7.3 Payer obligations

A settlement plan is priced and grouped by payer, payers in ascending id order,
each payer's settlements in plan order. **One payer's obligation is one
transaction with one output per recipient.**

## 8. Payment requests

An obligation becomes a ZIP 321 payment request URI. This section fixes one
canonical rendering, so that two wallets can check each other's requests.

### 8.1 Amount

`amount` is decimal ZEC. Let `coins = ⌊zatoshi / 100000000⌋` and
`zats = zatoshi mod 100000000`.

When `zats` is zero the value is `coins` with no decimal point. Otherwise it is
`coins`, a period, and `zats` padded to eight digits with **trailing zeros
removed**: `50000000` renders as `0.5`, never `0.50000000`.

The amount MUST be positive (`zip321_amount_not_positive`) and at most
`2100000000000000` zatoshi, being 21000000 ZEC (`zip321_amount_too_large`).

### 8.2 Indexing and parameter order

A request with one payment is written `zcash:<address>?<params>` with no
`address` parameter. A request with two or more is written `zcash:?<params>`
where every payment carries an explicit `address`.

The first payment carries the empty parameter index; payment `i` carries the
suffix `.i`. Indices run to `9999`. A request that needs a higher one is refused with
`zip321_too_many_payments`, and one with none with `zip321_no_payments`.

Parameters within a payment MUST be emitted in this order:

```
address, amount, fiat, memo, label, message
```

Payments MUST be emitted in obligation order.

### 8.3 Value encoding

- `label` and `message` are `qchar`. The unreserved set (`A–Z a–z 0–9 - . _ ~`)
  and `! $ ' ( ) * + , ; : @` are written literally. **Every** other byte of
  the UTF-8 encoding, including every non-ASCII byte, is written as an
  upper-case percent escape. `Zcon7 dîner ✨` becomes
  `Zcon7%20d%C3%AEner%20%E2%9C%A8`.

- `memo` is unpadded base64url. The decoded memo MUST be at most **512** bytes
  (`zip321_memo_too_large`). A payment carrying a memo, even an empty one, MUST
  name an address §8.6 accepts (`address_invalid`) and whose answer says a memo
  can be delivered to it (`zip321_memo_undeliverable`): ZIP 321 refuses a whole
  URI that puts a memo on a transparent address. The address of a payment with
  no memo is not decoded.

- An address is written verbatim. It MUST be present and non-empty
  (`zip321_no_address`) and **ASCII alphanumeric**: `A`–`Z`, `a`–`z`, `0`–`9`
  and nothing else (`zip321_bad_address`), as the ZIP 321 grammar
  `zcashaddress = 1*( ALPHA / DIGIT )` and RFC 3986 define. Do not use a
  Unicode-aware test: it admits U+00E9 and U+FF12. **For a payment with no memo
  this checks only the characters.** §8.6 decodes an address, and a wallet MUST
  check that the network §8.6 answers is the one it is transacting on.

  **The address is checked before any other parameter of the same payment**,
  the memo rule included, so a payment invalid in two ways is refused with the
  same code everywhere.

- A `label` MUST be at most **96** bytes of UTF-8 once decoded. A longer one is
  truncated at the last Unicode scalar value that fits whole, without regard to
  grapheme clusters.

### 8.4 Fiat price

`fiat` records what the `amount` at the same parameter index was priced as, as
`<CUR>:<minorUnits>`. **It is the value of that payment, not the price of one
ZEC**, and not the total of a request with several payments.
`amount=0.06&fiat=EUR:3000` is six hundredths of a ZEC priced at thirty euro.

The code MUST be exactly three upper-case letters
(`zip321_bad_currency_code`). The count MUST be greater than zero
(`zip321_fiat_not_positive`) and at most **18** digits
(`zip321_fiat_too_many_digits`), so that it fits a signed 64-bit integer.

**A `fiat` value is advisory. It MUST NOT be used to compute or adjust any
output value.**

`fiat` is a **proposed** ZIP 321 parameter, not one in a released version of
ZIP 321, so emitting it is opt-in and off by default. A parser that does not
know it ignores it and pays exactly `amount`.

### 8.5 From obligation to URI

Each settlement in the obligation becomes one payment, in order. The address is
the recipient's `payTo`. The label is the recipient's display name, so the payer
recognises it on their wallet's confirmation screen.

**Each output to an address that can receive a memo (§8.6) carries one: the
UTF-8 bytes of `splitz:` and the bill's id**, as ZIP 321's `memo`. It ties a
send to the bill (§14.7). An output to an address that takes no memo, or that no
reader decodes, carries none.

**An obligation is one payer's.** Settlements naming more than one `from` are
refused whole with `obligation_mixed_payers`, before any output is rendered.
Otherwise one payer would be asked to pay everybody's debts.

A recipient the plan names who is not on the bill at all is refused with
`unknown_participant`. That is a merge or storage fault, not a missing address.

**A recipient who is on the bill but has published no `payTo` MUST NOT be
silently dropped.** An implementation MUST do one of these:

- refuse the whole request with `zip321_no_address`;
- render the payable outputs and **report the unpayable recipients alongside
  the URI**. A wallet should offer this one, so that the others can be paid.

The same choice applies to the recipients below. When reporting, each one is
excluded and the others stay payable:

- **One whose published address §8.3 does not admit**: reported with the reason
  `bad_address`, or refused with `zip321_bad_address`.
- **One whose debt is past what one request can price**: reported with the
  reason `unpriceable`, or refused with the code of the limit passed. The debt
  exceeds what §7.1 converts (`rate_amount_too_large`), converts to more than
  one §8.1 output carries (`zip321_amount_too_large`), or, with `fiat` included,
  has more digits than §8.4 writes (`zip321_fiat_too_many_digits`).
- **One whose preferred payout is a `swap` or `cash`** (§9), which cannot become
  an output of this URI. It **MUST be reported alongside the URI exactly as an
  unpayable one is.** Otherwise the payer believes the bill is settled while
  somebody is still owed.

A refusal about the rate itself, its currency or its sign, refuses the whole
request.

An implementation therefore reports, for one payer's obligation: the outputs the
URI carries, the recipients it cannot carry and why, and the total of each
group. **A figure that prices the whole obligation MUST NOT be presented as what
the URI sends.**

### 8.6 Zcash addresses

Given a string, an implementation answers five things or refuses with
`address_invalid`:

- `network`: `main`, `test` or `regtest`;
- `kind`: `p2pkh`, `p2sh`, `tex`, `sapling` or `unified`;
- `receivers`: for `unified`, the typecode of every item, in encoding order.
  `0` is P2PKH, `1` P2SH, `2` Sapling and `3` Orchard; every other typecode is
  kept by its number. Empty for every other kind;
- `canReceiveMemo`: false for `p2pkh`, `p2sh` and `tex`; true for `sapling`;
  for `unified`, true when `receivers` holds `2` or `3`, which every Unified
  Address this section accepts does;
- `payable`: true only for `unified` when `receivers` holds `3` (Orchard).
  False for every other kind, `sapling` included, and for a Unified Address
  whose only shielded receiver is Sapling. From NU8, ZIP 219 forbids a payment
  from Orchard or Ironwood to a Sapling receiver; an Orchard receiver is paid
  into Ironwood after NU6.3 (ZIP 326). `isPayableAddress` /
  `is_payable_address` answers `payable` for a string, and false for one this
  section refuses.

The string is taken exactly. Nothing is trimmed, and a string with any byte
outside what the encoding it claims admits is refused.

| kind | bytes | encoding | prefix: main / test / regtest |
|---|---|---|---|
| `p2pkh` | 20 | Base58Check | lead `1C B8` / `1D 25` / `1D 25` |
| `p2sh` | 20 | Base58Check | lead `1C BD` / `1C BA` / `1C BA` |
| `tex` | 20 | Bech32m | `tex` / `textest` / `texregtest` |
| `sapling` | 43 | Bech32 | `zs` / `ztestsapling` / `zregtestsapling` |
| `unified` | items | Bech32m over F4Jumble | `u` / `utest` / `uregtest` |

The lead bytes and prefixes are those of zcash_protocol 0.10
(`constants/{mainnet,testnet,regtest}.rs`). Regtest shares testnet's Base58Check
lead bytes, so a transparent address on either answers `test`.

**Base58Check** is the lead bytes, the 20-byte hash and four checksum bytes, the
first four of SHA-256d over the rest. Any other decoded length is refused.

**Bech32 and Bech32m** (ZIP 173, BIP 350) are read in lower case only, an
all-upper-case `tex` address (ZIP 320) included: the librustzcash decoder before
`zcash_address` 0.15 refuses upper case, so a payer's wallet might not read one.
The prefix is everything before the last `1`. The checksum MUST verify under the
constant the kind requires: a Sapling address under Bech32m, or a TEX or Unified
Address under Bech32, is refused. The 5-bit groups regroup into bytes, and the
bits left over MUST number at most four and be zero. There is no length limit on
a Unified Address.

**A Unified Address** is ZIP 316 **revision 0**. The `zu` and `tu` prefixes of
revisions 1 and 2 are refused. The decoded bytes MUST number 48 to 4194368, the
lengths F4Jumble⁻¹ accepts. After F4Jumble⁻¹ (BLAKE2b, personalized
`UA_F4Jumble_H` and `UA_F4Jumble_G`, as ZIP 316 "Jumbling" defines it) the last
16 bytes MUST be the prefix zero-padded to 16. The rest is a sequence of items,
each a typecode, a length and that many bytes. The typecode and the length are
compactSize values in their shortest encoding, at most `0x2000000`. The address
is refused when:

- an item runs past the end;
- a P2PKH or P2SH item is not 20 bytes, or a Sapling or Orchard item not 43;
- the typecodes are not strictly ascending, so a repeat is refused too;
- it carries both P2PKH and P2SH;
- it carries a typecode in `0xE0`–`0xFC`, which revision 0 forbids;
- it carries neither Sapling (`0x02`) nor Orchard (`0x03`), whatever else it
  carries.

Sprout addresses are refused: ZIP 211 closed the Sprout pool to new funds.

**This section checks encodings, not keys.** A receiver's bytes are counted, not
decoded as a curve point; the wallet does that.

`vectors/address.json` carries every kind under every prefix in the table, the
Unified Address test vectors of zcash-test-vectors, and every refusal above.
Each accepted case carries its `payable` answer.

### 8.7 Reading a request back

This reads only a request this protocol wrote; it is not a general ZIP 321
reader. A host uses it to compare the request it is about to send with what the
wallet made of it (§14.6).

A request consists of `zcash:`, an optional path address, a `?`, and
`&`-separated parameters named `address`, `amount`, `fiat`, `memo`, `label` or
`message`.

- Each parameter has the empty index or `.1` to `.9999` without a leading zero,
  and appears at most once per index. The indices run from the empty one
  without a gap.
- A path address stands for payment zero's `address`, which then MUST NOT also
  be written.
- `amount` is up to eight digits, optionally a period and one to eight digits.
- `fiat` is three upper-case letters, a colon and one to eighteen digits.
- `memo` is unpadded base64url whose bits end on a byte.
- `label` and `message` are percent-decoded. A malformed escape, a raw
  non-ASCII character or bytes that are not UTF-8 do not read.

The payments read are then rendered under §8.2, with `fiat` included when any
payment carries one, and the result MUST equal the input byte for byte.
Anything that does not read, or whose rendering differs, is refused with
`zip321_not_canonical`. A value the rendering itself refuses is refused with
that rendering's code.

## 9. The bill wire format

```json
{
  "v": 1,
  "id": "weekend",
  "name": "Zcon7 weekend",
  "currency": "MXN",
  "splitMode": "equal",
  "participants": [{"id": "ana", "name": "Ana", "payTo": "u1…"}],
  "expenses": [{
    "id": "ana:dinner", "description": "dinner", "paidBy": "ana",
    "amount": 480000, "currency": "MXN",
    "at": "2026-10-28T19:30:00.000Z",
    "split": {"type": "equal", "among": ["ana", "ben"]}
  }],
  "payments": [{
    "id": "ben:p1", "from": "ben", "to": "ana",
    "amount": 350, "currency": "MXN",
    "method": "shieldedZec", "at": "2026-10-28T19:30:00.000Z",
    "zatoshi": 36843,
    "paidAtRate": {"currency": "MXN", "minorUnitsPerZec": 950000, "at": "…"}
  }],
  "rate": {"currency": "MXN", "minorUnitsPerZec": 950000, "at": "…"}
}
```

### 9.1 Fields

**`v` is 1.** It MUST be present and MUST be an integer
(`bill_missing_version`; a version written as a string is not one), and MUST be
at least 1 (`bill_type_error`). A reader MUST refuse a version above the one it
implements (`bill_future_version`). A log document carries `v` under the same
rules. A `createBill` entry carries the fields §9.4 binds.

**A field of the wrong type is refused with `bill_type_error`.** This applies to
optional fields too: a reader MUST NOT treat a wrong-typed `payTo`, `targetId`,
`currency`, `splitMode` or `extraMinorUnits` as absent.

**The bill's `currency`** MUST be present and non-empty
(`bill_missing_currency`). **Every `currency`** (the bill's, an expense's or
payment's own, an entry's own field, and a rate's) MUST be an ISO 4217 alpha-3
code in upper case (`bill_bad_currency`, §2.1). An empty one other than the
bill's is refused as `bill_bad_currency`.

**Text a peer wrote is shown without what breaks, reorders or hides it.** This
covers a display `name`, the bill's `name`, an expense's or item's
`description`, a payment's `note` and a rate's `source`. A host MUST show each
with these characters removed (`displayText` / `display_text`):

- a control character (Unicode Cc: U+0000–U+001F, U+007F–U+009F), a line or
  paragraph separator (U+2028, U+2029), a bidirectional embedding, override
  or isolate (U+202A–U+202E, U+2066–U+2069), and an unpaired surrogate where
  the platform's strings can hold one;
- an invisible character: U+00AD, U+034F, U+115F, U+1160, U+17B4, U+17B5,
  U+180E, U+200B, U+2060–U+2065, U+206A–U+206F, U+3164, U+FEFF, U+FFA0,
  U+FFF0–U+FFFB, U+1BCA0–U+1BCA3, U+1D173–U+1D17A, U+E0000–U+E00FF,
  U+E01F0–U+E0FFF;
- a variation selector, unless the character kept directly before it is one
  of its bases: for U+180B–U+180D and U+180F, U+1820–U+18AA; for
  U+FE00–U+FE0F, `#`, `*`, `0`–`9`, U+00A9, U+00AE and every character from
  U+1000 on that is neither a variation selector nor in the list of the next
  paragraph; for U+E0100–U+E01EF, U+3400–U+4DBF, U+4E00–U+9FFF,
  U+FA0E–U+FA29 and U+20000–U+3FFFF.

Text that is then **blank** is shown as empty text: it holds no character but
U+0020, U+00A0, U+061C, U+1680, U+2000–U+200A, U+200C–U+200F, U+202F, U+205F,
U+2800 and U+3000. In text that is not blank these are kept, including the bidi
marks (U+061C, U+200E, U+200F) and U+200C, U+200D. Both sets are zeconnect
CONNECT §6.2 rule 8's, so a wallet accepts a name shown this way as a payment
label (§8.5).

**No two participants are shown the same string**, because anyone can choose a
display **`name`** that looks like another person's, or like their qualified
form, such as `Ana (organiser)`. A host MUST show names as `displayNameOf` /
`display_name_of` (`displayNames` / `display_names`, and `display_names` in the
binding) shows them. Each participant has a level, starting at 0, and is shown
at it as:

0. their name: the shown text of their `name`, or `…` and the last four
   characters of their id (§2.3 scalar values; the whole id when it is at most
   six) when that is empty;
1. the name and, in parentheses, `organiser` for the bill's creator, or for
   anybody else `…` and the last eight characters of their id (the whole id
   when it is at most ten characters);
2. the name and the whole id in parentheses;
3. the id alone.

The levels are assigned in this order:

- A participant whose level-0 string has the skeleton (below) of another
  participant's string at level 1 or 2 starts at level 3.
- While any two participants' shown strings have the same skeleton, look at each
  group sharing one. Of its members below level 3, those at the lowest level go
  up by one. The creator, once above level 0, is left out of this while another
  member of the group is below level 3. Then take the shown strings again.
- It ends when every member of every such group is at level 3.

Matching the last eight characters of a key's id (§10.7) takes 2^44 tries, where
four take 2^20: the last character carries 2 bits.

A skeleton (`nameSkeleton` / `name_skeleton`) is the text with, in this order:

1. Greek and Cyrillic capitals that render as a Latin capital mapped to that
   Latin letter in lower case — Α Β Ε Ζ Η Ι Κ Μ Ν Ο Ρ Τ Υ Χ and Ѕ І Ј А В Е К
   М Н О Р С Т У Х — before anything is case folded;
2. every other letter in U+0000–U+024F, U+0370–U+037E, U+0380–U+0523,
   U+0531–U+0556 and U+1E00–U+1FFF lower-cased, and none elsewhere;
3. invisible characters removed — U+00AD, U+034F, U+061C, U+115F–U+1160,
   U+17B4–U+17B5, U+180B–U+180F, U+200B–U+200F, U+202A–U+202E,
   U+2060–U+206F, U+3164, U+FE00–U+FE0F, U+FEFF, U+FFA0 and
   U+E0000–U+E0FFF — and combining marks in U+0300–U+036F, U+1AB0–U+1AFF,
   U+1DC0–U+1DFF, U+20D0–U+20FF and U+FE20–U+FE2F removed; every run of
   Unicode White_Space collapsed to one space, none leading;
4. fullwidth and mathematical alphanumerics mapped to the ASCII letter or
   digit they draw; the precomposed Latin letters in U+00C0–U+0233 that
   decompose to a plain letter and combining marks mapped to that letter
   (outside that range, a precomposed letter keeps its marks: `ẹ` U+1EB9 does
   not meet `e`); lower-case Cyrillic and Greek letters that render as Latin
   ones mapped to it; and `l`, `1`, `ı`, `ǀ` and `ӏ` to `i`, which a
   sans-serif capital I is drawn as.

Characters outside these sets are kept, so every implementation folds alike
whatever Unicode version its library carries. The naming tests in both host
packages pin the table, the shown text and the levels.

**Participant ids** MUST be unique within a document (`duplicate_participant`).
**A participant id MUST be a non-empty string holding no `:`**
(`bill_bad_participant_id`): `:` ends the author part of an expense or payment
id (§10.3).

**`identityKey`** on a participant is the Ed25519 public key that alone may
write as them (§10.7): 32 bytes, canonical unpadded base64url, refused with
`bill_type_error` otherwise. Optional; absent means the identity is unclaimed.

**`payouts`** on a participant is how they want to be paid, most preferred
first: a list of `{"type": "zec", "address": …}`, `{"type": "swap", "asset": …,
"chain": …, "address": …}` or `{"type": "cash"}`. Optional; empty means none is
declared and `payTo` stands in. A host MUST NOT write a `zec` payout with no
`address`, or a `swap` payout missing its `asset`, `chain` or `address`, or
naming any of them as an empty or white-space string (`payout_incomplete`). A
payer cannot pay such a payout and moves to the next preference (§14.8).

A reader MUST refuse a `type` it does not define
(`bill_unknown_payout_method`) rather than skip it: skipping would pay a
different address. The order MUST be preserved.

A payout takes no part in any arithmetic, and paying one is the wallet's job. A
payer MAY settle one debt by a lower preference the recipient declared, for that
payment only and never by rewriting the order (§14.8).

**Setting or changing one way of being paid** writes the whole list again: the
new payout first, then every declared payout it does not replace, in the
declared order.

- A new payout replaces every declared payout of its own `type`. A `swap`
  replaces only those of the same `asset`, compared with ASCII letters folded to
  one case and every other character as it is; `chain` does not count.
- A record that declares no payouts counts its `payTo` as one `zec` payout here.
  One with neither declares nothing.
- `rankedPayouts` / `ranked_payouts` takes a participant and the new payout and
  returns that list.

**Shielded first; transparent by opting in.** A `zec` payout is **transparent**
(`isTransparentAddress` / `is_transparent_address`) when its address is one of:

- an address §8.6 decodes as `p2pkh`, `p2sh` or `tex`;
- a Unified Address §8.6 refuses: a valid Bech32m string under a Unified Address
  prefix whose receivers §8.6 does not admit. A wallet that reads more of ZIP
  316 may pay a transparent receiver in it.

Every other `zec` payout counts as shielded here; a string that is no address at
all is neither. A payment to a transparent payout, its amount and its sender's
transparent inputs are public on chain, and it can carry no memo (§8.3), so
§14.7 cannot tie it to a bill.

A host MUST NOT declare a transparent payout unless the person chose it, and
MUST tell them, when they do, that payments to it are public. In the list it
writes, a transparent `zec` payout replaces only a transparent one and a
shielded `zec` payout only a shielded one. A new transparent payout is placed
directly after the last shielded `zec` payout the list keeps, or first when it
keeps none. A reader still takes the order as written (§14.8).

**`confirmedPayments`** is the ids of the payments §10.5 has confirmed. It is
optional on read, and **a document that omits it has confirmed nothing**, not
everything. The fold (§10.3) computes it; a decoder carries it through unchanged
and never substitutes a default.

**Optional fields:** `payTo`, `rate`, `note`, `reference`, `source`,
`confirmedPayments`. `payments` is optional on read; a bill without it has no
settlement history.

**`splitMode`** is `equal` or `percentage`, the default a UI offers. It
constrains nothing. An absent value reads as `equal`; an unrecognised one is
refused with `bill_unknown_split_mode`.

**Every payload carrying an amount states its own `currency`**, so an expense or
payment decodes without the entry that opened the bill (§10.3). A reader MUST
fall back to the enclosing bill's currency when the field is **absent**. A
present value that is not a currency is **not** absent: it is refused
(`bill_bad_currency`), and §10.3 sets the entry carrying it aside.

**How `null` and wrong types read in an optional member:**

- **A list:** `null` reads as absent, meaning the empty list. Any other value
  that is not a list (an empty string, an object, `false`) is refused with
  `bill_type_error`.
- **A scalar:** `null` is refused like any other wrong type.
- **An object:** anything else is refused, with one exception: a reader ignores
  §11.2's `invite` when it is not an object.

### 9.2 Payments

**`method`** is `shieldedZec`, `swap` or `cash`, and anything else is refused
with `bill_unknown_settlement_method`. It is a label: the arithmetic is the same
for all three.

Nothing can verify a `cash` payment, and anyone on the bill can claim one. A UI
SHOULD NOT present it with the confidence of an on-chain payment.

**`from` and `to` MUST name different participants** (`self_payment`).

A payment MAY carry **`zatoshi`** and **`paidAtRate`**, recording what it sent
and the rate it was converted at. **Both are advisory:** the fiat `amount` is
what settles the debt, and neither takes any part in §5 or §6. A record of a
Zcash send SHOULD carry both, so that the payee who confirms it (§10.5) can see
a rate that was lowered before paying.

`zatoshi` MUST be an integer (`bill_type_error`) and greater than zero
(`negative_amount`). `paidAtRate` MUST be an object (`bill_type_error`),
decoded as the rate §7 describes with each member checked, and MUST price the
same currency the payment is in (`rate_currency_mismatch`).

**A rate is checked against the currency the payment states, never one it
inherited.** Where the amount inherited its currency, the fold checks the rate
against the bill's instead, and sets the entry aside with
`rate_currency_mismatch`.

**A `swap` payment is verifiable only in half.** `zatoshi` records the ZEC that
leaves the payer's wallet. What the recipient gets arrives on another chain,
which this bill cannot see.

`reference` identifies the swap: the provider's intent id, or the transaction on
the destination chain. That chain is the `chain` of the `swap` payout being
settled; the payment does not repeat it. A reader must not show a swap's
reference as a Zcash transaction. A host MUST NOT write a `swap` payment with no
`reference`, or one that is only white space (`swap_missing_reference`), because
neither side could find the swap again.

A host MUST NOT write a payment whose `amount` is zero or less
(`payment_not_positive`): while unconfirmed it withholds the whole debt it names
from its payer's next request (§14.4). A reader still accepts a zero `amount`,
so every reader folds another writer's log alike.

A UI **MUST NOT** present a `swap` payment as confirmed because the ZEC deposit
was sent. Only the recipient can say they were paid (§10.5).

If a participant's payout changes later, the chain of an old `reference` can no
longer be derived. An implementation that allows this SHOULD record the chain in
`note`.

### 9.3 Canonical form

**Instants.** Every instant is written in canonical form: RFC 3339, UTC,
exactly three fractional digits, `Z` suffix — `2026-10-28T19:30:00.000Z`. The
width is fixed, so lexicographic order is chronological order.

The grammar a reader accepts is exactly:

```
YYYY "-" MM "-" DD ("T" / "t") HH ":" MM ":" SS [ "." 1*DIGIT ] ("Z" / "z")
```

with `YYYY` from `0001` to `9999`, `MM` from `01` to `12`, `DD` no greater than
that month's length in the Gregorian calendar, `HH` at most `23`, and `MM` and
`SS` at most `59`. Fractional digits beyond the third are **truncated**, not
rounded.

**A reader MUST accept exactly this grammar and no more**, or two readers give
one entry two sort keys. Everything else is refused with `bill_type_error`: a
numeric offset, a space separator, a leap second, a day the month does not have,
a year outside the range, and a bare date.

`DIGIT` is `%x30-39` (RFC 5234), and nothing else. A `\d` that matches every
Unicode decimal digit would accept `2026-١٠-28T19:30:00.000Z`, which sorts after
every ASCII instant and forces its entry last in the §10.2 order.

**JSON.** A document whose bytes are compared, hashed or signed MUST be encoded
canonically: object keys in ascending order (§2.3), no insignificant
whitespace. The `splitz1:` and `splitzd1:` payloads of §11.2 are encoded this
way. Elsewhere key order carries no meaning and a reader MUST NOT depend on it.

**A string is written as RFC 8785 §3.2.2.2 writes it.** `"` and `\` are escaped
as `\"` and `\\`; U+0008, U+0009, U+000A, U+000C and U+000D as `\b`, `\t`,
`\n`, `\f` and `\r`; every other code point below U+0020 as `\u` and four
lower-case hexadecimal digits. Nothing else is escaped: `/`, `&`, `<`, `>`,
U+007F, U+2028, U+2029 and every non-ASCII character are written as
themselves, in UTF-8. Escaping one more character, such as `/` as `\/` or `&` as
`\u0026`, gives an entry a different id (§9.4, §9.5), and every conforming
reader refuses it.

**A float is not an amount.** Canonical encoding MUST refuse a floating point
number anywhere in a document with `canonical_json_float`, never truncate it or
abort.

**The code for a refused number depends on its value and how it is written.**
Wherever this protocol refuses a number that is not an integer a signed 64-bit
value holds:

- a number whose magnitude reaches 2^63, or that no double holds, such as
  `1e400`, is `amount_overflow` however it is written, because a parser may not
  tell `9223372036854775808` from `9.223372036854775808e18`;
- any other non-integer is `canonical_json_float`;
- `-0` is the integer 0, also where a parser keeps it as a negative float.

**Within range, a number written with a fraction or an exponent is not an
integer**, whatever its value: `9000.0` and `9e3` are `canonical_json_float`. A
reader MUST decide this from the number as written, before a parser turns
`9000.0` into 9000. This holds for the bill document as for an entry.

### 9.4 The bill id

A bill's id is the id of the `createBill` entry that opens it, and it is printed
in every invite (§11.1).

**The id is not chosen. It is the digest of the entry that opens the bill**, so
nobody who has seen the invite can put another entry in its place:

```
id = base64url( SHA-256( "splitz-bill-id-v1" || canonical(E) )[0..16] )
```

where `E` is the `createBill` entry's JSON object (§9) **with `id`, `sig` and
`v` removed**, encoded canonically (§9.3), and `canonical(E)` is its UTF-8
bytes. `base64url` is unpadded, as everywhere in this protocol. `v` is removed
because re-encoding an older entry would write the reader's version.

**Every base64url value this protocol decodes MUST be the canonical encoding of
its bytes**: the bits its last character carries beyond the last whole byte are
zero, so encoding the decoded bytes again reproduces it exactly. One that is not
is refused as that value is refused when it does not decode.

A `createBill` entry MUST carry:

- **`creatorKey`** — the creator's Ed25519 public key, 32 bytes, unpadded
  base64url.
- **`nonce`** — 16 bytes, unpadded base64url, drawn from a cryptographic random
  source. Without it, two bills by one creator with the same name, currency,
  instant and split mode would be one bill.

Either field absent, not unpadded base64url, or the wrong length is
`create_unbound`. An entry carrying both but whose `id` is not the derivation
above is `create_id_not_derived`.

A `createBill` entry MAY carry, and a writer SHOULD:

- **`keyDigest`** — SHA-256 of the ASCII bytes `splitz-bill-key-v1` followed
  by the 32 bytes of the bill key (§11.1), unpadded base64url. Anything else in
  the member is `bill_type_error`.

**It binds the bill's key to the bill.** Without it, somebody can hand a joiner a
real bill's id with a key of their own. The joiner then sees what that person
adds, and nobody else sees what the joiner writes.

**A reader holding a key for a bill whose create states `keyDigest` MUST refuse
the key when the digest is not its own** (`invite_key_mismatch`):

- a scanned bill code carrying such a key is refused;
- a log opened under such a key is not merged, nor is a held log sealed under
  it;
- the key is then discarded while it is still the one held. Kept, it would
  refuse the bill's real invite as a conflict.

When a create states no digest, a reader can check nothing.

### 9.5 Every other entry's id

**An entry's id is the digest of the entry, for every kind.**

```
id = base64url( SHA-256( "splitz-entry-id-v1" || canonical(E) )[0..16] )
```

`E` is the entry with `id`, `sig` and `v` removed, as in §9.4. The domain
separator differs, so a `createBill` id cannot be presented as another entry's
id, or the reverse. An entry whose `id` is not this derivation is refused with
`entry_id_not_derived`.

Changing any member the digest covers makes a **new** entry, which the fold
applies on its own and §10.4 and §10.8 can withdraw. It never replaces an
existing one. §10.2 rule 3 decides only between encodings of one entry.

**A reader MUST refuse an entry whose `id` is not derived this way before it
enters the log**: before the merge of §10.2, not during the fold of §10.3. The
merge keeps one entry per id, so the bad entry could already have displaced the
genuine one. A refused entry is reported to the caller and does not otherwise
affect the log.

**What this gives, and what it does not:**

- Nobody can make a second entry with a given id: that requires a second
  preimage of a 128-bit digest. This holds with no signature.
- An entry naming *someone else's* key derives a different id, so it is a
  different bill.
- Proving the creator holds the key the id names requires verifying `sig`
  against `creatorKey`, which §10.1 leaves to the host.
- The `id` of the flat bill document of §9 is not bound. That document is a
  snapshot and is never merged.

## 10. The log

A bill is built from an append-only log. **Entries are never modified.** To
correct an expense, append an `amendEntry` that names it. To remove it, append
a `voidEntry`.

### 10.1 Entries

`createBill`, `joinBill`, `addExpense`, `amendEntry`, `voidEntry`,
`recordPayment`, `confirmPayment`, `setRate`, `closeBill`.

Each entry carries `id`, `author`, `kind`, `at`, and only the payload its kind
uses. An unrecognised kind is refused with `bill_unknown_entry_kind`.

**An entry MUST carry the payload its kind uses and no other.**

- An entry with more than one of `rate`, `expense`, `payment`, `confirmation`
  and `close` is refused with `bill_ambiguous_entry`.
- An entry without its payload is refused with `bill_missing_entry_payload`,
  and MUST be refused before it reaches a log: §10.2 would prefer it to the
  genuine entry. `joinBill` needs `participant`, `addExpense` `expense`,
  `recordPayment` `payment`, `confirmPayment` `confirmation`, `setRate` `rate`,
  `closeBill` `close`, and `voidEntry` and `amendEntry` a `targetId`.

**An entry's `v`, when present, MUST be an integer from 1 to 2^63 − 1**, or the
entry is refused with `bill_type_error`.

**An entry MUST fit a sealed update**: its canonical bytes and §11.3's padding
marker are at most 32768. This is checked after §2.2's numbers and refused with
`sealed_too_large`.

**The payload MUST be an object, and every id inside it MUST be a string**, or
the entry is refused with `bill_type_error`. Later passes do not check this
again.

**An id list MUST hold only strings.** `among`, `sharedBy` and the keys of
`amounts`, `basisPoints` and `shareCounts` name participants. Never drop a
member you cannot read: that moves the person's share to the others.

**Every order this specification defines MUST be total.** Where a comparison
leaves two rows equal, their canonical encoding (§9.3) breaks the tie.

**`setRate`** carries a `rate` (§7).

- **The creator's latest live `setRate` decides**, by §10.2's order: `at`, then
  `author`, then `id`, then canonical encoding. **Only while the creator has
  set none does the latest by anybody else decide.**
- A `setRate` may be amended and withdrawn like any other entry. When none
  survives, the bill has no rate and §7's conversions are unavailable.
- While the creator has set none, the creator's host SHOULD set one from a
  price it can read (`creatorRateMissing` / `creator_rate_missing`). It asks
  again just before writing, and writes nothing when the creator has priced the
  bill by hand meanwhile.

**A `setRate` MUST be in the bill's currency**, or it is set aside with
`rate_currency_mismatch`.

**An `addExpense` MUST be authored by somebody who joined**: a participant on
the bill, or one whose `joinBill` was withdrawn (§10.8), whose earlier entries
still stand. Any other is set aside with `unknown_participant`, after the check
that its `paidBy` is on the bill.

**A `setRate` MUST be authored by a participant on the bill**, or it is set
aside with `unknown_participant`.

**A fold given a verifier MUST also require that participant's key to be bound
(§10.7)**, and sets aside a `setRate` from any other with `unauthorized_entry`.

A wallet MUST show a payer the rate a request was priced at (§14.2), and the
bill's creator may withdraw any `setRate` (§10.8).

**`sig`** carries the author's signature when the transport provides one. When
present it MUST be a string, or the entry is refused with `bill_type_error`. An
unsigned entry is admitted at ingress.

A host that verifies signatures MUST do so over the bytes §10.6 fixes:

- It MUST verify a `createBill` entry's `sig` against the `creatorKey` in that
  same entry, and refuses the entry when the signature does not verify. §9.4
  binds that key to the bill's id.
- It checks every other entry against the key §10.7 binds to its author. An
  entry by a participant whose key is bound applies only from a copy that
  verifies against that key.
- It admits an entry by a participant whose key is not bound as written, except
  a `setRate` (above) and the confirmations §10.5 names.

A `createBill` entry also carries `creatorKey` and `nonce`, and its `id` MUST
be their derivation (§9.4).

**The checks of this section run in this order:**

- the entry is an object;
- it nests no deeper than 62 levels (§11.2);
- its kind is one of the nine;
- its `sig`, when present, is a string;
- its `v`, when present, is in range;
- every string is Unicode scalar values (§2.3);
- every number is an integer a signed 64-bit value holds (§9.3);
- it carries at most one of `rate`, `expense`, `payment`, `confirmation` and
  `close`;
- every payload member it carries is an object;
- `targetId`, when present, is a string;
- `basis`, when present, is a string;
- the payload its kind uses is present;
- every id inside that payload is a string;
- a `voidEntry` or `amendEntry` names a non-empty target;
- `at`, `id` and `author` are well formed;
- for a `createBill`, in this order: its `name` is a string; its `currency` is
  one (§2.1); its `splitMode` is a string and one §9.1 allows; `creatorKey` and
  `nonce` bind it (`create_unbound`); a stated `keyDigest` is 32 bytes as
  unpadded base64url (`bill_type_error`);
- last, for every kind, its `id` is the digest §9.4 or §9.5 derives.

**An `addExpense` may carry `targetId` and `basis`**, and is then a restatement
of the expense at `targetId` (§10.8). Any other kind carrying `basis` ignores
it.

**An entry naming a target the log does not hold is set aside with
`unknown_entry`.** This applies to `amendEntry`, `voidEntry` and a restatement.

### 10.2 Merge and order

Merging is **set union keyed by entry id**. When two entries with one id
differ:

1. **A copy carrying a `sig` beats one that does not.**
2. **Two copies carrying different `sig` values are both kept.**
3. **Otherwise the entry whose canonical encoding (§9.3) sorts higher under
   §2.3 wins.**

Canonical order alone would prefer the unsigned copy, which §10.7 sets aside
when its author's key is bound.

Two different signatures under one id mean at least one is not the author's:
Ed25519 is deterministic (RFC 8032 §5.1.6), and the id does not cover `sig`
(§9.5). The merge cannot tell which; the fold can (§10.3).

A reader MUST apply §10.1 to every entry before merging it, and MUST report
what it refused. A `createBill` that fails §9.4 is also refused at ingress and
never reaches the rules above.

Neither the merge nor the order below depends on arrival order or on local
state.

**The total order is the instant `at` names, then `at` as written, then
`author`, then `id`, all ascending.** Compare the instant normalised as §9.3
does, not its text.

### 10.3 Folding

1. Sort by §10.2.

2. The `createBill` entry whose id the caller holds the log under names the
   bill, its currency and its default split mode.

   A caller that names no id gets the only `createBill` in the log. **A log
   holding more than one is refused with `ambiguous_create`.**

   A log with no entries is refused with `log_empty`. A log with entries but no
   `createBill`, or whose only one was refused at ingress, is refused with
   `log_no_create`.

3. Collect amendments per target (later ones win under the total order) and the
   set of voided targets. Each entry below is applied as amended. **An
   amendment that cannot be applied is set aside with the code that refuses it,
   and the entry it corrects is applied as written** (§10.4).

4. Apply every non-voided `joinBill`, replaced by its amendment if any, subject
   to §10.4. **A participant who rejoins replaces their earlier record** and is
   not refused as a duplicate.

   A replaced destination MUST be recorded and reported to the caller. The
   destination is the `payTo`, or the `address` of the first payout when the
   record declares any. Changing or removing a destination replaces it. A first
   destination for somebody who had none does not.

   **For a participant whose key is not bound (§10.7), every payout is held to
   that**, because a payer may settle by any of them (§14.8):

   - Each payout of the earlier record that states an address, and that the new
     record does not declare, is recorded too. Two payouts match when `type`,
     `asset`, `chain` and `address` are the same, wherever they stand in the
     list.
   - It is recorded with the address of the first payout of its `type` that the
     new record adds, or none. That can be the same address: a swap moved to
     another chain.
   - A record that declares no payouts declares its `payTo` as one `zec`
     payout.
   - A payout added, or moved to another place below the first, replaces
     nothing.
   - A fold given no verifier binds no key and applies this to everybody.

5. Apply every non-voided `addExpense` and `recordPayment`, replaced by their
   amendments if any. **An expense id MUST be unique among the expenses
   applied** (`duplicate_expense`), and a payment id among the payments
   (`duplicate_payment`).

   **Every expense and payment id is minted by the entry's author.** An author
   *mints* an id that is that author's participant id, `:`, and anything after.
   **An author whose participant id contains `:` mints nothing.**

   An `addExpense` or `recordPayment` whose payload id its author did not mint
   is set aside with `id_not_minted`. So is an amendment whose payload id its
   author did not mint, and the entry it corrects then applies as written
   (§10.4). The check runs once the payload decodes and before the uniqueness
   check above; for a payment, after `unauthorized_payment`,
   `unknown_participant`, `self_payment` and the currency checks.

   Two entries under one id are therefore by one author, and the first by §10.2
   stands. A builder writes every expense and payment id as `<author>:<local>`
   (`authoredId`), and a payment for one recipient of a send as
   `<payer>:<txid>:<recipient>`.

   **What one author has recorded one participant paying another stays in the
   64-bit range** (`amount_overflow`), summed per author.

6. Apply every non-voided `confirmPayment` (§10.5), in a pass of its own once
   every payment is on the bill.

**Besides the bill, the fold produces these answers, and an implementation MUST
report them rather than discard them:**

- the **creator's id**, which the withdrawal rules of §10.8 name;
- the **identities bound** under §10.7;
- the ids of the **entries a void withdrew**;
- the **entries set aside**, each with its code and the reason;
- for each expense and payment on the bill, **the entry that introduced it and
  its author**, and for the rate, **the `setRate` that set it and its author**.
  Do not take these from the log: it can hold entries the fold set aside under
  the same ids.

**The fold takes the host's verifier, and binds nothing without one** (§13). A
fold given no verifier reports no key bound, applies every entry as its author
wrote it, and takes a rate from any participant.

**A verifier also decides which entries are applied.** With one:

- a `createBill` whose signature does not verify (§10.1) is set aside with
  `unauthorized_entry` and opens no bill;
- an entry by a bound participant applies only from a copy that verifies
  (§10.7);
- a `setRate` applies only from a bound participant (§10.1).

**An amount that states no currency is denominated by the fold, not by the
reader.** A reader MUST record whether an amount stated its own currency or
took the document's, which can come from a `createBill` the fold later refuses.

The fold restates an inherited amount in the bill's currency. An amount that
**stated** a currency other than the bill's is set aside with
`currency_mismatch` and MUST NOT be restamped.

**One id names one entry, in the fold as in the merge.** A log holding two
copies of an id is reduced to one before anything is applied.

- A fold given a verifier resolves identities (§10.7) over every copy first. An
  entry whose author has a key (the creator, through `creatorKey`, or a
  participant bound under §10.7) is applied from a copy whose `sig` verifies
  against that key. When no copy does, the entry is set aside with
  `unauthorized_entry`. Among copies that verify, and for an author with no
  key, the copy whose canonical encoding sorts higher is applied.
- A fold given no verifier applies the copy whose canonical encoding sorts
  higher.

**An entry that cannot be applied MUST be set aside and reported, not raised as
a failure of the whole fold.** Otherwise one bad entry makes the bill
unopenable on every device for good.

**This binds every member the reader's own decoder requires, not only the ones
§10.1 types at ingress.** At the point it applies an entry, a reader decides
each participant, expense, payment and rate by the rules §9 decodes them under,
and each expense's split by §4, and sets aside the entry that fails.

**The refusal report is per occurrence, and is not part of the convergent
state.** Devices that have seen the same entries agree on the bill, the
balances and what was withdrawn. Their refusal lists can differ: a device that
received one malformed entry twice reports it twice. A reader MUST NOT treat
two devices' refusal lists differing as evidence that their bills differ.

### 10.4 Authorisation

**An entry speaks for its author.**

- **Any author may create a participant record.**
- **Only the participant themselves may change a record that already exists.**
  An entry whose `author` differs from the `id` of the participant it modifies
  is set aside with `unauthorized_entry`.
- An `amendEntry` MUST be authored by the author of the entry it targets, or it
  is set aside with `unauthorized_entry`. For a `voidEntry`, see §10.8.
- An `amendEntry` MUST carry a payload of the same kind as its target, or it is
  set aside with `amend_kind_mismatch`. An amendment replaces its target
  wholesale. So a host MUST build a correction from what the bill applies now,
  after any amendment already standing, and not from the entry as first
  written, or a second correction undoes the first (`amendExpense` /
  `amend_expense`, `amend_expense_entry` in the binding).
- An `amendEntry` MUST keep the id its target is about (a join's
  `participant.id`, an expense's `id`, a payment's `id`, a confirmation's
  `paymentId`), or it is set aside with `amend_kind_mismatch`. One that states
  the id, even as `null`, where the target leaves it out does not keep it.
- **An amendment that cannot be applied is set aside, and its target applies as
  written**, whatever refuses the amended version: a member the decoder
  refuses, a split §4 refuses, a balance §2.2 refuses.

**A refund is an expense with a negative total** (§3 step 7). It carries **no
special authorship**: anybody who may write an expense may write a refund.
§10.8 lets its author or the bill's creator take it off.

This protocol has no policy about who may spend on a bill. A host that wants
one needs signatures (§10.7).

**This is not authentication on its own.** `author` is an unauthenticated
string, so anybody holding the invite can set it to anyone's id. §9.4 binds
only the creator's key; §10.7 binds participants' keys. Without signatures,
these rules only ensure that redirecting somebody's payments takes a forged
author, and that a changed address is reported to the caller.

**A wallet MUST put a changed `payTo` in front of the payer before settling to
it.**

Participants are applied in a pass of their own, before anything that
references them, because an expense and its payer's join can carry the same
instant.

### 10.5 Confirming a payment

A `recordPayment` entry is **a claim** that a debt was paid. A `confirmPayment`
entry is the recipient's word that the money arrived, or the payer's own
attestation.

```json
{
  "v": 1, "id": "c1", "author": "ana", "kind": "confirmPayment",
  "at": "2026-10-28T19:34:00.000Z",
  "confirmation": {
    "paymentId": "ben:p1", "record": "<digest>", "method": "recipientConfirmed",
    "reference": "…", "note": "counted it"
  }
}
```

`paymentId` is the `id` of the **`PaymentRecord`**, not of the entry that
recorded it. `targetId` is not used here. `reference` and `note` are optional.
The confirmation's `by` is the entry's `author` and its instant is the entry's
`at`; the payload states neither.

**A `PaymentRecord` id MUST be unique within a bill** (`duplicate_payment`): a
second record carrying an id the bill already holds is set aside, and the first
stands. One transaction paying several people is several records, and they MUST
NOT share an id. The transaction goes in `reference`.

`record` is the digest of the payment payload being confirmed,
`base64url( SHA-256( "splitz-payment-v1" || canonical(P) )[0..16] )`, where `P`
is the record's `payment` member as written, less its `id`. **A confirmation
applies only while the bill's record under `paymentId` has that digest**, and
is otherwise set aside with `unknown_payment`, so rewriting a confirmed record
undoes its confirmation. A reader reports each record's digest beside the bill
it folds.

`method` is one of four, and each speaks for a particular participant:

| `method` | may be authored by | needs a `reference` | settles the debt |
|---|---|---|---|
| `recipientConfirmed` | the payment's `to` | no | yes |
| `walletReceived` | the payment's `to` | no | yes |
| `onChain` | the payment's `to` | **yes** | yes |
| `payerAttested` | the payment's `from` | no | **no** |

An unrecognised method is refused with `bill_unknown_confirmation_method`.

**Every method that settles anything is the recipient's.** The payer's own word
never settles a debt, whatever reference or photograph comes with it.

`onChain` is the recipient saying they opened the transaction and saw it land.
**It is not "anyone may check"**: a third party cannot tell which debt a
transaction paid, and sees no shielded payment at all. An `onChain`
confirmation MUST carry the `reference` it was checked against
(`confirmation_missing_reference`).

**The author MUST be the participant the method speaks for**, or the entry is
set aside with `unauthorized_confirmation`.

One exception: a confirmation that settles a payment whose payee is bound to no
key (§10.7), or, without a verifier, states no `identityKey`, MAY be authored
by the creator, as the creator (§14.11). Under a verifier such a confirmation
MUST be the creator's, and one authored as that payee is set aside with
`unauthorized_confirmation`.

**`payerAttested` is never conclusive.** It is still recorded and reported.

A payment's **status** is `confirmed` when any confirmation that settles a debt
stands for it, and `pending` otherwise. **A payment discharges a debt when it
is confirmed, and not before** (§5.1).

**A wallet MUST show a payer that a payment of theirs is awaiting confirmation
rather than asking them to pay it again.** The debt of a pending payment is
still in the next plan (§6).

A confirmation is set aside and reported when it names a payment the bill does
not hold (`unknown_payment`) or an author who is not on the bill
(`unknown_participant`).

**Confirmations are applied in a pass of their own, after every payment is on
the bill**, because one may arrive before its payment.

**Its own author**, and nobody else, may withdraw a confirmation, with a
`voidEntry` naming its entry id. Anyone else's void of it is set aside with
`unauthorized_entry`.

### 10.6 What a signature covers

`sig` is optional (§10.1). Every implementation that signs or verifies uses
this message:

```
"splitz-entry-v2" || canonical({"bill": B, "entry": E})
```

- `B` is the id of the bill the entry is written for (§9.4). A `createBill`
  entry's bill is its own id.
- `E` is the entry's JSON object (§9) **with `sig` and `v` removed**.
- The object is encoded canonically (§9.3), and the whole is UTF-8.

The signature is Ed25519 (RFC 8032) over that message. Both the 32-byte public
key and the 64-byte signature are unpadded base64url. The host supplies the
curve operation (§13).

**The bill is part of the message because an entry does not name it.** Without
it, a confirmation signed on one bill would also verify on another. A verifier
checks against the bill it is folding, never one read from the entry.

**Canonical, not the encoder's own order.** Here, and wherever this document
takes a digest, key order changes the bytes.

**`sig` and `v` are the only exclusions**, because a reader re-encodes an entry
with the version it writes. The message covers everything else, including `id`,
`creatorKey` and `nonce`.

**Vectors state the message as text rather than as a verdict.** Compare the
bytes, not only whether your own signature verifies.

### 10.7 Who a participant is

`author` is unauthenticated (§10.4). This section says how a host that verifies
signatures (§10.6) decides who a participant is.

**The answer MUST be a function of the entry set alone**: not of arrival order,
of what a device has seen before, or of anything on its disk.

A participant publishes their key in their own join, under the participant id
that key derives:

```json
{"id": "<participant id>", "name": "Ben", "payTo": "u1…", "identityKey": "<32 bytes, base64url>"}
```

```
participant id = base64url( SHA-256( "splitz-participant-v1" || key )[0..16] )
```

where `key` is the 32 bytes the `identityKey` decodes to and `base64url` is
unpadded. A wallet whose account publishes a key writes every entry under the
id that key derives.

**Binding.** A key is bound to a participant by a **self-claim**: a `joinBill`

- whose `author` equals the `id` of the participant it carries,
- whose participant states an `identityKey` deriving that id, and
- whose `sig` verifies against that key.

**A record stating a key under any other id is set aside** with
`participant_id_not_derived`, whoever wrote it and whether or not a verifier is
supplied. The creator's own record is the one exception.

**The creator is bound by the invite, not by a join.** The bill's id is the
digest of the entry that opened it (§9.4), and that entry states `creatorKey`.
A reader MUST bind the creator's participant id to that key when the entry's
own `sig` verifies against it, whatever that id is, and MUST NOT bind any other
key to it. Without the signature check, anyone could open a bill naming
somebody else's public key and be taken for them.

**A withdrawal does not undo a claim.** A reader MUST resolve identity over the
whole entry set, including entries §10.8 withdrew, and MUST NOT resolve it over
the live set §10.3 folds.

**What follows from a binding.** For a participant whose key is bound:

- A `joinBill` carrying their id, creating their record or changing it, MUST be
  authored by them and MUST verify against their key, or it is set aside with
  `unauthorized_entry`. This also covers a participant who never joined by an
  entry of their own, such as a creator.
- Any entry authored as them MUST verify against their key, or it is set aside
  with `unauthorized_entry`. §10.3 applies this to every copy of the entry.

**An unbound identity is admitted unverified**, except for a `setRate` (§10.1)
and the confirmations §10.5 names. Anybody holding the invite can write as a
participant with no bound key, so the rules of §10.4 and §10.8 protect only
those with one. A wallet that wants those rules to hold has every participant
publish a key on joining.

**A device is on a bill as itself only once the fold binds its id.** Anybody
who has shared a bill with a person knows their id, and can write an unsigned
`joinBill` under it with their own payout before that person joins. So a host
MUST NOT treat itself as joined while the fold binds no key to its id. It
writes its own signed join, which binds its key; the planted copy is then set
aside. `joinedAsMe` / `joined_as_me` in both host packages answer this, and
`join_needed` in the binding says why a device must still join: `not_joined` or
`not_bound`.

### 10.8 Who may withdraw an entry

**An `amendEntry` is its author's alone, whatever it targets.** One exception,
for a restated expense, is below.

**An amendment that has been withdrawn does not apply.** Withdrawals are
resolved before amendments are applied, so the entry it corrected reads as it
was written.

**A `voidEntry` depends on what it targets:**

| target | who may withdraw it |
|---|---|
| `addExpense` | its author, **or the bill's creator** |
| `recordPayment` | its author, **or either participant the payment names** |
| `joinBill` | the creator, **or that participant themselves** — and only under the rule below |
| `setRate` | its author, **or the bill's creator** |
| `createBill`, `closeBill`, `confirmPayment`, `amendEntry`, `voidEntry` | its author |

Anything else is set aside with `unauthorized_entry`.

**Withdrawing a withdrawal.** A `voidEntry` may target another `voidEntry`. The
entry the first one removed is then on the bill again.

**A withdrawal is in force unless a withdrawal naming it is itself in force and
authorised.** `at` plays no part. Withdrawals never name each other in a
circle, because each names its target by digest (§9.5). Decide authorisation
first, for every withdrawal; only an authorised one counts. Then resolve from
the ones nothing names, inwards. In a chain of three, the first is back in
force.

An implementation MUST resolve withdrawals this way before applying any of
them.

**Taking somebody off the bill.** A `voidEntry` targeting a `joinBill` MUST be
refused with `participant_still_named` when any surviving entry that
participant did not write names them: as an expense's `paidBy` or in its split,
or as a payment's `from` or `to`. A split names everybody in any of its members
(`among`, `amounts`, `basisPoints`, `shareCounts`, an item's `sharedBy`),
whatever its `type`. An amended entry names them if either the amendment or the
entry it corrects does.

- The check runs after every other withdrawal is resolved, so withdrawing their
  expenses first and then removing them is permitted.
- An entry the participant wrote themselves never holds back their removal.
  Once they are off the bill, their own entries that name them are set aside,
  each reported with its code.
- Coming back is a new `joinBill`.

**A restated expense stays its author's to correct.** A restatement (below) is
written by the creator, or by the expense's author, taking somebody off.

- An `amendEntry` of it MAY also be authored by whoever wrote the expense it
  restates, following a chain of restatements to the first. §10.4 otherwise
  holds.
- Only the restatement's author and the creator may withdraw the restatement.
  Withdrawn, it puts back the expense it replaced, which still names whoever
  was taken off.
- To take the expense off the bill, its author or the creator withdraws its
  first entry. The restatement goes with it and the removal stands.
- `expenseWithdrawalTarget` / `expense_withdrawal_target` name the entry to
  withdraw, and `expenseCorrectors` / `expense_correctors` who may correct it.

A host MUST NOT write an `amendEntry` of an entry the log holds but does not
have in force (a withdrawn entry, or one a restatement replaced), and refuses
with `unauthorized_entry` (`refusalOf` / `refusal_of`). The fold would admit
it, the restatement would go stale, and the person taken off would be back.

**Recording a payment.** A `recordPayment` entry MUST be authored by the
payment's `from` or its `to`, and is otherwise set aside with
`unauthorized_payment`.

**Asking before writing.** An implementation SHOULD let a caller ask, before it
appends a `voidEntry`, whether the withdrawal would be refused: given an
author, the entry they mean to withdraw and the bill's creator, it answers the
refusal or nothing.

`BillLog.refusalOf` / `refusal_of` in both host packages, and `entry_refusal`
in the binding, answer this for any entry by folding the log with the entry in
it: the §12 code it would be set aside with, or nothing. `unknown_participant`,
`unknown_entry` and `unknown_payment` wait on an entry the device may not hold
yet, and the entry applies once that one arrives (`codesAnEntryOutgrows` /
`CODES_AN_ENTRY_OUTGROWS`). A host writes nothing on any other code.

**Asking before taking somebody off.** Before writing a `voidEntry` of a
`joinBill`, an implementation SHOULD answer what still names the participant,
and what of it the author may change first. `planRemoval` / `plan_removal` in
both host packages, and `plan_removal` in the binding, answer it from the log,
the bill it folds to, the creator, the author and the participant.

They read:

- the entries the fold holds in force (`FoldedBill.inForce` / `in_force`):
  admitted at ingress, not withdrawn, not replaced and not a restatement that
  does not apply, whether the fold applied each one or set it aside. An entry a
  verifying reader refused, such as one signed by a key other than its
  author's, names nobody;
- an amended entry through both the entry and the amendment the fold chose for
  it (`amendmentOf` / `amendment_of`);
- one reading per entry id;
- the person's own entries too, unlike the fold's rule above, so that no record
  they wrote of money they paid or received is set aside.

They return, in log order:

- **the expenses the author can write again without them.** Such an expense is
  applied by the fold, not paid for by them, written by the author or on a bill
  the author created, and its split still divides the amount once they are
  taken out (`splitWithout` / `split_without`): an `equal` or `shares` split is
  shared among the rest, and an `itemized` split has them taken off each item.
  Every member the split's `type` does not read loses them too. An expense
  named only by the entry an amendment corrects is written again as it reads
  now;
- **every other entry that names them**, and why:
  - an expense the fold does not apply;
  - an expense they paid for;
  - an expense written by somebody else on a bill the author did not create
    (with its author);
  - an expense whose split needs a person's choice: `exact` and `percentage`
    figures that must still add up, an item only they shared, shares that leave
    nobody a share;
  - a payment from or to them;
  - a confirmation they wrote;
- **every `joinBill` not withdrawn that states them** (`joins`). They stay on
  the bill while any one of them stands, so taking them off withdraws every
  one.

Each expense is written again as a restatement (below), never as an amendment.

The answer goes stale as soon as another entry arrives. A host SHOULD plan
again immediately before writing, and write nothing when the plan differs from
the one the person agreed to (`RemovalPlan.sameAs` / `same_as`,
`same_removal_plan` in the binding).

**Whole or not at all.** A host SHOULD write the restated expenses only when
nothing else names the participant and it may withdraw their joins, as the
bill's creator or the participant themselves (`mayWithdrawJoins` /
`may_withdraw_joins`). `RemovalPlan.complete` / `complete()`, and `complete` on
the binding's plan, hold both. It then withdraws every join with them, **in one
write**: written apart, a sync between them leaves the expenses restated and
the participant still on the bill.

`removalEntries` / `removal_entries` in both host packages, and
`removal_entries` in the binding, build exactly those entries for a complete
plan. They refuse any other: `unauthorized_entry` when this device may not
withdraw the joins, `participant_still_named` when something else names them.

`RemovalPlan.shareChanges` / `share_changes` (`removal_share_changes` in the
binding) says what writing them moves: for each participant, how much more they
owe in the bill's minor units, every restated expense split by §4 before and
after. The participant taken out has minus their share, the figures sum to
zero, an unchanged participant is left out, and a running total past §2.2's
bounds is refused with `amount_overflow`.

**Restating an expense.** An `addExpense` carrying `targetId` restates the
expense that entry added: the target is not applied, and the restatement
applies in its place. `basis` names the `amendEntry` the fold applied to the
target when the restatement was written, and is absent when none was. A
restatement applies only when, after every withdrawal is resolved:

- its target is an `addExpense` (`amend_kind_mismatch` otherwise) the log holds
  (`unknown_entry`);
- its author may withdraw the target by the table above: the target's author or
  the bill's creator (`unauthorized_entry`);
- the target is not withdrawn. A restatement of a withdrawn expense applies to
  nothing and is not set aside, and it applies again if that withdrawal is
  itself withdrawn;
- when the target is itself a restatement, it is the one that applies to its
  own target, and the amendment the fold applies to the target is the one
  `basis` names, or none when `basis` is absent (`restatement_stale`);
- and no earlier restatement of the same target, by §10.2's order, also passes
  these checks (`restatement_superseded`).

A restatement that does not apply is set aside with its code, leaves its target
as it stood, and names nobody for the still-named check. Withdrawing a
restatement puts its target back, or lets the next restatement of it apply.

These checks choose the one restatement that replaces its target **before** its
own expense is applied. It replaces the target and supersedes every later one
even when its expense is then set aside (a split §4 refuses, a `paidBy` not on
the bill), and the expense is then off the bill until it is written again. A
host MUST NOT write a restatement its own trial fold sets aside ("Asking before
writing", above).

**Why one, and why `basis`.** Two devices can restate one expense at the same
time, and only one may count. A stale `basis` means the writer had not seen a
correction: the correction stands, and the participant stays on the bill until
the removal is planned again.

**What removal does not do.** Removal does not change the bill's key (§11.1).
The person taken off can still read every entry written afterwards, and can
write a new `joinBill` that puts them back. A wallet that offers removal SHOULD
say both, and SHOULD show everybody on the bill a join from somebody whose
earlier join was withdrawn.

### 10.9 Closing a bill for settling

The creator says that a bill is ready to be paid by writing a `closeBill`:

```json
{"kind": "closeBill", "close": {"covers": "<digest>"}}
```

```
covers = base64url( SHA-256( "splitz-close-v2" || canonical({"balances": B}) )[0..16] )
```

`B` maps each participant to what the bill's expenses alone leave them: the
amounts they paid less their shares under §4, summed over every expense §10.3
applies, in minor units as a JSON integer. It holds only the participants whose
figure is not zero. Payments and confirmations play no part. `canonical` is
§9's encoding.

The fold reports this digest as what a close written now covers (`closedOver` /
`closed_over`). It reports the bill **closed**, naming the close
(`closeEntry`), while a close in force:

- was written by the creator. Any other author's is set aside with
  `unauthorized_entry`, and so is the creator's when a verifying fold has not
  bound the creator's key;
- carries `covers` as 16 bytes in §9.4's canonical unpadded base64url. A
  padded, non-canonical or other-length value is set aside with
  `bill_type_error`;
- covers what the expenses now leave everybody owing;
- and is the creator's latest close by §10.2's order, counting one withdrawn.

**Reopening.** The creator alone withdraws a close, and that reopens the bill.
A withdrawn close stays the latest, whether or not it was well formed, so the
bill reads open even when its expenses return to what an earlier close covered.
A fresh close closes the bill again. A close set aside and not withdrawn
decides nothing. The creator may amend a close (§10.4), and the amendment's
`covers` is what it covers.

**A close is not dated against the expenses.** An expense added, corrected or
withdrawn after the close opens the bill again when it changes what somebody
owes, whatever its `at`. One that moves nobody's figure, such as an expense
paid by and shared by the same person, leaves the bill closed.

**A close or reopen is dated after the last one**, or a device whose clock
trails could never close the bill. A host MUST date a close, and the withdrawal
of a close, no earlier than one millisecond after the latest `at` (§9.3) of any
close the creator wrote or any withdrawal of one the creator wrote, when that
is later than its own clock.

- Under a verifying fold only an entry that verifies against the creator's
  bound key counts, and with no key bound none does (§10.3).
- A close or withdrawal anybody else wrote is set aside and dates nothing.
- When no instant one millisecond later exists, the host refuses with
  `bill_type_error`.

`closeFor` / `close_for` and `reopenFor` / `reopen_for` do this, from
`FoldedBill.lastCloseAt` / `last_close_at`.

An open bill admits a payment exactly as a closed one does. §14.9 keeps a host
from starting one.

## 11. Invites

### 11.1 Invite URI

```
splitz://join?v=1&b=<billId>&k=<key>&n=<name>[&x=<expiry>]
```

`k` is the base64url-encoded symmetric key the bill's contents are encrypted
under. **This protocol carries the key; it does not encrypt.**

**The grammar is exact, and a reader MUST NOT delegate it to a general URI
library**, because two libraries read these cases differently:

- The scheme and host are matched **case-sensitively** against `splitz://join`.
  `SPLITZ://join` and `splitz://JOIN` are not invites.
- Nothing may follow `join` but an optional `?` and a query. A path, a port,
  userinfo or a fragment makes it not an invite. A `#` inside the query is an
  ordinary character of the value it appears in.
- Values are percent-encoded outside the unreserved set plus `!*'()`. On
  reading, **`+` is a literal plus, never a space**. A malformed escape is left
  literal.
- Where a parameter appears more than once, **the first occurrence wins**.
- `v` MUST be a bare decimal integer of at least 1, and `k` MUST decode as
  unpadded base64url, which refuses `+`, `/` and `=`.

**Scan padding.** A reader MUST strip exactly U+0009, U+000A, U+000D, U+0020
and U+FEFF from both ends before matching the scheme, and MUST NOT strip
anything else. Do not use a language's `trim`: Dart's `String.trim()` strips
U+FEFF and Rust's `str::trim()` does not. The same characters inside the URI
are content, so `splitz://join ?v=1` is not an invite.

**`b`** MUST hold only base64url characters (`A`–`Z`, `a`–`z`, `0`–`9`, `-` and
`_`) and at most 128 of them, or it is refused with `invite_bad_bill_id`. A
reader uses the id as the name of a file, a relay channel or a row. **This
refuses a `+`.** A derived id (§9.4) is 22 characters.

`n` is optional and reads as empty when absent.

**`x`** is optional and holds the invite's expiry as a Unix timestamp in
seconds. **`v` and `x` are both bare decimal integers**: ASCII digits only, no
sign, no padding, no whitespace, and at most `9223372036854775807`, nineteen
digits. Anything else is `invite_missing_version` and `invite_bad_expiry`
respectively.

**An over-long numeral is refused, never raised**, with the same codes.

**An encoder refuses what this parser refuses.**

The refusals:

- `invite_not_an_invite`: anything that is not this scheme and host.
- `invite_missing_version`: `v` is absent, or present and unreadable
  (non-decimal, padded, zero, or past the bound). A wallet's message for it
  says the invite states no version it can read, never that it states none.
- `invite_future_version`: a version above the reader's.
- `invite_missing_bill_id`: `b` is missing or empty.
- `invite_missing_key`: `k` is missing or empty, or is not the 32 bytes of a
  bill key (§11.3) as unpadded base64url.
- `invite_bad_expiry`: `x` cannot be read.

Scanning the code is the whole of joining: no account, no server. Anyone who
photographs the screen can also join, and holds the bill's key for good: **an
invite is a bearer credential this protocol cannot revoke.** This version does
not specify moving a bill to a new key.

`x` does not change that. It is unauthenticated text that anyone can remove,
and the §11.2 payload carries no `x` at all. It is a freshness hint a host MAY
show a joiner, and nothing more.

**This protocol parses `x` and does not enforce it.** No refusal code means
"expired", and no reader compares `x` to a clock. Honouring an expiry is the
host's (§13). `isInviteExpired` / `is_invite_expired` answers the hint: an
invite is expired when it carries `x` and the host's clock, in whole Unix
seconds, is past it. Compare in seconds: scaling `x` to milliseconds can
overflow.

**An invite may travel as an https link**: `https://<rest>#<invite URI>`, with
the whole invite URI above as the fragment and a `<rest>` the sharer chooses. A
browser never sends a fragment to the link's host, so the host does not learn
the key.

- After scan padding is stripped, a reader that meets `https://`, matched
  case-sensitively, takes everything after the first `#` and reads it under
  every rule above. Padding inside the fragment is content.
- A link with no `#` is `invite_not_an_invite`.
- An encoder refuses with `invite_bad_link` a `<rest>` that is empty, begins
  with `/`, or holds a `#` or anything but printable ASCII (`!` to `~`).

### 11.2 Scanned payloads

`splitz1:<base64url>` carries an invite together with the log, so a joiner who
scans it holds the bill. `splitzd1:<base64url>` carries the joiner's answer:
the entries the inviter has not seen. Two scans, no network.

**A payload is capped at 2322 characters of encoded body in both directions**:
the base64url after the prefix, not the whole scanned string. A device refuses
to encode past the cap (`payload_too_large`) and refuses to *decode* past it. A
bill that has outgrown a scan needs a relay.

2331 is what a version-40 QR code holds in byte mode at error-correction level
M. 2322 is that less the 9 characters of `splitzd1:`, so a body at the cap fits
behind either prefix.

The body is an object carrying `v` and `log`. **`v` is bounded exactly as §11.1
bounds the invite's**: an integer of at least 1 and at most
`9223372036854775807`, and anything else is `payload_damaged`.

**Only `splitz1:` carries an `invite`**, and only an object is one. It is
*intended* to hold §11.1's `v`, `b` and `k`. This section checks only that it
is an object, so an empty one is accepted, and the caller puts what is inside
through §11.1. A reader **MUST** ignore an `invite` on a `splitzd1:` payload
and one that is not an object. A delta's reader already holds a key and must
not take a second one from a peer.

**A body nests at most 64 levels deep**, and deeper is `payload_damaged`.
**§10.1 bounds a single entry at 62**, with `bill_type_error`: the body and its
`log` add two levels, and an entry that arrives over a relay (§11.3) never
passes through this section. **The body itself is level 1, and every value
occupies a level, scalars included**: a string inside an array inside the body
is level 3. The deepest a conforming document reaches is **nine**: body, `log`,
the entry, `expense`, `split`, `items`, the item, `sharedBy`, the id. Do not
rely on a JSON library's own depth limit.

What fills a payload: an 86-character signature on every entry; a 43-character
creator key and a 22-character nonce on the `createBill`; a 43-character
identity key (§10.7) on a joiner's participant; about 106 for a payout address;
and base64url adds a third again.

Every figure below comes from the named case in `vectors/payload.json`, and
**the vector is the normative statement**. Rows three to five use ids
`ana`/`ben`/`cai`, display names of three characters, a bill name of six,
106-character payout addresses, and an expense whose description is six
characters.

| payload | case in `vectors/payload.json` | encoded |
|---|---|---|
| one `createBill`, two `joinBill`, no expenses, its invite, single-character ids, no display names, the joiner publishing an identity key | `the_smallest_signed_bill` | **1268** |
| the same with the ids and names a wallet would write | `…_a_wallet_would_write` | **1323** |
| two participants with payout addresses, one expense | `two_payable_participants_and_one_expense` | **2111** |
| three participants with payout addresses, no expenses | `three_payable_participants_and_no_expenses` | **2188** |
| three participants with payout addresses, one expense | `three_payable_participants_and_one_expense` | refused |

**Plan against the last three rows.** A scanned `splitz1:` reaches **two people
and one expense, or three people and none.** A bill past that needs a relay.
Each participant with a payout address costs between 531 and 553 characters,
depending on the length of their id and display name. The third row leaves 211
characters, so free text counts too: the same bill with a 165-character
description is refused.

An implementation **MUST NOT** set the cap below the smallest signed bill, and
a conformance suite **SHOULD** assert that the smallest signed bill encodes.

The refusals:

- `payload_not_a_payload`: the text starts with neither prefix.
- `payload_damaged`: the base64url does not decode, or it decodes to anything
  but RFC 8259 JSON. A `NaN` or `Infinity` literal, a number no double holds
  such as `1e400`, and a string carrying a lone surrogate are not RFC 8259 JSON
  here. JSON that is not an object is damaged too.
- `payload_missing_body`: the body is an object carrying no log.
- `payload_future_version`: a version above the reader's.

The encoded body is canonical JSON (§9.3), base64url without padding. Scan
padding (§11.1) is stripped from both ends before the prefix is matched and
before the size is measured, so padding does not count toward the cap.

### 11.3 Sealing an entry for a transport

Each entry is sealed under the invite's key before any transport sees it, so a
relay stores only a blob, its size, and when it changed. The host does the
encrypting (§13). This section fixes what two wallets must agree on.

**The cipher** is XChaCha20-Poly1305: a 192-bit nonce, a 256-bit key, a 128-bit
tag.

**The key** is the 32 bytes the invite carries as `k` (§11.1).

**The plaintext** is the entry's canonical JSON (§9.3), UTF-8, **not whatever
the encoder emitted**, and padded (below) in a version 2 frame.

**The padding.** A version 2 frame seals the plaintext followed by one `0x80`
byte and then zero bytes, to the smallest of 1024, 2048, 4096, 8192, 16384 and
32768 bytes that holds both (`padSealed` / `pad_sealed`). A blob's size then
shows only which bucket its entry fell in.

- An entry whose canonical bytes and the marker are over 32768 is refused with
  `sealed_too_large` (`sealedSizeRefusal` / `sealed_size_refusal`). A host MUST
  NOT write one: `signEntry` / `sign_entry` refuses it, and §10.1 sets one
  aside wherever it arrives from.
- A new expense (an `addExpense` with no `targetId`) is refused the same way
  once it leaves less than 1024 bytes under that bound (`restatementRoom` /
  `RESTATEMENT_ROOM`), so that a later restatement of it (§10.8) still seals.
- A push leaves out an entry that cannot be sealed and sends the rest.
- A reader opens a version 2 plaintext only when it ends in `0x80` and then
  only zeros, and its length is the smallest bucket that holds what precedes
  the zeros (`unpadSealed` / `unpad_sealed`). Anything else is
  `sealed_malformed`.

**The nonce** is `SHA-256(plaintext)` truncated to 24 bytes, over the padded
bytes in a version 2 frame. The same entry therefore always seals to the same
blob, and a relay stores it once however many times it is pushed. Do not derive
the nonce from the entry id: two payloads under one id would repeat a nonce,
and a relay could then read the xor of two plaintexts.

**The frame** is, in order: one version byte, the 24-byte nonce, then the
cipher's output, which is ciphertext followed by its tag. The whole is unpadded
base64url. There are no length fields.

The version written is **2**. A reader opens versions 1 and 2; version 1 seals
the plaintext without padding. A reader MUST refuse one above its own with
`sealed_future_version` rather than guess, and refuse with `sealed_malformed`
one below 1, an unparseable body, or a frame too short to hold a nonce and a
tag. **A version of zero is a malformed frame and not a future format**: an app
update would not help.

A sync counts a blob in a later format apart from one that does not open
(`SyncResult.tooNew` / `too_new`; `OpenedBlobs.too_new` in the binding), so a
person is told their app needs an update rather than that somebody holds a
different key.

**The channel** a bill's blobs are pushed to and pulled from is the bill id's
SHA-256, lower-case hex. Every participant computes the same channel, and a
relay cannot turn it back into the id.

**What a relay learns.** It never sees a name, an amount or an address. It does
see how many blobs a channel holds, which bucket each fell in, when each is
written and read, and the network address a request comes from, unless the
route hides it. By timing it can tell which channels one device reads.

**A blob that does not open** (wrong key, altered bytes, or a plaintext that is
not an entry) is skipped, not raised. Anybody who has the channel can push one,
and it must not stop the rest of a sync.

## 12. Error codes

`empty_weights`, `negative_weight`, `zero_weight_sum`, `allocation_overflow`,
`weight_sum_overflow`, `negative_share`, `amount_overflow`, `amount_too_large`,
`exact_limit_too_large`, `unauthorized_entry`, `amend_kind_mismatch`,
`bill_ambiguous_entry`, `bill_missing_entry_payload`, `empty_split`,
`exact_total_mismatch`, `percentage_not_full_scale`, `itemized_no_items`,
`itemized_unassigned_item`, `itemized_total_mismatch`, `currency_mismatch`,
`unknown_participant`, `unknown_entry`, `duplicate_participant`,
`duplicate_payment`, `duplicate_expense`, `participant_id_not_derived`,
`self_payment`, `bill_bad_participant_id`,
`unknown_payment`, `unauthorized_confirmation`,
`confirmation_missing_reference`, `unauthorized_payment`, `id_not_minted`,
`participant_still_named`, `restatement_stale`, `restatement_superseded`,
`ambiguous_create`,
`bill_unknown_confirmation_method`, `canonical_json_float`,
`rate_currency_mismatch`, `rate_not_positive`, `negative_amount`,
`rate_amount_too_large`, `balances_nonzero_residual`, `log_empty`,
`log_no_create`, `create_unbound`, `create_id_not_derived`,
`bill_missing_version`, `bill_future_version`, `bill_type_error`,
`bill_missing_currency`, `bill_bad_currency`, `bill_not_scalar_values`,
`entry_id_not_derived`,
`bill_unknown_split_type`,
`bill_unknown_split_mode`, `bill_unknown_entry_kind`,
`bill_unknown_settlement_method`, `bill_unknown_payout_method`,
`invite_not_an_invite`, `invite_missing_version`, `invite_future_version`,
`invite_missing_bill_id`, `invite_bad_bill_id`, `invite_missing_key`,
`invite_bad_expiry`, `invite_bad_link`, `invite_key_mismatch`,
`payload_not_a_payload`, `payload_damaged`,
`payload_missing_body`, `payload_future_version`, `payload_too_large`,
`sealed_malformed`, `sealed_future_version`, `sealed_too_large`,
`zip321_no_payments`,
`zip321_too_many_payments`, `zip321_amount_not_positive`,
`zip321_amount_too_large`, `zip321_memo_too_large`, `zip321_bad_address`,
`zip321_bad_currency_code`, `zip321_fiat_not_positive`,
`zip321_fiat_too_many_digits`, `zip321_no_address`,
`zip321_not_canonical`, `zip321_memo_undeliverable`, `address_invalid`,
`payout_not_declared`, `obligation_mixed_payers`, `payment_not_positive`,
`payout_incomplete`, `swap_missing_reference`, `bill_not_closed`,
`bill_closed`.

**The code is part of the protocol; the message that accompanies it is prose
and is not.** A user-facing string MUST be derived from the code.

Every refusal a host function returns for a person to read carries one of these
codes. These failures carry none, because they do not refuse what a person asked
for, and a host says them in its own words. Each item names the Dart host's
types, then the Rust host's `HostError` variants:

- a relay, a price source or a swap provider that did not answer as it should
  (`SplitsRelayException`, `SplitsSyncException`, `ZecPriceException`,
  `SwapException`; `Relay`, `Sync`, `Price`, `Swap`);
- storage that would not read or write (`BillStorageUnreadable`; `Storage`,
  `Unreadable`);
- a send still under way (`SendInFlight`, `Unrecordable`; `SendInFlight`);
- a held key the bill does not match (`BillKeyConflict`; `KeyConflict`,
  `ForeignKey`);
- a caller's own error, an argument no honest flow passes (`ArgumentError`;
  `Malformed`);
- a blob this device holds that will not seal or open, before any peer's content
  is read (`SealingException`; `Sealing`);
- a fault in the host itself (`UnansweredSignatureQuestion`, and
  `SeedDriverException` in development builds).

`SwapRefused` / `SwapRefused` carries a typed refusal, which a host words. So do
`NamedSendRefusal` and `OwnPaymentWithdrawal`, the same names in both hosts.
A transaction the wallet built that is not the one the person reviewed, because
the wallet read its outputs differently or the fee is higher, is answered in a
sentence (`proposalProblem`, `feeRaisedProblem`; `proposal_problem`,
`fee_raised_problem`).

`vectors/messages.json` gives one plain-language sentence per code, which a
host MAY show as it stands. Both implementations return it from
`describeCode` / `describe_code`, and answer empty for a code they do not
define.

**Every code in this list MUST have at least one vector that produces it**, with
one exception, named below.

`balances_nonzero_residual` has its vectors in `settlement.json`: no bill can
raise it (§4), only balances passed directly to §6.

`bill_not_scalar_values` is that exception. Its input is a JSON document
carrying a lone surrogate, which a conformant JSON reader refuses, so a vector
file holding one could not be read at all. Each implementation whose string type
admits a lone surrogate MUST carry the case in its own suite instead; one that
cannot represent the input is conformant without it.

## 13. What this protocol does not specify

These are left to the wallet, or are limits of this protocol:

- **Transport.** Moving sealed entries: over what, with what retries, stored for
  how long; and running the cipher §11.3 names.
- **Which network a wallet transacts on.** §8.6 answers the network an address
  belongs to. The wallet compares it with its own network, and decodes a
  receiver's bytes as a key when it builds the transaction.
- **Transaction construction, fees, signing, broadcast.** This protocol produces
  a §8 payment request URI and stops. When several people contribute to one
  transaction, a wallet may build a partially-created transaction (PCZT)
  instead.
- **The curve operation.** The host produces and checks the Ed25519 signature
  itself. §10.6 fixes the message it covers, and §10.1 what a host that verifies
  must check.
- **Where a private key lives**, and how a participant comes by one. §10.7 fixes
  what a published key binds and what a reader does with it.
- **Storage.** Every participant id other than the bill creator's key is opaque
  and unauthenticated until §10.7 binds it. Anyone holding the invite can append
  any entry as anyone; §10.4 limits what that achieves silently, and does not
  prevent it.
- **Surfacing a changed pay-to address.** §10.3 records every one; a wallet
  MUST show them before settling.
- **Honouring an invite's expiry.** §11.1 fixes how `x` looks and parses it. The
  wallet compares it to a clock, and decides which clock and what to do when two
  devices disagree. So there is no refusal code for an expired invite.
- **Rate discovery.** §7 specifies what a bill's fixed rate does, not where it
  came from.

## 14. What a host must supply, show and refuse

§13 lists what this protocol leaves to a wallet. This section states what it
requires of one. A wallet that keeps §1–§12 and breaks these rules sends money
to the wrong place or sends it twice.

### 14.1 What a host supplies

- **The participant id it speaks as.** Every entry it writes is authored by
  that id, and §10.4 decides what the id authorises.
- **The address it is paid at, or none.** A participant with no address is
  reported under §8.5 and MUST NOT be dropped from a request.
- **A clock** producing §9.3 instants. It is read when an entry is written and
  never while folding, so that one entry set always gives one bill.
- **Unpredictable randomness** for §9.4's nonce. With a repeated nonce, two
  bills with the same name, currency, split, instant and creator are one bill.
- **A way to send** a §8 payment request, answering as §14.3 requires.
- **Optionally a signature and a verifier** over §10.6's message. A host that
  supplies neither leaves every participant unauthenticated (§10.7).

### 14.2 What a host MUST put in front of a payer before settling

- Every recipient the request cannot carry, with the reason for each (§8.5).
- Every pay-to address the fold recorded as replaced (§10.3): any payout of a
  participant whose key is not bound, the first of one whose key is.
- Every debt with a payment recorded and not yet confirmed (§10.5).
- Every recipient paid by a preference other than their first (§14.8).
- Every output to a transparent address (§9.1), and that the payment is public
  on chain, once for each such output. This covers every output of the request
  handed to the wallet, a swap's deposit (§14.10) as much as a debt's.
- For every rerouted payment (§6.3), each debt it covers that is owed to
  somebody other than its payee: to whom, and how much.
- Every recipient paid more than the debts the bill records explain, and that
  it is so (§6).
- The rate the request was priced at, and the ZEC amount and address of every
  output.

A host SHOULD also compare the rate with a live price where it can read one,
and warn when they are 5% or more apart. The difference is a percentage of the
live price, truncated toward zero, 5 or more either way: a rate of 1050 against
a live 1000 warns (5), and 1000 against a live 1050 does not (−4)
(`ratePercentOff` / `rate_percent_off`, `rateFarFromLive` /
`rate_far_from_live`). It says so when it has no live price to compare. A host
SHOULD warn a payer when whoever set the rate is somebody the request pays.

A payee MUST be shown the same before confirming a payment: the ZEC the record
says was sent, the rate it was priced at, and its reference.

**Checking the payer's screen.** `checkPayerReview` / `check_payer_review` in
both host packages, and in the binding, takes the obligation about to be sent,
the folded bill and the strings the review screen displays. It answers each of
these facts that the text does not contain:

- every unpayable recipient's name and the wallet's words for its reason;
- the name of every participant whose address was replaced, together with the
  wallet's words that it was (given under `replaced_address`), once for each
  such participant;
- every participant a pending payment is owed to or went to;
- every recipient the payer chose to pay by a lower preference, with the
  wallet's words for it;
- for every debt a rerouted payment covers that is owed to somebody else, that
  person's name and the amount (`fiatFigure` / `fiat_figure`);
- every recipient paid more than the bill's debts explain, with the wallet's
  words for that;
- every recipient paid at a transparent address, with the wallet's words that
  the payment is public (given as `publicWords` / `public_words`), once for
  each such output;
- every transparent address in `deposits` (the outputs the request pays beyond
  the obligation, as a swap's deposit), with those words once more;
- the rate figure, and each output's ZEC amount and address.

**An address or a reference counts as shown** when the text holds it whole. It
also counts when the text holds its first 20 characters, the least ZIP 316 lets
a shortened Unified Address show, and then stops agreeing with it on a
character that is not an ASCII letter or digit: an ellipsis, a space, the end
of the line. A character is a Unicode scalar value (§2.3).

**Checking the payee's screen.** `checkPayeeReview` / `check_payee_review` runs
the payee's list against the text of the screen a payment is confirmed on. Each
of the record's ZEC, rate and reference that it carries must be shown, written
and matched as above. A `shieldedZec` or `swap` record that lacks one must say
so in the wallet's own words for a missing figure. A `cash` record needs
nothing shown.

**The fee shown is a ceiling.** A host that showed the payer a fee MUST NOT
broadcast a transaction whose fee is above it. It discards the proposal and
refuses the send before anything leaves the wallet (§14.3), with the sentence
`feeRaisedProblem` / `fee_raised_problem` gives. A fee at or below the one
shown is sent (`sendReviewedPaymentRequest` / `send_reviewed_payment_request`
in both host packages).

**What was shown is what is sent.** Immediately before the wallet is called, a
host MUST work the request out again from the bill as it holds it then, with
the payout choices the payer made, and MUST NOT send when it differs from the
request the payer reviewed (`requestStands` / `request_stands`; through the
binding, `obligation_via` again and its `uri` compared).

### 14.3 A send has three outcomes, not two

A transaction may:

1. reach the network;
2. be refused before it is built; or
3. be **built and signed and not handed to the network**. This one may still
   land.

A host's send reports which of the three occurred, rather than returning a
transaction id or raising.

- A wallet MUST NOT record a payment (§10.5) for any outcome but the first.
  Recording the third settles a debt that nothing on chain settled.
- A wallet MUST NOT retry the third as though it had failed. That can pay the
  debt twice, and this protocol has no remedy for an overpayment.

**The note.** A host writes a send down **before** calling its wallet, in
storage that outlives the process. While the note stands, it refuses every
further send from that bill, including a second send started in the same
process before the first note is written. A note that will not read blocks
exactly as a readable one does.

When the wallet answers, the note goes if the send was refused, or if it
reached the network and its records are on the bill. Otherwise the note stays,
carrying the transaction id when the wallet named one, until a person says
which way the send went. `PendingSends` implements this in both host packages.

**A person's word that nothing left the wallet is checked before the note
goes.** For a note that names no transaction, a host MUST NOT remove it on that
word:

- while the wallet is still sending any transaction; or
- while the wallet holds a transaction it built itself at or after the note's
  `at`, compared to the second, that may be this send. It may be this send when
  what it sent out of the account (the balance it took less its fee) is what
  the note's request sends in all, or when the transaction or the note does not
  say. A transaction that sent out something else is another payment and does
  not hold the note.

Clearing a note too early pays the debt twice. A note that will not read names
no instant and is held only by what is still sending. `unsentClaimRefusal`
implements the check in both host packages.

A note that names its transaction is decided by where the wallet's history
shows that transaction instead:

- neither mined nor expired, or mined: the host MUST NOT remove the note on
  that word. The first may still be broadcast; the second went through and is
  recorded, not cleared;
- expired, or absent from a history the wallet read: it can no longer land;
- **a history that could not be read is neither**, and MUST NOT be taken for
  "absent": the note stays (`unread`).

`namedSendRefusal` / `named_send_refusal`, and `pending_send_named_refusal` in
the binding, implement this.

### 14.4 A pending payment withholds the whole debt

A balance moves only on confirmation (§10.5), so a debt this payer has already
paid is still in the plan §6 produces.

- A wallet MUST NOT include such a debt in a request. A settlement carries such
  a debt when a payment the payer recorded, and that is not confirmed, names
  its payee **or any creditor whose debt it covers** (§6.3). A payment the
  payer recorded is one whose entry the payer wrote. A record its payee wrote
  does not count.
- A pending payment counts first against the payer's own settlement to the
  person it paid. Only what was paid **beyond** that settlement withholds
  another settlement covering that person. A payer with no settlement to them
  has all of it beyond. Paying several people exactly what their settlements
  ask therefore holds back no other debt (`withholdings` in both packages;
  `vectors/withholdings.json`).
- What a request carries, plus every payment the payer recorded that is not
  confirmed, MUST NOT exceed the payer's debt in the plan. A host takes the
  payer's settlements in the plan's order and carries each one only while the
  debt less everything pending and everything already carried covers it. One
  that does not fit is withheld whole, and names the recipients paid beyond
  their own settlement. When more is pending than is owed, the request carries
  nothing.
- What other payers have in flight to a payee counts too. A settlement MUST be
  withheld when what the plan still owes the payee in total, less the two
  amounts below, is less than the settlement:
  - the payments recorded to its payee by **other** payers, each record written
    by its own payer, none confirmed;
  - what this request already carries to that payee.

  The held debt reports what others have in flight to the payee (`othersPaid` /
  `others_paid`). The payee releases it by withdrawing a record of money that
  never came (§10.8).
- **A total of payment records past 2^63 − 1 counts as 2^63 − 1**, here and
  nowhere else, rather than being refused with `amount_overflow` (§2.2).
- Where the amount pending is **less** than the debt, the **whole** debt is
  withheld rather than the remainder.
- What is owed and what is pending are reported as two quantities. The pending
  amount is what is pending to the payee plus, for every other creditor the
  settlement covers, what was paid to them beyond their own settlement. For a
  settlement only the bound of the third rule withholds, it is what was paid
  beyond their own settlement to every creditor.
- Each withheld debt names the recipients its pending records were paid to.
  Under §6.3 that can be somebody other than the payee.

A payment that never lands is withheld by the same rule. Withdrawing its record
(§10.8) releases the debt.

**A payer does not withdraw a payment its wallet shows on its way.** A host
MUST NOT withdraw its own record of a `shieldedZec` payment while its wallet
shows the transaction the record names mined or still sending: the debt would
be offered again. Once that transaction has expired unmined, or when a history
the wallet read holds no such transaction, §10.8 alone decides. A history that
could not be read leaves the record held (`unread`).
`ownPaymentWithdrawalRefusal` implements the check in both host packages.

### 14.5 A peer who is current and a peer who is behind are different answers

§11.2 caps a payload, so the entries a peer has not seen may not fit in one. A
wallet computing them MUST distinguish three states:

- the peer holds everything;
- the peer is missing entries that fit;
- the peer is missing entries that do not fit. Never report this as the first.

**A peer names what it holds by copy, not by id**: an entry's `id`, and `|` and
its `sig` when it carries one. §10.2 can keep several copies of one id, so a
peer holding only a copy whose signature fails holds the id and still lacks the
entry.

### 14.6 What is signed is what was shown

A wallet's own ZIP 321 reader may drop a payment, and the transaction then pays
less than the payer was shown.

Before signing, a host SHOULD hand the payments its wallet's reader produced,
without change, to `checkProposal` / `check_proposal` with the request it sent.
Each payment of the request (§8.7) is matched to one proposed payment with the
same address and the same zatoshi. Order is not significant, and one proposed
payment cannot answer for two. The answer lists the requested payments nothing
matched and the proposed payments that match nothing. A host MUST NOT sign
unless both are empty.

**Which addresses the wallet can pay.** A ZIP 321 reader refuses a whole
request when it cannot read one address, and §8.3's alphabet admits strings no
reader decodes. `BillHost`'s `readsAddress` / `reads_address` answers which
addresses the host's wallet can pay. The obligation reports a recipient whose
address it refuses as unpayable with reason `bad_address` and carries the rest.

- **A host that says nothing answers §8.6 `payable`.**
- A host whose wallet also pays other addresses (a transparent one, or a
  Sapling one from the Sapling pool) says so by its own reader, or, across the
  binding, by `HostFacts`' `pays_every_address`. One whose wallet pays fewer
  SHOULD say which it pays.
- `renderObligation` / `render_obligation` called without a reader carries
  every address §8.3 admits. A host that calls it directly gives it a reader
  (`readsAddress`, `render_obligation_reading`).

**A host whose wallet sends only shielded payments MUST answer false for an
address §8.6 does not answer `payable`**: a Sapling address or a Unified
Address with no Orchard receiver, on every network (ZIP 219, from NU8). The
recipient is then reported `bad_address` and the rest are carried, and the host
tells the person to ask for a Unified Address with an Orchard receiver. The
cases of `vectors/obligations.json` marked `readsPayable` render with that
reader: `a_sapling_only_member_is_withheld_and_the_rest_carried`,
`a_sapling_address_member_is_withheld_too`,
`a_sapling_only_member_refuses_the_request_when_not_skipping` and
`orchard_beside_sapling_is_carried`.

### 14.7 A payment the payee's wallet has already seen

A payee's wallet that received the transaction a `shieldedZec` record names
already holds the evidence §10.5 asks the payee for. A host MAY propose
confirming that record with `walletReceived`. It computes the proposals with
`arrivalsFor` / `arrivals_for` from every bill it holds, its own participant
id, and the transactions it received, each as a transaction id and the zatoshi
that transaction paid this account.

- **What counts as received.** Only a transaction mined in a block and not
  expired is received. A host MUST NOT pass one still in the mempool, one that
  expired unmined, or one that did not raise the account's balance. A host
  reading its wallet's history takes a row as received when its mined height is
  above zero, it is not expired unmined, and its balance change is above zero,
  with that change as its zatoshi (`isReceived` / `is_received`,
  `receivedTransactions` / `received_transactions`).
- **Byte order.** A transaction id is the hex of its id in the byte order a
  send reports it and a block explorer shows it, which is the reverse of the
  order its digest is computed in. A wallet that stores ids in digest order
  MUST reverse them first (`txidInSendOrder` / `txid_in_send_order`), or they
  match nothing.
- **What arrived is read from the wallet's own state.** A host MUST decide that
  a transaction was received, what it brought and that it was mined from what
  its wallet has already scanned and decrypted, or from a private information
  retrieval whose request does not carry the transaction id. It MUST NOT send a
  transaction id, or anything derived from it one to one, to a server in a
  request whose answer depends on it: a block explorer, an indexer, a
  lightwalletd transaction lookup or the relay. A private lookup that fails
  MUST NOT fall back to one. A transaction id MAY leave the device only on the
  person's own action that says so, such as opening it in an explorer.
- **Candidates.** A record is a candidate when it is to this participant, its
  method is `shieldedZec`, it is not confirmed, and its `reference` names a
  received transaction. Transaction ids are compared with ASCII space, tab,
  carriage return and line feed removed from both ends and ASCII letters
  lower-cased, and nothing wider.
- **A transaction named by records from more than one payer is evidence for
  none of them.** Every such record is reported as disputed and none is
  proposed: a shielded transaction does not say who sent it, and any
  participant can copy a reference off the bill. A payer is the key §10.7 bound
  to the record's `from` on its bill, or, where none is bound, that bill and
  that participant id together. An unbound id on two bills counts as two
  payers.
- **A record's ZEC must pay for what it settles.** A candidate stating
  `zatoshi` is `underpriced`, and uses none of the transaction, unless its bill
  has a rate (§7) in the record's currency and
  `zatoshi × minorUnitsPerZec × 100 ≥ amount × 95 × 10^8`, compared exactly.
  Otherwise a payer could send 1 zatoshi and record it as settling 100.00 EUR.
  The 5% leaves room for rounding and a rate set between pricing and sending.
- **A transaction's memos, where the wallet read them, must name the record's
  bill.** Each received transaction MAY carry the text memos it brought this
  account. A list, even an empty one, is what the wallet read; no list means
  the wallet cannot say. A candidate naming a transaction with a list that does
  not hold `splitz:` and the record's bill id (§8.5) is `unbound`, and uses
  none of the transaction. With no list, nothing is decided by memo.
- **A transaction's zatoshi is counted once, across every bill.** Records
  already confirmed that name it use their stated `zatoshi` first. The
  candidates then use theirs in order of bill id and payment id (§2.3). A
  candidate is `arrived` when what is left covers its `zatoshi`, `short` when
  it does not, and `unstated` when it states none. Only `arrived` may be
  proposed.
- Amounts are held inside zero and 21000000 ZEC throughout, and using up a
  share floors at zero.

§14.2 still applies: the payee is shown the proposal's ZEC, rate and reference
before a confirmation is written. A host SHOULD also show when the transaction
arrived. Where no memo was read, only the time shows that a payment was made
before the debt existed.

A host MAY write every `arrived` confirmation on one acceptance, and SHOULD
leave out of it every payment the payee should look at alone: the payer set the
bill's rate, the record is priced at a rate other than the bill's, or that rate
is 5% or more from a live price (`concernsBeforeConfirming` /
`concerns_before_confirming`).

**The payee does not withdraw what arrived.** A payee's host MUST NOT write a
`voidEntry` (§10.8) of a record its wallet proposes as `arrived`
(`Arrivals.covering` / `covering` in both host packages,
`arrived_withdrawal_refusal` in the binding): the payer would be asked to pay
again. A `short`, `unstated`, `disputed`, `underpriced` or `unbound` record is
not evidence, and stays the payee's to withdraw.

**Neither side withdraws a confirmed record.** A host MUST NOT write a
`voidEntry` of a payment record the bill holds confirmed (§10.5), or the debt
is asked for again. The fold would admit it (§10.8); the host refuses.

**Each of these is decided when the withdrawal is written.** A host decides
§14.4's, §14.7's and the confirmed rule against the bill as it folds it in the
same step that writes the `voidEntry`, not against the bill a screen showed
when it offered the withdrawal.

### 14.8 Paying by a lower preference

A recipient's first payout decides how they are paid (§9.1). A payer MAY settle
a debt by any other payout the recipient declared, for that payment alone and
for any reason. A wallet MAY make that choice itself when it cannot pay by the
first payout, taking the next one it can in the recipient's order. It MUST show
the payer which payout it passed over and why (§14.2).

`payoutFallback` / `payout_fallback` takes the wallet's reason for each
declared payout, or none where it can pay. It answers the next payout the
wallet can pay and why the first was passed over.

A payer MUST NOT change how a debt is paid while a send that carries it is
unresolved (§14.3): that send may still land, and the debt would be paid twice.
While a note is held for the bill (`PendingSends.of`, `pending_send_blocks` in
the binding), no record of paying another way is written and no other lane is
opened.

`choosePayouts` / `choose_payouts` takes a bill and the payer's choices, each a
participant id and the index of one of that participant's declared payouts. It
returns the bill with each chosen payout moved to the front of that
participant's list and the others in their declared order.

- A request rendered from it (§8.5) carries a chosen `zec` payout's address. A
  chosen `swap` or `cash` payout leaves the recipient reported as
  `payout_not_zec`, for the wallet to settle in that lane.
- Choices are checked in §2.3's order of their ids. An id not on the bill is
  refused with `unknown_participant`, and an index that is not one of that
  participant's declared payouts with `payout_not_declared`.
- A choice for somebody this payer does not currently owe is not refused, and
  changes nothing the request carries.

The choice changes no entry: every other device keeps the order the recipient
declared. A payment made this way is recorded as any other.

### 14.9 Settling waits for the creator's close

A host MUST NOT start a payment on a bill that is not closed (§10.9), because
the debt can still change. It MUST NOT send a request, send a swap deposit, or
write a record of a cash payment, and refuses each with `bill_not_closed`
(`settleRefusal` / `settle_refusal`).

`swapSendRefusal`, `swapDeposit` and `combinedSend` do not know whether the
bill is closed: a host MUST ask `settleRefusal` of the folded bill before
calling any of them, as it does before a request. The binding's
`swap_send_refusal` and `combined_send` fold the entries they are handed and
refuse an open bill with `bill_not_closed` themselves.

A host MUST NOT write an expense, a correction or a withdrawal of one on a
closed bill, and refuses with `bill_closed` (`expenseRefusal` /
`expense_refusal`). The fold would admit it and reopen the bill (§10.9).

Taking somebody off, or merging them (§14.11), restates expenses. A plan for
either (`planRemoval` / `plan_removal`, `planMerge` / `plan_merge`) on a closed
bill:

- is refused with `bill_closed` when it would restate an expense and nothing
  else holds it back;
- is returned with its blocker, and writes nothing, when a payment or another
  blocker holds it back;
- goes ahead when the person is on no expense.

A host writes a close only for the bill's creator (`closeFor` / `close_for`),
over the digest its own fold reports (`closedOver` / `closed_over`), and a
reopening as the withdrawal of the close in force (`reopenFor` / `reopen_for`).
Both refuse anybody else with `unauthorized_entry`.

### 14.10 One transaction for a request and a swap

A payer who owes some people in ZEC and one person in another asset MAY pay all
of them in one transaction: the request's outputs, and the swap's deposit as
one more output (`combinedSend` / `combined_send`). One review shows every
output, and one send settles them.

- The deposit is added only when it needs no memo, because the request carries
  none to a deposit and one sent without its memo is lost. It is never added
  for a payee the request already pays.
- The swap leg passes every check a deposit sent alone does (`swapSendRefusal`
  / `swap_send_refusal`): the quote is unexpired, the payee still asks to be
  paid that way, and the bill still owes that amount at the bill's rate.
- One §14.3 note covers the transaction. Its zatoshi are the request's outputs
  and the deposit together.
- Once the transaction lands, the request's payees are recorded under its id
  and the swap under its provider's reference, from the note alone if the app
  restarted in between. `PendingSends.recordsFor` records the request's half;
  the swap's record is written as for a deposit sent alone.

A second payee in another asset is paid by a swap of their own, sent after this
one. An expired quote is asked for again. A deposit that needs a memo is not
sent at all, alone or combined. §14.4 holds none of the sends back on account
of the others when each pays exactly its own settlement.

### 14.11 Somebody added before they joined

A creator may put a name on a bill for somebody who has not joined yet: a
`joinBill` written for them, which states no key. When the person joins from
their own device, the bill holds them twice. A host MAY offer the creator to
merge the added name into them (`planMerge` / `plan_merge`): every expense
naming the added name is restated naming the person, as payer and in the split,
and the added name's joins are withdrawn, written in one merge as §10.8's
removal is.

- A host MUST refuse to merge a participant whose record states an
  `identityKey`, or to whom §10.7 binds one, with `unauthorized_entry`: they
  joined as themselves. A merge naming somebody not on the bill, or one person
  twice, is refused with `unknown_participant`.
- Only the creator's merge is complete. Anybody else's would restate expenses
  they did not write and withdraw a join they may not (§10.8).
- In a split, a figure (`amounts`, `basisPoints`, `shareCounts`) is added onto
  the person's. A list (`among`, an item's `sharedBy`) names the person in the
  added name's place. A list that already names both is left to a person to
  edit.
- A restatement MUST leave every other participant's share of that expense, as
  §4 splits it, exactly as it was, and give the person the added name's share
  and their own summed. Where leftover units (§3) would change somebody else's
  share, the expense is left to a person to edit.
- An expense the creator cannot restate, a payment to or from the added name,
  or a confirmation by them holds the merge back. §14.9 applies to a merge on a
  closed bill.

**A payment to the added name is confirmed by the creator.** The added name
holds no key, so nobody can confirm as them. A host MUST let the creator
confirm a payment whose payee states no `identityKey` and is bound to no key
(§10.7), authored as the creator and signed (§10.5). It MUST NOT offer this to
anybody but the creator, nor for a payee who states or has bound a key. It does
offer it for a payment the creator made to the added name, where the creator
vouches for both sides.

`confirmerFor` / `confirmer_for` answer who writes a confirmation of a payment,
and `awaitingConfirmationFor` / `awaiting_confirmation_for` list what a device
may confirm; `confirm_payment_for_entry` and `awaiting_my_confirmation` in the
binding.

## 15. The wallet seam

This section specifies the seven interfaces a wallet implements so that it can
reuse the code between the protocol and a screen. A binding names them in its
own idiom. A host conforms with this section when each interface exists with the
operations named for it and keeps the rules stated under it. This is a separate
claim from §1's conformance.

**An error is raised, never returned as a value that reads as success.** Where
an interface has no answer to give (no price, no address, nothing stored), it
returns an explicit empty answer that a caller must handle. That is an ordinary
state, not a failure.

### 15.1 `SplitsWallet`

**Operations.** `account`, `sender`, `secrets`, `now`, `randomBytes`.

The device itself: who it speaks as, what it can spend, where its secrets go.

- `account` carries an id the account's identity is filed under. A device that
  signs speaks as the participant id its identity key derives (§10.7), and
  writes every entry as that id. A device that holds no identity speaks as the
  account's id. §10.4 decides what either authorises. Both ids MUST be stable
  for the life of an installed wallet; an id that changes makes this device a
  new participant on every bill.
- `account` MAY carry an identity secret and MAY carry none. When it carries
  one, the secret MUST be derived from what only the account's owner holds, so
  that a reinstall gives the same signing identity; for a software wallet that
  is its mnemonic and passphrase. It MUST NOT be:
  - anything the wallet shows or shares, such as a viewing key: whoever holds
    the secret can sign as this participant (§10.7) and redirect what they are
    paid;
  - an identifier the wallet's own database assigns, which changes after a
    restore.

  With no secret, as for a hardware account, the identity is random and cannot
  be recovered.
- A wallet whose account comes from a BIP39 mnemonic MUST supply this identity
  secret (`identitySecretFromMnemonic` / `identity_secret_from_mnemonic`; the
  binding answers the seed directly with `identity_seed_from_mnemonic`):
  1. the mnemonic and the BIP39 passphrase, each in Unicode NFKC as Unicode 17.0
     defines it, the mnemonic's words joined by one ASCII space whatever Unicode
     White_Space separated them;
  2. each UTF-8 encoded, and the two joined by one zero byte;
  3. for any ZIP 32 account index other than 0, one further zero byte and the
     index as four big-endian bytes. The index is below 2^31.

  An empty mnemonic, and a zero byte inside either text, are refused. A code
  point a later Unicode version gave a decomposition is kept as written. Use
  exactly this layout, or a person restoring into another wallet becomes a
  stranger to their bills.
- `now` MUST produce a §9.3 instant. It MUST be read when an entry is written
  and MUST NOT be read while folding, or one set of entries would fold
  differently at different times.
- `randomBytes` MUST be unpredictable. If §9.4's nonce repeats, two bills with
  the same name, currency, split and instant by one participant are one bill.

### 15.2 `WalletSender`

**Operations.** `send`, `payToAddress`.

- `send` takes one whole §8 payment request URI and MUST build, sign and
  broadcast a **single** transaction paying every output in it. A `tex` output
  (§8.6) is never put in a request with others: ZIP 320 pays it from transparent
  funds alone, which from a shielded balance takes two transactions.
- `send` MUST report which of §14.3's three outcomes occurred rather than
  returning a transaction id or raising. A refusal the wallet chose and one the
  network gave are both §14.3's second outcome: nothing was spent.
- A transaction id MUST be present when the send succeeded, and MAY be present
  for the third outcome when the wallet knows the transaction it built. On
  success it becomes the reference of the payment entry §10.5 records. On the
  third it goes in no payment record, only in §14.3's note.
- `payToAddress` MAY be absent. A participant with no address is reported under
  §8.5 and MUST NOT be dropped from a request.

### 15.3 `SecretStore`

**Operations.** `read`, `write`, `delete`.

Where this layer's secrets live: a platform keychain in a shipped build.

- A value written MUST be readable after the process that wrote it has ended. An
  in-memory store is a test fixture and MUST NOT be the one a build ships.
- Reading a key that was never written, or was deleted, MUST answer empty
  rather than raising.
- **Each key holds its own value, whole.** Two keys written hold two values, and
  a value reads back byte for byte at any length this layer writes. A store with
  one slot for every key would give anybody holding a bill's invite the
  account's signing seed.
- **Each wallet account's secrets are its own.** A device holding several
  accounts MUST keep their secrets apart: one store per account, or every name
  scoped to it (`AccountSecretStore`, which writes `<name>@<account>`). In a
  shared store, one account forgetting a bill deletes the key every other
  account opens it with.

### 15.4 `BillStorage`

**Operations.** `read`, `write`, `delete`, `keys`, `sweepUnfinishedWrites`.

Durable storage for this device's bills, **as raw entries**.

- Store entries, not folded bills. A device derives everything else from them
  (§10.2); a stored summary goes out of date silently.
- `read` MUST answer empty for a key never written and MUST raise for a value
  that is there and cannot be read. A caller that took an unreadable log for an
  empty one would overwrite it.
- `keys` MUST answer with every key currently stored under the given prefix,
  and MUST NOT include one whose write did not finish.
- `sweepUnfinishedWrites` MUST remove whatever an unfinished write left behind
  and MUST report how many it removed; a store that cannot leave anything behind
  reports zero. It is called once when the feature loads. It MUST NOT remove a
  write still in flight in the process that calls it.
- Entries are stored in clear: §11.3 seals what a relay carries, not what a
  device holds. A host SHOULD keep its bill storage out of the platform's cloud
  backup and device-to-device transfer, or encrypt it under a key that stays on
  the device. Otherwise whoever holds the backup reads every bill and who owes
  whom.

### 15.5 `SplitsRelay`

**Operations.** `push`, `fetch`, `fetchFrom`, `fetchPages`.

A store of opaque blobs grouped into per-bill channels, so that devices can sync
when they are not together.

- **Optional, and meant to stay so.** Without a relay, a bill works in full and
  is shared by §11.2 payload; only later catch-up is missing.
- A bill's channel is the SHA-256 of its bill id, hex encoded, never the id
  itself. Every participant can derive it; somebody who sees only relay traffic
  cannot get the id from it.
- A relay holds no key. Every blob is a §11.3 sealed entry, opaque to it; §11.3
  says what it still observes. It MUST NOT be given anything from which it can
  learn who owes whom.
- `push` MUST be idempotent: pushing a blob a channel already holds changes
  nothing.
- `fetch` MUST answer with every blob the channel currently holds, across every
  page it is read in (below). A relay MUST NOT be asked to keep any per-caller
  state; blobs the caller already has are harmless (§10.2).
- `fetchFrom(channel, n)` answers what `fetch` would, from its `n`th blob
  (0-based) on, and nothing when `n` is past the end. A relay with no index of
  its own reads the whole channel and drops the first `n`.
- `fetchPages(channel, n)` answers what `fetchFrom` would, one page after
  another in order, and fetches a page only once the one before it has been
  taken. A relay with no pages of its own answers one.
- A relay that cannot be reached, refuses, or answers with something that is
  not a channel MUST raise, and the raised error MUST say whether retrying
  later could plausibly succeed. It MUST NOT be swallowed.

**The exchange.** A relay is reached at an origin, and a channel at
`<origin>/c/<channel>`. `HttpSplitsRelay` in both host packages keeps the
client's rules below; in the binding, `relayPushBody`, `relayPageUrl`,
`relayFetchPage` and `relayWorkAsked` do.

- `GET` answers `{"blobs":[…]}`, every blob the channel holds.
- `POST` takes `{"blobs":[…],"work":"<nonce>"}` and answers `{"ok":true}` once
  every blob is held.
- Anything else is answered `{"error":"<words>"}`, and `{"error":…,"work":<base>}`
  when it lacks work (below).
- The HTTP status is 400 for a body that is not a push, 404 for a path that is
  not a channel, 413 for a body or a blob over its bound, 428 for too little
  work, and 507 for a full store. A client reads the body whatever the status,
  and treats any answer to a push but `{"ok":true}` as a refusal, transient.
- A blob is a §11.3 frame in base64url with no padding, one byte per character:
  at least 55 characters (the 41 bytes of the shortest frame: a version byte,
  the nonce and the tag) and at most 65,536. A relay refuses, with 400, a blob
  that is not base64url or is shorter.
- A relay takes a body of at most 32 MiB. A client splits a push into bodies of
  at most 16 MiB, the most some routes carry in one request.
- A client refuses a channel that is not 64 lower-case hex digits, and a blob a
  relay would refuse, before anything is sent and not as transient.

**A fetch is read in pages.** `GET <origin>/c/<channel>?from=<n>` answers one
page as `{"blobs":[…],"next":<m>}`: the channel's blobs in the order they first
arrived, starting at the `n`th (0-based).

- A page takes blobs in order while each one's characters plus 3 (its quotes and
  a comma) total at most 8,388,608 (8 MiB), and always takes at least one when
  any remain. Written without spaces, an answer is at most 8,388,648 bytes.
- `next` is the index after the page's last blob, and is absent from the last
  page. `from` past the end answers no blobs and no `next`.
- `n` is 1 to 20 decimal digits, and anything else is answered 400.
- A client reads from `from=0` until an answer has no `next`. It refuses,
  transiently, an answer whose `next` is not `n` plus the number of blobs it
  carries.
- A channel only grows, or is dropped whole, so an index names the same blob on
  every read.
- A `GET` without `from`, or to a relay that ignores the query, answers every
  blob as one page with no `next`. A client reads that as the whole channel.

**A host's sync reads what is new.** Given `SyncCursors`, a host package's sync
reads a channel again from the index of the last blob it read, and opens only
what follows that blob.

- When that blob comes first in the answer, the channel is the one read before.
  When the channel's first blob comes first, the relay ignored the query and the
  answer is the whole channel.
- The sync reads the whole channel after any other answer (the channel was
  dropped and begun again), after a changed bill key, for a bill of which
  nothing is held, and when a day has passed since the last whole read. The
  cursors live only in memory, so it does so after every start too.
- Blobs that opened are not pushed again.
- With or without cursors, the sync opens each page before it asks for the next
  (`fetchPages` / `fetch_pages`). It keeps only the blobs that open under the
  bill's key, each once, and a count of the rest, so other blobs take one page
  of memory at most.
- The relay clients beside the bindings do the same in `pull`, always from the
  first blob. A wallet that keeps an index of its own gets the pages from there
  with `fetchPages`.

**A push carries work, not a name.** Nothing a relay is sent says who sent it,
and a relay MUST NOT be asked to count anything by the sender's address. Work
makes it costly for one sender to fill a public relay.

- The nonce of a `POST` is a decimal string of 1 to 20 digits. The SHA-256 of
  the UTF-8 of `splitz-relay-work-v1|<channel>|<h>|<nonce>` must have at least
  `bits` leading zero bits. `<h>` is the lower-case hex SHA-256 of the
  concatenated 32-byte SHA-256 digests of the push's blobs, each over its UTF-8,
  in order (`relayWorkStamp` / `relay_work_stamp`, `relayWorkHolds` /
  `relay_work_holds`).
- `bits` is the relay's base, plus one for every doubling of the push's units,
  rounded up. The units are its blob characters ÷ 1024 rounded up, or its number
  of blobs where that is more (`relayWorkBits` / `relay_work_bits`). At an empty
  relay that is 16 for one blob of up to 1024 characters, 17 up to 2048
  characters or two blobs, and 18 up to 4096 characters or four blobs. A version
  2 frame is at least 1420 characters, so its characters alone set the price.
- A relay's base is 16 plus up to 8 as its store fills:
  `16 + ⌊8 × held ÷ capacity⌋`.
- A push with too little work, or none, is answered `{"error":…,"work":<base>}`
  with status 428. A client stamps it once more at that base, when it is above
  the one it used and at most 24, and sends it again. A second refusal stands.
- A stamp covers one list of blobs on one channel and is worth nothing
  elsewhere.
- A relay that also serves clients written before work was required MAY take
  their unstamped pushes, and only those, under a per-address bound of its own
  (`LEGACY_UNSTAMPED` in `tools/relay/cloudflare`, `--legacy-unstamped` in
  `tools/relay/server.py`). It counts nothing for a stamped push. A client of
  this version always stamps.
- Work does not stop a sender willing to pay, so a relay also bounds its store.
  Both relays in `tools/relay` hold 512 Mi characters, each blob counted as its
  characters and 320 more. One fills from empty in 16 pushes of the largest
  body, about 1.1 × 10^12 hashes, and then refuses every push with 507 until
  room is freed. At the base, a push costs a phone a fraction of a second.

**Relay traffic takes the wallet's route.** A host MUST send every relay request
over the network route its wallet uses for its own traffic: over Tor, or any
other anonymising transport, when the wallet's is on, and direct when it is off,
with nothing shown about it either way. Relay traffic MUST NOT leave the device
in the clear while the wallet's own traffic does not. A route that is starting
or has failed holds the request rather than sending it direct. `HttpSplitsRelay`
takes its two calls injected for this; a wallet on the binding makes them
itself.

**Sync on a fixed schedule**, so the relay cannot see which bill a person has
open, or when.

- A host SHOULD sync every bill it holds on one fixed interval,
  `relaySyncSeconds` / `RELAY_SYNC_SECONDS` (30), for as long as it runs and
  whatever is on screen: not faster for the open bill, not only while a bill is
  open, and not at once when a person writes.
- Each tick pulls every bill before it pushes any, so a slow push does not hold
  back what others wrote (`SplitsSync.pull` returns the blobs the channel held,
  which `push` then leaves out).
- A write is pushed at the next tick. A host SHOULD push once more when its
  wallet leaves the foreground, because the next tick may not come.

**Pull before a write that moves money.** A host MUST pull a bill's channel
before it withdraws a payment record and before it sends, and decide the write
on what that pull merged. Otherwise a payment already confirmed on the relay
could be withdrawn and asked for again. When the channel cannot be read, a
withdrawal is refused and a send goes ahead. This pull shows the relay which
bill is being paid, at the moment money moves.

### 15.6 `ZecPrices`

**Operations.** `minorUnitsPerZec`.

- The answer is what one ZEC costs in the **minor units** of the named currency,
  as an integer, never a decimal.
- A source that cannot price a currency MUST answer empty. A bill with no rate
  is an ordinary bill, with no §12 code. An implementation MUST NOT invent a
  figure.
- A rate fixed onto a bill prices every request on it, so a wallet SHOULD read
  each currency from two independent markets and use the figure only when they
  agree: both positive and differing by at most 200 basis points of the lower,
  compared in exact integers as `(high - low) * 10000 <= low * tolerance`.
  - When they agree, the figure used is the second market's, so every
    implementation asking the same markets in the same order gets the same rate.
  - When one fails or cannot price the currency, the other's figure is used.
  - When neither answers, the currency is unpriced.
  - When they disagree there is no price, and an implementation MUST NOT pick
    one of them.

  `AgreeingZecPrices` and `agreedPrice` / `agreed_price` are this rule.

### 15.7 `SwapProvider`

**Operations.** `tradableAssets`, `quote`, `statusOf`.

Settles a debt whose payout is owed in some asset other than ZEC.

- `tradableAssets` MUST be read before quoting, so that a payout in an asset the
  provider does not carry is refused before a person is asked to send anything.
- `quote` MUST be given a refund address, and it is the payer's own. Without
  one, a failed swap can lose the deposit.
- Where a quote states the least the recipient is guaranteed, a host SHOULD show
  it to the payer in whole tokens (`formatBaseUnits` / `format_base_units`)
  before the deposit is sent: the record claims the whole debt, and slippage can
  deliver less. The record's `note` carries it too.
- The asset a quote sells is native ZEC, as the provider's own token list names
  it: symbol `ZEC` on chain `zec` (`zecAssetIn` / `zec_asset_in`). Do not quote
  ZEC wrapped on another chain: the wallet cannot send that deposit.
- `statusOf` reports whether the swap is in flight, delivered, or will not
  complete. A transaction hash it reports is on the **destination** chain, and
  MUST NOT be recorded as the §10.5 payment for a debt settled on this one.
- A provider a build has not configured lists no assets, and MUST raise and say
  why on `quote` and `statusOf`.
- A deposit cannot be taken back. It MUST NOT be sent until the quote is checked
  again against the bill as the device holds it at that moment. It is refused
  when:
  - the quote has expired;
  - its deposit needs a memo, which a payment request cannot carry;
  - the payout it was asked for is no longer declared;
  - a payment the payer already sent covers the debt and is unconfirmed
    (§14.4);
  - the bill no longer owes exactly the quoted amount to that payee;
  - the payee's payout no longer names the address the quote delivers to, or the
    asset and chain it buys;
  - the bill's rate (§7.1) no longer converts the debt to the quote's ZEC.
- The deposit is sized at the bill's rate, rounded up (§7.1; `fiat_to_zatoshi`
  in the binding), and sent as one payment request to the quote's deposit
  address for the quote's zatoshi. The note §14.3 asks for is written first and
  carries the swap, so its record can be written after a restart from the note
  alone (`swapDeposit` / `swap_deposit`).
- Its record is a `swap` payment whose id is `<payer>:<reference>` and whose
  `reference` is the provider's reference. It states the zatoshi sent, the
  bill's rate as `paidAtRate`, and a `note` naming the asset and chain and, when
  the quote stated a floor, the least the recipient is guaranteed
  (`swapRecordNote` / `swap_record_note`; the binding writes the whole entry
  with `swap_payment_entry`).
- When `statusOf` reports a swap will not complete, the payer's device MUST
  withdraw (§10.8) each unconfirmed `swap` payment record it wrote carrying that
  swap's `reference`. While such a record stands, the debt reads as paid and
  waiting (§14.4) and cannot be paid again. A record the payee has confirmed is
  left as it is.
