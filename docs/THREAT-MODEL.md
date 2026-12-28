# Splitz and zeconnect — threat model

Status: draft for external audit. Covers the Splitz app (`app/`, specified
in `docs/APP.md`, cited APP §n) and the zeconnect protocol and servers it
uses (the zeconnect repository, spec `docs/CONNECT.md`, cited CONNECT §n,
and its swap extension `docs/SWAP.md`, cited SWAP §n).
Paths under `app/` are relative to this repository; paths under
`zeconnect/` are relative to the zeconnect repository. A cell that names no source reads "none found".

Statements about the running testnet deployment that the source tree does
not record are marked **[deployment]**. They describe operations, not code,
and are to be confirmed with the operator.

## 1. Scope and assets

In scope: the Flutter app and its native library (`app/native`, zeconnect
binding plus Arti Tor); the zeconnect core (`zeconnect/core/src`), mailbox
directory and Oblivious HTTP gateway (`zeconnect/mailbox/src/lib.rs`), relay
(`zeconnect/mailbox/src/bin/zeconnect-ohttp-relay.rs`), TLS front
(`zeconnect/tls-front/src/main.rs`) and deploy kit (`zeconnect/mailbox/deploy`).

Out of scope: the paired wallet's internals (it builds, proves, signs and
broadcasts, CONNECT Abstract); the Splitz Bill Protocol
(`protocol/SPEC.md`) beyond where the app applies it; the NEAR
Intents provider. Bill sharing and sync (APP §10) are covered in §6 G10.

| Asset | Where it lives | Property |
|---|---|---|
| Who pays whom (payees, labels, bill membership) | bill logs sealed at rest (APP §1); payment requests inside the session (CONNECT §6.2) | confidentiality, unlinkability |
| Amounts | bill logs; requests; status answers (CONNECT §6.3-§6.5) | confidentiality, integrity |
| Txids | status answers; `zeconnect_tx/<txid>` records (APP §1) | confidentiality |
| Session keys (root, chains, mailbox secrets, request code key) | `SecureSessionStore`, `app/lib/src/connect/controller.dart` | confidentiality, forward secrecy |
| Pairing secrets (`psk`, `skA`, offer) | memory only during pairing (`AppPairing.create` in `ConnectController.startPairing`, `controller.dart`) | confidentiality until consumed or expired (300 s) |
| Identity seed (Ed25519) and bill storage key | `KeychainSecrets`, `app/lib/src/bills/keychain_secrets.dart` | confidentiality |
| Wallet spending authority | the wallet only; the app holds no spending or viewing key (APP §1 "Never holds") | the app can only ask; the wallet approves |
| Gateway private key (X-Wing seed) | `/opt/zeconnect/var/mailbox/gateway.seed`, mode 0600 (`zeconnect/mailbox/src/bin/zeconnect-mailbox.rs`; unit `zeconnect-mailbox.service`) | confidentiality (no forward secrecy, CONNECT §8) |
| TLS key and Cloudflare DNS token | `/opt/zeconnect/var/tls/`, `/opt/zeconnect/cloudflare.token` (`install.sh`, `zeconnect-cert.service`) | confidentiality |
| Availability | mailbox frames, in a file sealed under a key on the same host (`zeconnect/mailbox/src/lib.rs`) | delivery within retention R |

## 2. Actors and trust boundaries

| Actor | Trusted for | Not trusted for |
|---|---|---|
| App (A) | its own bills, building requests, showing codes | holding funds (holds none) |
| Wallet (W) | approval, building exact outputs, truthful status answers | — its status answers are its word, not proof (CONNECT §8) |
| Mailbox / gateway operator | storing frames, availability | frame content, client addresses (CONNECT §3) |
| OHTTP relay operator | forwarding, not colluding with the gateway (CONNECT §3, §3.1) | content, mailbox ids |
| Network observer | nothing | — |
| Tor network (Arti 0.48.0, `app/native/Cargo.toml`) | hiding the app's IP from the relays and price sources | content (TLS end to end, `app/native/src/tor.rs`) |
| DNS, WebPKI CAs, Let's Encrypt, Cloudflare | name resolution and TLS for transport | mailbox content (OHTTP keys pinned by `keys_hash`, CONNECT §3.1) |
| Device thief | nothing | — |
| Malicious app on the same device | nothing | — |
| Malicious peer (another bill participant) | nothing beyond what they sign | — |
| Price sources (Coinbase, Binance) | rates | — every refresh makes the same two requests, carrying no amount, address or bill (`app/lib/src/bills/prices.dart`) |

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

