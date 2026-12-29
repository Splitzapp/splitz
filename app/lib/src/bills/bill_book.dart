/// The bills on this device: create them, record expenses, read balances,
/// and settle what this device owes: through the paired wallet, from any
/// wallet, by a swap into USDC (§15.7), or in cash.
///
/// Every figure comes from splitz_core / splitz_host: the fold, the balances,
/// the settlement plan and this payer's obligation. This file moves entries
/// between the store and those functions; it computes no amount.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import '../connect/controller.dart';
import '../connect/payee.dart';
import '../ffi/zeconnect_ffi.dart';
import '../settle_form.dart' show zecText;
import 'direct_pays.dart';
import 'prices.dart';
import 'wallet_quote.dart';
import 'sealed_storage.dart';
import 'usdc_assets.dart';

/// The participant this app speaks as, for [SplitsKeys.ensureIdentitySeed].
const _account = WalletAccount(id: 'splitz-app');

/// The currency [typed] names for a new bill: three ASCII letters, upper
/// cased, that the splitz_host register gives an exponent (§2.1). Null for
/// anything else. Only ASCII letters are folded, so no other script's case
/// mapping can produce a code.
String? billCurrencyFrom(String typed) {
  final t = typed.trim();
  if (!RegExp(r'^[A-Za-z]{3}$').hasMatch(t)) return null;
  final code = t.toUpperCase();
  return currencyExponent(code) == null ? null : code;
}

/// [minor] units of [currency] written in major units as `rateFigure`
/// writes a figure, then the code: `1234` USD is `12.34 USD`.
String fiatText(int minor, String currency) => '${fiatFigure(minor, currency)} $currency';

/// [rate] as a review screen shows it: `1 ZEC = 1391.88 USD`.
String rateText(protocol.ExchangeRate rate) =>
    '1 ZEC = ${rateFigure(rate)} ${rate.currency}';

/// Shown when an address typed for a payee is refused: not on this network,
/// or of no [PayeeKind].
const notPayableHereWords =
    'That address cannot be paid on this network. Use a Unified Address with '
    'an Orchard receiver, or a transparent address. Sapling and TEX addresses '
    'cannot be paid.';

/// The screen's words for each §8.5 reason a recipient cannot be paid.
/// `bad_address` is about the address itself; when the paired wallet or the
/// network is why, the words are [walletWithoutNu63Words],
/// [walletNetworkWords] or [otherNetworkWords].
const unpayableWords = {
  'no_address': 'no address on this bill yet',
  'bad_address':
      'an address that cannot be paid; ask them for a Unified Address with an Orchard receiver',
  'payout_not_zec': 'asks to be paid other than in ZEC',
  'unpriceable': 'too large to price in one request',
};

/// Why nobody with an Orchard receiver can be paid by a paired wallet that
/// did not declare `nu63` (CONNECT §6.2 rule 7).
const walletWithoutNu63Words =
    'your wallet has not said it pays Orchard addresses; update it or '
    'connect a wallet that does';

/// Why a payable address is not paid by a wallet on another network (CONNECT
/// §6.2 rule 2).
const walletNetworkWords =
    'your wallet is on a different Zcash network than their address; connect '
    'a wallet on that network';

/// [walletNetworkWords] while no wallet is paired.
const otherNetworkWords =
    'their address is on a different Zcash network than this app uses; '
    'connect a wallet on that network';

/// The screen's words that a payout was replaced (§10.3): its address, or the
/// asset or chain it is paid in.
const replacedWords = 'payment details were changed';

/// The settle screen's words for a payment carrying more than the debts the
/// bill records explain (SPEC §6.3); `checkPayerReview`'s `unexplainedWords`.
const unexplainedWords = 'more than any debt the bill records explains';

/// The screen's words for a figure a payment record does not carry.
const notStatedWords = 'not stated';

/// Shown when the wallet named a transaction for a request and later says it
/// was declined, not built or never received (CONNECT §6.4).
const contradictedWords =
    'The wallet built a transaction for this and now says it did not. It may '
    'still go through: check your wallet before you pay again.';

/// What the wallet answered for a linked request, when its answer leaves the
/// send note in place or arrived before the note could be cleared
/// (CONNECT §6.3, §6.4). `declined` and `notBuilt` say no transaction
/// exists; `unknown` that the wallet never received the request in the
/// session it was sent over (§6.4 state 6); `expired` that the transaction
/// expired unmined and can no longer land (§6.4 state 5, §6.5 state 2, or
/// absent from a history the wallet read); `builtUnsent` that one was built
/// and may still land.
enum WalletAnswer {
  declined,
  notBuilt,
  unknown,
  expired,
  builtUnsent;

  /// The wallet's answer says nothing from this send can land, so the note
  /// may go (SPEC §14.3).
  bool get noteMayGo => this != builtUnsent;
}

/// What [a] says became of a request from which nothing can land.
String unpaidWords(WalletAnswer a) => switch (a) {
  WalletAnswer.declined => 'Declined in the wallet.',
  WalletAnswer.notBuilt => 'The wallet did not build it. Nothing was sent.',
  WalletAnswer.unknown => 'The wallet never received it and will not pay it.',
  WalletAnswer.expired =>
    'The wallet\'s transaction expired unsent. Nothing was paid.',
  WalletAnswer.builtUnsent => throw ArgumentError.value(a, 'a', 'may still land'),
};

/// A payment's label for the wallet's approval screen (CONNECT §6.2 rule 8,
/// SPEC §8.5): [name] as [displayText] shows it, which removes exactly the
/// characters rule 8 bars, then cut to at most [maxLabelBytes] bytes of
/// UTF-8 at a character boundary. Null when nothing that draws is left.
String? paymentLabel(String name) {
  final shown = displayText(_cutUtf8(displayText(name), maxLabelBytes));
  return shown.isEmpty ? null : shown;
}

/// The label of a payment to participant [id] (SPEC §9.1, §8.5): their name
/// as [BillNaming.displayNameOf] shows it, as [paymentLabel] cuts it. A name
/// longer than [maxLabelBytes] is cut to leave room for ` (…` and the last
/// eight characters of [id], so two payees whose shown names differ only past
/// the cut still have different labels.
String? payeeLabel(protocol.Bill bill, String id, {String? creatorId}) {
  final shown = displayText(bill.displayNameOf(id, creatorId: creatorId));
  if (utf8.encode(shown).length <= maxLabelBytes) return paymentLabel(shown);
  final tail = ' (${BillNaming.shortId(id, length: 8)})';
  return paymentLabel('${_cutUtf8(shown, maxLabelBytes - utf8.encode(tail).length)}$tail');
}

/// [text] cut to at most [bytes] bytes of UTF-8, at a character boundary.
String _cutUtf8(String text, int bytes) {
  final out = StringBuffer();
  var used = 0;
  for (final c in text.runes) {
    final width = c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4;
    if (used + width > bytes) break;
    used += width;
    out.writeCharCode(c);
  }
  return out.toString();
}

/// CONNECT §6.2 rule 8: a label is 1 to 96 bytes of UTF-8.
const maxLabelBytes = 96;

/// A payment record's `method` for a debt settled by a swap (§9.2).
const swapMethod = 'swap';

/// How somebody paid this device outside the app, as SPEC §9.2 names a
/// payment's `method`. A swap to this device is recorded by its payer.
enum PaidHow {
  shieldedZec,
  cash;

  /// The payment's `method` member.
  String get method => name;
}

/// Why a held swap cannot be cleared or asked about before [c] has read the
/// saved pairing ([ConnectController.pairingKnown]).
String pairingUnreadWords(ConnectController? c) => c == null || !c.opened
    ? 'Splitz has not read its saved wallet connection yet, so it cannot say '
          'whether your wallet can still answer for this swap.'
    : 'Splitz could not open its saved wallet connection, so your wallet may '
          'still send this swap. Close Splitz and open it again. If that does '
          'not help, connect your wallet again: this swap can then be cleared '
          'here.';

/// Ties a payment request to the send note it carries (§14.3): the
/// zeconnect request id, and the note's [PendingSend.at] and
/// [PendingSend.uri]; the pairing the request went out over
/// ([ConnectController.sessionId]); the request code the wallet shows for
/// it (CONNECT §6.2.1); and the wallet's answer once one arrived, with the
/// transaction it named when it built one and did not send it.
class SendLink {
  const SendLink(
    this.requestId,
    this.at,
    this.uri, {
    this.answer,
    this.session,
    this.txid,
    this.code,
    this.note,
  });
  final String requestId;
  final String at;
  final String uri;
  final WalletAnswer? answer;

  /// The pairing the request was sent over. Null for a link written before
  /// pairings were named: no wallet is ever asked about it (CONNECT §6.4).
  final String? session;

  /// The built transaction's id, 64 lower-case hex digits in explorer byte
  /// order, when the wallet answered built-not-sent with one.
  final String? txid;

  /// The request code (CONNECT §6.2.1): four characters of
  /// `0123456789ABCDEFGHJKMNPQRSTVWXYZ`. Null when the session could not
  /// compute one, or for a link written before codes were kept.
  final String? code;

  /// A copy of the send note this request carries, kept so a note that
  /// will not read can still be recorded or cleared on the wallet's answer.
  /// Null for a link written before copies were kept; its [at] and [uri]
  /// are this link's.
  final PendingSend? note;

  /// The note this request carries, given the note [held] for its bill:
  /// [held] when it reads and names this request; this link's copy when
  /// [held] will not read; null otherwise.
  PendingSend? carries(PendingSend? held) {
    if (held == null) return null;
    if (held.damaged) return note?.billId == held.billId ? note : null;
    return held.at == at && held.uri == uri ? held : null;
  }

  bool names(PendingSend held) => carries(held) != null;

  /// Whether the request went out over the pairing named [sessionId].
  bool sentOver(String? sessionId) =>
      session != null && sessionId != null && session == sessionId;

  SendLink answered(WalletAnswer a, {String? txid}) => SendLink(
    requestId,
    at,
    uri,
    answer: a,
    session: session,
    txid: txid ?? this.txid,
    code: code,
    note: note,
  );

  String encode() => jsonEncode({
    'requestId': requestId,
    'at': at,
    'uri': uri,
    if (answer != null) 'answer': answer!.name,
    if (session != null) 'session': session,
    if (txid != null) 'txid': txid,
    if (code != null) 'code': code,
    if (note != null) 'note': note!.toJson(),
  });

