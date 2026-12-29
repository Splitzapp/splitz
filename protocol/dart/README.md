# splitz_core

The Splitz shared-bill protocol in Dart: splits, settlement, the bill's log and Zcash
payment requests.

- `../SPEC.md`: the protocol.
- `../INTEGRATING.md`: adding it to a wallet.

## Tests

Run them from a checkout of the repository:

```
cd protocol/dart && dart test
```

The package itself does not include the tests, because the test cases
(`protocol/vectors`) are outside it. If your copy of them is not at `../vectors`, set `SPLITZ_VECTORS` to its
path.

## Licence

MIT or Apache-2.0, at your option.