Boundaries: (B1) offer channel A→W; (B2) device ↔ relay over Tor+TLS;
(B3) relay ↔ gateway over TLS; (B4) gateway ↔ directory store (in process);
(B5) app ↔ OS secure storage; (B6) app ↔ third-party HTTP APIs over Tor;
(B7) server host ↔ other services on the same host.

## 3. Assumptions

| # | Assumption | Source |
|---|---|---|
| A1 | The offer channel (camera, OS intent, Universal Link) is confidential until W reads it | CONNECT §2.1, §8; ProVerif models it as private channel `oob` (`zeconnect/model/connect.pv`) |
| A2 | X-Wing (X25519 + ML-KEM-768) is IND-CCA; its proof is published, the draft is not a standard | CONNECT §1, §8 |
| A3 | The relay and the gateway are run by different, non-colluding parties | CONNECT §3 ("operated by a party other than the directory's"), §3.1; relay header `zeconnect-ohttp-relay.rs`. **Does not hold today** [deployment] |
| A4 | The person compares the 6-digit confirmation code before the session is stored; pairing with a wallet on the same device may instead be confirmed by the wallet's return to the app, which is bound to the session | CONNECT §4.4 (MUST), §2.2; the app stores the session on `ConnectController.confirmCodes` or on that return (`takeReturn`), `controller.dart` |
| A5 | The wallet pays exactly the request's outputs and reports in-doubt sends as status 3 | CONNECT §6.2 rule 9, §6.3 |
| A6 | Release builds use Tor for every request and have no direct path | `chooseHttpRoute`, `app/lib/main.dart`; `app/lib/src/tor_route.dart`; APP §2 |
| A7 | Release builds refuse a dev-relay or debug native library | `requireReleaseLibrary`, `app/lib/main.dart` |
| A8 | The OS keychain/keystore protects stored secrets at rest | `KeychainSecrets`, `keychain_secrets.dart` (iOS `first_unlock_this_device`); Android: flutter_secure_storage 11.2.0 (`app/pubspec.lock`) with `resetOnError: false`, so a failed read is reported rather than wiping every item; the Keystore mechanism is not verified here |
| A9 | Primitives are correct: libcrux KEM/HKDF/SHA-2/ChaCha20-Poly1305 and hpke-rs | pinned in `zeconnect/core/Cargo.toml` |
| A10 | The wallet's own network route is the wallet's responsibility | APP §2 (override of SPEC §15.5) |

## 4. STRIDE

### 4.1 Pairing (offer, handshake, confirmation)

