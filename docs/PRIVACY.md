# Splitz privacy policy

Splitz is an app for splitting bills and settling them from a Zcash wallet.
It has no accounts, no analytics, no advertising, no tracking and no crash
reporting. This page says what it keeps on your phone, what leaves it, and
who can see what.

## On your phone

- **Bills** — names you give people, amounts, notes, and the transaction
  ids of payments — are kept in the app's own storage, sealed under a key
  held in the phone's keychain (iOS) or keystore (Android), and left out of
  device backups.
- **The connection to your wallet** (its keys and state) is kept in the
  keychain or keystore.
- **The camera** is used only to scan a code someone shows you. The picture
  is read on the phone and is not stored or sent.

Splitz never holds the keys that spend your money. Your wallet builds,
approves and sends every payment, on its own screen.

## What leaves your phone

Every request the app makes goes over Tor, so none of the services below
sees your IP address. What each one does see:

| Service | Why the app contacts it | What it can see |
|---|---|---|
| The mailbox and its relay (run by Splitz) | Carrying messages between Splitz and your wallet | Encrypted messages of a fixed size and when they are sent and fetched; the relay passes them on without being able to read them, and the mailbox stores them without knowing who sent them. The mailbox keeps no logs and no client addresses, and deletes a message after 14 days. Splitz runs both today, so it could link what the relay sees with what the mailbox sees; the app sends this traffic over Tor, so neither sees your IP address. Independent operators are planned for both. |
| The bill relay (a Cloudflare Worker run by Splitz) | Keeping a bill you share in sync between the people on it | For each shared bill, a hash of its id, the size of each encrypted update and when it is read or written. Every update is encrypted under the bill's key, which the relay never has. A bill nobody updates for 180 days is deleted. Cloudflare, which hosts the relay, sees the same. |
| Coinbase and Binance public price APIs | Showing amounts in your currency | Which exchange rate is asked for, and when. |
| The Tor network | Carrying all of the above | Tor relays see encrypted traffic; none of them sees both your address and the service you reach. |

When you connect a wallet, Splitz hands the wallet a pairing code, by QR
code or by opening the wallet app. On Android 15 and later, while the
wallet app is open for this, Android lists Splitz as running and may show
a "Connecting to" notification naming the wallet, until the wallet has
answered or the attempt ends, and for at most three minutes. When you share a bill, the share code is
what lets someone read and add to it: anyone you give it to can do that, and
it cannot be withdrawn.

## Payments

Payments are made by your wallet on the Zcash blockchain, to shielded
addresses, which keep the amount and the people paid private. One exception
is your choice: paying a debt in USDC uses a swap run by your wallet. The
swap's ZEC deposit address is transparent, so the amount and time of that
deposit are public on the blockchain, and the swap provider learns where
the USDC goes. The app says this before you pay that way.

## Children

Splitz is not directed at children and collects no personal information
from anyone.

## Changes

Changes to this policy are made in this file; its history shows every
version.

## Contact

Questions about privacy: open an issue at
<https://github.com/Splitzapp/splitz/issues>. Report a security problem
privately as described in [SECURITY.md](../SECURITY.md).
