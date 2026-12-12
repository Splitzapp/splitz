/// Keychain items left by an earlier install of the app.
library;

import 'dart:io';

/// A file written to the support directory on a fresh install's first start,
/// so the directory is never empty again while this install lasts.
const installedMarker = 'installed';

/// An iOS keychain item outlives the app; the app's support directory does
/// not. On a start that finds the support directory empty or absent,
/// [deleteAll] removes every keychain item the app holds (identity seed, bill
/// storage key, zeconnect session) before anything reads one, and then
/// [installedMarker] is written. A support directory holding any entry is kept
/// as it is: bills live in that directory, so an install with bills is never
/// wiped. A failed [deleteAll] writes no marker, and the next start retries.
///
/// Returns true when [deleteAll] ran.
Future<bool> clearKeychainLeftBehind(Directory support, Future<void> Function() deleteAll) async {
  final fresh = !await support.exists() || await support.list().isEmpty;
  if (fresh) await deleteAll();
  await support.create(recursive: true);
  await File('${support.path}/$installedMarker').writeAsString('');
  return fresh;
}
