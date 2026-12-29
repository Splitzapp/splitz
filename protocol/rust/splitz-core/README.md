# splitz-core

The Splitz shared-bill protocol in Rust: splits, settlement, the bill's log and Zcash
payment requests.

- `../../SPEC.md`: the protocol.
- `../../INTEGRATING.md`: adding it to a wallet.

## Tests

Run them from a checkout of the repository:

```
cd protocol/rust && cargo test
```

The crate itself does not include the tests, because the test cases
(`protocol/vectors`) are outside it. If your copy of them is not at `../../vectors`, set `SPLITZ_VECTORS` to its
path. In a checkout, the tests **fail** when the cases are missing.

## Licence

MIT or Apache-2.0, at your option.
