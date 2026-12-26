#!/usr/bin/env bash
# Runs every offline lane and prints a tally; exits non-zero when any lane fails.
#
#   ./ci.sh                     every lane
#   CI_LANES='^protocol-' ./ci.sh   only the lanes whose name matches the regex;
#                               a regex matching no lane fails
#   ZECONNECT=/path/to/zeconnect   for the app lane (default ../zeconnect)
#   LANE_SECS=1800 ./ci.sh   time limit per lane; a lane past it is killed and
#                      fails as TIMEOUT (lane_secs sets the longer ones)
#
# The app lane needs macOS (app/tool/test.sh loads a .dylib), Flutter and the
# zeconnect tree. The live contract checks are in .github/workflows/contract.yml.
# Lanes that need a device, Xcode or the Android SDK: protocol/CONFORMANCE.md.
#
# Each lane runs even when an earlier one failed; its output goes to
# target/ci/<lane>.log and the tally names the log of each failure.
set -u
root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$root"
logs="$root/target/ci"; rm -rf "$logs"; mkdir -p "$logs"
CI_LANES="${CI_LANES:-}"
export ZECONNECT="${ZECONNECT:-$root/../zeconnect}"
pass=(); fail=()

lane_secs() { # the app lanes build the native library and Tor first
  case "$1" in
    app-*) echo 2700 ;;
    *) echo "$LANE_SECS" ;;
  esac
}

# Every lane has a time limit: past it, the lane and everything it started are
# killed and it fails as TIMEOUT. LANE_SECS (default 1800 s) unless lane_secs
# names a longer one. cargo drops a download that stalls for 5 min and retries.
LANE_SECS="${LANE_SECS:-1800}"
export CARGO_NET_RETRY="${CARGO_NET_RETRY:-5}" CARGO_HTTP_TIMEOUT="${CARGO_HTTP_TIMEOUT:-300}"
cur=""
# tree PID: PID and every process under it, children first.
tree() {
  local c
  for c in $(ps -A -o pid= -o ppid= | awk -v p="$1" '$2 == p {print $1}'); do tree "$c"; done
  echo "$1"
}
# bounded SECS CMD...: past SECS, CMD and every process under it get TERM,
# then KILL 10 s later, and the status is 124. The watchdog polls, so it ends
# with the lane and leaves nothing behind. CMD is a program, not a shell
# function: bash starts a background command with SIGINT and SIGQUIT
# ignored, and perl puts them back before it runs CMD, so a lane's own
# processes can still be stopped by them.
bounded() {
  local secs="$1"; shift
  local fired; fired="$(mktemp)"; rm -f "$fired"
  perl -e '$SIG{INT} = $SIG{QUIT} = "DEFAULT"; exec {$ARGV[0]} @ARGV or die "cannot run $ARGV[0]: $!\n"' "$@" &
  cur=$!
  (
    end=$((SECONDS + secs))
    while kill -0 "$cur" 2>/dev/null; do
      if [ "$SECONDS" -ge "$end" ]; then
        : > "$fired"; pids="$(tree "$cur")"
        kill -TERM $pids 2>/dev/null
        for _ in $(seq 20); do kill -0 $pids 2>/dev/null || exit 0; sleep 0.5; done
        kill -KILL $pids $(tree "$cur") 2>/dev/null; exit 0
      fi
      sleep 0.5
    done
  ) &
  local dog=$!
  wait "$cur"; local rc=$?
  wait "$dog"
  cur=""
  if [ -e "$fired" ]; then rm -f "$fired"; return 124; fi
  return "$rc"
}
# group_rest: every process under ci.sh, and every process of its process
# group that has lost its parent (a lane's, once the lane's first process was
# stopped). Other members of the group keep a living parent and are left alone.
group_rest() {
  local g
  g="$(ps -o pgid= -p $$ | tr -d ' ')"
  tree $$ | grep -vx "$$"
  ps -A -o pid= -o ppid= -o pgid= | awk -v g="$g" '$3 == g && $2 == 1 {print $1}'
}
# On Ctrl-C or a TERM sent to ci.sh, every process the lane started is
# stopped, wherever it now hangs in the process tree.
trap 'kill -TERM $([ -n "$cur" ] && tree "$cur") $(group_rest) 2>/dev/null; exit 130' INT TERM

lane() { # lane NAME CMD...
  local name="$1"; shift
  if [ -n "$CI_LANES" ] && ! [[ "$name" =~ $CI_LANES ]]; then return 0; fi
  printf '%-34s ' "$name"
  local t0=$SECONDS secs rc
  secs="$(lane_secs "$name")"
  bounded "$secs" "$@" > "$logs/$name.log" 2>&1; rc=$?
  if [ "$rc" -eq 0 ]; then
    pass+=("$name"); echo "ok    $((SECONDS - t0))s"
  else
    fail+=("$name")
    if [ "$rc" -eq 124 ]; then
      echo "lane killed: no result within ${secs}s" >> "$logs/$name.log"
      echo "TIMEOUT $((SECONDS - t0))s  $logs/$name.log"
    else
      echo "FAIL  $((SECONDS - t0))s  $logs/$name.log"
    fi
    [ -n "${GITHUB_ACTIONS:-}" ] && { echo "::group::$name.log"; cat "$logs/$name.log"; echo "::endgroup::"; }
  fi
  return 0
}

