#!/usr/bin/env bash
# Tests for ios_exports_check.sh: small dylibs that export chosen symbols,
# checked against a bindings directory that looks up three names.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
check="$here/ios_exports_check.sh"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
mkdir -p "$t/ffi" "$t/empty"
cat > "$t/ffi/b.dart" <<'EOF'
final a = lib.lookupFunction<ffi.Uint32 Function(), int Function()>('ffi_x_contract_version');
final b = lib.lookup<ffi.NativeFunction<ffi.Void Function()>>('uniffi_x_fn_func_pay');
final c = lib.lookupFunction<ffi.Uint16 Function(), int Function()>(
    'uniffi_x_checksum_func_pay');
EOF

lib() {  # lib NAME SYMBOL...: a dylib defining and exporting each SYMBOL
  local name="$1" s src=""; shift
  for s in "$@"; do src+="int $s(void) { return 0; } "; done
  [ -n "$src" ] || src="int unrelated(void) { return 0; }"
  printf '%s\n' "$src" > "$t/$name.c"
  xcrun clang -dynamiclib -o "$t/$name" "$t/$name.c" || exit 2
}
lib all ffi_x_contract_version uniffi_x_fn_func_pay uniffi_x_checksum_func_pay
lib none
lib one_missing ffi_x_contract_version uniffi_x_fn_func_pay
xcrun clang -dynamiclib -fvisibility=hidden -o "$t/hidden" "$t/all.c" || exit 2

pass=0 fail=0
case_() {  # case_ NAME WANT_EXIT WANT_TEXT -- command...
  local name="$1" want="$2" text="$3" out rc; shift 4
  out="$("$@" 2>&1)"; rc=$?
  if [ "$rc" = "$want" ] && grep -qF -- "$text" <<< "$out"; then pass=$((pass + 1)); echo "ok   $name"
  else fail=$((fail + 1)); echo "FAIL $name (exit $rc, want $want and \"$text\"): $out"; fi
}

case_ all-exported      0 "all 3 looked-up names"   -- env FFI_DIR="$t/ffi" "$check" "$t/all"
case_ none-exported     1 "3 of 3 looked-up names"  -- env FFI_DIR="$t/ffi" "$check" "$t/none"
case_ one-missing       1 "uniffi_x_checksum_func_pay" -- env FFI_DIR="$t/ffi" "$check" "$t/one_missing"
case_ one-missing-count 1 "1 of 3"                  -- env FFI_DIR="$t/ffi" "$check" "$t/one_missing"
case_ defined-hidden    1 "3 of 3"                  -- env FFI_DIR="$t/ffi" "$check" "$t/hidden"
case_ no-binary         1 "no Runner binary"        -- env FFI_DIR="$t/ffi" "$check" "$t/absent"
case_ no-bindings       1 ""                        -- env FFI_DIR="$t/empty" "$check" "$t/all"
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
