/// The home screen: pair, confirm the code, the bills, and a direct payment
/// to typed addresses. It renders what ConnectController and BillBook hold
/// and computes no amounts.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:splitz_host/splitz_host.dart' show shortForm;

import '../src/bills/bill_book.dart';
import '../src/bills/prices.dart';
import '../src/connect/controller.dart';
import '../src/connect/payee.dart';
import '../src/connect/wallet_handoff.dart';
import '../src/ffi/zeconnect_ffi.dart';
import '../src/settle_form.dart';
import '../src/bills/usdc_assets.dart' show caipShown;
import 'payouts.dart' show swapAssetName;
import 'bills.dart';
import 'chrome.dart';
import 'consent_button.dart';
import 'logo.dart';
import 'open_wallet.dart';
import 'public_address.dart';

class Home extends StatefulWidget {
  const Home({
    super.key,
    required this.controller,
    required this.book,
    required this.handoff,
  });
  final ConnectController controller;
  final BillBook book;

  /// Opens a wallet on this phone with the offer (CONNECT §2.1).
  final WalletHandoff handoff;

  @override
  State<Home> createState() => _HomeState();
}

/// The person's answer to "Disconnect wallet?".
enum _Disconnect { now, cancelFirst }

class _HomeState extends State<Home> {
  /// Pairing is shown at the top: "Connect Zcash wallet" scrolls there.
  final _scroll = ScrollController();

  ConnectController get controller => widget.controller;
  BillBook get book => widget.book;
  WalletHandoff get handoff => widget.handoff;

  /// True while a dialog of [_tell] is up.
  bool _telling = false;

  @override
  void initState() {
    super.initState();
    controller.addListener(_tell);
    WidgetsBinding.instance.addPostFrameCallback((_) => _tell());
  }

  @override
  void dispose() {
    controller.removeListener(_tell);
    _scroll.dispose();
    super.dispose();
  }

  /// Says over any screen, until the person has read it, that a wallet
  /// approved a pairing this app is not waiting for (CONNECT §2.2), and that
  /// a cancelled request had already been paid (§6.7).
  Future<void> _tell() async {
    if (!mounted || _telling) return;
    if (controller.unaskedApproval) {
      await _notice('unaskedApproval', 'Connection not asked for', unaskedApprovalWords, 'unaskedOk');
      controller.dismissUnasked();
    } else if (controller.paidAnyway.isNotEmpty) {
      await _notice('paidAnyway', 'Already paid', paidAnywayWords, 'paidAnywayOk');
      await controller.dismissPaidAnyway();
    }
  }

