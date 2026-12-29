/// Sharing a bill with somebody's own device, and joining one (SPEC §11),
/// and the line saying how the shared bills last synced (§15.5).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_zxing/scanner.dart' as zxing;
import 'package:qr_flutter/qr_flutter.dart';

import 'package:splitz_host/splitz_host.dart' show RemovalPlan;

import '../src/bills/bill_book.dart';
import '../src/connect/payee.dart';
import '../src/sensitive_clipboard.dart';
import 'chrome.dart';
import 'public_address.dart';
import 'settle.dart' show Note;

/// Words for how the shared bills last synced, or null when this build
/// names no relay.
String? syncWords(BillBook book) {
  if (book.relay == null) return null;
  final error = book.syncError;
  if (error != null) return error;
  final at = book.lastSync?.toLocal();
  if (at == null) return 'Shared bills have not synced yet.';
  String two(int n) => n.toString().padLeft(2, '0');
  return 'Shared bills synced at ${two(at.hour)}:${two(at.minute)}.';
}

/// The code that brings [billId] to another device: the whole bill when it
/// fits one scan, otherwise the invite, which brings it through the relay.
class ShareBillScreen extends StatefulWidget {
  const ShareBillScreen({super.key, required this.book, required this.billId});
  final BillBook book;
  final String billId;

  @override
  State<ShareBillScreen> createState() => _ShareBillScreenState();
}

class _ShareBillScreenState extends State<ShareBillScreen> {
  ({String invite, String? whole})? _shared;
  String? _refusal;
  final _answer = TextEditingController();
  String? _answerWords;

  Future<void> _take() async {
    try {
      await widget.book.takeAnswer(widget.billId, _answer.text);
      _answer.clear();
      if (mounted) setState(() => _answerWords = 'Their answer is on the bill.');
    } on Exception catch (e) {
      if (mounted) setState(() => _answerWords = failureWords(e));
    }
  }

  @override
  void dispose() {
    _answer.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    widget.book.shareBill(widget.billId).then(
      (s) {
        if (mounted) setState(() => _shared = s);
      },
      onError: (Object e) {
        if (mounted) {
          setState(() => _refusal = e is Exception ? failureWords(e) : 'Could not share.');
        }
      },
    );
  }

  Future<void> _copy(String code) async {
    await copySensitive(code);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Code copied')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _shared;
    // With a relay the short invite is enough: the bill follows through
    // the relay. Without one, the code has to carry the whole bill.
    final whole = s != null && (widget.book.relay == null && s.whole != null);
    final code = s == null ? null : (whole ? s.whole! : s.invite);
    return Scaffold(
      appBar: AppBar(title: const Text('Invite')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        children: [
          if (_refusal != null)
            NoticeCard(textKey: const Key('shareRefusal'), message: _refusal!, error: true),
          if (code != null) ...[
            Note(
              whole
                  ? 'Anyone who scans this sees the whole bill and can add to it.'
                  : 'Anyone who scans this can join the bill and add to it.',
              textKey: const Key('shareWarning'),
            ),
            const SizedBox(height: 12),
            ShareCode(key: const Key('shareCode'), code: code, whole: whole),
            Center(
              child: TextButton(
                key: const Key('copyShareCode'),
                onPressed: () => _copy(code),
                child: const Text('Copy'),
              ),
            ),
            if (whole) ...[
              const SectionLabel('Their answer'),
              const Note('Once they join, their phone shows an answer code. Paste '
                  'it here so this bill shows them too.'),
              TextField(
                key: const Key('answerCode'),
                // Codes and addresses: kept out of the keyboard's learning and history.
                enableIMEPersonalizedLearning: false,
                autocorrect: false,
                enableSuggestions: false,
                controller: _answer,
                maxLines: 2,
                decoration: const InputDecoration(hintText: 'Their answer code'),
              ),
              Center(
                child: TextButton(
                  key: const Key('takeAnswer'),
                  onPressed: _take,
                  child: const Text('Take their answer'),
                ),
              ),
              if (_answerWords != null) Note(_answerWords!, textKey: const Key('answerWords')),
            ],
          ] else if (_refusal == null)
            const Center(child: CircularProgressIndicator()),
        ],
      ),
    );
  }
}

/// Reads one QR code with the camera and returns its text, or null when the
/// person closes the scanner. Frames are decoded on the device by zxing-cpp
/// (flutter_zxing); no frame and no decoded text is sent anywhere. Photo
/// picking is off: the scanner asks for the camera only.
Future<String?> scanJoinCode(BuildContext context) async {
  final code = await zxing.scanBarcode(
    context,
    formats: {zxing.BarcodeFormat.qrCode},
    hint: 'Point the camera at the code on their phone',
    template: const zxing.ScannerTemplate.minimal(photoButton: false),
  );
  return code?.text;
}