| Threat | Mitigation (source) | Residual risk |
|---|---|---|
| S: attacker who sees the QR pairs in W's place | one-time offer, A accepts one message 1 (CONNECT §2); 300 s TTL (`startPairing`, `controller.dart`; CONNECT §2); confirmation code (CONNECT §4.4, §4.5); session stored only after confirm (`confirmCodes`, `controller.dart`) | relies on the person comparing codes; code is 6 digits (CONNECT §4.4) |
| S: app installed under the wallet's Android id receives the offer | explicit intent with `setPackage`, registry not learned from device (CONNECT §2.1; `wallet_handoff.dart`); the offer is handed only to a package signed with a certificate whose SHA-256 the registry entry lists (`MainActivity.kt` `signedWithOneOf`), and no button is shown for an entry that lists none | Vizor's released signing-certificate digest is not in the registry yet, so Android shows no "Open in Vizor" and pairing uses the QR code |
| S: another app sends W a `zeconnect.action.PAIR` intent | W treats the extra as untrusted (CONNECT §2.1) and shows the package Android says it came from (§2.2) | the sender learns W's WalletHello before confirmation (CONNECT §2.1, §8); it can use Splitz's name in its own offer, and a second offer ends the pairing in progress (§2.2) |
| T: tamper with handshake frames | AEAD with transcript `h` as AD; commit check of `pkA` (CONNECT §4.1-§4.3); proven: `inj-event(WAccepted) ==> inj-event(AAccepted)` and msg-1 authentication (`model/connect.pv`, `model/run.sh`) | proof assumes A1 and abstract IND-CCA KEM (`connect.pv`) |
| I: offer leaks after pairing | `skA` deleted after message 1, `skE` after message 2 (CONNECT §4.2, §4.3); forward secrecy queried in phase 1 with `psk, skA` leaked (`connect.pv`, `run.sh`) | before pairing completes, offer holder can pair (CONNECT §2) |
| I: offer in a browser on iOS | offer in URL fragment, never sent to a server (CONNECT §2.1); `universalLinksOnly` (`ios/Runner/AppDelegate.swift`) | iOS button disabled until the wallet claims the link (`wallet_handoff.dart`, `iosLinkConfirmed: false`) |
| D: wallet on regtest in release | refused before confirmation (`allowRegtest`, `regtestRefusedWords`, `controller.dart`; CONNECT §6.1) | — |
| E: pairing grants spending | none needed: app holds no keys; wallet approves each request (CONNECT preamble; APP §1) | pairing grants TxStatus disclosure of any txid (CONNECT §8) |

### 4.2 Session (messages, rekey, revoke)

| Threat | Mitigation (source) | Residual risk |
|---|---|---|
| S/T: forged or altered request/result | per-message AEAD keys, id as AD (CONNECT §5.2); proven injective agreement for request, result, query, answer (`connect.pv`, `run.sh`) | ProVerif covers one request, one result, one query, one rekey (`connect.pv`); swaps (0x16/0x17), TxStatus (0x14/0x15 stand in by shape, `connect.pv`) not modelled; Revoke modelled only from the accepter (`connect.pv`) |
| T: replay of a frame | ids never reused, message keys deleted after use, receive window (CONNECT §3 "Which layer", §5.2) | none found beyond spec; state-machine tests not inspected for this document |
| R: wallet denies or misstates a send | status 3 in-doubt rule (CONNECT §6.3); request code (CONNECT §6.2.1) | status answers are the wallet's word (CONNECT §8); no on-chain proof |
| I: state compromise exposes past traffic | rekey every 20 messages / 1 day, old root overwritten (CONNECT §5.3); controls `leak_state`, `leak_old_root` (`run.sh`) | captured state exposes the current epoch, which the saved root can re-open (at most 20 messages or a day from its start before a rekey is offered; longer while the peer is away and the offer waits), and the request code key (`run.sh`) |
| D: lost RekeyAccept | re-sent offer after `RESEND` = 14 days (CONNECT §5.3) | up to 14 days in which new-epoch frames do not reach the offerer (CONNECT §8) |
| E: app pays transparent / TEX | receiver-typecode decision (CONNECT §6.2 rule 1); `check_payee` (`zeconnect/core/src/payment.rs`) | — |
| E: app redirects funds via labels | labels restricted, shown beside the address (CONNECT §6.2 rule 8) | label is the app's unauthenticated claim (CONNECT §6.2 rule 8) |

### 4.3 Transport (Tor, OHTTP, relay, TLS front)

