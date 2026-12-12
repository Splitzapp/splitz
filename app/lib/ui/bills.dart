/// Bill screens: the list, a new bill, one bill (what this device owes or is
/// owed, its people and expenses), and a new expense. Settling is on
/// `settle.dart`'s screens.
///
/// Every figure is BillBook's (splitz_core / splitz_host); nothing here
/// computes an amount.
library;

import 'package:flutter/material.dart';
import 'package:splitz_core/splitz_core.dart' as protocol;

import '../src/bills/bill_book.dart';
import '../src/bills/prices.dart';
import '../src/connect/controller.dart';
import 'chrome.dart';
import 'payouts.dart';
import 'settle.dart';
import 'sharing.dart';

export 'settle.dart';

/// A bill's headline: this device's balance on it, or why there is none.
String billHeadline(BillView v) {
  final mine = v.mine;
  if (mine == null || mine.minor == 0) {
    if (v.bill.expenses.isEmpty) return 'No expenses yet';
    return v.allEven ? 'All settled' : 'You owe nothing';
  }
  final figure = fiatText(mine.minor, v.currency);
  return mine.owes ? 'You owe $figure' : "You're owed $figure";
}

class BillsPanel extends StatelessWidget {
  const BillsPanel({
    super.key,
    required this.book,
    required this.controller,
    this.newBillButton = true,
    this.pricesLine = true,
  });
  final BillBook book;
  final ConnectController controller;

  /// Draws "New bill" under the list; off where the screen has its own.
  final bool newBillButton;

  /// Draws the live-price line and Refresh; off where the screen has its
  /// own.
  final bool pricesLine;

