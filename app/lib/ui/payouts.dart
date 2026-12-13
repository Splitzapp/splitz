/// How somebody added by hand is paid (SPEC §9.1): a shielded Zcash
/// address, USDC on one of [usdcChains], or cash. The
/// picker writes one payout; BillBook checks it (`checkedPayout`) and ranks
/// it first (`rankedPayouts`).
library;

import 'package:flutter/material.dart';
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart' show shortForm;

import '../src/bills/bill_book.dart';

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

/// How [p] is paid, as a short tag beside their name: "(ZEC)",
/// "(USDC Base)", "(Cash)"; null while they have no way to be paid.
String? payoutTag(protocol.Participant p) => switch (splitz.laneFor(p)) {
  splitz.SettleLane.zec => '(ZEC)',
  splitz.SettleLane.swap =>
    '(${p.payouts.first.asset} ${chainName(p.payouts.first.chain!)})',
  splitz.SettleLane.cash => '(Cash)',
  splitz.SettleLane.none => null,
};

/// How [p] is paid, in a few words, by their first payout (`laneFor`).
String payoutText(protocol.Participant p) {
  switch (splitz.laneFor(p)) {
    case splitz.SettleLane.zec:
      return 'ZEC to ${shortForm(p.publishedAddress ?? p.payTo ?? '')}';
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
  });

  final PayoutDraft draft;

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
                hintText: 'Where they are paid (shielded address)',
              ),
            ),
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

/// Asks how [name] is paid, starting from [initial]. Answers the payout
/// entered, or null when cancelled. The draft lives as long as the dialog,
/// so its fields outlast the closing animation.
Future<protocol.Payout?> askPayout(
  BuildContext context, {
  required String name,
  required protocol.Payout initial,
}) => showDialog<protocol.Payout>(
  context: context,
  builder: (_) => _PayoutDialog(name: name, initial: initial),
);

class _PayoutDialog extends StatefulWidget {
  const _PayoutDialog({required this.name, required this.initial});
  final String name;
  final protocol.Payout initial;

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
      child: PayoutPicker(draft: _draft, zecKey: const Key('editAddress')),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      TextButton(
        key: const Key('saveAddress'),
        onPressed: () => Navigator.of(context).pop(_draft.payout),
        child: const Text('Save'),
      ),
    ],
  );
}
