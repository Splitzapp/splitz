# Splitz app — the keyless host

This document specifies the standalone Splitz app (`app/`). It applies the
Splitz Bill Protocol (`protocol/SPEC.md`, cited as
SPEC §n) and zeconnect (`docs/CONNECT.md` in the zeconnect repository, cited
as CONNECT §n; its swap extension `docs/SWAP.md`, cited as SWAP §n) to an
app that
holds no spending key. It does not restate either document. Where this app
departs from a sentence in either, the sentence is named and the override
stated.

A requirement the app does not yet meet is marked **Not implemented**.
Everything else names the code that implements it.

## 0. Scope and mapping

SPEC §14 and §15 address a "wallet" or "host". In this app:

| SPEC role | Here |
|---|---|
| host: identity, clock, randomness, bill log, fold, rate, review screens, send note | this app (`app/lib/src/bills/bill_book.dart`, `BillBook`) |
| wallet: transaction construction, fee, proving, signing, broadcast, transaction history, received notes | the paired wallet, reached over zeconnect (`app/lib/src/connect/controller.dart`, `ConnectController`) |

A paired wallet is required to pay in ZEC: Splitz sends a settle-up only
as a zeconnect payment request (§4.2).

SPEC §15.2's `WalletSender.send` is replaced by a zeconnect payment request
(CONNECT §6.2) and its result (CONNECT §6.3). The `WalletSender` handed to
splitz_host refuses every send (`_NoSender` in `bill_book.dart`), so nothing
in splitz_host can pay from this app.

## 1. What the app holds

Holds:

- An Ed25519 identity seed, from `SplitsKeys.ensureIdentitySeed` under the
  account `splitz-app`, in the platform keychain (`KeychainSecrets`). The
  participant id is derived from it (`SplitsSigner.participantIdFromSeed`).
- The bill logs, the send notes (`PendingSends`), the request links
  (`zeconnect_send/<bill id>`, each with its request code, §6.2), the
  settle-ups paid in several requests (`zeconnect_split/<bill id>`, §4.1),
  the wallet's quote for a swap that delivered less than was owed
  (`swap_quote/<payment id>`, §9)
  and the pairing each recorded transaction
  went out over (`zeconnect_tx/<txid>`), in `BillStorage` sealed under a keychain key
  (`SealedBillStorage` over `FileBillStorage`, `app/lib/main.dart`
  `buildBillBook`).
- Neither key is drawn anew over stored bills. When the keychain holds no
  bill storage key and sealed values are stored, `SealedBillStorage` raises
  `BillStorageKeyLost` on every read, write and non-empty listing, and
  `BillBook.load` sets `keyLost` and stops; with bills stored and no
  identity seed, `load` raises `IdentityLost`. The bills open again if the
  key comes back. The bills list offers "Erase the bills this device cannot
  open" while `keyLost` holds; it asks first, and `eraseUnopenable` refuses
  while a key is present.
- An iOS keychain item outlives the app; the app's support directory does
  not. A start that finds that directory empty or absent deletes every
  keychain item the app holds before reading one, then writes the file
  `installed` there (`clearKeychainLeftBehind`, `left_behind.dart`). A
  directory holding any entry is kept as it is, so an install with bills is
  never wiped. Android keeps no data across an uninstall (`allowBackup`
  false).
- The zeconnect session (`SecureSessionStore`), with the app's name for
  the pairing (`StoredSession.sessionId`): 16 random bytes drawn when the
  codes are confirmed, deleted with the session on disconnect or revoke.
  With it, and deleted with it: whether the wallet's return completed the
  pairing (`returned`), the end time of each unanswered request and whether
  the person cancelled it (`terms`), and the cancelled requests that had been
  paid until the person has read so (`paidAnyway`) (§6.4).
- The latest transaction status answers, in memory only (`TxSeen`).
- The last live-price snapshot, in memory only (`LivePrices`,
  `app/lib/src/bills/prices.dart`).

Never holds: a seed phrase, a spending key, a viewing key, a note, a
transaction history, or a fee figure. None of these crosses zeconnect.

**On screen.** Android sets `FLAG_SECURE` on the window (`MainActivity`)
in profile and release builds: no screenshot, screen recording or recents
thumbnail shows the app. A debug build, which pays on testnet, leaves it
off so `adb screencap` and the emulator display show the screens. iOS
covers the window while the scene is not active (`SceneDelegate`), so the
app-switcher snapshot shows no bill, amount or address; iOS offers no way to
refuse a screenshot taken while the app is in front.

**Testnet build.** `SPLITZ_NETWORK=test tool/release.sh apk` makes an Android
release for trying the app with test coins (`lib/src/build_network.dart`). It
installs beside the mainnet app, as `app.splitz.splitz_app.testnet` named
"Splitz Testnet", and marks every screen TESTNET. It pairs only with a wallet
on testnet, refused otherwise before a code is shown
(`ConnectController.onlyNetwork`), and offers one wallet on the phone,
`testWallet` in `wallet_handoff.dart`, signed with the certificate
`SPLITZ_TEST_WALLET_CERT` names. Everything else is the release build: Tor,
the native library checks and the servers it is given.

**Release signing.** An Android release build is signed only from
`android/key.properties` (never committed: storeFile, storePassword,
keyAlias, keyPassword); without it the build stops rather than sign with the
debug key (`android/app/build.gradle.kts`). The upload key is made once,
kept outside the repository with a backup, and registered with Play App
Signing, which keeps the key that signs what users install:

```
keytool -genkeypair -v -keystore ~/splitz-upload.jks -storetype PKCS12 \
  -keyalg RSA -keysize 4096 -validity 10000 -alias upload
```

```
# app/android/key.properties
storeFile=/Users/<you>/splitz-upload.jks
storePassword=<store password>
keyAlias=upload
keyPassword=<store password>
```

A PKCS12 keystore has one password, so `keyPassword` repeats
`storePassword`. `flutter build appbundle --release` then signs with it;
`apksigner verify --print-certs` or `keytool -printcert -jarfile` on the
output shows the upload certificate.

## 2. Network route

The app sends on one route: the `http.Client` `route` in `app/lib/main.dart`.
The mailbox (`Mailbox(relay, client: route)`), the bill relay
(`chooseBillRelay(client: route)`, §10), both price sources
(`httpJsonGet(route)`) use it, and nothing else leaves the device. No swap
provider is asked: a swap is the paired wallet's (§9). One client serves the whole run: `buildController` lends it
to the mailbox (`Mailbox(…, client: route)`, which closes only a client it
made itself), and nothing closes it before the app exits.

