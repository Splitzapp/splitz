#!/usr/bin/env bash
# Checks tool/release.sh's refusals and what it hands flutter, with a stub
# flutter on PATH; nothing is built. The STAMP files of the native slots are
# rewritten for each case and restored on exit.
#   tool/release_test.sh
set -uo pipefail

app="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
slots=("$app"/android/app/src/main/jniLibs/*/ "$app/ios/rust/iphoneos/")
for d in "${slots[@]}"; do
  [ -d "$d" ] || continue
  n="$(echo "$d" | tr / _)"
  if [ -f "$d/STAMP" ]; then cp "$d/STAMP" "$tmp/$n"; else : > "$tmp/$n.absent"; fi
done
restore() {
  for d in "${slots[@]}"; do
    [ -d "$d" ] || continue
    n="$(echo "$d" | tr / _)"
    if [ -f "$tmp/$n.absent" ]; then rm -f "$d/STAMP"; else cp "$tmp/$n" "$d/STAMP"; fi
  done
  rm -rf "$tmp"
}
trap restore EXIT

mkdir -p "$tmp/bin"
printf '#!/bin/sh\necho FLUTTER "$@"\n' > "$tmp/bin/flutter"
chmod +x "$tmp/bin/flutter"
release="$(PROFILE=release "$app/tool/native.sh" stamp)"
debug="$("$app/tool/native.sh" stamp)"
stamp_all() { for d in "${slots[@]}"; do [ -d "$d" ] && echo "$1" > "$d/STAMP"; done; }

failures=0
# expect <name> <want rc> <want text in output> -- command…
expect() {
  local name="$1" rc="$2" text="$3"; shift 4
  local out got
  out="$(PATH="$tmp/bin:$PATH" "$@" 2>&1)"; got=$?
  if [ "$got" != "$rc" ] || [[ "$out" != *"$text"* ]]; then
    echo "FAIL $name: rc $got (want $rc); output: $out"
    failures=$((failures + 1))
  else
    echo "ok   $name"
  fi
}
env3=(env SPLITZ_RELAY=https://a SPLITZ_OHTTP_RELAY=https://b/ SPLITZ_KEYS_HASH=k)

expect "no target refused" 2 "usage:" -- "$app/tool/release.sh"
expect "unknown target refused" 2 "usage:" -- "${env3[@]}" "$app/tool/release.sh" web
expect "missing keys hash refused" 2 "SPLITZ_KEYS_HASH is not set" -- \
  env -u SPLITZ_KEYS_HASH SPLITZ_RELAY=https://a SPLITZ_OHTTP_RELAY=https://b/ "$app/tool/release.sh" apk
stamp_all "$debug"
expect "debug library refused for apk" 1 "not a release build" -- "${env3[@]}" "$app/tool/release.sh" apk
expect "debug library refused for ipa" 1 "ios/rust/iphoneos" -- "${env3[@]}" "$app/tool/release.sh" ipa
stamp_all "$release"
echo "$debug" > "${slots[0]}/STAMP"
expect "one stale ABI among release ones refused" 1 "${slots[0]%/}" -- "${env3[@]}" "$app/tool/release.sh" appbundle
rm -f "${slots[0]}/STAMP"
expect "a slot with no stamp refused" 1 "not a release build" -- "${env3[@]}" "$app/tool/release.sh" apk
stamp_all "$release"
expect "release apk obfuscated, symbols kept apart" 0 \
  "build apk --release --obfuscate --split-debug-info=build/symbols/apk" -- "${env3[@]}" "$app/tool/release.sh" apk
expect "bill relay passed when set" 0 "--dart-define=SPLITZ_BILL_RELAY=https://c" -- \
  "${env3[@]}" SPLITZ_BILL_RELAY=https://c "$app/tool/release.sh" ipa
expect "extra flutter args passed on" 0 "--build-number=7" -- "${env3[@]}" "$app/tool/release.sh" appbundle --build-number=7

echo "$failures failures"
[ "$failures" = 0 ]
