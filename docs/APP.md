# Splitz app — the keyless host

What the Splitz app (`app/`) does and what it guarantees. To build it for
testnet, go to [Testnet build](#testnet-build).

The app follows two other documents:

- **SPEC §n**: the Splitz Bill Protocol, `protocol/SPEC.md`.
- **CONNECT §n**, **SWAP §n**, **ACCESS §n**: the zeconnect protocol, in
  `docs/` of the zeconnect repository.

A sentence that starts "Differs from" names a rule of those documents that this app
does not follow, and what it does instead.

## 0. Scope and mapping

SPEC §14 and §15 speak of a "host" and a "wallet":

| SPEC role | Here |
|---|---|
| host | this app: identity, bills, rates, review screens |
| wallet | the paired wallet, over zeconnect: builds, signs and sends transactions, sets the fee, keeps the history |

The app cannot pay by itself. It asks the paired wallet to pay (CONNECT §6.2) and
reads the wallet's answer (CONNECT §6.3).

Main code, in `app/lib/src/`: `bills/bill_book.dart` (bills and payments) and
`connect/controller.dart` (the wallet connection).

## 1. What the app holds

**Never holds:** a seed phrase, a spending key, a viewing key, a Zcash note, a
transaction history or a fee. None of these crosses zeconnect.

**In the platform keychain** (iOS Keychain, Android Keystore):

- The seed of the Ed25519 key that signs your bill entries. Your participant id
  comes from it.
- The key that encrypts the bills on this device.
- The key of each shared bill.
- The zeconnect session, a random name for the pairing, and the end time and
  cancel mark of each unanswered request. They are deleted when either side
  disconnects.

**In files, encrypted with the key above:**

- The bills.
- A note for each payment that is not settled yet (§6), its request and its
  request code.
- The rest of a settle-up that takes several requests (§4.1).
- Swaps waiting for the wallet, and any wallet quote that was less than the debt
  (§9).
- Which pairing each recorded transaction went out over.
- The last 100 direct payments (§4).

File names are not encrypted. They contain bill ids, transaction ids
and swap references.

**In memory only:** the latest live prices, the wallet's latest answers about
transactions, and the address the wallet gave you (§9).

**Backup.** There is none. Android backup is off, and on iOS the bills are kept
out of backups.

**If a key is lost:**

- The app never makes a new key while bills are stored.
- Without the encryption key, no bill opens until the key comes back. The app
  offers to erase those bills and asks first. Erased bills cannot be brought back.
- Without the identity seed, the app does not load the bills.

**After a reinstall on iOS.** The keychain survives an uninstall and the files do
not. An app that starts with no files deletes its old keychain items first.

**On screen:**

- Android: profile and release builds block screenshots, screen recording and
  the recents preview. Debug builds do not.
- iOS: the app covers its window in the app switcher and while the screen is
  recorded or shared. iOS cannot block a screenshot of the open app.

### Testnet build

An Android app for test coins. It installs beside the mainnet app as "Splitz
Testnet" (`app.splitz.splitz_app.testnet`) and marks every screen TESTNET.

1. Set up the tools and clone zeconnect beside this repository, as
   [BUILDING.md](BUILDING.md) says.
2. Create a signing key and `app/android/key.properties`
   ([Release signing](#release-signing)).
3. Build the native library and its Dart bindings, in `app/`:

   ```
   PROFILE=release tool/native.sh dart
   PROFILE=release tool/native.sh android
   ```

4. Build the app:

   ```
   SPLITZ_NETWORK=test \
   SPLITZ_TEST_WALLET_CERT=<certificate SHA-256> \
   SPLITZ_RELAY=https://<mailbox> \
   SPLITZ_OHTTP_RELAY=https://<relay>/ \
   SPLITZ_KEYS_HASH=<keys_hash> \
   tool/release.sh apk
   ```

| Setting | Value |
|---|---|
| `SPLITZ_TEST_WALLET_CERT` | SHA-256 of the certificate that signs your test wallet: 64 lower-case hex digits. `apksigner verify --print-certs <wallet.apk>` prints it. |
| `SPLITZ_RELAY` | your zeconnect mailbox: `https`, no path |
| `SPLITZ_OHTTP_RELAY` | the Oblivious HTTP relay in front of that mailbox: `https` |
| `SPLITZ_KEYS_HASH` | the `keys_hash` line the mailbox prints at start |
| `SPLITZ_BILL_RELAY` | optional: the bill relay (§10); without it bills do not sync |

- The app offers one wallet: the package `io.github.zeconnect.testwallet`,
  signed with the certificate you named. Any other signer is refused.
- It refuses a wallet that is not on testnet, before it shows a code.
- Everything else is as in a mainnet release.

### Release signing

A release build is signed only with the key named in
`app/android/key.properties`. Without that file the build stops. Git ignores the
file; never commit it.

1. Make the upload key once. Keep it outside the repository, with a backup:

   ```
   keytool -genkeypair -v -keystore ~/splitz-upload.jks -storetype PKCS12 \
     -keyalg RSA -keysize 4096 -validity 10000 -alias upload
   ```

2. Write `app/android/key.properties`. A PKCS12 keystore has one password, so
   both password lines are the same:

   ```
   storeFile=/Users/<you>/splitz-upload.jks
   storePassword=<store password>
   keyAlias=upload
   keyPassword=<store password>
   ```

3. For Google Play, build with `tool/release.sh appbundle` and register the key
   with Play App Signing. Google then keeps the key that signs what users
   install.
4. Check who signed it: `apksigner verify --print-certs <apk>` or
   `keytool -printcert -jarfile <aab>`.

## 2. Network route

**Who the app talks to.** Nothing else leaves the device:

| Server | For | Path in a release build |
|---|---|---|
| zeconnect mailbox | the wallet session | Oblivious HTTP relay, over Tor |
| bill relay | shared bills (§10) | Tor |
| Coinbase and Binance | live prices (§3) | Tor |

The Oblivious HTTP relay must be run by somebody other than the mailbox's operator
(CONNECT §3).

The app never contacts a swap provider. The wallet does that (§9).

**Tor:**

- Every build except a debug build sends everything over Tor. No setting turns it
  off. Until Tor is ready, requests wait; they are never sent directly.
- A debug build sends directly, without Tor.
- Each server has its own Tor circuit, and so does each shared bill.
- Tor takes only `https`, with bodies up to 16 MiB, and follows no redirect.
- Tor keeps its files in `tor/` in the app's support directory.
- Tor is Arti (arti-client 0.48.0), built into the app's one native library,
  `splitz_native` (`app/native`), with zeconnect. Its licences and accepted
  advisories are in `app/native/deny.toml`.

Differs from SPEC §15.5, "Relay traffic takes the wallet's route": the wallet is
another app, so this app uses its own Tor route.

**Settings**, as `--dart-define`:

- `SPLITZ_RELAY`, `SPLITZ_OHTTP_RELAY` and `SPLITZ_KEYS_HASH`: the mailbox, its
  relay (CONNECT §3) and its key hash, as in [Testnet build](#testnet-build).
- Every build needs the hash. The app uses the mailbox's encryption key only if it
  matches.
- In a debug build the two addresses default to your computer, ports 8787 and
  8788.
- A release build has no defaults. It stops at start if one is missing, or if the
  mailbox, the relay or a price source is not `https`.
- `SPLITZ_OFFER_RELAY` and `SPLITZ_OFFER_OHTTP_RELAY`, debug builds only: other
  addresses for the wallet to use.
- `SPLITZ_COINBASE` and `SPLITZ_BINANCE`: optional price proxies that speak the
  same API.

**Time limit.** One try gets 15 seconds. A failed connection is tried up to 3
times; a second timeout is final. At start the app waits for Tor first.

**How often the app reads the mailbox** (CONNECT §5.2). Each read costs 9511
bytes, whether or not a message is there:

| When | Interval |
|---|---|
| pairing, or a message waits to be sent | 2 s |
| for 120 s after a message, a pairing, or the app opening or coming to the front | 2 s |
| otherwise | 5 s |

- A normal read takes the next message slot. Every 60 s the app reads the next 4
  slots, so up to 3 lost messages in a row do not block it. At start and every
  30 minutes it reads every slot the session can open.
- An idle hour costs 1022 reads, 9.7 MB. It costs twice that while the keys from
  before the last key change are kept.

**Pairing with a wallet on the same phone** (CONNECT §2.1, §2.2):

- The app shows no pairing QR code. You pick a wallet on this phone from a
  built-in list.
- On Android the offer goes only to an app signed with a certificate in that
  list.
- **Limit:** the mainnet release can connect to no wallet yet. Its list holds only
  Vizor, and Splitz offers it no pairing until its Android certificate and its iOS
  link are confirmed.
- There are two ways to confirm:
  - **One tap:** you approve in the wallet and it returns to Splitz. This needs
    Android 14 or later and a wallet that supports it. You have 120 seconds to
    approve.
  - **Codes:** both apps show a code and you compare them. The offer to the
    wallet lasts 300 seconds. "The codes match" works only after it has been
    visible for 0.8 seconds, so a stray tap does not confirm.
- One tap on iOS is off in release builds until a device has been seen to open the
  return link, `https://splitz.fyi/zeconnect/return`, in the app. An iOS release
  compares codes. `app/links/worker.mjs` serves the file iOS needs for that link.
- During one tap the two apps take turns in front. If the wallet cannot be
  opened, the pairing ends.
- From Android 15 an app in the background loses the network after a few seconds.
  So a foreground service runs while the wallet is open, for at most 3 minutes.
  Its notification does not name the wallet on a locked screen. The app does not
  ask for the notification permission.
- If a wallet approves a connection that Splitz is not waiting for, the app says
  so and asks you to remove that connection in the wallet. Such an approval never
  confirms or ends a pairing in progress.

## 3. Bills and rates

**Currency.** A bill is in one ISO 4217 currency, never in ZEC. A new bill starts
in USD. A code Splitz does not know is refused.

**Amounts.** No amount is ever a floating-point number. ZEC amounts are rounded
up to the next zatoshi (SPEC §7.1).

**Rate.** In this app only the bill's creator sets its rate:

- when the bill is created, from the live price, if there is one;
- later with "Use the live price", if the bill has no rate from the creator;
- or by typing it.

The rate cannot change while a payment from the bill is unresolved. A bill
without a rate cannot be settled, and the Settle up screen says so.

**Live price:**

- USD uses Coinbase and Binance, which must agree (SPEC §15.6). Every other
  currency uses Coinbase alone.
- A price is live for 10 minutes. After that it is not used or compared with a
  rate. SPEC sets no limit.
- The app reads prices at start, on the home screen once they are too old, and
  when you tap "Prices unavailable".
- After a failed read, those currencies have no price. The app shows the failure
  and does not try again by itself.

**Price privacy.** Every read asks both sources the same two questions, whatever
your bills use. The requests do not show a bill's currency. Creating, pricing and
settling a bill make no request.

## 4. Building a request

When you settle up, the app:

1. works out again what you owe. If that differs from what you reviewed, it stops
   and asks you to check the amounts;
2. closes the bill, if it is open and you created it. If somebody else created
   it, you wait until they close it;
3. sends the wallet one request that pays everyone you owe in ZEC.

The wallet pays exactly those people in one transaction, or refuses the whole
request (CONNECT §6.2 rule 9). A request to several people is never sent as a
`zcash:` link.

**Label.** Each payment carries the person's name, for the wallet's screen.
Control and text-direction characters are removed and the name is cut to 96
bytes.

**Addresses.** The app pays a Unified Address with an Orchard receiver, or a
transparent P2PKH or P2SH address, on the wallet's network. It pays no Sapling
address (ZIP 219) and no TEX address.

- **A transparent address is a choice.** Where one is typed, the app says that
  payments to it are public, and takes it only once "Use it anyway" is ticked. The
  tick holds for that address alone.
- **Shielded first.** A person who gives both is paid at the shielded one
  (SPEC §9.1).
- **Before paying,** the settle screen marks each transparent payment as public
  (SPEC §14.2), and the wallet marks it again on its approval screen (CONNECT §6.2
  rule 13).

- A person with any other address, or none, is left out. The app says why. The debt
  stays owed and everybody else is paid.
- The app says who can fix it: the person, with another address, or you, with
  another or updated wallet.
- A wallet that has not declared `nu63` (CONNECT §6.2 rule 7) can pay only
  transparent addresses.
- If nobody can be paid, nothing is sent.
- zeconnect checks every address again. If one fails, nothing is sent.

**No memo.** Differs from SPEC §8.5, "Each output to an address that can receive a
memo … carries one": the request carries no memo. The app matches a payment to
its bill by the request and the transaction id.

**Direct payments.** "Pay addresses directly" on the home screen asks the wallet
to pay addresses you type, under the same address rules. They are on no bill.

### 4.1 A wallet's payment limit

Some wallets take fewer payments per request than you owe. Then the app sends
several requests, one after the other:

- A wallet that cannot pay several people at once gets one payment per request. A
  wallet that declares a limit gets at most that many (CONNECT §6.2 rules 4 and
  10).
- Each request is its own transaction. Payments go in the order of the review
  screen.
- The next request is sent only after the wallet answers that it sent the one
  before, over the same pairing, and only if the bill still asks for exactly the
  rest.
- Anything else ends the settle-up: you cancel, the wallet declines or does not
  build a payment, the bill changes, or the app had to ask what happened (§6.1).
  Whoever was not paid is still owed. Settle up again to pay them.

Differs from SPEC §7.3, "One payer's obligation is one transaction with one
output per recipient".

### 4.2 Without a paired wallet

- The Settle up screen lists whom you would pay. Its button is "Connect Zcash
  wallet". Nothing is written to the bill.
- Until a wallet is paired, addresses are checked against mainnet, or testnet in
  a debug or testnet build. Once one is paired, its own rules apply.
- Cash (§9) and a payment made to you outside the app (§8.1) need no wallet.

## 5. Payer review

Before you pay, the Settle up screen shows:

- for each person: name, debt in the bill's currency, ZEC and shortened address;
- the rate used;
- a warning if the rate is 5% or more away from the live price, or if there is no
  live price;
- everyone whose payment details changed since the bill was opened;
- everyone who cannot be paid, and why;
- debts already paid that wait for confirmation;
- for a payment that covers debts to other people: each debt, its amount, and whom
  to ask if you did not expect it;
- any part of a payment that no debt explains, and who wrote the refund behind it,
  if there is one;
- for several requests (§4.1): who each one pays, and the wallet's limit.

**Not shown:**

- A person's second choice of how to be paid (SPEC §14.8).
- That the person who set the rate is one of the people you pay. Differs from
  SPEC §14.2, "SHOULD warn a payer when whoever set the rate is somebody the
  request pays". The person paid is told when the payer set the rate (§8).
- The fee. The wallet shows it on its approval screen. Differs from SPEC §14.2,
  "The fee shown is a ceiling", and SPEC §14.6: the app never sees the fee or the
  wallet's proposal.

## 6. Send outcomes and the note

Before a request is sent, the app stores a **note** of it. While the note stands,
nothing else can be sent from that bill, so a debt is not paid twice (SPEC
§14.3).

What the wallet's answer does:

| CONNECT §6.3 status | Note | Bill |
|---|---|---|
| 0 sent | cleared | one payment recorded per person, with the transaction id |
| 1 declined | cleared | nothing recorded |
| 2 not built | cleared | nothing recorded |
| 3 built, not sent | **kept**: it may still go through | nothing recorded; the transaction id is shown |
| no answer, also after a cancel or the end time (§6.4) | **kept** | nothing recorded |

- If nothing was paid, the Settle up screen shows the wallet's reason until you
  pay again or owe nothing.
- If the request never left the app, the note is cleared.
- If neither the note nor its copy can be read, the bill stays blocked.
- If the wallet paid but the bill does not take the record, the app keeps the
  payment and tells you not to pay again.
- With several requests (§4.1), each answer counts for its own request.

### 6.1 Asking the wallet

If a payment is held without a clear answer, the app asks the wallet about it:

- when the app opens, then every minute, at most 30 times per request until the
  app restarts;
- when you tap "Check with wallet".

It asks only the wallet the request was sent to, over the same pairing, and only
if that wallet answers questions (CONNECT §6.4). Any other answer is ignored.

| Answer | Note | Bill |
|---|---|---|
| sent or mined | cleared | recorded |
| declined, not built or unknown | cleared | nothing recorded |
| the same, after the wallet had named a transaction | **kept**: that transaction may still go through; the app asks about it | nothing recorded |
| expired, or the transaction is not in the wallet's history | cleared | nothing recorded |
| built and not sent, still waiting, or history not readable | kept | nothing recorded |

Without an answer from the wallet, a note is cleared only if:

- you enter the transaction id your wallet shows. The payment is then recorded; or
- the app finds that the request never left this phone. It says so and you clear
  it.

Your word that nothing was sent is not enough. **Limit:** after a disconnect, or
with a wallet that does not answer questions, the bill stays blocked until you
enter the transaction id.

### 6.2 Request code

zeconnect gives each request a short code that a wallet may show (CONNECT §6.2.1).
The app stores it and shows it only beside a swap that waits for the wallet. For
other payments, check the people and amounts on the wallet's approval screen.

The home screen lists each request with its status; a tap shows the details. After a
restart, a request made from a bill shows only its status.

### 6.3 Opening the wallet

The wallet is not told that a request waits (CONNECT §3). It sees the request when
it is opened.

- After you send a request, the app opens the wallet as soon as the request is at
  the mailbox. If it cannot, the screen asks you to open the wallet.
- While the request waits, "Open `<wallet>`" brings the wallet to the front. It
  carries no data.
- The app can open only a wallet that was paired on this phone from its built-in
  list. On iOS it also needs a confirmed wallet link; no release has one yet.

### 6.4 How a request starts and ends

This section is for wallets that declare `lifecycle` (CONNECT §6.7). With other
wallets a request can be sent right after pairing, has no end time and cannot be
cancelled.

**The wallet confirms first.** No payment can be requested until you have confirmed
the pairing in the wallet too. A one-tap pairing (§2) is already confirmed.

**End time:**

| Request | Can be approved for | Why |
|---|---|---|
| ZEC | 24 hours | the amount follows the bill's own rate, which cannot change meanwhile |
| swap | 10 minutes | the wallet quotes it at the market price |

A request past its end time may still have been paid. It stays pending until the
wallet answers.

**Cancel request:**

- The debt can be paid again only after the wallet answers.
- A cancel cannot be taken back.
- If the wallet had already paid, the payment is recorded and a dialog says not to
  pay again.
- If the wallet had built it but not sent it, the note stays.
- No further request of the same settle-up is sent.

Each time it starts, the app asks once about every unanswered request that was
cancelled or is past its end time.

**Disconnect.** If a request still waits, the app warns you: it will never learn
whether that request was paid, and pairing again does not bring the answer back.
You can keep the connection, disconnect anyway, or cancel the payment first.

### 6.5 When the wallet disconnects

The wallet may have sent answers just before it disconnected. The app reads those
first, then deletes the session (CONNECT §5.4). Meanwhile it sends nothing. If the
app stops or the mailbox is out of reach, it continues later. A request with no
answer keeps its note (§6).

## 7. Withholding and withdrawal

A debt you paid is not asked for again while the payment waits for confirmation.
The app shows it as waiting (SPEC §14.4).

**Taking back your own payment record.** You can withdraw a ZEC payment you
recorded if all of these hold:

- it is not confirmed and names a transaction;
- it was sent over the pairing you have now;
- within the last 2 minutes the wallet answered ("Check with wallet") that the
  transaction expired or is not in its history;
- a shared bill could just be read from the relay (§10).

The debt is then owed again. **Limit:** a record from an earlier pairing cannot be
withdrawn here, so its debt stays withheld.

## 8. Payee confirmation

A payment settles a debt only once it is confirmed. "Payments to confirm" lists
each payment you may confirm, with:

- the ZEC, the rate and the transaction id, each or "not stated"; a cash payment
  says there is nothing on chain to check;
- a warning if the payer set the bill's rate, if the payment used another rate, or
  if that rate is 5% or more from the live price;
- a warning if another bill on this device names the same transaction or swap, or
  another payment to the same person on this bill does. One transaction can pay
  shares on two bills.

Who confirms:

- **You were paid:** you tap "I received it".
- **Somebody added by hand was paid, on a bill you created:** you tap "Confirm for
  `<name>`". The screen says that you vouch for it.
- Nobody else can confirm.

A confirmation is refused if the payment changed since you saw it.

### 8.1 A payment made to this device outside the app

"Somebody paid you outside the app" records a payment from a person who was added
by hand: from their wallet, with an optional transaction id, or in cash.

- The record is written in that person's name and is not signed.
- Somebody who joined from their own device records their own payments.
- The bill must be closed. If you created it, the app closes it in the same step.
- It settles nothing until you confirm it (§8).
- A swap cannot be recorded here. Its payer records it (§9).

### 8.2 What this device's wallet saw arrive

For a ZEC payment to you that names a transaction, "Ask your wallet whether it
arrived" shows how much your wallet received and whether that covers the payment,
or why it cannot say.

- You still confirm with your own tap. The confirmation says that the wallet
  received the payment only if the wallet's answer covers it.
- Memos are not read (CONNECT §8).
- For somebody added by hand there is no lookup: your wallet is not theirs.

## 9. USDC and cash

**How somebody is paid** (SPEC §9.1). One of three, chosen on the bill:

- **Zcash:** a Unified Address with an Orchard receiver, or a transparent address
  by choice. The app checks it when you type it, as a settle-up does (§4).
- **USDC** on one of 15 chains: Aptos, Arbitrum, Avalanche, Base, BNB Chain,
  Ethereum, Gnosis, Monad, NEAR, Optimism, Polygon, Solana, Stellar, Sui and
  X Layer. The list is fixed in the app.
- **Cash.**

**Limit:** the app does not check the form of a USDC address. That is left to the
payer's wallet and its swap provider.

**An address from your wallet.** If the wallet declared `access` (ACCESS §1), it can
give you a Zcash address to be paid at. You approve it in the wallet. The address is
only for this pairing (ACCESS §4).

**Lanes.** The first choice of each person decides. People paid in USDC or cash
have their own row on the Settle up screen and are not part of the ZEC request.

**Swaps are the wallet's (SWAP §2).** To pay USDC, your wallet sends ZEC to a swap
provider. Splitz contacts no swap provider and sends no Zcash address. Paying USDC
needs a paired wallet that declared `swaps`. Without one, the person can be paid
only in ZEC or cash.

1. **You review and send.** The screen shows the ZEC, the rate and its warnings,
   and says that **the deposit is public on the Zcash chain and the payout is
   public on its own chain**.
   - The wallet is asked for exactly the debt at the bill's rate, the USDC chain
     and address, the person's name, and an end time (§6.4).
   - On a USD bill it is also told the debt in USDC, one USDC per dollar. On a bill
     in another currency it is not.
   - The wallet chooses the provider, shows the quote and the deposit address, pays
     the deposit and keeps the refund.
   - If the debt, payout, rate or ZEC amount changed since you saw it, nothing is
     sent.
2. **The bill waits.** Until the swap is resolved, no other payment can be made
   from the bill, cash included. "It was not sent" clears it, after you check your
   wallet, only when no wallet answer can still settle it:
   - the app stopped before the request was sent, or its record cannot be read;
   - it was sent over a pairing you no longer have. If the saved pairing cannot be
     read, the app says so and does not clear;
   - the wallet named a transaction, then said it never built or received it;
   - the wallet said it sent the swap but not where the deposit went.

   If you clear a swap that was sent and pay again, the person is paid twice.
3. **The wallet answers.**
   - *Sent:* the app records a `swap` payment with the wallet's reference, or the
     deposit address if there is none.
   - *Sent, but the bill does not take the record:* the app keeps it, says why,
     and tries again at each sync. You can choose to forget it.
   - *Declined or not built:* the debt stays owed.
   - *Built, not sent:* the bill keeps waiting. If the wallet cannot say whether it
     sent the swap, the screen says it may have.
   - *The quote is less than the debt:* the app shows by how much. Only this device
     keeps that note.
4. **The app asks.** A swap that was built and not sent is asked about as in §6.1.
   One that still waits is asked about by itself only after a cancel or its end
   time. Asking earlier would make the wallet refuse it (CONNECT §6.4).
5. **A failed swap.** If your wallet shows that the swap failed and the ZEC came
   back, tap "My wallet says the swap failed". The debt is owed again. Splitz
   cannot check this, and warns that the person may be paid twice. It works only
   for your own unconfirmed swap, and only if the bill can be read from the relay
   first (§10).

The person paid confirms the swap once the USDC arrives. Their screen shows the
provider's reference. No wallet lookup is offered.

Differs from:

- SPEC §15.7: the wallet does the quote and status steps.
- SPEC §14.10, one transaction for a request and a swap: not offered.

**Cash.** "I paid in cash" records a cash payment. Nothing on chain backs it, and
the app says so. The debt stays owed until the person confirms. The bill must be
closed; the app closes one you created. No other payment from the bill may be
unresolved.

## 10. Sharing and sync

**Sharing.** "Invite someone" shows one code, as a QR code and to copy.

- With a bill relay, the code is an invite. The bill itself comes through the
  relay.
- Without a relay, the code holds the whole bill. A bill too large for one code
  cannot be shared.
- **Anyone who sees the code can read the bill and add to it, for good.** It cannot
  be taken back (SPEC §11.1).

**Joining.** "Join a bill" takes a code by camera or paste, your name and, if you
want, your Zcash address.

- The camera image is read on the device and sent nowhere.
- Without an address you are on the bill, but nobody can pay you. Tap your name to
  add an address, USDC or cash.
- If the join fails, the app removes what the code brought.
- If the device already has a different key for that bill, the code is refused.

**This device's own address.** Tap "(you)" on a bill to set how you are paid there.
Only you can change it. Others who joined set their own.

**Relay.** `--dart-define=SPLITZ_BILL_RELAY=<origin>` names the bill relay. Without
it, bills do not sync.

- Every build that is not a debug build needs `https`, and goes over Tor (§2).
- For local runs: `protocol/tools/relay/server.py`.
- Deployed: the Cloudflare Worker in `protocol/tools/relay/cloudflare`, at
  `https://splitz-bill-relay.splitzbills.workers.dev`. It refuses an upload
  without proof of work, with status 428.
- `protocol/tools/relay/cloudflare/test.sh` checks that both answer alike. Set
  `SPLITZ_RELAY_ORIGIN` to check a deployed relay.

**Schedule** (SPEC §15.5):

- Only bills that were shared or joined reach the relay.
- The app syncs at start and every 30 seconds while it runs. It uploads when you
  leave the app.
- The 30-second sync reads bills in random order with random pauses, each over its
  own Tor circuit, so the relay does not see one device's bills read together.
  **Limit:** the sync at start and the upload when you leave the app
  have no pauses.
- The home screen shows the last sync time, or why it failed.

**Before a payment.** The app reads a shared bill from the relay before it asks the
wallet to pay. If the relay cannot be reached, the payment goes ahead. A withdrawal
(§7, §9) does not.

**A name added by hand who has since joined** (SPEC §14.11). If you created the bill
and it is open, "A name you added has joined" moves the name's expenses to the
person who joined and removes the name. The app first shows whose share changes, or
what prevents it.

**Without a relay, a bill goes both ways by code.** After you join, your phone shows
an answer code. The person who shared the bill pastes it under "Their answer". "Show
your answer again" in the bill's menu brings it back. An answer too large for one
code needs a relay.

## 11. splitz_host and splitz_core APIs

The app takes its bill rules from two packages, `splitz_core` and `splitz_host`
(`protocol/`). The screens show their results and compute no amount.
`SplitsSigner` signs the entries.

Four functions need something the wallet does not tell the app, so they are not used:

| API | Needs |
|---|---|
| `sendReviewedPaymentRequest` | the wallet's proposal and fee |
| `checkProposal` | the wallet's reading of the request |
| `unsentClaimRefusal` | every transaction the wallet built since the note, and whether it is still sending |
| `combinedSend` | a deposit in the same transaction as a zeconnect request |

## Needed from zeconnect

1. **A name for each pairing.** The app makes its own (§1). One from zeconnect would
   let the wallet and the app agree on which pairing an answer belongs to.
2. **Received payments without a transaction id.** The app can ask only about a
   transaction it can name, so it cannot find any other payment to you.
