![Splitz](.github/assets/banner.png)

# Splitz

Split bills with anyone and settle them in shielded Zcash. Splitz never holds
your keys: your own wallet shows each payment, signs it and sends it.

https://github.com/user-attachments/assets/1d1866e9-2de1-4517-a205-1997aeec91cf

Four people share a bill. Nik pays Kamal and Tony in one shielded
transaction from Vizor, Josh pays Tony, and each payee confirms what
arrived.

## Try It

**[Try it on your Android phone](docs/TESTNET.md)** with free test coins.

## What It Does

- Split each expense among the people who shared it. Invite them by QR code or
  by a code they paste.
- See who owes whom, cut down to the fewest payments.
- Pay everyone you owe in one shielded transaction. This needs a wallet that
  supports [zeconnect](https://github.com/zeconnect/zeconnect), an encrypted
  session with post-quantum key agreement (X25519 + ML-KEM-768).
- Pay a debt owed in USDC through a NEAR Intents swap, or settle in cash.
- A payment counts once the person paid confirms it.

## Good to Know

- This code has not had an external audit.
- Only Unified Addresses with an Orchard receiver are paid. Transparent and
  Sapling addresses are refused.
- A USDC swap deposit goes to a transparent address, so its amount and
  timing are public on chain.
- Bills are stored encrypted on the device. The relay that syncs them sees
  encrypted entries and when they arrive, not what is in them.
- Release builds send all traffic over Tor.
- The post-quantum protection covers the session between Splitz and your
  wallet. Payments on chain use Zcash's own cryptography.
- Most of the code and documentation here was written with AI tools (Claude
  Code). The maintainer directs the work and is responsible for all of it.

## For Developers

- [Build and test](docs/BUILDING.md)
- [The bill protocol](protocol/README.md) and
  [how the app applies it](docs/APP.md)
- [Threat model](docs/THREAT-MODEL.md) and [privacy policy](docs/PRIVACY.md)

## License

MIT or Apache-2.0, at your option.
