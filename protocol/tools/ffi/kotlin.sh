#!/usr/bin/env bash
# A Kotlin wallet, written against the generated binding and nothing else.
#
# This builds the cdylib, generates Kotlin from it, and runs two programs over
# the generated module. `Consumer.kt` drives one bill across two devices —
# opened, joined, shared by a code, split, priced, settled, confirmed and read
# back as a history — keeping its storage, its clock, its randomness and its
# send in Kotlin and passing the library facts. The two devices sync through a
# live tools/relay/server.py with the relay client the Android package ships,
# tools/package/relay/SplitzRelay.kt. `Doc.kt` is the sample
# INTEGRATING.md quotes: it runs here so the document's code is code that ran.
#
# Needs a Kotlin compiler and JNA. Point KOTLINC and JNA_JAR at them, or let
# this fetch both, pinned by SHA-256, into SPLITZ_DOWNLOADS (default
# ~/.cache/splitz-downloads). A cached file is used only while its checksum
# still matches.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="${FFI_WORK:-$(mktemp -d)}"
jna_version="5.17.0"
# The SHA-256 of the jar whose SHA-1 Maven Central publishes
# (jna-5.17.0.jar.sha1: 33d12735bef894440780fce64f9758d420c7bae2).
jna_sha256="b3a9408e7c51e08ef0e3bfcc08f443f6ec0f6191ba8cd7c18d53d2b22e5bdbc0"
downloads="${SPLITZ_DOWNLOADS:-${XDG_CACHE_HOME:-$HOME/.cache}/splitz-downloads}"

# `sha256sum` on Linux, `shasum` on macOS.
sha256_ok() { # sha256_ok SHA256 FILE
  if command -v sha256sum >/dev/null; then
    echo "$1  $2" | sha256sum -c - >/dev/null 2>&1
  else
    echo "$1  $2" | shasum -a 256 -c - >/dev/null 2>&1
  fi
}
# fetch URL SHA256 NAME: prints the path of the cached, checked file. A
# connection that delivers nothing for 5 min is dropped; a slow one runs to
# the end. Attempts are FETCH_DELAY s apart (default 15), doubling each time
# (15, 30, 60, 120: 225 s), so a host that answers 429 for a minute is
# outlasted. Each of five attempts, and the next run, resumes NAME.part where
# the last stopped; a server that refuses the range (HTTP error 22, range
# error 33) gets a fresh start. A file whose checksum does not match is
# deleted and fetched once more from nothing (a stale NAME.part may have been
# resumed); a second mismatch is refused.
fetch() {
  local url="$1" sha="$2" dest="$downloads/$3" i rc pass delay
  mkdir -p "$downloads"
  if [ -f "$dest" ] && sha256_ok "$sha" "$dest"; then echo "$dest"; return 0; fi
  for pass in 1 2; do
    if ! { [ -f "$dest.part" ] && sha256_ok "$sha" "$dest.part"; }; then
      delay="${FETCH_DELAY:-15}"
      for i in 1 2 3 4 5; do
        rc=0
        curl -sSfL --connect-timeout 30 --speed-limit 1 --speed-time 300 -C - \
          -o "$dest.part" "$url" || rc=$?
        [ "$rc" -eq 0 ] && break
        case "$rc" in 22|33) rm -f "$dest.part" ;; esac
        [ "$i" -eq 5 ] && { echo "download failed (curl $rc): $url" >&2; return 1; }
        sleep "$delay"
        delay=$((delay * 2))
      done
    fi
    if sha256_ok "$sha" "$dest.part"; then mv "$dest.part" "$dest"; echo "$dest"; return 0; fi
    rm -f "$dest.part"
  done
  echo "checksum mismatch: $url" >&2; return 1
}

# The compiler is pinned and fetched, with the checksum its publisher states.
# Not whichever one a runner happens to carry: a runner's `kotlinc` may be a
# wrapper with its standard library somewhere this cannot guess, and the
# version a binding is checked against should be a decision rather than an
# accident. Set KOTLINC (and KOTLIN_STDLIB) to use one already on the machine.
kotlin_version="2.4.20"
kotlin_sha256="59e9ca74c7904ef2c122b12114937673ccce68de820a663f0ed66ccf8799e0b7"

