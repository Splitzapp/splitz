#!/usr/bin/env bash
# Checks tool/release.sh's refusals and what it hands flutter, with a stub
# flutter where flutter-sdk.sh looks for the pinned SDK (a HOME of its own);
# nothing is built. The STAMP files of the native slots are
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

version="$(sed -n 's/^  FLUTTER_VERSION: *//p' "$app/../.github/workflows/ci.yml")"
sdk="$tmp/home/fvm/versions/$version/bin"
mkdir -p "$sdk"
printf '#!/bin/sh\n[ "$1" = --version ] && { echo "  \\"frameworkVersion\\": \\"%s\\","; exit; }\necho FLUTTER "$@"\n' "$version" > "$sdk/flutter"
chmod +x "$sdk/flutter"
release="$(PROFILE=release "$app/tool/native.sh" stamp)"
debug="$("$app/tool/native.sh" stamp)"
stamp_all() { for d in "${slots[@]}"; do [ -d "$d" ] && echo "$1" > "$d/STAMP"; done; }

failures=0
# expect <name> <want rc> <want text in output> -- command…
expect() {
  local name="$1" rc="$2" text="$3"; shift 4
  local out got
  out="$(HOME="$tmp/home" "$@" 2>&1)"; got=$?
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

cert="$(printf 'ab%.0s' {1..32})"
testnet=("${env3[@]}" SPLITZ_NETWORK=test SPLITZ_TEST_WALLET_CERT="$cert")
expect "testnet apk names its network and wallet" 0 \
  "--dart-define=SPLITZ_NETWORK=test --dart-define=SPLITZ_TEST_WALLET_CERT=$cert" -- "${testnet[@]}" "$app/tool/release.sh" apk
expect "testnet ipa refused" 2 "Android only" -- "${testnet[@]}" "$app/tool/release.sh" ipa
expect "testnet without a wallet certificate refused" 2 "SPLITZ_TEST_WALLET_CERT" -- \
  "${env3[@]}" SPLITZ_NETWORK=test "$app/tool/release.sh" apk
expect "testnet with an upper-case certificate refused" 2 "SPLITZ_TEST_WALLET_CERT" -- \
  "${testnet[@]}" SPLITZ_TEST_WALLET_CERT="$(printf 'AB%.0s' {1..32})" "$app/tool/release.sh" apk
expect "misspelt network refused" 2 "must be main or test" -- "${env3[@]}" SPLITZ_NETWORK=testnet "$app/tool/release.sh" apk
out="$(HOME="$tmp/home" "${env3[@]}" SPLITZ_NETWORK=main "$app/tool/release.sh" apk 2>&1)"
if [[ "$out" == *FLUTTER* && "$out" != *SPLITZ_NETWORK* ]]; then echo "ok   mainnet apk names no test network"
else echo "FAIL mainnet apk names no test network: $out"; failures=$((failures + 1)); fi

echo "$failures failures"
[ "$failures" = 0 ]
