![Splitz](.github/assets/banner.png)

# Splitz

Split bills with anyone and settle them in Zcash, shielded by default. Your own
wallet approves and sends every payment; Splitz never holds your keys.

**[Try it on your Android phone](docs/TESTNET.md)** with free test coins.

## Demo

https://github.com/user-attachments/assets/1d1866e9-2de1-4517-a205-1997aeec91cf

## Features

- Split expenses and invite people by QR code or a code they paste.
- See who owes whom, in the fewest payments.
- Pay everyone you owe in ZEC in one transaction.
- Shielded addresses by default; transparent ones by choice, marked as public.
- Pay a USDC debt through a swap in your wallet, or settle in cash.
- Bills are encrypted on your device and when they sync.

## How It Works

Splitz connects to your wallet over
[zeconnect](https://github.com/zeconnect/zeconnect), a post-quantum encrypted
session. Each payment request opens on the wallet's own approval screen. A
payment counts once the person paid confirms it. For someone you added by
hand, the bill's creator confirms.

No wallet for real money supports zeconnect yet. You can try it with the
[test wallet](https://github.com/zeconnect/zeconnect-test-wallet).

## Note

- This code has not had an external audit.
- Payments to transparent addresses and USDC swap deposits are public on chain.
- The post-quantum protection covers the session with your wallet. Payments on
  chain use Zcash's own cryptography.
- Most of the code and documentation here was written with AI tools (Claude
  Code). The maintainer directs the work and is responsible for all of it.

## For Developers

[Build and test](docs/BUILDING.md) · [Bill protocol](protocol/README.md) ·
[App](docs/APP.md) · [Threat model](docs/THREAT-MODEL.md) ·
[Privacy](docs/PRIVACY.md)

## License

MIT or Apache-2.0, at your option.
