/// The bill relay a build names, over the app's one route (SPEC §15.5).
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:splitz_host/splitz_host.dart';

import '../retry.dart';
import '../tor_route.dart';

/// The relay at [defined] (`--dart-define=SPLITZ_BILL_RELAY=…`), reached
/// over [client], or null when the build names none: bills then travel
/// only by scan (§11.2). A build that is not a debug build reaches it only
/// over https. Both calls go through [client], so they take the wallet's
/// route (Tor in release, docs/APP.md §2) and fail while it is down rather
/// than leave direct. Each answer's body is read whatever its status, as
/// §15.5 asks; a call whose connection fails before an answer is tried
/// again ([callRetrying]): a fetch changes nothing and a push is
/// idempotent (§15.5).
SplitsRelay? chooseBillRelay({
  required String defined,
  required http.Client client,
  required bool debug,
}) {
  final given = defined.trim();
  if (given.isEmpty) return null;
  final origin = Uri.parse(given);
  final https = origin.scheme == 'https';
  if (!(https || (debug && origin.scheme == 'http')) || origin.host.isEmpty) {
    throw StateError(debug
        ? 'SPLITZ_BILL_RELAY is not an http(s) URL with a host'
        : 'a release build reaches the bill relay only over https');
  }
  // Over Tor each channel (the URL's path, one per bill) has a circuit of its
  // own, so the relay cannot group a device's bills by circuit.
  http.Client on(Uri url) => client is TorRoute ? client.isolated(url.path) : client;
  return HttpSplitsRelay(
    origin: origin,
    post: (url, body) async => utf8.decode((await callRetrying(() => on(url).post(url,
            headers: {'Content-Type': 'application/json'}, body: body)))
        .bodyBytes),
    get: (url) async => utf8.decode((await callRetrying(() => on(url).get(url))).bodyBytes),
  );
}
