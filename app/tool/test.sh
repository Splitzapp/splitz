#!/usr/bin/env bash
# Runs the host test suite against the app's native library (splitz_native)
# and zeconnect's mailbox.
#   tool/test.sh [flutter test args…]
# Builds the library and bindings through native.sh (which applies the
# dev-relay feature the tests' http://127.0.0.1 relay needs), refuses a
# library and bindings built from different sources, builds the mailbox, then
# passes their paths as SPLITZ_LIBRARY and SPLITZ_MAILBOX_BIN.
# MAILBOX_TARGET_DIR names an absolute directory for the mailbox build when
# the zeconnect checkout is not to be written to.
set -euo pipefail
app="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$app/tool/flutter-sdk.sh"
zc="$(cd "${ZECONNECT:-$app/../../zeconnect}" && pwd)"
profile="${PROFILE:-debug}"
lib="$app/native/target/$profile/libsplitz_native.dylib"
mailbox_target="${MAILBOX_TARGET_DIR:-$zc/mailbox/target}"
mailbox="$mailbox_target/$profile/zeconnect-mailbox"

# The host library and the Dart bindings are rebuilt from the current
# sources and must carry the same stamp; the mobile slots are not used here.
"$app/tool/native.sh" dart
binding="$app/lib/src/ffi"
[ -n "$(cat "$binding/STAMP" 2>/dev/null)" ] && \
  [ "$(cat "$app/native/target/$profile/STAMP" 2>/dev/null)" = "$(cat "$binding/STAMP")" ] || {
  echo "host library and binding stamps differ" >&2; exit 1; }
pflag=()
[ "$profile" = "release" ] && pflag=(--release)
(cd "$zc/mailbox" && CARGO_TARGET_DIR="$mailbox_target" cargo build --quiet ${pflag[@]+"${pflag[@]}"})
[ -f "$lib" ] || { echo "missing $lib" >&2; exit 1; }
[ -x "$mailbox" ] || { echo "missing $mailbox" >&2; exit 1; }

cd "$app"
exec flutter test \
  --dart-define=SPLITZ_LIBRARY="$lib" \
  --dart-define=SPLITZ_MAILBOX_BIN="$mailbox" \
  "$@"
