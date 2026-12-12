# splitz_app

The Splitz app for iOS and Android: bills split between people and settled
in shielded Zcash through a paired wallet, over zeconnect. The app holds no
spending key. docs/APP.md specifies it; docs/THREAT-MODEL.md covers its
threats.

## Build

    tool/native.sh      # splitz_native and both Dart bindings; zeconnect at ../../zeconnect
    flutter run --dart-define=SPLITZ_KEYS_HASH=<keys_hash>

A debug build needs a zeconnect mailbox and relay on the development
machine (zeconnect's README, "Mailbox directory"); the hash is the
`keys_hash` line the mailbox prints at start.

## Test

    tool/test.sh                                   # host tests, with the native library and a local mailbox
    flutter test integration_test/<name>_test.dart -d <device>   # on a simulator or emulator;
                                                   # each file's header names its --dart-define flags
    tool/supply.sh                                 # app/native Rust tests, cargo deny, audit and vet

The protocol packages the app uses are in ../protocol (splitz_core in
dart/, splitz_host).