  /// Asks before erasing: the bills cannot be opened again once erased, and
  /// they open again on their own if the keychain gives the key back.
  Future<void> _confirmErase(BuildContext context) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Erase these bills?'),
        content: const Text(
          'The key that opens the bills on this device is missing from the '
          'keychain. Erased bills cannot be brought back. If the key returns '
          '(for example after restoring this phone), they open again '
          'without erasing.',
        ),
        actions: [
          TextButton(
            key: const Key('eraseCancel'),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep them'),
          ),
          TextButton(
            key: const Key('eraseConfirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Erase'),
          ),
        ],
      ),
    );
    if (yes != true || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await book.eraseUnopenable();
    } on Object catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Bills could not be erased: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final prices = book.prices;
    return ListenableBuilder(
      listenable: Listenable.merge([book, ?prices]),
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SectionLabel('Bills'),
          if (book.error != null)
            NoticeCard(
              textKey: const Key('billsError'),
              message: book.error!,
              error: true,
            ),
          if (book.keyLost)
            OutlinedButton(
              key: const Key('eraseUnopenable'),
              onPressed: () => _confirmErase(context),
              child: const Text('Erase the bills this device cannot open'),
            ),
          if (book.loaded && book.bills.isEmpty) const Note('No bills yet.'),
          for (final (i, b) in book.bills.indexed)
            _BillCard(
              key: Key('bill$i'),
              view: b,
              open: (screen) => Navigator.of(
                context,
              ).push(MaterialPageRoute<void>(builder: (_) => screen)),
              bill: BillScreen(
                book: book,
                controller: controller,
                billId: b.id,
              ),
              settle: SettleScreen(
                book: book,
                controller: controller,
                billId: b.id,
              ),
            ),
          if (newBillButton) ...[
            const SizedBox(height: 8),
            Center(
              child: FilledButton(
                key: const Key('newBill'),
                onPressed: book.loaded
                    ? () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => NewBillScreen(book: book),
                        ),
                      )
                    : null,
                child: const Text('New bill'),
              ),
            ),
            Center(
              child: TextButton(
                key: const Key('joinBill'),
                onPressed: book.loaded
                    ? () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => JoinBillScreen(
                            book: book,
                            opened: (id, answer) {
                              final nav = Navigator.of(context);
                              nav.push(
                                MaterialPageRoute<void>(
                                  builder: (_) => BillScreen(
                                    book: book,
                                    controller: controller,
                                    billId: id,
                                  ),
                                ),
                              );
                              if (answer != null) {
                                nav.push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => AnswerScreen(answer: answer),
                                  ),
                                );
                              }
                            },
                          ),
                        ),
                      )
                    : null,
                child: const Text('Join a bill'),
              ),
            ),
          ],
          if (syncWords(book) case final words?)
            Note(words, textKey: const Key('syncStatus')),
          if (pricesLine && prices != null)
            Row(
              children: [
                Expanded(
                  child: Note(
                    prices.error ??
                        (!prices.refreshed
                            ? 'Reading live prices…'
                            : prices.stale
                            ? 'Live prices are out of date.'
                            : 'Live prices are up to date.'),
                    textKey: const Key('pricesStatus'),
                  ),
                ),
                TextButton(
                  key: const Key('refreshPrices'),
                  onPressed: prices.refresh,
                  child: const Text('Refresh'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// One bill in the list: its name and headline, and "Settle" straight to
/// Settle up once it is closed with payments of this device's due.
class _BillCard extends StatelessWidget {
  const _BillCard({
    super.key,
    required this.view,
    required this.open,
    required this.bill,
    required this.settle,
  });
  final BillView view;
  final void Function(Widget) open;
  final Widget bill;
  final Widget settle;

  @override
  Widget build(BuildContext context) {
    final v = view;
    final due = v.closed && v.toPay.isNotEmpty;
    final theme = Theme.of(context);
    return RowCard(
      onTap: () => open(bill),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(v.bill.name, style: theme.textTheme.bodyLarge),
                Text(
                  due
                      ? '${billHeadline(v)} · ready to settle'
                      : billHeadline(v),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (due)
            FilledButton(
              key: Key('settleBill-${v.id}'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(0, 36),
                padding: const EdgeInsets.symmetric(horizontal: 16),
              ),
              onPressed: () => open(settle),
              child: const Text('Settle'),
            )
          else
            const Icon(Icons.chevron_right),
        ],
      ),
    );
  }
}

class NewBillScreen extends StatefulWidget {
  const NewBillScreen({super.key, required this.book});
  final BillBook book;

  @override
  State<NewBillScreen> createState() => _NewBillScreenState();
}

class _NewBillScreenState extends State<NewBillScreen> {
  final _name = TextEditingController();
  final _me = TextEditingController();
  final _currency = TextEditingController();
  final List<(TextEditingController, PayoutDraft)> _people = [];
  String? _refusal;

  @override
  void initState() {
    super.initState();
    _currency.text = defaultCurrency(
      WidgetsBinding.instance.platformDispatcher.locale.toString(),
    );
    _addPerson();
  }

  void _addPerson() => setState(
    () => _people.add((TextEditingController(), PayoutDraft())),
  );

  /// True while the bill is being created; a second tap is ignored, so a
  /// double tap creates one bill and pops this screen once.
  bool _creating = false;

  Future<void> _create() async {
    if (_creating) return;
    _creating = true;
    try {
      await widget.book.createBill(
        name: _name.text,
        myName: _me.text,
        currency: _currency.text,
        people: [
          for (final (n, d) in _people)
            (n.text, d.kind == PayoutKind.zec ? d.zec.text : ''),
        ],
        payoutAt: {
          for (final (i, (_, d)) in _people.indexed)
            if (d.kind != PayoutKind.zec) i: d.payout,
        },
      );
      // stays set: the screen is leaving
      if (mounted) Navigator.of(context).pop();
    } on Exception catch (e) {
      _creating = false;
      if (mounted) setState(() => _refusal = failureWords(e));
    } catch (_) {
      _creating = false;
      rethrow;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _me.dispose();
    _currency.dispose();
    for (final (n, d) in _people) {
      n.dispose();
      d.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('New bill')),
      bottomNavigationBar: BottomActions(
        children: [
          FilledButton(
            key: const Key('createBill'),
            onPressed: _create,
            child: const Text('Create bill'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        children: [
          TextField(
            enableIMEPersonalizedLearning: false,
            key: const Key('billName'),
            controller: _name,
            decoration: const InputDecoration(hintText: 'What is it for?'),
          ),
          const SizedBox(height: 8),
          TextField(
            enableIMEPersonalizedLearning: false,
            key: const Key('myName'),
            controller: _me,
            decoration: const InputDecoration(hintText: 'Your name'),
          ),
          const SizedBox(height: 8),
          TextField(
            enableIMEPersonalizedLearning: false,
            key: const Key('billCurrency'),
            controller: _currency,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              labelText: 'Currency (ISO code, such as USD or EUR)',
            ),
          ),
          const SectionLabel('People you split with'),
          for (final (i, (n, d)) in _people.indexed) ...[
            TextField(
              enableIMEPersonalizedLearning: false,
              key: Key('personName$i'),
              controller: n,
              decoration: const InputDecoration(hintText: 'Name'),
            ),
            const SizedBox(height: 8),
            PayoutPicker(
              draft: d,
              tag: '$i',
              zecKey: Key('personAddress$i'),
            ),
            const SizedBox(height: 16),
          ],
          Center(
            child: OutlinedButton(
              key: const Key('addPerson'),
              onPressed: _addPerson,
              child: const Text('Add person'),
            ),
          ),
          if (_refusal != null)
            NoticeCard(
              textKey: const Key('billRefusal'),
              message: _refusal!,
              error: true,
            ),
        ],
      ),
    );
  }
}

/// One bill: what this device owes or is owed, who is on it and where each
/// is paid, and its expenses. "Add expense" and "Settle up" open their own
/// screens.
class BillScreen extends StatefulWidget {
  const BillScreen({
    super.key,
    required this.book,
    required this.controller,
    required this.billId,
  });
  final BillBook book;
  final ConnectController controller;
  final String billId;

  @override
  State<BillScreen> createState() => _BillScreenState();
}

class _BillScreenState extends State<BillScreen> with BillActions {
  BillBook get book => widget.book;

  Future<void> _editAddress(BillView v, String id) async {
    final who = v.bill.participant(id);
    final payout = await askPayout(
      context,
      name: v.nameOf(id),
      initial: who?.payouts.firstOrNull ??
          protocol.Payout(type: 'zec', address: who?.publishedAddress ?? ''),
    );
    if (payout != null) {
      await run(() => book.setPayout(billId: v.id, id: id, payout: payout));
    }
  }

  /// The creator, on an open bill holding a name added by hand and
  /// somebody who joined as themselves (SPEC §14.11).
  bool _mergeOffered(BillView v) {
    if (!v.iCreated || v.closed) return false;
    final (:added, :joined) = mergeCandidates(v);
    return added.isNotEmpty && joined.any((id) => id != v.me);
  }

  /// The answer for whoever shared [billId] by a whole-bill scan, again
  /// (SPEC §11.2): this device's entries they have not seen.
  Future<void> _showAnswer(String billId) => run(() async {
    final answer = await book.answerFor(billId);
    if (answer == null) {
      throw const BillRefusal('Whoever shared this bill already has everything in your answer.');
    }
    if (mounted) _push(AnswerScreen(answer: answer));
  });

  void _push(Widget screen) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => screen));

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
        final theme = Theme.of(context);
        final muted = theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        );
        final people = v.bill.participants.length;
        final settle = SettleScreen(
          book: book,
          controller: widget.controller,
          billId: v.id,
        );
        return Scaffold(
          appBar: AppBar(
            title: Text(v.bill.name.isEmpty ? 'Bill' : v.bill.name),
            actions: [
              IconButton(
                key: const Key('shareBill'),
                tooltip: 'Share bill',
                icon: const Icon(Icons.ios_share),
                onPressed: () => _push(ShareBillScreen(book: book, billId: v.id)),
              ),
              if ((v.closed && v.iCreated) ||
                  v.canRecordFrom.isNotEmpty ||
                  _mergeOffered(v) ||
                  book.joinedByScan(v.id))
                PopupMenuButton<String>(
                  key: const Key('billMenu'),
                  icon: const Icon(Icons.more_horiz),
                  onSelected: (choice) {
                    switch (choice) {
                      case 'received':
                        _push(
                          ReceivedScreen(
                            book: book,
                            controller: widget.controller,
                            billId: v.id,
                          ),
                        );
                      case 'reopen':
                        run(() => book.reopen(v.id));
                      case 'merge':
                        _push(MergeScreen(book: book, billId: v.id));
                      case 'answer':
                        _showAnswer(v.id);
                    }
                  },
                  itemBuilder: (_) => [
                    if (v.canRecordFrom.isNotEmpty)
                      const PopupMenuItem(
                        key: Key('menuReceived'),
                        value: 'received',
                        child: Text('Somebody paid you outside the app'),
                      ),
                    if (_mergeOffered(v))
                      const PopupMenuItem(
                        key: Key('menuMerge'),
                        value: 'merge',
                        child: Text('A name you added has joined'),
                      ),
                    if (book.joinedByScan(v.id))
                      const PopupMenuItem(
                        key: Key('menuAnswer'),
                        value: 'answer',
                        child: Text('Show your answer again'),
                      ),
                    if (v.closed && v.iCreated)
                      const PopupMenuItem(
                        key: Key('reopen'),
                        value: 'reopen',
                        child: Text('Reopen for expenses'),
                      ),
                  ],
                ),
            ],
          ),
          bottomNavigationBar: BottomActions(
            children: [
              FilledButton(
                key: const Key('openAddExpense'),
                // §14.9: no expense while the bill is closed for settling.
                onPressed: v.closed
                    ? null
                    : () => _push(AddExpenseScreen(book: book, billId: v.id)),
                child: const Text('Add expense'),
              ),
              SecondaryButton(
                key: const Key('openSettle'),
                onPressed: () => _push(settle),
                child: const Text('Settle up'),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              Text(
                billHeadline(v),
                key: const Key('billHeadline'),
                style: theme.textTheme.titleLarge,
              ),
              const SizedBox(height: 4),
              Text(
                '$people ${people == 1 ? 'person' : 'people'} · '
                '${fiatText(v.total, v.currency)} total',
                key: const Key('billSummary'),
                style: muted,
              ),
              if (v.closed)
                const NoticeCard(
                  textKey: Key('closedNotice'),
                  message: 'Closed for settling: no new expenses.',
                ),
              if (v.toConfirm.isNotEmpty)
                RowCard(
                  key: const Key('confirmBanner'),
                  onTap: () => _push(settle),
                  child: CardLine(
                    title: v.toConfirm.length == 1
                        ? 'A payment to you is waiting for your confirmation'
                        : '${v.toConfirm.length} payments to you are waiting '
                              'for your confirmation',
                    chevron: true,
                  ),
                ),
              ?refusalCard(),
              const SectionLabel('People'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final p in v.bill.participants)
                    ActionChip(
                      key: Key(p.id == v.me ? 'person-${p.id}' : 'editAddress-${p.id}'),
                      label: Text(p.id == v.me ? '${v.nameOf(p.id)} (you)' : v.nameOf(p.id)),
                      tooltip: payoutText(p),
                      onPressed: () => _editAddress(v, p.id),
                    ),
                ],
              ),
              for (final p in v.bill.participants)
                Note(
                  p.id == v.me
                      ? 'You are paid at: ${payoutText(p)}'
                      : '${v.nameOf(p.id)}: ${payoutText(p)}',
                  textKey: Key('payout-${p.id}'),
                ),
              const SectionLabel('Expenses'),
              if (v.bill.expenses.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Text('Nothing on it yet.'),
                )
              else
                for (final (i, e) in v.bill.expenses.indexed.toList().reversed)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                e.description.isEmpty
                                    ? 'Expense'
                                    : e.description,
                                key: Key('expense$i'),
                              ),
                              Text(
                                '${v.nameOf(e.paidBy)} paid',
                                key: Key('expensePaidBy$i'),
                                style: muted,
                              ),
                            ],
                          ),
                        ),
                        Text(
                          fiatText(e.amount, v.currency),
                          key: Key('expenseAmount$i'),
                          style: theme.textTheme.bodyLarge,
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        );
      },
    );
  }
}

