/// The app's route over Tor: an [http.Client] whose every request goes
/// through the native library's embedded Tor client (`tor_http`).
library;

import 'dart:async';

import 'package:http/http.dart' as http;

import 'ffi/splitz_native.dart' as native;
import 'ffi/splitz_native.dart'
    show TorHeader, TorRequest, TorResponse, TorStatus, TorErrorException,
        TorErrorExceptionRefused;

/// `tor_http` of the native binding.
typedef TorHttp = Future<TorResponse> Function(TorRequest request);

/// `tor_start` of the native binding.
typedef TorStart = Future<TorStatus> Function(String dataDir);

/// `tor_status` of the native binding.
typedef TorStatusOf = TorStatus Function();

/// Sends each request over Tor and never directly.
///
/// A request made while Tor is off, starting or failed waits for
/// [ready]: Tor is started (or the start in flight joined) first, and the
/// request is sent only once it is ready. The native library accepts only
/// `https://` URLs and GET, POST, PUT and DELETE; a request it refuses
/// throws an [ArgumentError], which is never worth repeating. Every other
/// failure throws an [http.ClientException], as [http.Client] does, so
/// `callRetrying` repeats it. Redirects are not followed.
class TorRoute extends http.BaseClient {
  TorRoute({
    required Future<String> Function() dataDir,
    TorHttp? send,
    TorStart? start,
    TorStatusOf? status,
  })  : _dataDir = dataDir,
        _send = send ?? native.torHttp,
        _start = start ?? native.torStart,
        _status = status ?? native.torStatus;

  final Future<String> Function() _dataDir;
  final TorHttp _send;
  final TorStart _start;
  final TorStatusOf _status;
  Future<void>? _starting;

  /// Completes once Tor can carry a request, starting it if needed. Throws
  /// an [http.ClientException] when the start fails; the next call starts
  /// again.
  Future<void> ready() {
    if (_status() == TorStatus.ready) return Future.value();
    return _starting ??= _startOnce().whenComplete(() => _starting = null);
  }

  Future<void> _startOnce() async {
    final TorStatus s;
    try {
      s = await _start(await _dataDir());
    } on TorErrorException catch (e) {
      throw http.ClientException('Tor did not start: $e');
    }
    if (s != TorStatus.ready) {
      throw http.ClientException('Tor did not start: $s');
    }
  }

  /// Calls [ready] until it succeeds, [delay] apart. Holds the caller for
  /// as long as Tor cannot start; nothing is sent another way meanwhile.
  Future<void> readyHolding({
    Duration delay = const Duration(seconds: 5),
  }) async {
    while (true) {
      try {
        return await ready();
      } on http.ClientException {
        await Future<void>.delayed(delay);
      }
    }
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _sendOn(request, '');

  /// A client whose requests to one host share a circuit of their own,
  /// apart from this route's other requests to that host.
  http.Client isolated(String circuit) => _CircuitClient(this, circuit);

  Future<http.StreamedResponse> _sendOn(http.BaseRequest request, String circuit) async {
    final body = await request.finalize().toBytes();
    await ready();
    final headers = [
      for (final e in request.headers.entries)
        TorHeader(name: e.key, value: e.value),
    ];
    final TorResponse r;
    try {
      r = await _send(TorRequest(
          method: request.method,
          url: request.url.toString(),
          headers: headers,
          body: body,
          circuit: circuit));
    } on TorErrorExceptionRefused catch (e) {
      throw ArgumentError('not sent over Tor: ${e.detail}');
    } on TorErrorException catch (e) {
      throw http.ClientException('$e', request.url);
    }
    return http.StreamedResponse(
      Stream.value(r.body),
      r.status,
      contentLength: r.body.length,
      request: request,
      headers: joinHeaders(r.headers),
    );
  }
}

class _CircuitClient extends http.BaseClient {
  _CircuitClient(this._route, this._circuit);
  final TorRoute _route;
  final String _circuit;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _route._sendOn(request, _circuit);
}

/// Response headers keyed by lower-case name, repeated names joined with
/// `,` as [http.Client] joins them.
Map<String, String> joinHeaders(List<TorHeader> headers) {
  final out = <String, String>{};
  for (final h in headers) {
    final k = h.name.toLowerCase();
    final prior = out[k];
    out[k] = prior == null ? h.value : '$prior,${h.value}';
  }
  return out;
}