  Future<void> _notice(String key, String title, String words, String okKey) async {
    _telling = true;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(words, key: Key(key)),
        actions: [
          TextButton(
            key: Key(okKey),
            onPressed: () => Navigator.pop(c),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    _telling = false;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, book, ?book.prices]),
      builder: (context, _) {
        final c = controller;
        // Prices past their age are read again, quietly; a failed read
        // shows as "Prices unavailable" and is not retried by itself.
        if (book.prices case final p?
            when p.refreshed && p.error == null && p.stale) {
          WidgetsBinding.instance.addPostFrameCallback((_) => p.refresh());
        }
        // Nothing to show yet: the first-open screen.
        if (book.loaded &&
            book.bills.isEmpty &&
            book.directPays.isEmpty &&
            !book.keyLost &&
            book.error == null &&
            c.phase == Phase.unpaired) {
          return _Welcome(controller: c, book: book);
        }
        return Scaffold(
          bottomNavigationBar: BottomActions(
            children: [
              FilledButton(
                key: const Key('newBill'),
                onPressed: book.loaded
                    ? () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              NewBillScreen(book: book, controller: controller),
                        ),
                      )
                    : null,
                child: const Text('Start a bill'),
              ),
              SecondaryButton(
                key: const Key('joinBill'),
                onPressed: book.loaded
                    ? () => openJoinBill(context, book, controller)
                    : null,
                child: const Text('Join a bill'),
              ),
            ],
          ),
          body: SafeArea(
            bottom: false,
            child: ListView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(16, 56, 16, 24),
              children: [
                // Same wordmark, size and inset as the welcome screen.
                // The chip sits at the right while it fits beside the
                // wordmark, and under it at large text sizes.
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  runSpacing: 8,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(left: 8),
                      child: SplitzLogo(size: 96),
                    ),
                    // Shown only when prices could not be read; a tap
                    // retries. Old prices are read again without a word.
                    if (book.prices case final prices?
                        when prices.error != null)
                      _PricesChip(prices: prices),
                  ],
                ),
                const SizedBox(height: 20),
                if (c.otherAppApproved)
                  const NoticeCard(
                    textKey: Key('otherAppApproved'),
                    message: otherAppApprovedWords,
                    error: true,
                  ),
                if (c.error != null)
                  NoticeCard(
                    textKey: const Key('error'),
                    message: c.error!,
                    error: true,
                  ),
                if (c.walletLeaving)
                  const NoticeCard(
                    textKey: Key('walletLeaving'),
                    message: walletLeavingWords,
                  ),
                // Pairing under way is shown first, where the person who
                // just tapped "Connect Zcash wallet" is looking.
                if (c.phase == Phase.offering) ...[
                  ..._offering(c),
                  const SizedBox(height: 16),
                ],
                if (c.phase == Phase.confirming) ...[
                  ..._confirming(c),
                  const SizedBox(height: 16),
                ],
                WalletCard(
                  controller: c,
                  book: book,
                  onConnect: () {
                    if (_scroll.hasClients) _scroll.jumpTo(0);
                    c.startPairing();
                  },
                ),
                BillsPanel(
                  book: book,
                  controller: c,
                  newBillButton: false,
                  pricesLine: false,
                ),
                if (c.phase == Phase.paired) ...[
                  const SectionLabel('Pay addresses directly'),
                  DirectPayPanel(controller: c, book: book),
                  const SizedBox(height: 16),
                ],
                // Listed paired or not: kept direct payments outlive the
                // pairing they went out over.
                if (c.requests.isNotEmpty)
                  ListCard(
                    title: c.phase == Phase.paired ? null : 'Direct payments',
                    children: [
                      for (final r in c.requests)
                        RequestTile(request: r, controller: c),
                    ],
                  ),
                if (c.phase == Phase.paired) ...[
                  const SizedBox(height: 16),
                  Center(
                    child: OutlinedButton(
                      key: const Key('disconnect'),
                      onPressed: () => _confirmDisconnect(c),
                      child: const Text('Disconnect wallet'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  /// Asks before disconnecting: the pairing cannot be restored, and a send
  /// still waiting on the wallet gets no answer over a new one. Requests that
  /// can be cancelled may be cancelled first, which keeps the wallet
  /// connected for its answer (CONNECT §5.4).
  Future<void> _confirmDisconnect(ConnectController c) async {
    final waiting = widget.book.answersAwaited;
    final cancellable = c.cancellable;
    final choice = await showDialog<_Disconnect>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Disconnect wallet?'),
        content: Text(
          cancellable.isNotEmpty
              ? 'A payment from Splitz is still waiting on this wallet. Cancel '
                    'it first and disconnect once your wallet has answered. If '
                    'you disconnect now, Splitz never learns whether it was '
                    'paid, and pairing again does not bring the answer back: '
                    'you check the wallet yourself for what it sent.'
              : waiting
              ? 'A payment from Splitz is still waiting on this wallet. After '
                    'disconnecting, its answer never reaches Splitz, and '
                    'pairing again does not bring it back: you check the '
                    'wallet yourself for what it sent.'
              : 'Splitz forgets this pairing. To pay from this wallet again '
                    'you pair it again.',
          key: const Key('disconnectWords'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(cancellable.isEmpty ? 'Cancel' : 'Keep connected'),
          ),
          TextButton(
            key: const Key('disconnectYes'),
            onPressed: () => Navigator.of(context).pop(_Disconnect.now),
            child: Text(cancellable.isEmpty ? 'Disconnect' : 'Disconnect anyway'),
          ),
          if (cancellable.isNotEmpty)
            TextButton(
              key: const Key('disconnectCancelFirst'),
              onPressed: () => Navigator.of(context).pop(_Disconnect.cancelFirst),
              child: const Text('Cancel the payment first'),
            ),
        ],
      ),
    );
    switch (choice) {
      case _Disconnect.now:
        await c.disconnect();
      case _Disconnect.cancelFirst:
        for (final id in cancellable) {
          await c.cancelRequest(id);
        }
      case null:
        break;
    }
  }

  /// A pairing of §2.2: the offer went to the wallet on this phone, and
  /// neither a QR code nor a confirmation code is shown for it. Splitz is
  /// in front only for its turn (§2.2 step 3), about a second.
  List<Widget> _handingOff(ConnectController c, String wallet) => [
    HandoffWaiting(
      controller: c,
      wallet: wallet,
      onCancel: c.awaitingReturn ? c.rejectCodes : c.cancelPairing,
    ),
  ];

  /// The wallets on this phone, with no QR code: a pairing is handed to a
  /// wallet on this device (CONNECT §2.1). Wallets this build cannot hand an
  /// offer to are listed, not tappable.
  List<Widget> _offering(ConnectController c) => [
    if (c.handingOffTo != null)
      ..._handingOff(c, c.handingOffTo!.name)
    else ...[
      Text(
        'Connect Zcash wallet',
        key: const Key('connectTitle'),
        style: Theme.of(context).textTheme.titleMedium,
      ),
      const SizedBox(height: 4),
      const Text('Pick the wallet on this phone.'),
      const SizedBox(height: 12),
      OpenInWallet(wallets: handoff.wallets, open: c.handOffTo),
      for (final name in [
        if (!handoff.wallets.any((w) => w.name == vizor.name)) vizor.name,
        ...otherWallets,
      ])
        ListTile(
          key: Key('noConnect-$name'),
          enabled: false,
          title: Text(name),
          subtitle: const Text("Can't connect to Splitz yet"),
        ),
      TextButton(onPressed: c.cancelPairing, child: const Text('Cancel')),
    ],
  ];

  List<Widget> _confirming(ConnectController c) => c.awaitingReturn
      ? _handingOff(c, c.handingOffTo?.name ?? c.wallet!.walletName)
      : [
          Text('Paired with ${c.wallet!.walletName}?'),
          const SizedBox(height: 8),
          const Text('Check that your wallet shows the same code:'),
          const SizedBox(height: 12),
          Center(
            child: Text(
              c.confirmationCode!,
              key: const Key('confirmCode'),
              style: const TextStyle(fontSize: 32, letterSpacing: 4),
            ),
          ),
          const SizedBox(height: 16),
          if (!c.canConfirm)
            const Text('Sending to your wallet…', key: Key('msg2Pending')),
          ConsentButton(
            buttonKey: const Key('codesMatch'),
            onPressed: c.canConfirm ? c.confirmCodes : null,
            child: const Text('The codes match'),
          ),
          TextButton(
            key: const Key('codesDiffer'),
            onPressed: c.canReject ? c.rejectCodes : null,
            child: const Text('They are different'),
          ),
        ];
}

/// How long the connecting line stands alone before the approval hint and
/// Cancel join it: past Splitz's own turn (§2.2), which takes about a second.
const handoffHintDelay = Duration(seconds: 5);

/// A pairing handed to a wallet on this phone: "Connecting to [wallet]…".
/// Shown on its own for [handoffHintDelay] after Splitz comes to the front,
/// so Splitz's turn in the middle of the exchange reads as one step; a
/// person still here after that (they came back before approving) is told
/// to approve in [wallet], with the seconds left
/// ([ConnectController.handoffSecondsLeft]), and can cancel. Time spent
/// behind the wallet does not count: Android keeps Splitz's timers running
/// there. Once a return for another app has arrived
/// ([ConnectController.otherAppApproved]) both are shown at once, so an app
/// that keeps bringing Splitz to the front does not hide them.
class HandoffWaiting extends StatefulWidget {
  const HandoffWaiting({
    super.key,
    required this.controller,
    required this.wallet,
    required this.onCancel,
  });
  final ConnectController controller;
  final String wallet;
  final VoidCallback onCancel;

  @override
  State<HandoffWaiting> createState() => _HandoffWaitingState();
}

class _HandoffWaitingState extends State<HandoffWaiting> {
  Timer? _tick;
  late final AppLifecycleListener _front;
  var _waited = Duration.zero;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      setState(() => _waited += const Duration(seconds: 1));
    });
    _front = AppLifecycleListener(
      onHide: () => setState(() => _waited = Duration.zero),
      onShow: () => setState(() => _waited = Duration.zero),
    );
  }

  @override
  void dispose() {
    _tick?.cancel();
    _front.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hint = _waited >= handoffHintDelay || widget.controller.otherAppApproved;
    final left = widget.controller.handoffSecondsLeft ?? 0;
    final clock = '${left ~/ 60}:${(left % 60).toString().padLeft(2, '0')}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Connecting to ${widget.wallet}…',
                key: const Key('handoffWaiting'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ],
        ),
        if (hint) ...[
          const SizedBox(height: 8),
          Text(
            'Approve Splitz in ${widget.wallet} to finish ($clock left).',
            key: const Key('approveInWallet'),
          ),
          TextButton(
            key: const Key('handoffCancel'),
            onPressed: widget.onCancel,
            child: const Text('Cancel'),
          ),
        ],
      ],
    );
  }
}

