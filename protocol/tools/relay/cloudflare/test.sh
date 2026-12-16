#!/usr/bin/env bash
# The hosted relay held to the Python relay's answers.
#
# store.mjs first: the store an earlier index.js wrote, under this one, over
# node:sqlite. Then runs splitz_host/test/relay_origin_test.dart twice: against
# tools/relay/server.py, then against this Worker under `wrangler dev`, which
# runs it locally with no account. Both must pass the same tests. Then
# bounds.py holds the Worker to the per-address and expiry bounds only it
# keeps.
#
#     tools/relay/cloudflare/test.sh
#     SPLITZ_RELAY_ORIGIN=https://splitz-bill-relay.splitzbills.workers.dev \
#       tools/relay/cloudflare/test.sh      # the deployed one, instead of local
#
# Needs Node for `npx wrangler`. Not run by CI: the runner has no wrangler.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# One exact version, so a run is not whatever npm published that morning.
wrangler="4.172.1"
root="$(cd "$here/../../.." && pwd)"
work="$(mktemp -d)"
pids=()
port=""
# `npx` runs wrangler as node processes under it, which killing `npx` leaves
# running; they are found by the port they serve.
stop() {
  kill ${pids[@]+"${pids[@]}"} 2>/dev/null || true
  if [ -n "$port" ]; then pkill -f "wrangler.* dev --port $port" 2>/dev/null || true; fi
  rm -rf "$work"
}
trap stop EXIT

# Both local relays answer 128-byte pages, two of the shortest blobs, so every
# fetch the test makes spans pages and the two are held to the same page
# edges.
page=128
# The Worker keeps 150-character segments, so the same tests cross segment
# edges as well as page edges.
segment=150
origin_test() {
  (cd "$root/splitz_host" && SPLITZ_RELAY_ORIGIN="$1" SPLITZ_RELAY_PAGE_BYTES="${2:-}" \
    dart test test/relay_origin_test.dart)
}

if [ -n "${SPLITZ_RELAY_ORIGIN:-}" ]; then
  echo "== deployed relay at $SPLITZ_RELAY_ORIGIN"
  origin_test "$SPLITZ_RELAY_ORIGIN"
  exit 0
fi

git -C "$root" show 6f7c55e:protocol/tools/relay/cloudflare/src/index.js >"$work/pre-index.js"
echo "== the store over node:sqlite"
node "$here/store.mjs" "$work/pre-index.js" "$here/src/index.js"

python3 "$root/tools/relay/server.py" --port 0 --page-bytes "$page" >"$work/py.log" 2>&1 &
pids+=($!)
for _ in $(seq 50); do
  py="$(sed -n 's#^relay on \(http://127\.0\.0\.1:[0-9]*\)$#\1#p' "$work/py.log")"
  [ -n "$py" ] && break
  sleep 0.1
done
echo "== server.py at $py"
origin_test "$py" "$page"

port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
(cd "$here" && npx --yes "wrangler@$wrangler" dev --port "$port" --ip 127.0.0.1 \
  --persist-to "$work/state" --var LEGACY_UNSTAMPED:0 --var "PAGE_BYTES:$page" \
  --var "SEGMENT_CHARS:$segment") >"$work/worker.log" 2>&1 &
pids+=($!)
for _ in $(seq 120); do
  grep -q "Ready on" "$work/worker.log" && break
  sleep 1
done
grep -q "Ready on" "$work/worker.log" || { cat "$work/worker.log" >&2; exit 1; }
echo "== the Worker at http://127.0.0.1:$port"
origin_test "http://127.0.0.1:$port" "$page"
# With LEGACY_UNSTAMPED off, a push with no work is 428 and names the base.
unstamped="$(curl -s --max-time 30 -o /dev/stdout -w ' %{http_code}' -X POST \
  --data "{\"blobs\":[\"$(printf 'x%.0s' $(seq 55))\"]}" "http://127.0.0.1:$port/c/$(printf 'a%.0s' $(seq 64))")"
echo "unstamped: $unstamped"
[ "$unstamped" = '{"error":"a push carries work","work":16} 428' ] || exit 1
# A chunked body carries no Content-Length; one past 32 MiB is still 413,
# and one just under it reaches the push parser.
chunked() {
  head -c "$1" /dev/zero | tr '\0' x | curl -s --max-time 60 -o /dev/null -w '%{http_code}' -X POST \
    -H 'Transfer-Encoding: chunked' --data-binary @- \
    "http://127.0.0.1:$port/c/$(printf 'a%.0s' $(seq 64))"
}
over="$(chunked $((32 * 1024 * 1024 + 1)))"
under="$(chunked $((32 * 1024 * 1024)))"
echo "chunked: over $over, at the bound $under"
[ "$over" = 413 ] && [ "$under" = 400 ] || exit 1
pkill -f "wrangler.* dev --port $port" 2>/dev/null || true

