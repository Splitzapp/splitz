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

- Split expenses and see who owes whom, in the fewest payments.
- Pay everyone you owe in one shielded transaction, from a wallet that supports
  [zeconnect](https://github.com/zeconnect/zeconnect).
- Pay a USDC debt through a swap in your wallet, or settle in cash.

## Good to Know

- This code has not had an external audit.
- A USDC swap deposit is public on chain.
- The connection to your wallet is post-quantum encrypted. Payments on chain use
  Zcash's own cryptography.
- Most of the code and documentation here was written with AI tools (Claude
  Code). The maintainer directs the work and is responsible for all of it.

## For Developers

[Build and test](docs/BUILDING.md) · [Bill protocol](protocol/README.md) ·
[App](docs/APP.md) · [Threat model](docs/THREAT-MODEL.md) ·
[Privacy](docs/PRIVACY.md)

## License

MIT or Apache-2.0, at your option.
