/// Keeps a directory out of device backups. On iOS the directory is marked
/// `isExcludedFromBackup` (NSURLIsExcludedFromBackupKey) through the
/// `app.splitz/storage` channel, which answers the flag as read back after
/// setting it. Android needs no call: the manifest sets
/// `android:allowBackup="false"` and the data extraction rules exclude
/// everything.
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

const storageChannel = MethodChannel('app.splitz/storage');

/// Creates [path] and, when [ios], marks it excluded from backup. Throws an
/// [http.ClientException] when the directory cannot be created or the
/// platform does not answer `true`, so a
/// caller starting Tor treats it as a failed start and nothing is written
/// into a directory that a backup would copy.
Future<String> excludedFromBackup(
  String path, {
  required bool ios,
  MethodChannel channel = storageChannel,
}) async {
  try {
    await Directory(path).create(recursive: true);
  } on FileSystemException catch (e) {
    throw http.ClientException('$path not created: ${e.message}');
  }
  if (!ios) return path;
  final Object? answer;
  try {
    answer = await channel.invokeMethod<Object?>('excludeFromBackup', {'path': path});
  } on PlatformException catch (e) {
    throw http.ClientException('$path not excluded from backup: ${e.code} ${e.message}');
  } on MissingPluginException {
    throw http.ClientException('$path not excluded from backup: no storage channel');
  }
  if (answer != true) {
    throw http.ClientException('$path not excluded from backup: answered $answer');
  }
  return path;
}