/// A button named for each wallet the registry offers on this platform.
/// [open] hands the pairing over ([ConnectController.handOffTo]).
class OpenInWallet extends StatefulWidget {
  const OpenInWallet({super.key, required this.wallets, required this.open});
  final List<WalletEntry> wallets;
  final Future<HandoffResult> Function(WalletEntry wallet) open;

  @override
  State<OpenInWallet> createState() => _OpenInWalletState();
}

class _OpenInWalletState extends State<OpenInWallet> {
  String? _problem;

  Future<void> _open(WalletEntry w) async {
    final r = await widget.open(w);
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
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final w in widget.wallets)
        FilledButton(
          key: Key('openIn-${w.name}'),
          onPressed: () => _open(w),
          child: Text(w.name),
        ),
      if (_problem != null)
        Text(
          _problem!,
          key: const Key('handoffProblem'),
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
    ],
  );
}

/// The dark card at the top of the home screen: the wallet this app is
/// connected to and what it declared, or the offer to connect one, over
/// this device's standing across every bill (BillBook's [standings]).
class WalletCard extends StatelessWidget {
  const WalletCard({
    super.key,
    required this.controller,
    required this.book,
    required this.onConnect,
  });
  final ConnectController controller;
  final BillBook book;
  final VoidCallback onConnect;

