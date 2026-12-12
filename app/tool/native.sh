#!/usr/bin/env bash
# Builds the app's native library, splitz_native (app/native: zeconnect's
# binding and HTTPS over Tor, one library), for the host, Android and iOS,
# and generates its Dart bindings:
#
#   tool/native.sh [host|android|ios|dart|all|check|stamp]
#
#   lib/src/ffi/zeconnect_ffi.dart, lib/src/ffi/splitz_native.dart
#       Dart bindings, both generated from the one host library
#   android/app/src/main/jniLibs/<abi>/libsplitz_native.so, for arm64-v8a,
#       armeabi-v7a, x86_64 and x86 (ANDROID_ABIS narrows the list)
#   ios/rust/<iphonesimulator|iphoneos>/libsplitz_native.a
#
# The default command is `all`. zeconnect is the checkout beside this
# repository (../../zeconnect from app/, the path app/native/Cargo.toml
# names); ZECONNECT, when set, must name that same directory.
#
# Every artefact gets a STAMP file: a hash of the Rust sources, lock files,
# profile and features it was built from (zeconnect's core and ffi, and
# app/native). `check` refuses when any artefact's stamp differs from the
# current sources, including any jniLibs ABI directory present that
# ANDROID_ABIS does not name. `stamp` prints the stamp the current sources,
# profile and features give.
#
# PROFILE=release for a release build; it builds without the http relay
# allowance (dev-relay feature) and refuses DEV_RELAY=1. A release app also
# refuses at startup a library whose build_info() reports dev-relay or debug
# assertions.
#
# Prerequisites: rustup targets for what is built (aarch64-apple-ios,
# aarch64-apple-ios-sim; aarch64-linux-android, armv7-linux-androideabi,
# x86_64-linux-android, i686-linux-android), Android NDK 28.2.13676358 at the
# default SDK path or ANDROID_NDK_HOME, Xcode for iOS. uniffi-bindgen-dart
# 0.1.3 is installed into ~/.local/share/zeconnect-tools on first use
# (UNIFFI_BINDGEN_DART overrides).
set -euo pipefail

app="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
crate="$app/native"
# Cargo builds where this script reads, copies and stamps.
export CARGO_TARGET_DIR="$crate/target"
zc="$(cd "$app/../../zeconnect" && pwd)"
if [ -n "${ZECONNECT:-}" ] && [ "$(cd "$ZECONNECT" && pwd)" != "$zc" ]; then
  echo "ZECONNECT must be $zc (the path app/native/Cargo.toml names)" >&2
  exit 2
fi
binding="$app/lib/src/ffi"
lib=splitz_native
profile="${PROFILE:-debug}"
dev_relay="${DEV_RELAY:-$([ "$profile" = "release" ] && echo 0 || echo 1)}"
if [ "$profile" = "release" ] && [ "$dev_relay" = "1" ]; then
  echo "DEV_RELAY=1 is refused with PROFILE=release" >&2
  exit 2
fi
features=()
[ "$dev_relay" = "1" ] && features=(--features dev-relay)
# Source paths in panic locations and debug info name no build machine:
# the cargo home, zeconnect and this repository are mapped to fixed
# prefixes for every build below (rustc --remap-path-prefix).
cargo_home="${CARGO_HOME:-$HOME/.cargo}"
export RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }--remap-path-prefix=$cargo_home=/cargo --remap-path-prefix=$zc=/zeconnect --remap-path-prefix=$(dirname "$app")=/splitz"
pflag=()
[ "$profile" = "release" ] && pflag=(--release)
generator="${UNIFFI_BINDGEN_DART:-$HOME/.local/share/zeconnect-tools/bin/uniffi-bindgen-dart}"
ndk="${ANDROID_NDK_HOME:-$HOME/Library/Android/sdk/ndk/28.2.13676358}"
api=24
# The Runner's IPHONEOS_DEPLOYMENT_TARGET (ios/Podfile, Runner.xcodeproj).
ios_min="${IOS_DEPLOYMENT_TARGET:-15.0}"
# rust target : jniLibs ABI : NDK clang prefix
abis_all="aarch64-linux-android:arm64-v8a:aarch64-linux-android
armv7-linux-androideabi:armeabi-v7a:armv7a-linux-androideabi
x86_64-linux-android:x86_64:x86_64-linux-android
i686-linux-android:x86:i686-linux-android"
android_abis() {
  local want="${ANDROID_ABIS:-arm64-v8a armeabi-v7a x86_64 x86}" line abi
  while IFS= read -r line; do
    abi="$(echo "$line" | cut -d: -f2)"
    case " $want " in *" $abi "*) echo "$line" ;; esac
  done <<< "$abis_all"
}