# A store written by the Worker before segments (261ac8f: one row per blob
# in `blobs`) reads back whole under this one, in order, by page, after a
# push, and after a restart.
old="$work/old"
mkdir -p "$old/src"
git -C "$root" show 261ac8f:protocol/tools/relay/cloudflare/src/index.js >"$old/src/index.js"
cp "$here/wrangler.toml" "$old/"
chan_a="$(printf 'a%.0s' $(seq 64))"
chan_b="$(printf 'b%.0s' $(seq 64))"
serve() { # dir log extra-vars...
  local dir="$1" log="$2"
  shift 2
  port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
  (cd "$dir" && npx --yes "wrangler@$wrangler" dev --port "$port" --ip 127.0.0.1 \
    --persist-to "${store:-$work/migrated}" --var LEGACY_UNSTAMPED:1 "$@") >"$work/$log" 2>&1 &
  pids+=($!)
  for _ in $(seq 120); do
    grep -q "Ready on" "$work/$log" && return 0
    sleep 1
  done
  cat "$work/$log" >&2
  exit 1
}
expect() { # what url want
  local got
  got="$(curl -s --max-time 30 "$2")"
  echo "$1: $got"
  [ "$got" = "$3" ] || { echo "want $3" >&2; exit 1; }
}
push() { curl -s --max-time 30 -o /dev/null -w '%{http_code}' -X POST --data "$1" "http://127.0.0.1:$port/c/$2"; }
serve "$old" old.log
[ "$(push '{"blobs":["one_aaaaaaaaaaaaaaaaaaaaaaaaaa_________________________","two-bbbbbbbbbbbbbbbbbbbbbbbbbb_________________________"]}' "$chan_a")" = 200 ] || exit 1
[ "$(push '{"blobs":["three_cccccccccccccccccccccccc_________________________"]}' "$chan_a")" = 200 ] || exit 1
[ "$(push '{"blobs":["bee1___________________________________________________","bee2___________________________________________________","bee3___________________________________________________"]}' "$chan_b")" = 200 ] || exit 1
pkill -f "wrangler.* dev --port $port" 2>/dev/null || true
sleep 2
a3='{"blobs":["one_aaaaaaaaaaaaaaaaaaaaaaaaaa_________________________","two-bbbbbbbbbbbbbbbbbbbbbbbbbb_________________________","three_cccccccccccccccccccccccc_________________________"]}'
a4='{"blobs":["one_aaaaaaaaaaaaaaaaaaaaaaaaaa_________________________","two-bbbbbbbbbbbbbbbbbbbbbbbbbb_________________________","three_cccccccccccccccccccccccc_________________________","four_dddddddddddddddddddddddd__________________________"]}'
b3='{"blobs":["bee1___________________________________________________","bee2___________________________________________________","bee3___________________________________________________"]}'
for round in migrated restarted; do
  serve "$here" "$round.log" --var "SEGMENT_CHARS:$segment"
  echo "== a pre-segment store, $round, at http://127.0.0.1:$port"
  if [ "$round" = migrated ]; then
    expect "a" "http://127.0.0.1:$port/c/$chan_a" "$a3"
    expect "a from 2" "http://127.0.0.1:$port/c/$chan_a?from=2" '{"blobs":["three_cccccccccccccccccccccccc_________________________"]}'
    [ "$(push '{"blobs":["four_dddddddddddddddddddddddd__________________________"]}' "$chan_a")" = 200 ] || exit 1
  fi
  expect "a" "http://127.0.0.1:$port/c/$chan_a" "$a4"
  expect "a from 3" "http://127.0.0.1:$port/c/$chan_a?from=3" '{"blobs":["four_dddddddddddddddddddddddd__________________________"]}'
  expect "b" "http://127.0.0.1:$port/c/$chan_b" "$b3"
  pkill -f "wrangler.* dev --port $port" 2>/dev/null || true
  sleep 2
done

