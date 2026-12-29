/// Bill screens: the list, a new bill, one bill (what this device owes or is
/// owed, its people and expenses), and a new expense. Settling is on
/// `settle.dart`'s screens.
///
/// Every figure is BillBook's (splitz_core / splitz_host); nothing here
/// computes an amount.
library;

import 'package:flutter/material.dart';
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart' show displayText;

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
          if (book.bills.isEmpty) const SectionLabel('Bills'),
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
          if (book.bills.isNotEmpty)
            ListCard(
              title: 'Bills',
              children: [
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
              ],
            ),
          if (newBillButton) ...[
            const SizedBox(height: 8),
            Center(
              child: FilledButton(
                key: const Key('newBill'),
                onPressed: book.loaded
                    ? () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              NewBillScreen(book: book, controller: controller),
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
                    ? () => openJoinBill(context, book, controller)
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
    final due = v.closed && v.hasToPay;
    final theme = Theme.of(context);
    return RowCard(
      onTap: () => open(bill),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(displayText(v.bill.name), style: theme.textTheme.bodyLarge),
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
  const NewBillScreen({super.key, required this.book, this.controller});
  final BillBook book;

  /// When given, the new bill opens in place of this screen, where people
  /// are added or invited; otherwise this screen closes.
  final ConnectController? controller;

  @override
  State<NewBillScreen> createState() => _NewBillScreenState();
}

class _NewBillScreenState extends State<NewBillScreen> {
  final _name = TextEditingController();
  final _me = TextEditingController();
  final _currency = TextEditingController();
  String? _refusal;

  @override
  void initState() {
    super.initState();
    _currency.text = newBillCurrency;
  }

  /// True while the bill is being created; a second tap is ignored, so a
  /// double tap creates one bill and pops this screen once.
  bool _creating = false;

  Future<void> _create() async {
    if (_creating) return;
    _creating = true;
    try {
      final id = await widget.book.createBill(
        name: _name.text,
        myName: _me.text,
        currency: _currency.text,
        people: const [],
      );
      // stays set: the screen is leaving
      if (!mounted) return;
      final c = widget.controller;
      if (c == null) {
        Navigator.of(context).pop();
      } else {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) =>
                BillScreen(book: widget.book, controller: c, billId: id),
          ),
        );
      }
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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('New bill')),
      bottomNavigationBar: BottomActions(
        notice: _refusal == null
            ? null
            : NoticeCard(
                textKey: const Key('billRefusal'),
                message: _refusal!,
                error: true,
              ),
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
            decoration: const InputDecoration(
              labelText: 'What is it for?',
              hintText: 'Dinner',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            enableIMEPersonalizedLearning: false,
            key: const Key('myName'),
            controller: _me,
            decoration: const InputDecoration(
              labelText: 'Your name on this bill',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            enableIMEPersonalizedLearning: false,
            key: const Key('billCurrency'),
            controller: _currency,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              labelText: 'Currency',
              hintText: 'USD',
            ),
          ),
          const Note(
            'Next you add the people you are splitting with, or invite them '
            'to join from their own phone.',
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

  /// Asks for a name, then how they are paid, and puts them on the bill in
  /// one record; cancelling the second question adds them with no way to
  /// be paid yet.
  Future<void> _addSomeone(String billId) async {
    final name = await askName(context);
    if (name == null || !mounted) return;
    final payout = await askPayout(
      context,
      name: name,
      initial: const protocol.Payout(type: 'zec', address: ''),
    );
    if (!mounted) return;
    await run(
      () => book.addPerson(
        billId: billId,
        name: name,
        payout: payout?.$1,
        public: payout?.$2 ?? false,
      ),
    );
  }

  Future<void> _editAddress(BillView v, String id) async {
    final who = v.bill.participant(id);
    final payout = await askPayout(
      context,
      name: v.nameOf(id),
      initial:
          who?.payouts.firstOrNull ??
          protocol.Payout(type: 'zec', address: who?.publishedAddress ?? ''),
      // Only the person on this device is paid at their wallet's address.
      wallet: id == v.me ? widget.controller : null,
      keepsShielded: hasShieldedAddress(who),
    );
    if (payout case (final p, final public)) {
      await run(
        () => book.setPayout(billId: v.id, id: id, payout: p, public: public),
      );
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
      throw const BillRefusal(
        'Whoever shared this bill already has everything in your answer.',
      );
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
            title: Text(displayText(v.bill.name).isEmpty ? 'Bill' : displayText(v.bill.name)),
            actions: [
              IconButton(
                key: const Key('shareBill'),
                tooltip: 'Share bill',
                icon: const Icon(Icons.ios_share),
                onPressed: () =>
                    _push(ShareBillScreen(book: book, billId: v.id)),
              ),
              if (v.iCreated ||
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
                      case 'close':
                        run(() => book.close(v.id));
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
                    // Paying waits for the close (SPEC §10.9); a creator who
                    // owes nothing closes the bill here.
                    if (!v.closed && v.iCreated)
                      const PopupMenuItem(
                        key: Key('closeBill'),
                        value: 'close',
                        child: Text('Close for settling'),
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
            notice: refusalCard(),
            children: [
              FilledButton(
                key: const Key('openAddExpense'),
                // §14.9: no expense while the bill is closed for settling.
                onPressed: v.closed
                    ? null
                    : () => _push(AddExpenseScreen(book: book, billId: v.id)),
                child: const Text('Add expense'),
              ),
              // Paying waits for the close (SPEC §10.9). A payment to
              // confirm before then is reached from confirmBanner; a send
              // already out (the bill reopened since) keeps its recovery.
              SecondaryButton(
                key: const Key('openSettle'),
                onPressed: v.closed || book.sendOut(v.id)
                    ? () => _push(settle)
                    : null,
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
                )
              else
                Note(
                  v.iCreated
                      ? 'Close the bill from the ⋯ menu to settle up.'
                      : 'Settling waits for ${v.nameOf(v.folded.creatorId)} to close the bill.',
                  textKey: const Key('settleWaitsForClose'),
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
              Row(
                children: [
                  const Expanded(child: SectionLabel('People')),
                  IconButton(
                    key: const Key('addSomeone'),
                    tooltip: 'Add someone',
                    icon: const Icon(Icons.person_add_alt),
                    onPressed: busy ? null : () => _addSomeone(v.id),
                  ),
                  IconButton(
                    key: const Key('inviteSomeone'),
                    tooltip: 'Invite someone',
                    icon: const Icon(Icons.qr_code),
                    onPressed: () =>
                        _push(ShareBillScreen(book: book, billId: v.id)),
                  ),
                ],
              ),
              PeopleStrip(
                chips: [
                  for (final p in v.bill.participants)
                    ActionChip(
                      key: Key(
                        p.id == v.me ? 'person-${p.id}' : 'editAddress-${p.id}',
                      ),
                      label: Text(
                        p.id == v.me
                            ? '${v.nameOf(p.id)} (you)'
                            : v.nameOf(p.id),
                        key: Key('payout-${p.id}'),
                      ),
                      tooltip: payoutText(p),
                      onPressed: () => _editAddress(v, p.id),
                    ),
                ],
              ),
              if (v.noWayToBePaid)
                const Note(
                  'You have no way to be paid on this bill. Tap your name to '
                  'add an address, or to be paid in cash or USDC.',
                  textKey: Key('noWayToBePaid'),
                ),
              if (v.bill.expenses.isEmpty) ...[
                const SectionLabel('Expenses'),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Text('Nothing on it yet.'),
                ),
              ] else
                ListCard(
                  title: 'Expenses',
                  children: [
                    for (final (i, e)
                        in v.bill.expenses.indexed.toList().reversed)
                      RowCard(
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    displayText(e.description).isEmpty
                                        ? 'Expense'
                                        : displayText(e.description),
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
          notice: refusalCard(),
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
            ListCard(
              title: 'Who shared this? Split equally.',
              trailing: '${among.length} of ${ids.length}',
              children: [
                for (final id in ids)
                  CheckboxListTile(
                    key: Key('among-$id'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16),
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
              ],
            ),
          ],
        ),
      );
    },
  );
}

/// Asks for the name of somebody to add. Answers the trimmed name, or null
/// when cancelled or left empty.
Future<String?> askName(BuildContext context) =>
    showDialog<String>(context: context, builder: (_) => const _NameDialog());

class _NameDialog extends StatefulWidget {
  const _NameDialog();

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _done() {
    final n = _name.text.trim();
    Navigator.of(context).pop(n.isEmpty ? null : n);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Add someone'),
    content: TextField(
      key: const Key('someoneName'),
      controller: _name,
      autofocus: true,
      enableIMEPersonalizedLearning: false,
      textCapitalization: TextCapitalization.words,
      decoration: const InputDecoration(hintText: 'Their name'),
      onSubmitted: (_) => _done(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      TextButton(
        key: const Key('someoneAdd'),
        onPressed: _done,
        child: const Text('Add'),
      ),
    ],
  );
}

/// Opens "Join a bill"; once joined, the bill opens, with the answer to
/// show whoever shared it by a whole-bill scan on top, if any.
Future<void> openJoinBill(
  BuildContext context,
  BillBook book,
  ConnectController controller,
) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => JoinBillScreen(
      book: book,
      opened: (id, answer) {
        final nav = Navigator.of(context);
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) =>
                BillScreen(book: book, controller: controller, billId: id),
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
);

/// A bill's people as chips in at most two rows, the first holding the
/// first half; wider than the screen, the rows scroll sideways together
/// under a scrollbar that stays visible.
class PeopleStrip extends StatefulWidget {
  const PeopleStrip({super.key, required this.chips});
  final List<Widget> chips;

  @override
  State<PeopleStrip> createState() => _PeopleStripState();
}

class _PeopleStripState extends State<PeopleStrip> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.chips;
    final split = c.length <= 2 ? c.length : (c.length + 1) ~/ 2;
    Widget row(List<Widget> chips) => Row(spacing: 8, children: chips);
    return Scrollbar(
      key: const Key('peopleStrip'),
      controller: _scroll,
      thumbVisibility: true,
      child: SingleChildScrollView(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            row(c.sublist(0, split)),
            if (split < c.length) row(c.sublist(split)),
          ],
        ),
      ),
    );
  }
}