kotlinc="${KOTLINC:-}"
if [ -z "$kotlinc" ]; then
  zip="$(fetch "https://github.com/JetBrains/kotlin/releases/download/v$kotlin_version/kotlin-compiler-$kotlin_version.zip" \
    "$kotlin_sha256" "kotlin-compiler-$kotlin_version.zip")"
  (cd "$work" && unzip -q -o "$zip")
  kotlinc="$work/kotlinc/bin/kotlinc"
  chmod +x "$kotlinc"
  stdlib="$work/kotlinc/lib/kotlin-stdlib.jar"
fi

stdlib="${KOTLIN_STDLIB:-${stdlib:-$(dirname "$kotlinc")/../lib/kotlin-stdlib.jar}}"
if [ ! -f "$stdlib" ]; then
  echo "no kotlin-stdlib.jar for $kotlinc: set KOTLIN_STDLIB" >&2
  exit 2
fi

# 5.12 is the floor: the generated bindings use `com.sun.jna.internal.Cleaner`.
# Maven Central, then Google's mirror of it; the checksum holds for either.
jna="${JNA_JAR:-}"
if [ -z "$jna" ]; then
  jna_path="net/java/dev/jna/jna/$jna_version/jna-$jna_version.jar"
  jna="$(fetch "https://repo1.maven.org/maven2/$jna_path" "$jna_sha256" "jna-$jna_version.jar")" ||
    jna="$(fetch "https://maven-central.storage-download.googleapis.com/maven2/$jna_path" \
      "$jna_sha256" "jna-$jna_version.jar")"
fi

# Maven Central publishes SHA-1 8ac9e16d933b6fb43bc7f576336b8f4d7eb5ba12 for it.
junit_path="junit/junit/4.13.2/junit-4.13.2.jar"
junit_sha256="8e495b634469d64fb8acfa3495a065cbacc8a0fff55ce1e31007be4c16dc57d3"
junit="$(fetch "https://repo1.maven.org/maven2/$junit_path" "$junit_sha256" "junit-4.13.2.jar")" ||
  junit="$(fetch "https://maven-central.storage-download.googleapis.com/maven2/$junit_path" \
    "$junit_sha256" "junit-4.13.2.jar")"

(cd "$root/rust" && "${CARGO:-cargo}" build --quiet -p splitz-ffi)
# shellcheck source=../package/source.sh
. "$root/tools/package/source.sh"
lib="$(cargo_target_dir "$root")/debug"
for name in libsplitz_ffi.dylib libsplitz_ffi.so splitz_ffi.dll; do
  [ -f "$lib/$name" ] && library="$lib/$name" && break
done
if [ -z "${library:-}" ]; then
  echo "no splitz-ffi library under $lib" >&2
  exit 1
fi

(cd "$root/rust" && "${CARGO:-cargo}" run --quiet --bin uniffi-bindgen -p splitz-ffi -- \
  generate --library "$library" --language kotlin --no-format --out-dir "$work/kt")

"$kotlinc" -nowarn -classpath "$jna" \
  "$work/kt/uniffi/splitz_ffi/splitz_ffi.kt" "$root/tools/package/relay/SplitzRelay.kt" \
  "$root/tools/ffi/kotlin/Consumer.kt" "$root/tools/ffi/kotlin/Doc.kt" \
  -d "$work/classes"

# The AAR's two tests, which run only under Gradle (aar-consumer.sh) and on a
# device (aar-device.sh), compile against this binding: a call the binding no
# longer has fails here.
"$kotlinc" -nowarn -classpath "$jna:$junit:$work/classes" \
  "$root/tools/ffi/kotlin/AndroidTestNames.kt" "$root/tools/ffi/kotlin/AndroidTestRunner.kt" \
  "$root/tools/ffi/aar/src/androidTest/kotlin/BillDeviceTest.kt" -d "$work/device-test"
"$kotlinc" -nowarn -classpath "$jna:$junit:$work/classes" \
  "$root/tools/ffi/aar/src/test/kotlin/BillTest.kt" -d "$work/aar-test"
echo "compiled BillDeviceTest.kt and BillTest.kt against the binding"

# shellcheck source=relay.sh
. "$root/tools/ffi/relay.sh"
relay_up "$root" "$work"
trap 'kill "$RELAY_PID" 2>/dev/null || true' EXIT
java -cp "$work/classes:$jna:$stdlib" -Djna.library.path="$lib" ConsumerKt \
  "$RELAY_ORIGIN" "$RELAY_DOWN_ORIGIN"
java -cp "$work/classes:$jna:$stdlib" -Djna.library.path="$lib" DocKt
