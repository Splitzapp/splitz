/// App-side connect flow: pair with a wallet, send payment requests, read
/// results. Screens render this state; they never touch the session.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:splitz_host/splitz_host.dart' show shortForm;

import '../bills/prices.dart' show LivePrices;
import '../ffi/zeconnect_ffi.dart';
import 'mailbox.dart';
import 'payee.dart';
import 'wallet_handoff.dart';

/// A mailbox frame kept in storage: a fetched frame not yet reflected in the
/// session (inbox), or a sealed frame not yet stored at the mailbox (outbox).
/// [request] names the payment request an outbox frame carries.
class StoredFrame {
  StoredFrame(this.id, this.frame, {this.request});
  final Uint8List id;
  final Uint8List frame;
  final Uint8List? request;
}

/// What this app keeps of a request to a wallet that declared `lifecycle`
/// (CONNECT §6.7), saved with the session until the request is answered.
class RequestTerms {
  const RequestTerms(this.expires, {this.cancelled = false});

  /// The end time sent with the request, unix seconds.
  final int expires;

  /// Whether the person cancelled it: a RequestWithdraw is sealed.
  final bool cancelled;
}

/// Everything that must survive the app being killed, saved as one record.
/// A frame leaves the inbox in the same write that stores the session which
/// consumed it, and enters the outbox in the same write that stores the
/// session which sealed it, so the three never disagree after a kill.
class StoredSession {
  StoredSession(this.session,
      {List<StoredFrame>? inbox,
      List<StoredFrame>? outbox,
      this.sessionId,
      this.app,
      this.ret,
      this.returned = false,
      Map<String, RequestTerms>? terms,
      Set<String>? paidAnyway,
      List<Uint8List>? deletes})
      : inbox = inbox ?? [],
        outbox = outbox ?? [],
        terms = terms ?? {},
        paidAnyway = paidAnyway ?? {},
        deletes = deletes ?? [];
  final Uint8List session;
  final List<StoredFrame> inbox;
  final List<StoredFrame> outbox;

  /// The app's name for this pairing: 32 hex digits drawn at random when the
  /// codes were confirmed, deleted with the session. Null in a record saved
  /// before pairings were named. Requests sent in this session are tied to
  /// it, so none is asked about over a later pairing (CONNECT §6.4).
  final String? sessionId;

  /// The [WalletEntry.name] of the wallet on this device that this
  /// pairing's offer was handed to (CONNECT §2.1), when that wallet's hello
  /// gave the same name. Null for a pairing made by scanning, whose wallet
  /// may be on another device.
  final String? app;

  /// The return text (CONNECT §2.2) that completed this app's last pairing
  /// of §2.2, or null. The OS may deliver one twice, also after a restart;
  /// only an exact repeat of this one is no news to the person
  /// ([ConnectController.takeReturn]).
  final String? ret;

  /// Whether this session's pairing was completed by the wallet's return
  /// (CONNECT §2.2), which shows that the person confirmed it there (§6.7).
  /// The session itself records only frames of the wallet's.
  final bool returned;

  /// [RequestTerms] of each request not yet answered, by request id in hex.
  final Map<String, RequestTerms> terms;

  /// Requests the person cancelled and the wallet had paid, in hex, until
  /// the person is told.
  final Set<String> paidAnyway;

  /// Mailbox ids whose frames are stored here (in [inbox] or already
  /// consumed) and still to be deleted from the directory (CONNECT §3).
  final List<Uint8List> deletes;

  static const _version = 3;
  static final _sessionIdShape = RegExp(r'^[0-9a-f]{32}$');

  /// A request id in hex has the shape of a pairing name: 16 bytes.
  static bool _requestId(Object? v) => v is String && _sessionIdShape.hasMatch(v);

  String encode() => jsonEncode({
        'v': _version,
        'session': base64Encode(session),
        'inbox': [for (final f in inbox) _frame(f)],
        'outbox': [for (final f in outbox) _frame(f)],
        if (sessionId != null) 'sid': sessionId,
        if (app != null) 'app': app,
        if (ret != null) 'ret': ret,
        if (returned) 'returned': true,
        if (terms.isNotEmpty)
          'terms': {
            for (final e in terms.entries)
              e.key: {'expires': e.value.expires, if (e.value.cancelled) 'cancelled': true},
          },
        if (paidAnyway.isNotEmpty) 'paidAnyway': [...paidAnyway],
        'deletes': [for (final id in deletes) base64Encode(id)],
      });

  static Map<String, Object> _frame(StoredFrame f) => {
        'id': base64Encode(f.id),
        'frame': base64Encode(f.frame),
        if (f.request != null) 'request': base64Encode(f.request!),
      };

  /// Reads [encode]'s output, or a bare base64 session (version 1: session
  /// bytes only). Base64 never contains '{', so the two cannot be confused.
  static StoredSession decode(String v) {
    if (!v.startsWith('{')) return StoredSession(base64Decode(v));
    final m = jsonDecode(v) as Map<String, dynamic>;
    // Version 2 is version 3 without `deletes`.
    if (m['v'] != _version && m['v'] != 2) {
      throw FormatException('stored session version ${m['v']}');
    }
    List<StoredFrame> frames(String k) => [
          for (final f in (m[k] as List).cast<Map<String, dynamic>>())
            StoredFrame(
              base64Decode(f['id'] as String),
              base64Decode(f['frame'] as String),
              request: f['request'] == null ? null : base64Decode(f['request'] as String),
            ),
        ];
    final sid = m['sid'];
    if (sid != null && (sid is! String || !_sessionIdShape.hasMatch(sid))) {
      throw const FormatException('stored session id');
    }
    final app = m['app'];
    if (app != null && (app is! String || app.isEmpty || app.length > 64)) {
      throw const FormatException('stored wallet app');
    }
    final ret = m['ret'];
    if (ret != null && (ret is! String || !isReturnText(ret))) {
      throw const FormatException('stored return');
    }
    final returned = m['returned'] ?? false;
    if (returned is! bool) throw const FormatException('stored returned');
    final terms = m['terms'] ?? const {};
    if (terms is! Map ||
        !terms.entries.every((e) =>
            _requestId(e.key) &&
            e.value is Map &&
            e.value['expires'] is int &&
            e.value['cancelled'] is bool?)) {
      throw const FormatException('stored request terms');
    }
    final paid = m['paidAnyway'] ?? const [];
    if (paid is! List || !paid.every(_requestId)) {
      throw const FormatException('stored cancelled requests');
    }
    final del = m['deletes'];
    if (m['v'] == _version && del is! List) {
      throw const FormatException('stored deletes');
    }
    return StoredSession(base64Decode(m['session'] as String),
        inbox: frames('inbox'),
        outbox: frames('outbox'),
        sessionId: sid as String?,
        app: app as String?,
        ret: ret as String?,
        returned: returned,
        terms: {
          for (final e in terms.entries)
            e.key as String: RequestTerms(e.value['expires'] as int,
                cancelled: (e.value['cancelled'] as bool?) ?? false),
        },
        paidAnyway: {...paid.cast<String>()},
        deletes: [
          for (final d in (del as List?) ?? const []) base64Decode(d as String),
        ]);
  }
}

/// Where the session state lives; it holds every session secret. [save]
/// replaces the whole record in one write: after a kill, [load] returns the
/// previous record or the new one, never a mix of the two.
abstract class SessionStore {
  Future<StoredSession?> load();
  Future<void> save(StoredSession state);
  Future<void> delete();
}

/// Keychain (iOS, this device only: never in a backup or iCloud Keychain,
/// so an older session state is never restored and reused) /
/// Keystore-wrapped storage (Android). The record is one item under one key,
/// so each save is a single item write.
class SecureSessionStore implements SessionStore {
  SecureSessionStore([FlutterSecureStorage? storage])
      : _s = storage ??
            const FlutterSecureStorage(
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
              // A failed read is reported, not answered by wiping every item
              // (as KeychainSecrets).
              aOptions: AndroidOptions(resetOnError: false),
            );
  final FlutterSecureStorage _s;
  static const _key = 'zeconnect.session.v1';

  @override
  Future<StoredSession?> load() async {
    final v = await _s.read(key: _key);
    return v == null ? null : StoredSession.decode(v);
  }

  @override
  Future<void> save(StoredSession state) =>
      _s.write(key: _key, value: state.encode());

  @override
  Future<void> delete() => _s.delete(key: _key);
}

/// Holds the encoded record, so tests run the same encoding as the secure
/// store.
class MemorySessionStore implements SessionStore {
  String? encoded;
  @override
  Future<StoredSession?> load() async =>
      encoded == null ? null : StoredSession.decode(encoded!);
  @override
  Future<void> save(StoredSession state) async => encoded = state.encode();
  @override
  Future<void> delete() async => encoded = null;

  /// The stored session bytes, or null.
  Uint8List? get bytes =>
      encoded == null ? null : StoredSession.decode(encoded!).session;
}

enum Phase { unpaired, offering, confirming, paired }

/// Every request ends in one of three wallet answers; until then it is being
/// sent, failed to send (retryable), or waiting.
enum RequestPhase {
  sending,
  sendFailed,
  waiting,
  broadcast,
  declined,
  notBuilt,

  /// Built and signed, not known to have reached the network: may still land
  /// (CONNECT §6.3 status 3).
  builtUnsent,

  /// The wallet's transaction expired unmined; it can no longer land
  /// (CONNECT §6.4 state 5).
  expired,

  /// The wallet holds no record of the request and will refuse it if it
  /// arrives (CONNECT §6.4 state 6).
  neverReceived,

  /// Sent, and the pairing it went out over ended before the wallet
  /// answered: no answer can arrive. The wallet may still have paid it.
  unanswered,
}

/// One payment request as the app tracks it. Its frame, until stored at the
/// mailbox, is in the controller's outbox.
class TrackedRequest {
  TrackedRequest(this.id, this.payments, {this.swap});
  final Uint8List id;

  /// Empty for a request restored from storage: the session keeps only ids.
  final List<PaymentSpec> payments;

  /// The swap payment this request asks for (SWAP §2); null for a
  /// payment request, and for a request restored from storage.
  final SwapPaymentSpec? swap;

  RequestPhase state = RequestPhase.sending;
  Uint8List? txid;
  String reason = '';

  /// The request code (CONNECT §6.2.1) for this request; a wallet may show
  /// it on its approval screen (MAY: not every wallet does). Null when the
  /// session cannot compute one: it was restored from state written before
  /// request codes existed.
  String? code;

  /// When this app sealed the request; null for one restored from storage
  /// or first seen in a wallet answer, whose time the session does not
  /// keep.
  DateTime? sentAt;

  /// What the request asks the wallet to send, in zatoshi: the sum of its
  /// payments, or the swap `zat`. Null for a request restored from
  /// storage, which keeps no payments.
  int? get totalZat {
    if (swap case final s?) return s.zat;
    if (payments.isEmpty) return null;
    return payments.fold<int>(0, (sum, p) => sum + p.amountZat);
  }
}

