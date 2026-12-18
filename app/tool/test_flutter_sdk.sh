#!/usr/bin/env bash
# Tests tool/flutter-sdk.sh against fake SDKs: a `flutter` that answers
# `--version --machine` with a given frameworkVersion, in a copy of the
# repository layout with its own .github/workflows/ci.yml and HOME.
#   tool/test_flutter_sdk.sh
set -uo pipefail
src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/flutter-sdk.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
fails=0

# sdk DIR VERSION: a flutter in DIR/bin reporting VERSION.
sdk() {
  local dir="$1" version="$2"
  mkdir -p "$dir/bin"
  printf '#!/bin/sh\nprintf "{\\n  \\"frameworkVersion\\": \\"%s\\",\\n  \\"channel\\": \\"stable\\"\\n}\\n"\n' "$version" > "$dir/bin/flutter"
  chmod +x "$dir/bin/flutter"
}

# case NAME EXPECT PIN HOME_SDK PATH_SDK: sources the script in a fresh tree
# whose ci.yml pins PIN ("" for no pin line), with ~/fvm/versions/HOME_SDK and
# a flutter on PATH reporting PATH_SDK ("" for none). EXPECT is the version
# `flutter` must then report, or "refused".
case_() {
  local name="$1" expect="$2" pin="$3" home_sdk="$4" path_sdk="$5" t got
  t="$work/$name"; mkdir -p "$t/repo/app/tool" "$t/repo/.github/workflows" "$t/home" "$t/path"
  cp "$src" "$t/repo/app/tool/flutter-sdk.sh"
  { echo "env:"; [ -n "$pin" ] && echo "  FLUTTER_VERSION: $pin"; echo "  RUST_VERSION: 1.0.0"; } > "$t/repo/.github/workflows/ci.yml"
  [ -n "$home_sdk" ] && sdk "$t/home/fvm/versions/$home_sdk" "$home_sdk"
  [ -n "$path_sdk" ] && sdk "$t/path" "$path_sdk"
  # Sourced under `set -euo pipefail`, as tool/test.sh and tool/release.sh do:
  # a refusal must print and return, not end the shell on the way.
  got="$(HOME="$t/home" PATH="$t/path/bin:/usr/bin:/bin" bash -c '
    set -euo pipefail
    . "$1" 2>"$2" || { grep -q . "$2" && echo refused || echo silent; exit 0; }
    flutter --version --machine | sed -n "s/^ *\"frameworkVersion\": *\"\([^\"]*\)\".*/\1/p"' _ "$t/repo/app/tool/flutter-sdk.sh" "$t/err")"
  if [ "$got" = "$expect" ]; then echo "ok   $name"; else echo "FAIL $name: expected $expect, got $got"; fails=$((fails + 1)); fi
}

case_ fvm-sdk-first-on-path    3.47.8  3.47.8 3.47.8 3.41.6
case_ path-sdk-without-fvm     3.47.8  3.47.8 ""     3.47.8
case_ wrong-path-sdk-no-fvm    refused 3.47.8 ""     3.41.6
case_ fvm-has-other-version    refused 3.47.8 3.41.6 3.41.6
case_ no-sdk-at-all            refused 3.47.8 ""     ""
case_ no-pin-in-ci-yml         refused ""     3.47.8 3.47.8
case_ prefix-version-not-equal refused 3.47.8 ""     3.47.80

# A ci.yml without the pin is named as the cause, not reported as a version
# mismatch against an empty one.
msg="$(HOME="$work/no-pin-in-ci-yml/home" PATH="$work/no-pin-in-ci-yml/path/bin:/usr/bin:/bin" \
  bash -c '. "$1"' _ "$work/no-pin-in-ci-yml/repo/app/tool/flutter-sdk.sh" 2>&1)"
case "$msg" in
  "no FLUTTER_VERSION in "*"/.github/workflows/ci.yml") echo "ok   no-pin-message" ;;
  *) echo "FAIL no-pin-message: $msg"; fails=$((fails + 1)) ;;
esac

[ "$fails" -eq 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
