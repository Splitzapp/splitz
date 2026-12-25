#!/usr/bin/env bash
# Builds a store release of the app:
#
#   tool/release.sh apk|appbundle|ipa [flutter build args…]
#
# Refuses before building when a native library the target packages was not
# built from the current sources as a release (`PROFILE=release
# tool/native.sh`): every android/app/src/main/jniLibs/<abi> for apk and
# appbundle, ios/rust/iphoneos for ipa. Refuses unless SPLITZ_RELAY,
# SPLITZ_OHTTP_RELAY and SPLITZ_KEYS_HASH are set in the environment;
# SPLITZ_BILL_RELAY is passed when set.
#
# SPLITZ_NETWORK=test builds the testnet app (apk or appbundle only), which
# also needs SPLITZ_TEST_WALLET_CERT: the SHA-256 of the test wallet's signing
# certificate, 64 lower-case hex digits. The Dart code is obfuscated, and its
# symbols are written to build/symbols/<target>, which `flutter symbolize`
# needs to read a stack trace from that build; they stay off the store.
set -euo pipefail

app="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$app/tool/flutter-sdk.sh"
usage="usage: $0 apk|appbundle|ipa [flutter build args…]"
target="${1:-}"
case "$target" in
  apk | appbundle | ipa) shift ;;
  *) echo "$usage" >&2; exit 2 ;;
esac

for name in SPLITZ_RELAY SPLITZ_OHTTP_RELAY SPLITZ_KEYS_HASH; do
  if [ -z "${!name:-}" ]; then
    echo "$name is not set" >&2
    exit 2
  fi
done

case "${SPLITZ_NETWORK:-main}" in
  main) ;;
  test)
    if [ "$target" = ipa ]; then
      echo "the testnet build is Android only" >&2
      exit 2
    fi
    if ! [[ "${SPLITZ_TEST_WALLET_CERT:-}" =~ ^[0-9a-f]{64}$ ]]; then
      echo "SPLITZ_TEST_WALLET_CERT is not 64 lower-case hex digits" >&2
      exit 2
    fi ;;
  *) echo "SPLITZ_NETWORK must be main or test" >&2; exit 2 ;;
esac

want="$(PROFILE=release "$app/tool/native.sh" stamp)"
slots=()
if [ "$target" = ipa ]; then
  slots=("$app/ios/rust/iphoneos")
else
  for d in "$app"/android/app/src/main/jniLibs/*/; do
    [ -d "$d" ] && slots+=("${d%/}")
  done
fi
if [ "${#slots[@]}" -eq 0 ]; then
  echo "no native library for $target: run PROFILE=release tool/native.sh" >&2
  exit 1
fi
bad=0
for d in "${slots[@]}"; do
  if [ "$(cat "$d/STAMP" 2>/dev/null)" != "$want" ]; then
    echo "not a release build of the current sources: $d" >&2
    bad=1
  fi
done
if [ "$bad" != 0 ]; then
  echo "run PROFILE=release tool/native.sh $([ "$target" = ipa ] && echo ios || echo android)" >&2
  exit 1
fi

defines=(
  --dart-define=SPLITZ_RELAY="$SPLITZ_RELAY"
  --dart-define=SPLITZ_OHTTP_RELAY="$SPLITZ_OHTTP_RELAY"
  --dart-define=SPLITZ_KEYS_HASH="$SPLITZ_KEYS_HASH"
)
[ "${SPLITZ_NETWORK:-main}" = test ] && defines+=(
  --dart-define=SPLITZ_NETWORK=test
  --dart-define=SPLITZ_TEST_WALLET_CERT="$SPLITZ_TEST_WALLET_CERT"
)
[ -n "${SPLITZ_BILL_RELAY:-}" ] && defines+=(--dart-define=SPLITZ_BILL_RELAY="$SPLITZ_BILL_RELAY")

cd "$app"
exec flutter build "$target" --release \
  --obfuscate --split-debug-info="build/symbols/$target" \
  "${defines[@]}" "$@"
