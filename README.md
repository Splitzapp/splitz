![Splitz](.github/assets/banner.png)

# Splitz

Splitz is an app for splitting bills with anyone and settling them in
shielded Zcash. It never holds your keys: your own wallet shows its
approval screen, signs and sends every payment.

https://github.com/user-attachments/assets/1d1866e9-2de1-4517-a205-1997aeec91cf

Four people share a bill. Nik pays Kamal and Tony in one shielded
transaction from Vizor, Josh pays Tony, and each payee confirms what
arrived.

## Try It

**[Try it on your Android phone](docs/TESTNET.md)** with free test coins.

## Features

- Create a bill, add expenses, and split each one among the people who
  shared it.
- Invite people by QR code or by a code they paste.
- See who owes whom, cut down to the fewest payments.
- Pay everyone you owe in one shielded transaction from a connected wallet.
  Paying in ZEC needs a wallet that supports zeconnect.
- Pay a debt owed in USDC through a NEAR Intents swap, or settle in cash.
- A payment counts once the person paid confirms it.
- Pays Unified Addresses with an Orchard receiver only (into Ironwood after
  NU6.3); transparent addresses, and Sapling addresses since NU8 (ZIP 219),
  are refused.
- Bills are stored encrypted on the device and sync through a relay that
  only holds encrypted entries.
- Release builds send all traffic over Tor.

## Connecting a Wallet

Splitz pairs with a wallet over [zeconnect](https://github.com/zeconnect/zeconnect),
an encrypted session with post-quantum key agreement (X25519 + ML-KEM-768).
Open the pairing offer in the wallet and check that both screens show the
same 6-digit code. After that, the wallet gets each payment request on its
own approval screen.

## Repository

| | |
|---|---|
| `app/` | The Flutter app. |
| `protocol/` | The bill protocol: specification, Dart and Rust implementations, and the bill relay. |
| `docs/` | `BUILDING.md`, how to build and test; `APP.md`, how the app applies the protocol; `THREAT-MODEL.md`; `PRIVACY.md`, the privacy policy. |

## Notes

- Splitz never holds spending keys. Your wallet builds, signs and sends
  every payment.
- The post-quantum protection covers the session between Splitz and your
  wallet. Payments on chain use Zcash's own cryptography.
- Most of the code and documentation here was written with AI tools (Claude
  Code). The maintainer directs the work and is responsible for all of it.
- This code has not had an external audit.
- A USDC swap deposit goes to a transparent address, so its amount and
  timing are public on chain.
- The bill relay sees encrypted entries and when they arrive, not what is
  in them.

## License

MIT or Apache-2.0, at your option.
