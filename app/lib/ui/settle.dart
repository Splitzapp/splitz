/// Settling one bill: the rate, what this device pays and to whom, the rest
/// of the bill's payments, the requests out to the wallet, payments awaiting
/// this device's confirmation, and the payments recorded. Also the record of
/// a payment made to this device outside the app, and the sheet that pays
/// one person from any wallet.
///
/// Every figure is BillBook's (splitz_core / splitz_host); nothing here
/// computes an amount.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:splitz_core/splitz_core.dart' show PaymentRecord, renderAmount;
import 'package:splitz_host/splitz_host.dart' show shortForm;

import '../src/bills/bill_book.dart';
import '../src/connect/controller.dart';
import '../src/sensitive_clipboard.dart';
import '../src/settle_form.dart' show zecText;
import 'chrome.dart';
import 'open_wallet.dart';
import 'payouts.dart';

/// One action at a time per screen, and a [BillRefusal]'s words shown
/// instead of thrown.
mixin BillActions<T extends StatefulWidget> on State<T> {
  String? refusal;

  /// True while an action runs; a tap meanwhile is ignored, so a double tap
  /// writes one record and sends one request.
  bool busy = false;

  Future<void> once(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> run(Future<void> Function() action) => once(() async {
    try {
      await action();
      if (mounted) setState(() => refusal = null);
    } on Exception catch (e) {
      if (mounted) setState(() => refusal = failureWords(e));
    }
  });

  /// Runs a question to the wallet; its refusal, if any, is shown.
  Future<void> ask(Future<String?> Function() question) => once(() async {
    try {
      final why = await question();
      if (mounted) setState(() => refusal = why);
    } on Exception catch (e) {
      if (mounted) setState(() => refusal = failureWords(e));
    }
  });

  /// The refusal, on an error card, keyed `billRefusal`.
  Widget? refusalCard() => refusal == null
      ? null
      : NoticeCard(
          textKey: const Key('billRefusal'),
          message: refusal!,
          error: true,
        );
}

/// A rounded row: [title] over [detail], [figure] at the right edge, a
/// chevron when it leads somewhere. Each part is a plain [Text], so a key
/// given for it finds the words drawn.
class PayRow extends StatelessWidget {
  const PayRow({
    super.key,
    required this.title,
    this.titleKey,
    this.detail,
    this.detailKey,
    this.figure,
    this.onTap,
    this.color,
    this.below = const [],
  });

  final String title;
  final Key? titleKey;
  final String? detail;
  final Key? detailKey;
  final String? figure;
  final VoidCallback? onTap;
  final Color? color;

  /// Further lines and buttons under the row.
  final List<Widget> below;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final muted = text.bodyMedium?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return RowCard(
      onTap: onTap,
      color: color,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, key: titleKey, style: text.bodyMedium),
                    if (detail != null)
                      Text(detail!, key: detailKey, style: muted),
                  ],
                ),
              ),
              if (figure != null) ...[
                const SizedBox(width: 12),
                Text(figure!, style: text.bodyLarge),
              ],
              if (onTap != null) ...[
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right),
              ],
            ],
          ),
          ...below,
        ],
      ),
    );
  }
}

/// Plain words in the secondary colour, between cards.
class Note extends StatelessWidget {
  const Note(this.text, {super.key, this.textKey});
  final String text;