Over Tor each bill's relay channel has a circuit of its own
(`TorRoute.isolated`, keyed by the channel's URL path), and a sync tick
pulls the shared bills in random order with a random pause before each,
within half the interval (`BillBook.syncSpread`); the pushes follow the
pulls (SPEC §15.5). The first sync after start, a person's refresh,
`pushAll` as the app is hidden and the pull before a send are not spread:
they reach the relay together, each still on its own circuit.

Override of SPEC §15.5, "Relay traffic takes the wallet's route": this app
cannot use the wallet's route, which belongs to another process. Its own
route is `TorRoute` (lib/src/tor_route.dart) in every build that is not a
debug build (`chooseHttpRoute`), and a direct connection in a debug build.
The mailbox and the price sources use it. A request
made while Tor is off, starting or failed waits for Tor to be ready and is
never sent direct; `start` waits for Tor (`readyHolding`) before the first
request, since a cold bootstrap outlasts `callRetrying`'s 15 s limit.

**Tor is the anonymising transport, on in every release build.** It carries
the whole route: mailbox and price sources. A release build
has no direct path and no setting that turns Tor off (`buildController` in
`main.dart`; the hold rule above). A debug build may send direct.

**The mailbox also goes through an Oblivious HTTP relay** (CONNECT §3: MUST,
RFC 9458, relay run by a party other than the directory). Tor does not
replace it: the mailbox request is OHTTP-encapsulated and sent over Tor.
Price sources run no OHTTP gateway and are reached
over Tor alone. The route is `SPLITZ_RELAY` (directory),
`SPLITZ_OHTTP_RELAY` and `SPLITZ_KEYS_HASH` (the `keys_hash` the mailbox
prints; required in every build, `parseKeysHash`); a debug build defaults
the two URLs to the development machine, ports 8787 and 8788.
`SPLITZ_OFFER_RELAY` and `SPLITZ_OFFER_OHTTP_RELAY` name other addresses
for the wallet in a debug build only (`chooseOfferRoute`). The app's
`Mailbox` fetches the key configuration once from the directory and uses
it only when its hash is the route's.

**Polling the mailbox** (CONNECT §5.2). Every GET costs 9511 bytes whether
or not a frame is there, so a paired app reads as little and as seldom as an
answer allows (`ConnectController.pollInterval`, `_pollWindow`):

- When: every 2 s (`pollEvery`) while pairing, while a frame waits to be
  sent, and for 120 s (`activeFor`) after a frame was sent or received, after
  a pairing was confirmed, after the app opened and after it came to the
  front (`cameToFront`); every 5 s (`idlePollEvery`) otherwise. A frame to send never waits for a poll.
- What (`_roundIds`): the next id of each live epoch (`nextPollWindow`), the
  previous epoch's first, since a rekey opened in the current one ends it, and
  after a frame the one that follows, until an id is empty. An empty id a
  frame passed over is read once more in the same poll, since its frame may
  have been stored just after it was read. What a frame makes the app send
  goes out before the next id is read. Every 60 s (`shortPollEvery`) the next
  4 ids (`shortPollWindow`) and the skipped ones, which passes up to three
  frames lost in a row at the directory. On the first poll of a run and every 1800 s (`widePollEvery`),
  every id the session can open.
- After the wallet's Revoke, with frames before it unread: §6.5.

An idle hour with one live epoch is 660 polls of one id, 58 of four and 2 of
65: 1022 GETs, 9.7 MB; twice that while the epoch before the last rekey is
kept. Tests: `test/poll_cadence_test.dart`.

Tor is Arti (arti-client 0.48.0) in `splitz_native` (app/native), the one
native library of the app: it re-exports zeconnect's binding
(`uniffi_reexport_scaffolding!`) and adds `tor_start`, `tor_status` and
`tor_http`. `tor_http` takes https only, GET, POST, PUT and DELETE, no
caller-set Host, Content-Length, Transfer-Encoding or Connection, bodies up
to 16 MiB, and isolates circuits per host; it follows no redirect. A refused
request is an `ArgumentError` in Dart and is not repeated; any other Tor
failure is an `http.ClientException`, which `callRetrying` repeats. Tor's
state lives in the app support directory (`tor/`). `tool/native.sh` builds
it for the host, Android and iOS; its licences and accepted advisories are
in app/native/deny.toml.

A release build takes only an `https://` relay with a host, shaped as
zeconnect's offer requires (`relayShaped`, `chooseRoute`) and only
`https://` price origins (`choosePriceOrigin`); each refuses with a `StateError` at start-up
otherwise.

While a pairing is handed to a wallet on the same phone (CONNECT §2.1,
§2.2), the app must still read message 1 and send message 2 with the
wallet in front. From Android 15 an app out of sight loses the network a
few seconds after leaving the screen, so `MainActivity` starts
`HandoffService`, a `shortService` foreground service, just before it opens
the wallet. The controller releases it once message 2 is at the mailbox or
the pairing ends (`WalletHandoff.release`); the system stops it at its
three-minute limit otherwise. Below Android 15 it is not started. Its
notification, "Connecting to <wallet>", names no wallet on a locked screen.

With a wallet whose registry entry takes §2.2 (`WalletEntry.takesTurns`;
Vizor), the apps take turns in the foreground instead: the wallet stores
message 1 and wakes this app (`zeconnect.action.RETURN` with `zeconnect1w`
on Android, the return link with `#zeconnect1w` on iOS); the app, now in
front, reads message 1, stores message 2 and wakes the wallet
(`WalletHandoff.wake`: the PAIR intent to the same package and
certificates, or the wallet's link, carrying `zeconnect1w`). A wallet that
cannot be woken ends the pairing (`walletNotWokenWords`). A wake carries
nothing and is never taken as a return. A return that arrives while no
pairing of §2.2 awaits one means a wallet approved a pairing this app did
not ask for, or had stopped waiting for: a dialog over any screen says so
and asks the person to remove it in that wallet (`unaskedApproval`). A
return that starts the app is asked for once the saved pairing is read
(`takeLaunchReturn`). A return that does not match the pairing of §2.2 in
progress never confirms it and does not end it: only the matching return, the
offer's expiry, the person's Cancel, or a wallet that cannot be woken or
reached does. The home screen says once, in a notice above the pairing, that
an approval arrived for a different app (`otherAppApproved`), and from then on
shows Cancel without its usual delay. The notice stays until this pairing is
confirmed or another starts. The OS may deliver a return twice, so the text that
completed the last such pairing is kept with the session
(`StoredSession.ret`), and an exact repeat of it says nothing; after a
disconnect it is known only until the app stops. Only such a wallet is sent the
return link; any other is handed the offer shown and codes are compared.
"The codes match" takes a tap only once it has been live, on an uncovered
screen in front, for `ConsentButton.armsAfter`, so a tap aimed at a button
that stood there before confirms nothing.
On iOS the return link is `https://splitz.fyi/zeconnect/return`, a
Universal Link the app claims (`applinks:splitz.fyi`) under the association
`app/links/worker.mjs` serves; `ReturnLinks` passes it to Dart whole. iOS
sends the return link only once `iosReturnLinkConfirmed` is set, after the
association is live and a device has opened the link in the app; until
then an iOS hand-off compares codes.

## 3. Bills and rates

**Currency.** A bill is opened in an ISO 4217 currency (SPEC §2.1), never in
ZEC. `billCurrencyFrom` takes three ASCII letters, upper-cases them, and
accepts only a code splitz_host's register (`currencyExponent`) gives an
exponent; anything else is refused before an entry is written. The new-bill
screen proposes the device locale's currency (`defaultCurrency`, from intl's
CLDR data), and `USD` when the locale gives none the register knows.

**Amounts.** A typed amount is read with `parseAmountIn` at the bill
currency's exponent (`BillBook.addExpense`). No amount is a floating-point
value in the app.

**Rate.** The rate is a `setRate` entry (SPEC §7, §10.1), written by this
device as the bill's creator:

- at creation, from the live-price snapshot, when it priced the currency
  (`BillBook.createBill`, source `coinbase+binance` for USD, `coinbase`
  otherwise);
- on the creator's tap of "Use the live price", only while
  `creatorRateMissing` holds, asked again from the bill as it folds at that
  moment (`BillBook.useLiveRate`);
- typed by the creator, read with `parseAmountIn` at the currency's exponent
  and bounded by `maxMinorUnitsPerZec` (`BillBook.setRate`, source `typed`).

A rate is not written while a send note stands for the bill. While
`creatorRateMissing` holds, the bill screen says the bill cannot be settled,
offers the live price when the snapshot holds one, and offers a field to
type a rate.

Settlement amounts in zatoshi are splitz_core's: `obligationFor` converts
with `fiatToZatoshi`, rounding up (SPEC §7.1).

**Price source.** `LivePrices` reads two markets through an injected
`JsonGet`:

- Coinbase `/v2/exchange-rates?currency=ZEC` (`CoinbaseZecPrices`), which
  prices every currency in one answer;
- Binance `/api/v3/ticker/price?symbol=ZECUSDC` (`BinanceZecPrices`).

USD is `AgreeingZecPrices(Coinbase, Binance)` (SPEC §15.6); every other
currency is Coinbase's alone (INTEGRATING.md, rates).

**Snapshot age.** A snapshot stands for the live price for ten minutes
after the refresh that read it (`LivePrices.liveFor`). Older, `of` answers
no price: it is not written as a new bill's rate, "Use the live price"
refuses, and a rate on the bill is warned as having no live price to compare
with, rather than compared with the figure it may have been taken from. The
bills screen says the prices are out of date and offers "Refresh prices".
Ten minutes is this app's choice; SPEC §15.6 sets no age.

**Price privacy.** Every refresh makes exactly these two requests, whatever
currencies the device's bills use, so the requests do not reveal a bill's
currency. A refresh runs at launch (`start` in `main.dart`) and when the
person taps "Refresh prices". Creating, pricing and settling a bill make no
request; each reads the snapshot. A failed refresh leaves the currencies it
could not read unpriced and shows the failure.

## 4. Building a request

`BillBook.settleUp` closes the bill when it is open (SPEC §14.9), works the
obligation out again immediately before sending, and refuses when its URI
differs from the one the person reviewed (SPEC §14.2, "What was shown is what
is sent").

**What the wallet receives.** One zeconnect payment request
(`ConnectController.requestPayment`) carrying one `PaymentSpec` (address,
zatoshi, label) per output of splitz_host's obligation, unless the wallet
declared a payment limit below that count (§4.1). A request with more
than one output goes only to a wallet whose hello set `multiRecipient`
(CONNECT §6.2 rule 4), and never as a plain `zcash:` link. A wallet that
accepts it pays exactly those outputs in one transaction or refuses it
whole (CONNECT §6.2 rule 9). A wallet without `multiRecipient` is sent one
output per request, one request at a time (§4.1).

**Label.** Each payment's label is the recipient's display name (SPEC §8.5)
as `paymentLabel` cleans it for CONNECT §6.2 rule 8: every control character
(Cc), bidirectional embedding, override or isolate (U+202A..U+202E,
U+2066..U+2069) and unpaired surrogate removed, then cut to 96 bytes of
UTF-8 at a character boundary; no label when nothing is left.

**Shielded only.** Override of SPEC §14.2, "Every output to a transparent
address … and that the payment is public on chain": no request from this app
carries a transparent output. While a wallet is paired, the obligation is
worked out with zeconnect's `check_payee` for that wallet's network and
`nu63` as splitz_host's `WalletBillHost(readsAddress:)`
(`BillBook._whyNotPayable`), together with SPEC §8.6 `payable`
(`isPayableAddress`): a recipient whose address is transparent, TEX, a
Unified Address without a shielded receiver (CONNECT §6.2 rule 1), on
another network (rule 2), carries an Orchard receiver for a wallet without
`nu63` (rule 7), or has no Orchard receiver — a Sapling address or a
Unified Address whose only shielded receiver is Sapling, which ZIP 219
forbids paying from any other pool since NU8 — is reported `bad_address`
and left out of the request, and everybody else is paid (SPEC §14.6, "one participant's
unreadable address does not stop a payment to everybody else"). The debt
left out stays owed. Settle-up is refused only when the request would carry
no output. zeconnect's core re-checks every address and refuses the whole
request on a breach; that refusal is shown, and the note written for the
send is removed, since nothing was sealed (`SendEnded.refused`).
`ConnectController.requestPayment` refuses a request holding any payee
without an Orchard receiver, or on another network than the wallet, before
anything is sealed, and names that payee when the request has several.

**The words name the cause.** `bad_address` covers three causes, and
`BillView.unpayable` says which (`BillView.whyBadAddress`). An address that
is not `payable` is its owner's to change: "ask them for a Unified Address
with an Orchard receiver". A paired wallet without `nu63`, or on another
network than the address, is the payer's to change: update it or connect a
wallet that does. The address is checked first, so an address no wallet
pays is never put down to the wallet. A settle-up that would carry no output
is refused with the same words for each person.

**Memo.** Override of SPEC §8.5, "Each output to an address that can receive a
memo … carries one": the zeconnect request carries no memo (zeconnect
`core/src/payment.rs`, `Payment::new` with no memo), and nothing in the app
depends on one (CONNECT §6.2 rule 6). A payment is tied to its bill by the
request link and recorded by transaction id.

**The note's URI.** The send note (`PendingSend.uri`) holds splitz_host's
URI for the obligation (`PayerObligation.uri`, with the memo and label SPEC
§8.5 renders), not the URI zeconnect builds for the wallet. It identifies
the send to `PendingSends` and to the request link (`SendLink.names`).
For one request of a settle-up paid in several (§4.1) it is the URI of that
request's outputs (`renderUri`), with the same memo and labels.

### 4.1 A wallet's payment limit

Override of SPEC §7.3, "One payer's obligation is one transaction with one
output per recipient": when the paired wallet takes fewer payments per request
than the obligation has outputs, the obligation is paid in several requests.
A wallet without `multiRecipient` takes one (CONNECT §6.2 rule 4); one whose
hello set `maxPayments` (§6.1) takes its `max_payments` (rule 10). This app
splits only then (`paymentsPerRequest`; a `multiRecipient` wallet with no
declared limit, or a limit not below the count, gets one request). Each request is its own transaction:
CONNECT §6.2 rule 4's single-transaction guarantee holds per request, not
for the settle-up.

Grouping (`requestGroups`): the obligation's outputs in its order, the first
`max_payments` in the first request, and so on; the last may be shorter.

One request at a time. `PendingSends` holds at most one note per bill
(`pendingsend/<bill id>`; `begin` throws `SendInFlight` while one stands),
so the requests are not sealed together:

- `BillBook.settleUp` sends the first request, under a note whose `carried`
  and `sent` are that request's recipients only and whose `uri` is that
  request's ZIP 321 URI (`renderUri` of its outputs). It stores a
  `SplitRun`: the pairing, which request is out of how many, the note's
  `at`, and `rest`, the obligation's URI as it will read once this request
  is recorded (the later requests' outputs).
- A broadcast result for the request out (`onResult`) records payments for
  that request's recipients only, clears the note, and then sends the next
  request, only over the same pairing and only while `obligationFor` gives
  exactly `rest` (SPEC §14.2, "What was shown is what is sent"). The
  recipients already recorded are withheld by `withholdings` (SPEC §14.4:
  "Paying several people exactly what their settlements ask therefore holds
  back no other debt"), so the obligation that remains is the later
  requests'.
- No other outcome sends anything more of the run: declined or not built
  (those recipients stay owed, as does every later request's), built and
  not sent (the note stays and blocks the bill, §6), an answer learned by
  asking the wallet (§6.1), or a transaction id the person enters. The run
  ends when that note is resolved. The person settles the rest with a new
  settle-up, which groups what is still owed again.
- When the next request cannot be sent — the bill changed, the bill was
  reopened, the wallet it started with is no longer paired, the core
  refused it — the bill screen says so (`stoppedFor`) until the next
  settle-up, and who was not paid stays owed.
- A stored run whose note is gone, or names another send, is dropped at
  `load`.

So at every moment SPEC §14.3 and §14.4 hold for the bill: at most one note,
naming the one request that may still land, and every earlier request a
record the obligation withholds.

### 4.2 Without a paired wallet

A settle-up in ZEC is paid only from a paired wallet: Splitz offers no
other way to pay one, and records a ZEC payment of its own payer only from
the wallet's answer (§6). While no wallet is paired, the settle screen lists
each output of the settle-up as a row "You → <name>" with nothing to tap,
and its button reads "Connect a wallet to settle up": it starts pairing
(`ConnectController.startPairing`) and returns to home, where the offer is
shown. Nothing is written to the bill.

The rows are worked out under CONNECT §6.2 rules 1 and 2 for
`BillBook.network` (zeconnect's `check_payee` with `nu63` set,
`_whyNotPayable`, and SPEC §8.6 `payable`): a transparent, TEX,
Sapling or other-network address, or a Unified Address with no Orchard
receiver, is reported `bad_address` and
listed with the people the settle-up cannot carry. `network` is mainnet in
a release build and testnet in a debug or testnet build (`payNetwork` in
`build_network.dart`).
Once a wallet is paired the request is worked out again under its rules
(§4).

Not affected: cash (§9) is recorded without a wallet; a payee records a
payment made to them outside the app by somebody added by hand (§8.1).

## 5. Payer review

Before the settle button, the bill screen shows, from `BillView`:

- each output: the recipient's name, the debt in the bill's currency, the
  ZEC (`renderAmount`) and the address (`shortForm`);
- the rate the request is priced at (`rateText`);
- that the rate is 5% or more from the live price, or that no live price
  was read (`rateFarFromLive`, `ratePercentOff`);
- every recipient whose payment details were changed (`replacedAddresses`):
  their first address, and, for somebody with no bound key, any payout, a
  swap's asset or chain included;
- every recipient the request cannot carry, with the reason
  (`BillView.unpayable`), who is left out of the request and still owed;
- every debt paid and awaiting confirmation (`PayerObligation.awaiting`);
- under a payment that is rerouted (`Settlement.isRerouted`, SPEC §6.3),
  whoever it goes to and however it is paid: every debt it covers, to whom
  and how much, that the bill combines payments, and whom to ask when that
  was not expected (`BillView.reroutedWords`);
- every recipient paid more than the debts the bill records explain, with
  that part (`Settlement.unexplained`, SPEC §6.3), and, only when negative
  expenses account for it, that a refund moves it onto the payer and who
  wrote it (`refundsBehind`); otherwise only that no debt explains it;
- when the settle-up is paid in several requests (§4.1): "Paid in N
  requests: this one pays A, B.", then who each later request pays, in
  order, that each is sent once the wallet has sent the one before, the
  wallet's limit, and that each request is its own transaction
  (`BillView.requests`).

`test/bill_ui_test.dart` runs splitz_host's `checkPayerReview` against the
screen's text.

**Not shown here:** a lower-preference payout (SPEC §14.8; the app renders no
`via` choice).

**Who set the rate.** Override of SPEC §14.2, "SHOULD warn a payer when
whoever set the rate is somebody the request pays": the payer's review does
not say it. It shows the rate, the ZEC it asks for, and the comparison with
the live price or that none was read (`BillView.rateWarnings`), whoever set
the rate. A payee is told when the payer set it (§8,
`PaymentConcern.rateSetByPayer`).

**Fee and proposal.** Overrides of SPEC §14.2, "The fee shown is a ceiling",
and §14.6 (`checkProposal`): the app never sees a fee or the wallet's
proposal. The fee is shown on the wallet's approval screen and is the
wallet's to hold. The wallet-side counterpart of §14.6 is CONNECT §6.2
rule 9: exactly the requested outputs in one transaction, or nothing.

## 6. Send outcomes and the note

A note is written before the request is sealed (`PendingSends.begin`) and
blocks every further send from the bill while it stands (SPEC §14.3). Each
zeconnect status maps to a SPEC §14.3 outcome:

| CONNECT §6.3 status | SPEC §14.3 outcome | Note | Bill |
|---|---|---|---|
| 0 broadcast | reached the network | cleared after the records are merged | one `recordPayment` per recipient, `reference` = the result's txid |
| 1 declined | refused before anything was built | cleared | nothing recorded |
| 2 not built | refused before anything was built | cleared | nothing recorded |
| 3 built, not sent | built and not handed to the network; may still land | **kept** | nothing recorded; the txid, when given, is kept on the link (`SendLink.txid`) and shown; screen: "may still go through; check your wallet" |
| no result, its end time passed or cancelled included (§6.4) | unknown | kept | nothing recorded |

An answer that clears the note with nothing recorded is shown on the settle
screen with the wallet's reason (`BillBook.unpaidFor`), for a swap as for a
payment, until the next payment from the bill or until nothing is owed on
it. It is kept in memory; the request's own row on home is stored.

A send that ends before its request is sealed — refused by the core, or
stopped by a failed write first — has no frame and cannot reach the wallet,
so its note is cleared as refused (`BillBook._settleOnce`).

The request link (`SendLink.note`) carries a copy of the note it was sealed
for. When the bill's note will not read (`PendingSend.damaged`), the
wallet's answer and the person's actions act on that copy
(`SendLink.carries`): broadcast records from it, declined or not built
clears, built not sent keeps. A copy that does not read, or names another
request, is not used, and the damaged note then blocks as SPEC §14.3 says.

Every txid crosses in explorer byte order (CONNECT §6.3); the app records
`hexOf(txid)` as delivered, the order SPEC §14.7 compares.

For a settle-up paid in several requests (§4.1) each row applies to the
request out, and a broadcast row records that request's recipients only.
While a request is out the bill screen shows which it is and who it pays:
"Request 2 of 3: pays C, D." (`BillView.run`, `BillView.pendingTo`).

### 6.1 Asking the wallet

Each request link records the pairing it was sent over (`SendLink.session`,
from `ConnectController.sessionId`). A held send — interrupted, or built and
not sent — is asked about only when its request went out over the pairing
held now and that wallet's hello set `queries` (`BillBook.canAsk`; CONNECT
§6.1, §6.4: "A request sent in an earlier session … A MUST NOT ask about it
in a later session or read any answer there as 1, 2 or 6"). Nothing is
asked of a wallet without `queries`, and a send from an earlier pairing is
left to the person, as before. The app asks:

- on open, and every `askEvery` (one minute) while the send is held, at most
  `maxAsks` (30) times per request per run (`BillBook.startAsking`,
  `askHeld`);
- when the person taps "Check with wallet" (`checkWithWallet`).

Each ask is a RequestStatusQuery for the request and, when the wallet named
the built transaction, a TxStatusQuery for it. An answer is read only when it
arrived over the pairing the request was sent over (`onRequestStatus`,
`onTxStatus`); any other is ignored, whatever it says.

| Answer | Note | Bill |
|---|---|---|
| RequestStatus 0 broadcast, 4 mined | cleared after the records are merged | recorded under its txid, as a broadcast result |
| RequestStatus 1 declined, 2 not built, 6 unknown | cleared | nothing recorded |
| the same, or a declined or not-built result, after an answer named a txid for the request | kept as built, not sent, with that txid, which is asked about | nothing recorded |
| RequestStatus 5 expired | cleared ("expired … it can no longer land", SPEC §14.3) | nothing recorded |
| RequestStatus 3 built, not sent | kept; its txid kept and asked about | nothing recorded |
| RequestStatus 7 waiting | unchanged, a result or txid already held included; the screen keeps its waiting words | nothing recorded |
| TxStatus mined | cleared after the records are merged | recorded under its txid |
| TxStatus expired, or absent | cleared | nothing recorded |
| TxStatus waiting, unread | kept | nothing recorded |

An answer that names no transaction after one that did contradicts a
transaction the wallet said it signed (CONNECT §6.4), so nothing is asked for
again on it: the note, a held swap send (§9) and a direct payment's row all
stay built, not sent (`BillBook._holdContradicted`, `ConnectController._take`).
Expired is not a contradiction and clears as above.

TxStatus is decided by splitz_host's `namedSendRefusal`, given the note with
the built txid (`PendingSend.sentAs`) and the state as `transactionStateOf`
maps it: absent is `null`, unread stays `unread` and never reads as absent
(CONNECT §6.5). `unsentClaimRefusal` is not used: its `own` list (every
transaction the wallet built since the note, with when it was created and
what it sent) and `stillSending` have no zeconnect answer, so RequestStatus
is mapped by the table above.

A note is cleared only by:

- a broadcast result, after its records are on the bill (`onResult`);
- a declined or not-built result for the request the note names, when no
  answer named a transaction for it (`onResult`; and
  `clearInterrupted` when that result arrived but the note could not then be
  removed — the answer is kept on the request link, `SendLink.answer`);
- an answer from the wallet in the table above, over the pairing the request
  was sent over;
- a transaction id the person reads from the wallet, recorded as this send
  (`recordInterrupted`);
- the paired session's own word that it never sent the request: one sealed
  over the pairing held now, with no answer, by a session state that was not
  saved before the app stopped (`ConnectController.sentRequest` false,
  CONNECT §3). A frame leaves only after a save that holds it, so no wallet
  received it. The screen says the send never reached the wallet and the
  person clears it ("It never reached your wallet: clear it",
  `clearInterrupted`, `BillBook.neverSent`); it is not asked about.

A person's word that nothing was sent never clears a note
(`clearInterrupted` refuses without one of those answers). SPEC §14.3
allows it only after checking the wallet's history, which this app reads
only through the answers above. A send from an earlier pairing, or to a
wallet without `queries`, with no such answer, stays blocked until the
person enters the transaction id.

### 6.2 Request code

After a request is sealed the app takes its request code from the session
(`Session.requestCode`, CONNECT §6.2.1) and keeps it on the tracked request
(`TrackedRequest.code`, `ConnectController.requestCodeOf`; for a request
restored at `open`, from the same session) and on the request link
(`SendLink.code`, stored). On the home screen each request is one row: an
icon, a status word ("Sent", "Declined", "Not sent", …) over the first payee,
and the total over the time it was sent (`TrackedRequest.totalZat`,
`sentAt`; neither is kept for a restored request, so its row shows the word
alone). A tap opens its details: each payment, the status sentence, the
wallet's reason, the txid and "Try again".

No screen shows the code. Showing it is a MAY on both sides (CONNECT
§6.2.1) and Vizor shows none, so a sentence asking the person to compare
it would name a code their wallet never displays. The person checks the
payees and amounts on the wallet's own approval screen. The code is still
taken and kept, so a later screen can show it beside a wallet that does.

A session restored from state written before request codes existed has no
code key; the core refuses (`ConnectErrorExceptionState`) and no code is
kept. Requests still go.

### 6.3 Opening the wallet

A wallet is not told that a request waits: it learns of one when it next
reads the mailbox (CONNECT §3 forbids a push per message). So while a
request waits, the bill screen and the request's details on the home screen
say "Open your wallet to approve it. Splitz is waiting for its answer."
(`waitingWords`), naming the wallet when this device can open it; a held
swap says the same of "the swap". A cancelled request and one past its end
time have words of their own (`pendingWords`, §6.4). Until the request is at
the mailbox the bill screen says "Sending to wallet…", or "Not sent — could not reach the
mailbox." (`BillBook.waitingPhase`), and does not ask for the wallet to be
opened.

While a request or a swap waits on the paired wallet, the bill screen
(beside the pending send and beside a held swap that has a request id) and
a waiting or built-not-sent request's details on the home screen show
"Open <wallet>" (`OpenWalletButton`, `ConnectController.openWallet`). It
brings the wallet to the front with its launcher activity
(`MainActivity.launchWallet`, `getLaunchIntentForPackage`), carrying
nothing: the request is already at the mailbox and the wallet shows it on
its own approval screen. "<wallet> isn't installed." or "Could not open
<wallet>." is shown when it does not open.

The button is shown only when all of these hold (`openableWallet`):

- the pairing's offer was handed to that wallet on this device ("Open in
  <wallet>", CONNECT §2.1; `noteHandoff`) and the wallet's hello gave the
  same `walletName`; this is kept with the pairing (`StoredSession.app`)
  and forgotten on disconnect. A pairing made by scanning the offer has
  none: its wallet may be on another device;
- the wallet is in the shipped registry (`walletRegistry`) and listed in the
  manifest's `<queries>` as a package;
- the platform is Android. iOS has no way to bring a wallet forward
  without an offer until the wallet handles a link for it; it shows no
  button.

### 6.4 How a request starts and ends

For a wallet whose hello set `lifecycle` (CONNECT §6.1, §6.7). A wallet
without it is asked as soon as the codes match here, takes no end time, and
is offered no cancel.

**Confirmed on the wallet first.** Matching codes on this device say nothing
of the wallet's screen. Until the session has opened a frame of the wallet's
(`SessionInfo.walletConfirmed`), or the pairing was completed by the wallet's
return (CONNECT §2.2, `StoredSession.returned`), the wallet card reads
"Waiting for <wallet> to confirm the connection"
(`ConnectController.awaitingWallet`) and every payment request is refused
(`requestRefusal`): a settle-up and a swap before the bill is closed or a
note written, a direct payment, and the seal itself. Their buttons are
disabled meanwhile. The PairingConfirmed event decides nothing by itself:
the core reports it as ignored after any other frame.

**End time.** A request carries `expires`:

| Request | Lifetime | Why |
|---|---|---|
| ZEC (`requestLifetime`) | 24 hours | its amount follows the bill's own rate (`setRate`), which no market price changes and which cannot be reset while the request is out |
| swap (`swapLifetime`) | 10 minutes, `LivePrices.liveFor` | the wallet quotes it against the market; a live price stands that long here |

A request past its end time is not unpaid: the wallet's clock decides, and
it may have begun to sign before. It stays pending and its note stays held
until result 1 or 2, or RequestStatus 1, 2, 5 or 6. The screen says "This
request is too old to approve now. Open your wallet so it can confirm that
nothing was sent."

**Cancel request** is shown beside a waiting settle-up, a waiting swap and in
a request's details (`CancelRequestButton`, `canCancel`). It queues a
RequestWithdraw and behind it a RequestStatusQuery, saved in one write with
the mark that the person cancelled (`cancelRequest`): a wallet that never
received the request answers only the question, with 6. The screen says
"Cancelling. Open your wallet to finish." and the debt is payable again only
after the wallet's answer. A cancel cannot be taken back.

A cancelled request the wallet had already paid is recorded as any broadcast
one, and a dialog over any screen says it was paid and must not be paid again
(`paidAnyway`), once more after a restart if it was not read. The settle-up's
further requests (§4.1) are not sent after a cancel. One the wallet had built
and not sent stays held as built, not sent.

The withdrawal, the question or its answer can be lost at the mailbox, so
each run asks once more about every unanswered request that was cancelled or
is past its end time (`_askAboutEnded`). A swap waiting inside its end time
is not asked about by itself.

**Disconnect** with a request that can be cancelled says what is lost: Splitz
never learns whether it was paid, and pairing again does not bring the answer
back. It offers "Keep connected", "Disconnect anyway" and "Cancel the payment
first", which cancels and stays connected for the answer. The session is
revoked only by "Disconnect anyway".

### 6.5 When the wallet disconnects

The wallet's Revoke can be read before frames it sent earlier (CONNECT §5.4,
`RevokeBehind`), for the previous or the current epoch. A payment result among
them would be lost with the session, so the app first reads the next 65 ids
of the current epoch (`behindWindow`) and those of stored keys, except the
Revoke's own, acts on what opens, and repeats after a round in which a frame
opened. Then it accepts the Revoke and deletes the session
(`_readBehindRevoke`).

From the first read of the Revoke nothing is sent and every request, question
and cancel is refused (`walletLeaving`); home says "The wallet disconnected.
Splitz is reading its last answers." The Revoke stays in the saved inbox
(`StoredSession.inbox`), so a run that stopped, a mailbox out of reach or an
answer that could not be saved continues at the next poll or start. A request
whose answer was not among those frames keeps its note, as unknown (§6).

Tests for §6.4 and §6.5: `test/request_lifecycle_test.dart`, through the real
core and mailbox.

## 7. Withholding and withdrawal

A debt with an unconfirmed payment from this payer is withheld from the
request whole (SPEC §14.4), by splitz_core's `withholdings` inside
`obligationFor`, and shown as awaiting confirmation.

**Withdrawal of my own record** (SPEC §14.4 last paragraph,
`BillBook.withdrawOwnPayment`). For a `shieldedZec` record this device wrote,
naming a transaction, not confirmed, the bill screen offers "Check with
wallet" (a TxStatusQuery). The withdrawal (`voidEntry` of the record's entry,
signed) is offered and written only when, decided against the bill as it
folds at that moment (SPEC §14.7, "decided when the withdrawal is
written"):

- the transaction went out over the pairing held now (`zeconnect_tx/<txid>`,
  written when it was recorded from a wallet answer or from a txid the person
  entered for a linked send): only that wallet's history can say it never
  left;
- that wallet answered within `answerFreshFor` (two minutes); and
- splitz_host's `ownPaymentWithdrawalRefusal` admits it: expired, or absent
  from a history the wallet read. Mined, waiting and unread are refused.

A confirmed record is never withdrawn (SPEC §14.7). A record from an earlier
pairing, or written before pairings were named, is not withdrawn from here,
and its debt stays withheld.

## 8. Payee confirmation

Every payment this device may confirm and has not (`awaitingConfirmationFor`)
is listed under "Payments to confirm", each with the participant the
confirmation is written as (`confirmerFor`, `PayeeLine.confirmer`), SPEC
§14.2's payee facts — the ZEC it says was sent, the rate it was priced at and
its transaction reference, each or "not stated"; a `cash` record carries none
and the screen says so instead — and SPEC §14.7's concerns
(`concernsBeforeConfirming`). `test/bill_ui_test.dart` runs splitz_host's
`checkPayeeReview` against the screen's text for a payment to this device,
one to somebody added by hand, and a cash record.

A record that names a transaction or swap which a payment on another bill of
this device names too, or another payment to the same person on this bill, says
so before it can be confirmed, with the other bills' names
(`BillBook.sharedReferenceWords`; ids compared by `txidKey`, confirmed
payments included). It is a warning: one transaction can pay shares on two
bills. A payment on the same bill to somebody else is not mentioned, because
a settle-up pays everyone on a bill in one transaction.

Confirming writes `confirmPayment` with `recipientConfirmed` (SPEC §10.5)
carrying the record's digest as the screen showed it
(`BillBook.confirmReceived`), as `confirmerFor` answers:

- **To this device's participant:** written as it, signed. The button reads
  "I received it".
- **To somebody added by hand, on a bill this device created:** written as
  this device's participant, signed (SPEC §10.5, §14.11: "A payment to the
  added name is confirmed by the creator … authored as the creator and
  signed"). One written as that person is anybody's, and the verifying fold
  sets it aside. This includes a payment this
  device made to them through the wallet. The screen names who it confirms
  for and says the creator vouches for it, and the button reads "Confirm for
  <name>".

It is refused when the record's digest changed since it was shown, when the
confirmer differs from the one the screen named, when it is already
confirmed, when `confirmerFor` names nobody — not the payee, and not the
creator confirming for a payee who states no key and has bound none — and
when the fold refuses the author (`unauthorized_confirmation`). After it,
the fold discharges the debt.

### 8.1 A payment made to this device outside the app

"Somebody paid you outside the app" records that a person added by hand paid
this device's participant an amount in the bill's currency, from their own
wallet (`shieldedZec`, with an optional 64-hex transaction id as
`reference`) or in cash (`cash`, no reference) (`BillBook.recordReceived`).
It is written as that person, unsigned, through `HostAs`:

- SPEC §10.8: "a `recordPayment` entry MUST be authored by the payment's
  `from` or its `to`". splitz_core's `recordPayment` builder writes `from`
  as its author, so the record is authored by the payer.
- SPEC §10.7: "An unbound identity is admitted unverified … a participant
  somebody else added, who has no key". So the payer must state no key and
  be bound to none (`BillView.canRecordFrom`); anybody else is refused and
  writes their own record.
- SPEC §14.9: a record of a payment is written only on a closed bill. On a
  bill this device created, the close and the record are one write
  ("Close bill and record it"); anybody else is refused with
  `bill_not_closed` while the bill is open.

The record is a claim (SPEC §10.5). It then appears under "Payments to
confirm" as a payment to this device and settles once confirmed there.
A swap is not offered here: a payment to this device by a swap is recorded
by its payer (§9).

`test/bill_book_test.dart` and `test/bill_settle_test.dart` show the fold
reaching zero from splitz_core's `netBalances` and `settleBill`: a bill paid
to two added people through the wallet and confirmed by the creator as each,
and a bill an added person paid this device, by wallet and in cash, then
confirmed.

### 8.2 What this device's wallet saw arrive

For a `shieldedZec` record to this device's own participant naming a
transaction, the review offers "Ask your wallet whether it arrived" (a
TxStatusQuery) and then shows `BillBook.arrivalWords`, from the latest answer
over the pairing held now:

- received — mined, not expired, `received_zat` above zero, as splitz_core's
  `receivedTransactions` reads a `HistoryTransaction` built from the answer:
  "Your wallet received X ZEC in tx … (mined at height H)", then what
  splitz_core's `arrivalsFor`, across every bill on the device, makes of the
  record (covers it, short, states no ZEC, disputed, underpriced). Memos are
  not read over zeconnect (CONNECT §8), so `IncomingTransaction.memos` is
  null and none decides;
- otherwise: not seen (absent), could not read (unread), not yet mined
  (waiting), expired, or brought nothing.

Confirming is still the person's tap ("I received it"). The tap writes
`walletReceived` when this device is the payee and the latest answer over the
pairing held now makes the record `arrived` in `arrivalsFor` (it covers what
the record states); otherwise `recipientConfirmed` (`BillBook.confirmReceived`,
`_walletCovers`). A record stating zatoshi reaches this device from its payer's
own device, through sync (§10). A payment the creator confirms for somebody
added by hand is not looked up: this device's wallet is not theirs.

## 9. USDC and cash

**Payouts (SPEC §9.1).** Somebody added by hand is paid in one of three
ways, picked on the new-bill form and on the bill (`PayoutPicker`,
`askPayout`): a Unified Address with an Orchard receiver (`zec`, also
written as `payTo`),
USDC on a chain (`swap`, asset `USDC`), or `cash`. `BillBook.setPayout`
writes the new payout first and every payout it does not replace after it
(`rankedPayouts`); `checkedPayout` refuses a `zec` payout with no address, a
`swap` payout in another asset, with no chain, or with an address that is
empty or holds white space. A `zec` address typed on this device (creating
a bill, setting an address, joining) is refused unless `checkPayee` reads it
as shielded on the paired wallet's network, or the app's network while none
is paired, with Orchard receivers taken, and it carries an Orchard receiver
(SPEC §8.6 `payable`; a Sapling address is refused since NU8, ZIP 219): the
check a settle-up applies, made where the address is typed. On the person's own chip, when the paired
wallet declared `access` (zeconnect ACCESS §1), the `zec` field also
offers an address from the wallet (`ConnectController.askAddress`): an
AccessRequest for the `address` module, approved in the wallet, then an
AddressQuery; the wallet's answer fills the field, which is then checked
and saved as a typed one. The address is the pairing's own, given to no
other app (ACCESS §4), and is kept in memory only; a later run asks
again, with no approval screen while the module stays granted. A wallet
that declines leaves the field as it was and says so; a withdrawal in the
wallet forgets the address. An address a peer's entry carries is not
checked at entry; a settle-up reports it as `bad_address`. The chains offered are a fixed list in the app
(`usdcChains`, lib/ui/payouts.dart): those NEAR Intents' 1Click token list
names USDC on exactly once (`test/swap_fixtures.dart`; `test/swap_test.dart`
holds the list to it). Splitz asks no provider for it. Nothing checks a USDC
address's shape: the payer's wallet and its provider refuse one they cannot
read before anything is sent. The new-bill form
asks this device's own participant for a name only; it declares a payout
later, from "(you)" on the bill, in any of the three ways (below,
"This device's own address").

**Lanes.** The first payout decides (`laneFor`). A `swap` or `cash`
recipient is reported `payout_not_zec` by the obligation and gets its own
row on the settle screen (`BillView.swapsToPay`, `cashToPay`) instead of an
unpayable notice; the request carries everybody paid in ZEC (§4).

**Swaps are the wallet's (SWAP §2).** Splitz contacts no swap
provider: no quote, no deposit address, no status. A "You → Bob" row
reading "In USDC on Base, by a swap from ZEC" opens `SwapSheet`. With no
wallet paired, the sheet says paying in USDC needs a connected wallet that
swaps and offers "Connect a wallet", which starts pairing and returns to
home; the settle screen's foot offers the same while anything is owed in
ZEC or USDC (§4.2). With a paired wallet that did not declare `swaps`
(`ConnectController.takesSwaps`) the sheet says Bob can be asked to be paid
in ZEC or cash instead, and offers nothing else. With one it offers
"Send with <wallet>" (`BillBook.swapThroughWallet`):

1. Refused while a send from the bill is unresolved; closes the bill first
   when this device created it (§14.9). The request asks for exactly the
   debt at the bill's rate in zatoshi (`fiatToZatoshi`, rounded up), the payout's asset, chain and address, and the payee's name
   as its label, and to a wallet with `lifecycle` the end time (§6.4) and,
   for a bill in USD, the debt in USDC (`owed`, `usdcOwed`: one USDC for each
   dollar). A bill in another currency has no dollar figure and sends none.
   The wallet chooses the provider, takes the quote, pays the
   deposit and holds the refund; it shows the quote and deposit address on
   its own approval screen. The sheet says the deposit and the payout are
   each public on their chain, and shows the ZEC the wallet is asked for, the
   rate it is priced at and the rate's warnings (§14.2). The sheet reads the
   line as the book asks for it now (`SwapSheet._line`), so what a sync
   changed while it was open is what is shown; a debt, payout, rate or ZEC
   amount that differs from the shown line at the send is refused
   (`OtherLaneLine.sameAs`).
2. A `SwapSend` is stored before the request is sealed and holds the bill,
   a ZEC settle-up and a cash record included
   (`_refuseWhileSending`, `_settleUp`) until the wallet's answer resolves it, so a
   deposit the wallet sends always has a record of the debt it settles. One
   that was stored without its request id, or that will not read, reads as
   interrupted; the person clears it ("It was not sent", `clearSwapSend`)
   after checking the wallet. So may they a send over a pairing this device
   no longer holds, once the saved pairing was read
   (`ConnectController.pairingKnown`; before that, or when it cannot be read,
   the screen says so and offers no clearing, `pairingUnread`), one the wallet named a transaction for and then said it
   never built or received, or one the wallet answered broadcast without
   naming its deposit: no answer can then resolve it. A send waiting on the
   current pairing, or built and not sent on it, is resolved only by the
   wallet's answer (`swapSendClearable`). It can be cancelled (§6.4).
3. The answer (`BillBook.onSwapResult`): broadcast writes a `swap` payment
   under the wallet's `reference`, or its deposit address when the reference
   is empty, followed by `:` and the request id, with the zatoshi asked for,
   the bill's rate at the send and `swapRecordNote`, and clears the send. A
   reference the wallet repeats on another request gets its own record; a
   send already recorded under its id is cleared without another. A bill
   that does not take the record (its creator took the payer or the payee
   off it, §10.8, or its log will not read here) keeps the send as refused,
   with everything the record needs: the settle screen says the wallet sent
   it and why it is not on the bill, each sync tries the record again before
   it pushes, and the person can forget it after a dialog. The wallet's
   later answers are read meanwhile; a settle-up whose bill will not read is
   held the same way, as a transaction the wallet is asked about. Declined
   and not built clear it, so the debt stays owed, unless the wallet named
   its transaction before (step 4). Built, not sent keeps it with the
   deposit the wallet named. A wallet that ends the pairing in doubt names
   its provider and deposit `unknown` (SWAP §2): the screen says the swap may
   have been sent, and the person clears it after checking the wallet. When the wallet's `quoted` is less than `owed`,
   the payment and a held swap say so: "Your wallet's quote delivers 9.98 of
   the 10.00 USDC owed, 0.02 less." (`WalletQuote.shortBy`, on the decimal
   digits). It is this device's note, stored before the record is written and
   removed when the record is withdrawn; the shared record does not carry it.
4. A built-not-sent send is asked about (`checkSwapWithWallet`, CONNECT
   §6.4) over the pairing it went out over, automatically when the wallet
   answers queries: broadcast or mined records it when the deposit is known,
   from the result or from the swap details a status answer repeats when the
   result was lost (SWAP §2; the first received are kept);
   without the deposit it stays held for the person; declined, not built and
   unknown clear it, unless the wallet named its transaction before (CONNECT
   §6.4), which leaves it held for the person; expired clears it. A send
   still waiting for its answer is not asked about automatically until it is
   cancelled or past its end time (§6.4): a request
   still in the mailbox would be answered unknown and then refused (CONNECT
   §6.4 state 6).

Tests: `test/swap_wallet_test.dart`, through the real core and mailbox.

5. A swap the wallet later shows failed (the provider refunded the ZEC) is
   withdrawn on the person's word: "My wallet says the swap failed" beside
   the unconfirmed record, after a dialog saying the payee is owed again
   and may be paid twice if it did arrive (`BillBook.withdrawOwnSwap`, a
   `voidEntry`, §10.8). Refused for a confirmed record, a record this
   device did not write or is not the payer of, any method but `swap`, and
   when the relay cannot be read first (§10). Splitz cannot check the
   claim: it asks no provider.

Overrides:

- CONNECT §6.2 rule 1 / §4 "Shielded only": the deposit is a transparent
  output. It never goes through a zeconnect payment request, which refuses
  it; only a wallet that declared `swaps` is asked to run the swap (SWAP §2,
  above), and no Zcash address is sent.
- SPEC §15.7's quote and status steps are the wallet's, not this app's.
- SPEC §14.10, one transaction for a request and a swap: not offered; the
  deposit cannot join a zeconnect payment request, and a swap through the
  wallet is its own request, so the public deposit never shares a
  transaction with the shielded payees.

The payee's confirmation of a `swap` record shows the provider's reference
as "Swap reference", says it is not a Zcash transaction, and offers no
wallet lookup (SPEC §15.7). `test/swap_wallet_test.dart` holds it to
`checkPayeeReview`.

**Cash.** For a recipient whose first payout is cash, "I paid in cash"
(`BillBook.recordCash`) writes a `cash` payment of the debt after the
person confirms a dialog saying nothing on chain backs it. Refused while a
send from the bill is unresolved; closes the bill first when this device
created it and refuses `bill_not_closed` otherwise. A second tap is
refused: the debt is held for confirmation.

Tests: `test/swap_test.dart` (payouts, rate warnings, cash, the chain
list against 1Click's captured token list in `test/swap_fixtures.dart`),
`test/swap_wallet_test.dart` (the wallet swap and its withdrawal) and
`test/swap_ui_test.dart` (screens).

## 10. Sharing and sync

**Sharing (SPEC §11).** "Share bill" on a bill (`ShareBillScreen`,
`BillBook.shareBill`) makes the bill's key on first use (`SplitsKeys`,
stored in `KeychainSecrets`) and shows one code: the whole bill as a
`splitz1:` scan when it fits §11.2's cap, otherwise the §11.1 invite, which
brings the bill only through the relay. Without a relay, a bill past the cap
is refused. The screen says that whoever sees the code holds the bill for
good (§11.1: an invite is a bearer credential).

**Joining.** "Join a bill" on the bills list (`JoinBillScreen`,
`BillBook.joinScanned`) takes a code, scanned with the camera or pasted, a
name and, optionally, a Unified Address with an Orchard receiver. `payTo` is
optional (SPEC §9.1): somebody who joins without one is on the bill, the
others see "no address on this bill yet" beside what they owe them, and the
bill tells this person so (`BillView.noWayToBePaid`) until they set an
address, USDC or cash from "(you)" (below, "This device's own address"). An
address that is typed is checked as any other (§9).
The key is stored first (a second, different key for a held bill is
refused, §9.4), the bill comes from the scan or a pull, and a signed
`joinBill` with this device's identity key is written unless the fold already
binds this device's id (`joinedAsMe`, SPEC §10.7: an unsigned record planted
under this id does not count, and the signed join sets it aside). An invite
with no relay is refused before anything is stored. A join of a bill new to
this device that is refused after its key was stored (not on the relay yet,
a key that opens nothing there, a scan whose log has no start) takes back
the key and every entry it merged, so a forged code cannot turn the real
one away. A key that opens nothing on the relay is named as such. "Scan"
(`scanJoinCode`) opens flutter_zxing's camera scanner, which decodes frames on
the device with zxing-cpp and sends nothing; its text fills the code field as
a paste does. Without a camera the scanner says so and the code is pasted.
The answer code on the share screen is still pasted. A bill joined from a whole-bill scan
keeps the scan's entry ids (`scanned_from/`), so "Show your answer again" in
the bill's menu (`BillBook.joinedByScan`, `answerFor`) shows the answer
after the first screen is closed or the app restarts.

**This device's own address.** Tapping "(you)" among a bill's people sets
where this device is paid on it: a signed `joinBill` with its identity key
(`setPayout` for this device's own id), since a bound participant's record
changes only by an entry they sign (SPEC §10.7). Anybody else's bound record
is theirs to change.

**Relay.** `--dart-define=SPLITZ_BILL_RELAY=<origin>` names it
(`chooseBillRelay`); none named means no sync. A non-debug build takes only
https. Both calls go through `route` (§2), so over Tor in release, and are
retried on a connection failure (a fetch changes nothing; a push is
idempotent, §15.5). The servers are in `protocol/tools/relay`: `server.py`
for local runs, and the Cloudflare Worker `cloudflare/src/index.js`
(configured in `cloudflare/wrangler.toml`), deployed at
`https://splitz-bill-relay.splitzbills.workers.dev` [deployment]. A push
without work is refused with 428 (`LEGACY_UNSTAMPED = "0"`).
`cloudflare/test.sh` holds the Worker to `server.py`'s answers through
`protocol/splitz_host/test/relay_origin_test.dart`, and runs that test
against a deployed origin given in `SPLITZ_RELAY_ORIGIN`.

**Schedule (SPEC §15.5).** Only a bill holding a key is synced: a bill never
shared never reaches the relay. `startSync` runs `syncAll` every
`relaySyncSeconds` (30) while the app runs: it pulls every shared bill, then
pushes each, leaving out what its pull showed the channel holds. When the
app is hidden, `pushAll` pushes every shared bill. The bills list shows the
last sync time or why it failed (`syncWords`).

**Pull before a write that moves money.** A send (`_settleOnce`, covering
every request of a split run) and a swap through the wallet pull first and
go ahead when the relay cannot be read. A withdrawal of this device's own
record (`withdrawOwnPayment`, `withdrawOwnSwap`) is refused then,
and while the keychain is locked.

**A name added by hand who has since joined (SPEC §14.11).** On an open
bill holding a name the creator added and somebody who joined as themselves,
the creator's bill menu offers "A name you added has joined" (`MergeScreen`).
It shows `planMerge`'s plan (whose share moves, or what holds it back) and
writes it with `removalEntries`, signed, in one write (`BillBook.merge`),
only while the bill still plans what was shown (`RemovalPlan.sameAs`).
Anybody but the creator, and a merge of somebody who joined with a key, is
refused.

**Answer scan (SPEC §11.2 `splitzd1:`).** A device that joined from a
whole-bill scan shows an answer code (`AnswerScreen`, `BillBook.answerFor`):
the entries the sharer has not seen, its join among them. The sharer pastes
it under "Their answer" on the share screen (`BillBook.takeAnswer`), refused
for a bill this device never shared, for anything but an answer, and for an
answer whose signed join does not bind its participant when folded into
this bill (the join's signature covers its bill id, §10.6): another bill's
answer. With no
relay, these two scans are how a bill goes both ways.

## 11. splitz_host and splitz_core APIs

Used by the app:

- identity and storage: `SplitsKeys`, `SplitsSigner`, `BillStore`,
  `PendingSends`, `PendingSend`, `SendEnded`, `Unrecordable`;
- fold and entries: `foldVerified`, `WalletBillHost`, `HostAs`,
  `addPersonEntry`, `rankedPayouts`, `SplitDraft`, splitz_core's `BillLog`,
  `createBill`, `joinBill`, `addExpense`, `setRate`, `recordPayment`,
  `confirmPayment`, `closeFor`, `reopenFor`, `settleRefusal`,
  `expenseRefusal`;
- money: `parseAmountIn`, `currencyExponent`, `iso4217Exponents`,
  `maxMinorUnitsPerZec`, `rateFigure`, `renderAmount`, `shortForm`;
- settling: `obligationFor`, `PendingSends.recordsFor`;
- swaps and cash (§9): `laneFor`, `rankedPayouts`, `fiatToZatoshi`,
  `swapRecordNote`;
- rates: `CoinbaseZecPrices`, `BinanceZecPrices`, `AgreeingZecPrices`,
  `creatorRateMissing`, `rateFarFromLive`, `ratePercentOff`,
  `rateWarningPercent`;
- payee: `awaitingConfirmationFor`, `confirmerFor`,
  `concernsBeforeConfirming`, `receivedTransactions`, `HistoryTransaction`,
  `arrivalsFor`, `Arrivals.covering`, `txidKey`;
- the wallet's answers: `namedSendRefusal`, `ownPaymentWithdrawalRefusal`,
  `TransactionState`, `PendingSend.sentAs`, splitz_core's `voidEntry`;
- tests: `checkPayerReview`, `checkPayeeReview`.

Not usable without wallet state the app cannot read:

| API | Needs |
|---|---|
| `sendReviewedPaymentRequest` | the wallet's proposal and fee |
| `checkProposal` | the wallet's reading of the request |
| `unsentClaimRefusal` | `own`: every transaction the wallet built since the note, with `created` and `sent`; and `stillSending`. Neither is a zeconnect answer |
| `combinedSend` | a deposit in the same transaction as a zeconnect request |

## Needed from zeconnect

Delivered in zeconnect 59dcfec and used here: `WalletHello.maxPayments`
and the `TooManyPayments` refusal (§6.1, §6.2 rule 10), `Session.requestCode`
(§6.2.1), `Session.startRekey(now)` (§5.3, the re-sent offer).

Delivered in zeconnect 7e5ea76 and used here: `RequestStatusQuery` and
`TxStatusQuery` (§6, §7, §8.2), txid byte order (§6), exact outputs (§4,
§5), labels (§4), `check_payee` in the binding (§4).

1. **A stable session identity in `SessionInfo`.** The app names each
   pairing itself (`StoredSession.sessionId`); a name from the binding would
   let a wallet and an app agree on which pairing an answer belongs to.
2. **Received transactions without a txid in hand.** TxStatus answers only
   for txids the app names, so a payment recorded with no reference, or never
   recorded, cannot be found arriving.