/// The most payments one request to [w] may carry: 1 for a wallet without
/// `multiRecipient` (CONNECT §6.2 rule 4), its `max_payments` when it
/// declared one (§6.1, rule 10), and null when it declared no limit or none
/// is paired. A settle-up with more payments is paid in several requests
/// (APP §4.1).
int? paymentsPerRequest(WalletHello? w) => w == null
    ? null
    : !w.multiRecipient
    ? 1
    : w.maxPayments >= 2
    ? w.maxPayments
    : null;

/// A fresh pairing name: 16 random bytes as 32 hex digits.
String newSessionId() {
  final r = Random.secure();
  return hexOf(Uint8List.fromList(List.generate(16, (_) => r.nextInt(256))));
}

String hexOf(Uint8List b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// The `address` module's bit in the access module registry (ACCESS §2.1).
const accessAddressBit = 1 << 0;

/// Seconds a pairing handed to a wallet on this device has, from its offer,
/// to be approved there (§2.2); the offer expires with it.
const handoffApproveSeconds = 120;

/// Shown when a return arrives that does not match the pairing of §2.2 in
/// progress ([ConnectController.otherAppApproved]).
const otherAppApprovedWords =
    'An approval arrived for a different app, not for this connection. If '
    'you just approved another connection, remove it in that wallet.';

/// Shown when a wallet's return arrives that answers no pairing of this app
/// (§2.2): another app handed the wallet an offer under this app's name, or
/// the pairing it answers had ended here.
const unaskedApprovalWords =
    'A wallet approved a connection that Splitz did not ask for, or had '
    'stopped waiting for. Another app may have used Splitz\'s name. Open '
    'that wallet and remove the connection you just approved.';

/// Shown when the wallet could not be brought back for its approval (§2.2).
const walletNotWokenWords = 'The wallet could not be opened to approve. Connect again.';

/// Shown when the wallet was not approved within [handoffApproveSeconds].
const handoffExpiredWords =
    'The wallet was not approved in time. Connect again.';

/// Refuses a payment request until the person has confirmed the pairing on the
/// wallet (CONNECT §6.7).
const walletUnconfirmedWords =
    'Your wallet has not confirmed the connection yet. Open it and approve '
    'Splitz first.';

/// Shown once the wallet has disconnected while Splitz still reads what it
/// sent before (CONNECT §5.4). Nothing is sent to it from then on.
const walletLeavingWords =
    'The wallet disconnected. Splitz is reading its last answers.';

/// Shown when a request the person cancelled had already been paid.
const paidAnywayWords =
    'Your wallet had already sent this payment when the cancel reached it, '
    'so it was not cancelled. Do not pay it again.';

/// Shown when a release build refuses a wallet on the regtest network.
const regtestRefusedWords =
    'This wallet is on a test network (regtest). Pair a wallet on Zcash '
    'mainnet or testnet.';

/// Shown when a testnet build refuses a wallet on any other network.
const testnetOnlyWords =
    'This is the testnet version of Splitz, for test coins only. Pair a '
    'wallet that is on Zcash testnet.';

/// Shown when a payee's address is of no [PayeeKind].
const notPayableWords =
    'That address cannot be paid. Use a Unified Address with an Orchard '
    'receiver, or a transparent address. Sapling and TEX addresses cannot be '
    'paid.';

/// Words for a refusal, shown to the person.
String describeConnectError(Object e) => switch (e) {
      ConnectErrorExceptionNotShielded() => notPayableWords,
      ConnectErrorExceptionWrongNetwork() =>
        'That address is for a different Zcash network than the wallet.',
      ConnectErrorExceptionMultiRecipientUnsupported() =>
        'This wallet cannot pay several people in one transaction.',
      ConnectErrorExceptionOrchardNeedsNu63() =>
        'This wallet has not said it pays Orchard addresses into Ironwood, '
            'and Sapling addresses cannot be paid since NU8. Update the '
            'wallet or pair one that does.',
      ConnectErrorExceptionAmount(:final detail) => 'Amount refused: $detail.',
      ConnectErrorExceptionExpired() => 'The pairing code expired.',
      ConnectErrorExceptionMalformed(:final detail) => 'Refused: $detail.',
      ConnectErrorExceptionRevoked() => 'The wallet disconnected.',
      ConnectErrorExceptionLabel(:final detail) => 'A payee\'s name was refused: $detail.',
      ConnectErrorExceptionQueriesUnsupported() =>
        'This wallet does not answer status questions.',
      ConnectErrorExceptionUnknownRequest() =>
        'That request was not sent over this pairing, so this wallet cannot '
            'be asked about it.',
      ConnectErrorExceptionUnknownQuery() =>
        'The wallet answered a question that is no longer open.',
      ConnectErrorExceptionTooManyPayments(:final max) =>
        'This wallet takes at most $max payments in one request.',
      ConnectErrorExceptionSwapsUnsupported() =>
        'This wallet does not pay people in other currencies.',
      ConnectErrorExceptionSwap(:final detail) => 'Swap refused: $detail.',
      ConnectErrorExceptionLifecycleUnsupported() =>
        'This wallet does not take a cancelled request back.',
      ConnectErrorExceptionMemo(:final detail) => 'Note refused: $detail.',
      ConnectErrorExceptionAccessUnsupported() =>
        'This wallet does not give apps an address.',
      ConnectErrorExceptionAccess(:final detail) => 'Access refused: $detail.',
      ConnectErrorExceptionCrypto() =>
        'A message that did not open under this pairing\'s keys was ignored.',
      ConnectErrorExceptionBadKey() =>
        'The mailbox did not offer the key this app expects. Update the app.',
      ConnectErrorExceptionCommitMismatch() =>
        'The pairing code did not match its key. Start the pairing again.',
      ConnectErrorExceptionTooLarge() => 'A message was too large and was refused.',
      ConnectErrorExceptionState(:final detail) => 'Not possible now: $detail.',
      ConnectErrorExceptionWrongDirection() =>
        'Only the wallet side of a pairing does that.',
      MailboxException(:final what, :final cause) =>
        'Could not reach the mailbox. Try again. ($what: $cause)',
      _ => 'Something went wrong: $e',
    };

class ConnectController extends ChangeNotifier {
  ConnectController({
    required this.route,
    MailboxRoute? offerRoute,
    required this.store,
    Mailbox? mailbox,
    int Function()? clock,
    this.pollEvery = const Duration(seconds: 2),
    this.allowRegtest = true,
    this.onlyNetwork,
    WalletHandoff? handoff,
  })  : handoff = handoff ?? WalletHandoff(platform: HandoffPlatform.none),
        offerRoute = offerRoute ?? route,
        _mailbox = mailbox ?? Mailbox(route),
        _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch ~/ 1000) {
    this.handoff.onReturn = (r) => takeReturn(r);
    this.handoff.onWake = () => takeWake();
  }

  /// How this app reaches the mailbox: directory, Oblivious HTTP relay and
  /// gateway key hash (CONNECT §2, §3.1).
  final MailboxRoute route;

  /// The route the pairing offer names for the wallet; [route] unless a
  /// development setup reaches the same mailbox by another address.
  final MailboxRoute offerRoute;

  /// Whether a wallet on the regtest network may pair. A release build
  /// passes false: regtest is a development network (CONNECT §6.1), and a
  /// wallet declaring it is refused before any code is shown.
  final bool allowRegtest;

  /// The one network a wallet may be on, or null for any that [allowRegtest]
  /// admits. A testnet build passes testnet, so it never asks a wallet for
  /// real money.
  final Network? onlyNetwork;

  /// Why a wallet on [n] may not pair with this build, or null when it may.
  String? _networkRefusal(Network n) {
    if (onlyNetwork != null && n != onlyNetwork) return testnetOnlyWords;
    if (!allowRegtest && n == Network.regtest) return regtestRefusedWords;
    return null;
  }

  final SessionStore store;

  /// Opens a wallet on this device: hands it an offer ([OpenInWallet]) or
  /// brings it to the front with a request waiting ([openWallet]).
  final WalletHandoff handoff;
  final Mailbox _mailbox;
  final int Function() _clock;

  /// Time between polls while an answer is likely ([pollInterval]); every
  /// [idlePollEvery] otherwise.
  final Duration pollEvery;

  Phase phase = Phase.unpaired;
  String? offerText;
  int? offerExpiry;
  String? confirmationCode;
  WalletHello? wallet;
  String? error;
  final List<TrackedRequest> requests = [];

  /// True once [restore] has read what was saved: before then [phase] is
  /// unpaired and [requests] is empty because nothing has been read yet,
  /// not because no wallet is paired or nothing is pending.
  bool opened = false;

  /// True once it is known which saved pairing this device holds, if any:
  /// [restore] read the store, or a pairing made in this run took its place.
  /// While false, a null [sessionId] does not mean that the pairing a request
  /// went out over is gone.
  bool pairingKnown = false;

  /// Set when [restore] starts; it reads the store once.
  Future<void>? _restoring;

  /// Told of every payment result before the session that consumed it is
  /// saved. A result is therefore delivered at least once: a kill after this
  /// returns and before the save hands the same result over again on the
  /// next start, so the handler must be idempotent.
  Future<void> Function(PaymentResult result)? onResult;

  /// Told of every swap payment result (SWAP §2) at least once, as
  /// [onResult].
  Future<void> Function(SwapPaymentResult result)? onSwapResult;

  /// Told of every request status answer (CONNECT §6.4), with the
  /// [sessionId] of the pairing it arrived over, before the session that
  /// consumed it is saved: at least once, as [onResult].
  Future<void> Function(RequestStatusAnswer answer, String sessionId)?
      onRequestStatus;

  /// The transaction a wallet answer named for a request of this app, as the
  /// app's records keep it: a request restored after a restart carries none of
  /// its own. Null when none was named.
  Uint8List? Function(Uint8List requestId)? namedTxid;

  /// Told of every transaction status answer (CONNECT §6.5), as
  /// [onRequestStatus].
  Future<void> Function(TxStatusAnswer answer, String sessionId)? onTxStatus;

  /// The address the paired wallet gave this session (ACCESS §4): the
  /// same for the life of the session, given to no other. Null until the
  /// wallet answers [askAddress]; not saved, so a later run asks again,
  /// which the wallet answers without a screen while the module is granted.
  String? walletAddress;

  /// True from [askAddress] until the wallet answers it: by an address, or
  /// by a grant without the `address` module ([addressRefused]).
  bool addressAsked = false;

  /// Set when the wallet's latest grant does not hold `address`, after
  /// [askAddress] asked for it: the person declined it in the wallet.
  bool addressRefused = false;

  /// This pairing's name ([StoredSession.sessionId]); null while unpaired.
  String? sessionId;

  /// [StoredSession.app] of the paired session; null while unpaired.
  String? walletApp;

  /// The wallet the current offer was handed to on this device, if any.
  String? _offerHandedTo;

  /// A hand-off to a wallet on this device opened, and what it holds
  /// ([WalletHandoff.release]) is not yet released: released once message 2
  /// is at the mailbox, or when the pairing ends.
  bool _handoffHeld = false;

  /// The wallet a pairing of §2.2 is being handed to: its offer carries
  /// [returnLink], and no QR code or confirmation code is shown for it.
  WalletEntry? handingOffTo;

  /// Set while confirming a pairing of §2.2: the wallet shows no code, and
  /// its return ([takeReturn]) confirms the pairing.
  bool awaitingReturn = false;

  /// The pairing of §2.2 after message 1, kept to check the wallet's return.
  AppPairing? _returning;

  /// [StoredSession.ret].
  String? _completedReturn;

  /// Set when a wallet approved a pairing this app is not waiting for, until
  /// [dismissUnasked]: the person is shown [unaskedApprovalWords].
  bool unaskedApproval = false;

  /// Set when a return arrives that does not match the pairing of §2.2 in
  /// progress, which goes on; until the next pairing starts or this one is
  /// confirmed. The person is shown [otherAppApprovedWords].
  bool otherAppApproved = false;

  void _sayOtherApp() {
    if (otherAppApproved) return;
    otherAppApproved = true;
    notifyListeners();
  }

  void dismissUnasked() {
    unaskedApproval = false;
    notifyListeners();
  }

  /// [StoredSession.returned] of the paired session.
  bool _returned = false;

  /// [StoredSession.terms].
  final Map<String, RequestTerms> _terms = {};

  /// Requests the person cancelled and the wallet had paid
  /// ([paidAnywayWords]), in hex, until [dismissPaidAnyway]. Outlives the
  /// pairing in this run.
  final Set<String> paidAnyway = {};

  Future<void> dismissPaidAnyway() async {
    paidAnyway.clear();
    notifyListeners();
    if (_session == null) return;
    try {
      await _persist();
    } on Exception {
      // Still saved: the person is told again on the next start.
    }
  }

  /// Whether the paired wallet declared `lifecycle` (CONNECT §6.7): it
  /// confirms the pairing, takes an end time with each request, and takes a
  /// request back.
  bool get _lifecycle => phase == Phase.paired && (wallet?.lifecycle ?? false);

  /// Whether the person has yet to confirm the pairing on the wallet: no
  /// payment request is sent until then (CONNECT §6.7). Always false for a
  /// wallet without `lifecycle`, which does not say.
  bool get awaitingWallet {
    final s = _session;
    return s != null && _lifecycle && !_returned && !s.info().walletConfirmed;
  }

  /// The wallet's Revoke, read with frames sent before it still unread
  /// (CONNECT §5.4). It stays in [_inbox], ahead of the frames read after
  /// it, until those are acted on.
  StoredFrame? _revoke;

  /// True from the first read of such a Revoke until the session is deleted:
  /// nothing more is sent, and no request starts.
  bool _leaving = false;
  bool get walletLeaving => _leaving;

  /// Seconds left to approve a pairing of §2.2 in the wallet; null when none
  /// is being handed over.
  int? get handoffSecondsLeft {
    final e = offerExpiry;
    if (handingOffTo == null || e == null) return null;
    final left = e - _clock();
    return left < 0 ? 0 : left;
  }

  /// Records that the current offer was handed to [w] on this device. Only
  /// while offering; a later hand-off replaces it.
  void noteHandoff(WalletEntry w) {
    if (phase == Phase.offering) _offerHandedTo = w.name;
  }

  /// The paired wallet, when it is on this device and this platform can
  /// bring it to the front ([WalletHandoff.launchable]); null otherwise.
  WalletEntry? get openableWallet =>
      phase == Phase.paired ? handoff.launchable(walletApp) : null;

  /// Brings [openableWallet] to the front, where its approval screen shows
  /// the request waiting. `failed` when there is none.
  Future<HandoffResult> openWallet() async {
    final w = openableWallet;
    if (w == null) return HandoffResult.failed;
    return handoff.launch(w);
  }

  /// Whether the paired wallet declared `queries` (CONNECT §6.1): only then
  /// does the app send a status query.
  bool get answersQueries =>
      phase == Phase.paired && _session != null && !_leaving && (wallet?.queries ?? false);

  AppPairing? _pairing;
  Session? _session;
  Session? _unconfirmed;
  Timer? _timer;
  bool _polling = false;

  /// Clock time of the last poll over every id the session can still open,
  /// null until this run's first session poll.
  int? _lastWidePoll;

  /// Clock time of the last poll over at least [shortPollWindow] ids of each
  /// live epoch.
  int? _lastShortPoll;

  /// Clock time a session frame was last sent or received, or the app was
  /// opened or came to the front.
  int? _lastActive;

  /// The interval [_timer] runs at.
  Duration? _timerEvery;

  /// Frames fetched that the stored session has not yet consumed.
  final List<StoredFrame> _inbox = [];

  /// Mailbox ids of frames stored here and not yet deleted at the directory.
  final List<Uint8List> _deletes = [];

  /// Frames sealed by the stored session that the mailbox has not yet
  /// accepted, oldest first: payment requests, rekey offers and accepts.
  final List<StoredFrame> _outbox = [];

  /// Outbox frames held by a completed save. Only these are sent: a frame
  /// sent before the session that sealed it is saved would, after a crash,
  /// have its message key and mailbox id used again by the restored state.
  final Set<StoredFrame> _durable = Set.identity();

  /// Saves begun, finished or not. A rollback ([_kept], [_consume]) is
  /// refused once a save has begun since the state it would leave: that
  /// save may already hold the state, and the store would be ahead.
  int _saves = 0;

  /// Outbox frames whose caller is still keeping the request ([_kept]);
  /// while any is here, nothing is saved or sent from the outbox.
  final Set<StoredFrame> _keeping = Set.identity();

  /// Saves run in call order, each with the state as it was when called.
  Future<void> _saving = Future.value();

  /// No app-side cap below the money range; the wallet's own limits apply.
  static const appHello = AppHello(appName: 'Splitz', maxZat: 2100000000000000, returnLink: null);

  /// Reads the saved session from the store, with no mailbox call: the
  /// phase, wallet and pending requests are known before the network is
  /// reachable. Runs once; later calls wait on the first.
  Future<void> restore() => _restoring ??= _restore();

  Future<void> _restore() async {
    try {
      final st = await store.load();
      if (st != null) {
        final s = Session.fromBytes(SessionBytes(bytes: st.session));
        final info = s.info();
        final refusal = _networkRefusal(info.wallet.network);
        if (!info.revoked && refusal != null) {
          error = refusal;
        } else if (info.revoked) {
          _revokeLeft = st.outbox;
          pairingKnown = true;
        } else {
          _session = s;
          pairingKnown = true;
          sessionId = st.sessionId;
          walletApp = st.app;
          _completedReturn = st.ret;
          _returned = st.returned;
          _terms.addAll(st.terms);
          paidAnyway.addAll(st.paidAnyway);
          wallet = info.wallet;
          phase = Phase.paired;
          _inbox.addAll(st.inbox);
          _deletes.addAll(st.deletes);
          _outbox.addAll(st.outbox);
          _durable.addAll(st.outbox);
          // A pending request already shown from a kept record ([showPast])
          // takes the session's state; any other is added with no payments.
          for (final id in info.pendingRequests) {
            var r = _tracked(id);
            if (r == null) {
              r = TrackedRequest(id, const []);
              requests.add(r);
            }
            r.code = requestCodeOf(id);
            // One the wallet named a transaction for keeps what it said.
            if (r.txid == null) {
              r.state = _unsent(id) == null
                  ? RequestPhase.waiting
                  : RequestPhase.sendFailed;
            }
          }
        }
      } else {
        pairingKnown = true;
      }
    } on ConnectErrorException catch (e) {
      error = describeConnectError(e);
    } on FormatException catch (e) {
      error = describeConnectError(e);
    } on Exception catch (e) {
      error = 'The saved pairing could not be read: $e';
    } on TypeError {
      error = 'The saved pairing could not be read.';
    }
    opened = true;
    notifyListeners();
  }

  /// The Revoke frames of a disconnected session that were saved and not
  /// yet sent: read by [restore], or kept by a send that failed, and sent by
  /// [open] or [startPairing].
  List<StoredFrame>? _revokeLeft;

  /// Restores a saved session ([restore]), finishes what was in flight when
  /// the app stopped, and fetches what arrived while closed.
  Future<void> open() async {
    await restore();
    final left = _revokeLeft;
    _revokeLeft = null;
    if (left != null && phase != Phase.paired) await _sendRevoke(left);
    if (phase == Phase.paired) {
      if (sessionId == null) {
        // A record saved before pairings were named: this pairing gets a
        // name now, which no link written earlier carries.
        sessionId = newSessionId();
        await _persist();
      }
      _noteActive();
      await poll();
      _startTimer();
    }
  }

  /// The app came to the front: polls now, and every [pollEvery] for the
  /// next [activeFor] seconds.
  Future<void> cameToFront() {
    _noteActive();
    return poll();
  }

  void _startTimer() {
    _timer?.cancel();
    final every = _timerEvery = pollInterval;
    _timer = Timer.periodic(every, (_) {
      _retime();
      poll();
    });
  }

  /// Restarts a running timer whose interval is no longer [pollInterval].
  void _retime() {
    if (_timer?.isActive != true || _timerEvery == pollInterval) return;
    _startTimer();
  }

  /// Time between polls now. Every GET costs 9511 bytes whether or not a
  /// frame is there, so a paired app polls every [pollEvery] only while a
  /// frame waits to be sent or an answer is likely, for [activeFor] seconds
  /// after [_lastActive], and every [idlePollEvery] otherwise (CONNECT §5.2).
  /// A pairing always polls every [pollEvery].
  Duration get pollInterval {
    if (phase != Phase.paired || _outbox.isNotEmpty || _within(_lastActive, activeFor)) {
      return pollEvery;
    }
    return pollEvery > idlePollEvery ? pollEvery : idlePollEvery;
  }

  void _noteActive() {
    _lastActive = _clock();
    _retime();
  }

  /// Whether fewer than [seconds] have passed since the clock time [at]; a
  /// clock set back counts as the interval passed.
  bool _within(int? at, int seconds) {
    final now = _clock();
    return at != null && now >= at && now - at < seconds;
  }

  void _fail(Object e) {
    error = describeConnectError(e);
    notifyListeners();
  }

  /// Writes [state] (null deletes) after every earlier save.
  Future<void> _write(StoredSession? state) {
    final next =
        _saving.then((_) => state == null ? store.delete() : store.save(state));
    _saving = next.then((_) {}, onError: (_) {});
    return next;
  }

  /// Saves the paired session with the inbox and outbox as they are now, or
  /// deletes the record when no session is paired.
  Future<void> _persist() async {
    final s = _session;
    final outbox = List.of(_outbox);
    _saves++;
    await _write(s == null
        ? null
        : StoredSession(s.toBytes().bytes,
            inbox: List.of(_inbox),
            outbox: outbox,
            sessionId: sessionId,
            app: walletApp,
            ret: _completedReturn,
            returned: _returned,
            terms: Map.of(_terms),
            paidAnyway: Set.of(paidAnyway),
            deletes: List.of(_deletes)));
    if (s != null) _durable.addAll(outbox);
  }

  // ------------------------------------------------------------- pairing

  /// True while [startPairing] waits on the mailbox.
  bool _starting = false;

  /// Starts a pairing from the unpaired state. A call while one is starting,
  /// or after one is offered, does nothing. The saved session is read first
  /// ([restore]): with a wallet already paired, nothing starts.
  Future<void> startPairing() async {
    if (_starting || phase != Phase.unpaired) return;
    _starting = true;
    AppPairing? p;
    try {
      await restore();
      if (phase != Phase.unpaired) return;
      final left = _revokeLeft;
      _revokeLeft = null;
      if (left != null) await _sendRevoke(left);
      error = null;
      otherAppApproved = false;
      _offerHandedTo = null;
      p = AppPairing.create(offerRoute, appHello, _clock(), 300);
      final m0 = p.msg0();
      await _mailbox.put(m0.id, m0.frame);
      final offer = p.offer();
      _pairing = p;
      p = null;
      offerText = offer.text;
      offerExpiry = offer.expiry;
      phase = Phase.offering;
      notifyListeners();
      _startTimer();
    } on Object catch (e) {
      p?.close(); // created, never offered
      _fail(e);
    } finally {
      _starting = false;
    }
  }

  void cancelPairing() {
    _timer?.cancel();
    _pairing?.close();
    _pairing = null;
    _endHandoff();
    offerText = null;
    offerExpiry = null;
    phase = Phase.unpaired;
    notifyListeners();
  }

  void _endHandoff() {
    _returning?.close();
    _returning = null;
    handingOffTo = null;
    awaitingReturn = false;
    _releaseHandoff();
  }

  void _releaseHandoff() {
    if (!_handoffHeld) return;
    _handoffHeld = false;
    unawaited(handoff.release());
  }

  /// Hands a pairing to [w] on this device (CONNECT §2.1). When the wallet
  /// can return here (§2.2: Android 14 and later, or iOS once this app's
  /// return link is claimed) the offer shown is replaced by one that
  /// carries [returnLink] and lasts [handoffApproveSeconds], and no QR
  /// code is shown for it; otherwise the offer shown is handed over and
  /// codes are compared. A wallet that does not take the return link also
  /// leads to codes. When [w] does not open, a plain offer is shown again.
  Future<HandoffResult> handOffTo(WalletEntry w) async {
    if (phase != Phase.offering || handingOffTo != null) {
      return HandoffResult.failed;
    }
    // §2.2 only with a wallet whose registry entry takes it: any other
    // refuses a message 0 that names a return link.
    final link = w.takesTurns ? await handoff.handoffReturnLink() : null;
    if (link != null) {
      if (!await _replaceOffer(link)) return HandoffResult.failed;
      handingOffTo = w;
      notifyListeners();
    }
    // Held from before the platform call: a pairing that ends while the
    // wallet is being opened releases what the call starts.
    _handoffHeld = true;
    final r = await handoff.open(w, offerText!);
    if (r != HandoffResult.opened) _handoffHeld = false; // nothing was started
    if (r == HandoffResult.opened) {
      noteHandoff(w);
    } else if (link != null && handingOffTo == w && phase == Phase.offering) {
      handingOffTo = null;
      await _replaceOffer(null);
    }
    return r;
  }

  /// Replaces the offer shown, while offering, by a new one: with [link],
  /// one of §2.2 lasting [handoffApproveSeconds]; without, a plain one of
  /// 300 s. The phase stays offering throughout. False when the new offer
  /// could not be made or stored, or the offer changed meanwhile: the one
  /// shown is kept.
  Future<bool> _replaceOffer(String? link) async {
    final old = _pairing;
    final AppPairing p;
    try {
      p = link == null
          ? AppPairing.create(offerRoute, appHello, _clock(), 300)
          : AppPairing.create(
              offerRoute,
              AppHello(appName: appHello.appName, maxZat: appHello.maxZat, returnLink: link),
              _clock(),
              handoffApproveSeconds);
    } on Object catch (e) {
      _fail(e);
      return false;
    }
    try {
      final m0 = p.msg0();
      await _mailbox.put(m0.id, m0.frame);
    } on Object catch (e) {
      p.close();
      _fail(e);
      return false;
    }
    if (phase != Phase.offering || _pairing != old) {
      p.close();
      return false;
    }
    old?.close();
    _pairing = p;
    final o = p.offer();
    offerText = o.text;
    offerExpiry = o.expiry;
    notifyListeners();
    return true;
  }

  /// A wallet's wake (§2.2): message 1 is at the mailbox and it is this
  /// app's turn, now in front. Reads it at once; a wake for no pairing, or
  /// one that finds nothing, changes nothing.
  Future<void> takeWake() async {
    if (phase != Phase.offering || handingOffTo == null) return;
    await poll();
  }

  /// The return that started this app, if one did ([takeReturn]): a pairing
  /// lives in memory, so it answers none in progress. Called once the saved
  /// pairing is read ([restore]).
  Future<void> takeLaunchReturn() async {
    final r = await handoff.launchReturn();
    if (r != null) await takeReturn(r);
  }

  /// A wallet's return (§2.2). It confirms a pairing of §2.2 only when it
  /// matches that pairing. Any app can send one, so another return changes
  /// nothing while such a pairing is in progress, and the person is told of
  /// it ([otherAppApproved]). Any other time a wallet approved a pairing
  /// this app is not waiting for, and the person is told that
  /// ([unaskedApproval]), unless the return repeats the one that completed
  /// this app's own pairing.
  Future<void> takeReturn(WalletReturn r) async {
    final p = _returning;
    if (!awaitingReturn || p == null || _unconfirmed == null || _confirming) {
      final ret = returnTextOf(r);
      await restore(); // [_completedReturn] is saved with the pairing
      if (ret != null && ret != _completedReturn) {
        if (phase == Phase.offering && handingOffTo != null) return _sayOtherApp();
        unaskedApproval = true;
        notifyListeners();
      }
      return;
    }
    if (_clock() > (offerExpiry ?? 0)) {
      await _expireHandoff();
      return;
    }
    bool ok;
    try {
      ok = switch (r) {
        ReturnText(:final text) => p.confirmHandoffExtra(text),
        ReturnLinkOpened(:final url) => p.confirmHandoffLink(url),
      };
    } on ConnectErrorException {
      ok = false;
    }
    if (!ok) return _sayOtherApp();
    // Called from the platform, unawaited: a failed save is shown, and the
    // pairing waits on until the offer's expiry ends it.
    final completed = _completedReturn;
    _completedReturn = returnTextOf(r);
    try {
      await _confirmSession(returned: true);
    } on Object catch (e) {
      _completedReturn = completed;
      error = 'Could not save the connection: $e';
      notifyListeners();
    }
  }

  Future<void> _expireHandoff() async {
    await rejectCodes();
    error = handoffExpiredWords;
    notifyListeners();
  }

  Future<void> _pollPairing() async {
    final p = _pairing;
    if (p == null) return;
    if (_clock() > (offerExpiry ?? 0)) {
      cancelPairing();
      _fail(const ConnectErrorExceptionExpired());
      return;
    }
    final id = p.offer().msg1Id;
    final frame = await _mailbox.get(id);
    if (frame == null || _pairing != p) return; // cancelled meanwhile
    final AppPaired paired;
    try {
      paired = p.onMsg1(Fetched(id: id, frame: frame), _clock());
    } on ConnectErrorException catch (e) {
      // The pairing stays usable; a forged frame does not end it.
      _fail(e);
      return;
    }
    _timer?.cancel();
    _pairing = null;
    // Best effort: the pairing lives in memory, so a failed delete is not
    // retried; the directory drops the frame after its retention.
    unawaited(_mailbox.delete(id).catchError((Object _) {}));
    final refusal = _networkRefusal(paired.wallet.network);
    if (refusal != null) {
      // Message 2 is never sent, so the wallet never completes the pairing.
      _reset();
      error = refusal;
      notifyListeners();
      return;
    }
    _unconfirmed = p.session();
    _msg2Sent = false;
    wallet = paired.wallet;
    confirmationCode = paired.confirmationCode;
    if (paired.handoff) {
      _returning = p;
      awaitingReturn = true;
      _startTimer(); // [poll] ends the pairing at the offer's expiry
    } else {
      p.close();
      handingOffTo = null; // the wallet took no return link: codes
    }
    phase = Phase.confirming;
    notifyListeners();
    await _putWithRetry(paired.msg2);
    // The wallet reads message 2 itself; nothing more is fetched before
    // this app is back in front.
    _releaseHandoff();
    final to = handingOffTo;
    if (paired.handoff && to != null && _msg2Sent && _returning == p) {
      // §2.2: the wallet's turn. A wallet that cannot be woken never reads
      // message 2, so the pairing is dropped.
      final r = await handoff.wake(to);
      if (r != HandoffResult.opened && _returning == p) {
        await rejectCodes();
        error = walletNotWokenWords;
        notifyListeners();
      }
    }
  }

  /// Whether message 2 is at the mailbox. The wallet shows its code only
  /// after reading it, so the codes can be compared only once it is.
  bool _msg2Sent = false;

  /// True while the confirmed session is being saved: neither confirming
  /// again nor rejecting is taken, so a revoke never follows a save of the
  /// state it was sealed from.
  bool _confirming = false;

  /// True while confirming, once the wallet can show its code.
  bool get canConfirm => _unconfirmed != null && _msg2Sent && !_confirming;

  /// True while confirming, until a confirmation is being saved.
  bool get canReject => _unconfirmed != null && !_confirming;

  /// Message 2 has no later chance to be resent; it is retried a few times.
  /// When every try fails the pairing ends: the wallet never shows a code,
  /// so there is nothing to confirm.
  Future<void> _putWithRetry(Outgoing out) async {
    final s = _unconfirmed;
    for (var attempt = 0;; attempt++) {
      try {
        await _mailbox.put(out.id, out.frame);
        if (_unconfirmed == s) {
          _msg2Sent = true;
          notifyListeners();
        }
        return;
      } on MailboxException catch (e) {
        if (_unconfirmed != s) return; // rejected or cancelled meanwhile
        if (attempt >= 4) {
          _reset();
          _fail(e);
          return;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
  }

  /// The person saw the same code on both screens.
  Future<void> confirmCodes() async {
    if (awaitingReturn || !_msg2Sent) return;
    await _confirmSession();
  }

  /// [returned]: by the wallet's return, not by comparing codes.
  Future<void> _confirmSession({bool returned = false}) async {
    final s = _unconfirmed;
    if (s == null || _confirming) return;
    final sid = newSessionId();
    final handed = _offerHandedTo;
    final app = handed != null && wallet?.walletName == handed ? handed : null;
    _confirming = true;
    notifyListeners();
    try {
      await _write(StoredSession(s.toBytes().bytes,
          sessionId: sid,
          app: app,
          ret: _completedReturn,
          returned: returned,
          paidAnyway: Set.of(paidAnyway)));
    } finally {
      _confirming = false;
    }
    pairingKnown = true;
    sessionId = sid;
    walletApp = app;
    _offerHandedTo = null;
    _endHandoff();
    // The offer carries the pairing's secret (CONNECT §2).
    offerText = null;
    offerExpiry = null;
    otherAppApproved = false;
    _session = s;
    _returned = returned;
    _unconfirmed = null;
    phase = Phase.paired;
    notifyListeners();
    _noteActive();
    _startTimer();
  }

  /// The codes differ: someone else may be in the middle. Revoke and forget.
  Future<void> rejectCodes() async {
    if (_confirming) return;
    final s = _unconfirmed;
    _unconfirmed = null;
    if (s != null) {
      try {
        final out = s.revoke();
        await _mailbox.put(out.id, out.frame);
      } on Object {
        // The session keys are gone either way.
      }
    }
    _reset();
  }

  void _reset() {
    _timer?.cancel();
    _session = null;
    sessionId = null;
    walletApp = null;
    _offerHandedTo = null;
    _endHandoff();
    _unconfirmed = null;
    _msg2Sent = false;
    wallet = null;
    walletAddress = null;
    addressAsked = false;
    addressRefused = false;
    confirmationCode = null;
    offerText = null;
    offerExpiry = null;
    requests.clear();
    _inbox.clear();
    _outbox.clear();
    _durable.clear();
    _deletes.clear();
    _returned = false;
    _terms.clear();
    _askedEnded.clear();
    _revoke = null;
    _leaving = false;
    phase = Phase.unpaired;
    notifyListeners();
  }

  // ------------------------------------------------------------- payments

  /// Why the address of [p] itself cannot be paid by the paired wallet: it is
  /// of no [PayeeKind], is public without the person's choice, or is on
  /// another network. Null when it can, and when only the wallet stands in
  /// the way, which the core answers.
  String? _payeeRefusal(PaymentSpec p) {
    final kind = payeeKind(p.address);
    if (kind == null) return notPayableWords;
    if (kind == PayeeKind.public && !p.transparent) return publicUnchosenWords;
    final w = wallet;
    if (w == null) return null;
    try {
      checkAnyPayee(p.address, w.network, true);
      return null;
    } on ConnectErrorException catch (e) {
      return describeConnectError(e);
    }
  }

  /// How long after it is sealed a payment request may still be approved
  /// (CONNECT §6.7 `expires`). Its amount follows the bill's own rate, which
  /// no other price changes and which cannot be reset while the request is
  /// out, so it stays right; a day bounds how long a forgotten request can
  /// still be paid.
  static const requestLifetime = Duration(hours: 24);

  /// The same for a swap payment, whose ZEC is quoted against the market:
  /// as long as a live price stands for the market here.
  static const swapLifetime = LivePrices.liveFor;

  /// `expires` for a request sealed now: 0 to a wallet without `lifecycle`,
  /// which takes no end time.
  int _expiresAfter(Duration lifetime) => _lifecycle ? _clock() + lifetime.inSeconds : 0;

  /// Why no payment request may be sealed now, in words, or null: the wallet
  /// is gone ([walletLeaving]), or has not confirmed ([awaitingWallet]).
  String? get requestRefusal => _leaving
      ? walletLeavingWords
      : awaitingWallet
      ? walletUnconfirmedWords
      : null;

  /// Sends one request paying every payee in one transaction. A refusal by
  /// the core (an address of no [PayeeKind], undeclared multi-recipient, more
  /// payments than the wallet's `max_payments`, amount) leaves nothing sent
  /// and comes back as words.
  ///
  /// [onSealed] is given the request's id before its frame can be sent, and
  /// the frame waits for it, so a caller can keep the request before it can
  /// reach the wallet ([_kept]). It is not called when the request is
  /// refused.
  Future<String?> requestPayment(
    List<PaymentSpec> payments, {
    FutureOr<void> Function(Uint8List requestId)? onSealed,
  }) async {
    final s = _session;
    if (s == null) return 'No wallet is paired.';
    if (requestRefusal case final why?) return why;
    // One payee who cannot be paid refuses the whole request before anything
    // is sealed, and is named when there are several.
    for (final (i, p) in payments.indexed) {
      final why = _payeeRefusal(p);
      if (why == null) continue;
      if (payments.length == 1) return why;
      final label = p.label;
      final who = label != null && label.isNotEmpty ? label : shortForm(p.address);
      return 'Payee ${i + 1} ($who): $why';
    }
    final before = s.toBytes().bytes;
    final RequestSent sent;
    final expires = _expiresAfter(requestLifetime);
    try {
      sent = s.requestPayment(payments, expires);
    } on ConnectErrorException catch (e) {
      return describeConnectError(e);
    }
    // Sealed and queued with no await between, so every save that follows
    // carries both the advanced session and its frame.
    final f = StoredFrame(sent.outgoing.id, sent.outgoing.frame,
        request: sent.requestId);
    _outbox.add(f);
    if (expires != 0) _terms[hexOf(sent.requestId)] = RequestTerms(expires);
    final withdrawn = await _kept(s, before, f, onSealed);
    if (withdrawn != null) return withdrawn;
    final r = TrackedRequest(sent.requestId, payments)
      ..code = requestCodeOf(sent.requestId)
      ..sentAt = DateTime.fromMillisecondsSinceEpoch(_clock() * 1000);
    requests.insert(0, r);
    notifyListeners();
    // A failed save leaves the frame queued and unsent; [retry] saves again.
    await _send(r);
    return null;
  }

  /// Asks the wallet to pay [swap] through a swap of its own choosing
  /// (SWAP §2): exactly `zat` sent, the recipient paid in `asset` on
  /// `chain`. Only to a wallet that declared `swaps`; the core refuses it
  /// otherwise. As [requestPayment]: [onSealed] has the request id before
  /// its frame can be sent, and a refusal comes back as words. `expires` is
  /// set here ([swapLifetime]), and `owed` is left out to a wallet without
  /// `lifecycle`, which takes neither.
  Future<String?> requestSwapPayment(
    SwapPaymentSpec swap, {
    FutureOr<void> Function(Uint8List requestId)? onSealed,
  }) async {
    final s = _session;
    if (s == null) return 'No wallet is paired.';
    if (requestRefusal case final why?) return why;
    final before = s.toBytes().bytes;
    final RequestSent sent;
    final expires = _expiresAfter(swapLifetime);
    try {
      sent = s.requestSwapPayment(SwapPaymentSpec(
        zat: swap.zat,
        asset: swap.asset,
        recipient: swap.recipient,
        label: swap.label,
        expires: expires,
        owed: _lifecycle ? swap.owed : '',
      ));
    } on ConnectErrorException catch (e) {
      return describeConnectError(e);
    }
    final f = StoredFrame(sent.outgoing.id, sent.outgoing.frame,
        request: sent.requestId);
    _outbox.add(f);
    if (expires != 0) _terms[hexOf(sent.requestId)] = RequestTerms(expires);
    // The caller ties the request to what it pays before any frame leaves.
    final withdrawn = await _kept(s, before, f, onSealed);
    if (withdrawn != null) return withdrawn;
    final r = TrackedRequest(sent.requestId, const [], swap: swap)
      ..code = requestCodeOf(sent.requestId)
      ..sentAt = DateTime.fromMillisecondsSinceEpoch(_clock() * 1000);
    requests.insert(0, r);
    notifyListeners();
    await _send(r);
    return null;
  }

  /// Runs [onSealed] for the request just sealed into [f], from the session
  /// [s] whose state before the seal was [before]. When [onSealed] throws
  /// and since the seal nothing has used the session and no save has
  /// begun (so [f] is neither sent nor stored), the request is withdrawn: the session goes back to [before] and
  /// [f] leaves the outbox, so no frame for it exists and its id is sealed
  /// again by the next frame (CONNECT §5.2). Returns the words for a
  /// withdrawn request. Otherwise the request goes on, with [error] set.
  /// A session ended or replaced while [onSealed] ran (disconnect, the
  /// wallet's revoke) took [f] with it unsent, since nothing is flushed
  /// while a request is kept: that request is withdrawn too. Ended is
  /// judged by [f] having left the outbox, the one thing [_reset] does that
  /// nothing else does while [f] is kept; a handler's undo rebuilds
  /// [_session] from the same state and leaves [f] queued, to be sent.
  Future<String?> _kept(Session s, Uint8List before, StoredFrame f,
      FutureOr<void> Function(Uint8List requestId)? onSealed) async {
    if (onSealed == null) return null;
    final after = s.toBytes().bytes;
    final saves = _saves;
    _keeping.add(f);
    const ended = 'The wallet was disconnected before the request was sent.';
    try {
      await onSealed(f.request!);
      return _outbox.contains(f) ? null : ended;
    } on Object catch (e) {
      if (!_outbox.contains(f)) return ended;
      if (_session == s &&
          listEquals(s.toBytes().bytes, after) &&
          _outbox.contains(f) &&
          _saves == saves) {
        _session = Session.fromBytes(SessionBytes(bytes: before));
        _outbox.remove(f);
        _terms.remove(hexOf(f.request!));
        return 'Could not save the request, so it was not sent: $e';
      }
      error = 'Could not save the request: $e';
      notifyListeners();
      return null;
    } finally {
      _keeping.remove(f);
    }
  }

  /// Whether the paired wallet takes swap payment requests (SWAP §2).
  bool get takesSwaps => phase == Phase.paired && (wallet?.swaps ?? false);

  Future<void> retry(TrackedRequest r) => _send(r);

  /// Whether the person cancelled [requestId] and the wallet has not
  /// answered it: it is neither paid nor unpaid until then (CONNECT §6.7).
  bool cancelling(Uint8List requestId) => _terms[hexOf(requestId)]?.cancelled ?? false;

  /// Whether [requestId]'s end time has passed by this device's clock. The
  /// wallet's clock decides, and it may have begun to sign before: the
  /// request stays pending until the wallet's answer (CONNECT §6.7).
  bool pastEnd(Uint8List requestId) {
    final t = _terms[hexOf(requestId)];
    return t != null && _clock() > t.expires;
  }

  /// Whether [requestId] can be cancelled: it is unanswered, the person has
  /// not cancelled it, and the wallet declared `lifecycle` (CONNECT §6.7).
  bool canCancel(Uint8List requestId) {
    final r = _tracked(requestId);
    return _lifecycle &&
        !_leaving &&
        r != null &&
        _open.contains(r.state) &&
        _pending(requestId) &&
        !cancelling(requestId);
  }

  static const _open = {
    RequestPhase.sending,
    RequestPhase.sendFailed,
    RequestPhase.waiting,
  };

  /// Questions the wallet has not answered (CONNECT §6.4).
  int get pendingQueries => _session?.info().pendingQueries.length ?? 0;

  bool _pending(Uint8List requestId) =>
      _session?.info().pendingRequests.any((id) => listEquals(id, requestId)) ?? false;

  /// The requests [canCancel] admits.
  List<Uint8List> get cancellable => [
        for (final r in requests)
          if (canCancel(r.id)) r.id,
      ];

  /// Takes back [requestId] (CONNECT §6.7): a RequestWithdraw, saved in the
  /// same write as the mark that the person cancelled it, and behind it a
  /// question what became of the request, since a wallet that never received
  /// it sends no answer to the withdrawal alone. Nothing is recorded as
  /// unpaid here: the request ends by the wallet's answer, which can be that
  /// it was paid ([paidAnyway]). Returns words for a refusal, or null once
  /// both are queued.
  Future<String?> cancelRequest(Uint8List requestId) async {
    if (_leaving) return walletLeavingWords;
    if (!canCancel(requestId)) return 'This request can no longer be cancelled.';
    final why = _askEnded(requestId, withdraw: true);
    if (why != null) return why;
    notifyListeners();
    await _flushOutbox();
    notifyListeners();
    return null;
  }

  /// Requests whose end was asked about in this run ([_askEnded]).
  final Set<String> _askedEnded = {};

  /// Seals and queues the question what became of [requestId], after its
  /// withdrawal when [withdraw]. An unknown answer (§6.4 state 6) makes the
  /// wallet refuse the request if it arrives later, so this is asked only
  /// about one that was cancelled or is past its end.
  String? _askEnded(Uint8List requestId, {required bool withdraw}) {
    final s = _session!;
    final key = hexOf(requestId);
    final id = RequestId(requestId: requestId);
    _askedEnded.add(key);
    try {
      if (withdraw) {
        final w = s.withdrawRequest(id);
        _outbox.add(StoredFrame(w.id, w.frame));
        _terms[key] = RequestTerms(_terms[key]!.expires, cancelled: true);
      }
      final q = s.queryRequestStatus(id).outgoing;
      _outbox.add(StoredFrame(q.id, q.frame));
    } on ConnectErrorException catch (e) {
      return describeConnectError(e);
    }
    return null;
  }

  /// Asks once in each run about every open request that was cancelled or is
  /// past its end: the withdrawal or its answer can be lost at the directory
  /// (CONNECT §3), and such a request otherwise stays open for good.
  void _askAboutEnded() {
    for (final e in _terms.entries.toList()) {
      final r = requests.where((r) => hexOf(r.id) == e.key).firstOrNull;
      if (r == null ||
          _askedEnded.contains(e.key) ||
          !(e.value.cancelled || pastEnd(r.id)) ||
          !_open.contains(r.state) ||
          _unsent(r.id) != null ||
          !_pending(r.id)) {
        continue;
      }
      _askEnded(r.id, withdraw: e.value.cancelled);
    }
  }

  /// Forgets the terms of [requestId] once the wallet's answer ended it; one
  /// that was cancelled and paid is told ([paidAnyway]). Called after the
  /// answer's handler, which reads [cancelling].
  void _settle(Uint8List requestId) {
    final r = _tracked(requestId);
    if (r == null || _open.contains(r.state) || r.state == RequestPhase.builtUnsent) return;
    final t = _terms.remove(hexOf(requestId));
    if (t != null && t.cancelled && r.state == RequestPhase.broadcast) {
      paidAnyway.add(hexOf(requestId));
    }
  }

  /// Asks the wallet what its record says became of [requestId] (CONNECT
  /// §6.4). Only to a wallet that declared `queries`; the core refuses it
  /// otherwise. Returns words for a refusal, or null once the query is
  /// sealed and queued; its answer reaches [onRequestStatus].
  /// The request code (CONNECT §6.2.1) of [requestId] in the paired
  /// session: four characters the wallet shows on its approval screen for
  /// the same request. Null while unpaired, and for a session restored from
  /// state written before request codes existed, which the core refuses
  /// (`ConnectErrorExceptionState`).
  String? requestCodeOf(Uint8List requestId) {
    final s = _session;
    if (s == null) return null;
    try {
      return s.requestCode(RequestId(requestId: requestId)).code;
    } on ConnectErrorException {
      return null;
    }
  }

  /// Whether the paired session sent [requestId]: false for one sealed from
  /// a state that was not saved before the app stopped, which never left
  /// (CONNECT §3). Null when no wallet is paired or the session cannot say.
  bool? sentRequest(Uint8List requestId) {
    final s = _session;
    if (s == null || phase != Phase.paired) return null;
    try {
      return s.sentRequest(RequestId(requestId: requestId));
    } on Object {
      return null;
    }
  }

  Future<String?> queryRequestStatus(Uint8List requestId) =>
      _query((s) => s.queryRequestStatus(RequestId(requestId: requestId)));

  /// Asks where [txids] (32 bytes each, explorer byte order; 1..=90,
  /// distinct) stand in the wallet's history (CONNECT §6.5). As
  /// [queryRequestStatus]; the answer reaches [onTxStatus].
  Future<String?> queryTxStatus(List<Uint8List> txids) =>
      _query((s) => s.queryTxStatus(TxIds(txids: txids)));

  /// Whether the paired wallet takes the access modules (ACCESS §1), and
  /// so may be asked for an address of this session's own ([askAddress]).
  bool get givesAddress =>
      phase == Phase.paired && _session != null && (wallet?.access ?? false);

  /// Asks the paired wallet for this session's own address (ACCESS §4):
  /// an AddressQuery when the session holds `address`, otherwise an
  /// AccessRequest for it, which the person approves in the wallet; the
  /// address is asked for once that grant arrives. Returns words for a
  /// refusal, or null once sealed and queued; the answer sets
  /// [walletAddress], or [addressRefused].
  Future<String?> askAddress() async {
    final s = _session;
    if (s == null || phase != Phase.paired) return 'No wallet is paired.';
    if (!givesAddress) return describeConnectError(const ConnectErrorExceptionAccessUnsupported());
    if (_leaving) return walletLeavingWords;
    final Outgoing out;
    try {
      out = (s.info().granted & accessAddressBit) != 0
          ? s.queryAddress().outgoing
          : s.requestAccess(accessAddressBit).outgoing;
    } on ConnectErrorException catch (e) {
      return describeConnectError(e);
    }
    _outbox.add(StoredFrame(out.id, out.frame));
    addressAsked = true;
    addressRefused = false;
    if (_session == s) await _flushOutbox();
    notifyListeners();
    return null;
  }

  Future<String?> _query(QuerySent Function(Session s) seal) async {
    final s = _session;
    if (s == null || phase != Phase.paired) return 'No wallet is paired.';
    if (_leaving) return walletLeavingWords;
    if (!answersQueries) return describeConnectError(const ConnectErrorExceptionQueriesUnsupported());
    final QuerySent q;
    try {
      q = seal(s);
    } on ConnectErrorException catch (e) {
      return describeConnectError(e);
    }
    // Sealed and queued with no await between, as a payment request is.
    _outbox.add(StoredFrame(q.outgoing.id, q.outgoing.frame));
    if (_session == s) await _flushOutbox();
    notifyListeners();
    return null;
  }

  StoredFrame? _unsent(Uint8List requestId) {
    final key = hexOf(requestId);
    return _outbox
        .where((f) => f.request != null && hexOf(f.request!) == key)
        .firstOrNull;
  }

  TrackedRequest? _tracked(Uint8List requestId) {
    final key = hexOf(requestId);
    return requests.where((x) => hexOf(x.id) == key).firstOrNull;
  }

  /// The request [requestId] as this app tracks it, or null.
  TrackedRequest? tracked(Uint8List requestId) => _tracked(requestId);

  /// Stops showing [requestId], a request withdrawn before any frame for it
  /// left ([_kept]) and shown from its keeper's record ([showPast]). One
  /// with a frame still queued is left as it is.
  void withdrawShown(Uint8List requestId) {
    if (_unsent(requestId) != null) return;
    final before = requests.length;
    requests.removeWhere((x) => listEquals(x.id, requestId));
    if (requests.length != before) notifyListeners();
  }

  /// Shows requests kept from earlier runs (BillBook's direct payments).
  /// One already tracked with its payments is left as it is. One tracked
  /// without them (restored pending from the session, or first seen in a
  /// wallet answer) takes the kept payments and time and keeps its state,
  /// txid and reason, except that a transaction only the kept record names
  /// stands, with the state kept beside it. Any other is added as kept.
  /// Newest first; requests with no time keep their order after the rest.
  void showPast(Iterable<TrackedRequest> past) {
    for (final p in past) {
      final i = requests.indexWhere((x) => listEquals(x.id, p.id));
      if (i < 0) {
        requests.add(p);
        continue;
      }
      final now = requests[i];
      if (now.payments.isNotEmpty || now.swap != null) continue;
      final said = now.txid == null && p.txid != null ? p : now;
      requests[i] = TrackedRequest(p.id, p.payments)
        ..state = said.state
        ..txid = said.txid
        ..reason = said.reason
        ..code = now.code ?? p.code
        ..sentAt = p.sentAt;
    }
    final order = {for (final (i, r) in requests.indexed) r: i};
    requests.sort((a, b) {
      final (x, y) = (a.sentAt, b.sentAt);
      if (x != null && y != null && x != y) return y.compareTo(x);
      if ((x == null) != (y == null)) return x == null ? 1 : -1;
      return order[a]!.compareTo(order[b]!);
    });
    notifyListeners();
  }

  Future<void> _send(TrackedRequest r) async {
    final f = _unsent(r.id);
    if (f == null) return;
    r.state = RequestPhase.sending;
    notifyListeners();
    await _flushOutbox();
    if (_outbox.contains(f)) {
      r.state = RequestPhase.sendFailed;
      notifyListeners();
      return;
    }
    notifyListeners();
    // The request is at the mailbox: bring the wallet on this phone to the
    // front, where it reads it and shows its approval screen. Where it
    // cannot be opened, "Open <wallet>" stays on the settle screen.
    await openWallet();
  }

  /// Stores one outbox frame at the mailbox and drops it from the outbox.
  /// A 409 counts as stored: ids are never reused, so it is an earlier
  /// attempt of this same frame having landed. Returns false when the
  /// mailbox could not be reached; the frame stays queued. A frame whose id
  /// other bytes hold ([MailboxException.idTaken]) is dropped, so the frames
  /// after it are sent. Its request reads as waiting, not as unsent: the
  /// mailbox may have handed the wallet an earlier copy, and only the
  /// wallet's record says what became of it (CONNECT §6.4).
  Future<bool> _put(StoredFrame f) async {
    final r = f.request == null ? null : _tracked(f.request!);
    try {
      await _mailbox.put(f.id, f.frame);
    } on MailboxException catch (e) {
      if (!e.idTaken) {
        if (r != null) r.state = RequestPhase.sendFailed;
        return false;
      }
      error = 'A message to the wallet could not be delivered. If a request '
          'stays unanswered, check the wallet before paying again.';
    }
    if (r != null &&
        (r.state == RequestPhase.sending || r.state == RequestPhase.sendFailed)) {
      r.state = RequestPhase.waiting;
    }
    _noteActive();
    if (_outbox.remove(f) && _session != null) await _persist();
    return true;
  }

  /// Sends the outbox in order, stopping at the first frame the mailbox does
  /// not take. Frames no completed save holds are saved first; when that
  /// save fails nothing is sent. Nothing is saved or sent while a request is
  /// being kept ([_keeping]); its own send flushes after. Nothing is sent to
  /// a wallet that disconnected ([walletLeaving]).
  Future<void> _flushOutbox() async {
    if (_session == null || _leaving || _keeping.isNotEmpty) return;
    _retime(); // a frame that fails to send is tried again after [pollEvery]
    if (_outbox.any((f) => !_durable.contains(f))) {
      try {
        await _persist();
      } on Exception {
        return;
      }
    }
    for (final f in List.of(_outbox)) {
      if (!_outbox.contains(f)) continue;
      if (!_durable.contains(f)) return;
      if (!await _put(f)) return;
    }
  }

  /// Sends Revoke and deletes the session keys here.
  ///
  /// The revoked session is saved with its Revoke frame before the frame
  /// is sent (CONNECT §3), and the record is deleted once it is sent; a
  /// Revoke not sent stays saved and is sent by the next [open].
  Future<void> disconnect() async {
    final s = _session;
    final sid = sessionId;
    Outgoing? out;
    if (s != null) {
      try {
        out = s.revoke();
      } on Object {
        // Keys are deleted locally regardless.
      }
    }
    _reset();
    if (s == null || out == null) {
      await _persist();
      return;
    }
    final f = StoredFrame(out.id, out.frame);
    await _write(StoredSession(s.toBytes().bytes, outbox: [f], sessionId: sid));
    await _sendRevoke([f]);
  }

  /// Sends the saved Revoke frames of a disconnected session, then deletes
  /// the record; frames not sent stay saved and are sent again by the next
  /// [startPairing] in this run or the next [open].
  Future<void> _sendRevoke(List<StoredFrame> frames) async {
    try {
      for (final f in frames) {
        try {
          await _mailbox.put(f.id, f.frame);
        } on MailboxException catch (e) {
          // Never storable: there is nothing to keep the record for.
          if (!e.idTaken) rethrow;
        }
      }
    } on Object {
      _revokeLeft = frames;
      return;
    }
    // A pairing begun meanwhile writes its own record over this one.
    if (_session == null && _unconfirmed == null) await _write(null);
  }

  // ------------------------------------------------------------- polling

  /// The [error] a failed poll set; a later poll that reaches the mailbox
  /// clears it, and leaves any other error in place.
  String? _mailboxError;

  Future<void> poll() async {
    if (_polling) return;
    _polling = true;
    try {
      final reaches = phase == Phase.offering || phase == Phase.paired;
      if (awaitingReturn && phase == Phase.confirming) {
        if (_clock() > (offerExpiry ?? 0)) await _expireHandoff();
        return;
      }
      if (phase == Phase.offering) {
        await _pollPairing();
      } else if (phase == Phase.paired) {
        await _pollSession();
      }
      if (reaches && error != null && error == _mailboxError) {
        error = null;
        notifyListeners();
      }
      if (reaches) _mailboxError = null;
    } on MailboxException catch (e) {
      _fail(e);
      _mailboxError = error;
    } on ConnectErrorException catch (e) {
      _fail(e);
    } on Exception catch (e) {
      // a save that failed: what was fetched stays in the saved inbox
      error = 'Could not save: $e';
      notifyListeners();
    } finally {
      _polling = false;
    }
  }

  /// Order: deletes left from before are retried, frames fetched before a
  /// stop are consumed, then new frames are fetched — each saved to the
  /// inbox, with its id on the delete list, before it is deleted at the
  /// directory and before the session sees it (CONNECT §3) — then the
  /// outbox (with any replies just queued) is sent.
  ///
  /// While a round of GETs brings a frame, another follows ([_roundIds]),
  /// once what the frame made this app send (a rekey accept, an address
  /// query) is sent.
  Future<void> _pollSession() async {
    final s = _session;
    if (s == null) return;
    await _flushDeletes();
    for (;;) {
      final f = _inbox.where((f) => !identical(f, _revoke)).firstOrNull;
      if (f == null) break;
      if (await _consume(s, f, restored: true) == _Took.stop) return;
    }
    if (_revoke != null) return _readBehindRevoke(s);
    final now = _clock();
    final window = _pollWindow();
    final stored = <String>{}, seen = <String>{};
    for (var first = true;; first = false) {
      final found = await _fetchAll(s,
          _roundIds(s, first ? window : nextPollWindow, first: first, stored: stored, seen: seen));
      if (_session == s && !_disposed && _revoke != null) return _readBehindRevoke(s);
      if (found == null) return;
      // Only a poll that read every id counts; one that failed or was cut
      // short leaves the next poll as wide.
      if (first && window == widePollWindow) _lastWidePoll = now;
      if (!found.any) break;
      await _flushOutbox();
      if (_session != s || _disposed) return;
    }
    if (window != nextPollWindow) _lastShortPoll = now;
    if (_session == s) {
      // The first ask stamps when the epoch (or a resent offer) started; it
      // is saved, so a relaunch before the next save does not restart the
      // clock (CONNECT §5.3).
      final before = s.toBytes().bytes;
      if (s.rekeyDue(_clock())) {
        final out = s.startRekey(_clock());
        _outbox.add(StoredFrame(out.id, out.frame));
        await _persist();
      } else if (!listEquals(before, s.toBytes().bytes)) {
        await _persist();
      }
      _askAboutEnded();
    }
    if (_session == s) await _flushOutbox();
    notifyListeners();
  }

  /// Ids of the current epoch read behind a Revoke: MAX_SKIP + 1, all the
  /// session can open (CONNECT §5.2, §5.4).
  static const int behindWindow = 65;

  /// Reads what the wallet sent before the Revoke held in [_revoke], acts on
  /// it, then deletes the session (CONNECT §5.4): the next [behindWindow] ids
  /// of the current epoch and those of stored keys, again after each round in
  /// which a frame opened. A round that cannot be finished (the mailbox is
  /// out of reach, an answer cannot be kept, the app stops) leaves the
  /// Revoke in the saved inbox, and the next poll starts over.
  Future<void> _readBehindRevoke(Session s) async {
    final gone = _revoke!;
    for (;;) {
      final p = s.pollIds(behindWindow);
      final r = await _fetchAll(s, [
        for (final id in [...p.stored, ...p.current])
          if (!listEquals(id, gone.id)) id,
      ]);
      if (r == null) return;
      if (!r.opened) break;
    }
    s.acceptRevoke();
    await _walletGone();
  }

  Future<void> _walletGone() async {
    _reset();
    await _persist();
    _fail(const ConnectErrorExceptionRevoked());
  }

  /// Reads [ids] and hands each frame found to [s], in order. Whether any was
  /// found and any opened, or null when [s] ended, a handler kept its frame, a
  /// Revoke must wait for others ([_revoke]), or this controller was disposed.
  Future<({bool any, bool opened})?> _fetchAll(Session s, List<Uint8List> ids) async {
    final fetch = _Fetches(_mailbox, ids, getsInFlight, () => _session == s && !_disposed);
    var found = false, opened = false;
    try {
      for (var i = 0; i < ids.length; i++) {
        final id = ids[i];
        if (_session != s || _disposed) return null;
        final frame = await fetch.answer(i);
        if (frame == null || _session != s) continue;
        found = true;
        final f = StoredFrame(id, frame);
        _inbox.add(f);
        _deletes.add(id);
        await _persist();
        await _flushDeletes();
        if (_session != s) return null;
        switch (await _consume(s, f, restored: false)) {
          case _Took.opened:
            opened = true;
          case _Took.refused:
            break;
          case _Took.stop:
            return null;
        }
      }
    } finally {
      fetch.stop();
    }
    return _session == s && !_disposed ? (any: found, opened: opened) : null;
  }

  /// The ids one round of a poll reads, of each live epoch: one epoch, or two
  /// while the one before the last rekey is kept (CONNECT §5.3).
  ///
  /// The [first] round reads the next [window] ids, and with a window above
  /// [nextPollWindow] the ids of stored keys, those a later frame passed over
  /// (§5.2). A later round reads the next id when this poll has not read it
  /// yet, and once each id a frame of this poll passed over: frames are
  /// stored in the order they are sent, so by then it holds its frame, or the
  /// frame is lost. No id is read a third time, so what a directory answers
  /// cannot keep a poll going.
  ///
  /// The previous epoch comes first: a rekey opened in the current one ends
  /// it. [stored] and [seen] hold what earlier rounds met, and are added to.
  static List<Uint8List> _roundIds(Session s, int window,
      {required bool first, required Set<String> stored, required Set<String> seen}) {
    final p = s.pollIds(window);
    bool passed(Uint8List id) {
      final now = stored.add(hexOf(id));
      return first ? window > nextPollWindow : now;
    }

    return [
      ...p.previous.where((id) => seen.add(hexOf(id))),
      ...p.stored.where(passed),
      ...p.current.where((id) => seen.add(hexOf(id))),
    ];
  }

  /// The ids a poll reads first. A regular one reads the next id of each
  /// live epoch. Every [shortPollEvery] seconds one reads the next
  /// [shortPollWindow] and the skipped ids. Once per run, and every
  /// [widePollEvery] seconds after, one reads every id the session can still
  /// open (`poll_ids` caps the window at MAX_SKIP + 1, core/src/session.rs).
  /// A frame lost at the directory (a restart of its store, or retention,
  /// CONNECT §3) leaves the next id empty, so a regular poll reads no later
  /// frame; the short poll passes up to three lost in a row, and only the
  /// wide one passes more.
  int _pollWindow() {
    if (!_within(_lastWidePoll, widePollEvery)) return widePollWindow;
    if (!_within(_lastShortPoll, shortPollEvery)) return shortPollWindow;
    return nextPollWindow;
  }

  /// Ids of each live epoch a regular poll reads.
  static const int nextPollWindow = 1;

  /// Ids of each live epoch read once every [shortPollEvery] seconds.
  static const int shortPollWindow = 4;

  /// Seconds between polls of [shortPollWindow] ids.
  static const int shortPollEvery = 60;

  /// Time between polls of a paired session with nothing to send and no
  /// recent frame.
  static const Duration idlePollEvery = Duration(seconds: 5);

  /// Seconds after a frame was sent or received, or the app was opened or
  /// came to the front, in which a paired session polls every [pollEvery].
  static const int activeFor = 120;

  /// A window above `poll_ids`'s cap, so the session returns all it can open.
  static const int widePollWindow = 1 << 16;

  /// Seconds between wide polls in one run.
  static const int widePollEvery = 1800;

  /// GETs of one poll out at once. Each is a round trip through the
  /// Oblivious HTTP relay; in sequence, a wide poll of `MAX_SKIP` + 1 ids
  /// costs that many round trips before a frame past the first empty id is
  /// read again.
  static const int getsInFlight = 8;

  /// Deletes each frame on the delete list at the directory. One that fails
  /// stays listed and is tried again on the next poll; the frame it names is
  /// already stored here, and the directory drops it after its retention.
  Future<void> _flushDeletes() async {
    final before = _deletes.length;
    for (final id in List.of(_deletes)) {
      try {
        await _mailbox.delete(id);
      } on MailboxException {
        break;
      }
      _deletes.remove(id);
    }
    if (_deletes.length != before) await _persist();
  }

  /// Hands one inbox frame to the session and saves the result, with the
  /// frame removed and any reply queued, in one write. A frame the session
  /// refuses is dropped: a refused frame leaves the session unchanged, and
  /// a frame already consumed no longer decrypts. [_Took.stop] when the
  /// session ended, when a handler failed and the frame was kept for the next
  /// poll, and for a Revoke that must wait for frames sent before it, which
  /// stays in the inbox as [_revoke].
  Future<_Took> _consume(Session s, StoredFrame f, {required bool restored}) async {
    Event? ev;
    final before = s.toBytes().bytes;
    try {
      ev = s.receive(Fetched(id: f.id, frame: f.frame));
    } on ConnectErrorExceptionCrypto {
      // A restored frame that no longer decrypts was consumed before the
      // stop; only a fresh one is worth telling the person about.
      if (!restored) error = describeConnectError(const ConnectErrorExceptionCrypto());
    } on ConnectErrorException catch (e) {
      error = describeConnectError(e);
    }
    if (ev is EventRevokeBehind) {
      _revoke = f;
      _leaving = true;
      _noteActive();
      notifyListeners();
      return restored ? _Took.opened : _Took.stop;
    }
    _inbox.remove(f);
    if (ev is EventRevoked && _inbox.isNotEmpty) {
      // The current epoch misses nothing, and an answer that could not be kept
      // (one of the previous epoch) is still saved here: it is acted on
      // before the session is deleted.
      _session = Session.fromBytes(SessionBytes(bytes: before));
      _leaving = true;
      _inbox.add(f);
      await _persist();
      return _Took.stop;
    }
    final after = s.toBytes().bytes;
    // A frame that opened advanced the session, whatever its body.
    if (!listEquals(before, after)) _noteActive();
    final saves = _saves;
    /// A handler that failed: the answer is not consumed. When nothing was
    /// sealed while the handler ran, the session goes back to its state
    /// before this frame, which stays first in the inbox for the next poll.
    /// Otherwise going back would reuse a sealed frame's key, or leave a
    /// save begun meanwhile holding the frame as consumed, and the answer
    /// is consumed with the failure shown.
    bool undo(Object e) {
      error = 'Could not record the wallet\'s answer: $e';
      if (_session != s ||
          !listEquals(s.toBytes().bytes, after) ||
          _saves != saves) {
        return false;
      }
      _session = Session.fromBytes(SessionBytes(bytes: before));
      // A Revoke that waits is read again first: the session made here does
      // not know of it, and a rekey read before it would drop its epoch.
      final gone = _revoke;
      _revoke = null;
      _inbox.insert(gone == null ? 0 : _inbox.indexOf(gone) + 1, f);
      notifyListeners();
      return true;
    }

    switch (ev) {
      case EventRevoked():
        await _walletGone();
        return _Took.stop;
      case EventRekeyed(:final reply?):
        _outbox.add(StoredFrame(reply.id, reply.frame));
      case EventPaymentResult(:final result):
        _applyResult(result);
        final handler = onResult;
        if (handler != null) {
          try {
            await handler(result);
          } on Object catch (e) {
            if (undo(e)) return _Took.stop;
          }
        }
        final key = hexOf(result.requestId);
        _outbox.removeWhere((x) => x.request != null && hexOf(x.request!) == key);
        _settle(result.requestId);
      case EventSwapPaymentResult(:final result):
        _applySwapResult(result);
        final handler = onSwapResult;
        if (handler != null) {
          try {
            await handler(result);
          } on Object catch (e) {
            if (undo(e)) return _Took.stop;
          }
        }
        final key = hexOf(result.requestId);
        _outbox.removeWhere((x) => x.request != null && hexOf(x.request!) == key);
        _settle(result.requestId);
      case EventRequestStatus(:final answer):
        _applyRequestStatus(answer);
        final handler = onRequestStatus;
        final sid = sessionId;
        if (handler != null && sid != null) {
          try {
            await handler(answer, sid);
          } on Object catch (e) {
            if (undo(e)) return _Took.stop;
          }
        }
        _settle(answer.requestId);
      case EventTxStatus(:final answer):
        final landed = _cancelledIn(answer);
        final handler = onTxStatus;
        final sid = sessionId;
        if (handler != null && sid != null) {
          try {
            await handler(answer, sid);
          } on Object catch (e) {
            if (undo(e)) return _Took.stop;
          }
        }
        for (final id in landed) {
          _terms.remove(id);
          paidAnyway.add(id);
        }
      case EventAccessGrant(:final grant):
        // A grant that holds `address` while one is wanted: ask for it now,
        // sealed in this same step. One without it answers the ask.
        if (addressAsked && walletAddress == null && !_leaving) {
          if ((grant.granted & accessAddressBit) != 0) {
            try {
              final q = s.queryAddress();
              _outbox.add(StoredFrame(q.outgoing.id, q.outgoing.frame));
            } on ConnectErrorException catch (e) {
              error = describeConnectError(e);
              addressAsked = false;
            }
          } else if (!grant.withdrawal) {
            addressAsked = false;
            addressRefused = true;
          }
        }
        if ((grant.granted & accessAddressBit) == 0) walletAddress = null;
      case EventAddress(:final answer):
        walletAddress = answer.address;
        addressAsked = false;
        addressRefused = false;
      case EventRekeyed():
      case EventAccessRequest():
      case EventAddressQuery():
      case EventSignInRequest():
      case EventSignInPending():
      case EventSignIn():
      case EventHistoryQuery():
      case EventHistory():
      case EventRequestStatusQuery():
      case EventTxStatusQuery():
      case EventPaymentRequest():
      case EventSwapPaymentRequest():
      case EventRequestWithdrawn():
      case EventPairingConfirmed(): // [awaitingWallet] reads it from the session
      case EventRevokeBehind(): // returned above
      case EventIgnored():
      case null:
        break;
    }
    await _persist();
    return listEquals(before, after) ? _Took.refused : _Took.opened;
  }

  /// The cancelled requests, in hex, whose named transaction [a] shows mined.
  List<String> _cancelledIn(TxStatusAnswer a) {
    final mined = {
      for (final e in a.entries)
        if (e.state == TxState.mined) hexOf(e.txid),
    };
    return [
      for (final r in requests)
        if (cancelling(r.id))
          if (r.txid ?? namedTxid?.call(r.id) case final txid? when mined.contains(hexOf(txid)))
            hexOf(r.id),
    ];
  }

  void _applySwapResult(SwapPaymentResult res) => _applyResult(PaymentResult(
        requestId: res.requestId,
        status: res.status,
        txid: res.txid,
        reason: res.reason,
      ));

  /// Moves [r] to what the wallet says of it now ([said], naming [txid] when
  /// it gave one). Once the wallet named a transaction for a request, a later
  /// declined, not built or never received contradicts it: the request is
  /// held as built, not sent, with the transaction it named (CONNECT §6.4).
  /// Expired is no contradiction.
  void _take(TrackedRequest r, RequestPhase said, Uint8List? txid) {
    final before = r.txid ?? namedTxid?.call(r.id);
    final retracts = before != null &&
        const {
          RequestPhase.declined,
          RequestPhase.notBuilt,
          RequestPhase.neverReceived,
        }.contains(said);
    r
      ..state = retracts ? RequestPhase.builtUnsent : said
      ..txid = txid ?? before;
  }

  static Uint8List? _named(Uint8List txid) => txid.any((b) => b != 0) ? txid : null;

  void _applyResult(PaymentResult res) {
    var r = _tracked(res.requestId);
    if (r == null) {
      r = TrackedRequest(res.requestId, const [])
        ..code = requestCodeOf(res.requestId);
      requests.insert(0, r);
    }
    _take(
      r,
      switch (res.status) {
        ResultStatus.broadcast => RequestPhase.broadcast,
        ResultStatus.declined => RequestPhase.declined,
        ResultStatus.notBuilt => RequestPhase.notBuilt,
        ResultStatus.builtUnsent => RequestPhase.builtUnsent,
      },
      _named(res.txid),
    );
    r.reason = res.reason;
  }

  /// A request this pairing tracks takes the state the wallet's record
  /// gives it (CONNECT §6.4, [_take]). Requests from an earlier pairing are
  /// not tracked here, so none of them is changed. Waiting (state 7) says
  /// what was so when it was sealed and moves nothing: an open request goes
  /// on waiting, and one with a result or a transaction keeps it (§6.7).
  void _applyRequestStatus(RequestStatusAnswer a) {
    final r = _tracked(a.requestId);
    if (r == null || a.state == RequestState.waiting) return;
    _take(
      r,
      switch (a.state) {
        RequestState.broadcast || RequestState.mined => RequestPhase.broadcast,
        RequestState.declined => RequestPhase.declined,
        RequestState.notBuilt => RequestPhase.notBuilt,
        RequestState.builtUnsent => RequestPhase.builtUnsent,
        RequestState.expired => RequestPhase.expired,
        RequestState.unknown => RequestPhase.neverReceived,
        RequestState.waiting => r.state,
      },
      _named(a.txid),
    );
  }

  /// Set by [dispose]: a poll still waiting on the mailbox fetches no further
  /// id, and nothing is announced to listeners that are gone.
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _pairing?.close();
    _returning?.close();
    _mailbox.close();
    super.dispose();
  }
}

/// What became of a frame handed to the session ([ConnectController._consume]).
enum _Took {
  /// It opened and was acted on.
  opened,

  /// It did not open, or was refused; the session is unchanged.
  refused,

  /// This poll goes no further.
  stop,
}

/// GETs of [ids], at most [inFlight] out at once, started in id order;
/// [answer] gives the i-th answer, or its error, in any order of arrival.
/// A GET starts only while [_go] holds and before [stop].
class _Fetches {
  _Fetches(this._mailbox, this._ids, int inFlight, this._go)
      : _answers = List.generate(_ids.length, (_) => Completer<Uint8List?>()) {
    for (final c in _answers) {
      c.future.ignore(); // an answer never read is not an unhandled error
    }
    for (var k = 0; k < inFlight && k < _ids.length; k++) {
      _start();
    }
  }

  final Mailbox _mailbox;
  final List<Uint8List> _ids;
  final bool Function() _go;
  final List<Completer<Uint8List?>> _answers;
  var _next = 0;
  var _stopped = false;

  void _start() {
    if (_stopped || _next >= _ids.length || !_go()) return;
    final i = _next++;
    _mailbox.get(_ids[i]).then(_answers[i].complete, onError: _answers[i].completeError).whenComplete(_start);
  }

  Future<Uint8List?> answer(int i) => _answers[i].future;

  void stop() => _stopped = true;
}
