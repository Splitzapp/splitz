/// The network a build is made for (docs/APP.md §1, "Testnet build").
library;

import 'ffi/zeconnect_ffi.dart' show Network;

const _network = String.fromEnvironment('SPLITZ_NETWORK');

/// Whether this is the testnet build: `--dart-define=SPLITZ_NETWORK=test`.
/// It installs beside the mainnet app under its own application id and name
/// (android/app/build.gradle.kts reads the same define), pairs only with a
/// wallet on testnet, and marks every screen TESTNET.
final bool testnetBuild = isTestnetBuild(_network);

/// `test` names the testnet build; unset or `main` is the ordinary one. Any
/// other value stops the app: a misspelt network must not fall back to
/// mainnet.
bool isTestnetBuild(String defined) => switch (defined) {
      '' || 'main' => false,
      'test' => true,
      _ => throw StateError('SPLITZ_NETWORK must be main or test'),
    };

/// The network an address is checked against while no wallet is paired
/// (BillBook.network): testnet in a testnet or debug build, else mainnet.
Network payNetwork({required bool debug, required bool testnet}) =>
    debug || testnet ? Network.test : Network.main;
