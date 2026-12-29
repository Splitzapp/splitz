# Add Splitz bills to a wallet

With Splitz, friends split a bill and settle it in Zcash. This page is for a
wallet developer who wants to show these bills and pay them.

- **The library** keeps the bill, finds the fewest payments that settle it, and
  writes one payment request for everything a payer owes.
- **Your wallet** keeps the keys, stores the data, builds and sends the
  transaction, and draws the screens.

"§" on this page is a section of `SPEC.md`, which holds the full rules.

| Word | Meaning |
|---|---|
| entry | one line of a bill's log: a join, an expense, a rate, a payment |
| fold | work out the bill from its entries |
| obligation | what one payer owes now, and the request that pays it |
| relay | a server that passes encrypted entries between phones |

## Install

| Your wallet is in | Use |
|---|---|
| Dart | `splitz_core` and `splitz_host` |
| Rust | the crates `splitz-core` and `splitz-host` |
| Kotlin, Swift or JavaScript | the binding, `splitz-ffi`: see [Kotlin, Dart and JavaScript](#kotlin-dart-and-javascript) |

- `package:splitz_core/splitz_core.dart` (Rust: `splitz_core::`) is the protocol.
- `package:splitz_core/host.dart` (Rust: `splitz_core::host::`) writes entries,
  folds the log and prepares payments.
- `package:splitz_host/splitz_host.dart` (Rust: `splitz_host::`) adds keys,
  encryption, storage, sync, prices, swaps and checks for your screens. Do not
  ship `package:splitz_host/dev.dart`: it is only for development.

No package is on a registry. Add them by git, pinned to a commit:

```yaml
dependencies:
  splitz_core:
    git:
      url: https://github.com/Splitzapp/splitz.git
      path: protocol/dart
      ref: <commit>
```

```toml
[dependencies]
splitz_core = { package = "splitz-core", git = "https://github.com/Splitzapp/splitz", rev = "<commit>" }
```

This page writes names the Dart way: `settleRefusal`. Rust writes
`settle_refusal`. The binding uses `camelCase` in Kotlin, Swift and Dart, and
`snake_case` in JavaScript, also for record fields.

## What your wallet supplies

| | `BillHost` (Dart, Rust) | `HostFacts` (binding) | Rule |
|---|---|---|---|
| Your participant id | `me` | `me` | Every entry this device writes carries this id. Derive it from the signing key: step 1. |
| The time | `now` | `now` | A §9.3 instant. Read the clock when you write an entry, never while folding. |
| Randomness | `randomBytes` | `nonce`, 16 bytes | Must be unpredictable. If it can be guessed, two bills can become one. |
| Signing | `sign`, `verify` | the `seed` argument | Ed25519 over the bytes of `signingMessage(entry, billId)` (§10.6). Verify on the bill you are folding, never on one named in the entry. Without a verifier, the fold confirms nobody's identity. |
| Payable addresses | `readsAddress` | `paysEveryAddress` | Default: only a Unified Address with an Orchard receiver is paid, and others are reported `bad_address`. Change it only if your wallet also pays transparent and Sapling addresses. |
| Sending | `broadcast` | you send the request yourself | Report one of three outcomes: step 8. |

Your wallet also builds the transaction and stores the data and keys (§13).
`splitz_host` reaches your wallet through the seven interfaces of §15. The binding
never calls your code.

## Steps

**1. Make the signing identity.** With a BIP39 phrase, use
`identitySecretFromMnemonic` (binding: `identitySeedFromMnemonic`): the same
phrase then gives the same person in every wallet (§15.1). Without one, make a
random seed once and keep it in the keychain. Write every entry under
`participantId(key)` (binding: `participantIdForKey`). A join that states a key
under another id is set aside with `participant_id_not_derived`. Only the
creator's id may differ, because the invite names their key (§10.7).

**2. Open or join the bill.** The creator makes the bill's key, then calls
`createBill` with it, and shares an invite. Each person joins from their own
device with `joinBill`. Anybody with the invite can write a join under your id
with their own address, so write your own signed join until `joinedAsMe` is true
(binding: until `joinNeeded` answers none).

**3. Add expenses and one rate**, with `addExpense` and `setRate`. If each phone
used its own live rate, the amounts would differ and the bill would never close.

**4. Merge and fold.** Merge the entries from other phones in any order, then
fold with your verifier. Show `setAside`: the entries the fold refused, each with
a §12 code.

**5. Wait for the close** (§14.9). Nobody pays before the creator closes the
bill. Ask `settleRefusal` before every request, swap and cash record: it answers
`bill_not_closed`. While the bill is closed, change no expense: `expenseRefusal`
answers `bill_closed`. An expense from a phone that had not seen the close
reopens the bill: show who wrote it.

**6. Ask what this payer owes** with `obligationFor` (binding: `obligationOf`).
It leaves out debts paid but not yet confirmed (§14.4). It answers nothing when
the bill has no rate, which is not an error.

**7. Show the review.** Show everything §14.2 lists. Test the screen with
`checkPayerReview`.

**8. Send**, in this order:

1. Pull the bill from the relay, if you use one.
2. Work the request out again and send nothing if it changed: `requestStands`
   compares the two. On the binding, call `obligationVia` again with the payer's
   payout choices (empty when there are none) and compare `uri`.
3. Store the pending-send note. `settle` does not store one.
4. Read the request with your wallet's own ZIP 321 reader and give the result to
   `checkProposal`. Sign only when `missing` and `unexpected` are both empty
   (§14.6).
5. Broadcast one transaction for all payees.
6. Act on the outcome (§14.3):

| Outcome | Payment records | Note |
|---|---|---|
| Reached the network | one per payee, each with its own id (§10.5) | remove it once the records are on the bill |
| Refused, nothing spent | none | remove it |
| Built, but not known to be sent | none | keep it, and block every other send from this bill |

**9. The payee confirms** with `confirmPayment`. Only then is the debt settled.

## What you must not get wrong

**Money**

- **A payment record is only a claim** until the payee confirms it (§10.5). Show
  the payer that it is waiting. Do not ask them to pay again.
- **An unresolved send may still arrive**, so sending again can pay twice. Keep
  the note across a restart. A note you cannot read also blocks.
- **Report every payee the request leaves out**, with the reason. Otherwise the
  payer believes everything is paid. Payees who want a swap or cash are left out
  too, and so is a debt too large for one request (`unpriceable`).
- **Check every address.** Your wallet MUST check that the address is on its own
  network: `parseAddress` tells you. A wallet that sends only shielded payments
  MUST refuse an address that is not `payable` (§14.6).
- **Show a changed address.** Your wallet MUST do this before the payer pays to
  it: an entry can redirect a payout.
- **Show the part no debt explains**, `Settlement.unexplained`: somebody may have
  written a false refund. On the binding it is `amount` less the sum of `covers`,
  never below 0. Call it a refund only when `refundsBehind` answers one, and name
  who wrote it.
- **Explain a rerouted payment.** A payer may be asked to pay somebody they
  never owed. Name each other person whose debt it covers, and the amount:

```
Cai pays $162.50 in ONE transaction:
    $70.04     to Ana
    $92.46     to Dee   <- rerouted: covers Ana $92.46
```

- **Never compute an amount from `fiat`.** It only says what a payment was priced
  as. It is a proposed ZIP 321 parameter, off by default (§8.4).
- **Do not withdraw a payment that may be real:** your own while its transaction
  is mined or still sending, one your wallet received, or a confirmed one (§14.4,
  §14.7). The library accepts withdrawing a confirmed one, so your wallet has to
  refuse it.
- **The fee you showed is a maximum.** If the real fee is higher, discard the
  transaction (§14.2).

**Privacy**

- Never look up a transaction id on a server. Read what arrived from your
  wallet's own data (§14.7).
- Say that a payment to a transparent address is public (§14.2).
- Send relay traffic over the route your wallet uses, Tor included (§15.5).

**Everything else**

- **Amounts are whole smallest units.** `1234` is €12.34, ¥1234 or 1.234 KWD.
  Use `currencyExponent` for the decimals, and refuse a code it does not know,
  such as `XAU`.
- **Do not compare `setAside` or `refused` lists between phones.** Bills and
  balances agree; these lists may not (§10.3).
- **Do not write recovery code for a bill that will not open.** A bad entry is
  set aside and the rest of the bill opens.
- **An expired invite still parses.** Compare it with your clock using
  `isInviteExpired` (binding: `inviteExpiry`) and decide what to do.
- **Show a refusal in words.** `describeCode` gives a sentence for each §12 code.
  If it gives none, show the code.
- **Raising `exactLimit` is slow.** Up to this many people, the plan has the
  fewest possible payments. The default is 14 and the maximum 20
  (`exact_limit_too_large`). Above the limit the plan is still right, may use
  more payments, and says `isOptimal: false`. The call blocks: run it off the UI
  thread. Median times in Dart on one desktop CPU (a Rust debug build is several
  times slower than a release build):

| people | 14 | 16 | 18 | 20 |
|---|---|---|---|---|
| median | 5.2 ms | 47 ms | 445 ms | 4.3 s |

## Functions by task

Rust and JavaScript write these names in snake case. An empty cell means there is no
single function for it.

### Write entries

| Task | Dart, Rust | Binding |
|---|---|---|
| Make a bill key from 32 secure random bytes; check one | | `newBillKey`, `billKeyProblem` |
| Identity | `participantId`, `identitySecretFromMnemonic` | `identitySeedFromMnemonic`, `identitySeedFromSecret`, `identityKeyFromSeed`, `participantIdForKey` |
| Open, join | `createBill`, `joinBill`, `joinedAsMe` | `createBillEntry`, `joinBillEntry`, `joinNeeded` |
| Expense | `addExpense`, `amendExpense` | `addExpenseEntry`, `amendExpenseEntry` |
| Rate | `setRate` | `setRateEntry` |
| Replace an entry this device wrote, whole and of the same kind (§10.4) | `amendEntry` | `amendEntryFor` |
| Withdraw an entry (§10.8) | `voidEntry` | `voidEntryFor`; ask `entryRefusal` first |
| Close and reopen, creator only (§10.9) | `closeFor`, `reopenFor` | `closeEntryFor`, `reopenEntryFor` |
| May I pay; may I change an expense | `settleRefusal`, `expenseRefusal` | `settleRefusalOf`, `expenseRefusalOf` |
| Who may correct an expense; which entry to withdraw to remove it (§10.8) | `expenseCorrectors`, `expenseWithdrawalTarget` | the same |

Withdraw an expense only through `expenseWithdrawalTarget`: withdrawing a
restated expense itself would put a removed person back.

### Read and share a bill

| Task | Dart, Rust | Binding |
|---|---|---|
| Merge, fold | `BillLog`, `mergeLogs`, `foldLog` | `mergeEntries`, `foldEntries` |
| History, newest first | `activityOf` | `historyOf` |
| Totals per person and currency over all bills | `totalsAcross` | `totalsOf` |
| Invite (§11.1) | `inviteFor`, `renderInviteLink` | `inviteForBill`, `renderInviteLink`, `inviteExpiry` |
| Read a scan, link or pasted text | `readScan`, `acceptScan` | `readScanned` |
| Whole bill as one QR code, or none if too big (§11.2) | `shareableBill` | `shareableBillPayload` |
| Only what a peer lacks, as one QR code; if too big, use a relay (§14.5) | `deltaFor` | `deltaForPeer`, `copyKey` |
| Names on screen (§9.1) | `displayNameOf`, `nameSkeleton`, `displayText` | `displayNames`, `nameSkeleton`, `displayText` |

Totals never add two currencies together, and name any bill they cannot count.
An invite link keeps the invite after the `#`, which a browser never sends to the
link's host.

### Pay

| Task | Dart, Rust | Binding |
|---|---|---|
| What I owe | `obligationFor` | `obligationOf` |
| The same, with another payout the payer chose (§14.8) | `obligationVia` | `obligationVia`, `declaredPayoutIndex` |
| The next payout your wallet can pay | `payoutFallback`, `rankedPayouts` | the same |
| Render a request yourself | `renderObligation` | |
| Read an address | `parseAddress`, `isTransparentAddress` | `parseAddress` |
| Compare the wallet's reading with the request | `checkProposal`, `proposalProblem` | the same |
| Read, build and broadcast in the safe order | `sendPaymentRequest`, `sendReviewedPaymentRequest` | `feeRaisedProblem` |
| Pending-send note | `PendingSends`: `begin`, `end`, `recordsFor`, `resolve` | `pendingSendBlocks`, `pendingSendNote`, `pendingSendAfter`, `pendingSendRecords` |
| May a person clear the note (§14.3) | `unsentClaimRefusal`, `namedSendRefusal` | `pendingSendUnsentRefusal`, `pendingSendNamedRefusal` |
| Record a payment | `settle`, `recordSend`, `recordPayment` | `paymentEntriesForSend`, `recordPaymentEntry` |
| May I withdraw my payment record (§14.4) | `ownPaymentWithdrawalRefusal` | the same |

- `obligationVia` takes a map from participant id to the index of the payout the
  payer chose. It changes this payment only. Do not offer the choice while a send
  is unresolved.
- `renderObligation` refuses a list that is not one payer's
  (`obligation_mixed_payers`). Without `readsAddress`
  (`render_obligation_reading` in Rust) it also carries transparent and Sapling
  addresses. Without `skipUnpayable`, one payee it cannot pay refuses the whole
  request.
- `sendPaymentRequest` reports a refusal before a transaction exists as `failed`.
  `sendReviewedPaymentRequest` also refuses a fee above the one shown.
- On the binding, check `pendingSendBlocks` and store the `pendingSendNote` string
  in one step, before you call the wallet. Afterwards store what
  `pendingSendAfter` gives, or delete the note when it gives none. When a person
  says the send arrived, merge what `pendingSendRecords` gives, then delete the
  note.
- The library refuses to write a payment of nothing (`payment_not_positive`), a
  swap without a reference (`swap_missing_reference`) and a payout with nowhere to
  pay (`payout_incomplete`).

### Confirm

| Task | Dart, Rust | Binding |
|---|---|---|
| Payments this device may confirm | `awaitingConfirmationFor`, `confirmerFor` | `awaitingMyConfirmation` |
| Confirm | `confirmPayment` | `confirmPaymentEntry`, `confirmPaymentForEntry` |
| What to tell the payee first | `concernsBeforeConfirming` | the same |
| Find payments your wallet received (§14.7) | `receivedTransactions`, `memoTxids`, `arrivalsFor` | `receivedTransactions`, `memoTxids`, `arrivalsOf` |
| Turn a transaction id into the order a send reports | `txidInSendOrder` | the same |
| May I withdraw a record of a payment to me | `Arrivals.covering` | `arrivedWithdrawalRefusal` |

Give `receivedTransactions` your wallet's history: each transaction's id, mined
height, balance change and whether it expired. Add its text memos if your wallet
can read them. Pass all bills to `arrivalsFor` at once, so one transaction counts
once. Offer only `arrived` records, and confirm only after the payee agrees. Tell
the payee about the others:

| Answer | Meaning |
|---|---|
| `short` | Less ZEC arrived than the record says. |
| `unstated` | The record states no ZEC, so it cannot be checked. |
| `underpriced` | At the bill's rate the ZEC is worth under 95% of the debt, or the bill has no rate. |
| `unbound` | The memos do not name this bill. Without memos this is not checked. |
| `disputed` | Records from more than one payer name this transaction. The payee decides which one it pays. |

### Remove or merge people

| Task | Dart, Rust | Binding |
|---|---|---|
| Add a name for somebody not here (§14.11) | `joinBill` with `HostAs` | `addPersonEntry` |
| Plan taking somebody off (§10.8) | `planRemoval`, `mayWithdrawJoins` | `planRemoval` |
| Plan merging an added name into the person who joined | `planMerge` | `planMerge` |
| What each person's share changes by | `RemovalPlan.shareChanges` | `removalShareChanges` |
| Is the plan still the one agreed to | `RemovalPlan.sameAs` | `sameRemovalPlan` |
| Write the plan | `removalEntries` | `removalEntries` |
| Change one split | `splitWithout`, `splitMerged` | the same |

- Show the share changes. Plan again just before writing, and write nothing if the
  plan changed. Write all its entries **in one merge**.
- Write only a `complete` plan: nothing else names the person, and this device may
  withdraw their joins. Only the creator, or the person themselves, may do that.
  Only the creator's merge is complete.
- Removal does not change the bill's key. The removed person can still read the
  bill and could join again.
- A name that has a key cannot be merged. An expense whose split lists both names
  has to be edited by a person first (§14.11).
- The creator confirms payments to a name they added, because that name has no key.

### Prices

| Task | Dart, Rust | Binding |
|---|---|---|
| Coinbase: most currencies | `CoinbaseZecPrices` | `coinbasePriceRequest`, `zecPriceFromCoinbase` |
| Binance: USD only, taking USDC as USD | `BinanceZecPrices` | `binancePriceRequest`, `zecPriceFromBinance` |
| CoinGecko, or your own proxy of it | `CoinGeckoZecPrices` | `zecPriceRequest`, `zecPriceFromResponse` |
| Two sources that must agree | `AgreeingZecPrices` | `agreedPrice` |
| The first source that answers | `FirstZecPrices` | |
| How far the bill's rate is from a live one, in percent | `ratePercentOff` | `ratePercentOff` |

Ask both for USD: pass Coinbase's price first, Binance's second, and 200 (basis
points, 2%) to `agreedPrice`. Pass none for a failed read. When both agree, it
answers the second (§15.6). For other currencies ask Coinbase alone. With the
binding, your wallet makes the HTTP calls.

### Swaps

A swap pays somebody who wants another asset than ZEC (§15.7).

| Task | Dart, Rust | Binding |
|---|---|---|
| Read the provider's HTTP answer | `swapAnswer` | the same |
| Assets, quote, status | `SwapProvider` | `swapAssetsFromTokens`, `zecAssetIn`, `swapQuoteRequest`, `swapQuoteFromResponse`, `swapStatusFromResponse` |
| Size the deposit at the bill's rate | `fiatToZatoshi` | the same |
| Check the quote just before sending | `swapSendRefusal` | the same |
| Request and note for the deposit | `swapDeposit` | the same |
| ZEC payees and the swap in one transaction (§14.10) | `combinedSend` | the same |
| Record the swap | `swapRecordNote` | `swapPaymentEntry` |
| Records to withdraw after a failed swap | `failedSwapWithdrawals` | the same |

- Call `swapAnswer(status, body)` before you read a body. It refuses a 4xx or 5xx,
  so an error is never read as a price. Only a 5xx is worth a retry.
- A provider's status never confirms a payment.
- For a combined send, show every output, and for the deposit the asset, the chain
  and the least the payee gets. Record the ZEC payees under the transaction id and
  the swap under its own reference. A quote that has expired or needs a memo is
  refused. A second swap goes in its own send.

### Amounts as text

| Task | Dart, Rust | Binding |
|---|---|---|
| Read a typed amount; a refund keeps its minus sign | `parseAmountIn`, `parseSignedAmountIn`, `parseMinorUnits` | the same |
| Write ZEC, the rate, a token amount | `renderAmount`, `rateFigure`, `formatBaseUnits` | the same |
| Shorten an address or reference | `shortForm` | the same |

### Check your screens and your code

Run these in your tests. Only an empty answer passes.

| Check | What it reads |
|---|---|
| `checkPayerReview` | the obligation, the bill, and the text on your review screen |
| `checkPayeeReview` | a payment record, and the text on the payee's confirm screen |
| `checkSecretStore`, `checkBillStorage`, `checkSplitsRelay`, `checkZecPrices` (Dart, Rust) | your keychain, storage, relay and price source, against §15 |

- Pass the screen's text as a list of strings. Letter case must match. Write
  amounts with `renderAmount`, rates with `rateFigure`, and an address whole or as
  its first 20 characters or more.
- Pass your own words for each §8.5 reason and for `replaced_address`. Also pass
  `lowerWords` (paid by a lower preference), `unexplainedWords` (more than the
  debts explain) and `publicWords` (public on chain). For `checkPayeeReview`, pass
  `absentWords` (a figure the record lacks).
- Pass the same `via` you gave `obligationVia`, and a swap's deposit address in
  `deposits`.
- On the binding, `checkPayerReview` also takes `facts`, `billId` and `entries`. It
  refuses an obligation that `obligationOf` or `obligationVia` did not write.

## A relay client

A relay lets phones catch up when people are apart. A bill works without one
(§15.5). Dart and Rust have `HttpSplitsRelay` and `SplitsSync`. The Android,
Swift and npm packages have `SplitzRelay`:

| language | construct | push | pull |
|---|---|---|---|
| Kotlin | `SplitzRelay(origin, timeoutMillis = 30_000)` | `push(channel, blobs)`, blocking | `pull(billId, billKey): OpenedBlobs`, blocking |
| Swift | `try SplitzRelay(origin:session: = .shared)` | `try await push(channel:blobs:)` | `try await pull(billId:billKey:) -> OpenedBlobs` |
| JavaScript | `new SplitzRelay(origin, { fetch })` | `await push(channel, blobs)` | `await pull(billId, billKey)` |

- The channel is `channelForBill(billId)`. The blobs come from `blobsToPush`.
- Give the entries `pull` returns to `mergeEntries`. `tooNew` counts entries from a
  newer app: ask the person to update. `foreignKey` means the key is not this
  bill's.
- The Kotlin client blocks: call it off the main thread. The JavaScript client uses
  the global `fetch` (Node 18 or later) unless you pass one.

**When to sync** (§15.5). A relay must not learn which bill is open or when
somebody is typing.

- Sync every bill every `relaySyncSeconds()` (30) seconds while your wallet runs,
  whatever is on screen. Pull every bill before you push any.
- Push a new entry at the next tick, not at once. Push once more when your wallet
  leaves the foreground.
- Pull the bill before you send or withdraw a payment record. If the channel cannot
  be read, refuse the withdrawal; a send may go ahead.

**Errors.** Each failure is a host error: `SplitzException.Host` in Kotlin,
`SplitzError.Host` in Swift, `SplitzErrorHost` in JavaScript. Its `transient` says
whether a retry can work:

| `transient` | Cause |
|---|---|
| yes | The relay was not reached, did not answer `{"ok":true}` to a push (any HTTP status), or answered a page that is not JSON or has no `blobs` list. |
| no | The origin has a query or a fragment, the channel or a blob is badly formed, a blob is over 65536 characters, or JavaScript has no `fetch`. |

**Your own client**, for example over Tor. The binding makes each URL and body
and reads each answer (§15.5 has the wire format):

| Function | Use |
|---|---|
| `relayChannelUrl(origin, channel)` | the URL to push to |
| `relayPushBatches(blobs)` | split a push into requests of at most 16 MiB |
| `relayPushBody(channel, blobs, base)` | the body with its proof of work, about 2^16 hashes at base 16: run it off the UI thread |
| `relayPushAnswer(body)` | read the answer to a push |
| `relayWorkAsked(body, 16)` | a relay may ask for more work, up to 24: stamp again with that base and send once more |
| `relayPageUrl(origin, channel, from)` | the URL of one page: start at 0 |
| `relayFetchPage(body, from)` | read a page: ask again from its `next` until there is none |
| `relayMaxPages()` | give up after this many pages |
| `openBlobs(blobs, billId, billKey)` | open one page before you ask for the next, and keep only the entries |

To keep your own read position with `SplitzRelay`, call `fetchPages(channel,
from, take)` (JavaScript: `fetchPages(channel, take, from)`). It gives `take` one
page at a time and stops when `take` answers false.

## Build the binding

Run in `rust/`. The library ends in `.dylib` on macOS and `.so` on Linux:

```
cargo build -p splitz-ffi --release
cargo run --bin uniffi-bindgen -p splitz-ffi -- generate --no-format \
    --library target/release/libsplitz_ffi.dylib --language kotlin --out-dir .
```

This writes `uniffi/splitz_ffi/splitz_ffi.kt`. The generator also writes
`swift`, `python` and `ruby`. Dart and JavaScript need third-party generators.

- Generators must support `uniffi` 0.31: the crate pins `=0.31.0`.
- For Dart, build the crate with uniffi's `scaffolding-ffi-buffer-fns` feature
  and pass `--crate <name>` to `uniffi-bindgen-dart`. Without them the generated
  code looks for symbols the library does not have.

These scripts build a package for your project. None of them publishes it:

| Script | Writes | Use |
|---|---|---|
| `tools/package/android.sh` | `dist/android/splitz`, a Gradle module | `gradle assembleRelease` makes an AAR for `arm64-v8a`, `armeabi-v7a`, `x86_64` and `x86` |
| `tools/package/ios.sh` | `dist/ios/SplitzFFI`, a Swift package for devices, simulators and macOS | add it with `.package(path:)`, then `import SplitzFFI` |
| `tools/package/npm.sh` | `dist/npm`, packed as a tarball | `import * as splitz from "splitz-ffi"` |

- **Android:** minimum API 21, and your app must compile against SDK 36 or
  later. If you copy the bare `.aar`, also add
  `net.java.dev.jna:jna:5.17.0@aar`.
- **npm:** one run builds only for the machine it runs on. For more platforms,
  build on each and merge the `prebuilds/` directories yourself.

## Dart

A program that pays two people in one request and writes one record for each. It
spells the loop out to show the parts: your wallet uses `obligationFor` instead.

```dart file=dart/example/integrating.dart
import 'package:splitz_core/splitz_core.dart';

// A bill: Ben and Cai each paid 30.00 split with Ana, so Ana owes each of
// them 15.00, and it carries the rate §7 snapshotted onto it. A wallet has
// this from a fold.
final bill = decodeBill({
  'v': 1,
  'id': 'b1',
  'currency': 'EUR',
  'participants': [
    {
      'id': 'ana',
      'name': 'Ana',
      'payTo':
          'u1dkexuffyluxzxpxmf57xnr7m29hnregt05cgv7kcfds48qdl7pwz8q6qppqtparrmdykzh88a2x34qmmf0z4znz858pzlsy60utnnevj'
    },
    {
      'id': 'ben',
      'name': 'Ben',
      'payTo':
          'u13j3q8q8f9hx2nx0w9l52dqksy4png7fgm0lqjh8ahn9enyvz5z9xnwzdcdjmpf756s2y88rnyr9px4f4k9w03sl6fr4vwsqcvg8ggfjx'
    },
    {
      'id': 'cai',
      'name': 'Cai',
      'payTo':
          'u1ddnjsdcpm36r6aq79n3s68shjweksnmwtdltrh046s8m6xcws9ygyawalxx8n6hg6vegk0wh8zjnafxgh6msppjsljvyt0ynece3lvm0'
    },
  ],
  'expenses': [
    {
      'id': 'x1',
      'paidBy': 'ben',
      'amount': 3000,
      'at': '2026-10-28T19:30:00.000Z',
      'split': {
        'type': 'equal',
        'among': ['ana', 'ben'],
      },
    },
    {
      'id': 'x2',
      'paidBy': 'cai',
      'amount': 3000,
      'at': '2026-10-28T19:31:00.000Z',
      'split': {
        'type': 'equal',
        'among': ['ana', 'cai'],
      },
    },
  ],
  'rate': {
    'currency': 'EUR',
    'minorUnitsPerZec': 300000,
    'at': '2026-10-28T19:32:00.000Z',
  },
});

const me = 'ana';

void main() {
  final plan = settleBill(bill); // fewest payments
  // A bill with no `setRate` entry is an ordinary bill, so this is a branch
  // and not a `!`. There is no refusal code for "unpriced": it is not an
  // error, and there is nothing for a `SplitError` handler to catch.
  final rate = bill.rate;
  if (rate == null) return;

  final payments = <Zip321Payment>[];
  final paidTo = <Settlement>[];
  for (final settlement in plan.settlements) {
    if (settlement.from != me) continue;

    final address = bill.participant(settlement.to)?.payableAddress;
    if (address == null || !isPayableAddress(address)) {
      // No address, or not a Unified Address with an Orchard receiver (§14.6).
      // Reported, never dropped: a dropped output settles less than the plan
      // says it does, and the payer cannot tell.
      print('cannot pay ${settlement.to} here');
      continue;
    }

    payments.add(
      Zip321Payment(
        address: address,
        zatoshi: fiatToZatoshi(settlement.amount, rate),
        fiat: FiatPrice(bill.currency, settlement.amount),
        label: bill.participant(settlement.to)?.name,
        memo: billMemo(bill.id), // ties the payment to the bill (§8.5)
      ),
    );
    paidTo.add(settlement);
  }

  final uri = renderUri(payments); // one transaction
  print('request: $uri');
  const txid = 'tx-from-the-wallet'; // what the wallet's broadcast returned

  // A bill closes because a payment is confirmed, not because one was sent.
  // One transaction paying two people is two records, and §10.5 requires each
  // to carry its own id: under one id the second is set aside and its payee
  // asked to be paid again. Each id is `<payer>:<txid>:<payee>`: §10.3 step 5
  // sets aside every payment whose id does not begin with its author's id and
  // `:`, so only the payer can write a record under it.
  // `paymentIdForSend` in `package:splitz_core/host.dart` writes the same
  // id. The transaction goes in `reference`, and each
  // record states what it sent in ZEC and the rate it was priced at, so the
  // payee confirms against a figure they can compare with what arrived.
  //
  // The protocol import exports no entry builder: at this level the wallet
  // assembles the map and derives its §9.5 id with `deriveEntryId`.
  // `package:splitz_core/host.dart` has `recordSend`, which does exactly this.
  // `canonicalInstant` takes a string, not a clock value: this library
  // exports nothing that reads a clock, because a clock is the host's (§13).
  final at = canonicalInstant('2026-10-28T19:40:00.000Z');
  final records = <Map<String, dynamic>>[];
  for (var i = 0; i < paidTo.length; i++) {
    final settlement = paidTo[i];
    final entry = <String, dynamic>{
      'v': 1,
      'author': me,
      'kind': 'recordPayment',
      'at': at,
      'payment': {
        'id': '$me:$txid:${settlement.to}',
        'from': me,
        'to': settlement.to,
        'amount': settlement.amount,
        'method': 'shieldedZec',
        'at': at,
        'reference': txid,
        'zatoshi': payments[i].zatoshi,
        'paidAtRate': rateToJson(rate),
      },
    };
    entry['id'] = deriveEntryId(entry); // §9.5: the id IS the digest
    records.add(checkEntry(entry));
  }

  final ids = {for (final r in records) (r['payment'] as Map)['id']};
  print('records: ${records.length}, ids: ${ids.join(', ')}');
  if (records.length != 2 ||
      ids.length != 2 ||
      !ids.every((id) => ownsId(me, id as String))) {
    throw StateError(
        'one record per payee, each its own id, each the payer\'s');
  }
}
```

## Rust

One payee, up to the payment request.

```rust file=rust/splitz-core/examples/integrating.rs
use splitz_core::{
    bill_memo, decode_bill, fiat_to_zatoshi, is_payable_address, render_uri, settle_bill,
};
use splitz_core::{FiatPrice, RateRounding, Zip321Payment, DEFAULT_EXACT_LIMIT};

fn main() -> splitz_core::Result<()> {
    // Ben paid 30.00 split with Ana, so Ana owes him 15.00; the bill carries
    // the rate §7 snapshotted onto it. A wallet has this from a fold.
    let bill = decode_bill(&serde_json::json!({
        "v": 1, "id": "b1", "currency": "EUR",
        "participants": [
            {"id": "ana", "name": "Ana", "payTo": "u1dkexuffyluxzxpxmf57xnr7m29hnregt05cgv7kcfds48qdl7pwz8q6qppqtparrmdykzh88a2x34qmmf0z4znz858pzlsy60utnnevj"},
            {"id": "ben", "name": "Ben", "payTo": "u13j3q8q8f9hx2nx0w9l52dqksy4png7fgm0lqjh8ahn9enyvz5z9xnwzdcdjmpf756s2y88rnyr9px4f4k9w03sl6fr4vwsqcvg8ggfjx"}
        ],
        "expenses": [{
            "id": "x1", "paidBy": "ben", "amount": 3000,
            "at": "2026-10-28T19:30:00.000Z",
            "split": {"type": "equal", "among": ["ana", "ben"]}
        }],
        "rate": {"currency": "EUR", "minorUnitsPerZec": 300000,
                 "at": "2026-10-28T19:32:00.000Z"}
    }))?;

    let plan = settle_bill(&bill, DEFAULT_EXACT_LIMIT)?;
    // A bill with no `setRate` entry is an ordinary bill; this is a branch,
    // not an `expect`.
    let Some(rate) = bill.rate.as_ref() else {
        return Ok(());
    };
    let mut payments = Vec::new();
    for settlement in plan.settlements.iter().filter(|s| s.from == "ana") {
        let who = bill
            .participant(&settlement.to)
            .expect("the plan names participants");
        // No address, or not a Unified Address with an Orchard receiver
        // (§14.6). Reported, never dropped: a dropped output settles less
        // than the plan says it does, and the payer cannot tell.
        let Some(address) = who.payable_address().filter(|a| is_payable_address(a)) else {
            println!("cannot pay {} here", settlement.to);
            continue;
        };
        payments.push(Zip321Payment {
            address: address.to_owned(),
            zatoshi: fiat_to_zatoshi(
                settlement.amount,
                rate,
                Some(&bill.currency),
                RateRounding::Up,
            )?,
            fiat: Some(FiatPrice {
                currency: bill.currency.clone(),
                minor_units: settlement.amount,
            }),
            label: Some(who.name.clone()),
            memo: Some(bill_memo(&bill.id)), // ties the payment to the bill (§8.5)
            ..Default::default()
        });
    }
    let uri = render_uri(&payments, true)?; // one transaction
    println!("request: {uri}");
    assert!(uri.starts_with("zcash:u13j3q8q"), "{uri}");
    Ok(())
}
```

## The wallet seam

The `host` layer, which most wallets start from. In Dart, `broadcast` and `sign`
return futures; in Rust they block.

```dart file=dart/example/seam.dart
import 'dart:typed_data';

import 'package:splitz_core/host.dart';
import 'package:splitz_core/splitz_core.dart' as splitz;

class MyWallet extends BillHost {
  @override
  String get me => 'ana';
  @override
  Clock get now => DateTime.now;
  @override
  Randomness get randomBytes => secureRandom;
  @override
  Broadcast get broadcast => (uri) async => Sent.sent(await send(uri));
  // `sign` and `verify` default to null. Without them §10.7 binds no key and
  // a folded bill reports no identity binding rather than claiming one.
  // `readsAddress` defaults to `isPayableAddress`: only a Unified Address
  // with an Orchard receiver is paid (§14.6).

  /// The address this wallet is paid at, which its join states.
  String get myAddress =>
      'u1dkexuffyluxzxpxmf57xnr7m29hnregt05cgv7kcfds48qdl7pwz8q6qppqtparrmdykzh88a2x34qmmf0z4znz858pzlsy60utnnevj';

  /// Stands in for the platform's secure random source.
  Uint8List secureRandom(int n) =>
      Uint8List.fromList(List<int>.generate(n, (i) => i * 7 + 1));

  /// Stands in for the wallet's send path.
  Future<String> send(String uri) async => 'tx-${uri.length}';
}

Future<void> main() async {
  final host = MyWallet();
  final myEd25519PublicKeyBase64Url = base64UrlNoPad(
    List<int>.generate(creatorKeyBytes, (i) => i),
  );

  // The key the bill's entries are sealed under, which its create commits to
  // (§9.4): a key handed over with this bill's id and any other key is then
  // refused rather than opening a copy only its holder sees.
  final billKey = base64UrlNoPad(host.randomBytes(32));

  final log = BillLog(host)
    ..add([
      createBill(
        host: host,
        name: 'Dinner',
        currency: 'EUR',
        creatorKey: myEd25519PublicKeyBase64Url,
        billKey: billKey,
      ),
    ]);

  // A bill nobody has joined and nothing has been spent on still folds.
  log.add([joinBill(host: host, name: 'Ana', payTo: host.myAddress)]);

  final folded = log.fold(); // §10.3, plus what it refused
  final owed = obligationFor(host, folded); // null when the bill has no rate
  if (owed != null) await settle(host, log, owed);

  print('bill       ${folded.bill.id}');
  print('entries    ${log.entries.length}');
  print('setAside   ${folded.setAside.length}');
  print('obligation ${owed == null ? 'no rate yet' : owed.uri}');
  print('identities ${folded.identities.bound.length} bound');
  print('splitz     ${splitz.billVersion}');
}
```

```rust file=rust/splitz-core/examples/seam.rs
use splitz_core::host::{
    base64url_no_pad, create_bill, join_bill, obligation_for, settle, BillHost, BillLog, Sent,
    CREATOR_KEY_BYTES,
};

struct MyWallet;

impl MyWallet {
    /// The address this wallet is paid at, which its join states.
    fn my_address(&self) -> Option<&str> {
        Some("u1dkexuffyluxzxpxmf57xnr7m29hnregt05cgv7kcfds48qdl7pwz8q6qppqtparrmdykzh88a2x34qmmf0z4znz858pzlsy60utnnevj")
    }
}

impl BillHost for MyWallet {
    fn me(&self) -> &str {
        "ana"
    }
    // An RFC 3339 instant, not a date type: this crate depends on no calendar
    // library, and `canonical_instant` refuses anything that is not one.
    fn now(&self) -> String {
        "2026-10-28T19:30:00.000Z".to_owned()
    }
    fn random_bytes(&self, n: usize) -> Vec<u8> {
        (0..n).map(|i| (i * 7 + 1) as u8).collect()
    }
    // Synchronous, because this crate pulls in no async runtime and so cannot
    // own the executor a future would need. Block here, where you know yours.
    fn broadcast(&self, uri: &str) -> Sent {
        Sent::sent(format!("tx-{}", uri.len()))
    }
    // `reads_address` defaults to `is_payable_address`: only a Unified
    // Address with an Orchard receiver is paid (§14.6).
}

fn main() -> splitz_core::Result<()> {
    let host = MyWallet;
    let my_key = base64url_no_pad(&[0u8; CREATOR_KEY_BYTES]);

    // The key the bill's entries are sealed under, which its create commits
    // to (§9.4): a key handed over with this bill's id and any other key is
    // then refused rather than opening a copy only its holder sees.
    let bill_key = base64url_no_pad(&host.random_bytes(32));

    let mut log = BillLog::new(&host);
    log.add(vec![create_bill(
        &host,
        "Dinner",
        "EUR",
        "equal",
        &my_key,
        Some(&bill_key),
    )?])?;
    log.add(vec![join_bill(
        &host,
        Some("Ana"),
        host.my_address(),
        None,
        None,
    )?])?;

    let folded = log.fold()?; // §10.3, plus what it set aside
    let owed = obligation_for(&host, &folded)?;
    if let Some(owed) = &owed {
        settle(&host, &mut log, owed)?;
    }

    println!("bill       {}", folded.bill.id);
    println!("entries    {}", log.entries().len());
    println!("setAside   {}", folded.set_aside.len());
    println!(
        "obligation {}",
        owed.as_ref()
            .and_then(|o| o.uri().map(str::to_owned))
            .unwrap_or_else(|| "no rate yet".to_owned())
    );
    println!("identities {} bound", folded.identities.bound.len());
    Ok(())
}
```

## Kotlin, Dart and JavaScript

One program in three languages, over the binding. An entry is a JSON string: store
it as it is. For Swift, see `tools/ffi/swift/Consumer.swift`.

### Kotlin

```kotlin file=tools/ffi/kotlin/Doc.kt
import uniffi.splitz_ffi.*

/// The facts §15.1 says a wallet owns, for one call. A §9.3 instant and
/// sixteen unpredictable bytes are the wallet's to supply: this library reads
/// no clock (§13) and owns no entropy.
fun facts(me: String, at: String, nonce: Int) =
    HostFacts(me, at, ByteArray(16) { (nonce + it).toByte() })

/// The Ed25519 seed a wallet keeps in the platform keychain, as §9.4 writes a
/// key: 32 bytes, unpadded base64url. Minted once from the platform's secure
/// generator and kept; a wallet that holds a seed phrase derives it instead,
/// with `identitySeedFromSecret`, so a restored wallet speaks as the same
/// participant.
fun seed(): String = java.util.Base64.getUrlEncoder().withoutPadding()
    .encodeToString(ByteArray(32).also { java.security.SecureRandom().nextBytes(it) })

fun main() {
    val anaSeed = seed()
    val benSeed = seed()
    // A wallet that publishes a key speaks as the participant id that key
    // derives (§10.7), or the key binds nothing.
    val anaKey = identityKeyFromSeed(anaSeed)
    val benKey = identityKeyFromSeed(benSeed)
    val ana = participantIdForKey(anaKey)
    val ben = participantIdForKey(benKey)

    // Ana's device writes four entries. Each comes back as the JSON §9.3
    // canonicalises, with §9.5's id already derived and signed; the wallet
    // stores the string and never inspects it.
    // The bill's key is minted first, from the platform's entropy: the create
    // entry commits to it (§9.4), so a joiner can tell an invite's key is
    // this bill's.
    val billKey = newBillKey(RandomBytes(ByteArray(32).also { java.security.SecureRandom().nextBytes(it) }))
    val create = createBillEntry(facts(ana, "2026-10-28T19:31:00.000Z", 1),
        "Dinner", "EUR", "equal", anaKey, billKey, anaSeed)

    // The bill these entries belong to, read back from the entry that opened
    // it. Every other entry is signed on it (§10.6), and every fold names it,
    // so a create for another bill pushed into the channel cannot make this
    // one unopenable.
    val billId = Regex("\"id\":\"([^\"]+)\"").find(create)!!.groupValues[1]

    val anaLog = listOf(
        create,
        joinBillEntry(facts(ana, "2026-10-28T19:32:00.000Z", 2), billId,
            "Ana", "u1dkexuffyluxzxpxmf57xnr7m29hnregt05cgv7kcfds48qdl7pwz8q6qppqtparrmdykzh88a2x34qmmf0z4znz858pzlsy60utnnevj", anaKey, listOf(), anaSeed),
        addExpenseEntry(facts(ana, "2026-10-28T19:33:00.000Z", 3), billId,
            "x1", ana, 9000, """{"type":"equal","among":["$ana","$ben"]}""",
            "dinner", anaSeed),
        // §7 snapshots one rate onto the bill, so six devices do not price one
        // dinner six ways. 300000 minor units per ZEC is €3000.00.
        setRateEntry(facts(ana, "2026-10-28T19:34:00.000Z", 4), billId,
            "EUR", 300000, "a fixed feed", anaSeed),
    )

    // Ben's own device writes Ben's join: §10.4 decides what an entry's author
    // may say, and a participant joins for themselves.
    val benLog = listOf(
        joinBillEntry(facts(ben, "2026-10-28T19:35:00.000Z", 5), billId,
            "Ben", "u13j3q8q8f9hx2nx0w9l52dqksy4png7fgm0lqjh8ahn9enyvz5z9xnwzdcdjmpf756s2y88rnyr9px4f4k9w03sl6fr4vwsqcvg8ggfjx", benKey, listOf(), benSeed),
    )

    // Merging is how two devices come to agree (§10.2). It is a set union by
    // id, in either direction, any number of times.
    val log = mergeEntries(anaLog, benLog).entries

    val benFacts = facts(ben, "2026-10-28T19:36:00.000Z", 6)
    val folded = foldEntries(benFacts, billId, log)
    println("on the bill: " + folded.bill.participants.joinToString { it.name })
    // Render these. An entry the fold set aside is one a person cannot see
    // otherwise, and its §12 code is what a wallet turns into a sentence.
    println("set aside: " + folded.setAside)

    // Null when the bill carries no rate: an unpriced bill is an ordinary
    // bill, not a refusal.
    val owed = obligationOf(benFacts, billId, log)
        ?: error("a bill with a rate owes something")

    val settlement = owed.settlements.single()
    println("ben pays ${settlement.amount} to ana")
    // The wallet broadcasts this; sending is not the library's (§13.3).
    println("request: ${owed.request.uri}")
    // Never dropped. A request that silently covers three debts of four is
    // indistinguishable, to the payer, from one that covers all of them.
    println("withheld: ${owed.request.withheldMinorUnits}")

    check(settlement.to == ana && settlement.amount == 4500L) {
        "half of 9000 is 4500 to ana, saw ${settlement.amount} to ${settlement.to}"
    }
    check(owed.request.uri!!.startsWith("zcash:u1dkexuf")) { "${owed.request.uri}" }
    check(owed.request.withheldMinorUnits == 0L) { "${owed.request.withheldMinorUnits}" }
    println("DOC RESULT: kotlin")
}
```

### Dart

Call `configureDefaultBindings` with the library's path before anything else.

```dart file=tools/ffi/dart/doc.dart
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:splitz_dart_consumer/splitz_ffi.dart';

/// The facts §15.1 says a wallet owns, for one call. A §9.3 instant and
/// sixteen unpredictable bytes are the wallet's to supply: this library reads
/// no clock (§13) and owns no entropy.
HostFacts facts(String me, String at, int nonce) => HostFacts(
  me: me,
  now: at,
  nonce: Uint8List.fromList(List.generate(16, (i) => (nonce + i) & 0xff)),
);

/// The Ed25519 seed a wallet keeps in the platform keychain, as §9.4 writes a
/// key: 32 bytes, unpadded base64url. Minted once from the platform's secure
/// generator and kept; a wallet that holds a seed phrase derives it instead,
/// with `identitySeedFromSecret`, so a restored wallet speaks as the same
/// participant.
String seed() {
  final random = Random.secure();
  return base64Url
      .encode(List.generate(32, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

void main(List<String> args) {
  configureDefaultBindings(libraryPath: args[0]);

  final anaSeed = seed();
  final benSeed = seed();
  // A wallet that publishes a key speaks as the participant id that key
  // derives (§10.7), or the key binds nothing.
  final anaKey = identityKeyFromSeed(anaSeed);
  final benKey = identityKeyFromSeed(benSeed);
  final ana = participantIdForKey(anaKey);
  final ben = participantIdForKey(benKey);

  // Ana's device writes four entries. Each comes back as the JSON §9.3
  // canonicalises, with §9.5's id already derived and signed; the wallet
  // stores the string and never inspects it.
  // The bill's key is minted first, from the platform's entropy: the create
  // entry commits to it (§9.4), so a joiner can tell an invite's key is this
  // bill's.
  final random = Random.secure();
  final billKey = newBillKey(
    RandomBytes(
      bytes: Uint8List.fromList(List.generate(32, (_) => random.nextInt(256))),
    ),
  );
  final create = createBillEntry(
    facts(ana, '2026-10-28T19:31:00.000Z', 1),
    'Dinner',
    'EUR',
    'equal',
    anaKey,
    billKey,
    anaSeed,
  );

  // The bill these entries belong to, read back from the entry that opened
  // it. Every other entry is signed on it (§10.6), and every fold names it,
  // so a create for another bill pushed into the channel cannot make this
  // one unopenable.
  final billId = (jsonDecode(create) as Map)['id'] as String;

  final anaLog = [
    create,
    joinBillEntry(
      facts(ana, '2026-10-28T19:32:00.000Z', 2),
      billId,
      'Ana',
      'u1dkexuffyluxzxpxmf57xnr7m29hnregt05cgv7kcfds48qdl7pwz8q6qppqtparrmdykzh88a2x34qmmf0z4znz858pzlsy60utnnevj',
      anaKey,
      const [],
      anaSeed,
    ),
    addExpenseEntry(
      facts(ana, '2026-10-28T19:33:00.000Z', 3),
      billId,
      'x1',
      ana,
      9000,
      jsonEncode({
        'type': 'equal',
        'among': [ana, ben],
      }),
      'dinner',
      anaSeed,
    ),
    // §7 snapshots one rate onto the bill, so six devices do not price one
    // dinner six ways. 300000 minor units per ZEC is €3000.00.
    setRateEntry(
      facts(ana, '2026-10-28T19:34:00.000Z', 4),
      billId,
      'EUR',
      300000,
      'a fixed feed',
      anaSeed,
    ),
  ];

  // Ben's own device writes Ben's join: §10.4 decides what an entry's author
  // may say, and a participant joins for themselves.
  final benLog = [
    joinBillEntry(
      facts(ben, '2026-10-28T19:35:00.000Z', 5),
      billId,
      'Ben',
      'u13j3q8q8f9hx2nx0w9l52dqksy4png7fgm0lqjh8ahn9enyvz5z9xnwzdcdjmpf756s2y88rnyr9px4f4k9w03sl6fr4vwsqcvg8ggfjx',
      benKey,
      const [],
      benSeed,
    ),
  ];

  // Merging is how two devices come to agree (§10.2). It is a set union by
  // id, in either direction, any number of times.
  final log = mergeEntries(anaLog, benLog).entries;

  final benFacts = facts(ben, '2026-10-28T19:36:00.000Z', 6);
  final folded = foldEntries(benFacts, billId, log);
  print(
    'on the bill: ${folded.bill.participants.map((p) => p.name).join(', ')}',
  );
  // Render these. An entry the fold set aside is one a person cannot see
  // otherwise, and its §12 code is what a wallet turns into a sentence.
  print('set aside: ${folded.setAside}');

  // Null when the bill carries no rate: an unpriced bill is an ordinary bill,
  // not a refusal.
  final owed = obligationOf(benFacts, billId, log);
  if (owed == null) throw StateError('a bill with a rate owes something');

  final settlement = owed.settlements.single;
  print('ben pays ${settlement.amount} to ana');
  // The wallet broadcasts this; sending is not the library's (§13.3).
  print('request: ${owed.request.uri}');
  // Never dropped. A request that silently covers three debts of four is
  // indistinguishable, to the payer, from one that covers all of them.
  print('withheld: ${owed.request.withheldMinorUnits}');

  if (settlement.to != ana || settlement.amount != 4500) {
    throw StateError(
      'half of 9000 is 4500 to ana, saw '
      '${settlement.amount} to ${settlement.to}',
    );
  }
  if (!owed.request.uri!.startsWith('zcash:u1dkexuf'))
    throw StateError(owed.request.uri!);
  if (owed.request.withheldMinorUnits != 0) {
    throw StateError('${owed.request.withheldMinorUnits}');
  }
  print('DOC RESULT: dart');
}
```

### JavaScript

```javascript file=tools/ffi/node/doc.mjs
import * as splitz from "./splitz_ffi.js";
import { load } from "./splitz_ffi-ffi.js";

load(process.argv[2]);

// The facts §15.1 says a wallet owns, for one call. A §9.3 instant and sixteen
// unpredictable bytes are the wallet's to supply: this library reads no clock
// (§13) and owns no entropy.
const facts = (me, at, nonce) => ({
  me,
  now: at,
  nonce: Uint8Array.from({ length: 16 }, (_, i) => (nonce + i) & 0xff),
});

// The Ed25519 seed a wallet keeps in the platform keychain, as §9.4 writes a
// key: 32 bytes, unpadded base64url. Minted once from the platform's secure
// generator and kept; a wallet that holds a seed phrase derives it instead,
// with `identity_seed_from_secret`, so a restored wallet speaks as the same
// participant.
const seed = () => Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString("base64url");

const anaSeed = seed();
const benSeed = seed();
// A wallet that publishes a key speaks as the participant id that key derives
// (§10.7), or the key binds nothing.
const anaKey = splitz.identity_key_from_seed(anaSeed);
const benKey = splitz.identity_key_from_seed(benSeed);
const ana = splitz.participant_id_for_key(anaKey);
const ben = splitz.participant_id_for_key(benKey);

// Ana's device writes four entries. Each comes back as the JSON §9.3
// canonicalises, with §9.5's id already derived and signed; the wallet stores
// the string and never inspects it.
// The bill's key is minted first, from the platform's entropy: the create
// entry commits to it (section 9.4), so a joiner can tell an invite's key is
// this bill's.
const billKey = splitz.new_bill_key({ bytes: crypto.getRandomValues(new Uint8Array(32)) });
const create = splitz.create_bill_entry(facts(ana, "2026-10-28T19:31:00.000Z", 1),
  "Dinner", "EUR", "equal", anaKey, billKey, anaSeed);

// The bill these entries belong to, read back from the entry that opened it.
// Every other entry is signed on it (§10.6), and every fold names it, so a
// create for another bill pushed into the channel cannot make this one
// unopenable.
const billId = JSON.parse(create).id;

const anaLog = [
  create,
  splitz.join_bill_entry(facts(ana, "2026-10-28T19:32:00.000Z", 2), billId,
    "Ana", "u1dkexuffyluxzxpxmf57xnr7m29hnregt05cgv7kcfds48qdl7pwz8q6qppqtparrmdykzh88a2x34qmmf0z4znz858pzlsy60utnnevj", anaKey, [], anaSeed),
  splitz.add_expense_entry(facts(ana, "2026-10-28T19:33:00.000Z", 3), billId,
    "x1", ana, 9000, JSON.stringify({ type: "equal", among: [ana, ben] }), "dinner",
    anaSeed),
  // §7 snapshots one rate onto the bill, so six devices do not price one
  // dinner six ways. 300000 minor units per ZEC is €3000.00.
  splitz.set_rate_entry(facts(ana, "2026-10-28T19:34:00.000Z", 4), billId,
    "EUR", 300000, "a fixed feed", anaSeed),
];

// Ben's own device writes Ben's join: §10.4 decides what an entry's author may
// say, and a participant joins for themselves.
const benLog = [
  splitz.join_bill_entry(facts(ben, "2026-10-28T19:35:00.000Z", 5), billId,
    "Ben", "u13j3q8q8f9hx2nx0w9l52dqksy4png7fgm0lqjh8ahn9enyvz5z9xnwzdcdjmpf756s2y88rnyr9px4f4k9w03sl6fr4vwsqcvg8ggfjx", benKey, [], benSeed),
];

// Merging is how two devices come to agree (§10.2). It is a set union by id,
// in either direction, any number of times.
const log = splitz.merge_entries(anaLog, benLog).entries;

const benFacts = facts(ben, "2026-10-28T19:36:00.000Z", 6);
const folded = splitz.fold_entries(benFacts, billId, log);
console.log("on the bill: " + folded.bill.participants.map((p) => p.name).join(", "));
// Render these. An entry the fold set aside is one a person cannot see
// otherwise, and its §12 code is what a wallet turns into a sentence.
console.log("set aside: " + JSON.stringify(folded.set_aside));

// Undefined when the bill carries no rate: an unpriced bill is an ordinary
// bill, not a refusal.
const owed = splitz.obligation_of(benFacts, billId, log);
if (owed === undefined) throw new Error("a bill with a rate owes something");

const settlement = owed.settlements[0];
console.log(`ben pays ${settlement.amount} to ana`);
// The wallet broadcasts this; sending is not the library's (§13.3).
console.log(`request: ${owed.request.uri}`);
// Never dropped. A request that silently covers three debts of four is
// indistinguishable, to the payer, from one that covers all of them.
console.log(`withheld: ${owed.request.withheld_minor_units}`);

if (settlement.to !== ana || Number(settlement.amount) !== 4500) {
  throw new Error(`half of 9000 is 4500 to ana, saw ${settlement.amount} to ${settlement.to}`);
}
if (!owed.request.uri.startsWith("zcash:u1dkexuf")) throw new Error(owed.request.uri);
if (Number(owed.request.withheld_minor_units) !== 0) {
  throw new Error(`${owed.request.withheld_minor_units}`);
}
console.log("DOC RESULT: javascript");
```

## Conformance

To write your own implementation, reproduce every case in `vectors/` and keep
§14: see `CONFORMANCE.md`. The refusal code must match too, because each code
tells the user something different: `payload_future_version` means "update the
app", `payload_damaged` means "the data is broken".
