# Splitz privacy policy

Splitz is an app for splitting bills and paying them from your Zcash wallet.
It has no accounts, no analytics, no advertising, no tracking and no crash
reports.

## On your phone

- **Bills and payments.** Splitz keeps the names you give people, amounts,
  notes, payment addresses and transaction ids in its own storage. They are
  encrypted with a key held in the phone's keychain (iOS) or keystore
  (Android), and left out of device backups. File names are not encrypted;
  some contain a bill, transaction or swap id.
- **The connection to your wallet.** Its keys and state are kept in the
  keychain or keystore.
- **The camera.** Splitz uses it only to scan a code someone shows you. The
  picture is read on the phone and is not stored or sent. Splitz never uses
  the microphone or your photos.

Splitz never holds the keys that spend your money. Your wallet builds,
approves and sends every payment, on its own screen.

## What leaves your phone

The app sends every request over Tor, a network that hides your IP address.
So the mailbox, the relays and the price services below do not see your IP
address from Splitz.

| Service | What it is for | What it can see | How long it is kept |
|---|---|---|---|
| The mailbox and its relay, both run by Splitz | Carry messages between Splitz and your wallet | When encrypted messages, all the same size, are sent and fetched. Neither can read them. The mailbox does not know who sent them, and keeps no logs and no IP addresses. | The mailbox deletes a message after 14 days. |
| The bill relay, run by Splitz on Cloudflare | Keeps a bill you share in sync between the people on it | For each shared bill: a scrambled form (hash) of its id, the size of each encrypted update, and when it is written or read. It cannot read the updates, because it never has the bill's key. Cloudflare sees the same. | A bill nobody updates for 180 days is deleted. A phone that still has the bill uploads it again. |
| Coinbase and Binance public price services | Show amounts in your currency | Which exchange rate is asked for, and when | Splitz does not control this |
| The Tor network | Carries all of the above | Encrypted traffic. No single Tor relay sees both your IP address and the service you reach. | Splitz does not control this |

- **Splitz runs both the mailbox and its relay today**, so it could link what
  the two see. Independent operators are planned for both.
- **Your wallet reaches the same relay in its own way.** Unless your wallet
  uses Tor, the relay sees your wallet's IP address.

## What other people and apps receive

- **Your wallet.** When you connect a wallet, Splitz opens the wallet app with
  a pairing code. When you pay, the wallet receives the names, addresses and
  amounts of the people being paid. On Android 15 and later, Android may list
  Splitz as running while it waits for the wallet to connect, for at most
  three minutes.
- **People you share a bill with.** Anyone who has the share code can read the
  bill and add to it. You cannot withdraw a share code.

## Payments

Your wallet makes payments on the Zcash blockchain. Paying a shielded address
keeps the amount and the person paid private. Two kinds of payment are public:

**To a transparent address.** Anyone can see the address, the amount and the
time. Splitz asks before it takes such an address, and marks it as public before
you pay.

**In USDC.** Your wallet swaps ZEC for USDC, and then:

- the amount and time of the ZEC deposit are public on the Zcash blockchain;
- the USDC payment is public on its own blockchain;
- the swap provider learns where the USDC goes.

Before you pay, the app says that the deposit and the USDC payment are public.

## Children

Splitz is not directed at children and collects no personal information from
anyone.

## Changes

Changes to this policy are made in this file. Its history shows every version.

## Contact

Ask about privacy at <https://github.com/Splitzapp/splitz/issues>. Report a
security problem privately, as [SECURITY.md](../SECURITY.md) describes.