  /// The key of the [Text] that draws [text].
  final Key? textKey;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Text(
      text,
      key: textKey,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

class SettleScreen extends StatefulWidget {
  const SettleScreen({
    super.key,
    required this.book,
    required this.controller,
    required this.billId,
  });
  final BillBook book;
  final ConnectController controller;
  final String billId;

  @override
  State<SettleScreen> createState() => _SettleScreenState();
}

class _SettleScreenState extends State<SettleScreen> with BillActions {
  final _txid = TextEditingController();
  final _rate = TextEditingController();

  /// The creator's rate field, folded away once the bill has a rate.
  bool _editRate = false;

  BillBook get book => widget.book;

  Future<void> _settle(BillView v) => once(() async {
    final why = await book.settleUp(
      v.id,
      widget.controller,
      reviewedUri: v.owed?.uri,
    );
    if (mounted) setState(() => refusal = why);
  });

  Future<void> _openSwap(BillView v, OtherLaneLine d) async {
    final paid = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => SwapSheet(
        book: book,
        bill: v,
        line: d,
        controller: widget.controller,
      ),
    );
    if (paid == true && mounted) setState(() => refusal = null);
  }

  Future<void> _paidCash(BillView v, OtherLaneLine d) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Paid ${d.to} in cash?'),
        content: Text(
          'This records that you handed ${d.to} ${fiatText(d.minor, v.currency)} '
          'in cash${v.closed ? '' : ', and closes the bill'}. Nothing on chain '
          'backs it: it stays owed until ${d.to} confirms they have it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const Key('cashYes'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('I paid in cash'),
          ),
        ],
      ),
    );
    if (yes == true) {
      await run(() => book.recordCash(billId: v.id, to: d.id, shownMinor: d.minor));
    }
  }

  /// Closes the bill first when this device created it (prepareOutside),
  /// then shows the code for [to]'s line as the closed bill asks for it.
  Future<void> _openPayOutside(String billId, String to) async {
    var ready = false;
    await run(() async {
      await book.prepareOutside(billId);
      ready = true;
    });
    final v = book.view(billId);
    final d = v?.toPay.where((l) => l.id == to).firstOrNull;
    if (!ready || !mounted || v == null || d == null) return;
    final paid = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => PayOutsideSheet(book: book, bill: v, line: d),
    );
    if (paid == true && mounted) setState(() => refusal = null);
  }

  @override
  void dispose() {
    _txid.dispose();
    _rate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([book, widget.controller]),
      builder: (context, _) {
        final v = book.view(widget.billId);
        if (v == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('No such bill.')),
          );
        }
        final status = book.statusOf(v.id, widget.controller);
        final swapHeld = book.swapSendHeld(v.id);
        // Only the creator closes a bill, and paying waits for the close (§14.9).
        final payable = v.closed || v.iCreated;
        final paired = widget.controller.phase == Phase.paired;
        final anyWallet = !paired && book.network != null;
        final cur = v.currency;
        final payments = v.plan.length;
        return Scaffold(
          appBar: AppBar(title: const Text('Settle up')),
          bottomNavigationBar: _actions(v, status, paired, anyWallet),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              Text(
                payments == 0
                    ? (v.payments.isEmpty
                          ? 'Nothing to settle'
                          : 'How this bill was settled')
                    : '$payments ${payments == 1 ? 'payment settles' : 'payments settle'} this bill',
                key: const Key('settleHeadline'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (v.toPay.isEmpty &&
                  v.swapsToPay.isEmpty &&
                  v.cashToPay.isEmpty &&
                  v.awaiting.isEmpty &&
                  v.rate != null)
                const Note('You owe nothing on this bill.', textKey: Key('owesNothing')),
              ..._rateSection(v),
              if (v.toPay.isNotEmpty && anyWallet && status == SendStatus.none && payable)
                const Note(
                  'Pay each person from any Zcash wallet, then tap "I\'ve paid".',
                  textKey: Key('payAnyHint'),
                ),
              if ((v.toPay.isNotEmpty || v.swapsToPay.isNotEmpty || v.cashToPay.isNotEmpty) &&
                  !payable)
                Note(
                  'Paying waits for ${v.nameOf(v.folded.creatorId)} to close the bill.',
                  textKey: const Key('waitsForClose'),
                ),
              for (final (i, d) in v.toPay.indexed)
                PayRow(
                  key: anyWallet && status == SendStatus.none && payable
                      ? Key('payOutside$i')
                      : null,
                  title: 'You → ${d.to}',
                  detail: '${zecText(d.zat)} to ${shortForm(d.address)}',
                  detailKey: Key('toPay$i'),
                  figure: fiatText(d.minor, cur),
                  onTap: anyWallet && status == SendStatus.none && payable
                      ? () => _openPayOutside(v.id, d.id)
                      : null,
                ),
              if (v.toPay.isNotEmpty)
                Note('Priced at ${rateText(v.owed!.rate)}', textKey: const Key('pricedAt')),
              for (final (i, d) in v.swapsToPay.indexed)
                PayRow(
                  key: status == SendStatus.none && !swapHeld && payable ? Key('paySwap$i') : null,
                  title: 'You → ${d.to}',
                  detail:
                      'In ${d.payout.asset} on ${chainName(d.payout.chain!)}, '
                      'by a swap from ZEC',
                  detailKey: Key('swapTo$i'),
                  figure: fiatText(d.minor, cur),
                  onTap: status == SendStatus.none && !swapHeld && payable
                      ? () => _openSwap(v, d)
                      : null,
                ),
              if (swapHeld) ..._heldSwap(v),
              for (final (i, d) in v.cashToPay.indexed)
                PayRow(
                  key: status == SendStatus.none && payable ? Key('payCash$i') : null,
                  title: 'You → ${d.to}',
                  detail: '${d.to} asked for cash',
                  detailKey: Key('cashTo$i'),
                  figure: fiatText(d.minor, cur),
                  onTap: status == SendStatus.none && payable
                      ? () => _paidCash(v, d)
                      : null,
                ),
              for (final (i, d) in v.plan.indexed)
                if (d.from != v.nameOf(v.me))
                  PayRow(
                    title: '${d.from} → ${d.to}',
                    titleKey: Key('plan$i'),
                    figure: fiatText(d.minor, cur),
                  ),
              for (final (i, a) in v.awaiting.indexed)
                PayRow(
                  title: 'You → ${a.paidTo.map(v.nameOf).join(', ')}',
                  detail: 'Waiting for ${v.nameOf(a.to)} to confirm',
                  detailKey: Key('awaiting$i'),
                  figure: fiatText(a.paid, cur),
                ),
              if (status == SendStatus.none && v.requests.length > 1) ...[
                Note(
                  'Paid in ${v.requests.length} requests: this one pays '
                  '${v.requests.first.join(', ')}.',
                  textKey: const Key('splitReview'),
                ),
                Note(
                  'Then, one at a time, each once the wallet has sent the '
                  'one before: '
                  '${v.requests.skip(1).map((g) => g.join(', ')).join('; then ')}. '
                  'Your wallet allows ${v.perRequest} payments in one '
                  'request, and each request is its own transaction.',
                  textKey: const Key('splitRest'),
                ),
              ],
              for (final (i, w) in v.rateWarnings.indexed)
                NoticeCard(textKey: Key('rateWarning$i'), message: w, error: true),
              for (final (i, n) in v.replaced.indexed)
                NoticeCard(
                  textKey: Key('replaced$i'),
                  message: '$n\'s $replacedWords since the bill was opened.',
                  error: true,
                ),
              for (final (i, u) in v.unexplained.indexed)
                NoticeCard(
                  textKey: Key('unexplained$i'),
                  message: '${fiatText(u.minor, cur)} of what you pay ${u.to} is '
                      '$unexplainedWords'
                      '${u.refundsBy.isEmpty ? '.' : ': a refund written by ${u.refundsBy.join(' and ')} moves it onto you.'}',
                  error: true,
                ),
              for (final (i, (n, why)) in v.unpayable.indexed)
                NoticeCard(
                  textKey: Key('unpayable$i'),
                  message: 'Cannot pay $n: $why.',
                  error: true,
                ),
              if (book.stoppedFor(v.id) case final words?)
                NoticeCard(textKey: const Key('splitStopped'), message: words, error: true),
              if (status != SendStatus.none) ...[
                ..._pendingRequest(v),
                OpenWalletButton(controller: widget.controller),
              ],
              ...switch (status) {
                SendStatus.waiting => [
                  const NoticeCard(
                    textKey: Key('settleWaiting'),
                    message: 'Waiting for the wallet to approve.',
                  ),
                ],
                SendStatus.interrupted => _interrupted(v),
                SendStatus.builtUnsent => _builtUnsent(v),
                SendStatus.none => const <Widget>[],
              },
              ?refusalCard(),
              if (v.toConfirm.isNotEmpty) ...[
                const SectionLabel('Payments to confirm'),
                for (final (i, line) in v.toConfirm.indexed)
                  _payeeReview(v, i, line),
              ],
              if (v.canRecordFrom.isNotEmpty)
                PayRow(
                  key: const Key('openReceived'),
                  title: 'Somebody paid you outside the app',
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ReceivedScreen(
                        book: book,
                        controller: widget.controller,
                        billId: v.id,
                      ),
                    ),
                  ),
                ),
              const SectionLabel('Balances'),
              for (final b in v.balances)
                PayRow(
                  title: b.minor == 0
                      ? '${b.name}: even'
                      : '${b.name} ${b.owes ? 'owes' : 'is owed'} ${fiatText(b.minor, cur)}',
                  titleKey: Key('balance-${b.id}'),
                ),
              if (v.payments.isNotEmpty) ...[
                const SectionLabel('Payments'),
                for (final (i, p) in v.payments.indexed)
                  PayRow(
                    title:
                        '${v.nameOf(p.from)} paid ${v.nameOf(p.to)} ${fiatText(p.amount, p.currency)}'
                        '${switch (p.method) {
                          'cash' => ' in cash',
                          'swap' => ' by a swap${p.note == null ? '' : ' (${p.note})'}',
                          _ => p.reference == null ? '' : ' (tx ${p.reference})',
                        }}'
                        '${v.bill.confirmedPayments.contains(p.id) ? '' : ', unconfirmed'}',
                    titleKey: Key('payment$i'),
                    below: _ownPayment(v, i, p),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// The button at the foot: pay everyone through the paired wallet, or,
  /// with none connected and a network to pay on, the hint to connect one.
  Widget? _actions(BillView v, SendStatus status, bool paired, bool anyWallet) {
    if (status != SendStatus.none || v.toPay.isEmpty) return null;
    if (anyWallet) {
      return const BottomActions(
        children: [
          Text(
            'Or connect a wallet that supports Splitz to pay everyone in one '
            'transaction.',
            key: Key('connectHint'),
            textAlign: TextAlign.center,
          ),
        ],
      );
    }
    return BottomActions(
      children: [
        FilledButton(
          key: const Key('settleUp'),
          onPressed: paired && (v.closed || v.iCreated) ? () => _settle(v) : null,
          child: Text(
            !paired
                ? 'Pair a wallet to settle up'
                : v.closed
                    ? 'Settle up from your wallet'
                    : v.iCreated
                        ? 'Close bill and settle up from your wallet'
                        : 'Settling waits for ${v.nameOf(v.folded.creatorId)} to close the bill',
          ),
        ),
      ],
    );
  }

  List<Widget> _rateSection(BillView v) {
    final live = v.liveRateText;
    final editing = v.iCreated && (v.rateMissing || _editRate);
    return [
      if (v.rate != null)
        Row(
          children: [
            Expanded(
              child: Note('Rate: ${rateText(v.rate!)}', textKey: const Key('rate')),
            ),
            if (v.iCreated && !editing)
              TextButton(
                key: const Key('editRate'),
                onPressed: () => setState(() => _editRate = true),
                child: const Text('Change'),
              ),
          ],
        ),
      if (v.rateMissing) ...[
        const NoticeCard(
          textKey: Key('rateMissing'),
          message:
              'This bill has no rate of yours yet. Nobody can settle it '
              'until it has one.',
        ),
        if (live != null)
          FilledButton(
            key: const Key('useLiveRate'),
            onPressed: () => run(() => book.useLiveRate(v.id)),
            child: Text('Use the live price, $live'),
          ),
      ],
      if (editing) ...[
        const SizedBox(height: 8),
        TextField(
          enableIMEPersonalizedLearning: false,
          key: const Key('rateInput'),
          controller: _rate,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(hintText: 'Price of 1 ZEC in ${v.currency}'),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const Key('setRate'),
            onPressed: () => run(() async {
              await book.setRate(billId: v.id, typed: _rate.text);
              _rate.clear();
              if (mounted) setState(() => _editRate = false);
            }),
            child: const Text('Set this rate'),
          ),
        ),
      ],
    ];
  }

  /// A payment's review before it is confirmed (SPEC §14.2): the ZEC, rate
  /// and transaction the record carries, or "not stated"; a cash record
  /// carries none of them. When the confirmation is written as somebody added
  /// by hand (SPEC §14.11), the screen says who for, and that the creator
  /// vouches for it.
  Widget _payeeReview(BillView v, int i, PayeeLine line) {
    final p = line.payment;
    final error = Theme.of(context).colorScheme.error;
    final vouching = v.vouching(line);
    final payee = v.nameOf(line.confirmer);
    final cash = p.method == PaidHow.cash.method;
    final swap = p.method == swapMethod;
    return RowCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 2,
        children: [
          Text(
            '${v.nameOf(p.from)} recorded paying ${vouching ? payee : 'you'} '
            '${fiatText(p.amount, p.currency)}${cash ? ' in cash' : ''}.',
            key: Key('confirmWho$i'),
          ),
          if (vouching)
            Text(
              'You are confirming for $payee, who was added by hand and has no '
              'device on this bill. As the bill\'s creator you vouch that $payee '
              'received it: the bill records it as $payee\'s confirmation, '
              'written by you.',
              key: Key('confirmFor$i'),
              style: TextStyle(color: error),
            ),
          if (cash)
            Text(
              'Paid in cash: there is nothing on chain to check it against.',
              key: Key('confirmCash$i'),
            )
          else ...[
            Text(
              'ZEC sent: ${p.zatoshi == null ? notStatedWords : zecText(p.zatoshi!)}',
              key: Key('confirmZec$i'),
            ),
            Text(
              'Priced at: ${p.paidAtRate == null ? notStatedWords : rateText(p.paidAtRate!)}',
              key: Key('confirmRate$i'),
            ),
            if (swap) ...[
              Text(
                'Swap reference: ${p.reference ?? notStatedWords}',
                key: Key('confirmTx$i'),
              ),
              Text(
                'Paid by a swap from ZEC${p.note == null ? '' : ': ${p.note}'}. '
                'The swap provider\'s reference is not a Zcash transaction.',
                key: Key('confirmSwap$i'),
              ),
            ] else
              Text(
                'Transaction: ${p.reference ?? notStatedWords}',
                key: Key('confirmTx$i'),
              ),
          ],
          for (final (j, w) in v.concernWords(line).indexed)
            Text(w, key: Key('confirmConcern$i-$j'), style: TextStyle(color: error)),
          if (!cash &&
              !swap &&
              !vouching &&
              p.reference != null &&
              widget.controller.answersQueries) ...[
            if (book.arrivalWords(v, line, widget.controller) case final words?)
              Text(words, key: Key('arrival$i')),
            TextButton(
              key: Key('askArrival$i'),
              onPressed: () => ask(
                () => book.askAboutPayment(v.id, p.id, widget.controller),
              ),
              child: const Text('Ask your wallet whether it arrived'),
            ),
          ],
          Text(
            vouching
                ? 'Confirm only once $payee tells you it arrived.'
                : cash
                ? 'Confirm only once you have the cash.'
                : swap
                ? 'Confirm only once the USDC has arrived.'
                : 'Confirm only once your wallet shows this transaction arrived.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 6),
          FilledButton(
            key: Key('confirm$i'),
            onPressed: () => run(
              () => book.confirmReceived(
                billId: v.id,
                paymentId: p.id,
                reviewedDigest: line.digest,
                confirmer: line.confirmer,
                connect: widget.controller,
              ),
            ),
            child: Text(vouching ? 'Confirm for $payee' : 'I received it'),
          ),
        ],
      ),
    );
  }

  /// The request out now: which of a settle-up's requests it is and who it
  /// pays, and the code the wallet shows for it (CONNECT §6.2.1).
  List<Widget> _pendingRequest(BillView v) => [
    if (v.run case final run?)
      Note(
        'Request ${run.part} of ${run.parts}: pays ${v.pendingTo.join(', ')}.',
        textKey: const Key('splitProgress'),
      ),
    if (v.requestCode case final code?) ...[
      Note(requestCodeWords(code), textKey: const Key('requestCode')),
      const Note(requestCodeCaveat, textKey: Key('requestCodeCaveat')),
    ],
  ];

  List<Widget> _txidEntry(BillView v) => [
    const SizedBox(height: 8),
    TextField(
      key: const Key('txidInput'),
      // Codes and addresses: kept out of the keyboard's learning and history.
      enableIMEPersonalizedLearning: false,
      autocorrect: false,
      enableSuggestions: false,
      controller: _txid,
      decoration: const InputDecoration(hintText: 'Transaction id'),
    ),
    TextButton(
      key: const Key('recordTxid'),
      onPressed: () => run(
        () => book.recordInterrupted(v.id, _txid.text, widget.controller),
      ),
      child: const Text('It was sent: record it'),
    ),
  ];

  /// What the wallet said of a held send, the transaction it built, and the
  /// button that asks it again (CONNECT §6.4, to a wallet that declared
  /// `queries`, about a send made over this pairing).
  List<Widget> _heldAnswer(BillView v) => [
    if (book.heldTxid(v.id) case final txid?)
      SelectableText('Transaction $txid', key: const Key('heldTxid')),
    if (book.heardFor(v.id) case final words?)
      Note(words, textKey: const Key('heldHeard')),
    if (book.canAsk(v.id, widget.controller))
      TextButton(
        key: const Key('askWallet'),
        onPressed: () => ask(() => book.checkWithWallet(v.id, widget.controller)),
        child: const Text('Check with wallet'),
      ),
  ];

  /// A swap sent to the paired wallet and not yet resolved (CONNECT §6.6):
  /// what is known of it, a question to the wallet, and a way to clear it on
  /// the person's word.
  List<Widget> _heldSwap(BillView v) {
    final s = book.swapSendOf(v.id);
    final heard = book.heardFor(v.id);
    final words = switch (s) {
      null => 'A swap from this bill was sent to your wallet and its record '
          'will not read. Check your wallet before paying this again.',
      SwapSend(requestId: null) => 'A swap from this bill was being sent to '
          'your wallet when the app stopped. Check your wallet before paying '
          'this again.',
      SwapSend(answer: WalletAnswer.builtUnsent) => 'Your wallet built the '
          'deposit for this swap and has not sent it. It may still go.',
      _ => 'Waiting for your wallet to answer the swap'
          '${s.code == null ? '' : ' (code ${s.code})'}.',
    };
    return [
      NoticeCard(textKey: const Key('swapHeld'), message: heard ?? words),
      if (s?.requestId != null) OpenWalletButton(controller: widget.controller),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (s?.requestId != null)
            TextButton(
              key: const Key('swapHeldCheck'),
              onPressed: () => ask(() => book.checkSwapWithWallet(v.id, widget.controller)),
              child: const Text('Check with wallet'),
            ),
          if (book.swapSendClearable(v.id))
            TextButton(
              key: const Key('swapHeldClear'),
              onPressed: () => _clearSwap(v),
              child: const Text('It was not sent'),
            ),
        ],
      ),
    ];
  }

  /// Withdraws this device's swap record [p] on the person's word that
  /// their wallet shows the swap refunded ([BillBook.withdrawOwnSwap]).
  Future<void> _withdrawSwap(BillView v, PaymentRecord p) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Withdraw this swap?'),
        content: Text(
          'Only if your wallet shows the swap failed and the ZEC came back. '
          'If ${v.nameOf(p.to)} received it and you withdraw it, they are '
          'owed again and may be paid twice.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
          TextButton(
            key: const Key('withdrawSwapYes'),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Withdraw'),
          ),
        ],
      ),
    );
    if (yes == true) await run(() => book.withdrawOwnSwap(v.id, p.id));
  }

  Future<void> _clearSwap(BillView v) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Clear this swap?'),
        content: const Text(
          'Only if your wallet shows no deposit for it. If the deposit was '
          'sent and you pay again, they are paid twice.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep')),
          TextButton(
            key: const Key('swapHeldClearYes'),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (yes == true) await run(() => book.clearSwapSend(v.id));
  }

  /// For a wallet payment this device recorded and nobody confirmed: ask the
  /// wallet about its transaction, and withdraw the record once the wallet
  /// says it expired or never held it (SPEC §14.4).
  List<Widget> _ownPayment(BillView v, int i, PaymentRecord p) {
    if (p.from == v.me &&
        p.method == swapMethod &&
        !v.bill.confirmedPayments.contains(p.id)) {
      return [
        TextButton(
          key: Key('withdrawSwap$i'),
          onPressed: () => _withdrawSwap(v, p),
          child: const Text('My wallet says the swap failed'),
        ),
      ];
    }
    if (p.from != v.me ||
        p.method != PaidHow.shieldedZec.method ||
        p.reference == null ||
        v.bill.confirmedPayments.contains(p.id) ||
        !widget.controller.answersQueries) {
      return const [];
    }
    return [
      Wrap(
        children: [
          TextButton(
            key: Key('askOwn$i'),
            onPressed: () =>
                ask(() => book.askAboutPayment(v.id, p.id, widget.controller)),
            child: const Text('Check with wallet'),
          ),
          if (book.withdrawable(v, p, widget.controller))
            TextButton(
              key: Key('withdraw$i'),
              onPressed: () => run(
                () => book.withdrawOwnPayment(v.id, p.id, widget.controller),
              ),
              child: const Text('It never went out: withdraw it'),
            ),
        ],
      ),
    ];
  }

  List<Widget> _interrupted(BillView v) => [
    const NoticeCard(
      textKey: Key('settleInterrupted'),
      message:
          'A send from this bill was interrupted. The wallet may still send '
          'it; check your wallet\'s history. If it shows the transaction, '
          'enter its id. Splitz cannot clear the send without the wallet\'s '
          'answer.',
    ),
    ..._heldAnswer(v),
    ..._txidEntry(v),
    if (book.clearAnswer(v.id) case final answer? when clearWords(answer) != null)
      TextButton(
        key: const Key('clearInterrupted'),
        onPressed: () => run(() => book.clearInterrupted(v.id, widget.controller)),
        child: Text(clearWords(answer)!),
      ),
  ];

  List<Widget> _builtUnsent(BillView v) => [
    const NoticeCard(
      textKey: Key('settleBuiltUnsent'),
      message:
          'The wallet built this payment but may not have sent it, so it may '
          'still go through; check your wallet. If it shows the transaction, '
          'enter its id. The request stays pending until then.',
    ),
    ..._heldAnswer(v),
    ..._txidEntry(v),
  ];
}

