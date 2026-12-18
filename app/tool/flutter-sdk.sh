# Sourced by the app's scripts. Puts first on PATH the Flutter SDK the app is
# built with, FLUTTER_VERSION in .github/workflows/ci.yml, and refuses to go
# on under any other version. The SDK is taken from ~/fvm/versions/<version>
# when that exists, else from the flutter already on PATH.
#
#   . tool/flutter-sdk.sh        (from app/; any script under the repository)
_fsdk_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SPLITZ_FLUTTER_VERSION="$(sed -n 's/^  FLUTTER_VERSION: *//p' "$_fsdk_root/.github/workflows/ci.yml")"
if [ -z "$SPLITZ_FLUTTER_VERSION" ]; then
  echo "no FLUTTER_VERSION in $_fsdk_root/.github/workflows/ci.yml" >&2
  unset _fsdk_root; return 1
fi
if [ -x "$HOME/fvm/versions/$SPLITZ_FLUTTER_VERSION/bin/flutter" ]; then
  PATH="$HOME/fvm/versions/$SPLITZ_FLUTTER_VERSION/bin:$PATH"
  export PATH
fi
# A flutter that is missing or fails reports no version; under a caller's
# `set -e -o pipefail` that must reach the refusal below, not end the caller.
_fsdk_have="$({ flutter --version --machine 2>/dev/null || true; } | sed -n 's/^ *"frameworkVersion": *"\([^"]*\)".*/\1/p')"
if [ "$_fsdk_have" != "$SPLITZ_FLUTTER_VERSION" ]; then
  echo "Flutter $SPLITZ_FLUTTER_VERSION is required (.github/workflows/ci.yml); found ${_fsdk_have:-none}" >&2
  unset _fsdk_root _fsdk_have; return 1
fi
export SPLITZ_FLUTTER_VERSION
unset _fsdk_root _fsdk_have
