/// "Open" and the wallet's name, beside a request or swap waiting for the paired wallet.
library;

import 'package:flutter/material.dart';

import '../src/connect/controller.dart';
import '../src/connect/wallet_handoff.dart';

/// What the person does while [what] waits for the paired wallet. The wallet
/// is told of a request only when it next reads the mailbox (CONNECT §3), so
/// it has to be opened: by name when this device can open it, otherwise as
/// the person's own, which may be on another device.
String waitingWords(ConnectController c, [String what = 'it']) =>
    'Open ${c.openableWallet?.name ?? 'your wallet'} to approve $what. '
    'Splitz is waiting for its answer.';

/// Brings the paired wallet to the front, where its approval screen shows
/// what is waiting ([ConnectController.openWallet]). Shown only when the
/// wallet is on this device and this platform can open it
/// ([ConnectController.openableWallet]); otherwise nothing.
class OpenWalletButton extends StatefulWidget {
  const OpenWalletButton({super.key, required this.controller});
  final ConnectController controller;

  @override
  State<OpenWalletButton> createState() => _OpenWalletButtonState();
}

class _OpenWalletButtonState extends State<OpenWalletButton> {
  String? _problem;

  Future<void> _open(WalletEntry w) async {
    final r = await widget.controller.openWallet();
    if (!mounted) return;
    setState(
      () => _problem = switch (r) {
        HandoffResult.opened => null,
        HandoffResult.notInstalled => "${w.name} isn't installed.",
        HandoffResult.untrusted =>
          "The ${w.name} on this phone isn't the real app.",
        HandoffResult.failed => 'Could not open ${w.name}.',
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.controller.openableWallet;
    if (w == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        FilledButton.tonal(
          key: const Key('openWallet'),
          onPressed: () => _open(w),
          child: Text('Open ${w.name}'),
        ),
        if (_problem != null)
          Text(
            _problem!,
            key: const Key('openWalletProblem'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    );
  }
}
