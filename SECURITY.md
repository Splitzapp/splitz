# Security

## Reporting a vulnerability

Report it privately through GitHub: the repository's **Security** tab, then
**Report a vulnerability**
(<https://github.com/Splitzapp/splitz/security/advisories/new>). Do not open
a public issue for a vulnerability.

Include the affected component and commit, the steps or a proof of concept
that reproduce it, and what an attacker gains. The reply comes in the same
private advisory.

## Scope

| Path | Component |
|---|---|
| `app/` | The iOS and Android app. |
| `protocol/` | The bill protocol: specification, Dart and Rust implementations. |
| `protocol/tools/relay/` | The bill relay. |

The connection between the app and a wallet is zeconnect, which has its own
repository; report it at
<https://github.com/zeconnect/zeconnect/security/advisories/new>.
Wallets and the swap provider are separate projects.

## Status

- The code has not had an external audit. Do not use it with money you
  cannot afford to lose.
- Only `main` is supported. The testnet app is for trying it with test coins.
- Known gaps and residual risks are listed in
  [docs/THREAT-MODEL.md](docs/THREAT-MODEL.md) §6. A report is still
  welcome when it shows a path that section does not cover.
