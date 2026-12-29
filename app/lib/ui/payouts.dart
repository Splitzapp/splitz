/// How somebody added by hand is paid (SPEC §9.1): a Zcash address, USDC on
/// one of [usdcChains], or cash. The picker writes one payout; BillBook checks
/// it (`checkedPayout`) and ranks it (`rankedPayouts`).
library;

import 'package:flutter/material.dart';
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart' show shortForm;

import '../src/bills/bill_book.dart';
import '../src/bills/usdc_assets.dart';
import '../src/connect/controller.dart';
import '../src/connect/payee.dart';
import 'open_wallet.dart';
import 'public_address.dart';

/// The chains a USDC payout may name, by the ids NEAR Intents' 1Click
/// token list gives them (test/swap_fixtures.dart `tokensBody`, USDC listed
/// once per chain), with the name a person reads. The payer's wallet runs
/// the swap and refuses a chain its provider does not deliver on.
const _chainNames = {
  'aptos': 'Aptos',
  'arb': 'Arbitrum',
  'avax': 'Avalanche',
  'base': 'Base',
  'bsc': 'BNB Chain',
  'eth': 'Ethereum',
  'gnosis': 'Gnosis',
  'monad': 'Monad',
  'near': 'NEAR',
  'op': 'Optimism',
  'pol': 'Polygon',
  'sol': 'Solana',
  'stellar': 'Stellar',
  'sui': 'Sui',
  'xlayer': 'X Layer',
};

/// The chain ids a USDC payout is offered on, in [_chainNames] order.
final List<String> usdcChains = List.unmodifiable(_chainNames.keys);

/// [chain] as a person reads it; the provider's id when it has no name here.
String chainName(String chain) => _chainNames[chain.toLowerCase()] ?? chain;

/// A swap request's CAIP-19 [asset] as a person reads it, `USDC on Base`;
/// the identifier itself when [usdcAssetByChain] does not hold it.
String swapAssetName(String asset) {
  final chain = usdcChainOf(asset);
  return chain == null ? asset : '${BillBook.swapAsset} on ${chainName(chain)}';
}

/// How [p] is paid, in a few words, by their first payout (`laneFor`).
String payoutText(protocol.Participant p) {
  switch (splitz.laneFor(p)) {
    case splitz.SettleLane.zec:
      final address = p.publishedAddress ?? p.payTo ?? '';
      return 'ZEC to ${shortForm(address)}'
          '${isPublicPayee(address) ? ' (public)' : ''}';
    case splitz.SettleLane.swap:
      final first = p.payouts.first;
      return '${first.asset} on ${chainName(first.chain!)} to '
          '${shortForm(first.address!)}';
    case splitz.SettleLane.cash:
      return 'Cash';
    case splitz.SettleLane.none:
      return 'No way to be paid yet';
  }
}

/// Whether [p] declares a shielded Zcash address.
bool hasShieldedAddress(protocol.Participant? p) =>
    p != null &&
    [
      if (p.payouts.isEmpty) p.payTo else
        for (final q in p.payouts)
          if (q.type == 'zec') q.address,
    ].any((a) => a != null && payeeKind(a) == PayeeKind.shielded);

enum PayoutKind { zec, usdc, cash }

/// One person's payout as it is being entered.
class PayoutDraft {
  PayoutDraft({protocol.Payout? from}) {
    switch (from?.type) {
      case 'swap':
        kind = PayoutKind.usdc;
        chain = from!.chain;
        usdc.text = from.address ?? '';
      case 'cash':
        kind = PayoutKind.cash;
      default:
        zec.text = from?.address ?? '';
    }
  }

  PayoutKind kind = PayoutKind.zec;
  final zec = TextEditingController();
  final usdc = TextEditingController();
  String? chain;

  /// The choice to use [zec] although it is public.
  final public = PublicChoice();

  /// Whether the person chose the public address entered.
  bool get publicChosen => kind == PayoutKind.zec && public.allows(zec.text);

