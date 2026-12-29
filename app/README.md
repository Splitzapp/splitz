# splitz_app

The Splitz app for iOS and Android. It splits bills between people and asks your
own wallet to pay them. It holds no spending key.

- What it does: [docs/APP.md](../docs/APP.md)
- Threats: [docs/THREAT-MODEL.md](../docs/THREAT-MODEL.md)
- Tools and setup: [docs/BUILDING.md](../docs/BUILDING.md)

## Build

Clone zeconnect beside this repository and start its mailbox and relay, as
BUILDING.md says. Then, in this directory:

```bash
tool/native.sh      # native library and Dart bindings
flutter run --dart-define=SPLITZ_KEYS_HASH=<keys_hash>
```

`<keys_hash>` is what the mailbox prints at start.

## Test

```bash
tool/test.sh        # tests on your computer
tool/supply.sh      # Rust tests, licences and advisories of app/native
flutter test integration_test/<name>_test.dart -d <device>
```

The last one runs on a simulator or emulator. The top of each file names the
`--dart-define` flags it needs.