/// "Somebody paid me" for a payment made outside the app: who, how much in
/// the bill's currency, and how. It is recorded as their claim and then
/// waits for this device's confirmation like any other payment to it.
class ReceivedScreen extends StatefulWidget {
  const ReceivedScreen({
    super.key,
    required this.book,
    required this.controller,
    required this.billId,
  });
  final BillBook book;
  final ConnectController controller;
  final String billId;

  @override
  State<ReceivedScreen> createState() => _ReceivedScreenState();
}

class _ReceivedScreenState extends State<ReceivedScreen> with BillActions {
  final _received = TextEditingController();
  final _receivedTx = TextEditingController();
  String? _receivedFrom;
  PaidHow _receivedHow = PaidHow.shieldedZec;

  @override
  void dispose() {
    _received.dispose();
    _receivedTx.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.book,
    builder: (context, _) {
      final v = widget.book.view(widget.billId);
      final ids = v?.canRecordFrom ?? const <String>[];
      if (v == null || ids.isEmpty) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('Nobody here can pay you.')),
        );
      }
      final from = ids.contains(_receivedFrom) ? _receivedFrom! : ids.first;
      return Scaffold(
        appBar: AppBar(title: const Text('Paid outside')),
        bottomNavigationBar: BottomActions(
          children: [
            FilledButton(
              key: const Key('recordReceived'),
              // Back to Settle up once written, where it waits for this
              // device's confirmation; a refusal keeps the form.
              onPressed: () async {
                var written = false;
                await run(() async {
                  await widget.book.recordReceived(
                    billId: v.id,
                    from: from,
                    amount: _received.text,
                    how: _receivedHow,
                    reference: _receivedHow == PaidHow.shieldedZec
                        ? _receivedTx.text
                        : '',
                  );
                  written = true;
                  _received.clear();
                  _receivedTx.clear();
                });
                if (written && context.mounted) Navigator.of(context).pop();
              },
              child: Text(v.closed ? 'Record it' : 'Close bill and record it'),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          children: [
            const SectionLabel('Who paid you'),
            Wrap(
              key: const Key('receivedFrom'),
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final id in ids)
                  ChoiceChip(
                    key: Key('receivedFrom-$id'),
                    label: Text(v.nameOf(id)),
                    showCheckmark: false,
                    selected: id == from,
                    onSelected: (_) => setState(() => _receivedFrom = id),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              enableIMEPersonalizedLearning: false,
              key: const Key('receivedAmount'),
              controller: _received,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(hintText: 'Amount in ${v.currency}'),
            ),
            const SectionLabel('How'),
            Wrap(
              key: const Key('receivedHow'),
              spacing: 8,
              children: [
                ChoiceChip(
                  key: const Key('receivedHow-wallet'),
                  label: const Text('From their wallet'),
                  showCheckmark: false,
                  selected: _receivedHow == PaidHow.shieldedZec,
                  onSelected: (_) =>
                      setState(() => _receivedHow = PaidHow.shieldedZec),
                ),
                ChoiceChip(
                  key: const Key('receivedHow-cash'),
                  label: const Text('In cash'),
                  showCheckmark: false,
                  selected: _receivedHow == PaidHow.cash,
                  onSelected: (_) => setState(() => _receivedHow = PaidHow.cash),
                ),
              ],
            ),
            if (_receivedHow == PaidHow.shieldedZec) ...[
              const SizedBox(height: 16),
              TextField(
                key: const Key('receivedTxid'),
                // Codes and addresses: kept out of the keyboard's learning and history.
                enableIMEPersonalizedLearning: false,
                autocorrect: false,
                enableSuggestions: false,
                controller: _receivedTx,
                decoration: const InputDecoration(
                  hintText: 'Transaction id (optional)',
                ),
              ),
            ],
            const Note(
              'It is recorded as their payment and settles nothing until you '
              'confirm it on Settle up.',
            ),
            ?refusalCard(),
          ],
        ),
      );
    },
  );
}