  /// The payout entered; BillBook refuses it when incomplete.
  protocol.Payout get payout => switch (kind) {
    PayoutKind.zec => protocol.Payout(type: 'zec', address: zec.text),
    PayoutKind.usdc => protocol.Payout(
      type: 'swap',
      asset: BillBook.swapAsset,
      chain: chain ?? '',
      address: usdc.text,
    ),
    PayoutKind.cash => const protocol.Payout(type: 'cash'),
  };

  void dispose() {
    zec.dispose();
    usdc.dispose();
  }
}

/// Picks how one person is paid; USDC on one of [usdcChains]. Keys carry [tag]:
/// `payKind-zec$tag`, `payZec$tag`, `payChain$tag`, `payUsdc$tag`.
class PayoutPicker extends StatefulWidget {
  const PayoutPicker({
    super.key,
    required this.draft,
    this.tag = '',
    this.zecKey,
    this.wallet,
    this.keepsShielded = false,
  });

  final PayoutDraft draft;

  /// The pairing that may fill the Zcash address with the wallet's own
  /// address for this session (ACCESS §4). Given only for the person on
  /// this device, and used only when the wallet declared `access`.
  final ConnectController? wallet;

  /// Whether this person has a shielded address on the bill: a public one
  /// entered here is kept after it (`rankedPayouts`).
  final bool keepsShielded;

  /// The Zcash address field's key, in place of `payZec$tag`.
  final Key? zecKey;
  final String tag;

  @override
  State<PayoutPicker> createState() => _PayoutPickerState();
}

class _PayoutPickerState extends State<PayoutPicker> {
  PayoutDraft get d => widget.draft;

  void _pick(PayoutKind k) => setState(() => d.kind = k);

  @override
  Widget build(BuildContext context) {
    final t = widget.tag;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          children: [
            for (final (k, label) in const [
              (PayoutKind.zec, 'Zcash'),
              (PayoutKind.usdc, 'USDC'),
              (PayoutKind.cash, 'Cash'),
            ])
              ChoiceChip(
                key: Key('payKind-${k.name}$t'),
                label: Text(label),
                selected: d.kind == k,
                onSelected: (_) => _pick(k),
              ),
          ],
        ),
        const SizedBox(height: 8),
        ...switch (d.kind) {
          PayoutKind.zec => [
            TextField(
              key: widget.zecKey ?? Key('payZec$t'),
              // Codes and addresses: kept out of the keyboard's learning and history.
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              enableSuggestions: false,
              controller: d.zec,
              decoration: const InputDecoration(
                hintText: 'Where they are paid (Unified Address with Orchard)',
              ),
            ),
            PublicAddressChoice(
              field: d.zec,
              choice: d.public,
              tag: t,
              keepsShielded: widget.keepsShielded,
            ),
            if (widget.wallet case final c? when c.givesAddress)
              _WalletAddress(controller: c, field: d.zec),
          ],
          PayoutKind.usdc => [_usdc(t)],
          PayoutKind.cash => [
            Text(
              'They are paid in cash. Nothing on chain records it; they '
              'confirm it when they have it.',
              key: Key('payCashNote$t'),
            ),
          ],
        },
      ],
    );
  }

  Widget _usdc(String t) {
    final chains = usdcChains;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: Key('payChain$t'),
          initialValue: chains.contains(d.chain) ? d.chain : null,
          hint: const Text('Which chain it arrives on'),
          items: [
            for (final c in chains)
              DropdownMenuItem(
                key: Key('payChain-$c$t'),
                value: c,
                child: Text('USDC on ${chainName(c)}'),
              ),
          ],
          onChanged: (c) => setState(() => d.chain = c),
        ),
        const SizedBox(height: 8),
        TextField(
          key: Key('payUsdc$t'),
          // Codes and addresses: kept out of the keyboard's learning and history.
          enableIMEPersonalizedLearning: false,
          autocorrect: false,
          enableSuggestions: false,
          controller: d.usdc,
          decoration: InputDecoration(
            hintText: d.chain == null
                ? 'Their USDC address'
                : 'Their USDC address on ${chainName(d.chain!)}',
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Paid by a swap in the payer\'s wallet: they send ZEC, it arrives '
          'as USDC. The payer needs a connected wallet that swaps.',
        ),
      ],
    );
  }
}