  static const _fg = Color(0xFFF7F7F7);
  static const _soft = Color(0xFFD4D4D4);
  static const _ground = Color(0xFF2E3232);

  @override
  Widget build(BuildContext context) {
    final w = controller.phase == Phase.paired ? controller.wallet : null;
    final text = Theme.of(context).textTheme;
    final lines = [
      for (final s in standings(book.bills)) ...[
        if (s.owedToMe > 0) "You're owed ${fiatText(s.owedToMe, s.currency)}",
        if (s.iOwe > 0) 'You owe ${fiatText(s.iOwe, s.currency)}',
      ],
    ];
    final open = book.bills.where((b) => !b.allEven).length;
    final chip = BoxDecoration(
      border: Border.all(color: const Color(0xFF626767)),
      borderRadius: BorderRadius.circular(14),
    );
    Widget pill(String words, {Key? key}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: chip,
      child: Text(
        words,
        key: key,
        style: text.bodySmall?.copyWith(color: _fg),
      ),
    );
    return Container(
      key: const Key('walletCard'),
      margin: const EdgeInsets.only(top: 4, bottom: 8),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _ground,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Row(
            spacing: 10,
            children: [
              Icon(
                w != null
                    ? Icons.shield_outlined
                    : Icons.account_balance_wallet_outlined,
                color: _fg,
                size: 20,
              ),
              Expanded(
                child: Text(
                  w != null && controller.awaitingWallet
                      ? 'Waiting for ${w.walletName} to confirm the connection'
                      : w != null
                      // zeconnect's key agreement is X-Wing: X25519 + ML-KEM-768.
                      ? 'Post-quantum session | ${w.walletName} connected'
                      : controller.phase == Phase.unpaired
                      ? 'No wallet connected'
                      : 'Connecting a wallet…',
                  key: w != null ? const Key('walletName') : null,
                  style: text.bodySmall?.copyWith(
                    color: const Color(0xFFE1E1E1),
                  ),
                ),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              Text(
                lines.isEmpty
                    ? (book.bills.isEmpty ? 'No bills yet' : 'All settled')
                    : lines.first,
                key: const Key('standing'),
                style: text.headlineSmall?.copyWith(
                  color: _fg,
                  fontSize: 26,
                  fontWeight: FontWeight.w500,
                  letterSpacing: -0.4,
                ),
              ),
              for (final l in lines.skip(1))
                Text(l, style: text.bodyMedium?.copyWith(color: _soft)),
              if (open > 0)
                Text(
                  open == 1 ? 'on 1 open bill' : 'across $open open bills',
                  key: const Key('openBills'),
                  style: text.bodyMedium?.copyWith(color: _soft),
                ),
            ],
          ),
          if (w != null && controller.awaitingWallet)
            Text(
              walletUnconfirmedWords,
              key: const Key('walletUnconfirmed'),
              style: text.bodySmall?.copyWith(color: _soft),
            ),
          if (w != null)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                pill(switch ((w.multiRecipient, paymentsPerRequest(w))) {
                  (true, final int n) => 'Pays up to $n people at once',
                  (true, null) => 'Pays several people at once',
                  (false, _) => 'Pays one person per request',
                }, key: const Key('walletPays')),
              ],
            )
          else if (controller.phase == Phase.unpaired) ...[
            Text(
              'Connect a Zcash wallet to settle up: it pays everyone at '
              'once. Splitz never holds keys.',
              style: text.bodySmall?.copyWith(color: _soft),
            ),
            OutlinedButton(
              key: const Key('pair'),
              onPressed: onConnect,
              child: const Text('Connect Zcash wallet'),
            ),
          ],
        ],
      ),
    );
  }
}

