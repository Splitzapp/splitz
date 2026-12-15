// On an Android emulator: the "launchAndroid" call MainActivity answers.
// This app's own package has a launcher activity and opens; a package no
// phone has answers notInstalled, whatever wallets the device carries.
//
//   flutter test integration_test/open_wallet_test.dart -d <android device>
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';

const self = WalletEntry(
  name: 'Splitz',
  androidPackage: 'app.splitz.splitz_app',
  iosLinkPrefix: 'https://splitz.invalid/zeconnect/pair',
  iosLinkConfirmed: false,
);

const absent = WalletEntry(
  name: 'Absent',
  androidPackage: 'invalid.splitz.absent',
  iosLinkPrefix: 'https://splitz.invalid/absent',
  iosLinkConfirmed: false,
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('launchAndroid opens an installed package and reports a missing one', (t) async {
    final h = WalletHandoff(platform: HandoffPlatform.android, registry: const [self, absent]);
    expect(await h.launch(absent), HandoffResult.notInstalled);
    expect(await h.launch(self), HandoffResult.opened);
  });
}