/// Paying one person from a wallet Splitz is not connected to: the QR code
/// of a URI paying that person alone, the address and amount to copy, and
/// "I've paid", which records the payment for the payee to confirm.
class PayOutsideSheet extends StatefulWidget {
  const PayOutsideSheet({
    super.key,
    required this.book,
    required this.bill,
    required this.line,
  });
  final BillBook book;
  final BillView bill;
  final PayLine line;

  @override
  State<PayOutsideSheet> createState() => _PayOutsideSheetState();
}

class _PayOutsideSheetState extends State<PayOutsideSheet> {
  final _txid = TextEditingController();
  String? _refusal;
  String? _copied;
  bool _busy = false;

  Future<void> _copy(String what, String text) async {
    await copySensitive(text);
    if (mounted) setState(() => _copied = '$what copied.');
  }

  /// [asShown]: the person already sent the line this sheet opened with,
  /// before the bill changed, and it is recorded as it was shown.
  Future<void> _paid({bool asShown = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.book.paidOutside(
        billId: widget.bill.id,
        to: widget.line.id,
        shownZat: widget.line.zat,
        shownAddress: widget.line.address,
        txid: _txid.text,
        sentAsShown: asShown ? widget.line : null,
      );
      if (mounted) Navigator.of(context).pop(true);
    } on Exception catch (e) {
      if (mounted) setState(() => _refusal = failureWords(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _txid.dispose();
    super.dispose();
  }

  /// Whether the line this sheet opened with is still the one the book
  /// asks for: a sync can change the payee's amount or address while it is
  /// open, and the code shown would then pay the old one.
  bool _stillAsked() {
    final d = widget.line;
    final now = widget.book.view(widget.bill.id)?.toPay.where((l) => l.id == d.id).firstOrNull;
    return now != null && now.uri == d.uri && now.address == d.address && now.zat == d.zat;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.book,
    builder: (context, _) =>
        _stillAsked() || (_busy && !_sentOld) ? _sheet(context) : _changed(context),
  );

  /// The person chose to record the old line from the changed state.
  bool _sentOld = false;

  Widget _changed(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NoticeCard(
            textKey: const Key('outsideChanged'),
            message: 'The bill changed while this was open. Close it and open '
                '${widget.line.to} again for the amount now owed.',
            error: true,
          ),
          const SizedBox(height: 16),
          FilledButton(
            key: const Key('outsideClose'),
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const Key('outsideSentAsShown'),
            onPressed: _busy
                ? null
                : () {
                    _sentOld = true;
                    _paid(asShown: true);
                  },
            child: Text('I already sent ${widget.line.to} what was shown'),
          ),
          const Note(
            'It is recorded as shown, for them to confirm. Anything still '
            'owed waits until they do.',
          ),
          if (_refusal != null) ...[
            const SizedBox(height: 8),
            NoticeCard(
              textKey: const Key('outsideSentAsShownRefusal'),
              message: _refusal!,
              error: true,
            ),
          ],
        ],
      ),
    ),
  );