| Threat | Mitigation (source) | Residual risk |
|---|---|---|
| S: fake gateway key configuration | config used only if hash equals offer's `keys_hash` (CONNECT §3.1; `app/lib/src/connect/mailbox.dart`); `SPLITZ_KEYS_HASH` required in every build (`main.dart`) | — |
| S: DNS/CA hijack of relay or mailbox name | TLS (webpki roots) to relay (`tor.rs`) and relay→gateway (`zeconnect-ohttp-relay.rs`); OHTTP sealed under pinned key | hijacker can drop traffic and see relay-level metadata; Cloudflare token with Zone:DNS:Edit (`zeconnect-cert.service` comment) on both servers [deployment] enables this |
| T: relay alters requests/answers | OHTTP AEAD; client treats unopenable answer as lost (CONNECT §3.1; `mailbox.dart`) | — |
| I: relay sees client IP | app over Tor (`chooseHttpRoute`, `main.dart`); per-host circuit isolation, and a circuit per bill channel to the bill relay (`tor.rs`, `TorRoute.isolated`); timer ticks pull bills apart in random order (`BillBook.syncSpread`); DNS resolved at exit (`tor.rs`) | the first sync after start, a refresh and the push on hide reach the bill relay together, so their timing can group a device's bills; mailbox requests share the host circuit; wallet IP depends on the wallet's route (A10) |
| I: relay + gateway link IP to ids | operator separation (A3) | **void today**: same operator [deployment]; leaked gateway key + relay records link addresses to ids (CONNECT §8) |
| I: size/type leakage | fixed 4096-byte frames; 5303 / 4208-byte OHTTP messages (CONNECT §3, §3.1) | message-1 frames distinguishable (CONNECT §8) |
| D: relay or front exhaustion | front: 512 connections, 10 s handshake, 120 s lifetime (`MAX_CONNECTIONS`, `HANDSHAKE_TIMEOUT`, `CONNECTION_LIFETIME`, `tls-front/src/main.rs`); mailbox and relay: 1024 connections, 10 s for the head and for the body, 120 s per connection, a declared or sent body over the frame bound answered 400 unread, a failed accept retried (`LIMITS`, `zeconnect/mailbox/src/http.rs`) | the relay's front gives each client address 256 KiB/s of upload, about 47 requests a second, and makes a sender past it wait (`--upload-rate`, `tls-front/src/main.rs`; set in `mailbox/deploy/install.sh`); it cannot tell a PUT from a GET, and Tor exits give an attacker many addresses, so it bounds one host, not many; the front's 512 slots allow 128 per client address (`PER_ADDRESS`), and four addresses fill them |
| E: front as open proxy | upstream must be loopback (`tls-front/src/main.rs`) | — |

### 4.4 Mailbox directory and host

| Threat | Mitigation (source) | Residual risk |
|---|---|---|
| T: overwrite a held frame | 409 on occupied id (`mailbox/src/lib.rs`; CONNECT §3) | id empty after delete/expiry can be refilled; session refuses (CONNECT §3) |
| R: operator denies holding data | none needed: holds only sealed frames, "no logs and no client addresses" (`mailbox/src/lib.rs`) | systemd journal still receives startup lines (`zeconnect-mailbox.rs`) |
| I: operator reads frames | frames are AEAD output (CONNECT §3) | timing of PUT/GET/DELETE visible (CONNECT §8) |
| D: storage flood | `--max-frames` cap, 503 when full; the deploy kit holds 1 000 000 frames (`zeconnect-mailbox.service`); retention R = 14 days (`lib.rs`); receivers poll every id they can open at start and every 30 minutes, so lost frames do not hide later ones (CONNECT §5.2) | no PUT credential and no proof of work: clients that send enough PUTs block all parties until frames pass R (CONNECT §8) |
| D: restart loses frames | the deploy kit seals the store file under the key in `store.key` (`--store-key-file`, `Store::open_file`, `lib.rs`) and loads it at start, so frames held at a restart are held again until R (`tests/store.rs` `a_kept_key_holds_frames_across_a_restart`; `deploy/test.sh` restarts the unit and reads the journal); a lost request stays pending, recovered by RequestStatusQuery (CONNECT §3) | see G5 |
| E: service compromise reaches secrets | systemd hardening: `NoNewPrivileges`, `ProtectSystem=strict`, `MemoryDenyWriteExecute`; one user per unit: `zeconnect-mailbox` owns `var/mailbox` (0700), `zeconnect-cert` owns `var/lego` and the Cloudflare token (0600), `zeconnect-front` reads `var/tls` by group, the relay runs as a dynamic user with `var` inaccessible (units in `mailbox/deploy/units/`, `install.sh`) | G7: root on the host reads all three secrets |
| E: co-hosted services | install touches nothing else on the host (`install.sh` header) | servers also run unrelated production nginx [deployment]; a compromise there is outside these units' sandboxes only to the extent systemd isolates them — not assessed |

### 4.5 App on device

