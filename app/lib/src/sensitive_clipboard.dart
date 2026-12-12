/// Copying a code or address the person asked to copy, marked so the
/// platform treats it as sensitive.
///
/// Over the `app.splitz/clipboard` channel: on Android the clip carries
/// `ClipDescription.EXTRA_IS_SENSITIVE`, which hides it from the clipboard
/// preview and keyboard suggestions on Android 13 and later; on iOS it is
/// copied local-only (no Universal Clipboard) and expires after
/// [copyExpirySeconds]. A platform with no handler for the channel gets a
/// plain copy.
library;

import 'package:flutter/services.dart';

const clipboardChannel = MethodChannel('app.splitz/clipboard');

/// How long a copy stays on the iOS pasteboard.
const copyExpirySeconds = 300;

Future<void> copySensitive(String text) async {
  try {
    await clipboardChannel.invokeMethod<void>(
        'copySensitive', {'text': text, 'seconds': copyExpirySeconds});
  } on MissingPluginException {
    await Clipboard.setData(ClipboardData(text: text));
  }
}
