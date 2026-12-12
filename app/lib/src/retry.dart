/// Repeating an HTTP request whose connection failed before any answer.
library;

import 'dart:async';

import 'package:http/http.dart' as http;

/// Calls made in all when the connection fails before an answer.
const int connectAttempts = 3;

/// Runs [call] with a 15 s limit. A connection that fails before any answer
/// (reset, refused, closed, or no answer within the limit) is tried again,
/// [connectAttempts] calls in all, [delay] apart. A timeout is tried again
/// once: the next call opens a fresh connection, and a second timeout is
/// final, so a dead network fails within 30 s. Only for requests that are
/// safe to repeat. Throws the last failure.
Future<http.Response> callRetrying(
  Future<http.Response> Function() call, {
  Duration delay = const Duration(milliseconds: 300),
}) async {
  var timedOut = false;
  for (var i = 1; ; i++) {
    try {
      return await call().timeout(const Duration(seconds: 15));
    } on TimeoutException {
      if (timedOut || i >= connectAttempts) rethrow;
      timedOut = true;
    } on Exception {
      if (i >= connectAttempts) rethrow;
    }
    await Future<void>.delayed(delay);
  }
}
