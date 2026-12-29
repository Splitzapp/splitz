# Splitz and zeconnect — threat model

Status: draft for external audit. It covers the Splitz app and the zeconnect
protocol and servers it uses.

- APP is `docs/APP.md` and SPEC is `protocol/SPEC.md`, in this repository.
- CONNECT, SWAP, ACCESS and all paths under `zeconnect/` are in the zeconnect
  repository.
- **[deployment]** marks a fact about the running testnet servers that no
  source file records. Confirm it with the operator.
- To find a name given without a path, search its repository.

## 1. Scope and assets

| In scope | Where |
|---|---|
| Flutter app and its native library (zeconnect's binding and Arti Tor) | `app/`, `app/native` |
| zeconnect core | `zeconnect/core/src` |
| Mailbox directory and Oblivious HTTP (OHTTP) gateway | `zeconnect/mailbox/src/lib.rs` |
| OHTTP relay | `zeconnect/mailbox/src/bin/zeconnect-ohttp-relay.rs` |
| TLS front | `zeconnect/tls-front/src/main.rs` |
| Deploy kit | `zeconnect/mailbox/deploy` |

Out of scope: the inside of the paired wallet, the bill protocol beyond how
the app applies it, and the NEAR Intents provider.

| Asset to protect | Where it lives |
|---|---|
| Who pays whom, and amounts | encrypted bill logs (APP §1); requests and answers in the session (CONNECT §6.2-§6.5) |
| Transaction ids | status answers; `zeconnect_tx/<txid>` records (APP §1) |
| Session keys (root, chains, mailbox secrets, request code key) | `SecureSessionStore` |
| Pairing secrets (`psk`, `skA`, offer) | memory only, until used or expired (300 s) (`AppPairing.create`) |
| Identity seed (Ed25519), bill storage key | `KeychainSecrets` |
| Authority to spend | the wallet only; the app holds no spending or viewing key (APP §1) |
| Gateway private key (X-Wing seed), without forward secrecy (CONNECT §8) | `/opt/zeconnect/var/mailbox/gateway.seed`, mode 0600 |
| TLS key, Cloudflare DNS token | `/opt/zeconnect/var/tls/`, `/opt/zeconnect/cloudflare.token` |
| Held frames, which must stay available for the retention time R (14 days) | the mailbox's store file, encrypted under a key on the same host |

## 2. Actors and trust boundaries

| Actor | Trusted for | Not trusted for |
|---|---|---|
| App (A) | its own bills, requests, codes | funds: it holds none |
| Wallet (W) | approval, exact outputs, truthful status answers | proof: an answer is only its word (CONNECT §8) |
| Mailbox and gateway operator | storing frames, availability | frame content, client addresses (CONNECT §3) |
| OHTTP relay operator | forwarding, not colluding with the gateway (CONNECT §3, §3.1) | content, mailbox ids |
| Tor (Arti 0.48.0) | hiding the app's IP address | content: TLS runs end to end |
| DNS, WebPKI CAs, Let's Encrypt, Cloudflare | names and TLS | mailbox content: `keys_hash` pins the OHTTP keys (CONNECT §3.1) |
| Price sources (Coinbase, Binance) | rates | private data: each refresh sends the same two requests, with no amount, address or bill |
| Another person on a bill | what they sign | anything else |
| Network observer, device thief, malicious app on the device | nothing | — |

```
 device A                                   operator X            operator Y (must differ; [deployment]: same person today)
+---------------------+   Tor (Arti)    +-------------------+   https   +-------------------------------+
| Splitz app          |================>| OHTTP relay :8443 |---------->| tls-front :8443 -> gateway +  |
|  zeconnect core     |  OHTTP-sealed   | (sees exit IP,    |  webpki   |  mailbox (sealed frames, ids, |
|  Keychain/Keystore  |  5303 B req     |  timing, size)    |           |  timing; no client address)   |
+---------------------+                 +-------------------+           +-------------------------------+
   |  offer: QR / explicit intent / Universal Link (trusted channel, CONNECT §8)         ^
   v                                                                                    | wallet's own route
+---------------------+ ---------------------------- OHTTP via relay ------------------+ (not controlled here)
| Wallet W (external) |
+---------------------+
 A --Tor--> Coinbase / Binance (no OHTTP; APP §2)
```

Boundaries: (B1) app to wallet (offer channel); (B2) device to relay (Tor and
TLS); (B3) relay to gateway (TLS); (B4) gateway to directory store (one
process); (B5) app to OS secure storage; (B6) app to third-party HTTP APIs
(Tor); (B7) server host to other services on it.

## 3. Assumptions

| # | Assumption | Source |
|---|---|---|
| A1 | Nobody else reads the offer (camera, OS intent, Universal Link) before the wallet does | CONNECT §2.1, §8; channel `oob`, `zeconnect/model/connect.pv` |
| A2 | X-Wing (X25519 + ML-KEM-768) is IND-CCA. Its proof is published; the draft is not a standard | CONNECT §1, §8 |
| A3 | Different, non-colluding parties run the relay and the gateway. **False today** [deployment] | CONNECT §3, §3.1 |
| A4 | The person compares the 6-digit code before the app stores the session. On one device, the wallet's return to the app, bound to the session, may replace the code | CONNECT §4.4, §2.2; `confirmCodes`, `takeReturn` |
| A5 | The wallet pays exactly the request's outputs, and reports a send in doubt as status 3 | CONNECT §6.2 rule 9, §6.3 |
| A6 | Release builds send every request over Tor, with no direct path | APP §2; `chooseHttpRoute` |
| A7 | Release builds refuse a dev-relay or debug native library | `requireReleaseLibrary` |
| A8 | The OS protects stored secrets: iOS `first_unlock_this_device`; Android flutter_secure_storage 11.2.0 with `resetOnError: false`, so a failed read wipes nothing. The Android Keystore mechanism is not verified here | `KeychainSecrets` |
| A9 | The primitives are correct: libcrux KEM, HKDF, SHA-2, ChaCha20-Poly1305; hpke-rs | `zeconnect/core/Cargo.toml` |
| A10 | The wallet is responsible for its own network route | APP §2 (overrides SPEC §15.5) |

## 4. STRIDE

S spoofing, T tampering, R repudiation, I information disclosure, D denial of
service, E elevation of privilege.

### 4.1 Pairing (offer, handshake, confirmation)

| Threat | What stops it | What remains open |
|---|---|---|
| S: someone who sees the offer pairs in the wallet's place | The offer works once, for 300 s (CONNECT §2). The app stores the session only after the person confirms the code (CONNECT §4.4, §4.5; `confirmCodes`) | The person must compare 6 digits |
| S: a false app under the wallet's Android id gets the offer | The intent names a package from a list shipped with the app (CONNECT §2.1; `wallet_handoff.dart`). The package's signing certificate must be in that list (`signedWithOneOf`) | The list has no certificate for the released Vizor, so an Android release build cannot connect to it |
| S: another app sends the wallet a `zeconnect.action.PAIR` intent | The wallet does not trust the intent (CONNECT §2.1) and shows the package Android says sent it (§2.2) | The sender learns the WalletHello (CONNECT §8), can use Splitz's name in its own offer, and can end a pairing in progress (§2.2) |
| T: handshake frames are changed | AEAD over the transcript, and a commitment to `pkA` (CONNECT §4.1-§4.3). Proven: `inj-event(WAccepted) ==> inj-event(AAccepted)` and message 1 authentication (`connect.pv`) | The proof assumes A1 and an abstract IND-CCA KEM |
| I: the offer leaks after pairing | `skA` and `skE` are deleted after messages 1 and 2 (CONNECT §4.2, §4.3). The model checks forward secrecy with `psk, skA` leaked | Before pairing completes, whoever holds the offer can pair (CONNECT §2) |
| I: the offer opens in a browser on iOS | It is in the URL fragment, never sent to a server (CONNECT §2.1); `universalLinksOnly` | The iOS button stays off until the wallet claims the link (`iosLinkConfirmed: false`) |
| D: a regtest wallet pairs with a release build | Refused before confirmation (CONNECT §6.1; `allowRegtest`) | — |
| E: pairing lets the app spend | The app holds no keys; the wallet approves each request (APP §1) | A paired app can ask about any transaction id (CONNECT §8) |

### 4.2 Session (messages, rekey, revoke)

| Threat | What stops it | What remains open |
|---|---|---|
| S/T: a request or result is forged or changed | One AEAD key per message, bound to the mailbox id (CONNECT §5.2). Injective agreement is proven for request, result, query and answer (`connect.pv`) | G4 |
| T: a frame is replayed | Ids are never reused, message keys are deleted after use, and there is a receive window (CONNECT §3, §5.2) | None found beyond the specification. The state-machine tests were not inspected here |
| R: the wallet denies or misreports a send | Status 3 for a send in doubt (CONNECT §6.3); the request code (§6.2.1) | Status answers are the wallet's word, not on-chain proof (CONNECT §8) |
| I: stolen session state exposes past traffic | A rekey every 20 messages or 1 day overwrites the old root (CONNECT §5.3; controls `leak_state`, `leak_old_root`) | Stolen state gives the request code key and the current epoch, which lasts longer than 20 messages or a day while the other side is away |
| D: a RekeyAccept is lost | The offer is sent again after `RESEND` = 14 days (CONNECT §5.3) | Until then, frames of the new epoch do not reach the side that offered it (CONNECT §8) |
| E: the app has the wallet pay an address the person did not know was public | The decoded address decides, never its prefix (CONNECT §6.2 rule 1). The core refuses a transparent address the app did not mark. The app marks one only after the person's choice or on the reviewed bill, and the wallet says it is public (rule 13). TEX and Sapling addresses are refused | — |
| E: the app redirects funds with a label | Labels are restricted and shown beside the address (CONNECT §6.2 rule 8) | The label is the app's unauthenticated claim |

### 4.3 Transport (Tor, OHTTP, relay, TLS front)

| Threat | What stops it | What remains open |
|---|---|---|
| S: a false gateway key | Its hash must equal the offer's `keys_hash` (CONNECT §3.1). Every build needs `SPLITZ_KEYS_HASH` | — |
| S: DNS or a CA is hijacked | TLS with webpki roots from app to relay to gateway; OHTTP under the pinned key | A hijacker can drop traffic and see what the relay sees. The Cloudflare token allows this (G7) |
| T: the relay changes requests or answers | OHTTP AEAD; an answer that does not open counts as lost (CONNECT §3.1) | — |
| I: the relay sees the client's IP address | Tor, with DNS resolved at the exit. One circuit per host, and one per bill at the bill relay (`TorRoute.isolated`). Timed syncs fetch bills in random order, apart (`BillBook.syncSpread`) | The first sync after start, a refresh and the push on hide are not spread, so timing can group a device's bills. Mailbox requests share one circuit. The wallet's address depends on its route (A10) |
| I: relay and gateway together link IP addresses to mailbox ids | Separate operators (A3) | **Not stopped today**: G1. A leaked gateway key with the relay's records does the same (CONNECT §8) |
| I: message size or type shows | Fixed sizes: frames 4096 bytes, OHTTP messages 5303 and 4208 (CONNECT §3, §3.1) | Message 1 frames can be told apart (CONNECT §8) |
| D: the relay or front is exhausted | The limits below | They bound one address, and Tor exits give an attacker many: four fill the front. The front cannot tell a PUT from a GET |
| E: the front is used as an open proxy | The upstream must be loopback | — |

| Server | Limits |
|---|---|
| TLS front (`zeconnect/tls-front/src/main.rs`) | 512 connections, 128 per client address (`PER_ADDRESS`), 10 s handshake, 120 s per connection |
| The relay's TLS front, in addition | 256 KiB/s of upload per client address, about 47 requests a second; a faster sender waits (`--upload-rate`) |
| Mailbox and relay (`LIMITS`, `zeconnect/mailbox/src/http.rs`) | 1024 connections, 10 s each for head and body, 120 s per connection. An oversized body gets 400, unread. A failed accept is retried |

### 4.4 Mailbox directory and host

| Threat | What stops it | What remains open |
|---|---|---|
| T: a held frame is overwritten | 409 for an occupied id (CONNECT §3) | An id can be filled again after delete or expiry; the session refuses that frame (CONNECT §3) |
| R: the operator denies holding data | Not needed: it holds only encrypted frames, no logs and no client addresses | The systemd journal gets startup lines |
| I: the operator reads frames | Frames are AEAD output (CONNECT §3) | The time of each PUT, GET and DELETE is visible (CONNECT §8) |
| D: the store is flooded | 503 at `--max-frames`, 1 000 000 in the deploy kit. Frames expire after R. Receivers poll every id they can open at start and every 30 minutes, so lost frames do not hide later ones (CONNECT §5.2) | G9 |
| D: a restart loses frames | The deploy kit keeps the store file, encrypted, across restarts (`--store-key-file`; tested in `tests/store.rs` and `deploy/test.sh`). RequestStatusQuery recovers a lost request (CONNECT §3) | G5 |
| E: a compromised service reaches secrets | One user per unit, each with only its own secrets; the relay is a dynamic user with none. `NoNewPrivileges`, `ProtectSystem=strict`, `MemoryDenyWriteExecute` (`zeconnect/mailbox/deploy/units/`) | G7 |
| E: another service on the host is compromised | The installer touches nothing else on the host (`install.sh`) | The servers also run an unrelated production nginx [deployment]. Only systemd isolates these units from it; not assessed |

### 4.5 App on device

| Threat | What stops it | What remains open |
|---|---|---|
| I: a device thief reads bills | XChaCha20-Poly1305 under a keychain key (`SealedBillStorage`) | After the first unlock the app process can read the key. No app-level PIN found |
| I: a reinstall reuses the last install's identity | A start that finds the support directory empty clears the keychain items (APP §1; `clearKeychainLeftBehind`) | An install that holds any file keeps its items |
| I: backups copy secrets | Android: `allowBackup="false"` and extraction rules. iOS: the Tor and bills directories are excluded (`excludedFromBackup`). Keychain items are this-device-only | Bill file names (bill ids, transaction ids, swap references) are not encrypted: anyone with the app's files can read them. If iOS refuses the exclusion, that start's backup has them |
| I: the screen is captured | Android: `FLAG_SECURE` in profile and release builds. iOS: the app covers its window when inactive, and while the screen is recorded or shared (APP §1) | iOS cannot refuse a screenshot of the app in front |
| I: the clipboard keeps a copied code or address | Copied only on the person's tap (`copySensitive`). Android marks it `EXTRA_IS_SENSITIVE`. iOS keeps it off Universal Clipboard and expires it after 300 s | Android sets no expiry. A keyboard with its own clipboard history may ignore the mark. An invite code is the bill's key |
| I: the keyboard learns what is typed | Learning is off in every text field; autocorrect and suggestions are off for codes, addresses and transaction ids | A keyboard may ignore this |
| I: timing of bill encryption and signing | Nothing: both are pure Dart (package:cryptography 2.9.0), and its Ed25519 uses `BigInt` | Not constant time. An attack needs a local timing oracle; none was shown |
| I: session keys are read from the app | Keychain or Keystore; the Secure Enclave cannot hold X25519 keys | A compromised app process reads the session state |
| T: a screen computes a wrong amount | Screens show values from the core and host (APP §5) | Only review and tests check this |
| E: a debug build is shipped | A release refuses http relays and a dev-relay or debug native library (`requireReleaseLibrary`) | — |

### 4.6 Swaps and third-party APIs

| Threat | What stops it | What remains open |
|---|---|---|
| T: the wrong chain or asset is delivered | Exactly one asset must match, chain included (SWAP §2 rule 3). The app offers only chains where USDC is listed exactly once (APP §9) | The app does not check the shape of a USDC address (APP §9) |
| R: a swap counts as paid when only the ZEC was sent | The recipient confirms it (SWAP §2; APP §9) | Deposit address, provider and reference are the wallet's word (CONNECT §8) |
| I: the deposit is public | The person is told on screen (APP §9 step 1; SWAP §2 rule 6) | G6 |
| D: the provider is down or the quote expires | The refund goes to the wallet's own account (SWAP §2 rule 5) | The refund depends on the provider |

## 5. LINDDUN

| Threat | State |
|---|---|
| Linkability: mailbox ids of one session | Ids come from secrets per epoch and direction and are never reused (CONNECT §5.1, §5.2). Open: the directory links a GET to its DELETE (CONNECT §8), and the relay can group requests on one Tor circuit |
| Linkability: client to mailbox ids | Open: G1. Tor hides only the app's IP address |
| Linkability: swap deposit to payout | Open: anyone with the public quote can match them (CONNECT §8) |
| Identifiability: app user to relay | Release builds use Tor, with no off switch (APP §2). Debug builds connect directly |
| Identifiability: payee to swap provider | Splitz contacts no swap provider (APP §9). Open: the wallet's provider learns the amount and payout address (SWAP §2) |
| Non-repudiation: session frames | Both ends share the keys, so a frame proves nothing to others (CONNECT §5.2) |
| Non-repudiation: bill entries | Open: entries are signed (APP §1, §11), so a participant can show another's signed entry |
| Detectability: new pairing | Open: message 1 frames can be told apart (CONNECT §8) |
| Detectability: use of Splitz or zeconnect | Sizes are uniform (CONNECT §3.1). Open: the relay learns a request is for this directory (CONNECT §8), and a local observer sees Tor; no bridge configuration found |
| Disclosure: wallet history to the app | Beyond a limit of its own, the wallet may answer 4 (unread) (CONNECT §8). Open: any paired app learns, 90 transaction ids per query, which are in the wallet and the amounts received (CONNECT §6.5) |
| Disclosure: request ids across sessions | The wallet answers from this session's record (CONNECT §6.4). Open: a wallet with a shared record leaks to a second app (CONNECT §8) |
| Disclosure: price fetches | Price sources see a Tor exit fetch ZEC rates; not assessed further |
| Unawareness | The app says before a swap that the deposit is public (APP §9). Open: the request code is 20 bits, compared by a person (CONNECT §8) |
| Non-compliance | `docs/PRIVACY.md` states retention: 14 days at the mailbox, 180 at the bill relay |

## 6. Known gaps and residual risks

The deployed servers run zeconnect `3f68837` [deployment], which has the
encrypted store (G5) and one user per unit (G7).

- **G1 One operator runs the relay and the mailbox** [deployment]
  (`relay.splitz.fyi:8443`, `mailbox.splitz.fyi:8443`).
  - OHTTP needs separate operators (CONNECT §3). Today this operator can link
    IP addresses to mailbox ids. Tor still hides the app's IP address. It
    hides the wallet's only if the wallet uses Tor or a similar route.
  - The deploy kit refuses one host for both, not one operator (`install.sh`).
  - Independent operators are planned. The offer names its `relay` and
    `ohttp_relay` (CONNECT §2), so this needs deployment and app configuration,
    not a protocol change.
  - One relay that carries both app and wallet can still link their addresses,
    so the wallet needs its own (CONNECT §8).
- **G2 Pairing depends on the offer channel.** Authentication rests on X-Wing
  and a secret offer channel, with no classical-only signature (CONNECT §4.5).
  The channel (camera, OS intent, Universal Link) is not cryptographic. On iOS, classical WebPKI TLS serves the
  AASA file that ties the link to the wallet (CONNECT §2.1).
- **G3 Other limits in CONNECT §8:** the directory can group the ids of one
  poll; the relay the app names sees the wallet's address; an app's name is its
  own claim; TxStatus carries no memos.
- **G4 What ProVerif does not cover.** `zeconnect/model/run.sh` runs
  `connect.pv`, `handoff.pv` (same-device pairing), `ohttp.pv` (secrecy, and
  agreement on the answer), `relay.pv` (what operators can link) and `move.pv`
  (a design study). Not covered:
  - more than one request, result, query and rekey; more than one session per
    wallet; out-of-order delivery and `MAX_SKIP`;
  - SwapPayment (0x16/0x17), and TxStatus (0x14/0x15) beyond the shared query
    shape;
  - Revoke, except from the side that accepted a rekey (CONNECT §5.4);
  - withdrawing a request, the wallet's pairing confirmation (CONNECT §6.7),
    and the access messages (ACCESS);
  - the cut of the confirmation code to 6 digits, and how the commitment stops
    a side from choosing its nonce after seeing the other's. The model shows
    only that equal whole codes mean one root, and that this fails without
    `pkA` and `pkE` in the code;
  - padding, the unprotected error answers, mailbox ids and timing;
  - X-Wing's hybrid structure (the model has one abstract IND-CCA KEM);
  - privacy: no equivalence queries found.

  The model always sends the accept copy, a superset of CONNECT §5.3.
- **G5 Mailbox store on restart.** Whoever reads both `store.key` and the store
  file learns what the mailbox holds: encrypted frames, ids and PUT times.
- **G6 A USDC deposit is public** (APP §9; SWAP §2, §3). The ZEC deposit
  address is transparent, so the amount and time are public and can be linked
  to the payout. The provider also learns the recipient and the payer's refund
  address.
- **G7 Secrets on the servers.** Each unit cannot see the secrets it does not
  use (`InaccessiblePaths=`, checked by `zeconnect/mailbox/deploy/test.sh`).
  Root on the host reads all three: gateway key, TLS key and Cloudflare token.
  The token (Zone:DNS:Edit, on both servers [deployment]) lets its holder
  re-point names and obtain certificates for them.
- **G8 Limits of the automated checks.** Both repositories run `ci.sh` lanes on
  every push to main.
  - zeconnect: tests (the wallet package's on macOS), a Rust/Python
    differential, the ProVerif models, cargo-deny, cargo-audit, cargo-vet (most
    crates are exemptions) and fuzzing (60 s per target, 600 s weekly).
  - zeconnect's constant-time check of the built binary (Valgrind,
    `zeconnect/ct/`) covers aarch64/NEON, not x86_64 AVX2. It allows reports
    only at matrix-A rejection sampling and the X25519 result flag, with
    reasons in `ct/tool/run.sh`.
  - zeconnect's cargo-mutants (`ci.sh --mutants`, weekly) covers core, mailbox,
    tls-front and ffi. A surviving mutant fails it unless
    `.cargo/mutants.toml` excludes it with a reason.
  - Splitz: the protocol lanes and the app's host tests. The app's own Rust
    library, Tor included, is checked by hand (`app/tool/supply.sh`:
    cargo-deny, cargo-audit, cargo-vet).
  - Nothing checks the Dart packages for advisories.
- **G9 Storage flood** (CONNECT §3, §8). A PUT carries no credential and no
  proof of work. Senders with many addresses (Tor exits) can fill the store
  (1 000 000 frames [deployment]) and keep it full, which blocks everyone. Proof
  of work is not built: Equi-X exists only under LGPL-3.0 (`equix`, `hashx`
  crates; tevador's C), which zeconnect's `deny.toml` refuses.
- **G10 Bill relay** (APP §10, SPEC §15.5): a Cloudflare Worker
  (`protocol/tools/relay/cloudflare`,
  `splitz-bill-relay.splitzbills.workers.dev`) [deployment].
  - For each bill the relay and Cloudflare see the SHA-256 of its id, blob
    sizes, when each blob is read and written, and the caller's Tor exit. Blobs
    are encrypted under the bill key (SPEC §11.3).
  - Cloudflare can drop or withhold blobs, which shows as a sync error or a
    missing entry. It cannot forge one.
  - A bill nobody writes to for 180 days is deleted.
  - The fixed 30 s schedule hides which bill is open, not that the app runs.
  - A share code cannot be revoked (SPEC §11.1): anyone who saw it can read and
    write the bill for good.
  - The Workers Free plan answers 100 000 requests a day per account; past that,
    sync fails until the next UTC day. One bill on one running device makes
    2 880 fetches a day, so about 34 such pairs use it up. A stranger can too: a
    push costs work (SPEC §15.5), but a fetch costs nothing.
  - The plan also allows 5 000 000 rows read and 100 000 written a day. A fetch
    reads about 3 rows plus one per segment (up to 1 MiB). A push writes
    a few rows plus one per new blob.
- **G11 Invented members can steer payments** (SPEC §6.3, §10.5). One person can
  add members for free, record payments to them and confirm those as them.
  Netting can then ask an honest payer to pay that person what they owe somebody
  else. The amount owed does not change, only who receives it. The payer's line
  names each person whose debt the payment covers, the amount, and whom to ask
  (APP §5, `BillView.reroutedWords`; SPEC §14.2). Nothing refuses it: honest
  netting gives the same plan.
- **G12 A lost phone.** The app has no backup: its identity and every bill not
  shared are lost. A shared bill is still on the other phones and, while it is
  kept, on the relay.

## 7. Open questions for the auditor

1. Are 6 digits (CONNECT §4.4) enough as the only defence when someone else sees
   the offer? The wallet's behaviour is outside this repository.
2. What is the SHA-256 of the certificate that signs the released Vizor on
   Android (the Play app-signing key, not the upload key)?
3. Which keystore mechanism does flutter_secure_storage 11.2.0 use on Android
   with default options, and does it meet MASVS L2?
4. Does one circuit per host let the relay group one client's requests? Should
   each mailbox request use a fresh isolation token?
5. Does rustls with the ring provider (`tor.rs`) negotiate a post-quantum TLS
   group? TLS carries only OHTTP-encrypted frames, so this affects metadata, not
   content.
6. Is a non-colluding relay operator available before mainnet? How will the app
   verify the separation, which the offer cannot show?
7. Is keeping the store key on the same disk as the store file (G5) the right
   trade between losing frames at a restart and what a disk image reveals?
8. Should SwapPayment and TxStatus be added to the ProVerif model? Is the
   confirmation code's grinding bound (about 10^-6 per pairing, CONNECT §4.5)
   better argued in a computational model?
9. Is the Cloudflare token limited to the one zone? Can a narrower DNS-01
   delegation replace it, such as a CNAME to a separate validation zone?
10. Should the release build pin the relay's and mailbox's TLS certificates or
    keys, since one token on both servers controls DNS-01 issuance?

## 8. Contradictions between sources

- CONNECT §3 requires a relay "operated by a party other than the
  directory's". The testnet deployment has none [deployment]: G1.
- CONNECT §8 says a PUT carries no credential and no proof of work. The front
  limits upload bytes per client address, but neither the front nor the relay
  limits the number of PUTs.
- The constant-time check (`constant-time-valgrind`, Docker) and cargo-mutants
  do not cover `app/native`.