  Widget _sheet(BuildContext context) {
    final d = widget.line;
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          24,
          16,
          16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Pay ${d.to}',
                textAlign: TextAlign.center,
                style: theme.appBarTheme.titleTextStyle,
              ),
              const SizedBox(height: 4),
              Text(
                '${zecText(d.zat)} (${fiatText(d.minor, widget.bill.currency)})',
                key: const Key('outsideAmount'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: QrImageView(
                    key: const Key('outsideQr'),
                    data: d.uri,
                    size: 220,
                    backgroundColor: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              const Note('Scan it in your wallet, or copy:'),
              RowCard(
                child: SelectableText(
                  d.address,
                  key: const Key('outsideAddress'),
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextButton(
                    key: const Key('copyAddress'),
                    onPressed: () => _copy('Address', d.address),
                    child: const Text('Copy address'),
                  ),
                  TextButton(
                    key: const Key('copyAmount'),
                    onPressed: () => _copy('Amount', renderAmount(d.zat)),
                    child: const Text('Copy amount'),
                  ),
                ],
              ),
              if (_copied != null)
                Text(_copied!, key: const Key('copied'), textAlign: TextAlign.center),
              const SizedBox(height: 8),
              TextField(
                key: const Key('outsideTxid'),
                // Codes and addresses: kept out of the keyboard's learning and history.
                enableIMEPersonalizedLearning: false,
                autocorrect: false,
                enableSuggestions: false,
                controller: _txid,
                decoration: const InputDecoration(
                  hintText: 'Transaction id (optional)',
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                key: const Key('paidOutside'),
                onPressed: _busy ? null : _paid,
                child: Text("I've paid ${d.to}"),
              ),
              const SizedBox(height: 8),
              const Text(
                'It stays owed until they confirm they received it.',
                key: Key('outsideAwaits'),
                textAlign: TextAlign.center,
              ),
              if (_refusal != null)
                NoticeCard(
                  textKey: const Key('outsideRefusal'),
                  message: _refusal!,
                  error: true,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The button that clears a send note on the wallet's answer [a], in
/// words; null for an answer that does not clear one (`noteMayGo`).
String? clearWords(WalletAnswer a) => switch (a) {
  WalletAnswer.declined => 'The wallet declined it: clear it',
  WalletAnswer.notBuilt => 'The wallet did not build it: clear it',
  WalletAnswer.unknown => 'The wallet does not know this request: clear it',
  WalletAnswer.expired => 'The request expired unsent: clear it',
  WalletAnswer.builtUnsent => null,
};

/// Pays one person who asked for USDC (CONNECT §6.6): the connected
/// wallet, when it declared `swaps`, quotes, pays the deposit and holds the
/// refund, and its answer records the payment. Splitz asks no swap provider
/// itself; without such a wallet the sheet says how else they can be paid.
class SwapSheet extends StatefulWidget {
  const SwapSheet({
    super.key,
    required this.book,
    required this.bill,
    required this.line,
    this.controller,
  });
  final BillBook book;
  final BillView bill;
  final OtherLaneLine line;
  final ConnectController? controller;

  @override
  State<SwapSheet> createState() => _SwapSheetState();
}

class _SwapSheetState extends State<SwapSheet> {
  String? _refusal;
  bool _busy = false;

  Future<void> _act(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) setState(() => _refusal = null);
    } on Exception catch (e) {
      if (mounted) setState(() => _refusal = failureWords(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// [SwapSheet.line] as the book asks for it now: a sync can change the
  /// debt or payout while the sheet is open, and what is shown and sent is
  /// that one. The line the sheet opened with once it is gone.
  OtherLaneLine _line() =>
      widget.book.view(widget.bill.id)?.swapsToPay.where((l) => l.id == widget.line.id).firstOrNull ??
      widget.line;

  Future<void> _walletSwap() => _act(() async {
    final c = widget.controller!;
    final d = _line();
    final why = await widget.book.swapThroughWallet(
      billId: widget.bill.id,
      to: d.id,
      connect: c,
      shownMinor: d.minor,
      shownPayout: d.payout,
    );
    if (why != null) throw BillRefusal(why);
    if (mounted) Navigator.of(context).pop(true);
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.book,
    builder: (context, _) => _sheet(context),
  );

  Widget _sheet(BuildContext context) {
    final d = _line();
    final v = widget.bill;
    final theme = Theme.of(context);
    final chain = chainName(d.payout.chain!);
    final wallet = (widget.controller?.takesSwaps ?? false) ? widget.controller!.wallet!.walletName : null;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          24,
          16,
          16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Text(
                'Pay ${d.to} in ${d.payout.asset}',
                textAlign: TextAlign.center,
                style: theme.appBarTheme.titleTextStyle,
              ),
              Text(
                '${fiatText(d.minor, v.currency)} as ${d.payout.asset} on '
                '$chain to ${shortForm(d.payout.address!)}',
                key: const Key('swapFor'),
                textAlign: TextAlign.center,
              ),
              if (wallet != null) ...[
                Note(
                  '$wallet swaps your ZEC and pays ${d.to} the '
                  '${d.payout.asset}. It shows you the quote and the deposit '
                  'address before you approve.',
                  textKey: const Key('swapWalletNote'),
                ),
                const Note(
                  'The deposit is public on the Zcash chain and the payout '
                  'is public on its own chain.',
                  textKey: Key('swapWalletPublic'),
                ),
                FilledButton(
                  key: const Key('swapWithWallet'),
                  onPressed: _busy ? null : _walletSwap,
                  child: Text(
                    v.closed || !v.iCreated
                        ? 'Send with $wallet'
                        : 'Close bill and send with $wallet',
                  ),
                ),
                Text(
                  'It stays owed until ${d.to} confirms the ${d.payout.asset} arrived.',
                  textAlign: TextAlign.center,
                ),
              ] else
                NoticeCard(
                  textKey: const Key('swapNoWallet'),
                  message: 'Paying in ${d.payout.asset} needs a connected '
                      'wallet that swaps. Connect one, or ask ${d.to} to be '
                      'paid in ZEC or cash first.',
                ),
              if (_refusal != null)
                NoticeCard(
                  textKey: const Key('swapRefusal'),
                  message: _refusal!,
                  error: true,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