p="$root/protocol"
lane "protocol-dart" bash -c "set -e; cd '$p/dart'; dart pub get; dart analyze; \
  dart format --output=none --set-exit-if-changed .; dart test; cd '$p'; \
  dart format --output=none --set-exit-if-changed tools/ffi; tools/examples/run.sh"
lane "protocol-host" bash -c "set -e; cd '$p/splitz_host'; dart pub get; dart analyze; \
  dart format --output=none --set-exit-if-changed .; dart test"
# Both profiles: the overflow-checked and unchecked builds.
lane "protocol-rust" bash -c "set -e; cd '$p/rust'; cargo fmt -- --check; \
  cargo clippy --all-targets -- -D warnings; cargo test; cargo test --release"
# The rust-version every crate declares, built from the lockfile.
lane "protocol-rust-minimum" bash -c "cd '$p/rust' && \
  cargo +1.88 build --locked -p splitz-core -p splitz-host -p splitz-ffi"
# Every crate the lockfile names, against the advisory database and deny.toml's
# licence, duplicate and source rules. Both fetch the database; cargo-deny and
# cargo-audit must be installed.
lane "protocol-rust-deny" bash -c "cd '$p/rust' && cargo deny check"
# RUSTSEC-2026-0620: deny.toml says why it does not reach these crates.
lane "protocol-rust-audit" bash -c "cd '$p/rust' && cargo audit -q --ignore RUSTSEC-2026-0620"
lane "protocol-differential" bash -c "set -e; cd '$p/dart'; dart pub get; cd '$p'; \
  python3 tools/differential/test_generate.py; python3 tools/relay/test_server.py; \
  for s in 1 2 3 4 5 6 7; do tools/differential/run.sh \$s 1200; done"
lane "protocol-host-differential" bash -c "set -e; cd '$p/splitz_host'; dart pub get; cd '$p'; \
  for s in 1 2 3; do tools/differential/host.sh \$s 1200; done"
# The Worker's store, work bits and whole-channel answer over node:sqlite
# (test.sh runs it too, then wrangler, which this lane does not).
lane "relay-worker-store" node "$p/tools/relay/cloudflare/store.mjs" \
  "$p/tools/relay/cloudflare/testdata/index-segments.js" "$p/tools/relay/cloudflare/src/index.js"
lane "protocol-bindings-kotlin" bash -c "cd '$p' && tools/ffi/kotlin.sh"
lane "protocol-bindings-dart" bash -c "cd '$p' && tools/ffi/dart.sh"
lane "protocol-bindings-node" bash -c "cd '$p' && tools/ffi/node.sh"
lane "protocol-spec" bash -c "cd '$p' && python3 tools/spec/claims.py"
lane "protocol-oracle" bash -c "cd '$p' && python3 tools/oracle/instants.py"
lane "protocol-docs" bash -c "cd '$p' && python3 tools/docs/blocks.py"
lane "protocol-parity" bash -c "set -e; cd '$p'; python3 tools/parity/surface.py; python3 tools/parity/binding.py"
lane "protocol-web-target" bash -c "set -e; cd '$p/dart'; dart pub get; cd '$p'; tools/web-target/run.sh"
# The Dart bindings in app/lib/src/ffi are generated, not tracked: native.sh
# writes them before the analyzer reads them.
lane "app-analyze" bash -c "cd '$root/app' && . tool/flutter-sdk.sh && tool/native.sh dart && flutter analyze"
lane "app-test" bash -c "cd '$root/app' && tool/test.sh"
lane "app-links" node --test "$root/app/links/test.mjs"
lane "app-flutter-sdk" "$root/app/tool/test_flutter_sdk.sh"
# The iOS release archive Apple receives: Dart finds splitz_native by name in the
# Runner executable, so every name the bindings look up must survive dead stripping
# and the archive strip (ios_exports_check.sh). Unsigned; no simulator runs Release.
lane "app-ios-release" bash -c "set -e; cd '$root/app'; tool/test_ios_exports_check.sh; . tool/flutter-sdk.sh; tool/native.sh dart; tool/native.sh ios; \
  flutter build ipa --release --no-codesign; tool/ios_exports_check.sh"

echo "${#pass[@]} passed, ${#fail[@]} failed"
if [ $(( ${#pass[@]} + ${#fail[@]} )) -eq 0 ]; then echo "no lane matches CI_LANES='$CI_LANES'"; exit 1; fi
for f in ${fail[@]+"${fail[@]}"}; do echo "  FAIL $f: $logs/$f.log"; done
[ "${#fail[@]}" -eq 0 ]
