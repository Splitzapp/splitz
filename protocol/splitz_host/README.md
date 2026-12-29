# splitz_host

What a Zcash wallet needs around `package:splitz_core`:

- signing and checking entries (Ed25519);
- sealing entries for a relay (XChaCha20-Poly1305);
- storing bills and syncing them;
- keeping bill keys and the signing identity;
- swaps and a bill's history.

It has no screens and does not need Flutter. Your wallet implements `SplitsWallet`:
who it speaks as, how it sends, and where its secrets go (`../SPEC.md` §15).

To add it to a wallet, see `../INTEGRATING.md`.