| Threat | Mitigation (source) | Residual risk |
|---|---|---|
| I: device thief reads bills | bills sealed with XChaCha20-Poly1305, key in keychain (`sealed_storage.dart`); iOS `first_unlock_this_device` (`keychain_secrets.dart`) | after first unlock the keychain item is readable by the app process; no app-level PIN found |
| I: a reinstall reuses the last install's identity | keychain items cleared on a start that finds the support directory empty (`clearKeychainLeftBehind`, `left_behind.dart`; APP §1) | an install that holds any file keeps its items |
| I: backups copy secrets | Android `allowBackup="false"` and extraction rules (`AndroidManifest.xml`); iOS Tor and bills dirs excluded (`backup_exclusion.dart`, `billsDir` in `main.dart`; `AppDelegate.swift`); keychain this-device-only | Bill file names (bill ids, txids, swap references) are not sealed and stay readable to anyone with the app's files on the device; a refused iOS exclusion leaves them in that start's backup |
| I: screen capture | Android `FLAG_SECURE` in profile and release builds (`MainActivity.kt`); iOS covers window when inactive (APP §1) | iOS cannot refuse a foreground screenshot (APP §1) |
| I: clipboard keeps a copied code or address | copied only on the person's tap, through `copySensitive` (`app/lib/src/sensitive_clipboard.dart`): Android marks the clip `EXTRA_IS_SENSITIVE`; iOS copies local-only (no Universal Clipboard) and expires it after 300 s | the app sets no expiry on Android, so the clip can stay until replaced; a keyboard that keeps its own clipboard history may ignore the sensitive flag; an invite code is the bill's key |
| I: keyboard learns codes and addresses | invite and answer codes, addresses, txids and the refund address are typed with keyboard learning, autocorrect and suggestions off (`enableIMEPersonalizedLearning: false`) | a keyboard that ignores the flag |
| I: timing of bill sealing and signing | XChaCha20-Poly1305 and Ed25519 from package:cryptography 2.9.0, whose default off the web is its pure-Dart implementation (`browser_cryptography_when_not_browser.dart:64`); its Ed25519 computes with `BigInt` (`ed25519_impl.dart`) | not constant time; exploiting it needs a local timing oracle, none shown |
| I: session keys in Secure Enclave | not used; session bytes in Keychain/Keystore (`controller.dart`) — X25519 cannot live in the Secure Enclave, which holds P-256 keys only | a process-level compromise reads session state |
| T: UI computes wrong amount | screens render values from core/host (APP §5) | nothing in the shipped code checks it; review and tests only |
| E: debug build shipped | release refuses http relays and dev-relay/debug native library (`requireReleaseLibrary`, `main.dart`) | — |

### 4.6 Swaps and third-party APIs

| Threat | Mitigation (source) | Residual risk |
|---|---|---|
| T: wrong chain or asset delivered | asset+chain matched together, exactly one (SWAP §2 rule 3); chains listed exactly once (APP §9) | USDC address shape unchecked by the app (APP §9) |
| R: swap recorded as paid on ZEC leg only | confirmed by recipient (SWAP §2 result; APP §9) | deposit address, provider, reference are the wallet's word (CONNECT §8) |
| I: deposit public | person told on screen (APP §9 step 1; SWAP §2 rule 6) | see §6 G6 |
| D: provider down / quote expires | refund to an address of the wallet's own account (SWAP §2 rule 5) | refund depends on the provider |

## 5. LINDDUN

