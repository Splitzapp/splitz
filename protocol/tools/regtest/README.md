# A chain of our own

This test starts a private Zcash chain (regtest), pays a splitz payment request on
it, and reads the payee's balance. It proves that **a request this library writes
becomes a mined payment of the right amount**. The other lanes stop at the URI.

## Use

Needs Docker and Rust.

```
tools/regtest/run.sh up      # derive the miner address, start the node,
                             #   mine past coinbase maturity, start lightwalletd
tools/regtest/run.sh prove   # sync, shield, render, parse, send, check
tools/regtest/run.sh down    # tear the chain down, state and all
```

- The first `prove` downloads the Sapling proving parameters, about 51 MB, and
  checks them against the hashes in `zcash_proofs`.
- `prove` can run again without `down`: it opens a new wallet each time and checks
  how much the balance changed.
- `RUST_LOG=zcash_client_backend=info` shows the sync.

## What `prove` does

1. Creates a throwaway wallet with the spending account and the payee account, and
   syncs the chain.
2. Shields the mined coins into Orchard.
3. Renders one payer's obligation as a ZIP 321 URI and parses it with
   librustzcash's `zip321`.
4. Builds, proves, signs and broadcasts the payment.
5. **Compares the change in the payee's Orchard balance with the amount splitz
   named.**

## Limits

- Upgrades are active through NU5 only (`zebrad.toml.in`). So this proves a payment
  into the Orchard pool, not into Ironwood.
- `lightwalletd` has no arm64 image, so it runs emulated and slower on arm64.

## If you change it

- **Mine with the `generate` RPC.** `internal_miner = true` does nothing: the
  released `zebrad` image is built without that feature.
- **Keep the wallet's network parameters equal to the chain's.** They are set in the
  prover and in `zebrad.toml.in`. With testnet parameters the sync records nothing,
  and later calls fail with "chain height unknown". The prover compares the node's
  branch id with its own first.
- **Create both accounts before the sync.** A new account queues the whole chain for
  scanning again. `propose_transfer` then fails with `Insufficient balance
  (have 0, …)`, although the wallet summary shows the notes as spendable.
- **Shield only coins with 100 confirmations.** Mined coins cannot be spent earlier,
  but the input selector may still pick them, and the node then rejects the
  transaction.