# A store written by the Worker before `seen` (6f7c55e: segments, no digest
# index) under this one: a repeat adds nothing, a blob new to the channel is
# appended once, in order, by page, and so after a restart.
store="$work/segmented"
seg_old="$work/segold"
mkdir -p "$seg_old/src"
git -C "$root" show 6f7c55e:protocol/tools/relay/cloudflare/src/index.js >"$seg_old/src/index.js"
cp "$here/wrangler.toml" "$seg_old/"
chan_c="$(printf 'c%.0s' $(seq 64))"
chan_d="$(printf 'd%.0s' $(seq 64))"
serve "$seg_old" segold.log --var "SEGMENT_CHARS:$segment"
[ "$(push '{"blobs":["cone_aaaaaaaaaaaaaaaaaaaaaaaaa_________________________","ctwo-bbbbbbbbbbbbbbbbbbbbbbbbb_________________________"]}' "$chan_c")" = 200 ] || exit 1
[ "$(push '{"blobs":["cthree_ccccccccccccccccccccccc_________________________"]}' "$chan_c")" = 200 ] || exit 1
[ "$(push '{"blobs":["dee1___________________________________________________","dee2___________________________________________________","dee3___________________________________________________"]}' "$chan_d")" = 200 ] || exit 1
pkill -f "wrangler.* dev --port $port" 2>/dev/null || true
sleep 2
c3='{"blobs":["cone_aaaaaaaaaaaaaaaaaaaaaaaaa_________________________","ctwo-bbbbbbbbbbbbbbbbbbbbbbbbb_________________________","cthree_ccccccccccccccccccccccc_________________________"]}'
c4='{"blobs":["cone_aaaaaaaaaaaaaaaaaaaaaaaaa_________________________","ctwo-bbbbbbbbbbbbbbbbbbbbbbbbb_________________________","cthree_ccccccccccccccccccccccc_________________________","cfour_dddddddddddddddddddddddd_________________________"]}'
for round in indexed restarted; do
  serve "$here" "seg-$round.log" --var "SEGMENT_CHARS:$segment"
  echo "== a segmented store before the index, $round, at http://127.0.0.1:$port"
  if [ "$round" = indexed ]; then
    expect "c" "http://127.0.0.1:$port/c/$chan_c" "$c3"
    [ "$(push "$c3" "$chan_c")" = 200 ] || exit 1
    expect "c after a repeat" "http://127.0.0.1:$port/c/$chan_c" "$c3"
    [ "$(push '{"blobs":["ctwo-bbbbbbbbbbbbbbbbbbbbbbbbb_________________________","cfour_dddddddddddddddddddddddd_________________________","cfour_dddddddddddddddddddddddd_________________________"]}' "$chan_c")" = 200 ] || exit 1
  fi
  [ "$(push "$c4" "$chan_c")" = 200 ] || exit 1
  expect "c" "http://127.0.0.1:$port/c/$chan_c" "$c4"
  expect "c from 3" "http://127.0.0.1:$port/c/$chan_c?from=3" '{"blobs":["cfour_dddddddddddddddddddddddd_________________________"]}'
  if [ "$round" = restarted ]; then
    [ "$(push '{"blobs":["dee3___________________________________________________","dee4___________________________________________________","dee1___________________________________________________"]}' "$chan_d")" = 200 ] || exit 1
    expect "d" "http://127.0.0.1:$port/c/$chan_d" '{"blobs":["dee1___________________________________________________","dee2___________________________________________________","dee3___________________________________________________","dee4___________________________________________________"]}'
  fi
  pkill -f "wrangler.* dev --port $port" 2>/dev/null || true
  sleep 2
done
store=""

# The bounds a public origin adds, with small figures so a run reaches them.
port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
(cd "$here" && npx --yes "wrangler@$wrangler" dev --port "$port" --ip 127.0.0.1 \
  --persist-to "$work/bounded" \
  --var MAX_SOURCE_CHARS:8192 --var EXPIRE_DAYS:0.00005 \
  --var LEGACY_UNSTAMPED:1) >"$work/bounded.log" 2>&1 &
pids+=($!)
for _ in $(seq 120); do
  grep -q "Ready on" "$work/bounded.log" && break
  sleep 1
done
grep -q "Ready on" "$work/bounded.log" || { cat "$work/bounded.log" >&2; exit 1; }
echo "== the Worker's own bounds at http://127.0.0.1:$port"
python3 "$here/bounds.py" "http://127.0.0.1:$port"
echo "== both relays give the same answers"
