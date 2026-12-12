// On an Android emulator: the "launchAndroid" call MainActivity answers.
// This app's own package has a launcher activity and opens; Vizor, absent
// from the emulator, answers notInstalled.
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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('launchAndroid opens an installed package and reports a missing one', (t) async {
    final h = WalletHandoff(platform: HandoffPlatform.android, registry: const [self, vizor]);
    expect(await h.launch(vizor), HandoffResult.notInstalled);
    expect(await h.launch(self), HandoffResult.opened);
  });
}
