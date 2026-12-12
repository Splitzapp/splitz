#!/usr/bin/env bash
# Native library lanes for app/native (splitz_native): its Rust unit tests,
# then cargo-deny (advisories, bans, licences, sources), cargo-audit and
# cargo-vet against app/native/supply-chain. Exit status is the number of
# failed lanes.
#   tool/supply.sh
set -uo pipefail
native="$(cd "$(dirname "${BASH_SOURCE[0]}")/../native" && pwd)"
fail=()
lane() { local name="$1"; shift
  if (cd "$native" && "$@"); then echo "ok    $name"; else echo "FAIL  $name"; fail+=("$name"); fi
}
lane test  cargo test --locked --quiet
lane deny  cargo deny --config deny.toml check
lane audit cargo audit -q
lane vet   cargo vet --locked
[ ${#fail[@]} -eq 0 ] && echo "native lanes: all passed" || echo "native lanes failed: ${fail[*]}"
exit ${#fail[@]}