/// Joins a bill somebody shared: their code, by scan or paste, this
/// person's name on it and, when they have one, the Unified Address they are
/// paid at. Without one they join all the same and set how they are paid on
/// the bill.
class JoinBillScreen extends StatefulWidget {
  const JoinBillScreen({super.key, required this.book, this.opened, this.scan = scanJoinCode});
  final BillBook book;

  /// Reads a code with the camera ([scanJoinCode]); the text it returns
  /// fills the code field, as a paste does.
  final Future<String?> Function(BuildContext context) scan;

  /// Called once joined, with the bill id and the answer to show whoever
  /// shared it by a whole-bill scan ([BillBook.answerFor]), if any.
  final void Function(String billId, String? answer)? opened;

  @override
  State<JoinBillScreen> createState() => _JoinBillScreenState();
}

class _JoinBillScreenState extends State<JoinBillScreen> {
  final _code = TextEditingController();
  final _me = TextEditingController();
  final _address = TextEditingController();
  final _public = PublicChoice();
  String? _refusal;
  bool _joining = false;

  Future<void> _join() async {
    if (_joining) return;
    setState(() => _joining = true);
    try {
      final id = await widget.book.joinScanned(
        _code.text,
        myName: _me.text,
        payTo: _address.text,
        public: _public.allows(_address.text),
      );
      final answer = await widget.book.answerFor(id);
      if (!mounted) return;
      Navigator.of(context).pop();
      widget.opened?.call(id, answer);
    } on Exception catch (e) {
      if (mounted) setState(() => _refusal = failureWords(e));
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null) _code.text = text;
  }

  Future<void> _scan() async {
    final text = await widget.scan(context);
    if (text != null && mounted) _code.text = text;
  }

  @override
  void dispose() {
    _code.dispose();
    _me.dispose();
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Join a bill')),
        bottomNavigationBar: BottomActions(
        notice: _refusal == null ? null : NoticeCard(textKey: const Key('joinRefusal'), message: _refusal!, error: true),
          children: [
            FilledButton(
              key: const Key('joinScanned'),
              onPressed: _joining ? null : _join,
              child: const Text('Join bill'),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          children: [
            TextField(
              key: const Key('joinCode'),
              // Codes and addresses: kept out of the keyboard's learning and history.
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              enableSuggestions: false,
              controller: _code,
              maxLines: 3,
              decoration: const InputDecoration(hintText: 'The code you were sent'),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  key: const Key('scanJoinCode'),
                  onPressed: _scan,
                  icon: const Icon(Icons.qr_code_scanner),
                  label: const Text('Scan'),
                ),
                TextButton(
                  key: const Key('pasteJoinCode'),
                  onPressed: _paste,
                  child: const Text('Paste'),
                ),
              ],
            ),
            TextField(
              enableIMEPersonalizedLearning: false,
              key: const Key('joinName'),
              controller: _me,
              decoration: const InputDecoration(hintText: 'Your name'),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('joinAddress'),
              // Codes and addresses: kept out of the keyboard's learning and history.
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              enableSuggestions: false,
              controller: _address,
              decoration: const InputDecoration(hintText: 'Your Unified Address with Orchard (optional)'),
            ),
            PublicAddressChoice(field: _address, choice: _public),
            const SizedBox(height: 8),
            const Note(
              'No address? Join without one. Later, tap your name on the bill '
              'to add one, or to be paid in cash or USDC.',
              textKey: Key('joinAddressLater'),
            ),
          ],
        ),
      );
}

/// The names the creator added by hand ([added]) and the people who joined
/// as themselves ([joined]) on [v], for a merge (SPEC §14.11).
({List<String> added, List<String> joined}) mergeCandidates(BillView v) {
  final bound = v.folded.identities.bound;
  return (
    added: [
      for (final p in v.bill.participants)
        if (p.id != v.me && p.identityKey == null && !bound.containsKey(p.id)) p.id,
    ],
    joined: [
      for (final p in v.bill.participants)
        if (bound.containsKey(p.id)) p.id,
    ],
  );
}

/// The creator says a name they added by hand is somebody who has since
/// joined: the plan is shown (whose share moves, or what holds it back),
/// then written as reviewed.
class MergeScreen extends StatefulWidget {
  const MergeScreen({super.key, required this.book, required this.billId});
  final BillBook book;
  final String billId;

  @override
  State<MergeScreen> createState() => _MergeScreenState();
}