/// The live-price state in a pill; a tap reads the prices again.
class _PricesChip extends StatelessWidget {
  const _PricesChip({required this.prices});
  final LivePrices prices;

  @override
  Widget build(BuildContext context) => ActionChip(
    key: const Key('refreshPrices'),
    label: Text(
      prices.error != null
          ? 'Prices unavailable'
          : !prices.refreshed
          ? 'Reading prices…'
          : 'Prices up to date',
      key: const Key('pricesStatus'),
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurface,
      ),
    ),
    tooltip: prices.error ?? 'Refresh prices',
    onPressed: prices.refresh,
  );
}

/// The first-open screen, shown while there are no bills and no wallet:
/// what Splitz does, then a first bill or a wallet.
class _Welcome extends StatelessWidget {
  const _Welcome({required this.controller, required this.book});
  final ConnectController controller;
  final BillBook book;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    Widget point(IconData icon, String title, String detail) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 14,
      children: [
        Container(
          width: 40,
          height: 40,
          // On the list's card: the page colour in light mode, a step
          // lighter than the card in dark.
          decoration: BoxDecoration(
            color: theme.brightness == Brightness.light
                ? theme.colorScheme.surface
                : theme.colorScheme.outlineVariant,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 20, color: theme.colorScheme.onSurface),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              Text(
                title,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(detail, style: muted),
            ],
          ),
        ),
      ],
    );
    return Scaffold(
      key: const Key('welcome'),
      bottomNavigationBar: BottomActions(
        children: [
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              key: const Key('newBill'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      NewBillScreen(book: book, controller: controller),
                ),
              ),
              child: const Text('Start your first bill'),
            ),
          ),
          SizedBox(
            width: double.infinity,
            child: SecondaryButton(
              key: const Key('joinBill'),
              onPressed: () => openJoinBill(context, book, controller),
              child: const Text('Join a bill'),
            ),
          ),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              key: const Key('pair'),
              onPressed: controller.startPairing,
              child: const Text('Connect Zcash wallet'),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 56, 24, 24),
          children: [
            const Align(
              alignment: Alignment.centerLeft,
              child: SplitzLogo(size: 96),
            ),
            const SizedBox(height: 20),
            Text(
              'Split the bill. Keep it between you.',
              style: theme.appBarTheme.titleTextStyle?.copyWith(
                fontSize: 40,
                height: 42 / 40,
                letterSpacing: -1.2,
              ),
            ),
            const SizedBox(height: 32),
            ListCard(
              children: [
                RowCard(
                  child: point(
                    Icons.notes,
                    'Add what everyone spent',
                    'Splitz works out who pays whom.',
                  ),
                ),
                RowCard(
                  child: point(
                    Icons.account_balance_wallet_outlined,
                    'Pay in shielded ZEC',
                    'Everyone at once, from a connected wallet.',
                  ),
                ),
                RowCard(
                  child: point(
                    Icons.shield_outlined,
                    'Splitz never holds your keys',
                    'Your wallet signs. Bills stay encrypted on your phone.',
                  ),
                ),
              ],
            ),
            if (controller.otherAppApproved) ...[
              const SizedBox(height: 20),
              const NoticeCard(
                textKey: Key('otherAppApproved'),
                message: otherAppApprovedWords,
                error: true,
              ),
            ],
            if (controller.error != null) ...[
              const SizedBox(height: 20),
              NoticeCard(
                textKey: const Key('error'),
                message: controller.error!,
                error: true,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Pays typed addresses in one request. Not recorded on any bill: for a
/// payment that has no bill, or a bill kept somewhere else. [book] keeps
/// each request sent, so it is still listed after a restart.
class DirectPayPanel extends StatefulWidget {
  const DirectPayPanel({super.key, required this.controller, this.book});
  final ConnectController controller;
  final BillBook? book;

  @override
  State<DirectPayPanel> createState() => _DirectPayPanelState();
}

class _DirectPayPanelState extends State<DirectPayPanel> {
  final List<(TextEditingController, TextEditingController, PublicChoice)>
  _rows = [];
  String? _refusal;

  @override
  void initState() {
    super.initState();
    _addRow();
  }

  void _addRow() => setState(
    () => _rows.add((
      TextEditingController(),
      TextEditingController(),
      PublicChoice(),
    )),
  );

  /// True while a request is being sealed and sent; a second tap is
  /// ignored, so a double tap sends one request.
  bool _sending = false;

  Future<void> _submit() async {
    if (_sending) return;
    final (specs, why) = paymentSpecs([
      for (final (a, z, _) in _rows) (a.text, z.text),
    ], public: (i) => _rows[i].$3.allows(_rows[i].$1.text));
    if (why != null) {
      setState(() => _refusal = why);
      return;
    }
    setState(() => _sending = true);
    try {
      final book = widget.book;
      final refusal = book == null
          ? await widget.controller.requestPayment(specs!)
          : await book.requestDirectPay(widget.controller, specs!);
      if (!mounted) return;
      setState(() {
        _refusal = refusal;
        // A request that went out empties the form, so a second tap
        // cannot send the same payment again; a refused one keeps it for
        // correction.
        if (refusal == null) _clearRows();
      });
    } on Exception catch (e) {
      if (mounted) setState(() => _refusal = failureWords(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// Back to one empty row. Removed rows' controllers are disposed after
  /// the frame that stops using them.
  void _clearRows() {
    final gone = _rows.sublist(1);
    _rows.removeRange(1, _rows.length);
    _rows.first.$1.clear();
    _rows.first.$2.clear();
    _rows.first.$3.set('', false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final (a, z, _) in gone) {
        a.dispose();
        z.dispose();
      }
    });
  }

  @override
  void dispose() {
    for (final (a, z, _) in _rows) {
      a.dispose();
      z.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('Pay addresses directly (not recorded on a bill)'),
        for (final (i, (a, z, public)) in _rows.indexed) ...[
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  key: Key('address$i'),
                  // Codes and addresses: kept out of the keyboard's learning and history.
                  enableIMEPersonalizedLearning: false,
                  autocorrect: false,
                  enableSuggestions: false,
                  controller: a,
                  decoration: const InputDecoration(
                    labelText: 'Unified Address (Orchard)',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  enableIMEPersonalizedLearning: false,
                  key: Key('amount$i'),
                  controller: z,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(labelText: 'ZEC'),
                ),
              ),
            ],
          ),
          PublicAddressChoice(field: a, choice: public, tag: '$i'),
        ],
        TextButton(
          key: const Key('addPayee'),
          onPressed: _addRow,
          child: const Text('Add payee'),
        ),
        if (_refusal != null)
          Text(
            _refusal!,
            key: const Key('refusal'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        FilledButton(
          key: const Key('request'),
          onPressed: widget.controller.requestRefusal == null ? _submit : null,
          child: const Text('Request payment from wallet'),
        ),
      ],
    );
  }
}

/// One request as a single row, the way a wallet lists its activity: an
/// icon, a status word over who is paid, and the amount over the date. The
/// full status, the wallet's reason, the txid and "Try again" open on a tap
/// ([RequestDetails]).
class RequestTile extends StatelessWidget {
  const RequestTile({
    super.key,
    required this.request,
    required this.controller,
  });
  final TrackedRequest request;
  final ConnectController controller;

  @override
  Widget build(BuildContext context) {
    final r = request;
    final scheme = Theme.of(context).colorScheme;
    final (said, icon, bad) = requestStatusWord(r.state);
    final word = r.state == RequestPhase.waiting && controller.cancelling(r.id)
        ? 'Cancelling'
        : said;
    final total = r.totalZat;
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 12);
    return InkWell(
      key: Key('request-${hexOf(r.id)}'),
      onTap: () => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => ListenableBuilder(
          listenable: controller,
          builder: (_, _) => RequestDetails(request: r, controller: controller),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
        child: Row(
          children: [
            Icon(icon, size: 22, color: bad ? scheme.error : scheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(word, key: Key('state-${r.state.name}')),
                  if (requestPayeeLine(r) case final who?)
                    Text(
                      who,
                      style: muted,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (total != null) Text(zecText(total)),
                if (r.sentAt case final at?)
                  Text(requestDateText(at), style: muted),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The status word on a request's row, its icon, and whether it is shown
/// as a failure.
(String, IconData, bool) requestStatusWord(RequestPhase p) => switch (p) {
  RequestPhase.sending => ('Sending', Icons.schedule, false),
  RequestPhase.sendFailed => ('Not sent', Icons.error_outline, true),
  RequestPhase.waiting => ('Waiting', Icons.hourglass_empty, false),
  RequestPhase.broadcast => ('Sent', Icons.north_east, false),
  RequestPhase.declined => ('Declined', Icons.block, true),
  RequestPhase.notBuilt => ('Not built', Icons.close, true),
  RequestPhase.expired => ('Expired', Icons.timer_off_outlined, true),
  RequestPhase.neverReceived => ('Not received', Icons.help_outline, true),
  RequestPhase.unanswered => ('No answer', Icons.help_outline, true),
  RequestPhase.builtUnsent => ('Check wallet', Icons.warning_amber, true),
};

/// The full status sentence of a request sent to [c]'s wallet, shown in the
/// request's details and beside a pending settle-up. [id], when known, says
/// whether a waiting one was cancelled or is past its end ([pendingWords]).
String requestStatusSentence(
  RequestPhase p,
  ConnectController c, {
  Uint8List? id,
}) => switch (p) {
  RequestPhase.sending => 'Sending to wallet…',
  RequestPhase.sendFailed => 'Not sent — could not reach the mailbox.',
  RequestPhase.waiting => pendingWords(c, id),
  RequestPhase.broadcast => 'Sent by the wallet.',
  RequestPhase.declined => unpaidWords(WalletAnswer.declined),
  RequestPhase.notBuilt => unpaidWords(WalletAnswer.notBuilt),
  RequestPhase.expired => unpaidWords(WalletAnswer.expired),
  RequestPhase.neverReceived => unpaidWords(WalletAnswer.unknown),
  RequestPhase.unanswered =>
    'The wallet was disconnected before it answered. Check the wallet\'s '
        'history before paying again: it may have sent it.',
  RequestPhase.builtUnsent =>
    'The wallet built it but may not have sent it. Check the wallet '
        'before asking again.',
};

/// Who a request pays, short: the first payee's label or address, "+N"
/// for the rest; a swap's asset. Null for a restored request.
String? requestPayeeLine(TrackedRequest r) {
  if (r.swap case final s?) return swapAssetName(s.asset);
  if (r.payments.isEmpty) return null;
  final first = r.payments.first;
  final label = first.label;
  final name = label != null && label.isNotEmpty
      ? label
      : shortForm(first.address);
  final more = r.payments.length - 1;
  return more == 0 ? name : '$name +$more';
}

/// A request's local send time as "Nov 28, 04:49".
String requestDateText(DateTime at) =>
    DateFormat('MMM d, HH:mm').format(at.toLocal());

/// Everything about one request: each payment, the full status, the wallet's
/// reason, the txid, and "Try again" for a request the mailbox never took.
class RequestDetails extends StatelessWidget {
  const RequestDetails({
    super.key,
    required this.request,
    required this.controller,
  });
  final TrackedRequest request;
  final ConnectController controller;

  @override
  Widget build(BuildContext context) {
    final r = request;
    return SafeArea(
      // Scrolls when large text makes the details taller than the sheet.
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final PaymentSpec p in r.payments)
              Text(
                '${zecText(p.amountZat)} → ${p.address}'
                '${isPublicPayee(p.address) ? ' (public)' : ''}',
              ),
            if (r.swap case final s?)
              Text(
                '${zecText(s.zat)} → ${swapAssetName(s.asset)}, '
                '${caipShown(s.recipient)}',
              ),
            const SizedBox(height: 8),
            Text(
              requestStatusSentence(r.state, controller, id: r.id),
              key: Key('detail-${r.state.name}'),
            ),
            if (r.state == RequestPhase.waiting ||
                r.state == RequestPhase.builtUnsent) ...[
              const SizedBox(height: 8),
              OpenWalletButton(controller: controller),
            ],
            CancelRequestButton(controller: controller, id: r.id),
            if (r.reason.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(r.reason, key: const Key('reason')),
            ],
            if (r.txid != null) ...[
              const SizedBox(height: 8),
              SelectableText(
                'txid ${hexOf(r.txid!)}',
                key: const Key('txid'),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ],
            if (r.state == RequestPhase.sendFailed)
              TextButton(
                key: const Key('retry'),
                onPressed: () => controller.retry(r),
                child: const Text('Try again'),
              ),
          ],
        ),
      ),
    );
  }
}