  static SendLink? decode(String raw) {
    try {
      final m = jsonDecode(raw);
      if (m is! Map ||
          m['requestId'] is! String ||
          m['at'] is! String ||
          m['uri'] is! String) {
        return null;
      }
      final a = m['answer'];
      final answer = WalletAnswer.values
          .where((w) => w.name == a)
          .firstOrNull;
      if (a != null && answer == null) return null;
      final session = m['session'];
      final txid = m['txid'];
      if (session != null && session is! String) return null;
      if (txid != null && (txid is! String || !_txidShape.hasMatch(txid))) {
        return null;
      }
      final code = m['code'];
      if (code != null && (code is! String || !_codeShape.hasMatch(code))) {
        return null;
      }
      final at = m['at'] as String;
      final uri = m['uri'] as String;
      // A copy that does not read, or names another request, is not kept;
      // the link still ties the request to a readable note.
      final read = PendingSend.fromJson(m['note']);
      final copy = read != null && !read.damaged && read.at == at &&
              read.uri == uri
          ? read
          : null;
      return SendLink(
        m['requestId'] as String,
        at,
        uri,
        answer: answer,
        session: session as String?,
        txid: txid as String?,
        code: code as String?,
        note: copy,
      );
    } on FormatException {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is SendLink &&
      other.requestId == requestId &&
      other.at == at &&
      other.uri == uri;

  @override
  int get hashCode => Object.hash(requestId, at, uri);
}

final _txidShape = RegExp(r'^[0-9a-f]{64}$');

/// A request code (CONNECT §6.2.1): four Crockford base32 symbols.
final _codeShape = RegExp(r'^[0-9A-HJKMNP-TV-Z]{4}$');

/// A settle-up paid in several requests, kept while one of them is with the
/// wallet (CONNECT §6.2 rule 10). Requests go one at a time: the next is
/// sealed only once the wallet answers that this one was broadcast, so the
/// bill never holds more than one send note (SPEC §14.3) and every request
/// before it is a record the obligation already withholds (SPEC §14.4).
class SplitRun {
  const SplitRun({
    required this.session,
    required this.part,
    required this.parts,
    required this.at,
    this.rest,
  });

  /// The pairing the run was started over: no later request of it goes
  /// over another.
  final String session;

  /// Which request is out now, from 1, of [parts].
  final int part;
  final int parts;

  /// The [PendingSend.at] of the note for the request out now.
  final String at;

  /// The obligation's URI once this request is recorded, as the person
  /// reviewed it: the payments of every later request. Null for the last.
  /// The next request is sent only while the bill still asks exactly this.
  final String? rest;

  String encode() => jsonEncode({
    'session': session,
    'part': part,
    'parts': parts,
    'at': at,
    if (rest != null) 'rest': rest,
  });

  static SplitRun? decode(String raw) {
    try {
      final m = jsonDecode(raw);
      if (m is! Map ||
          m['session'] is! String ||
          m['part'] is! int ||
          m['parts'] is! int ||
          m['at'] is! String ||
          (m['rest'] != null && m['rest'] is! String)) {
        return null;
      }
      final part = m['part'] as int;
      final parts = m['parts'] as int;
      if (part < 1 || part > parts || (part < parts) != (m['rest'] != null)) {
        return null;
      }
      return SplitRun(
        session: m['session'] as String,
        part: part,
        parts: parts,
        at: m['at'] as String,
        rest: m['rest'] as String?,
      );
    } on FormatException {
      return null;
    }
  }
}

/// [count] payments grouped into requests of at most [max] payments each,
/// in order: the payment indices of each request. One request when [max]
/// is null (no declared limit) or not below [count].
List<List<int>> requestGroups(int count, int? max) {
  final step = max == null || max < 1 || max >= count ? count : max;
  return [
    for (var i = 0; i < count; i += step)
      [for (var j = i; j < count && j < i + step; j++) j],
  ];
}

/// [hex], an even number of hex digits, as bytes.
Uint8List bytesOfHex(String hex) => Uint8List.fromList([
  for (var i = 0; i + 1 < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

/// Where a transaction stands, as splitz_host's [TransactionState] names it,
/// from the wallet's [TxState] (CONNECT §6.5): absent from a history the
/// wallet read is null, as `namedSendRefusal` and
/// `ownPaymentWithdrawalRefusal` take it; unread stays unread, never absent.
TransactionState? transactionStateOf(TxState s) => switch (s) {
  TxState.mined => TransactionState.mined,
  TxState.waiting => TransactionState.waiting,
  TxState.expired => TransactionState.expired,
  TxState.absent => null,
  TxState.unread => TransactionState.unread,
};

/// A wallet's answer about one transaction, with the pairing it came over
/// and when it arrived.
class TxSeen {
  const TxSeen(this.status, this.session, this.at);
  final TxStatus status;
  final String session;
  final DateTime at;
}

/// One line of the balances, in the bill's minor units: [minor] is a
/// magnitude, [owes] its direction.
class BalanceLine {
  const BalanceLine(this.id, this.name, this.minor, {required this.owes});
  final String id;
  final String name;
  final int minor;
  final bool owes;
}

/// This device's standing in one currency across every bill in it: what it
/// is owed and what it owes, in minor units, and how many of those bills
/// still have somebody owing. Owed and owing are kept apart: one bill's
/// debt is not paid by another bill's credit.
class Standing {
  const Standing(this.currency, this.owedToMe, this.iOwe, this.unsettled);
  final String currency;
  final int owedToMe;
  final int iOwe;
  final int unsettled;
}

/// [bills] summed per currency, ordered by currency code so the same bills
/// always read the same way (the bill list's order follows bill ids). A sum
/// past `maxAmount` reads as `maxAmount`: the balances come from other
/// people's records, and one bill's figures never hide the other bills.
List<Standing> standings(List<BillView> bills) {
  final order = <String>[];
  final owed = <String, List<int>>{};
  final owe = <String, List<int>>{};
  final open = <String, int>{};
  for (final v in bills) {
    final c = v.currency;
    if (!owed.containsKey(c)) {
      order.add(c);
      owed[c] = [];
      owe[c] = [];
      open[c] = 0;
    }
    if (!v.allEven) open[c] = open[c]! + 1;
    final mine = v.mine;
    if (mine == null || mine.minor == 0) continue;
    (mine.owes ? owe : owed)[c]!.add(mine.minor);
  }
  order.sort();
  return [
    for (final c in order)
      Standing(
        c,
        owed[c]!.fold(0, _bounded),
        owe[c]!.fold(0, _bounded),
        open[c]!,
      ),
  ];
}

/// [a] + [b] of two amounts that are not negative, at most `maxAmount`.
int _bounded(int a, int b) =>
    a > protocol.maxAmount - b ? protocol.maxAmount : a + b;

/// One debt: [from] pays [to] [minor] units of the bill's currency (names,
/// not ids).
class DebtLine {
  const DebtLine(this.from, this.to, this.minor);
  final String from;
  final String to;
  final int minor;
}

/// [names] as a sentence lists them: `A, B and C`.
String _listed(List<String> names) => names.length < 2
    ? names.join()
    : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';

/// A payee paid more than the debts the bill records explain: their name,
/// that part in the bill's minor units, and who wrote the refunds behind it
/// (empty when no refund accounts for it).
class UnexplainedLine {
  const UnexplainedLine(this.to, this.minor, this.refundsBy);
  final String to;
  final int minor;
  final List<String> refundsBy;
}

/// One output of the request a settle-up sends: who, what it settles in the
/// bill's currency, the ZEC it carries, and where it goes.
class PayLine {
  const PayLine(this.to, this.minor, this.zat, this.address, {this.id = ''});

  /// The recipient's participant id.
  final String id;

  /// The recipient's name.
  final String to;
  final int minor;
  final int zat;
  final String address;
}

/// A debt this device owes to somebody whose first payout is not ZEC: who,
/// what it settles in the bill's currency, and the payout they asked for.
class OtherLaneLine {
  const OtherLaneLine(
    this.id,
    this.to,
    this.minor,
    this.payout,
    this.rate,
    this.zat,
  );
  final String id;
  final String to;
  final int minor;
  final protocol.Payout payout;

  /// The bill's rate, and [minor] in zatoshi at it: what a swap sends. Null
  /// when the debt is past what one amount can price.
  final protocol.ExchangeRate rate;
  final int? zat;

  /// Whether [other] asks for the same payment: the debt, the payout, the
  /// rate and the ZEC.
  bool sameAs(OtherLaneLine other) =>
      id == other.id &&
      minor == other.minor &&
      payout.type == other.payout.type &&
      payout.asset == other.payout.asset &&
      payout.chain == other.payout.chain &&
      payout.address == other.payout.address &&
      rate.currency == other.rate.currency &&
      rate.minorUnitsPerZec == other.rate.minorUnitsPerZec &&
      zat == other.zat;
}

/// The line [u] is on [bill], owed to the person shown as [to].
OtherLaneLine otherLaneLine(protocol.Unpayable u, protocol.Bill bill, String to) {
  final rate = bill.rate!;
  int? zat;
  try {
    zat = protocol.fiatToZatoshi(u.minorUnits, rate, amountCurrency: bill.currency);
  } on protocol.SplitError {
    zat = null;
  }
  final payout = bill.participant(u.id)!.payouts.first;
  return OtherLaneLine(u.id, to, u.minorUnits, payout, rate, zat);
}

/// A debt owed in another asset, sent to the paired wallet as a swap
/// payment request (SWAP §2): the wallet quotes, pays the deposit and
/// holds the refund. Stored before the request is sealed, so a deposit the
/// wallet sends is never left without a record of what it settles; the
/// bill holds every other send to it until the wallet's answer resolves it.
class SwapSend {
  const SwapSend({
    required this.billId,
    required this.to,
    required this.minor,
    required this.zatoshi,
    required this.rate,
    required this.asset,
    required this.chain,
    required this.recipient,
    required this.at,
    this.requestId,
    this.session,
    this.code,
    this.answer,
    this.txid,
    this.provider,
    this.depositAddress,
    this.depositMemo,
    this.reference,
    this.owed = '',
    this.quoted = '',
    this.refused,
  });

  final String billId;
  final String to;

  /// The debt settled, in the bill's minor units.
  final int minor;

  /// Exactly what the wallet was asked to send to the deposit.
  final int zatoshi;
  final protocol.ExchangeRate rate;
  final String asset;
  final String chain;
  final String recipient;

  /// When it was started, as §9.3 renders an instant.
  final String at;

  /// 32 lower-case hex digits; null while not yet sealed, which a restart
  /// reads as interrupted.
  final String? requestId;

  /// The pairing it went out over.
  final String? session;

  /// The request code (CONNECT §6.2.1) the wallet shows for it.
  final String? code;

  /// The wallet's last answer: only built-not-sent is kept.
  final WalletAnswer? answer;
  final String? txid;
  final String? provider;
  final String? depositAddress;
  final String? depositMemo;
  final String? reference;

  /// What the debt comes to in [asset], and what the wallet's quote delivers
  /// of it (SWAP §2): decimals in whole units, empty when not known.
  final String owed;
  final String quoted;
  WalletQuote get quote => WalletQuote(owed, quoted);

  /// Why the bill does not take this send's payment record, once the wallet
  /// said it sent the deposit; null otherwise. The send is then kept with
  /// what the record needs, and tried again after each sync
  /// ([BillBook._recordRefused]).
  final String? refused;

  /// What a [refused] send means for the person.
  String get refusedWords =>
      'Your wallet sent this swap, but the bill does not take its record: '
      '$refused Splitz keeps it here and adds it once the bill does. '
      'Don\'t pay this again.';

  /// The id a swap payment record is written under: the provider's
  /// reference, or the deposit address when that is its id (SWAP §2).
  String? get paymentReference {
    final r = reference;
    if (r != null && r.isNotEmpty) return r;
    final d = depositAddress;
    return d == null || d.isEmpty ? null : d;
  }

  /// The provider and deposit address of a wallet that ended the pairing in
  /// doubt about a swap and cannot name its deposit (SWAP §2).
  static const unnamed = 'unknown';

  /// Whether the wallet answered so: a deposit may have been sent, and
  /// nothing can say which.
  bool get depositUnnamed => provider == unnamed && depositAddress == unnamed;

  /// What a built-not-sent answer means for the person.
  String get builtWords => depositUnnamed
      ? 'Your wallet cannot say whether it sent this swap. It may have. '
            'Check your wallet before paying this again.'
      : 'The wallet says it built this swap\'s deposit and has not sent it.';

  SwapSend _with({
    String? requestId,
    String? session,
    String? code,
    WalletAnswer? answer,
    String? txid,
    String? provider,
    String? depositAddress,
    String? depositMemo,
    String? reference,
    String? quoted,
    String? refused,
  }) => SwapSend(
    billId: billId, to: to, minor: minor, zatoshi: zatoshi, rate: rate,
    asset: asset, chain: chain, recipient: recipient, at: at, owed: owed,
    requestId: requestId ?? this.requestId,
    session: session ?? this.session,
    code: code ?? this.code,
    answer: answer ?? this.answer,
    txid: txid ?? this.txid,
    provider: provider ?? this.provider,
    depositAddress: depositAddress ?? this.depositAddress,
    depositMemo: depositMemo ?? this.depositMemo,
    reference: reference ?? this.reference,
    quoted: quoted ?? this.quoted,
    refused: refused ?? this.refused,
  );

  /// This send, broadcast by the wallet, whose record the bill refuses for
  /// [why].
  SwapSend refusedFor(String why) => _with(refused: why);

  SwapSend sealed(String requestId, String? session, String? code) =>
      _with(requestId: requestId, session: session, code: code);

  /// This send with what a SwapPaymentResult says of its deposit.
  SwapSend answered(SwapPaymentResult r) => _with(
    answer: WalletAnswer.builtUnsent,
    txid: r.txid.any((b) => b != 0) ? hexOf(r.txid) : null,
  ).detailed(SwapDetails(
    provider: r.provider,
    depositAddress: r.depositAddress,
    depositMemo: r.depositMemo,
    reference: r.reference,
    quoted: r.quoted,
  ));

  /// This send with [txid], the transaction a status answer named for it,
  /// and [answer] when it says one was built and not sent.
  SwapSend named(String? txid, {WalletAnswer? answer}) => _with(txid: txid, answer: answer);

  /// This send with the swap [d] names. The first received are kept: a
  /// wallet never answers with others (SWAP §2).
  SwapSend detailed(SwapDetails? d) => d == null || (depositAddress ?? '').isNotEmpty
      ? this
      : _with(
          provider: d.provider,
          depositAddress: d.depositAddress,
          depositMemo: d.depositMemo,
          reference: d.reference,
          quoted: d.quoted,
        );

  String encode() => jsonEncode({
    'billId': billId,
    'to': to,
    'minor': minor,
    'zatoshi': zatoshi,
    'rate': protocol.rateToJson(rate),
    'asset': asset,
    'chain': chain,
    'recipient': recipient,
    'at': at,
    if (requestId != null) 'requestId': requestId,
    if (session != null) 'session': session,
    if (code != null) 'code': code,
    if (answer != null) 'answer': answer!.name,
    if (txid != null) 'txid': txid,
    if (provider != null) 'provider': provider,
    if (depositAddress != null) 'depositAddress': depositAddress,
    if (depositMemo != null) 'depositMemo': depositMemo,
    if (reference != null) 'reference': reference,
    if (owed.isNotEmpty) 'owed': owed,
    if (quoted.isNotEmpty) 'quoted': quoted,
    if (refused != null) 'refused': refused,
  });

  /// Null for anything this version did not write.
  static SwapSend? decode(String raw) {
    try {
      final m = jsonDecode(raw);
      if (m is! Map<String, dynamic>) return null;
      String? opt(String k) {
        final v = m[k];
        if (v != null && v is! String) throw const FormatException();
        return v as String?;
      }
      final a = opt('answer');
      final answer = a == null ? null : WalletAnswer.values.where((w) => w.name == a).firstOrNull;
      if (a != null && answer == null) return null;
      final minor = m['minor'], zat = m['zatoshi'];
      if (minor is! int || zat is! int || minor <= 0 || zat <= 0) return null;
      return SwapSend(
        billId: m['billId'] as String,
        to: m['to'] as String,
        minor: minor,
        zatoshi: zat,
        rate: protocol.decodeRate(m['rate']),
        asset: m['asset'] as String,
        chain: m['chain'] as String,
        recipient: m['recipient'] as String,
        at: m['at'] as String,
        requestId: opt('requestId'),
        session: opt('session'),
        code: opt('code'),
        answer: answer,
        txid: opt('txid'),
        provider: opt('provider'),
        depositAddress: opt('depositAddress'),
        depositMemo: opt('depositMemo'),
        reference: opt('reference'),
        owed: opt('owed') ?? '',
        quoted: opt('quoted') ?? '',
        refused: opt('refused'),
      );
    } on Object {
      return null;
    }
  }
}

/// A payment this device may confirm and has not, with what §14.2 puts in
/// front of a payee and what §14.7 warns about.
class PayeeLine {
  const PayeeLine(this.payment, this.confirmer, this.digest, this.concerns);
  final protocol.PaymentRecord payment;

  /// Who the confirmation speaks for: the payee — this device's participant,
  /// or somebody added by hand when this device created the bill. It is
  /// always written as this device's participant, signed (`confirmerFor`,
  /// SPEC §10.5, §14.11).
  final String confirmer;

  /// The record's digest as the fold reported it when shown (§10.5): a
  /// confirmation is written only while the record still has it.
  final String? digest;
  final List<PaymentConcern> concerns;
}

/// Where a bill's settle-up stands.
enum SendStatus {
  /// No send from this bill is unresolved.
  none,

  /// A request is with the wallet, or queued for it.
  waiting,

  /// A send was started and nothing here can say which way it went: the app
  /// stopped before the request was tied to it, the wallet was disconnected,
  /// or its answer was lost. Only a transaction id the person reads from the
  /// wallet resolves it here.
  interrupted,

  /// The wallet answered "built, not sent" (CONNECT §6.3 status 3): a
  /// transaction exists and may still land, so the note stays (§14.3).
  builtUnsent,
}

/// A bill as this device folds it now, with every answer a screen shows.
class BillView {
  BillView({
    required this.id,
    required this.folded,
    required this.me,
    required this.balances,
    required this.plan,
    required this.owed,
    required this.pending,
    required this.live,
    required this.toConfirm,
    this.whyBadAddress = const {},
    this.perRequest,
    this.run,
    this.requestCode,
  });

  final String id;
  final splitz.FoldedBill folded;
  final String me;
  final List<BalanceLine> balances;

  /// Who pays whom, the protocol's settlement plan.
  final List<DebtLine> plan;

  /// What this device owes, or null when the bill carries no rate.
  final splitz.PayerObligation? owed;

  /// The unresolved send from this bill, or null.
  final PendingSend? pending;

  /// The live price of one ZEC in the bill's currency at the last price
  /// refresh, or null when none was read.
  final int? live;

  /// Payments awaiting a confirmation this device may write
  /// (`awaitingConfirmationFor`): those to its own participant, and, on a
  /// bill it created, those to somebody added by hand (SPEC §14.11).
  final List<PayeeLine> toConfirm;

  /// Why each recipient reported `bad_address` cannot be paid, in words, by
  /// participant id: their address, or the paired wallet.
  final Map<String, String> whyBadAddress;

  /// The most payments one request to the paired wallet carries
  /// ([paymentsPerRequest]), or null for no limit.
  final int? perRequest;

  /// The settle-up paid in several requests that [pending] belongs to, or
  /// null.
  final SplitRun? run;

  /// The request code (CONNECT §6.2.1) of the request [pending] went out
  /// as, or null when none is known.
  final String? requestCode;

  /// Who each request of a settle-up pays, by name, in the order they are
  /// sent: one entry unless [toPay] has more payments than [perRequest].
  List<List<String>> get requests {
    final lines = toPay;
    return [
      for (final g in requestGroups(lines.length, perRequest))
        [for (final i in g) lines[i].to],
    ];
  }

  /// Who the request out now pays, by name, from its note.
  List<String> get pendingTo => [
    for (final id in pending?.carried.keys ?? const <String>[]) nameOf(id),
  ];

  protocol.Bill get bill => folded.bill;

  /// Whether this device's participant is on the bill and has declared no
  /// way to be paid (§9.1, `laneFor`).
  bool get noWayToBePaid {
    final mine = bill.participant(me);
    return mine != null && splitz.laneFor(mine) == splitz.SettleLane.none;
  }

  String get currency => bill.currency;
  protocol.ExchangeRate? get rate => bill.rate;
  bool get closed => folded.closed;
  bool get iCreated => folded.creatorId == me;

  /// What the bill's expenses add up to, in minor units of [currency];
  /// refused with `amount_overflow` rather than wrapped (splitz_core
  /// `checkedSum`).
  int get total => protocol.checkedSum([for (final e in bill.expenses) e.amount]);

  /// This device's line of [balances].
  BalanceLine? get mine => balances.where((b) => b.id == me).firstOrNull;

  /// Nobody owes anybody.
  bool get allEven => balances.every((b) => b.minor == 0);

  /// The creator's own rate is missing (§10.1 `creatorRateMissing`): this
  /// device opened the bill and has set it no rate.
  bool get rateMissing => creatorRateMissing(folded, me);

  /// [id]'s name, qualified when another participant's reads alike
  /// (splitz_host `displayNameOf`, SPEC §9.1).
  String nameOf(String id) => bill.displayNameOf(id, creatorId: folded.creatorId);

  /// What a settle-up would pay each person: one line per output.
  List<PayLine> get toPay => [
    for (final (i, p) in (owed?.request.payments ?? const []).indexed)
      PayLine(
        nameOf(owed!.request.recipients[i]),
        p.fiat!.minorUnits,
        p.zatoshi,
        p.address,
        id: owed!.request.recipients[i],
      ),
  ];

  /// What a payer is warned about the rate before settling (§14.2): how far
  /// it sits from the live price, or that there is none to compare with.
  /// Who set the rate is not said: the rate is on the screen, and the live
  /// comparison is the check that has a figure. Empty when the bill has no
  /// rate.
  List<String> get rateWarnings {
    final r = rate;
    if (r == null) return const [];
    final out = <String>[];
    final l = live;
    if (l == null) {
      out.add('No live price to compare the rate with.');
    } else if (rateFarFromLive(r.minorUnitsPerZec, l)) {
      final off = ratePercentOff(r.minorUnitsPerZec, l)!;
      out.add(
        'The rate is ${off.abs()}% ${off > 0 ? 'above' : 'below'} the live '
        'price, ${rateText(protocol.ExchangeRate(currency: currency, minorUnitsPerZec: l, at: ''))}.',
      );
    }
    return out;
  }

  /// What this device's payment to [payee] covers when it is rerouted (SPEC
  /// §6.3), in words: every debt it settles, to whom and how much. Null for a
  /// payment that covers only what is owed to the payee.
  String? reroutedWords(String payee) {
    final s = (owed?.settlements ?? const <protocol.Settlement>[])
        .where((s) => s.to == payee && s.isRerouted)
        .firstOrNull;
    if (s == null) return null;
    final covers = [
      for (final c in s.covers) '${nameOf(c.to)} (${fiatText(c.amount, currency)})',
    ];
    final others = {for (final c in s.covers) if (c.to != payee) nameOf(c.to)};
    return 'This covers what you owe ${_listed(covers)}. The bill combines '
        'payments, so you pay ${nameOf(payee)} instead. If you did not expect '
        'that, ask ${_listed([...others])} first.';
  }

  /// Each payee this device pays more than the debts the bill records
  /// explain (SPEC §6.3): who, that part, and who wrote the refunds that
  /// account for it — empty when none do (splitz_host `refundsBehind`).
  List<UnexplainedLine> get unexplained => [
    for (final s in owed?.settlements ?? const <protocol.Settlement>[])
      if (s.unexplained > 0)
        UnexplainedLine(
          nameOf(s.to),
          s.unexplained,
          [for (final a in refundsBehind(s, folded)?.authors ?? const <String>[]) a.isEmpty ? 'someone unknown' : nameOf(a)],
        ),
  ];

  /// Everyone a payout of whom the fold recorded as replaced (§10.3), once
  /// each, by name.
  List<String> get replaced => [
    for (final id in {for (final r in folded.replacedAddresses) r.id})
      nameOf(id),
  ];

  /// The live price as [rateText] writes it, or null when none was read.
  String? get liveRateText => live == null
      ? null
      : rateText(
          protocol.ExchangeRate(
            currency: currency,
            minorUnitsPerZec: live!,
            at: '',
          ),
        );

  /// Every recipient the request cannot carry, by name, with the reason in
  /// words ([whyBadAddress], else [unpayableWords]; §8.5).
  /// A recipient whose first payout is a swap or cash has a row of its own
  /// ([swapsToPay], [cashToPay]) and is not listed here.
  List<(String, String)> get unpayable => [
    for (final u in owed?.unpayable ?? const <protocol.Unpayable>[])
      if (_otherLane(u) == null)
        (nameOf(u.id), whyBadAddress[u.id] ?? unpayableWords[u.reason] ?? u.reason),
  ];

  /// The lane [u] settles in when it is `payout_not_zec` and the recipient's
  /// first payout is a swap or cash (§9.1, `laneFor`); null otherwise.
  splitz.SettleLane? _otherLane(protocol.Unpayable u) {
    if (u.reason != 'payout_not_zec') return null;
    final who = bill.participant(u.id);
    if (who == null) return null;
    final lane = splitz.laneFor(who);
    return lane == splitz.SettleLane.swap || lane == splitz.SettleLane.cash
        ? lane
        : null;
  }

  List<OtherLaneLine> _lines(splitz.SettleLane lane) => [
    for (final u in owed?.unpayable ?? const <protocol.Unpayable>[])
      if (_otherLane(u) == lane)
        otherLaneLine(u, bill, nameOf(u.id)),
  ];

  /// What this device owes to people paid by a swap into another asset
  /// (§9.1, §15.7), one row each: never part of the request.
  List<OtherLaneLine> get swapsToPay => _lines(splitz.SettleLane.swap);

  /// What this device owes to people who asked for cash (§9.1, §9.2).
  List<OtherLaneLine> get cashToPay => _lines(splitz.SettleLane.cash);

  /// Whether this device owes a debt Settle up pays: a line of [toPay],
  /// [swapsToPay] or [cashToPay].
  bool get hasToPay =>
      toPay.isNotEmpty || swapsToPay.isNotEmpty || cashToPay.isNotEmpty;

  /// Whether this device owes nothing on a bill with a rate: no debt to pay
  /// ([hasToPay]), none it cannot pay ([unpayable]) and none awaiting the
  /// payee's confirmation ([awaiting]).
  bool get owesNothing =>
      rate != null && !hasToPay && unpayable.isEmpty && awaiting.isEmpty;

  /// Whether confirming [line] writes as somebody added by hand, the creator
  /// vouching for them (SPEC §14.11), rather than as this device's payee.
  bool vouching(PayeeLine line) => line.confirmer != me;

  /// Everyone this device may record as having paid it (SPEC §10.7, §10.8):
  /// a participant other than itself who states no key and is bound to none,
  /// and so may be written as unsigned. Ids, in the bill's order.
  List<String> get canRecordFrom => [
    for (final p in bill.participants)
      if (p.id != me &&
          p.identityKey == null &&
          !folded.identities.bound.containsKey(p.id))
        p.id,
  ];

  /// What a payee is warned about [line] before confirming it (§14.7).
  List<String> concernWords(PayeeLine line) => [
    for (final c in line.concerns)
      switch (c) {
        PaymentConcern.rateSetByPayer =>
          '${nameOf(line.payment.from)}, who paid, set the bill\'s rate.',
        // The record's rate is shown here and only here (§14.2): a record
        // at the bill's rate is covered by the screen's "Rate:" line.
        PaymentConcern.pricedAtAnotherRate =>
          'Priced at ${rateText(line.payment.paidAtRate!)}, not the bill\'s rate.',
        PaymentConcern.rateFarFromLive =>
          'The rate it was priced at is $rateWarningPercent% or more from '
              'the live price.',
      },
  ];

  /// Debts already paid from here and not yet confirmed by the payee
  /// (§10.5): out of the request, and still in the balances.
  List<protocol.Awaiting> get awaiting => owed?.awaiting ?? const [];

  /// Payments recorded on this bill, newest last.
  List<protocol.PaymentRecord> get payments => bill.payments;
}

/// A refusal shown to the person.
class BillRefusal implements Exception {
  const BillRefusal(this.words);
  final String words;
  @override
  String toString() => words;
}

String _words(String code) => protocol.describeCode(code) ?? code;

/// What a screen shows when an action fails: a [BillRefusal]'s own words,
/// or, for a failure of this device's storage or keychain, words that say
/// the action did not finish without claiming what was or was not saved.
String failureWords(Exception e) => e is BillRefusal
    ? e.words
    : 'This did not finish on this device. Check the bill, then try again.';

/// The wallet seam [foldVerified] reads: who speaks, the clock, randomness.
/// This app never sends; the paired wallet does, over zeconnect.
class _LocalWallet implements SplitsWallet {
  _LocalWallet(this.account, this.secrets, this._now, this._random);
  @override
  final WalletAccount account;
  @override
  final SecretStore secrets;
  final DateTime Function() _now;
  final Random _random;

  @override
  WalletSender get sender => const _NoSender();
  @override
  DateTime now() => _now();
  @override
  Uint8List randomBytes(int n) =>
      Uint8List.fromList(List<int>.generate(n, (_) => _random.nextInt(256)));
}

class _NoSender implements WalletSender {
  const _NoSender();
  @override
  String? get payToAddress => null;
  @override
  Future<WalletSendOutcome> send(String _) async => const WalletSendOutcome(
    phase: WalletSendPhase.failed,
    error: 'Splitz pays through the paired wallet, not from here.',
  );
}

class BillBook extends ChangeNotifier {
  BillBook({
    required BillStorage storage,
    required SecretStore secrets,
    DateTime Function()? clock,
    Random? random,
    Future<void> Function(Duration)? pause,
    this.prices,
    this.network,
    this.askEvery = const Duration(minutes: 1),
    this.maxAsks = 30,
    this.relay,
  }) : _storage = storage,
       _store = BillStore(storage),
       _sends = PendingSends(storage),
       _secrets = secrets,
       _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure(),
       _pause = pause ?? Future<void>.delayed {
    prices?.addListener(_pricesChanged);
  }

  /// Live prices, or null when this build reads none.
  final LivePrices? prices;

  /// The bill relay (SPEC §15.5), or null when this build names none: a
  /// bill then reaches another device only by scan (§11.2). Only a bill
  /// that holds a key (one shared or joined) is synced.
  final SplitsRelay? relay;

  /// The asset a swap payout is declared in.
  static const swapAsset = 'USDC';

  /// The network an address is checked against while no wallet is paired:
  /// where it is typed ([_enteredPayout]), and in the settle-up the bill
  /// screen shows before a wallet is connected, which reads shielded
  /// receivers on this network only (CONNECT §6.2 rules 1 and 2). A
  /// settle-up is sent only through a paired wallet, under its rules
  /// ([_whyNotPayable]). Null: an address of any network is taken.
  final Network? network;

  void _pricesChanged() {
    if (loaded) unawaited(refresh());
  }

  final BillStorage _storage;
  final BillStore _store;
  final PendingSends _sends;
  final SecretStore _secrets;
  final DateTime Function() _clock;
  DateTime? _last;

  /// A withdrawal waits for a pull: a payee's confirmation on the relay but
  /// not yet here would otherwise let the payment be withdrawn and asked
  /// for again (SPEC §15.5).
  static const _unpulled =
      'Could not read this bill from the relay, so nothing is withdrawn. '
      'Try again.';

  /// The clock, made strictly increasing by the millisecond. §9.3 compares
  /// instants to the millisecond, so two entries written in one millisecond
  /// would be ordered by id alone: a close and an expense could then sort
  /// either way and the bill read as open or closed at random.
  DateTime _now() {
    final t = DateTime.fromMillisecondsSinceEpoch(
      _clock().millisecondsSinceEpoch,
      isUtc: true,
    );
    final last = _last;
    final next = last != null && !t.isAfter(last)
        ? last.add(const Duration(milliseconds: 1))
        : t;
    _last = next;
    return next;
  }

  final Random _random;
  final Future<void> Function(Duration) _pause;
  Completer<void>? _hurry;
  final SplitsSigner _signer = SplitsSigner();

  List<int>? _seed;
  String? _me;
  late _LocalWallet _wallet;

  List<BillView> bills = const [];
  String? error;

  /// True once [load] has read the identity and the bills.
  bool loaded = false;

  /// Whether [load] found bills stored and the key that opens them gone.
  bool keyLost = false;

  /// Erases the bills no key on this device opens, and each erased bill's
  /// key, then loads again empty. Only while [keyLost] holds and the storage
  /// is sealed.
  Future<void> eraseUnopenable() => _guard(() async {
    final storage = _storage;
    if (!keyLost || storage is! SealedBillStorage) {
      throw const BillRefusal('The bills on this device still open.');
    }
    for (final name in await storage.eraseUnopenable()) {
      final billId = BillStore.billIdOfName(name);
      if (billId != null) await _keys.forgetBill(billId);
    }
    await load();
    error = null;
    await refresh();
  });

  /// Request links by bill id, as stored.
  final Map<String, SendLink> _links = {};
  Future<void> _linkWrites = Future.value();

  /// Bills a settle-up is running for, until the request is tied to its note.
  final Map<String, Future<void>> _settling = {};

  /// Swaps sent to the paired wallet and not yet resolved, by bill id, as
  /// stored under [_swapSendPrefix]; null for one stored that will not read.
  final Map<String, SwapSend?> _swapSends = {};
  static const _swapSendPrefix = 'zeconnect_swap/';

  /// What the wallet's quote delivers for each swap payment this device
  /// recorded, when less than was owed, by payment id, as stored under
  /// [_quotePrefix].
  final Map<String, WalletQuote> _quotes = {};
  static const _quotePrefix = 'swap_quote/';
  String _quoteKey(String paymentId) => '$_quotePrefix${Uri.encodeComponent(paymentId)}';

  /// The wallet's quote for the recorded swap payment [paymentId], when it
  /// delivers less than was owed; else null.
  WalletQuote? quoteFor(String paymentId) => _quotes[paymentId];

  String _swapSendKey(String billId) =>
      '$_swapSendPrefix${Uri.encodeComponent(billId)}';

  static const _linkPrefix = 'zeconnect_send/';

  /// Direct payment requests ("Pay addresses directly"), by request id, as
  /// stored under [_directPrefix]. Records that will not read are skipped.
  final Map<String, DirectPay> _direct = {};
  Future<void> _directWrites = Future.value();
  static const _directPrefix = 'direct_pay/';

  /// Direct payment records whose write failed, by request id; written
  /// again on each [refresh] until one succeeds.
  final Set<String> _unsaved = {};

  /// The [error] a failed record write set; cleared once every record is
  /// written, and only while [error] is still this one.
  String? _saveError;

  void _failedSave(Object e) {
    error = _saveError = 'Could not save the payment: $e';
  }

  /// How many direct payment records are kept; past it the oldest that is
  /// not open in the paired session is deleted.
  static const maxDirectPays = 100;

  /// Direct payment requests, newest first.
  List<DirectPay> get directPays =>
      _direct.values.toList()..sort((a, b) => b.at.compareTo(a.at));
  String _linkKey(String billId) =>
      '$_linkPrefix${Uri.encodeComponent(billId)}';

  /// Settle-ups paid in several requests, by bill id, as stored under
  /// [_runPrefix] while one of their requests is out.
  final Map<String, SplitRun> _runs = {};
  static const _runPrefix = 'zeconnect_split/';
  String _runKey(String billId) => '$_runPrefix${Uri.encodeComponent(billId)}';

  /// Why the rest of a settle-up paid in several requests was not sent, by
  /// bill id, until the next settle-up from that bill.
  final Map<String, String> _stopped = {};

  /// The answer that ended each bill's last send with nothing paid, in
  /// words, until the next payment from that bill.
  final Map<String, String> _unpaid = {};

  /// The pairing each transaction this device recorded paying went out over,
  /// by txid, as stored under [_sentPrefix]: only that pairing's wallet can
  /// say the transaction is not in its history (SPEC §14.4).
  final Map<String, String> _sentIn = {};
  static const _sentPrefix = 'zeconnect_tx/';

  /// How often [startAsking] asks the wallet about held sends, and how many
  /// times in one run it asks about one request.
  final Duration askEvery;
  final int maxAsks;
  final Map<String, int> _asks = {};
  Timer? _askTimer;

  /// The latest answer about each transaction, by txid.
  final Map<String, TxSeen> _txSeen = {};

  /// What the wallet last said about each bill's held send, for its screen.
  final Map<String, String> _heard = {};

  /// A transaction status answer older than this does not decide a
  /// withdrawal: it is asked again first (SPEC §14.7, "decided when the
  /// withdrawal is written").
  static const answerFreshFor = Duration(minutes: 2);

  /// The paired wallet's declaration, whose network and `nu63` decide which
  /// addresses a request can carry (CONNECT §6.2 rules 1, 2, 7). Null while
  /// no wallet is paired: [network] then decides.
  WalletHello? _rules;

  ConnectController? _connect;

  String get me => _me!;

  WalletBillHost get _host => _hostWith();

  WalletBillHost _hostWith({splitz.VerifyEntry? verify}) => WalletBillHost(
    _wallet,
    me: _me,
    sign: _signer.signerFor(_seed!),
    verify: verify,
    readsAddress: (address) => _whyNotPayable(address) == null,
  );

  /// [billId]'s log with signatures checked (§10.7), as [_fold] reads it:
  /// what it refuses or holds is what the person's bill shows. [adding] are
  /// entries about to be written, verified with the rest. Returns the log
  /// and a check to run after its last fold: a signature question nobody
  /// answered makes the answers untrustworthy ([UnansweredSignatureQuestion]).
  Future<(splitz.BillLog, void Function())> _verifiedLog(
    String billId, [
    List<Map<String, dynamic>> adding = const [],
  ]) async {
    final entries = await _store.read(billId);
    final verified = await _signer.prepare([...entries, ...adding], billId: billId);
    final log = splitz.BillLog(
      _hostWith(verify: verified.verify),
      entries: entries,
      billId: billId,
    );
    void answered() {
      if (verified.unanswered.isNotEmpty) {
        throw UnansweredSignatureQuestion(verified.unanswered);
      }
    }
    return (log, answered);
  }

  /// Why [address] cannot be paid, in words, or null when it can.
  ///
  /// The address comes first: one of no [PayeeKind] is paid by no wallet,
  /// and its owner has to give another. Then zeconnect's `check_any_payee`
  /// for the paired wallet: its network, and Orchard only when it declared
  /// `nu63` (CONNECT §6.2 rules 1, 2 and 7).
  /// While none is paired, [network] stands for the wallet's.
  String? _whyNotPayable(String address) {
    if (payeeKind(address) == null) return unpayableWords['bad_address'];
    final w = _rules;
    final net = w?.network ?? network;
    if (net == null) return null;
    try {
      checkAnyPayee(address, net, w?.nu63 ?? true);
      return null;
    } on ConnectErrorExceptionOrchardNeedsNu63 {
      return walletWithoutNu63Words;
    } on ConnectErrorExceptionWrongNetwork {
      return w == null ? otherNetworkWords : walletNetworkWords;
    } on ConnectErrorException {
      return unpayableWords['bad_address'];
    }
  }

  /// [_whyNotPayable] for each recipient of [owed] reported `bad_address`,
  /// by participant id.
  Map<String, String> _whyBadAddress(
    splitz.PayerObligation? owed,
    protocol.Bill bill,
  ) => {
    for (final u in owed?.unpayable ?? const <protocol.Unpayable>[])
      if (u.reason == 'bad_address')
        u.id: ?_whyNotPayable(bill.participant(u.id)?.publishedAddress ?? ''),
  };

  /// Takes [connect]'s answers and its paired wallet's rules: results,
  /// status answers, and a pairing change, which re-reads every bill.
  void attach(ConnectController connect) {
    _connect = connect;
    connect.onResult = onResult;
    connect.onSwapResult = onSwapResult;
    connect.onRequestStatus = onRequestStatus;
    connect.onTxStatus = onTxStatus;
    connect.namedTxid = _namedTxid;
    connect.addListener(() => _useRules(connect.wallet));
    _useRules(connect.wallet);
  }

  /// The transaction a wallet answer named for [requestId], among the sends
  /// this device holds.
  Uint8List? _namedTxid(Uint8List requestId) {
    final id = hexOf(requestId);
    final txid = [
      for (final l in _links.values)
        if (l.requestId == id) l.txid,
      for (final s in _swapSends.values)
        if (s?.requestId == id) s?.txid,
      _direct[id]?.txid,
    ].nonNulls.firstOrNull;
    return txid == null ? null : bytesOfHex(txid);
  }

  void _useRules(WalletHello? w) {
    final same = w?.network == _rules?.network && w?.nu63 == _rules?.nu63 &&
        paymentsPerRequest(w) == paymentsPerRequest(_rules) &&
        (w == null) == (_rules == null);
    _rules = w;
    if (!same && loaded) unawaited(refresh());
  }

  /// Loads the identity, the request links and every bill.
  ///
  /// The storage is listed first, which raises [BillStorageKeyLost] when its
  /// key is gone ([keyLost] then holds). A new identity is drawn only while
  /// nothing signed is stored: with bills stored and no identity seed, load
  /// raises [IdentityLost] rather than sign as somebody new. Direct payment
  /// records are not signed and do not count.
  Future<void> load() async {
    final List<String> stored;
    try {
      stored = await _storage.keys('');
    } on BillStorageKeyLost {
      keyLost = true;
      notifyListeners();
      rethrow;
    }
    keyLost = false;
    final signed = stored.where((k) => !k.startsWith(_directPrefix));
    _seed = await SplitsKeys(
      store: signed.isEmpty ? _secrets : _NoNewIdentity(_secrets),
    ).ensureIdentitySeed(_account);
    _me = await _signer.participantIdFromSeed(_seed!);
    _wallet = _LocalWallet(WalletAccount(id: _me!), _secrets, _now, _random);
    await _store.sweepUnfinishedWrites();
    for (final key in await _storage.keys(_linkPrefix)) {
      final billId = Uri.decodeComponent(key.substring(_linkPrefix.length));
      try {
        final raw = await _storage.read(key);
        final link = raw == null ? null : SendLink.decode(raw);
        if (link != null) _links[billId] = link;
      } on BillStorageUnreadable {
        // No link: the bill's send reads as interrupted, and a person
        // resolves it.
      }
    }
    for (final key in await _storage.keys(_runPrefix)) {
      final billId = Uri.decodeComponent(key.substring(_runPrefix.length));
      SplitRun? run;
      try {
        final raw = await _storage.read(key);
        run = raw == null ? null : SplitRun.decode(raw);
      } on BillStorageUnreadable {
        run = null;
      }
      // A run whose request is no longer out goes no further: the person
      // settles the rest up again.
      final held = await _sends.of(billId);
      final note = _links[billId]?.carries(held) ?? held;
      if (run != null && note != null && note.at == run.at) {
        _runs[billId] = run;
      } else {
        await _storage.delete(key);
      }
    }
    for (final key in await _storage.keys(_scannedPrefix)) {
      final billId = Uri.decodeComponent(key.substring(_scannedPrefix.length));
      try {
        final raw = await _storage.read(key);
        final list = raw == null ? null : jsonDecode(raw);
        if (list is List) _scanned[billId] = {for (final x in list) if (x is String) x};
      } on Object {
        // A record that will not read leaves the answer unavailable.
      }
    }
    for (final key in await _storage.keys(_swapSendPrefix)) {
      final billId = Uri.decodeComponent(key.substring(_swapSendPrefix.length));
      SwapSend? send;
      try {
        final raw = await _storage.read(key);
        send = raw == null ? null : SwapSend.decode(raw);
      } on BillStorageUnreadable {
        send = null;
      }
      // One that will not read still holds the bill: the wallet may have
      // paid it. A person clears it ([clearSwapSend]).
      _swapSends[billId] = send;
    }
    for (final key in await _storage.keys(_quotePrefix)) {
      try {
        final raw = await _storage.read(key);
        final q = raw == null ? null : WalletQuote.decode(raw);
        if (q != null) _quotes[Uri.decodeComponent(key.substring(_quotePrefix.length))] = q;
      } on BillStorageUnreadable {
        // The payment is listed without its quote.
      }
    }
    for (final key in await _storage.keys(_sentPrefix)) {
      try {
        final raw = await _storage.read(key);
        if (raw != null) _sentIn[key.substring(_sentPrefix.length)] = raw;
      } on BillStorageUnreadable {
        // Unknown pairing: the record is never withdrawn from here.
      }
    }
    for (final key in await _storage.keys(_directPrefix)) {
      try {
        final raw = await _storage.read(key);
        if (raw == null) continue;
        final d = DirectPay.decode(raw);
        _direct[d.id] = d;
      } on Object {
        // A record that will not read is not listed; the wallet keeps the
        // payment in its own history.
      }
    }
    await _trimDirect();
    loaded = true;
    await refresh();
  }

  Future<splitz.FoldedBill> _fold(String billId) async => foldVerified(
    _wallet,
    await _store.read(billId),
    billId: billId,
    signer: _signer,
    seed: _seed,
  );

  /// Re-reads every bill from the store.
  Future<void> refresh() async {
    final out = <BillView>[];
    for (final id in await _store.billIds()) {
      try {
        out.add(await _view(id, await _fold(id)));
      } on Object catch (e) {
        error = 'A bill could not be read: $e';
      }
    }
    bills = out;
    await _saveUnsaved();
    _connect?.showPast([for (final d in directPays) _shown(d)]);
    notifyListeners();
  }

  /// [refresh] after a payment record written under a fresh id: the record
  /// has landed, so a failure to list the bills afterwards is shown in
  /// [error] rather than thrown as the record's, which would invite
  /// recording the same payment again.
  Future<void> _refreshAfterRecord() async {
    try {
      await refresh();
    } on Object catch (e) {
      if (e is BillStorageKeyLost) keyLost = true;
      error = 'The bills could not be listed: $e';
      notifyListeners();
    }
  }

  /// [d] as listed: a request still open (sending, not sent or waiting)
  /// whose pairing is no longer the paired one can get no answer, and reads
  /// as [RequestPhase.unanswered]. One the restored session still has
  /// pending takes the session's state when it is restored.
  TrackedRequest _shown(DirectPay d) {
    final r = d.toTracked();
    if (_open(d) && d.session != _connect?.sessionId) {
      r.state = RequestPhase.unanswered;
    }
    return r;
  }

  static bool _open(DirectPay d) => const {
    RequestPhase.sending,
    RequestPhase.sendFailed,
    RequestPhase.waiting,
  }.contains(d.state);

  /// Writes again each record whose write failed. One that fails again
  /// stays unsaved, with [error] set.
  Future<void> _saveUnsaved() async {
    for (final id in List.of(_unsaved)) {
      final d = _direct[id];
      if (d == null) {
        _unsaved.remove(id);
        continue;
      }
      try {
        await _storage.write(_directKey(id), d.encode());
        _unsaved.remove(id);
      } on Object catch (e) {
        _failedSave(e);
      }
    }
    if (_unsaved.isEmpty && _saveError != null && error == _saveError) {
      error = _saveError = null;
    }
  }

  /// Deletes the oldest records past [maxDirectPays], skipping any still
  /// open in the paired session, and every open one while no session is
  /// known (before the pairing is restored).
  Future<void> _trimDirect() async {
    if (_direct.length <= maxDirectPays) return;
    final session = _connect?.sessionId;
    final oldest = _direct.values.toList()..sort((a, b) => a.at.compareTo(b.at));
    var over = _direct.length - maxDirectPays;
    for (final d in oldest) {
      if (over == 0) break;
      if (_open(d) && (session == null || d.session == session)) continue;
      await _storage.delete(_directKey(d.id));
      _direct.remove(d.id);
      _unsaved.remove(d.id);
      over--;
    }
  }

  /// Asks the paired wallet ([connect]) to pay [payments] directly, keeping
  /// the request before its frame can leave. A request whose record cannot
  /// be written is withdrawn and nothing is sent; one the controller could
  /// not withdraw goes out, and its record is written again on each
  /// [refresh]. A request withdrawn after its record was written (the
  /// wallet disconnected meanwhile) has the record deleted. Returns words
  /// for a refused or withdrawn request.
  Future<String?> requestDirectPay(
      ConnectController connect, List<PaymentSpec> payments) async {
    String? id;
    Uint8List? sealed;
    final why = await connect.requestPayment(payments, onSealed: (requestId) {
      id = hexOf(requestId);
      sealed = requestId;
      return directPaySealed(requestId, payments);
    });
    if (why != null && id != null) {
      final unsaved = _unsaved.remove(id);
      _direct.remove(id);
      if (!unsaved) {
        try {
          await _storage.delete(_directKey(id!));
        } on Exception catch (e) {
          error = 'Could not delete a withdrawn payment: $e';
        }
      }
      if (_unsaved.isEmpty && error == _saveError) error = _saveError = null;
      connect.withdrawShown(sealed!);
      notifyListeners();
    }
    return why;
  }

  /// Keeps the direct payment request [requestId], just sealed for
  /// [payments] over the paired wallet. The returned write completes before
  /// the request's frame can leave, and an answer for it waits for the
  /// write; a failed write throws, with the record kept unsaved.
  Future<void> directPaySealed(Uint8List requestId, List<PaymentSpec> payments) {
    final c = _connect;
    final d = DirectPay(
      id: hexOf(requestId),
      at: _clock().millisecondsSinceEpoch ~/ 1000,
      payments: List.unmodifiable(payments),
      session: c?.sessionId,
      code: c?.requestCodeOf(requestId),
    );
    _direct[d.id] = d;
    final write = _directWrites
        .then((_) => _storage.write(_directKey(d.id), d.encode()))
        .catchError((Object e) {
          _unsaved.add(d.id);
          _failedSave(e);
          notifyListeners();
          throw e;
        });
    _directWrites = write.then(
      (_) => _trimDirect().catchError((Object e) {
        error = 'Could not delete an old payment: $e';
        notifyListeners();
      }),
      onError: (Object _) {},
    );
    return write;
  }

  /// Stores the state [ConnectController] now tracks for the direct
  /// payment request [requestId], once the write that kept it is done.
  /// Nothing for any other request.
  Future<void> _keepDirectState(Uint8List requestId) async {
    await _directWrites;
    final d = _direct[hexOf(requestId)];
    final r = _connect?.tracked(requestId);
    if (d == null || r == null) return;
    final kept = d.withState(r);
    await _storage.write(_directKey(d.id), kept.encode());
    _direct[d.id] = kept;
    _unsaved.remove(d.id);
  }

  String _directKey(String requestHex) => '$_directPrefix$requestHex';

  Future<BillView> _view(String id, splitz.FoldedBill folded) async {
    final bill = folded.bill;
    String name(String pid) => bill.displayNameOf(pid, creatorId: folded.creatorId);
    final net = protocol.netBalances(bill);
    final pending = await _sends.of(id);
    final link = _links[id];
    final run = _runs[id];
    final owed = splitz.obligationFor(_host, folded);
    return BillView(
      whyBadAddress: _whyBadAddress(owed, bill),
      perRequest: paymentsPerRequest(_rules),
      run: pending != null && run != null && run.at == pending.at ? run : null,
      requestCode: pending != null && link != null && link.names(pending)
          ? link.code
          : null,
      id: id,
      folded: folded,
      me: me,
      balances: [
        for (final p in bill.participants)
          BalanceLine(
            p.id,
            name(p.id),
            (net[p.id] ?? 0).abs(),
            owes: (net[p.id] ?? 0) < 0,
          ),
      ],
      plan: [
        for (final s in protocol.settleBill(bill).settlements)
          DebtLine(name(s.from), name(s.to), s.amount),
      ],
      owed: owed,
      pending: pending,
      live: prices?.of(bill.currency),
      toConfirm: [
        for (final p in awaitingConfirmationFor(folded, me))
          PayeeLine(
            p,
            p.to,
            folded.paymentDigests[p.id],
            concernsBeforeConfirming(p, folded, live: prices?.of(p.currency)),
          ),
      ],
    );
  }

  BillView? view(String billId) =>
      bills.where((b) => b.id == billId).firstOrNull;

  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on protocol.SplitError catch (e) {
      throw BillRefusal(_words(e.code));
    }
  }

  Future<Map<String, dynamic>> _signed(
    String billId,
    Map<String, dynamic> entry,
  ) => splitz.signEntry(host: _host, entry: entry, billId: billId);

  /// Writes [entries] after asking the fold whether each would apply
  /// (§10.8): nothing is written when one would be set aside.
  Future<void> _write(String billId, List<Map<String, dynamic>> entries) async {
    final (log, answered) = await _verifiedLog(billId, entries);
    for (final e in entries) {
      final code = log.refusalOf(e);
      answered();
      if (code != null) throw BillRefusal(_words(code));
      log.add([e]);
    }
    await _store.merge(billId, entries);
  }

  /// Opens a bill in [currency] with [myName] on it and [people], each with
  /// the shielded address they are paid at; a public one is refused here and
  /// set with [setPayout]. Returns the bill id.
  ///
  /// When the last price refresh priced [currency], the bill opens with that
  /// price as the creator's rate (§7, §10.1); otherwise it opens unpriced and
  /// [BillView.rateMissing] asks for one.
  Future<String> createBill({
    required String name,
    required String myName,
    required String currency,
    required List<(String name, String address)> people,
    Map<int, protocol.Payout> payoutAt = const {},
  }) => _guard(() async {
    if (name.trim().isEmpty) throw const BillRefusal('Name the bill.');
    if (myName.trim().isEmpty) {
      throw const BillRefusal('Say what you are called.');
    }
    final code = billCurrencyFrom(currency);
    if (code == null) {
      throw BillRefusal('"$currency" is not a currency code such as USD.');
    }
    final host = _host;
    final key = await _signer.publicKeyFromSeed(_seed!);
    final create = splitz.createBill(
      host: host,
      name: name.trim(),
      currency: code,
      creatorKey: key,
    );
    final billId = create['id'] as String;
    final live = prices?.of(code);
    final entries = <Map<String, dynamic>>[
      await _signed(billId, create),
      await _signed(
        billId,
        splitz.joinBill(host: host, name: myName.trim(), identityKey: key),
      ),
      if (live != null)
        await _signed(
          billId,
          splitz.setRate(
            host: host,
            currency: code,
            minorUnitsPerZec: live,
            source: LivePrices.sourceOf(code),
          ),
        ),
    ];
    // Each person is checked the way addPersonEntry checks a person added
    // by hand (§14.11), then written as them, unsigned, with the address
    // they are paid at — the record setAddressFor writes.
    final log = splitz.BillLog(host, entries: entries, billId: billId);
    final taken = <String>{};
    for (final (i, (pName, address)) in people.indexed) {
      final n = pName.trim();
      final a = address.trim();
      if (n.isEmpty) {
        throw const BillRefusal('Everyone on the bill needs a name.');
      }
      final other = payoutAt[i];
      final payout = other == null ? null : _enteredPayout(other);
      if (payout == null && a.isEmpty) {
        throw BillRefusal('$n needs a Unified Address with an Orchard receiver.');
      }
      if (payout == null) _checkEntered(a);
      final id = _idFor(n, taken);
      taken.add(id);
      addPersonEntry(host: host, folded: log.fold(), id: id, name: n);
      final join = payout == null || payout.type == 'zec'
          ? splitz.joinBill(
              host: HostAs(host, id),
              name: n,
              payTo: payout?.address ?? a,
            )
          : splitz.joinBill(
              host: HostAs(host, id),
              name: n,
              payouts: [_payoutJson(payout)],
            );
      final code = log.refusalOf(join);
      if (code != null) throw BillRefusal('$n: ${_words(code)}');
      log.add([join]);
      entries.add(join);
    }
    await _store.merge(billId, entries);
    await refresh();
    return billId;
  });

  /// An id for a person added by name: their name in lower case, made unique.
  static String _idFor(String name, Set<String> taken) {
    final base = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final stem = base.isEmpty ? 'person' : base;
    var candidate = stem;
    var n = 1;
    while (taken.contains(candidate)) {
      n++;
      candidate = '$stem-$n';
    }
    return candidate;
  }

  /// Records an expense [paidBy] covered, [amount] typed in the bill's
  /// currency and read at its ISO 4217 exponent (`parseAmountIn`), split
  /// equally among [among].
  Future<void> addExpense({
    required String billId,
    required String paidBy,
    required String amount,
    required Set<String> among,
    String description = '',
  }) => _guard(() async {
    final folded = await _fold(billId);
    final currency = folded.bill.currency;
    final minor = parseAmountIn(amount, currency);
    if (minor == null || minor <= 0) {
      throw BillRefusal('"$amount" is not an amount in $currency.');
    }
    if (splitz.expenseRefusal(folded) case final code?) {
      throw BillRefusal(_words(code));
    }
    final draft = SplitDraft(kind: SplitKind.equal, among: among);
    if (draft.refusalCode(minor) case final code?) {
      throw BillRefusal(_words(code));
    }
    final entry = await _signed(
      billId,
      splitz.addExpense(
        host: _host,
        expenseId: base64Url.encode(_wallet.randomBytes(12)),
        paidBy: paidBy,
        amount: minor,
        split: draft.toSplit(),
        description: description.trim().isEmpty ? null : description.trim(),
      ),
    );
    await _write(billId, [entry]);
    await refresh();
  });

  /// Sets [billId]'s rate to [typed], one ZEC's price written in the bill's
  /// currency (`1391.88` for USD), read at its exponent (§7, §10.1).
  Future<void> setRate({required String billId, required String typed}) =>
      _guard(() async {
        final folded = await _fold(billId);
        final currency = folded.bill.currency;
        final minor = parseAmountIn(typed, currency);
        if (minor == null || minor <= 0 || minor > maxMinorUnitsPerZec) {
          throw BillRefusal('"$typed" is not a price of one ZEC in $currency.');
        }
        await _writeRate(billId, currency, minor, 'typed');
      });

  /// Sets [billId]'s rate to the live price, when this device opened the bill
  /// and has set it no rate (`creatorRateMissing`). Asked again from the bill
  /// as it folds now, so a rate typed meanwhile is never replaced: then
  /// nothing is written.
  Future<void> useLiveRate(String billId) => _guard(() async {
    final folded = await _fold(billId);
    if (!creatorRateMissing(folded, me)) {
      await refresh();
      return;
    }
    final currency = folded.bill.currency;
    final live = prices?.of(currency);
    if (live == null) {
      throw BillRefusal('No live price for $currency. Type the rate.');
    }
    await _writeRate(billId, currency, live, LivePrices.sourceOf(currency));
  });

  Future<void> _writeRate(
    String billId,
    String currency,
    int minor,
    String source,
  ) async {
    await _refuseWhileSending(billId);
    await _write(billId, [
      await _signed(
        billId,
        splitz.setRate(
          host: _host,
          currency: currency,
          minorUnitsPerZec: minor,
          source: source,
        ),
      ),
    ]);
    await refresh();
  }

  /// Confirms the payment [paymentId] on [billId] (§10.5), after the person
  /// was shown the record whose digest is [reviewedDigest] (§14.2) and told
  /// it is confirmed as [confirmer]. The method is `walletReceived` when
  /// this device is the payee and its wallet, over the pairing [connect]
  /// holds now, received the transaction and it covers the record (§14.7
  /// `arrived`); otherwise `recipientConfirmed`.
  ///
  /// The confirmation is written as this device's participant, signed, when
  /// `confirmerFor` names it (SPEC §10.5, §14.11): when it is the payee, or
  /// when the payee was added by hand and this device created the bill. Only
  /// the payee's own wallet says `walletReceived`. Anybody else is refused. Decided against the bill as it folds now: a record that changed
  /// since it was shown, or whose confirmer did, is refused.
  Future<void> confirmReceived({
    required String billId,
    required String paymentId,
    required String? reviewedDigest,
    required String confirmer,
    ConnectController? connect,
  }) => _guard(() async {
    final folded = await _fold(billId);
    final payment = folded.bill.payments
        .where((p) => p.id == paymentId)
        .firstOrNull;
    if (payment == null) {
      throw const BillRefusal('That payment is not on this bill.');
    }
    if (folded.bill.confirmedPayments.contains(paymentId)) {
      throw const BillRefusal('That payment is already confirmed.');
    }
    final who = confirmerFor(folded, payment, me);
    if (who == null) {
      throw BillRefusal(_words(protocol.SplitCode.unauthorizedConfirmation));
    }
    final digest = folded.paymentDigests[paymentId];
    if (payment.to != confirmer || digest == null || digest != reviewedDigest) {
      throw const BillRefusal('The payment changed. Check it again.');
    }
    final byWallet = payment.to == me &&
        connect != null &&
        _walletCovers(billId, payment, connect);
    final entry = splitz.confirmPayment(
      host: _host,
      paymentId: paymentId,
      method: byWallet ? 'walletReceived' : 'recipientConfirmed',
      record: digest,
    );
    // The fold has the last word on the author (§10.5
    // `unauthorized_confirmation`), asked by [_write] before anything is
    // stored.
    await _write(billId, [await _signed(billId, entry)]);
    await refresh();
  });

  /// Records that [from] paid this device's participant [amount], typed in
  /// the bill's currency and read at its exponent, outside the app: in cash,
  /// or from their own wallet with an optional transaction id [reference]
  /// (64 hex digits). The record is a claim (§10.5); it settles nothing until
  /// this device confirms it with [confirmReceived].
  ///
  /// Written as [from], unsigned through [HostAs]. SPEC §10.8: "a
  /// `recordPayment` entry MUST be authored by the payment's `from` or its
  /// `to`"; §10.7: "An unbound identity is admitted unverified … a
  /// participant somebody else added, who has no key". So [from] must state
  /// no key and be bound to none ([BillView.canRecordFrom]); anybody else
  /// writes their own record.
  ///
  /// SPEC §14.9: a record of a payment is written only on a closed bill. The
  /// creator's device closes it first, in the same write; anybody else's is
  /// refused while it is open.
  Future<void> recordReceived({
    required String billId,
    required String from,
    required String amount,
    required PaidHow how,
    String reference = '',
  }) => _guard(() async {
    final folded = await _fold(billId);
    final who = folded.bill.participant(from);
    if (who == null || from == me) {
      throw const BillRefusal('That person is not on this bill.');
    }
    if (who.identityKey != null || folded.identities.bound.containsKey(from)) {
      throw BillRefusal('${folded.bill.displayNameOf(from, creatorId: folded.creatorId)} records their own payments.');
    }
    final currency = folded.bill.currency;
    final minor = parseAmountIn(amount, currency);
    if (minor == null || minor <= 0) {
      throw BillRefusal('"$amount" is not an amount in $currency.');
    }
    final ref = reference.trim().toLowerCase();
    if (how == PaidHow.cash && ref.isNotEmpty) {
      throw const BillRefusal('A cash payment has no transaction id.');
    }
    if (ref.isNotEmpty && !RegExp(r'^[0-9a-f]{64}$').hasMatch(ref)) {
      throw const BillRefusal('A transaction id is 64 hex digits.');
    }
    final closing = splitz.settleRefusal(folded) != null;
    if (closing && folded.creatorId != me) {
      throw BillRefusal(_words(protocol.SplitCode.billNotClosed));
    }
    final entries = <Map<String, dynamic>>[
      if (closing) await _signed(billId, splitz.closeFor(_host, folded)),
    ];
    entries.add(
      splitz.recordPayment(
        host: HostAs(_host, from),
        paymentId: ref.isNotEmpty ? ref : hexOf(_wallet.randomBytes(16)),
        to: me,
        amount: minor,
        method: how.method,
        reference: ref.isEmpty ? null : ref,
      ),
    );
    await _write(billId, entries);
    await _refreshAfterRecord();
  });

  /// Puts [name] on [billId] by hand (§14.11), paid by [payout], or with no
  /// way to be paid yet when it is null: one record, written as them and
  /// unsigned, under an id no one on the bill holds. Their payout goes in
  /// that record, so the fold sees no address replaced (§10.3). Joining
  /// from their own device binds the record to them (§10.7). Returns their
  /// id.
  Future<String> addPerson({
    required String billId,
    required String name,
    protocol.Payout? payout,
    bool public = false,
  }) => _guard(() async {
    final n = name.trim();
    if (n.isEmpty) throw const BillRefusal('Give them a name.');
    final p = payout == null ? null : _enteredPayout(payout, public: public);
    final folded = await _fold(billId);
    final id = _idFor(n, {me, for (final q in folded.bill.participants) q.id});
    // The host's rule for a person added by hand: refused under an id
    // taken; its entry is replaced by one carrying the payout.
    addPersonEntry(host: _host, folded: folded, id: id, name: n);
    await _write(billId, [
      p == null || p.type == 'zec'
          ? splitz.joinBill(host: HostAs(_host, id), name: n, payTo: p?.address)
          : splitz.joinBill(
              host: HostAs(_host, id),
              name: n,
              payouts: [_payoutJson(p)],
            ),
    ]);
    await refresh();
    return id;
  });

  /// Sets where [id] is paid, for somebody added by name (§14.11).
  Future<void> setAddress({
    required String billId,
    required String id,
    required String address,
  }) => setPayout(
    billId: billId,
    id: id,
    payout: protocol.Payout(type: 'zec', address: address),
  );

  /// Sets how [id], somebody added by hand, is paid (§9.1): [payout] first,
  /// then every payout they declared that it does not replace, in their
  /// order (`rankedPayouts`): a public Zcash address after a shielded one
  /// they keep. Their first `zec` payout is also written as their `payTo`.
  /// Refused for somebody who sets their own payouts, while a send from the
  /// bill is unresolved, and for a payout [_enteredPayout] refuses; [public]
  /// is the person's choice of a public address.
  Future<void> setPayout({
    required String billId,
    required String id,
    required protocol.Payout payout,
    bool public = false,
  }) => _guard(() async {
    final folded = await _fold(billId);
    final who = folded.bill.participant(id);
    if (who == null) {
      throw const BillRefusal('That person is not on this bill.');
    }
    final mine = id == me;
    if (!mine && folded.identities.bound.containsKey(id)) {
      throw BillRefusal('${folded.bill.displayNameOf(id, creatorId: folded.creatorId)} sets their own address.');
    }
    final p = _enteredPayout(payout, public: public);
    await _refuseWhileSending(billId);
    final ranked = rankedPayouts(who, p);
    final payTo = p.type == 'zec'
        ? ranked.firstWhere((q) => q.type == 'zec').address
        : who.payTo;
    final payouts = ranked.length == 1 && p.type == 'zec'
        ? null
        : [for (final q in ranked) _payoutJson(q)];
    // This device's own address is its signed self-claim, carrying its
    // identity key (§10.7): a bound participant's record changes only by
    // an entry they sign.
    await _write(billId, [
      mine
          ? await _signed(
              billId,
              splitz.joinBill(
                host: _host,
                name: who.name,
                payTo: payTo,
                payouts: payouts,
                identityKey: await _signer.publicKeyFromSeed(_seed!),
              ),
            )
          : splitz.joinBill(
              host: HostAs(_host, id),
              name: who.name,
              payTo: payTo,
              payouts: payouts,
            ),
    ]);
    await refresh();
  });

  static Map<String, dynamic> _payoutJson(protocol.Payout p) =>
      <String, dynamic>{
        'type': p.type,
        if (p.address != null) 'address': p.address,
        if (p.asset != null) 'asset': p.asset,
        if (p.chain != null) 'chain': p.chain,
      };

  /// [payout] with its address trimmed, as §9.1 admits it: a `zec` payout
  /// with an address, a `swap` payout in [swapAsset] with a chain and an
  /// address that holds no white space, or `cash`. Anything else is refused
  /// (`payout_incomplete`, `bill_unknown_payout_method`).
  /// [checkedPayout], and for a `zec` payout, an address a payment can be
  /// sent to: one with a [PayeeKind], on the paired wallet's network or else
  /// this book's (CONNECT §6.2 rules 1 and 2, `checkAnyPayee`). A public one
  /// is taken only when the person chose it, [public] (§9.1).
  /// An Orchard receiver is taken whatever the paired wallet declared: rule
  /// 7 limits what a wallet pays, not where somebody may be paid. With
  /// neither network, an address of any network is taken.
  protocol.Payout _enteredPayout(protocol.Payout payout, {bool public = false}) {
    final p = checkedPayout(payout);
    if (p.type == 'zec') _checkEntered(p.address!, public: public);
    return p;
  }

  void _checkEntered(String address, {bool public = false}) {
    final kind = payeeKind(address);
    if (kind == null) throw const BillRefusal(notPayableHereWords);
    final net = _rules?.network ?? network;
    try {
      if (net != null) checkAnyPayee(address, net, true);
    } on ConnectErrorException {
      throw const BillRefusal(notPayableHereWords);
    }
    if (kind == PayeeKind.public && !public) {
      throw const BillRefusal(publicUnchosenWords);
    }
  }

  static protocol.Payout checkedPayout(protocol.Payout payout) {
    final address = payout.address?.trim() ?? '';
    switch (payout.type) {
      case 'zec':
        if (address.isEmpty) {
          throw const BillRefusal('Nobody can be paid without an address.');
        }
        return protocol.Payout(type: 'zec', address: address);
      case 'swap':
        final chain = payout.chain?.trim() ?? '';
        if (payout.asset != swapAsset || chain.isEmpty) {
          throw const BillRefusal('Pick the chain USDC arrives on.');
        }
        if (address.isEmpty || address.contains(RegExp(r'\s'))) {
          throw BillRefusal('Enter the $swapAsset address on $chain.');
        }
        return protocol.Payout(
          type: 'swap',
          asset: swapAsset,
          chain: chain,
          address: address,
        );
      case 'cash':
        return const protocol.Payout(type: 'cash');
      default:
        throw BillRefusal(_words('bill_unknown_payout_method'));
    }
  }

  /// Closes [billId] for settling (§10.9, §14.9): only its creator may, and
  /// no expense is added until it is reopened.
  Future<void> close(String billId) => _guard(() async {
    final folded = await _fold(billId);
    if (splitz.settleRefusal(folded) != null) {
      await _write(billId, [
        await _signed(billId, splitz.closeFor(_host, folded)),
      ]);
    }
    await refresh();
  });

  /// Reopens a closed bill for expenses (§10.9).
  Future<void> reopen(String billId) => _guard(() async {
    await _refuseWhileSending(billId);
    final entry = splitz.reopenFor(_host, await _fold(billId));
    if (entry != null) await _write(billId, [await _signed(billId, entry)]);
    await refresh();
  });

  // ------------------------------------------------------------- settling

  /// Sends what this device owes on [billId] to the paired wallet, covering
  /// every creditor. [reviewedUri] is the request the person was shown; a
  /// bill that changed since is refused.
  ///
  /// One request carries every payment, unless the wallet declared a
  /// `max_payments` below their number (CONNECT §6.2 rule 10): then the
  /// payments go in requests of at most that many, in the order the review
  /// lists them ([BillView.requests]). This call sends the first; each later
  /// one is sent when the wallet answers that the one before was broadcast
  /// ([onResult]), and only while the bill still asks for exactly the rest
  /// the person reviewed. Any other answer stops the run, and the payees not
  /// yet paid stay owed.
  ///
  /// Closes the bill first when it is open (§14.9). A send note is written
  /// before the wallet is asked (§14.3) and stays until the wallet answers:
  /// nothing is recorded as paid here. Returns words for a refusal, or null
  /// when the request went to the wallet.
  Future<String?> settleUp(
    String billId,
    ConnectController connect, {
    String? reviewedUri,
  }) {
    _stopped.remove(billId);
    _unpaid.remove(billId);
    return _settleOnce(billId, connect, reviewedUri, null);
  }

  String _instantNow() => protocol.canonicalInstant(_now().toIso8601String());

  /// Refused while a send from [billId] may still land (§14.8): paying the
  /// same debt another way would pay it twice.
  Future<void> _refuseWhileSending(String billId, {bool holding = false}) async {
    if ((!holding && _settling.containsKey(billId)) ||
        _sends.underWay(billId) ||
        _swapSends.containsKey(billId) ||
        await _sends.of(billId) != null) {
      throw const BillRefusal('Wait for the send from this bill to finish.');
    }
  }

  /// Runs [body] holding [billId]'s send lock, taken before the first await,
  /// so two sends from one bill cannot both read its debt as owed (§14.8).
  /// Refused when the lock is held. [body] checks with `holding: true`.
  Future<T> _holdingSend<T>(String billId, Future<T> Function() body) async {
    if (_settling.containsKey(billId)) {
      throw const BillRefusal('A send from this bill is under way.');
    }
    final done = Completer<void>();
    _settling[billId] = done.future;
    try {
      return await body();
    } finally {
      _settling.remove(billId);
      done.complete();
    }
  }

  /// [billId] folded and closed (§14.9): closed first, in its own write,
  /// when this device created it; refused with `bill_not_closed` otherwise.
  Future<splitz.FoldedBill> _closedFold(String billId) async {
    final folded = await _fold(billId);
    if (splitz.settleRefusal(folded) == null) return folded;
    if (folded.creatorId != me) {
      throw BillRefusal(_words('bill_not_closed'));
    }
    await _write(billId, [
      await _signed(billId, splitz.closeFor(_host, folded)),
    ]);
    return _fold(billId);
  }

  /// The debt to [to] on [folded] in [lane], as this payer's obligation
  /// reports it (`payout_not_zec`, `laneFor`), or a refusal.
  (splitz.PayerObligation, protocol.Unpayable, protocol.Participant)
  _otherLaneDebt(splitz.FoldedBill folded, String to, splitz.SettleLane lane) {
    final owed = splitz.obligationFor(_host, folded);
    final who = folded.bill.participant(to);
    final waiting = owed?.awaiting.where((a) => a.to == to).firstOrNull;
    if (waiting != null) {
      final names = [
        for (final id in waiting.paidTo) folded.bill.displayNameOf(id, creatorId: folded.creatorId),
      ];
      throw BillRefusal(
        'Held until ${names.join(' and ')} confirms the payment you already '
        'sent.',
      );
    }
    final u = owed?.unpayable
        .where((x) => x.id == to && x.reason == 'payout_not_zec')
        .firstOrNull;
    if (owed == null || who == null || u == null || splitz.laneFor(who) != lane) {
      throw const BillRefusal('The bill changed. Check the amounts.');
    }
    return (owed, u, who);
  }

  /// Records that this device paid [to] in cash what it owes them, when
  /// cash is how [to] asked to be paid (§9.1, §9.2): a claim nothing on
  /// chain backs, until [to] confirms (§10.5). The bill is closed first
  /// when this device created it (§14.9); refused while a send from the
  /// bill is unresolved (§14.8). [shownMinor] is the amount the person
  /// confirmed handing over, and is what is recorded; without it, the debt
  /// as it stands.
  Future<void> recordCash({required String billId, required String to, int? shownMinor}) =>
      _guard(() => _holdingSend(billId, () async {
        await _refuseWhileSending(billId, holding: true);
        final folded = await _closedFold(billId);
        final (_, u, _) = _otherLaneDebt(folded, to, splitz.SettleLane.cash);
        await _write(billId, [
          await _signed(
            billId,
            splitz.recordPayment(
              host: _host,
              paymentId: hexOf(_wallet.randomBytes(16)),
              to: to,
              amount: shownMinor ?? u.minorUnits,
              method: 'cash',
            ),
          ),
        ]);
        _unpaid.remove(billId);
        await _refreshAfterRecord();
      }));

  /// The swap sent to the paired wallet from [billId] and not yet resolved;
  /// null when there is none. [swapSendHeld] says whether one is held at
  /// all, including one stored that will not read.
  SwapSend? swapSendOf(String billId) => _swapSends[billId];
  bool swapSendHeld(String billId) => _swapSends.containsKey(billId);

  /// Asks the paired wallet to pay [to] what this device owes them in the
  /// asset and on the chain of their first payout, through a swap of the
  /// wallet's choosing (SWAP §2): exactly the debt at the bill's rate
  /// in zatoshi (§7, §9.2) is sent to the deposit. Only to a wallet that
  /// declared `swaps`. The bill is closed first when this device created
  /// it (§14.9). Refused while a send from the bill is unresolved.
  ///
  /// The send is stored before the request is sealed; the wallet's answer
  /// ([onSwapResult]) records the payment or clears it. Returns words for
  /// a refusal, or null once the request is with the wallet.
  ///
  /// [shown] is the line the person was shown; after the pull and the
  /// close, a debt, payout, rate or ZEC amount that differs from it is
  /// refused before anything is sent (SPEC §14.2, "What was shown is what is
  /// sent"), as [settleUp] checks its reviewed request.
  Future<String?> swapThroughWallet({
    required String billId,
    required String to,
    required ConnectController connect,
    OtherLaneLine? shown,
  }) async {
    if (!connect.takesSwaps) {
      return 'The connected wallet does not pay people in other currencies.';
    }
    // Asked before the bill is closed, as every refusal is.
    if (connect.requestRefusal case final why?) return why;
    try {
      return await _guard(() => _holdingSend(billId, () async {
        if (await _pullFirst(billId)) await refresh();
        await _refuseWhileSending(billId, holding: true);
        // A payout no swap can pay is refused before the bill is closed.
        final open = (await _fold(billId)).bill.participant(to);
        if (open != null && open.payouts.isNotEmpty) {
          _swapTokenOf(open.payouts.first);
        }
        final folded = await _closedFold(billId);
        final (_, u, who) = _otherLaneDebt(folded, to, splitz.SettleLane.swap);
        final payout = who.payouts.first;
        if (shown != null && !shown.sameAs(otherLaneLine(u, folded.bill, shown.to))) {
          throw const BillRefusal('The bill changed. Check the amounts.');
        }
        final asset = _swapTokenOf(payout);
        final rate = folded.bill.rate!;
        final send = SwapSend(
          billId: billId,
          to: to,
          minor: u.minorUnits,
          zatoshi: protocol.fiatToZatoshi(
            u.minorUnits,
            rate,
            amountCurrency: folded.bill.currency,
          ),
          rate: rate,
          asset: payout.asset!,
          chain: payout.chain!,
          recipient: payout.address!,
          at: _instantNow(),
          owed: usdcOwed(u.minorUnits, folded.bill.currency),
        );
        _unpaid.remove(billId);
        await _keepSwapSend(send);
        final session = connect.sessionId;
        final why = await connect.requestSwapPayment(
          SwapPaymentSpec(
            zat: send.zatoshi,
            asset: asset,
            recipient: caipEscaped(send.recipient),
            label: payeeLabel(folded.bill, to, creatorId: folded.creatorId) ?? '',
            expires: 0, // [ConnectController.requestSwapPayment] sets it
            owed: send.owed,
          ),
          onSealed: (id) =>
              _keepSwapSend(send.sealed(hexOf(id), session, connect.requestCodeOf(id))),
        );
        if (why != null) await _dropSwapSend(billId);
        await refresh();
        return why;
      }));
    } on BillRefusal catch (e) {
      return e.words;
    }
  }

  /// The one token the wallet is asked for to pay [payout] (zeconnect SWAP
  /// §2 rule 3); refused for a payout on a chain without a known USDC
  /// identifier.
  static String _swapTokenOf(protocol.Payout payout) {
    final asset = payout.asset == swapAsset ? usdcAssetByChain[payout.chain] : null;
    if (asset == null) {
      throw BillRefusal('Splitz cannot pay ${payout.asset} on ${payout.chain} through a swap.');
    }
    return asset;
  }

  Future<void> _keepSwapSend(SwapSend s) async {
    _swapSends[s.billId] = s;
    await _storage.write(_swapSendKey(s.billId), s.encode());
  }

  Future<void> _dropSwapSend(String billId) async {
    _swapSends.remove(billId);
    await _storage.delete(_swapSendKey(billId));
  }

  (String, SwapSend)? _swapSendFor(String requestHex) {
    for (final e in _swapSends.entries) {
      final s = e.value;
      if (s != null && s.requestId == requestHex) return (e.key, s);
    }
    return null;
  }

  /// The wallet's answer to a swap payment request
  /// (ConnectController.onSwapResult). May be called more than once for one
  /// result.
  ///
  /// Broadcast records one `swap` payment (§9.2) under the provider's
  /// reference, stating the zatoshi sent and the bill's rate at the send,
  /// and clears the send: a claim until the payee confirms (§10.5). Declined and not built clear it, so the debt
  /// stays owed, unless the wallet named its transaction before (CONNECT
  /// §6.4). Built, not sent keeps it, with the deposit the wallet named: that
  /// deposit may still land.
  Future<void> onSwapResult(SwapPaymentResult result) async {
    final found = _swapSendFor(hexOf(result.requestId));
    if (found == null) return;
    final (billId, send) = found;
    switch (result.status) {
      case ResultStatus.broadcast:
        await _recordSwapSend(send.answered(result));
      case ResultStatus.declined || ResultStatus.notBuilt
          when send.txid != null:
        _swapLost.add(send.requestId!);
        _heard[billId] = contradictedWords;
      case ResultStatus.declined:
        await _dropSwapSend(billId);
        _sayUnpaid(billId, WalletAnswer.declined, reason: result.reason);
      case ResultStatus.notBuilt:
        await _dropSwapSend(billId);
        _sayUnpaid(billId, WalletAnswer.notBuilt, reason: result.reason);
      case ResultStatus.builtUnsent:
        final kept = send.answered(result);
        await _keepSwapSend(kept);
        _heard[billId] = kept.builtWords;
    }
    await refresh();
  }

  /// Records [send], which the wallet broadcast, and clears it
  /// ([_writeSwapRecord]). When the bill does not take the record (its creator
  /// took this device or the payee off it, or its log will not read), the
  /// send is kept as [SwapSend.refused] instead: the answer is then held here
  /// and does not hold back the wallet's later ones.
  Future<void> _recordSwapSend(SwapSend send) async {
    final why = await _unrecordable(() => _writeSwapRecord(send));
    if (why == null) return;
    _heard.remove(send.billId);
    await _keepSwapSend(send.refusedFor(why));
  }

  /// Runs [record]; why the bill does not take it, or null when it did. What
  /// else fails, such as a full disk, is thrown: the wallet's answer is then
  /// read again.
  Future<String?> _unrecordable(Future<void> Function() record) async {
    try {
      await record();
      return null;
    } on BillRefusal catch (e) {
      return e.words;
    } on protocol.SplitError catch (e) {
      return _words(e.code);
    } on BillStorageUnreadable {
      return 'This bill cannot be read on this device.';
    }
  }

  /// Tries the record of each [SwapSend.refused] send again, once a pull may
  /// have changed its bill.
  Future<void> _recordRefused() async {
    for (final s in _swapSends.values.toList()) {
      if (s?.refused != null) await _recordSwapSend(s!);
    }
  }

  /// Writes [send]'s payment record, then clears it. The record is written
  /// whether or not the bill still asks for it: the deposit left the wallet.
  /// Its id is the wallet's reference, or the deposit address, then `:` and
  /// the request id: a reference the wallet repeats on another request gets
  /// its own record, and a send already recorded under its id (an answer
  /// read again after the clear failed) is cleared without a second record.
  Future<void> _writeSwapRecord(SwapSend send) async {
    final ref = send.paymentReference!;
    final id = '$ref:${send.requestId ?? send.at}';
    final recorded = (await _fold(send.billId))
        .bill
        .payments
        .any((p) => p.id == splitz.authoredId(me, id));
    if (recorded) {
      _heard.remove(send.billId);
      await _dropSwapSend(send.billId);
      return;
    }
    // Before the record: once that is written, this answer is not read again.
    final quote = send.quote;
    final key = splitz.authoredId(me, id);
    if (quote.shortBy != null) {
      await _storage.write(_quoteKey(key), quote.encode());
      _quotes[key] = quote;
    }
    try {
      await _write(send.billId, [
        await _signed(
          send.billId,
          splitz.recordPayment(
            host: _host,
            paymentId: id,
            to: send.to,
            amount: send.minor,
            method: swapMethod,
            reference: ref,
            zatoshi: send.zatoshi,
            paidAtRate: protocol.rateToJson(send.rate),
            note: swapRecordNote(send.asset, send.chain),
          ),
        ),
      ]);
    } on BillRefusal {
      if (_quotes.remove(key) != null) await _storage.delete(_quoteKey(key));
      rethrow;
    }
    _heard.remove(send.billId);
    await _dropSwapSend(send.billId);
  }

  /// Whether the person may clear [billId]'s held swap send on their word
  /// ([clearSwapSend]): only when no wallet answer can still resolve it
  /// (docs/APP.md §9 step 2). That is a send whose record will not read, one
  /// interrupted before its request was sealed, one the wallet said it
  /// broadcast without naming its deposit, one it named a transaction for
  /// and then said it never built or received, one sent over a pairing this
  /// device no longer holds (not said while [pairingUnread]), or one sealed by
  /// a session state that was not saved before the app stopped, which the
  /// current pairing never sent, or one the wallet sent whose record the bill
  /// refuses. A send waiting on the current pairing, or built and not sent on
  /// it, is resolved only by the wallet's answer.
  bool swapSendClearable(String billId) {
    if (!_swapSends.containsKey(billId)) return false;
    final s = _swapSends[billId];
    if (s == null || s.requestId == null || s.refused != null) return true;
    if (_swapLost.contains(s.requestId)) return true;
    if (pairingUnread(billId)) return false;
    final current = _connect?.sessionId;
    if (current == null || s.session != current) return true;
    return _connect?.sentRequest(bytesOfHex(s.requestId!)) == false;
  }

  /// Whether [billId]'s held swap send waits on the saved pairing being read
  /// ([ConnectController.pairingKnown]): until then nothing here says whether
  /// the pairing it went out over is gone or its wallet can still answer.
  bool pairingUnread(String billId) {
    final s = _swapSends[billId];
    return s?.requestId != null &&
        s?.refused == null &&
        !_swapLost.contains(s?.requestId) &&
        !(_connect?.pairingKnown ?? false);
  }

  /// Request ids no wallet answer can resolve: said broadcast without the
  /// deposit, or declined, not built or never received after a transaction
  /// was named.
  final Set<String> _swapLost = {};

  /// Clears [billId]'s held swap send on the person's word that the wallet
  /// did not send its deposit, or that they give up a [SwapSend.refused]
  /// one's record, when [swapSendClearable]. Nothing is
  /// recorded, so the debt is owed again; if the deposit did go, paying
  /// again pays twice.
  Future<void> clearSwapSend(String billId) => _guard(() async {
    if (!_swapSends.containsKey(billId)) {
      throw const BillRefusal('No swap from this bill is waiting.');
    }
    if (pairingUnread(billId)) throw BillRefusal(pairingUnreadWords(_connect));
    if (!swapSendClearable(billId)) {
      throw const BillRefusal('Your wallet can still answer for this swap. '
          'Wait for it, or ask it with "Check with wallet".');
    }
    _heard.remove(billId);
    final id = _swapSends[billId]?.requestId;
    if (id != null) _swapLost.remove(id);
    await _dropSwapSend(billId);
    await refresh();
  });

  /// Asks the wallet what became of [billId]'s held swap send (CONNECT
  /// §6.4), when it went out over the pairing [connect] holds now and that
  /// wallet answers queries. Returns words for a refusal, or null when asked.
  Future<String?> checkSwapWithWallet(String billId, ConnectController connect) async {
    final s = _swapSends[billId];
    if (s == null || s.requestId == null) {
      return 'This swap was not tied to a request the wallet can be asked about.';
    }
    if (pairingUnread(billId)) return pairingUnreadWords(connect);
    if (s.session == null || s.session != connect.sessionId) {
      return 'This swap went out over an earlier pairing; that wallet cannot '
          'be asked about it from here.';
    }
    if (connect.sentRequest(bytesOfHex(s.requestId!)) == false) {
      return 'This swap never reached your wallet: the app stopped before '
          'sending it. Clear it and pay again.';
    }
    if (!connect.answersQueries) return 'This wallet does not answer status questions.';
    return connect.queryRequestStatus(bytesOfHex(s.requestId!));
  }

  /// What this device's settle-up of [billId] last could not send: the rest
  /// of a settle-up paid in several requests, with the reason. Null when
  /// nothing was stopped.
  String? stoppedFor(String billId) => _stopped[billId];

  /// Why the last send from [billId] paid nobody, as the wallet answered.
  /// Null when it paid, when a payment was started since, or when this
  /// device owes nothing on the bill any more.
  String? unpaidFor(String billId) {
    final v = view(billId);
    return v != null && v.hasToPay ? _unpaid[billId] : null;
  }

  /// Keeps [answer] for [unpaidFor]. [reason] is the wallet's own text and
  /// is shown as such. With [more], later requests of a settle-up paid in
  /// several were not sent either.
  void _sayUnpaid(
    String billId,
    WalletAnswer answer, {
    String reason = '',
    bool more = false,
  }) {
    final said = displayText(reason).trim();
    _unpaid[billId] = [
      unpaidWords(answer),
      if (said.isNotEmpty) 'The wallet says: “$said”',
      if (more) 'The rest of this settle-up was not sent.',
      'What you owe is unchanged.',
    ].join(' ');
  }

  Future<String?> _settleOnce(
    String billId,
    ConnectController connect,
    String? reviewedUri,
    SplitRun? continuing,
  ) async {
    if (_settling.containsKey(billId)) {
      return 'A send from this bill is under way.';
    }
    final done = Completer<void>();
    _settling[billId] = done.future;
    try {
      // A send goes ahead when the relay cannot be read: the chain, not
      // the relay, is what it needs (SPEC §15.5).
      if (await _pullFirst(billId)) await refresh();
      return await _settleUp(billId, connect, reviewedUri, continuing);
    } on BillRefusal catch (e) {
      return e.words;
    } on protocol.SplitError catch (e) {
      return _words(e.code);
    } finally {
      _settling.remove(billId);
      done.complete();
      await refresh();
    }
  }

  Future<String?> _settleUp(
    String billId,
    ConnectController connect,
    String? reviewedUri,
    SplitRun? continuing,
  ) async {
    if (connect.phase != Phase.paired) return 'Pair a wallet first.';
    if (connect.requestRefusal case final why?) return why;
    // A swap still out pays a debt this request may carry again (§14.8).
    if (_swapSends.containsKey(billId) || await _sends.of(billId) != null) {
      return 'An earlier send from this bill is not resolved yet.';
    }
    // The request is worked out under the paired wallet's address rules; a
    // screen shown under other rules showed another request.
    _useRules(connect.wallet);
    // Everything that can refuse is asked before the bill is closed, so a
    // refused settle-up leaves the bill as it was.
    var folded = await _fold(billId);
    final first = splitz.obligationFor(_host, folded);
    if (first == null) return 'This bill has no rate.';
    var owed = first;
    if (owed.settlements.isEmpty) return 'You owe nothing on this bill.';
    // A recipient the request cannot carry is left out and stays owed; the
    // others are paid (SPEC §14.6: "one participant's unreadable payTo does
    // not stop a payment to everybody else"). The review lists who is left
    // out and why.
    final uri = owed.uri;
    if (uri == null || owed.request.payments.isEmpty) {
      final why = _whyBadAddress(owed, folded.bill);
      final names = <String, List<String>>{};
      for (final u in owed.unpayable) {
        names
            .putIfAbsent(why[u.id] ?? unpayableWords[u.reason] ?? u.reason, () => [])
            .add(folded.bill.displayNameOf(u.id, creatorId: folded.creatorId));
      }
      return [
        for (final MapEntry(key: words, value: who) in names.entries)
          'Cannot pay ${who.join(', ')}: $words.',
      ].join(' ');
    }
    // A later request of a run is sent only while the bill asks for exactly
    // the payments the person reviewed and the earlier requests left.
    final shown = continuing == null ? reviewedUri : continuing.rest;
    if (shown != null && shown != uri) {
      return 'The bill changed. Check the amounts.';
    }
    if (splitz.settleRefusal(folded) != null) {
      if (continuing != null) return 'The bill was reopened.';
      if (folded.creatorId != me) return _words(protocol.SplitCode.billNotClosed);
      await _write(billId, [
        await _signed(billId, splitz.closeFor(_host, folded)),
      ]);
      folded = await _fold(billId);
      // Read again after the close, immediately before the send.
      final now = splitz.obligationFor(_host, folded);
      if (now == null || now.uri != uri) {
        return 'The bill changed. Check the amounts.';
      }
      owed = now;
    }
    final payments = owed.request.payments;
    final groups = requestGroups(
      payments.length,
      paymentsPerRequest(connect.wallet),
    );
    final take = groups.first;
    final to = [for (final i in take) owed.request.recipients[i]];
    final carried = owed.carriedTo;
    final sent = owed.carriedZatoshi;
    final specs = [
      for (final i in take)
        reviewedPayment(
          payments[i].address,
          payments[i].zatoshi,
          payeeLabel(folded.bill, owed.request.recipients[i], creatorId: folded.creatorId),
        ),
    ];
    final note = PendingSend(
      billId: billId,
      // The note names this request: the whole obligation's URI when one
      // request carries it, else the URI of this request's payments.
      uri: groups.length == 1
          ? uri
          : protocol.renderUri([for (final i in take) payments[i]]),
      carried: {for (final r in to) r: carried[r]!},
      at: protocol.canonicalInstant(_now().toIso8601String()),
      sent: {for (final r in to) r: sent[r]!},
      rate: owed.rate,
    );
    final session = connect.sessionId;
    final run = continuing == null && groups.length == 1
        ? null
        : SplitRun(
            session: continuing?.session ?? session ?? '',
            part: (continuing?.part ?? 0) + 1,
            parts: continuing?.parts ?? groups.length,
            at: note.at,
            rest: groups.length == 1
                ? null
                : protocol.renderUri([
                    for (final g in groups.skip(1))
                      for (final i in g) payments[i],
                  ]),
          );
    try {
      await _sends.begin(note);
    } on SendInFlight {
      return 'An earlier send from this bill is not resolved yet.';
    }
    var sealed = false;
    var how = SendEnded.unresolved;
    try {
      // No note was held ([begin] refuses otherwise), so a link still stored
      // for this bill is left from a send already resolved; its copy must
      // never stand in for this send's note.
      final stale = _links[billId];
      if (stale != null) await _dropLink(billId, stale);
      if (run != null) {
        await _keepRun(billId, run);
      }
      final why = await connect.requestPayment(
        specs,
        onSealed: (id) {
          sealed = true;
          final link = SendLink(
            hexOf(id),
            note.at,
            note.uri,
            session: session,
            code: connect.requestCodeOf(id),
            note: note,
          );
          _links[billId] = link;
          final write = _linkWrites
              .then((_) => _storage.write(_linkKey(billId), link.encode()));
          _linkWrites = write.catchError((Object e) {
            error = 'Could not save the send: $e';
          });
          return write;
        },
      );
      // A refusal after the seal is a withdrawn request: no frame for it
      // exists, so it ends as refused and its link goes.
      if (why != null && sealed) {
        sealed = false;
        _links.remove(billId);
      }
      return why;
    } finally {
      // Nothing sealed, whether refused or ended by a fault before the seal:
      // no frame for it exists, so nothing can reach the wallet and the note
      // goes. Once sealed, an unresolved end keeps the note; only the
      // wallet's answer clears it.
      if (!sealed) how = SendEnded.refused;
      await _sends.end(billId, how, wrote: note);
      if (!sealed) await _endRun(billId);
    }
  }

  /// Sends the next request of [billId]'s run once the request [note] stood
  /// for was broadcast and recorded. Ends the run instead when it is
  /// finished, belongs to another note, or the paired wallet is no longer
  /// the one it was started with; and when the next request is refused,
  /// which [stoppedFor] then reports.
  Future<void> _continueRun(String billId, PendingSend note) async {
    final run = _runs[billId];
    if (run == null) return;
    final c = _connect;
    if (run.at != note.at || run.rest == null) {
      await _endRun(billId);
      return;
    }
    await _endRun(billId);
    final why = c == null || c.phase != Phase.paired || c.sessionId != run.session
        ? 'The wallet it was started with is no longer paired.'
        : await _settleOnce(billId, c, null, run);
    if (why != null) {
      _stopped[billId] =
          'The rest of this settle-up was not sent: $why Settle up again '
          'to pay who is still owed.';
    }
  }

  Future<void> _keepRun(String billId, SplitRun run) async {
    _runs[billId] = run;
    await _storage.write(_runKey(billId), run.encode());
  }

  /// Forgets [billId]'s run: nothing more of it is sent.
  Future<void> _endRun(String billId) async {
    if (_runs.remove(billId) == null) return;
    await _storage.delete(_runKey(billId));
  }

  /// The wallet's answer to a request (ConnectController.onResult). May be
  /// called more than once for one result.
  ///
  /// Broadcast records one payment per recipient of the request under the
  /// transaction id (§10.5: a claim until the payee confirms), clears the
  /// note, and sends the next request of a settle-up paid in several
  /// ([settleUp]).
  /// Declined and not built clear the note and record nothing, so the debt
  /// stays owed, unless the wallet named a transaction for the request
  /// before ([_holdContradicted]). Built, not sent records nothing and keeps
  /// the note: that transaction may still land (§14.3). The answer is kept on
  /// the link either way, with the built transaction's id when the wallet gave one,
  /// so a restart reads it.
  Future<void> onResult(PaymentResult result) async {
    await _keepDirectState(result.requestId);
    final found = await _linkFor(hexOf(result.requestId));
    if (found == null) return;
    final (billId, link, note) = found;
    final ours = note != null;
    switch (result.status) {
      case ResultStatus.broadcast:
        if (ours) {
          await _recordAndClear(
            billId,
            link,
            note,
            hexOf(result.txid),
            // A person who cancelled this request asked for no further one.
            next: !(_connect?.cancelling(result.requestId) ?? false),
          );
        } else {
          await _dropLink(billId, link);
        }
      case ResultStatus.declined:
      case ResultStatus.notBuilt:
        if (ours && link.txid != null) {
          await _holdContradicted(billId, link);
        } else if (ours) {
          await _clearNote(
            billId,
            link,
            note,
            result.status == ResultStatus.declined
                ? WalletAnswer.declined
                : WalletAnswer.notBuilt,
            reason: result.reason,
          );
        } else {
          await _dropLink(billId, link);
        }
      case ResultStatus.builtUnsent:
        if (ours) {
          await _keepLink(
            billId,
            link.answered(
              WalletAnswer.builtUnsent,
              txid: _nonZero(result.txid) ? hexOf(result.txid) : null,
            ),
          );
        } else {
          await _dropLink(billId, link);
        }
    }
    await refresh();
  }

  /// The bill, link and note for the request [requestHex], once every link
  /// write and settle-up for it has finished; null for a request no link
  /// names. The note is the one the request carries ([SendLink.carries]):
  /// the link's copy when the bill's note will not read, and null when the
  /// bill holds no note for this request.
  Future<(String, SendLink, PendingSend?)?> _linkFor(String requestHex) async {
    await _linkWrites;
    final billId = _links.entries
        .where((e) => e.value.requestId == requestHex)
        .firstOrNull
        ?.key;
    if (billId == null) return null;
    await _settling[billId];
    final link = _links[billId];
    if (link == null || link.requestId != requestHex) return null;
    return (billId, link, link.carries(await _sends.of(billId)));
  }

  static bool _nonZero(Uint8List b) => b.any((x) => x != 0);

  /// Records [note]'s send as the transaction [txid] (§10.5), clears the
  /// note and forgets [link]. The records are merged before the note goes.
  /// With [next], the next request of the bill's run is sent; otherwise the
  /// run ends here.
  Future<void> _recordAndClear(
    String billId,
    SendLink link,
    PendingSend note,
    String txid, {
    bool next = false,
  }) async {
    final why = await _unrecordable(() async {
      final (log, answered) = await _verifiedLog(billId);
      final records = await _sends.recordsFor(_host, log, note, txid);
      answered();
      await _store.merge(billId, records);
    });
    if (why != null) {
      // Held with its transaction: asked about again, and recorded then.
      await _keepLink(billId, link.answered(WalletAnswer.builtUnsent, txid: txid));
      _heard[billId] = 'Your wallet sent this payment, but the bill does not '
          'take its record: $why Don\'t pay this again.';
      return;
    }
    await _rememberSent(txid, link.session);
    await _sends.resolve(billId, seen: note);
    _heard.remove(billId);
    await _dropLink(billId, link);
    if (next) {
      await _continueRun(billId, note);
    } else {
      await _endRun(billId);
    }
  }

  /// Clears [note] on the wallet's [answer] that nothing from it can land,
  /// keeping the answer on [link] first: a note that cannot be removed now
  /// is cleared later by [clearInterrupted] on that answer.
  Future<void> _clearNote(
    String billId,
    SendLink link,
    PendingSend note,
    WalletAnswer answer, {
    String reason = '',
  }) async {
    await _keepLink(billId, link.answered(answer));
    await _sends.resolve(billId, seen: note);
    _heard.remove(billId);
    final run = _runs[billId];
    _sayUnpaid(
      billId,
      answer,
      reason: reason,
      more: run != null && run.at == note.at && run.rest != null,
    );
    await _dropLink(billId, link);
    await _endRun(billId);
  }

  /// Holds [link]'s send as built, not sent, when the wallet answers that it
  /// was declined, not built or never received after naming a transaction for
  /// it: that transaction may still land, so the payment is not asked for
  /// again (CONNECT §6.4). The transaction is asked about; expired, or absent
  /// from the wallet's history, clears the send ([onTxStatus]).
  Future<void> _holdContradicted(String billId, SendLink link) async {
    final kept = link.answered(WalletAnswer.builtUnsent);
    await _keepLink(billId, kept);
    _heard[billId] = contradictedWords;
    await _askBuilt(kept);
  }

  /// Asks the paired wallet where the built transaction [link] names stands,
  /// when the request went out over the pairing held now.
  Future<void> _askBuilt(SendLink link) async {
    final c = _connect;
    if (link.txid != null && c != null && link.sentOver(c.sessionId)) {
      await c.queryTxStatus([bytesOfHex(link.txid!)]);
    }
  }

  Future<void> _rememberSent(String txid, String? session) async {
    final id = splitz.txidKey(txid);
    if (session == null) return;
    _sentIn[id] = session;
    await _storage.write('$_sentPrefix$id', session);
  }

  /// The wallet's answer to a RequestStatusQuery (CONNECT §6.4), arrived over
  /// the pairing [sessionId]. May be called more than once for one answer.
  ///
  /// Read only for a request sent over that same pairing: "A request sent in
  /// an earlier session … A MUST NOT ask about it in a later session or read
  /// any answer there as 1, 2 or 6" (CONNECT §6.4). Then, for the note the
  /// request carries (SPEC §14.3):
  ///
  /// - broadcast or mined: it reached the network; recorded under its txid
  ///   and the note cleared, as a broadcast result is;
  /// - declined, not built, or unknown: nothing was signed, or the wallet
  ///   never received the request and now never will (§6.4 state 6); the
  ///   note is cleared, unless the wallet named a transaction for the
  ///   request before ([_holdContradicted]);
  /// - expired: "expired … it can no longer land" (SPEC §14.3); cleared,
  ///   as `namedSendRefusal` answers for an expired transaction;
  /// - built, not sent: kept, with the txid when given, and that
  ///   transaction is asked about ([onTxStatus] decides);
  /// - waiting: nothing changes.
  Future<void> onRequestStatus(
    RequestStatusAnswer answer,
    String sessionId,
  ) async {
    await _keepDirectState(answer.requestId);
    final swap = _swapSendFor(hexOf(answer.requestId));
    if (swap != null) {
      await _onSwapStatus(swap.$1, swap.$2, answer, sessionId);
      return;
    }
    final found = await _linkFor(hexOf(answer.requestId));
    if (found == null) return;
    final (billId, link, note) = found;
    if (!link.sentOver(sessionId)) return;
    if (note == null || !link.names(note)) return;
    final txid = _nonZero(answer.txid) ? hexOf(answer.txid) : null;
    switch (answer.state) {
      case RequestState.broadcast:
      case RequestState.mined:
        if (txid == null) return;
        await _recordAndClear(billId, link, note, txid);
      case RequestState.declined ||
            RequestState.notBuilt ||
            RequestState.unknown
          when link.txid != null:
        await _holdContradicted(billId, link);
      case RequestState.declined:
        await _clearNote(billId, link, note, WalletAnswer.declined);
      case RequestState.notBuilt:
        await _clearNote(billId, link, note, WalletAnswer.notBuilt);
      case RequestState.unknown:
        await _clearNote(billId, link, note, WalletAnswer.unknown);
      case RequestState.expired:
        if (txid == null) return;
        if (namedSendRefusal(
              note.sentAs(txid),
              state: TransactionState.expired,
            ) ==
            null) {
          await _clearNote(billId, link, note, WalletAnswer.expired);
        }
      case RequestState.builtUnsent:
        final kept = link.answered(WalletAnswer.builtUnsent, txid: txid);
        await _keepLink(billId, kept);
        _heard[billId] =
            'The wallet says it built this payment and has not sent it.';
        await _askBuilt(kept);
      case RequestState.waiting:
        return; // not decided: the note stands (CONNECT §6.7)
    }
    await refresh();
  }

  /// A request status answer (CONNECT §6.4) for a held swap send, read only
  /// over the pairing it went out over. Broadcast or mined records it when
  /// this answer or an earlier one names its deposit (SWAP §2: a wallet with
  /// `lifecycle` repeats what its result said); without the deposit there is no
  /// reference to record, so it stays held for a person. Declined, not
  /// built and unknown clear it, unless the wallet named its transaction
  /// before (CONNECT §6.4): it is then held until the person, having checked
  /// their wallet, clears it ([swapSendClearable]). Expired clears it; built,
  /// not sent keeps it, and waiting changes nothing.
  Future<void> _onSwapStatus(
    String billId,
    SwapSend send,
    RequestStatusAnswer answer,
    String sessionId,
  ) async {
    if (send.session == null || send.session != sessionId) return;
    final named = send
        .named(
          _nonZero(answer.txid) ? hexOf(answer.txid) : null,
          answer: answer.state == RequestState.builtUnsent ? WalletAnswer.builtUnsent : null,
        )
        .detailed(answer.swap);
    switch (answer.state) {
      case RequestState.broadcast:
      case RequestState.mined:
        if (named.paymentReference != null && named.depositAddress != null) {
          await _recordSwapSend(named);
        } else {
          await _keepSwapSend(named);
          _swapLost.add(send.requestId!);
          _heard[billId] = 'The wallet says it sent this swap\'s deposit but '
              'its answer, with where the deposit went, was lost. Check the '
              'swap in your wallet.';
        }
      case RequestState.declined ||
            RequestState.notBuilt ||
            RequestState.unknown
          when send.txid != null:
        _swapLost.add(send.requestId!);
        _heard[billId] = contradictedWords;
      case RequestState.declined:
      case RequestState.notBuilt:
      case RequestState.unknown:
      case RequestState.expired:
        await _dropSwapSend(billId);
        _heard.remove(billId);
        _sayUnpaid(billId, switch (answer.state) {
          RequestState.declined => WalletAnswer.declined,
          RequestState.notBuilt => WalletAnswer.notBuilt,
          RequestState.expired => WalletAnswer.expired,
          _ => WalletAnswer.unknown,
        });
      // The wallet said before that it sent this one.
      case RequestState.builtUnsent when send.refused != null:
        return;
      case RequestState.builtUnsent:
        await _keepSwapSend(named);
        _swapLost.remove(send.requestId);
        _heard[billId] = named.builtWords;
      case RequestState.waiting:
        return;
    }
    await refresh();
  }

  /// The wallet's answer to a TxStatusQuery (CONNECT §6.5), arrived over the
  /// pairing [sessionId]. Each entry is kept for the screens that ask
  /// ([arrivalWords], [withdrawalRefusal]); and a held send whose built
  /// transaction it names, sent over that same pairing, is decided by
  /// splitz_host's `namedSendRefusal` (SPEC §14.3): mined is recorded,
  /// expired or absent from a history the wallet read is cleared, waiting
  /// or unread is kept.
  Future<void> onTxStatus(TxStatusAnswer answer, String sessionId) async {
    final now = _clock();
    for (final e in answer.entries) {
      _txSeen[hexOf(e.txid)] = TxSeen(e, sessionId, now);
    }
    await _linkWrites;
    for (final e in answer.entries) {
      final txid = hexOf(e.txid);
      final billId = _links.entries
          .where((l) => l.value.txid == txid)
          .firstOrNull
          ?.key;
      if (billId == null) continue;
      await _settling[billId];
      final link = _links[billId];
      if (link == null || link.txid != txid || !link.sentOver(sessionId)) {
        continue;
      }
      final note = link.carries(await _sends.of(billId));
      if (note == null) continue;
      final refusal = namedSendRefusal(
        note.sentAs(txid),
        state: transactionStateOf(e.state),
      );
      switch (refusal) {
        case null:
          await _clearNote(billId, link, note, WalletAnswer.expired);
        case NamedSendRefusal.mined:
          await _recordAndClear(billId, link, note, txid);
        case NamedSendRefusal.waiting:
          _heard[billId] =
              'The wallet holds the transaction and may still send it.';
        case NamedSendRefusal.unread:
          _heard[billId] =
              'The wallet could not read its history; asked again later.';
      }
    }
    notifyListeners();
    await refresh();
  }

  /// What the wallet last said about [billId]'s held send, or null.
  String? heardFor(String billId) => _heard[billId];

  /// The built transaction [billId]'s held send names, when the wallet gave
  /// one: 64 hex digits.
  String? heldTxid(String billId) {
    final note = view(billId)?.pending;
    final link = _links[billId];
    return note != null && link != null && link.names(note) ? link.txid : null;
  }

  /// Whether the wallet may be asked about [billId]'s send: it is held
  /// (interrupted or built-not-sent), its request is known, it went out over
  /// the pairing [connect] holds now (CONNECT §6.4), and that wallet
  /// declared `queries`.
  bool canAsk(String billId, ConnectController connect) =>
      _askRefusal(billId, connect) == null;

  String? _askRefusal(String billId, ConnectController connect) {
    final status = statusOf(billId, connect);
    if (status != SendStatus.interrupted && status != SendStatus.builtUnsent) {
      return status == SendStatus.none
          ? 'Nothing from this bill is waiting.'
          : 'The wallet has not answered yet.';
    }
    final note = view(billId)?.pending;
    final link = _links[billId];
    if (note == null || link == null || !link.names(note)) {
      return 'This send was not tied to a request the wallet can be asked about.';
    }
    if (!link.sentOver(connect.sessionId)) {
      return 'This send went out over an earlier pairing; that wallet cannot '
          'be asked about it from here.';
    }
    if (_neverSent(link, connect)) {
      return 'This send never reached your wallet: the app stopped before '
          'sending it. Clear it and pay again.';
    }
    if (!connect.answersQueries) {
      return 'This wallet does not answer status questions.';
    }
    return null;
  }

  /// Whether [link]'s request, sealed over the pairing [connect] holds now
  /// and not answered, is one that pairing's session never sent: it was
  /// sealed by a session state that was not saved before the app stopped
  /// (CONNECT §3). A frame leaves only after a save that holds it
  /// (`ConnectController._flushOutbox`), so no wallet received it and no
  /// answer can come.
  static bool _neverSent(SendLink link, ConnectController? connect) =>
      connect != null &&
      link.answer == null &&
      link.sentOver(connect.sessionId) &&
      connect.sentRequest(bytesOfHex(link.requestId)) == false;

  /// Whether [billId]'s held send is one the paired session never sent
  /// ([_neverSent]), which [clearInterrupted] clears without a wallet
  /// answer.
  bool neverSent(String billId) {
    final note = view(billId)?.pending;
    final link = _links[billId];
    return note != null &&
        link != null &&
        link.names(note) &&
        !_settling.containsKey(billId) &&
        _neverSent(link, _connect);
  }

  /// Asks the wallet what became of [billId]'s held send: a RequestStatusQuery
  /// for its request and, when the wallet named the built transaction, a
  /// TxStatusQuery for it. Returns words for a refusal, or null when asked.
  Future<String?> checkWithWallet(
    String billId,
    ConnectController connect,
  ) async {
    final why = _askRefusal(billId, connect);
    if (why != null) return why;
    final link = _links[billId]!;
    final r = await connect.queryRequestStatus(bytesOfHex(link.requestId));
    if (r != null) return r;
    if (link.txid != null) {
      return connect.queryTxStatus([bytesOfHex(link.txid!)]);
    }
    return null;
  }

  /// Asks about every held send [canAsk] admits, each at most [maxAsks]
  /// times in this run.
  Future<void> askHeld(ConnectController connect) async {
    for (final e in _swapSends.entries.toList()) {
      final s = e.value;
      if (s == null || s.requestId == null || s.session != connect.sessionId) continue;
      // Only a deposit the wallet said it built and has not sent: asking
      // about a request still on its way would have it answered unknown,
      // and then refused when it arrives (CONNECT §6.4 state 6).
      if (!connect.answersQueries || s.answer != WalletAnswer.builtUnsent || s.refused != null) continue;
      final n = _asks[s.requestId!] ?? 0;
      if (n >= maxAsks) continue;
      _asks[s.requestId!] = n + 1;
      await checkSwapWithWallet(e.key, connect);
    }
    for (final v in bills) {
      if (v.pending == null || !canAsk(v.id, connect)) continue;
      final key = _links[v.id]!.requestId;
      final n = _asks[key] ?? 0;
      if (n >= maxAsks) continue;
      _asks[key] = n + 1;
      await checkWithWallet(v.id, connect);
    }
  }

  /// Asks about held sends now and every [askEvery] after.
  void startAsking(ConnectController connect) {
    _askTimer?.cancel();
    unawaited(askHeld(connect));
    _askTimer = Timer.periodic(askEvery, (_) => askHeld(connect));
  }

  /// Stops [startAsking]'s timer.
  void stopAsking() {
    _askTimer?.cancel();
    _askTimer = null;
  }

  // ------------------------------------------------------------ bill sync

  SplitsKeys get _keys => SplitsKeys(store: _secrets);

  Timer? _syncTimer;
  Future<void>? _syncing;

  /// When the last tick reached the relay for every shared bill, or null.
  DateTime? lastSync;

  /// Why the last tick or push did not reach the relay, or null.
  String? syncError;

  /// Whether [billId] holds a key, and so is synced; null when the
  /// keychain refuses to say, as it does while the phone is locked.
  Future<bool?> _shared(String billId) async {
    try {
      final k = await _keys.readBillKey(billId);
      return k != null && k.isNotEmpty;
    } on StateError {
      return null;
    }
  }

  static const _locked = 'Bills sync once the phone is unlocked.';

  /// How far each bill's channel has been read on [relay], so a sync reads
  /// only what arrived since the last (SPEC §15.5).
  final _cursors = SyncCursors();

  SplitsSync _syncOf(SplitsRelay r) =>
      SplitsSync(store: _store, keys: _keys, relay: r, cursors: _cursors);

  /// Syncs now and every [relaySyncSeconds] after, whatever is on screen
  /// (SPEC §15.5). Nothing runs without a [relay]. A timer tick pulls the
  /// shared bills in random order with a random pause before each
  /// ([_spreadPause]), so the relay does not see a device's bills fetched
  /// together; each also travels on a circuit of its own (`chooseBillRelay`).
  /// Pushes follow the pulls, as §15.5 orders them.
  void startSync() {
    if (relay == null) return;
    _syncTimer?.cancel();
    unawaited(syncAll());
    _syncTimer = Timer.periodic(const Duration(seconds: relaySyncSeconds), (_) => syncSpread());
  }

  /// [startSync]'s timer tick: [syncAll] with the pulls in random order and a
  /// random pause before each ([_spreadPause]). A tick already running is
  /// joined.
  Future<void> syncSpread() =>
      _syncing ??= _syncAll(spread: true).whenComplete(() => _syncing = null);

  /// The pause before one bill of a spread tick: up to half the sync interval
  /// shared among [bills], so a tick ends before the next one is due. Once
  /// [pushAll] completes the tick's [_hurry], this and every later pause of
  /// the tick end at once.
  Future<void> _spreadPause(int bills) {
    final share = relaySyncSeconds * 1000 ~/ 2 ~/ bills;
    return Future.any([_pause(Duration(milliseconds: _random.nextInt(share + 1))), _hurry!.future]);
  }

  /// Stops [startSync]'s timer.
  void stopSync() {
    _syncTimer?.cancel();
    _syncTimer = null;
  }

  /// One tick (SPEC §15.5): pulls every shared bill, then pushes each,
  /// leaving out what its pull showed the channel holds. A tick already
  /// running is joined, not repeated.
  Future<void> syncAll() => _syncing ??= _syncAll().whenComplete(() => _syncing = null);

  Future<void> _syncAll({bool spread = false}) async {
    final r = relay;
    if (r == null) return;
    final sync = _syncOf(r);
    final held = <String, Set<String>>{};
    String? failed;
    final ids = <String>[];
    for (final id in await _store.billIds()) {
      final shared = await _shared(id);
      if (shared == null) failed ??= _locked;
      if (shared == true) ids.add(id);
    }
    if (spread) {
      ids.shuffle(_random);
      _hurry = Completer<void>();
    }
    for (final id in ids) {
      if (spread) await _spreadPause(ids.length);
      try {
        held[id] = (await sync.pull(id)).channel;
      } on SplitsRelayException catch (e) {
        failed ??= _relayWords(e);
      } on SplitsSyncException catch (e) {
        failed ??= _syncWords(e);
      }
    }
    // Before the pushes, so a record a bill takes again goes out with them.
    await _recordRefused();
    for (final MapEntry(key: id, value: channel) in held.entries) {
      try {
        await sync.push(id, held: channel);
      } on SplitsRelayException catch (e) {
        failed ??= _relayWords(e);
      } on SplitsSyncException catch (e) {
        failed ??= _syncWords(e);
      }
    }
    syncError = failed;
    if (failed == null) lastSync = _clock();
    await refresh();
  }

  /// Pushes every shared bill, as the app leaves the foreground (SPEC
  /// §15.5), so a write made just before is not left for a tick that may
  /// not come.
  Future<void> pushAll() async {
    final r = relay;
    if (r == null) return;
    final hurry = _hurry;
    if (hurry != null && !hurry.isCompleted) hurry.complete();
    await _syncing;
    final sync = _syncOf(r);
    for (final id in await _store.billIds()) {
      final shared = await _shared(id);
      if (shared == null) syncError = _locked;
      if (shared != true) continue;
      try {
        await sync.push(id);
      } on SplitsRelayException catch (e) {
        syncError = _relayWords(e);
      } on SplitsSyncException catch (e) {
        syncError = _syncWords(e);
      }
    }
    notifyListeners();
  }

  /// Pulls [billId] before a write that moves money (SPEC §15.5, "Pull
  /// before a write that moves money"). True when the bill was read from
  /// the relay, or is not synced at all; false, with [syncError] set, when
  /// the relay could not be read.
  Future<bool> _pullFirst(String billId) async {
    final r = relay;
    if (r == null) return true;
    final shared = await _shared(billId);
    if (shared == false) return true;
    if (shared == null) {
      syncError = _locked;
      return false;
    }
    try {
      await _syncOf(r).pull(billId);
      return true;
    } on SplitsRelayException catch (e) {
      syncError = _relayWords(e);
    } on SplitsSyncException catch (e) {
      syncError = _syncWords(e);
    }
    return false;
  }

  /// What [billId] is shared as (SPEC §11): its [invite] (§11.1), and
  /// the whole bill as one scan (`splitz1:`, §11.2) when it fits the cap.
  /// An invite brings the bill only through [relay], so without one a bill
  /// past the cap is refused. The bill's key is made on the first share,
  /// and from then on the bill is synced. An invite is a bearer
  /// credential: whoever sees it holds the bill's key for good (§11.1).
  Future<({String invite, String? whole})> shareBill(String billId) => _guard(() async {
    final folded = await _fold(billId);
    final log = splitz.BillLog(_host, entries: await _store.read(billId), billId: billId);
    if (relay == null &&
        splitz.shareableBill(log: log, key: _keys.generateKey(), bill: folded.bill) == null) {
      throw const BillRefusal(
          'This bill has outgrown one scan, and this build syncs through no relay.');
    }
    final key = await _keys.ensureBillKey(billId);
    return (
      invite: splitz.inviteFor(bill: folded.bill, key: key),
      whole: splitz.shareableBill(log: log, key: key, bill: folded.bill),
    );
  });

  /// Joins the bill [text] carries, a `splitz1:` scan or an invite, as
  /// [myName], paid at [payTo] when one is given. Returns the bill id.
  ///
  /// `payTo` is optional (§9.1): somebody who joins without one is shown to
  /// the others as having no address on the bill, and sets how they are paid
  /// later ([setPayout]). One that is given is checked as any address typed
  /// here is.
  ///
  /// The key is stored first (a different key already held for the bill is
  /// refused, §9.4); an invite then needs [relay] to bring the bill. The
  /// join is written signed, with this device's identity key, unless the
  /// fold already binds this device's id (`joinedAsMe`): a record under
  /// this id that nobody signed does not make this device joined, and the
  /// signed join sets it aside (§10.7).
  Future<String> joinScanned(
    String text, {
    required String myName,
    String payTo = '',
    bool public = false,
  }) => _guard(() async {
    final name = myName.trim();
    if (name.isEmpty) throw const BillRefusal('Say what you are called.');
    final address = payTo.trim().isEmpty
        ? null
        : _enteredPayout(
            protocol.Payout(type: 'zec', address: payTo),
            public: public,
          ).address;
    final (billId, key, entries) = switch (splitz.readScan(text)) {
      splitz.ScanRefused(:final code) => throw BillRefusal(_words(code)),
      splitz.ScannedInvite(:final invite) =>
        (invite.billId, invite.key, const <Map<String, dynamic>>[]),
      splitz.ScannedBill(invite: final invite?, :final entries) =>
        (invite.billId, invite.key, entries),
      splitz.ScannedBill() => throw const BillRefusal(
          'That code is an answer to a bill, not an invite to one.'),
    };
    final r = relay;
    if (entries.isEmpty && r == null) {
      throw const BillRefusal(
          'This invite brings the bill only through a relay, and this build '
          'syncs through none.');
    }
    // A bill new to this device is stored only once the join succeeds: on
    // any refusal from here its key and its entries are taken back, so a
    // code that does not carry a whole bill leaves nothing that would turn
    // the real invite away (APP.md §10, SPEC §9.4).
    final fresh = (await _store.read(billId)).isEmpty;
    try {
      await _keys.storeBillKey(billId, key);
    } on BillKeyConflict {
      throw const BillRefusal('This device holds another key for that bill.');
    } on ArgumentError {
      throw BillRefusal(_words(protocol.SplitCode.inviteMissingKey));
    }
    try {
      await _joinStored(billId, entries, r, name, address);
    } catch (_) {
      if (fresh) {
        await _store.forget(billId);
        _scanned.remove(billId);
        await _storage.delete(_scannedKey(billId));
        await _keys.forgetBillIfStill(billId, key);
      }
      rethrow;
    }
    await refresh();
    return billId;
  });

  Future<void> _joinStored(
    String billId,
    List<Map<String, dynamic>> entries,
    SplitsRelay? r,
    String name,
    String? payTo,
  ) async {
    if (entries.isNotEmpty) {
      await _store.merge(billId, entries);
      final ids = {for (final e in entries) if (e['id'] is String) e['id'] as String};
      _scanned[billId] = ids;
      await _storage.write(_scannedKey(billId), jsonEncode(ids.toList()..sort()));
    }
    var unopenable = 0;
    if (r != null) {
      try {
        unopenable = (await _syncOf(r).pull(billId)).unopenable;
      } on SplitsRelayException catch (e) {
        if (entries.isEmpty) throw BillRefusal(_relayWords(e));
      } on SplitsSyncException catch (e) {
        throw BillRefusal(_syncWords(e));
      }
    }
    if ((await _store.read(billId)).isEmpty) {
      throw BillRefusal(unopenable > 0
          ? 'That code\'s key does not open the bill on the relay. Ask for a new code.'
          : 'The bill is not on the relay yet. Ask for it to be shared again.');
    }
    final folded = await _fold(billId);
    if (!joinedAsMe(folded, me)) {
      final identity = await _signer.publicKeyFromSeed(_seed!);
      await _write(billId, [
        await _signed(
          billId,
          splitz.joinBill(
              host: _host, name: name, payTo: payTo, identityKey: identity),
        ),
      ]);
    }
  }

  /// What merging [from], a name the creator added, into [into], who joined
  /// as themselves, would write (SPEC §14.11 `planMerge`): every expense
  /// naming [from] restated naming [into], then [from]'s joins withdrawn.
  /// Only the creator's merge is complete; one naming a person who joined
  /// with a key of their own is refused.
  Future<RemovalPlan> mergePlan(String billId, {required String from, required String into}) =>
      _guard(() async {
        final folded = await _fold(billId);
        return planMerge(
          folded: folded,
          creatorId: folded.creatorId,
          log: await _store.read(billId),
          from: from,
          into: into,
          me: me,
        );
      });

  /// Writes the merge the person reviewed as [reviewed], in one write, only
  /// while the bill still plans exactly that (`RemovalPlan.sameAs`) and
  /// nothing holds it back (§14.11, §10.8).
  Future<void> merge(
    String billId, {
    required String from,
    required String into,
    required RemovalPlan reviewed,
  }) => _guard(() async {
    final plan = await mergePlan(billId, from: from, into: into);
    if (!plan.sameAs(reviewed)) {
      throw const BillRefusal('The bill changed. Check the merge again.');
    }
    if (!plan.mayWithdrawJoins) {
      throw const BillRefusal('Only the person who created the bill can merge names.');
    }
    if (plan.blockers.isNotEmpty) {
      throw BillRefusal(mergeBlockWords(plan.blockers.first));
    }
    await _write(billId, [
      for (final e in removalEntries(host: _host, plan: plan)) await _signed(billId, e),
    ]);
    await refresh();
  });

  /// [name]'s share of the bill moving by [minor] units of [currency]
  /// (`RemovalPlan.shareChanges`), in words.
  static String shareChangeWords(String name, int minor, String currency) => minor < 0
      ? '$name: share down by ${fiatText(-minor, currency)}'
      : '$name: share up by ${fiatText(minor, currency)}';

  /// Why [b] holds a merge back, in words.
  static String mergeBlockWords(RemovalBlocker b) {
    final shown = displayText(b.description);
    final what = shown.isEmpty ? 'an expense' : '"$shown"';
    return switch (b.block) {
      RemovalBlock.unapplied => 'The bill does not apply $what, which names them.',
      RemovalBlock.paidFor => 'They paid for $what.',
      RemovalBlock.addedByAnother => 'Somebody else added $what; only they can change it.',
      RemovalBlock.splitByHand => '$what is split by hand; edit it first.',
      RemovalBlock.payment => b.fromThem
          ? 'A payment from them is on the bill.'
          : 'A payment to them is on the bill.',
      RemovalBlock.confirmation => 'They confirmed a payment on the bill.',
    };
  }

  /// Entry ids of the whole-bill scan each bill was joined from, as stored
  /// under [_scannedPrefix], so the answer can be shown again later.
  final Map<String, Set<String>> _scanned = {};
  static const _scannedPrefix = 'scanned_from/';
  String _scannedKey(String billId) => '$_scannedPrefix${Uri.encodeComponent(billId)}';

  /// Whether [billId] was joined from a whole-bill scan, so [answerFor] may
  /// have an answer to show whoever shared it.
  bool joinedByScan(String billId) => _scanned.containsKey(billId);

  /// The answer to show whoever shared [billId] by a whole-bill scan: the
  /// entries their device has not seen, this device's join among them, as
  /// a `splitzd1:` code (SPEC §11.2, §14.5). Null when the bill was not
  /// joined from a scan, or they hold everything. Refused when the
  /// answer outgrows one scan.
  Future<String?> answerFor(String billId) => _guard(() async {
    final theyHave = _scanned[billId];
    if (theyHave == null) return null;
    final log = splitz.BillLog(_host, entries: await _store.read(billId), billId: billId);
    return switch (splitz.deltaFor(log: log, theyHave: theyHave)) {
      protocol.NothingMissing() => null,
      protocol.DeltaSquare(:final uri) => uri,
      _ => throw const BillRefusal('The answer has outgrown one scan; it needs a relay.'),
    };
  });

  /// Takes a joiner's answer (`splitzd1:`, SPEC §11.2) into [billId], a
  /// bill this device holds a key for. Its entries are merged as a pull's
  /// are; the fold decides what each may say (§10.7).
  Future<void> takeAnswer(String billId, String text) => _guard(() async {
    if (await _shared(billId) != true) {
      throw const BillRefusal('Share this bill before taking an answer to it.');
    }
    final entries = switch (splitz.readScan(text)) {
      splitz.ScanRefused(:final code) => throw BillRefusal(_words(code)),
      splitz.ScannedBill(invite: null, :final entries) => entries,
      _ => throw const BillRefusal('That code is not an answer to a bill.'),
    };
    // An answer names no bill (§11.2), but a signed join does: its signature
    // covers the bill id (§10.6). Folded into this bill, each signed join in
    // the answer must bind its participant, or the answer is another bill's.
    final tentative = await foldVerified(
      _wallet,
      [...await _store.read(billId), ...entries],
      billId: billId,
      signer: _signer,
      seed: _seed,
    );
    for (final e in entries) {
      final who = e['kind'] == 'joinBill' ? e['participant'] : null;
      if (who is Map && who['identityKey'] != null &&
          !tentative.identities.bound.containsKey(who['id'])) {
        throw const BillRefusal('That answer is for another bill.');
      }
    }
    await _store.merge(billId, entries);
    await refresh();
  });

  static String _relayWords(SplitsRelayException e) => e.isTransient
      ? 'Could not reach the bill relay (${e.message}). Bills sync again '
            'in $relaySyncSeconds seconds.'
      : 'The bill relay refused: ${e.message}.';

  String _syncWords(SplitsSyncException e) => switch (e.kind) {
    SyncFailure.keyLocked => _locked,
    SyncFailure.noKey || SyncFailure.forgotten => 'A bill was removed while it synced.',
    SyncFailure.foreignKey => e.code == null ? e.message : _words(e.code!),
  };

  @override
  void dispose() {
    _syncTimer?.cancel();
    _askTimer?.cancel();
    prices?.removeListener(_pricesChanged);
    super.dispose();
  }

  // ------------------------------------------------- the payee's wallet

  /// Asks the paired wallet where the transaction a payment record names
  /// stands in its history (CONNECT §6.5). Words for a refusal, or null.
  Future<String?> askAboutPayment(
    String billId,
    String paymentId,
    ConnectController connect,
  ) async {
    final p = view(billId)?.payments.where((x) => x.id == paymentId).firstOrNull;
    final ref = p?.reference == null ? null : splitz.txidKey(p!.reference!);
    if (p == null || p.method != 'shieldedZec' || ref == null ||
        !_txidShape.hasMatch(ref)) {
      return 'This payment names no transaction to look for.';
    }
    if (!connect.answersQueries) {
      return 'This wallet does not answer status questions.';
    }
    return connect.queryTxStatus([bytesOfHex(ref)]);
  }

  /// The latest answer about [txid] from the pairing [connect] holds now.
  TxSeen? _seenNow(String txid, ConnectController connect) {
    final seen = _txSeen[splitz.txidKey(txid)];
    return seen != null && seen.session == connect.sessionId ? seen : null;
  }

  /// Said beside [line] when another payment on this device, confirmed or
  /// not, names the transaction or swap its record names: one on another bill
  /// of this device, or one to the same person on [v]. Null when none does. A
  /// record on [v] to somebody else is not said: one settle-up pays everyone
  /// on a bill in one transaction.
  String? sharedReferenceWords(BillView v, PayeeLine line) {
    final p = line.payment;
    final ref = _namedBy(p);
    if (ref == null) return null;
    final here = v.payments.any((o) => o.id != p.id && o.to == p.to && _namedBy(o) == ref);
    final elsewhere = [
      for (final b in bills)
        if (b.id != v.id && b.payments.any((o) => _namedBy(o) == ref))
          '"${displayText(b.bill.name).isEmpty ? 'Bill' : displayText(b.bill.name)}"',
    ];
    if (!here && elsewhere.isEmpty) return null;
    final where = [
      if (here) 'this bill',
      if (elsewhere.isNotEmpty)
        '${elsewhere.length == 1 ? 'another bill' : 'other bills'}, ${_listed(elsewhere)}',
    ].join(' and on ');
    final what = p.method == swapMethod ? 'swap' : 'transaction';
    return 'Another payment names this $what too: on $where. Confirm this '
        'one only if the $what paid for it as well.';
  }

  /// The transaction or swap [p] names, as §14.7 compares it; null when it
  /// names none, and for cash, whose reference no screen shows.
  static String? _namedBy(protocol.PaymentRecord p) {
    final ref = p.reference;
    if (ref == null || p.method == PaidHow.cash.method) return null;
    final key = splitz.txidKey(ref);
    return key.isEmpty ? null : key;
  }

  /// What this device's wallet says of the transaction [line]'s record
  /// names (SPEC §14.7), for a payment to this device's own participant:
  /// null until the wallet was asked over the current pairing. Received
  /// means mined, not expired, and `received_zat` above zero
  /// (`receivedTransactions`); a received transaction is then matched with
  /// splitz_core's `arrivalsFor` across every bill on this device. Memos
  /// are not read over zeconnect (CONNECT §8), so none decides.
  String? arrivalWords(
    BillView v,
    PayeeLine line,
    ConnectController connect,
  ) {
    final p = line.payment;
    if (line.confirmer != me) return null;
    final saw = _walletSaw(p, connect);
    if (saw == null) return null;
    final (:st, :txid, :received) = saw;
    if (received.isEmpty) {
      return switch (st.state) {
        TxState.absent => 'Your wallet has not seen this transaction.',
        TxState.unread => 'Your wallet could not read its history.',
        TxState.waiting => 'Your wallet sees this transaction, not yet mined.',
        TxState.expired => 'This transaction expired without being mined.',
        TxState.mined => 'This transaction brought nothing to your wallet.',
      };
    }
    final got =
        'Your wallet received ${zecText(st.receivedZat)} in tx $txid '
        '(mined at height ${st.height}).';
    final found = splitz.arrivalsFor([for (final b in bills) b.folded], me, received);
    bool has(List<splitz.Arrival> l) =>
        l.any((a) => a.billId == v.id && a.payment.id == p.id);
    final how = found.covering(v.id, p.id) != null
        ? 'It covers what this record states.'
        : has(found.short)
        ? 'It is less than this record, and any other naming it, states.'
        : has(found.unstated)
        ? 'This record states no ZEC to compare it with.'
        : has(found.disputed)
        ? 'Records from more than one payer name this transaction.'
        : has(found.underpriced)
        ? 'Its ZEC is worth less than 95% of what the record settles at the '
              'bill\'s rate.'
        : '';
    return how.isEmpty ? got : '$got $how';
  }

  /// The latest answer over the pairing [connect] holds now about the
  /// transaction a `shieldedZec` record [p] to this device names, with what
  /// splitz_core's `receivedTransactions` reads as received in it (mined,
  /// not expired, `received_zat` above zero; SPEC §14.7). Null for any
  /// other record, or before the wallet was asked over this pairing.
  ({TxStatus st, String txid, List<splitz.IncomingTransaction> received})? _walletSaw(
    protocol.PaymentRecord p,
    ConnectController connect,
  ) {
    final ref = p.reference;
    if (p.to != me || p.method != 'shieldedZec' || ref == null) return null;
    final seen = _seenNow(ref, connect);
    if (seen == null) return null;
    final st = seen.status;
    final txid = hexOf(st.txid);
    return (
      st: st,
      txid: txid,
      received: splitz.receivedTransactions([
        splitz.HistoryTransaction(
          txid: txid,
          minedHeight: st.state == TxState.mined ? st.height : 0,
          expiredUnmined: st.state == TxState.expired,
          balanceDelta: st.receivedZat,
        ),
      ]),
    );
  }

  /// Whether this device's wallet, over the pairing [connect] holds now,
  /// received the transaction [p] names and it covers what [p] states:
  /// `arrived` in splitz_core's `arrivalsFor` across every bill here
  /// (SPEC §14.7), the evidence a `walletReceived` confirmation states.
  bool _walletCovers(String billId, protocol.PaymentRecord p, ConnectController connect) {
    final saw = _walletSaw(p, connect);
    if (saw == null || saw.received.isEmpty) return false;
    return splitz
            .arrivalsFor([for (final b in bills) b.folded], me, saw.received)
            .covering(billId, p.id) !=
        null;
  }

  // --------------------------------------------- withdrawing my own record

  /// Why this device may not withdraw its own record [paymentId] on
  /// [billId] now, or null when it may (SPEC §14.4 last paragraph, §14.7).
  /// Decided against the bill as it folds when asked.
  ///
  /// Offered only for a `shieldedZec` record this device wrote naming a
  /// transaction, not confirmed, that went out over the pairing [connect]
  /// holds now, about which that wallet answered within [answerFreshFor];
  /// splitz_host's `ownPaymentWithdrawalRefusal` then refuses mined, waiting
  /// and unread, and admits expired or absent from a history it read.
  String? withdrawalRefusal(
    splitz.FoldedBill folded,
    protocol.PaymentRecord p,
    ConnectController connect,
  ) {
    if (folded.bill.confirmedPayments.contains(p.id)) {
      return 'A confirmed payment is not withdrawn.';
    }
    final ref = p.reference;
    if (p.from != me ||
        folded.paymentAuthors[p.id] != me ||
        p.method != 'shieldedZec' ||
        ref == null) {
      return 'Only a wallet payment you recorded can be withdrawn here.';
    }
    final sentIn = _sentIn[splitz.txidKey(ref)];
    if (sentIn == null || sentIn != connect.sessionId) {
      return 'It went out over another pairing; only that wallet can say it '
          'never left.';
    }
    final seen = _seenNow(ref, connect);
    if (seen == null || _clock().difference(seen.at) > answerFreshFor) {
      return 'Ask your wallet about it first.';
    }
    final refusal = ownPaymentWithdrawalRefusal(
      p,
      me: me,
      state: transactionStateOf(seen.status.state),
    );
    return switch (refusal) {
      null => null,
      OwnPaymentWithdrawal.mined => 'Your wallet shows it went through.',
      OwnPaymentWithdrawal.waiting =>
        'Your wallet still holds it and may send it.',
      OwnPaymentWithdrawal.unread =>
        'Your wallet could not read its history, so nothing says it never '
            'left.',
    };
  }

  /// Why this device may not withdraw its own swap record [p] on its word
  /// that the swap did not complete, or null when it may (§10.8). Only an
  /// unconfirmed `swap` record this device wrote and is the payer of. The
  /// wallet ran the swap; this device does not ask the provider.
  String? swapWithdrawalRefusal(splitz.FoldedBill folded, protocol.PaymentRecord p) {
    if (folded.bill.confirmedPayments.contains(p.id)) {
      return 'A confirmed payment is not withdrawn.';
    }
    if (p.method != swapMethod || p.from != me || folded.paymentAuthors[p.id] != me) {
      return 'Only a swap you recorded can be withdrawn here.';
    }
    return null;
  }

  /// Withdraws this device's own swap record [paymentId] (a `voidEntry`,
  /// §10.8) on the person's word that their wallet shows the swap did not
  /// complete, after [swapWithdrawalRefusal], decided against the bill as it
  /// folds after a pull, admits it. The debt is then owed again.
  Future<void> withdrawOwnSwap(String billId, String paymentId) => _guard(() async {
    if (!await _pullFirst(billId)) throw const BillRefusal(_unpulled);
    final folded = await _fold(billId);
    final p = folded.bill.payments.where((x) => x.id == paymentId).firstOrNull;
    final target = folded.paymentEntries[paymentId];
    if (p == null || target == null) {
      throw const BillRefusal('That payment is not on this bill.');
    }
    final why = swapWithdrawalRefusal(folded, p);
    if (why != null) throw BillRefusal(why);
    await _write(billId, [
      await _signed(billId, splitz.voidEntry(host: _host, targetId: target)),
    ]);
    if (_quotes.remove(paymentId) != null) await _storage.delete(_quoteKey(paymentId));
    await refresh();
  });

  /// Whether [withdrawOwnPayment] would withdraw [p] now.
  bool withdrawable(BillView v, protocol.PaymentRecord p, ConnectController c) =>
      withdrawalRefusal(v.folded, p, c) == null;

  /// Withdraws this device's own record [paymentId] (a `voidEntry`, §10.8),
  /// after [withdrawalRefusal], decided against the bill as it folds now,
  /// admits it. The debt is then offered again.
  Future<void> withdrawOwnPayment(
    String billId,
    String paymentId,
    ConnectController connect,
  ) => _guard(() async {
    if (!await _pullFirst(billId)) throw const BillRefusal(_unpulled);
    final folded = await _fold(billId);
    final p = folded.bill.payments.where((x) => x.id == paymentId).firstOrNull;
    final target = folded.paymentEntries[paymentId];
    if (p == null || target == null) {
      throw const BillRefusal('That payment is not on this bill.');
    }
    final why = withdrawalRefusal(folded, p, connect);
    if (why != null) throw BillRefusal(why);
    await _write(billId, [
      await _signed(billId, splitz.voidEntry(host: _host, targetId: target)),
    ]);
    await refresh();
  });

  /// Stores [link] for [billId] in place of the one held.
  Future<void> _keepLink(String billId, SendLink link) async {
    _links[billId] = link;
    await _storage.write(_linkKey(billId), link.encode());
  }

  /// Forgets [link]. A newer link for the same bill — a settle-up started
  /// after this one was resolved — is left alone, in memory and in storage.
  Future<void> _dropLink(String billId, SendLink link) async {
    final held = _links[billId];
    if (held != null && held != link) return;
    _links.remove(billId);
    await _storage.delete(_linkKey(billId));
  }

  /// Whether this device has a send from [billId] not yet resolved: a
  /// settle-up held for the wallet or a swap ([swapSendHeld]). Its recovery
  /// is on the settle screen, reachable while it lasts, the bill reopened or
  /// not.
  bool sendOut(String billId) =>
      _settling.containsKey(billId) ||
      _sends.underWay(billId) ||
      _swapSends.containsKey(billId) ||
      view(billId)?.pending != null;

  /// Whether a disconnect leaves something without the wallet's answer: a
  /// bill with a send out ([sendOut]) or a direct payment still open
  /// (sending, not sent or waiting).
  bool get answersAwaited =>
      {for (final v in bills) v.id, ..._swapSends.keys}.any(sendOut) ||
      directPays.any(_open);

  /// The request [billId]'s send went out as, a settle-up's or a swap's, or
  /// null when none is out or none is known.
  Uint8List? requestOf(String billId) {
    final note = view(billId)?.pending;
    final link = _links[billId];
    final id = note != null && link != null && link.names(note)
        ? link.requestId
        : _swapSends[billId]?.requestId;
    return id == null ? null : bytesOfHex(id);
  }

  /// Where [billId]'s settle-up stands, given what [connect] tracks.
  SendStatus statusOf(String billId, ConnectController connect) {
    final note = view(billId)?.pending;
    if (note == null) return SendStatus.none;
    if (_settling.containsKey(billId)) return SendStatus.waiting;
    final link = _links[billId];
    final ours = link != null && link.names(note);
    if (ours && link.answer == WalletAnswer.builtUnsent) {
      return SendStatus.builtUnsent;
    }
    if (!connect.opened) return SendStatus.waiting;
    if (!ours) return SendStatus.interrupted;
    return switch (_trackedFor(link, connect)?.state) {
      RequestPhase.sending ||
      RequestPhase.sendFailed ||
      RequestPhase.waiting => SendStatus.waiting,
      _ => SendStatus.interrupted,
    };
  }

  TrackedRequest? _trackedFor(SendLink link, ConnectController connect) =>
      connect.requests.where((r) => hexOf(r.id) == link.requestId).firstOrNull;

  /// Where the request of a [SendStatus.waiting] settle-up stands: waiting
  /// once it is at the mailbox, before that sending or not sent.
  RequestPhase waitingPhase(String billId, ConnectController connect) {
    final note = view(billId)?.pending;
    final link = _links[billId];
    if (note != null && link != null && link.names(note)) {
      final r = _trackedFor(link, connect);
      if (r != null) return r.state;
    }
    // Before the saved pairing is read nothing is tracked yet; after that, an
    // untracked request is one still being sealed.
    return connect.opened ? RequestPhase.sending : RequestPhase.waiting;
  }

  /// For an interrupted or built-not-sent send the wallet shows as sent: records it
  /// under [txid] (64 hex digits) and clears the note. Refused while the
  /// wallet may still answer: its answer decides.
  Future<void> recordInterrupted(
    String billId,
    String txid,
    ConnectController connect,
  ) => _guard(() async {
    final status = statusOf(billId, connect);
    if (status != SendStatus.interrupted && status != SendStatus.builtUnsent) {
      throw const BillRefusal('The wallet has not answered yet.');
    }
    final held = await _sends.of(billId);
    if (held == null) return;
    final link = _links[billId];
    final note = link?.carries(held) ?? held;
    final (log, answered) = await _verifiedLog(billId);
    final List<Map<String, dynamic>> records;
    try {
      records = await _sends.recordsFor(_host, log, note, txid);
      answered();
    } on Unrecordable catch (e) {
      throw BillRefusal(switch (e.reason) {
        UnrecordableReason.notATransactionId =>
          'A transaction id is 64 hex digits.',
        UnrecordableReason.detailsLost ||
        UnrecordableReason.isASwap => 'This send cannot be recorded from here.',
      });
    }
    await _store.merge(billId, records);
    if (link != null && link.names(held)) {
      await _rememberSent(txid.trim().toLowerCase(), link.session);
    }
    await _sends.resolve(billId, seen: note.damaged ? null : note);
    if (link != null) await _dropLink(billId, link);
    await _endRun(billId);
    await refresh();
  });

  /// Whether [clearInterrupted] would clear [billId]'s note: the note is
  /// still there and either the wallet said nothing from the request it
  /// names can land, or the paired session never sent that request
  /// ([neverSent]).
  bool clearable(String billId) {
    final note = view(billId)?.pending;
    final link = _links[billId];
    return note != null &&
        link != null &&
        link.names(note) &&
        ((link.answer?.noteMayGo ?? false) || neverSent(billId));
  }

  /// The wallet's answer [clearInterrupted] would clear [billId]'s note on,
  /// or null when it would not.
  WalletAnswer? clearAnswer(String billId) => clearable(billId) ? _links[billId]!.answer : null;

  /// Clears [billId]'s send note on the wallet's answer that nothing was
  /// sent: "declined" or "not built" for the request the note names, kept on
  /// its link; or when the paired session never sent that request
  /// ([neverSent]), so no frame for it exists.
  /// A person's word alone never clears a note (§14.3): this app cannot read
  /// the wallet's history to check it, so without either the only way out
  /// is [recordInterrupted] with the transaction the wallet shows.
  Future<void> clearInterrupted(String billId, ConnectController connect) =>
      _guard(() async {
        if (statusOf(billId, connect) == SendStatus.waiting) {
          throw const BillRefusal('The wallet has not answered yet.');
        }
        final held = await _sends.of(billId);
        if (held == null) return;
        final link = _links[billId];
        final note = link?.carries(held);
        if (link == null ||
            note == null ||
            !((link.answer?.noteMayGo ?? false) ||
                _neverSent(link, connect))) {
          throw const BillRefusal(
            'Only the wallet\'s answer can say nothing was sent. If your '
            'wallet shows the transaction, enter its id.',
          );
        }
        await _sends.resolve(billId, seen: note);
        _heard.remove(billId);
        await _dropLink(billId, link);
        await _endRun(billId);
        await refresh();
      });
}

/// Bills are stored and the keychain holds no identity seed for them.
class IdentityLost implements Exception {
  const IdentityLost();

  @override
  String toString() =>
      'the identity these bills were written under is missing from the '
      'keychain';
}

/// [SecretStore] that refuses every write, so an identity seed is read and
/// never drawn anew over stored bills.
class _NoNewIdentity implements SecretStore {
  _NoNewIdentity(this._inner);
  final SecretStore _inner;

  @override
  Future<String?> read(String key) => _inner.read(key);

  @override
  Future<void> write(String key, String value) async =>
      throw const IdentityLost();

  @override
  Future<void> delete(String key) => _inner.delete(key);
}
