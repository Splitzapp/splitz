#!/usr/bin/env bash
# Checks that an iOS Runner binary exports every native function the Dart
# bindings look up by name (lib/src/ffi/*.dart). iOS links splitz_native into
# the executable and Dart finds it with DynamicLibrary.process(); a name that
# is not exported is not found at run time.
#
#   tool/ios_exports_check.sh [Runner binary]
#
# Default binary: the archive `flutter build ipa` leaves in
# build/ios/archive. Prints the count checked and each missing name; exit 1 on
# any missing name, an unreadable binary or no bindings. FFI_DIR overrides the
# bindings directory.
set -euo pipefail
app="$(cd "$(dirname "$0")/.." && pwd)"
bin="${1:-$app/build/ios/archive/Runner.xcarchive/Products/Applications/Runner.app/Runner}"
[ -f "$bin" ] || { echo "no Runner binary at $bin" >&2; exit 1; }

ffi="${FFI_DIR:-$app/lib/src/ffi}"   # the generated bindings (tool/native.sh dart)
# line breaks removed: a formatter may put the name on the line after the call
want="$(cat "$ffi"/*.dart 2>/dev/null | tr '\n' ' ' | grep -oE "lookup(Function)?<[^']*'[A-Za-z0-9_]+'" \
  | grep -oE "'[A-Za-z0-9_]+'$" | tr -d "'" | sort -u)"
[ -n "$want" ] || { echo "no lookups found in $ffi" >&2; exit 1; }

have="$(xcrun dyld_info -exports "$bin" | awk 'NR > 2 { print $2 }' | sed 's/^_//' | sort -u)"

missing="$(comm -23 <(printf '%s\n' "$want") <(printf '%s\n' "$have"))"
n="$(printf '%s\n' "$want" | wc -l | tr -d ' ')"
if [ -n "$missing" ]; then
  echo "$(printf '%s\n' "$missing" | wc -l | tr -d ' ') of $n looked-up names are not exported by $bin:"
  printf '  %s\n' $missing | head -20
  exit 1
fi
echo "ios exports: all $n looked-up names exported by $(basename "$(dirname "$bin")")/$(basename "$bin")"
