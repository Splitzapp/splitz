# Security

## Reporting a vulnerability

Report it privately at
<https://github.com/Splitzapp/splitz/security/advisories/new> (the
repository's **Security** tab, then **Report a vulnerability**). Do not open a
public issue.

Include the component and commit, the steps or a proof of concept, and what an
attacker gains. We reply in the same private advisory.

## Scope

| Path | Component |
|---|---|
| `app/` | The iOS and Android app |
| `protocol/` | The bill protocol: specification, Dart and Rust implementations |
| `protocol/tools/relay/` | The bill relay |

The connection between the app and a wallet is zeconnect, a separate
repository. Report its problems at
<https://github.com/zeconnect/zeconnect/security/advisories/new>.
Wallets and the swap provider are separate projects.

## Status

- The code has not had an external audit. Do not use it with money you cannot
  afford to lose.
- Only `main` is supported. Use the testnet app only with test coins.
- [docs/THREAT-MODEL.md](docs/THREAT-MODEL.md) §6 lists the known gaps. Report
  any path it does not cover.