| Threat | Mitigation (source) | Residual risk |
|---|---|---|
| Linkability: mailbox ids of one session | ids from per-epoch, per-direction mailbox secrets, never reused (CONNECT §5.1, §5.2) | directory links a GET to its DELETE and their timing (CONNECT §8); relay groups requests sharing a Tor circuit (`tor.rs`) |
| Linkability: client to mailbox ids | OHTTP relay + separate operator (CONNECT §3) + Tor (APP §2) | same operator today [deployment]: Tor alone hides the app's IP; the wallet's IP is hidden only if the wallet uses an anonymising route (CONNECT §3.1 "SHOULD") |
| Linkability: swap deposit to payout | none (public by design) | anyone with the public quote can match deposit and payout (CONNECT §8) |
| Identifiability: app user to relay | Tor in release, no toggle (APP §2; `main.dart`) | debug builds send direct (`main.dart`) |
| Identifiability: payee to swap provider | Splitz contacts no swap provider (APP §9) | the paired wallet's provider learns amount and payout address from the wallet's quote (SWAP §2) |
| Non-repudiation: session frames | symmetric AEAD keys shared by both ends (CONNECT §5.2), so a frame is not proof to a third party | none found |
| Non-repudiation: bill entries | none found | entries are signed with the Ed25519 identity (APP §1, §11 `SplitsSigner`); a participant holding a log can show another's signed entry |
| Detectability: new pairing | none | message-1 frames distinguishable (CONNECT §8) |
| Detectability: use of Splitz/zeconnect | uniform sizes (CONNECT §3.1) | relay learns a request is for this directory (CONNECT §8); Tor use visible to a local observer, no bridge configuration found (`tor.rs`) |
| Disclosure: wallet history to the app | wallet may answer 4 beyond its own limit (CONNECT §8) | any paired app learns, 90 txids per query, which are in the wallet's history and amounts received (CONNECT §6.5, §8) |
| Disclosure: request ids across sessions | wallet answers from this session's record (CONNECT §6.4) | a wallet using a shared record leaks to a second app (CONNECT §8) |
| Disclosure: price fetches | over Tor (APP §2) | price sources see a Tor exit fetching ZEC rates; not assessed further |
| Unawareness | deposit publicity shown before send (APP §9); confirmation and request codes (CONNECT §4.4, §6.2.1) | request code is 20 bits, compared by a person (CONNECT §8) |
| Non-compliance | none found | `docs/PRIVACY.md` states what is kept and for how long: 14 days at the mailbox, 180 at the bill relay |

## 6. Known gaps and residual risks

- **G1 Same operator for relay and mailbox** [deployment]: mailbox at
  `mailbox.splitz.fyi:8443` and relay at `relay.splitz.fyi:8443`, run by one
  operator.
  CONNECT §3's separation, on which the OHTTP unlinkability rests, does not
  hold. The kit refuses only the same host name (`install.sh`, "the relay
  and the mailbox need different hosts"), not the same operator. App IPs
  remain hidden by Tor; wallet IPs depend on the wallet.
  Planned: independent operators for the relay and for mailboxes. Each
  offer names its own `relay` and `ohttp_relay` (CONNECT §2), so this
  needs deployment and app configuration, not a protocol change. One relay
  that carries both the app and the wallet can still link their addresses, so
  the wallet needs a relay of its own (CONNECT §8).
- **G2 Pairing authentication.** CONNECT §4.5 says authentication reduces to
  X-Wing and the secrecy of the offer channel, with no classical-only
  signature. The offer channel itself is non-cryptographic (camera, OS
  intent, Universal Link); the iOS link's binding to the wallet rests on
  the AASA file served over WebPKI TLS (CONNECT §2.1), which is classical.
- **G3 CONNECT §8, the main points:** msg-1 frames distinguishable; directory sees
  timing, and can group the ids of one poll; relay sees addresses, and the
  relay the app names sees the wallet's; gateway key has no forward secrecy;
  saved session state opens the current epoch; an app's name is its own
  claim; offer channel trusted and Android id unauthenticated;
  intent sender learns WalletHello; X-Wing is a draft; status answers are the wallet's word; lost RekeyAccept recovered
  only at re-send; 20-bit request code; public swap deposit and payout;
  no memos in TxStatus; TxStatus discloses any txid's presence; shared
  request records leak; no PUT credential, a bounded frame store.
- **G4 What ProVerif does not cover.** `model/run.sh` runs five models:
  `connect.pv`, `handoff.pv` (the same-device pairing), `ohttp.pv`,
  `relay.pv` (what operators can link) and `move.pv` (a design study). Not
  covered: OHTTP is modelled separately in `ohttp.pv`
  (request and answer secrecy against the relay and network, injective
  agreement on the answer); padding and the unprotected
  error answers; mailbox ids and timing; of the confirmation code, the
  6-digit truncation and the commitment's part in keeping either side
  from choosing its nonce after seeing the other's (the model shows only
  that equal whole codes mean one root, with the offer seen or not, and a
  control that a code without `pkA` and `pkE` loses this); Revoke (§5.4)
  beyond one sent by the accepter; SwapPayment (SWAP §2); withdrawing a
  request and the wallet's pairing confirmation (CONNECT §6.7); the access
  messages (ACCESS); TxStatus
  beyond the shared query shape; out-of-order delivery and `MAX_SKIP`;
  multiple sessions per wallet; X-Wing's hybrid
  structure (one abstract IND-CCA KEM, `connect.pv`); privacy properties
  (no equivalence queries found). The accept copy is sent unconditionally,
  a superset of §5.3 (`connect.pv`).