/// Fills [field] with the address the paired wallet gives this session
/// (ACCESS §4), once asked and once more whenever it arrives. Waiting, a
/// refusal in the wallet and a failure to ask each say so.
class _WalletAddress extends StatefulWidget {
  const _WalletAddress({required this.controller, required this.field});
  final ConnectController controller;
  final TextEditingController field;

  @override
  State<_WalletAddress> createState() => _WalletAddressState();
}

class _WalletAddressState extends State<_WalletAddress> {
  ConnectController get c => widget.controller;
  String? _problem;
  bool _asked = false;

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final a = c.walletAddress;
    if (_asked && a != null && widget.field.text != a) {
      widget.field.text = a;
      _asked = false;
    }
    if (mounted) setState(() {});
  }

  Future<void> _ask() async {
    _asked = true;
    final a = c.walletAddress;
    if (a != null) {
      widget.field.text = a;
      _asked = false;
      setState(() => _problem = null);
      return;
    }
    final problem = await c.askAddress();
    if (!mounted) return;
    setState(() {
      _problem = problem;
      if (problem != null) _asked = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final name = c.openableWallet?.name ?? 'your wallet';
    final waiting = _asked && c.addressAsked;
    final refused = !waiting && c.addressRefused;
    final err = Theme.of(context).colorScheme.error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        OutlinedButton(
          key: const Key('walletAddress'),
          onPressed: waiting ? null : _ask,
          child: Text('Use an address from $name'),
        ),
        if (waiting) ...[
          Text(
            'Approve it in $name. Splitz is waiting for its answer.',
            key: const Key('walletAddressWaiting'),
          ),
          OpenWalletButton(controller: c),
        ],
        if (refused)
          Text(
            'The wallet did not give an address. Enter one instead.',
            key: const Key('walletAddressRefused'),
            style: TextStyle(color: err),
          ),
        if (_problem != null)
          Text(
            _problem!,
            key: const Key('walletAddressProblem'),
            style: TextStyle(color: err),
          ),
      ],
    );
  }
}

/// Asks how [name] is paid, starting from [initial]. Answers the payout
/// entered and whether the person chose its public address, or null when
/// cancelled. The draft lives as long as the dialog,
/// so its fields outlast the closing animation.
Future<(protocol.Payout, bool public)?> askPayout(
  BuildContext context, {
  required String name,
  required protocol.Payout initial,
  ConnectController? wallet,
  bool keepsShielded = false,
}) => showDialog<(protocol.Payout, bool)>(
  context: context,
  builder: (_) => _PayoutDialog(
    name: name,
    initial: initial,
    wallet: wallet,
    keepsShielded: keepsShielded,
  ),
);

class _PayoutDialog extends StatefulWidget {
  const _PayoutDialog({
    required this.name,
    required this.initial,
    this.wallet,
    required this.keepsShielded,
  });
  final String name;
  final protocol.Payout initial;
  final ConnectController? wallet;
  final bool keepsShielded;

  @override
  State<_PayoutDialog> createState() => _PayoutDialogState();
}

class _PayoutDialogState extends State<_PayoutDialog> {
  late final PayoutDraft _draft = PayoutDraft(from: widget.initial);

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('How ${widget.name} is paid'),
    content: SingleChildScrollView(
      child: PayoutPicker(
        draft: _draft,
        zecKey: const Key('editAddress'),
        wallet: widget.wallet,
        keepsShielded: widget.keepsShielded,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      TextButton(
        key: const Key('saveAddress'),
        onPressed: () =>
            Navigator.of(context).pop((_draft.payout, _draft.publicChosen)),
        child: const Text('Save'),
      ),
    ],
  );
}