/// A new expense: what for, how much in the bill's currency, who paid, and
/// who it is split equally among.
class AddExpenseScreen extends StatefulWidget {
  const AddExpenseScreen({super.key, required this.book, required this.billId});
  final BillBook book;
  final String billId;

  @override
  State<AddExpenseScreen> createState() => _AddExpenseScreenState();
}

class _AddExpenseScreenState extends State<AddExpenseScreen> with BillActions {
  final _description = TextEditingController();
  final _amount = TextEditingController();
  String? _paidBy;
  Set<String>? _among;

  @override
  void dispose() {
    _description.dispose();
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.book,
    builder: (context, _) {
      final v = widget.book.view(widget.billId);
      if (v == null) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('No such bill.')),
        );
      }
      final ids = [for (final p in v.bill.participants) p.id];
      final among = _among ?? ids.toSet();
      final paidBy = ids.contains(_paidBy) ? _paidBy! : v.me;
      return Scaffold(
        appBar: AppBar(title: const Text('Add expense')),
        bottomNavigationBar: BottomActions(
          children: [
            FilledButton(
              key: const Key('addExpense'),
              // Back to the bill once written; a refusal keeps the form.
              onPressed: () async {
                var added = false;
                await run(() async {
                  await widget.book.addExpense(
                    billId: v.id,
                    paidBy: paidBy,
                    amount: _amount.text,
                    among: among,
                    description: _description.text,
                  );
                  added = true;
                });
                if (added && context.mounted) Navigator.of(context).pop();
              },
              child: const Text('Add'),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          children: [
            TextField(
              enableIMEPersonalizedLearning: false,
              key: const Key('expenseDescription'),
              controller: _description,
              decoration: const InputDecoration(hintText: 'What was it for?'),
            ),
            const SizedBox(height: 8),
            TextField(
              enableIMEPersonalizedLearning: false,
              key: const Key('expenseAmount'),
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(hintText: 'Amount in ${v.currency}'),
            ),
            const SectionLabel('Paid by'),
            Wrap(
              key: const Key('paidBy'),
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final id in ids)
                  ChoiceChip(
                    key: Key('paidBy-$id'),
                    label: Text(v.nameOf(id)),
                    showCheckmark: false,
                    selected: id == paidBy,
                    onSelected: (_) => setState(() => _paidBy = id),
                  ),
              ],
            ),
            SectionLabel(
              'Who shared this? Split equally.',
              trailing: '${among.length} of ${ids.length}',
            ),
            for (final id in ids)
              CheckboxListTile(
                key: Key('among-$id'),
                contentPadding: EdgeInsets.zero,
                title: Text(v.nameOf(id)),
                value: among.contains(id),
                onChanged: (on) => setState(() {
                  final next = {...among};
                  if (on ?? false) {
                    next.add(id);
                  } else {
                    next.remove(id);
                  }
                  _among = next;
                }),
              ),
            ?refusalCard(),
          ],
        ),
      );
    },
  );
}