stamp() {
  ( (cd "$zc" && find core/src ffi/src -type f -name '*.rs' -print0 | sort -z \
      | xargs -0 shasum -a 256; shasum -a 256 core/Cargo.toml ffi/Cargo.toml)
    (cd "$crate" && find src -type f -name '*.rs' -print0 | sort -z \
      | xargs -0 shasum -a 256; shasum -a 256 Cargo.toml Cargo.lock)
    echo "$profile ${features[*]+${features[*]}} remap-paths") | shasum -a 256 | cut -d' ' -f1
}
mark() { stamp > "$1/STAMP"; }

check() {
  local want bad=0 line
  want="$(stamp)"
  local dirs=("$crate/target/$profile" "$binding") jni="$app/android/app/src/main/jniLibs" d
  for line in $(android_abis); do
    dirs+=("$jni/$(echo "$line" | cut -d: -f2)")
  done
  # Gradle packages every ABI directory it finds, so a slot ANDROID_ABIS
  # left out is checked too when it is there.
  for d in "$jni"/*/; do
    [ -d "$d" ] || continue
    d="${d%/}"
    case " ${dirs[*]} " in *" $d "*) ;; *) dirs+=("$d") ;; esac
  done
  dirs+=("$app/ios/rust/iphonesimulator" "$app/ios/rust/iphoneos")
  for d in "${dirs[@]}"; do
    if [ "$(cat "$d/STAMP" 2>/dev/null)" != "$want" ]; then
      echo "stale or missing: $d" >&2
      bad=1
    fi
  done
  [ "$bad" = 0 ] && echo "native artefacts match sources ($want)"
  return "$bad"
}

build() { (cd "$crate" && cargo build --quiet --locked ${pflag[@]+"${pflag[@]}"} ${features[@]+"${features[@]}"} "$@"); }

host() {
  build --lib
  mark "$crate/target/$profile"
  echo "host: $crate/target/$profile/lib$lib.dylib"
}

dart() {
  host
  [ -x "$generator" ] || cargo install uniffi-bindgen-dart --version 0.1.3 --locked \
    --root "$HOME/.local/share/zeconnect-tools" --quiet
  mkdir -p "$binding"
  # One library carries both crates' components (src/lib.rs re-exports
  # zeconnect_ffi's scaffolding); --crate picks one per binding file.
  local c
  for c in zeconnect_ffi "$lib"; do
    (cd "$crate" && "$generator" generate --crate "$c" \
      --out-dir "$binding" "target/$profile/lib$lib.dylib")
    [ -s "$binding/$c.dart" ] || { echo "no binding for $c" >&2; exit 1; }
  done
  mark "$binding"
  echo "dart: $binding/zeconnect_ffi.dart $binding/$lib.dart"
}

android() {
  local bin="$ndk/toolchains/llvm/prebuilt/darwin-x86_64/bin"
  [ -d "$bin" ] || { echo "no Android NDK at $ndk: set ANDROID_NDK_HOME" >&2; exit 2; }
  local line
  for line in $(android_abis); do
    local target abi clang upper out
    target="$(echo "$line" | cut -d: -f1)" abi="$(echo "$line" | cut -d: -f2)" clang="$(echo "$line" | cut -d: -f3)"
    upper="$(echo "$target" | tr 'a-z-' 'A-Z_')"
    env "CARGO_TARGET_${upper}_LINKER=$bin/${clang}${api}-clang" \
        "CC_${target//-/_}=$bin/${clang}${api}-clang" \
        "AR_${target//-/_}=$bin/llvm-ar" \
      bash -c "cd '$crate' && cargo build --quiet --locked ${pflag[*]+${pflag[*]}} ${features[*]+${features[*]}} --target $target --lib"
    out="$app/android/app/src/main/jniLibs/$abi"
    mkdir -p "$out"
    # The app loads one library; a zeconnect_ffi left from an older build
    # would ship a second copy of the same symbols.
    rm -f "$out/libzeconnect_ffi.so"
    cp "$crate/target/$target/$profile/lib$lib.so" "$out/"
    mark "$out"
    echo "android: jniLibs/$abi/lib$lib.so"
  done
}

ios() {
  local pair
  for pair in aarch64-apple-ios-sim:iphonesimulator aarch64-apple-ios:iphoneos; do
    local target="${pair%%:*}" plat="${pair##*:}" out
    # rustc and the cc-built C sources (SQLite, zstd, lzma) take the same
    # minimum iOS; without it the C objects target the SDK's version and
    # need symbols (___chkstk_darwin) the older link target lacks.
    IPHONEOS_DEPLOYMENT_TARGET="$ios_min" build --target "$target" --lib
    out="$app/ios/rust/$plat"
    mkdir -p "$out"
    rm -f "$out/libzeconnect_ffi.a"
    cp "$crate/target/$target/$profile/lib$lib.a" "$out/"
    mark "$out"
    echo "ios: ios/rust/$plat/lib$lib.a"
  done
}

case "${1:-all}" in
  host) host ;;
  dart) dart ;;
  android) android ;;
  ios) ios ;;
  all) dart; android; ios; check ;;
  check) check ;;
  stamp) stamp ;;
  *) echo "usage: $0 [host|android|ios|dart|all|check|stamp]" >&2; exit 2 ;;
esac