class _MergeScreenState extends State<MergeScreen> {
  String? _from;
  String? _into;
  RemovalPlan? _plan;
  String? _refusal;

  Future<void> _review() async {
    final from = _from, into = _into;
    if (!mounted) return;
    setState(() {
      _plan = null;
      _refusal = null;
    });
    if (from == null || into == null) return;
    try {
      final plan = await widget.book.mergePlan(widget.billId, from: from, into: into);
      if (mounted) setState(() => _plan = plan);
    } on Exception catch (e) {
      if (mounted) setState(() => _refusal = failureWords(e));
    }
  }

  /// True while a merge is written: a second tap meanwhile writes nothing.
  bool _merging = false;

  Future<void> _merge() async {
    final plan = _plan;
    if (plan == null || _merging) return;
    setState(() => _merging = true);
    try {
      await widget.book.merge(widget.billId, from: _from!, into: _into!, reviewed: plan);
      if (mounted) Navigator.of(context).pop();
    } on Exception catch (e) {
      // The plan is read again, then the refusal is shown over it: the
      // review clears the words, so they are set after it.
      await _review();
      if (mounted) setState(() => _refusal = failureWords(e));
    } finally {
      if (mounted) setState(() => _merging = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.book.view(widget.billId);
    if (v == null) return const Scaffold(body: Center(child: Text('No such bill.')));
    final (:added, :joined) = mergeCandidates(v);
    final plan = _plan;
    return Scaffold(
      appBar: AppBar(title: const Text('Same person')),
      bottomNavigationBar: BottomActions(
        children: [
          FilledButton(
            key: const Key('mergeConfirm'),
            onPressed: plan != null && plan.complete && !_merging ? _merge : null,
            child: const Text('Merge'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        children: [
          const Note('A name you added is somebody who has since joined. Their '
              'expenses move to the person who joined, and the name leaves the bill.'),
          DropdownButton<String>(
            key: const Key('mergeFrom'),
            hint: const Text('The name you added'),
            value: _from,
            isExpanded: true,
            items: [
              for (final id in added) DropdownMenuItem(value: id, child: Text(v.nameOf(id))),
            ],
            onChanged: (id) {
              setState(() => _from = id);
              _review();
            },
          ),
          DropdownButton<String>(
            key: const Key('mergeInto'),
            hint: const Text('Who joined'),
            value: _into,
            isExpanded: true,
            items: [
              for (final id in joined)
                DropdownMenuItem(value: id, child: Text(id == v.me ? '${v.nameOf(id)} (you)' : v.nameOf(id))),
            ],
            onChanged: (id) {
              setState(() => _into = id);
              _review();
            },
          ),
          if (plan != null) ...[
            for (final MapEntry(key: id, value: minor) in plan.shareChanges.entries)
              Note(
                BillBook.shareChangeWords(v.nameOf(id), minor, v.currency),
                textKey: Key('mergeChange-$id'),
              ),
            for (final (i, b) in plan.blockers.indexed)
              Note(BillBook.mergeBlockWords(b), textKey: Key('mergeBlock$i')),
            if (!plan.mayWithdrawJoins)
              const Note('Only the person who created the bill can merge names.'),
          ],
          if (_refusal != null)
            NoticeCard(textKey: const Key('mergeRefusal'), message: _refusal!, error: true),
        ],
      ),
    );
  }
}

/// The answer a joiner shows whoever shared the bill by a whole-bill scan,
/// so their device sees the join (SPEC §11.2 `splitzd1:`).
class AnswerScreen extends StatelessWidget {
  const AnswerScreen({super.key, required this.answer});
  final String answer;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Your answer')),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          children: [
            const Note('Show this to whoever shared the bill, or send them the '
                'code, so their phone shows you on it.'),
            Center(
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(24)),
                child: QrImageView(key: const Key('answerQr'), data: answer, size: 260, backgroundColor: Colors.white),
              ),
            ),
            RowCard(
              child: SelectableText(
                answer,
                key: const Key('answerText'),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ),
            Center(
              child: TextButton(
                key: const Key('copyAnswer'),
                onPressed: () => copySensitive(answer),
                child: const Text('Copy code'),
              ),
            ),
          ],
        ),
      );
}

/// A share code drawn as a QR image. [code] is what it draws; [whole] says
/// whether it carries the whole bill or only the invite.
class ShareCode extends StatelessWidget {
  const ShareCode({super.key, required this.code, required this.whole});
  final String code;
  final bool whole;

  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
      ),
      child: QrImageView(
        key: const Key('shareQr'),
        data: code,
        size: 240,
        backgroundColor: Colors.white,
      ),
    ),
  );
}