- **G5 Mailbox store on restart** [deployment]: the deploy kit keeps held
  frames across a restart under the key in `store.key` (zeconnect
  `032228d`, `Store::open_file`); the deployed servers run zeconnect
  `3f68837`, which includes it. Whoever reads both
  `store.key` and the store file learns what the running mailbox holds:
  sealed frames, ids and PUT times.
- **G6 USDC deposit publicity** (APP §9; SWAP §2,
  §3): the ZEC deposit address is transparent; amount and timing are public
  and linkable to the payout. The provider also learns the recipient and
  the payer's refund address.
- **G7 Service identity on servers** [deployment]: each unit runs as its
  own user (zeconnect `f842c0e`; §4.4), and each unit's mount namespace
  also hides the secrets it does not use (`InaccessiblePaths=` in
  `mailbox/deploy/units/*.service`, checked through `/proc/PID/root` by
  `mailbox/deploy/test.sh`); the deployed servers run zeconnect `3f68837`,
  which includes it. Root on the host reads all three secrets either way; a
  token with Zone:DNS:Edit lets its holder re-point names and obtain
  certificates for them.
- **G8 Engineering controls:** `zeconnect/ci.sh` runs tests (the wallet
  package's on macOS), the
  Rust/Python differential, the ProVerif models, cargo-deny, cargo-audit,
  cargo-vet, a fuzz pass per target, and a secret-independence check of
  the built binary under Valgrind (`zeconnect/ct/`, aarch64/NEON only; the
  x86_64 AVX2 path is not checked; reports allowed only at matrix-A
  rejection sampling and the X25519 result flag, each justified in
  `ct/tool/run.sh`). `ci.sh --mutants` runs cargo-mutants on core and
  fails on any surviving mutant not excluded with its reason in
  `core/.cargo/mutants.toml`, and the same for mailbox, tls-front and
  ffi, where none is missed (zeconnect `69c3752`, `fee4e89`, `7798e6b`);
  cargo-vet lists most crates as exemptions. Each repository's
  `.github/workflows/ci.yml` runs its `ci.sh` lanes on every push to main:
  zeconnect's with 60 s per fuzz target, and weekly 600 s per target plus
  cargo-mutants; splitz's protocol lanes and the app's host tests. The checks of the app's own
  Rust library, Tor included (`app/tool/supply.sh`: cargo-deny, cargo-audit,
  cargo-vet), are run by hand, and nothing checks the Dart packages for
  advisories. The deployed
  servers run zeconnect `3f68837` [deployment].
- **G9 Storage flood** (CONNECT §3, §8): the relay's front holds each
  client address to 256 KiB/s of upload and the store holds 1 000 000
  frames [deployment], but a PUT carries neither a credential nor a proof
  of work, so senders using many addresses (Tor exits) can still fill the
  store and hold it full for R. A proof of work per PUT is not built:
  Equi-X, the puzzle Tor's onion services use, has implementations
  (`equix`, `hashx` crates; tevador's C) only under LGPL-3.0, which
  zeconnect's `deny.toml` refuses.

- **G10 Bill relay** (APP §10, SPEC §15.5): a relay sees, per channel
  (SHA-256 of the bill id), blob sizes and when each is read and written;
  it never sees the id, and every blob is sealed under the bill key
  (§11.3). It deletes a channel nobody writes to for 180 days. The fixed 30 s schedule hides which bill is open, not that the
  app is running. Sync goes over `route`, so over Tor in release. A shared
  code is a bearer credential with no revocation (§11.1); anyone who saw it
  reads and writes the bill for good. The relay is a Cloudflare Worker
  (`protocol/tools/relay/cloudflare`,
  `splitz-bill-relay.splitzbills.workers.dev`) [deployment]:
  Cloudflare learns the timing above and the Tor exit of each call, and can
  drop or withhold blobs, which shows as a sync error or a missing entry,
  not as a forged one. The Workers Free plan answers at most 100 000
  requests a day per account; past that, sync fails until the next UTC day.
  At one fetch per bill per 30 s tick, that is 2 880 a day for each bill on
  each running device, so about 34 such pairs fill it with no attacker.
  The Durable Object store allows 5 000 000 rows read and 100 000 written a
  day on that plan; a channel is held in segment rows of up to 1 MiB, so a
  fetch reads about one row per segment plus 3, and a push writes about 5
  however many blobs it carries. A push also costs its work (SPEC §15.5);
  a fetch costs nothing, so the request bound is the one a stranger can
  exhaust.
- **G11 Payments steered by invented members** (SPEC §6.3, §10.5): joining a
  bill costs nothing, so one person can add members of their own, record
  payments to them and confirm those as them. The fold takes the
  confirmations, the balances move, and netting can ask an honest payer to
  pay that person what they owe somebody else. The amount a payer owes does
  not change, only to whom it goes. The payer's line names each person whose
  debt the payment covers, the amount, and whom to ask (APP §4,
  `BillView.reroutedWords`; SPEC §14.2). Nothing refuses it: honest netting
  gives the same plan.
- **G12 A lost phone.** The app has no backup: its identity and any bill not
  shared are lost with it. A shared bill is still on the other phones and,
  while it is kept, on the relay.

## 7. Open questions for the auditor

1. Is the confirmation code (6 digits, CONNECT §4.4) sufficient as
   the only defence against a seen QR, given the app stores the session
   only after confirm (`controller.dart`) but the wallet's
   behaviour is outside this tree?
2. What is the SHA-256 of the signing certificate the released Vizor is
   signed with on Android (the Play app-signing key, not the upload key)?
   The handoff checks it (`MainActivity.kt`), and refuses until it is listed.
3. Which keystore mechanism does flutter_secure_storage 11.2.0 use on
   Android with default options, and does it meet MASVS L2?
4. Does per-host circuit isolation (`tor.rs`) give the relay enough
   to group one client's requests, and should each mailbox request use a
   fresh isolation token?
5. Does rustls with the ring provider (`tor.rs`) negotiate a
   post-quantum TLS group? TLS carries only OHTTP-sealed frames, so this
   affects metadata, not frame content.
6. Is a non-colluding relay operator available before mainnet, and how
   will the app verify the separation (it cannot from the offer)?
7. Is a store key kept on the same disk as the store file (G5) the right
   trade between losing frames at a restart and what a disk image reveals?
8. Should the unmodelled messages (SwapPayment, TxStatus) be added
   to the ProVerif model, and is the confirmation code's grinding bound
   (about 10^-6 per pairing, CONNECT §4.5) better argued in a computational model?
9. Is the Cloudflare token scoped to the one zone only, and can it be
   replaced with a narrower DNS-01 delegation (e.g. a CNAME to a dedicated
   validation zone)?
10. Should the release build pin the relay and mailbox TLS certificates or
    keys, given DNS-01 issuance depends on one token on both servers?

## 8. Contradictions between sources

- CONNECT §3 requires a relay "operated by a party other than the
  directory's"; the testnet deployment does not meet it [deployment].
- CONNECT §8: PUTs carry no credential and no proof of work; the front
  caps upload bytes per client address (`--upload-rate`, above), but
  neither it nor the relay (`zeconnect-ohttp-relay.rs`) limits the number
  of PUTs.
- The binary constant-time check and cargo-mutants run in `zeconnect/ci.sh` only as `constant-time-valgrind`
  (Docker) and with `--mutants`; neither covers app/native.
