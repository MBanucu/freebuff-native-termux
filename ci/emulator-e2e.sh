#!/usr/bin/env bash
# Post-merge end-to-end test for the Android setup app on a hosted emulator.
#
# The emulator-e2e workflow runs this inside a fresh API 35 google_apis x86_64
# AVD.  It is also a plain shell script, so the same sequence can be run by hand
# against an attached emulator:
#
#   bash ci/emulator-e2e.sh --preflight       # only the fail-closed device check
#   bash ci/emulator-e2e.sh                   # full run (installs Termux + package)
#   bash ci/emulator-e2e.sh --skip-native-check
#
# This is x86_64 compatibility coverage, not the verified target: the release
# gate remains the self-hosted aarch64 device run.  A missing emulator, a
# missing Termux, a failed native install, a missing NATIVE INSTALL COMPLETE
# marker or test/android-e2e.py exit 77 fails the run.  The native check is
# required unless NATIVE_CHECK=skip or --skip-native-check explicitly selects a
# skip; a required timeout is a failure, never a follow-up.  The payloads are
# pre-seeded on the host (ci/native-preseed.sh) and pushed into Termux's
# $CACHE, so the device runs no download for the index, the closure or the
# freebuff archive.  The app suite exercises the shared Overview, consent, About
# and check-result pages; the framework's own instrumentation covers the result
# terminal's accessibility rows and copy-all.
#
# Artifacts are written under $EMULATOR_OUT (default: out/emulator) and
# uploaded by the workflow on every run: logs, instrumentation output, the
# screenstream run directory (screen.mp4, run.json, the UI files and one frame
# per test) and the fastlane-size screenshots the instrumentation saves.
# test/android-e2e.py records the run itself; this wrapper points it at
# $OUT/screenstream and $OUT/screenshots.

set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${EMULATOR_OUT:-$ROOT/out/emulator}"
CACHE="${EMULATOR_E2E_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/freebuff-native-e2e}"

# Pinned Termux debug build: run-as needs a debuggable package, and the
# universal APK carries the x86_64 bootstrap this AVD needs.
TERMUX_VERSION="v0.118.3"
TERMUX_APK_NAME="termux-app_${TERMUX_VERSION}+github-debug_universal.apk"
TERMUX_APK_URL="https://github.com/termux/termux-app/releases/download/${TERMUX_VERSION}/${TERMUX_APK_NAME}"
TERMUX_APK_SHA256="7600078440c3c34ef050bc009b00fc3215cb87ec4a449e01a696f74cf4249db2"
TERMUX_APK="$CACHE/$TERMUX_APK_NAME"

PACKAGE="io.github.mbanucu.freebuffnative"
TEST_PACKAGE="$PACKAGE.test"
PERMISSION="com.termux.permission.RUN_COMMAND"
TERMUX_PACKAGE="com.termux"
TERMUX_PREFIX="/data/data/com.termux/files/usr"
TERMUX_HOME="/data/data/com.termux/files/home"

API_LEVEL="35"
DEVICE_ABI="x86_64"
# The payloads are pushed locally and installed with the dpkg closure, so the
# native step should stay well under the 240 s cold target.  The budget is a
# hard bound, not a follow-up: a required native install that exceeds it fails
# the job with the stage log.
NATIVE_TIMEOUT_DEFAULT=300

APK_DEFAULT="$ROOT/android/app/build/outputs/apk/debug/app-debug.apk"
TEST_APK_DEFAULT="$ROOT/android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk"

MODE=run
BUILD=1
PROVISION=1
NATIVE=1
SERIAL_ARG=""
APK="$APK_DEFAULT"
TEST_APK="$TEST_APK_DEFAULT"
NATIVE_TIMEOUT="$NATIVE_TIMEOUT_DEFAULT"

SERIAL=""
API=""
ABI=""
TERMUX_COMPONENT=""
NATIVE_READY=0
NATIVE_REASON=""
NATIVE_SECONDS=""
NATIVE_STAGE=""
# The workflow cannot pass an argument through android-emulator-runner's
# newline-split `script`, so it sets NATIVE_CHECK=skip instead.  Anything other
# than a deliberate skip is required: a typo must not silently drop the check.
PRESEED_DIR="${FREEBUFF_PRESEED_DIR:-$CACHE/native-payload}"
case ${NATIVE_CHECK:-required} in
    required) ;;
    skip)
        NATIVE=0
        NATIVE_REASON="NATIVE_CHECK=skip: the x86_64 native check was explicitly skipped by the workflow; the aarch64 device run remains the native gate"
        ;;
    *)
        printf 'emulator e2e: unsupported NATIVE_CHECK=%s (use required or skip)\n' \
            "$NATIVE_CHECK" >&2
        exit 1
        ;;
esac

usage() {
    cat <<'EOF'
Usage: bash ci/emulator-e2e.sh [options]

  --preflight             check for an attached emulator and exit
  --serial SERIAL         use this emulator instead of the first one
  --out DIR               artifact directory (default: out/emulator)
  --apk PATH              app APK (default: the Gradle build output)
  --test-apk PATH         androidTest APK (default: the Gradle build output)
  --skip-native-check     explicitly do not install freebuff-native; run the
                          UI/consent and About tests and record the native
                          check as a skip
  --no-build              use the APKs already on disk
  --no-provision          do not install Termux, the package or the app
  --native-timeout SEC    budget for the native install (default: 300)
  -h, --help              print this help

Exit status: 0 only when the emulator gate, the required native check and the
selected instrumentation tests pass.  A skip (including test/android-e2e.py
exit 77) is a failure unless --skip-native-check or NATIVE_CHECK=skip selected
the native skip explicitly.

Environment: FREEBUFF_PRESEED_DIR points at the host cache materialized by
ci/native-preseed.sh (default: <cache>/native-payload); it is materialized on
the host if missing.  SCREENSTREAM_APK points at the screenstream 0.6.2 APK;
the run is recorded into <out>/screenstream.  Without it the default
out/screenstream-0.6.2.apk is used, and test/android-e2e.py fails rather than
falling back to stills.
EOF
}

die() {
    local reason=${*//$'\n'/ }
    if [ -n "${NATIVE_STAGE:-}" ] && [ -n "${OUT:-}" ] && [ -d "$OUT" ] \
            && [ ! -s "$OUT/native-check.txt" ]; then
        printf 'status=failed\nreason=%s\n' "$reason" > "$OUT/native-check.txt"
    fi
    printf 'emulator e2e: %s\n' "$*" >&2
    exit 1
}

log() {
    printf 'emulator e2e: %s\n' "$*" | tee -a "$OUT/run.log"
}

need() {
    command -v "$1" >/dev/null 2>&1 || die "$1 is not in PATH${2:+; $2}"
}

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        python3 - "$1" <<'PY'
import hashlib
import sys

digest = hashlib.sha256()
with open(sys.argv[1], "rb") as handle:
    for chunk in iter(lambda: handle.read(1 << 20), b""):
        digest.update(chunk)
print(digest.hexdigest())
PY
    fi
}

fetch() { # url destination [sha256]
    local url=$1 dest=$2 want=${3:-} got
    mkdir -p "${dest%/*}"
    if [ -s "$dest" ]; then
        if [ -z "$want" ] || [ "$(sha256_file "$dest")" = "$want" ]; then
            log "using cached ${dest##*/}"
            return 0
        fi
        log "discarding a cached ${dest##*/} whose sha256 does not match"
        rm -f "$dest"
    fi
    log "downloading $url"
    if ! curl -fL --retry 3 --connect-timeout 20 -o "$dest.part" "$url"; then
        log "download failed: $url"
        rm -f "$dest.part"
        return 1
    fi
    mv "$dest.part" "$dest"
    if [ -n "$want" ]; then
        if ! got=$(sha256_file "$dest"); then
            log "cannot compute sha256 for $dest"
            rm -f "$dest"
            return 1
        fi
        if [ "$got" != "$want" ]; then
            log "sha256 mismatch for $url (expected $want, got $got)"
            rm -f "$dest"
            return 1
        fi
    fi
    return 0
}

check_test_status() { # exit status from test/android-e2e.py
    local status=$1
    case $status in
        0) ;;
        77) die "test/android-e2e.py skipped (exit 77); in post-merge CI a skip is a failure" ;;
        *) die "test/android-e2e.py failed (exit $status)" ;;
    esac
}

preflight() {
    need adb
    need python3

    local devices
    devices=$(adb devices) || die "adb devices failed"
    printf '%s\n' "$devices" > "$OUT/adb-devices.txt"

    if [ -n "$SERIAL_ARG" ]; then
        case $SERIAL_ARG in
            emulator-*) ;;
            *) die "serial '$SERIAL_ARG' is not an emulator-* serial" ;;
        esac
        printf '%s\n' "$devices" | awk -v s="$SERIAL_ARG" \
            '$1 == s && $2 == "device" { found = 1 } END { exit !found }' \
            || die "emulator $SERIAL_ARG is not attached in the device state"
        SERIAL=$SERIAL_ARG
    else
        SERIAL=$(printf '%s\n' "$devices" \
            | python3 "$ROOT/ci/emulator_probe.py" emulator --devices -) \
            || die "no attached emulator-* in the adb device state; a missing emulator fails the run"
    fi
    log "attached $SERIAL"

    API=$(adb -s "$SERIAL" shell getprop ro.build.version.sdk | tr -d '\r') \
        || die "could not read the emulator's API level"
    ABI=$(adb -s "$SERIAL" shell getprop ro.product.cpu.abi | tr -d '\r') \
        || die "could not read the emulator's CPU ABI"
    [ "$API" = "$API_LEVEL" ] \
        || die "emulator is API '${API:-unknown}', not API $API_LEVEL"
    [ "$ABI" = "$DEVICE_ABI" ] \
        || die "emulator is '${ABI:-unknown}', not $DEVICE_ABI; this job is x86_64 compatibility coverage"

    {
        printf 'serial=%s\napi=%s\nabi=%s\n' "$SERIAL" "$API" "$ABI"
        adb -s "$SERIAL" shell getprop ro.product.model | tr -d '\r' | sed 's/^/model=/'
    } > "$OUT/device.txt" 2>&1
}

build_app() {
    log "building assembleDebug and assembleDebugAndroidTest"
    local status
    set +e
    ( cd "$ROOT" && bash tools/termux-build.sh --no-daemon --console=plain \
        assembleDebug assembleDebugAndroidTest ) 2>&1 | tee "$OUT/build.txt"
    status=${PIPESTATUS[0]}
    set -e
    [ "$status" -eq 0 ] || die "the Gradle build failed (exit $status); see $OUT/build.txt"
}

verify_apks() {
    [ -s "$APK" ] || die "missing $APK (build it or pass --apk)"
    [ -s "$TEST_APK" ] || die "missing $TEST_APK (build it or pass --test-apk)"
}

termux_component() {
    local component
    component=$(adb -s "$SERIAL" shell cmd package resolve-activity --brief \
        "$TERMUX_PACKAGE" | tr -d '\r' | tail -n 1) \
        || die "could not ask the emulator for Termux's launcher activity"
    case $component in
        */*) printf '%s\n' "$component" ;;
        *) die "could not resolve Termux's launcher activity (got '${component:-nothing}')" ;;
    esac
}

wait_for_termux() {
    local i
    for ((i = 0; i < 120; i++)); do
        if adb -s "$SERIAL" shell \
                "run-as $TERMUX_PACKAGE sh -c 'test -x $TERMUX_PREFIX/bin/bash'" \
                >/dev/null 2>&1; then
            log "the Termux bootstrap is ready"
            return 0
        fi
        sleep 2
    done
    die "Termux did not finish its bootstrap within 240 s"
}

start_termux() {
    TERMUX_COMPONENT=$(termux_component)
    log "starting Termux ($TERMUX_COMPONENT) to install its bootstrap"
    adb -s "$SERIAL" shell am start -W -n "$TERMUX_COMPONENT" \
        > "$OUT/termux-start.txt" 2>&1 \
        || { cat "$OUT/termux-start.txt" >&2; die "could not start Termux"; }
    wait_for_termux
}

push_termux_file() { # local remote [attempts]
    local local_file=$1 remote=$2 attempts=${3:-1}
    local expected actual raw staging attempt
    staging="/data/local/tmp/emulator-e2e-$(basename "$remote")"
    expected=$(sha256_file "$local_file") || die "cannot hash $local_file"

    for ((attempt = 1; attempt <= attempts; attempt++)); do
        # `adb shell` (and exec-in) join their argv into one command string for
        # the device shell, so the `>` in `sh -c "cat > $remote"` was consumed
        # by the shell user, not by `run-as`, and the file was never created
        # (run 46294551110). Push the bytes with the sync service instead, then
        # let `run-as ... cp` place them with the app's uid; no shell
        # metacharacters.
        adb -s "$SERIAL" push "$local_file" "$staging" >/dev/null 2>&1 \
            || die "could not push $local_file to $staging"
        # The app uid reads the staging file through `run-as`.
        adb -s "$SERIAL" shell chmod 644 "$staging" \
            || die "could not make $staging readable"
        adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" mkdir -p "$(dirname "$remote")" \
            || { adb -s "$SERIAL" shell rm -f "$staging" >/dev/null 2>&1 || true; \
                 die "could not create $(dirname "$remote")"; }
        adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" cp "$staging" "$remote" \
            || { adb -s "$SERIAL" shell rm -f "$staging" >/dev/null 2>&1 || true; \
                 die "could not copy $local_file to Termux:$remote"; }
        adb -s "$SERIAL" shell rm -f "$staging" >/dev/null 2>&1 || true

        raw=$(adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" \
                /system/bin/env "LD_LIBRARY_PATH=$TERMUX_PREFIX/lib" \
                "$TERMUX_PREFIX/bin/sha256sum" "$remote") \
            || die "could not hash Termux:$remote"
        actual=$(printf '%s\n' "$raw" | awk '{print $1}' | tr -d '\r')
        if [ "$actual" = "$expected" ]; then
            return 0
        fi
        if ((attempt < attempts)); then
            log "Termux:$remote sha256 is '${actual:-missing}', expected $expected (attempt $attempt/$attempts); retrying in 1 s"
            sleep 1
        fi
    done
    die "Termux:$remote sha256 is '${actual:-missing}', expected $expected"
}

# Push the pre-seeded payload tree into Termux's $CACHE.  `adb push` stages the
# bytes under /data/local/tmp, then `run-as` copies them with the app's uid; no
# shell metacharacters are involved (the bug that broke push_termux_file).  A
# SHA-256 manifest covers every pushed file, including the 41 closure debs, and
# is checked inside Termux in one command.
push_termux_cache() { # local payload directory
    local local_dir=$1 remote=$TERMUX_PREFIX/tmp/freebuff-native
    local staging=/data/local/tmp/emulator-e2e-preseed
    local manifest=$OUT/native-payload.sha256
    local remote_manifest=$TERMUX_HOME/native-payload.sha256
    local file deb

    for file in Packages.x86_64 Packages.termux freebuff-latest.json \
            freebuff-linux-x64.tar.gz freebuff-native.deb; do
        [ -s "$local_dir/$file" ] \
            || die "missing native payload $local_dir/$file; run ci/native-preseed.sh materialize"
    done
    [ -d "$local_dir/debs" ] \
        || die "missing native payload directory $local_dir/debs; run ci/native-preseed.sh materialize"
    [ -d "$local_dir/tools" ] \
        || die "missing native payload directory $local_dir/tools; run ci/native-preseed.sh materialize"
    local debs=0 tools=0
    for deb in "$local_dir"/debs/*.deb; do
        [ -s "$deb" ] || die "missing closure deb $deb; run ci/native-preseed.sh materialize"
        debs=$((debs + 1))
    done
    for deb in "$local_dir"/tools/*.deb; do
        [ -s "$deb" ] || die "missing tools deb $deb; run ci/native-preseed.sh materialize"
        tools=$((tools + 1))
    done
    [ "$debs" -gt 0 ] \
        || die "the native payload cache has no closure debs; run ci/native-preseed.sh materialize"
    [ "$tools" -gt 0 ] \
        || die "the native payload cache has no ripgrep debs; run ci/native-preseed.sh materialize"

    adb -s "$SERIAL" shell rm -rf "$staging" >/dev/null 2>&1 || true
    adb -s "$SERIAL" shell mkdir -p "$staging" \
        || die "could not create the payload staging directory $staging"
    log "pushing the pre-seeded native payloads to $remote"
    for file in Packages.x86_64 Packages.termux freebuff-latest.json \
            freebuff-linux-x64.tar.gz freebuff-native.deb; do
        adb -s "$SERIAL" push "$local_dir/$file" "$staging/$file" \
            >/dev/null 2>&1 || die "could not push $file to $staging"
    done
    adb -s "$SERIAL" push "$local_dir/debs" "$staging/debs" \
        >/dev/null 2>&1 || die "could not push the closure debs to $staging"
    adb -s "$SERIAL" push "$local_dir/tools" "$staging/tools" \
        >/dev/null 2>&1 || die "could not push the ripgrep debs to $staging"
    adb -s "$SERIAL" shell chmod -R a+rX "$staging" \
        || die "could not make the payload staging directory readable"

    adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" mkdir -p "$remote" \
        || die "could not create Termux:$remote"
    # Replace the closure as a set: a stale deb next to a new index must not be
    # silently reused.  The index, metadata, archive and .deb are overwritten.
    adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" rm -rf "$remote/debs" \
        || die "could not clear Termux:$remote/debs"
    adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" cp -R \
        "$staging/debs" "$remote/debs" \
        || die "could not copy the closure debs to Termux:$remote/debs"
    adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" rm -rf "$remote/tools" \
        || die "could not clear Termux:$remote/tools"
    adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" cp -R \
        "$staging/tools" "$remote/tools" \
        || die "could not copy the ripgrep debs to Termux:$remote/tools"
    for file in Packages.x86_64 Packages.termux freebuff-latest.json \
            freebuff-linux-x64.tar.gz freebuff-native.deb; do
        adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" cp \
            "$staging/$file" "$remote/$file" \
            || die "could not copy $file to Termux:$remote/$file"
    done

    {
        for file in Packages.x86_64 Packages.termux freebuff-latest.json \
                freebuff-linux-x64.tar.gz freebuff-native.deb; do
            printf '%s  %s/%s\n' "$(sha256_file "$local_dir/$file")" "$remote" "$file"
        done
        for deb in "$local_dir"/debs/*.deb; do
            printf '%s  %s/debs/%s\n' "$(sha256_file "$deb")" "$remote" "${deb##*/}"
        done
        for deb in "$local_dir"/tools/*.deb; do
            printf '%s  %s/tools/%s\n' "$(sha256_file "$deb")" "$remote" "${deb##*/}"
        done
    } >"$manifest"
    adb -s "$SERIAL" push "$manifest" "$staging/native-payload.sha256" \
        >/dev/null 2>&1 || die "could not push the payload checksum manifest"
    adb -s "$SERIAL" shell chmod 644 "$staging/native-payload.sha256" \
        || die "could not make the payload checksum manifest readable"
    adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" cp \
        "$staging/native-payload.sha256" "$remote_manifest" \
        || die "could not copy the payload checksum manifest into Termux"
    if ! adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" \
            /system/bin/env "LD_LIBRARY_PATH=$TERMUX_PREFIX/lib" \
            "$TERMUX_PREFIX/bin/sha256sum" -c "$remote_manifest" \
            > "$OUT/native-payload-hash.txt" 2>&1; then
        cat "$OUT/native-payload-hash.txt" >&2
        die "the pushed native payloads failed the SHA-256 check; see $OUT/native-payload-hash.txt"
    fi
    log "the pushed native payloads match their SHA-256 manifest"

    adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" rm -f "$remote_manifest" \
        >/dev/null 2>&1 || true
    adb -s "$SERIAL" shell rm -rf "$staging" >/dev/null 2>&1 || true
}

provision_termux() {
    fetch "$TERMUX_APK_URL" "$TERMUX_APK" "$TERMUX_APK_SHA256" \
        || die "could not fetch the debuggable Termux APK"

    # A dirty emulator can carry an older Termux with another signature.  The
    # suite needs a first run anyway, so remove it and start clean.
    adb -s "$SERIAL" uninstall "$TERMUX_PACKAGE" >/dev/null 2>&1 || true

    log "installing the debuggable Termux universal APK"
    adb -s "$SERIAL" install "$TERMUX_APK" > "$OUT/termux-install.txt" 2>&1 \
        || { cat "$OUT/termux-install.txt" >&2; die "adb install of Termux failed"; }
    grep -q '^Success' "$OUT/termux-install.txt" \
        || { cat "$OUT/termux-install.txt" >&2; die "adb install of Termux did not report Success"; }

    adb -s "$SERIAL" shell "run-as $TERMUX_PACKAGE sh -c true" >/dev/null 2>&1 \
        || die "Termux is not debuggable (run-as failed); the github-debug universal APK is required"

    start_termux

    log "enabling allow-external-apps in Termux"
    printf 'allow-external-apps=true\n' > "$OUT/termux.properties"
    # The bootstrap's first login shell may still be running
    # $PREFIX/etc/profile.d/init-termux-properties.sh, which tests for a missing
    # file and then copies the 6037-byte example over ours (run 46852068899).
    # Retry only this small file; the native .deb uses the default single try.
    push_termux_file "$OUT/termux.properties" \
        "$TERMUX_HOME/.termux/termux.properties" 3 \
        || die "could not write Termux's termux.properties"
    adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" cat \
        "$TERMUX_HOME/.termux/termux.properties" \
        | tr -d '\r' > "$OUT/termux-properties.txt" 2>&1 \
        || die "could not read Termux's termux.properties"
    grep -qx 'allow-external-apps=true' "$OUT/termux-properties.txt" \
        || die "Termux's termux.properties does not contain allow-external-apps=true"

    # Termux reads its properties at startup; restart it after writing them.
    adb -s "$SERIAL" shell am force-stop "$TERMUX_PACKAGE" >/dev/null 2>&1 || true
    sleep 1
    adb -s "$SERIAL" shell am start -W -n "$TERMUX_COMPONENT" >/dev/null 2>&1 \
        || die "could not restart Termux after writing termux.properties"
}

# Require the complete marker and a zero install exit.  The marker is written
# by the install script only after `freebuff-native --check` exits 0, so a
# nonzero exit, a timeout, a BLOCKED line or a missing marker is fatal; there is
# no follow-up path for a required check.
require_native_complete() { # install exit status, stage log
    local status=$1 logfile=$2 blocker
    [ -s "$logfile" ] || die "the native stage log $logfile is missing"
    blocker=$(sed -n 's/^NATIVE INSTALL BLOCKED: //p' "$logfile" | tail -n 1)
    if [ -n "$blocker" ]; then
        die "the native install reported: $blocker (stage log $logfile)"
    fi
    case $status in
        0) ;;
        124|137)
            die "the native install exceeded its ${NATIVE_TIMEOUT}s budget (exit $status); see the stage log $logfile"
            ;;
        *)
            die "the native install failed (exit $status); see the stage log $logfile"
            ;;
    esac
    grep -q 'NATIVE INSTALL COMPLETE' "$logfile" \
        || die "the native install exited 0 without the 'NATIVE INSTALL COMPLETE' marker; see the stage log $logfile"
}

build_e2e_shim() {
    local cc=${CC:-cc} out=$OUT/freebuff-spawn-shim.so
    command -v "$cc" >/dev/null 2>&1 \
        || die "no C compiler ($cc); the app check needs the spawn/SIGSYS shim"
    log "building the spawn/SIGSYS shim for the app check"
    "$cc" -shared -fPIC -nostdlib -nostdinc -O2 -Wall -Wextra \
        -o "$out.tmp" "$ROOT/shim/freebuff-spawn-shim.c" \
        || die "could not build the spawn/SIGSYS shim"
    mv -f "$out.tmp" "$out"
    [ -s "$out" ] || die "the spawn/SIGSYS shim is empty"
}

configure_shim_log() {
    # Termux's /etc/profile sources profile.d for `bash -lc`, which is how the
    # app's check starts.  This only enables the shim's diagnostic log; the
    # wrapper and the installer's wrapper check are untouched.
    printf 'export FREEBUFF_SHIM_LOG="$HOME/shim.log"\n' \
        > "$OUT/freebuff-shim-log.sh"
    push_termux_file "$OUT/freebuff-shim-log.sh" \
        "$TERMUX_PREFIX/etc/profile.d/freebuff-shim-log.sh" \
        || die "could not enable FREEBUFF_SHIM_LOG for the app check"
}

install_native() {
    need timeout "install coreutils"
    need curl

    NATIVE_STAGE=1
    local started=$SECONDS
    local deb_path="$PRESEED_DIR/freebuff-native.deb"

    if [ ! -s "$PRESEED_DIR/.complete" ]; then
        log "the native payload cache is missing; materializing it on the host"
        bash "$ROOT/ci/native-preseed.sh" materialize --dir "$PRESEED_DIR" \
            || die "could not materialize the native payload cache at $PRESEED_DIR"
    fi
    [ -s "$PRESEED_DIR/.complete" ] \
        || die "the native payload cache at $PRESEED_DIR is missing; run ci/native-preseed.sh materialize"
    [ -s "$deb_path" ] \
        || die "missing $deb_path; run ci/native-preseed.sh materialize"

    build_e2e_shim
    push_termux_cache "$PRESEED_DIR"
    push_termux_file "$ROOT/ci/termux-native-install.sh" \
        "$TERMUX_HOME/ci-termux-native-install.sh"
    push_termux_file "$deb_path" "$TERMUX_HOME/freebuff-native.deb"
    push_termux_file "$OUT/freebuff-spawn-shim.so" \
        "$TERMUX_HOME/freebuff-spawn-shim.so"

    local remote_cache=$TERMUX_PREFIX/tmp/freebuff-native
    local -a remote=(adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE"
        /system/bin/env
        "HOME=$TERMUX_HOME" "PREFIX=$TERMUX_PREFIX" "TMPDIR=$TERMUX_PREFIX/tmp"
        "PATH=$TERMUX_PREFIX/bin:/system/bin:/system/xbin"
        "LD_LIBRARY_PATH=$TERMUX_PREFIX/lib"
        "FREEBUFF_GLIBC_METHOD=dpkg"
        "FREEBUFF_RELEASE_METADATA_FILE=$remote_cache/freebuff-latest.json"
        "FREEBUFF_RELEASE_CACHE_ONLY=1"
        "FREEBUFF_SHIM_PREBUILT=$TERMUX_HOME/freebuff-spawn-shim.so"
        "$TERMUX_PREFIX/bin/bash" "$TERMUX_HOME/ci-termux-native-install.sh"
        "$TERMUX_HOME/freebuff-native.deb")

    # The device writes the same output to this file. The host pipe alone cannot
    # say where a hung install stopped (run 46296957999), so this copy is the
    # authoritative stage log.
    local remote_log="$TERMUX_HOME/ci-native-install.log"
    adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" rm -f "$remote_log" \
        >/dev/null 2>&1 || true

    log "installing freebuff-native in Termux with the pre-seeded dpkg closure (budget ${NATIVE_TIMEOUT}s)"
    local status
    set +e
    # Use `adb shell`, not `adb exec-in`: exec-in waits for stdin after the
    # remote command exits, so run 46883564911 wrote NATIVE INSTALL COMPLETE and
    # then sat until the 300s budget killed adb (exit 124). `adb shell` returns
    # with the remote command and needs no stdin; the device log below is still
    # read when the stream is empty or cut short.
    # --kill-after is what makes the budget real: adb can outlive a TERM while a
    # grandchild keeps the stream open. Redirect to the file rather than piping
    # through tee: the adb server can inherit the pipe's write end and keep tee
    # (and the job) waiting long after timeout killed the client (run 46755245796
    # hit the 30-minute limit this way).
    timeout --kill-after=30s "$NATIVE_TIMEOUT" "${remote[@]}" \
        > "$OUT/native-install.txt" 2>&1
    status=$?
    set -e

    # Prefer the device copy when the stream was empty or cut short.
    if timeout --kill-after=10s 60 adb -s "$SERIAL" exec-out \
            run-as "$TERMUX_PACKAGE" cat "$remote_log" \
            > "$OUT/native-install.remote.txt" 2>/dev/null; then
        if [ -s "$OUT/native-install.remote.txt" ]; then
            mv "$OUT/native-install.remote.txt" "$OUT/native-install.txt"
        else
            rm -f "$OUT/native-install.remote.txt"
        fi
    fi

    require_native_complete "$status" "$OUT/native-install.txt"

    NATIVE_SECONDS=$((SECONDS - started))
    NATIVE_READY=1
    configure_shim_log
    NATIVE_REASON="freebuff-native --check exited 0"
    NATIVE_STAGE=""
    log "freebuff-native is installed and --check passed"
    log "native step: ${NATIVE_SECONDS}s (payload cache ${NATIVE_PAYLOAD_CACHE:-unknown}; targets: <=240 s cold, <=60 s warm)"
}

install_app() {
    log "installing the app and androidTest APKs"
    adb -s "$SERIAL" uninstall "$PACKAGE" >/dev/null 2>&1 || true
    adb -s "$SERIAL" uninstall "$TEST_PACKAGE" >/dev/null 2>&1 || true
    adb -s "$SERIAL" install -r "$APK" > "$OUT/app-install.txt" 2>&1 \
        || { cat "$OUT/app-install.txt" >&2; die "adb install of the app APK failed"; }
    adb -s "$SERIAL" install -r "$TEST_APK" >> "$OUT/app-install.txt" 2>&1 \
        || { tail -n 20 "$OUT/app-install.txt" >&2; die "adb install of the androidTest APK failed"; }
    [ "$(grep -c '^Success' "$OUT/app-install.txt")" -eq 2 ] \
        || { tail -n 20 "$OUT/app-install.txt" >&2; die "both installs must report Success"; }

    adb -s "$SERIAL" shell pm list packages "$TEST_PACKAGE" \
        > "$OUT/pm-packages.txt" 2>&1
    grep -q "package:$TEST_PACKAGE" "$OUT/pm-packages.txt" \
        || { cat "$OUT/pm-packages.txt" >&2; die "the androidTest package is not installed"; }

    adb -s "$SERIAL" shell pm grant "$PACKAGE" "$PERMISSION" \
        > "$OUT/pm-grant.txt" 2>&1 \
        || { cat "$OUT/pm-grant.txt" >&2; die "pm grant $PERMISSION failed"; }
}

diagnose_app_context() {
    cat > "$OUT/ci-app-context.sh" <<'EOF'
#!/data/data/com.termux/files/usr/bin/bash
exec > "$HOME/app-context.txt" 2>&1
set +e
echo "uid=$(id -u)"
echo "HOME=$HOME"
echo "PATH=$PATH"
echo "LD_PRELOAD=${LD_PRELOAD:-unset}"
echo "FREEBUFF_SHIM_LOG=${FREEBUFF_SHIM_LOG:-unset}"
echo "== shim"
ls -l "$HOME/.config/manicode/freebuff-spawn-shim.so"
echo "== default version"
timeout 20 freebuff --version
echo "rc=$?"
echo "== version with log"
rm -f "$HOME/shim.log"
FREEBUFF_SHIM_LOG="$HOME/shim.log" timeout 20 freebuff --version
echo "rc=$?"
echo "== shim log"
cat "$HOME/shim.log" 2>/dev/null
echo "== loader resolution"
rm -f "$HOME/lddebug.txt"
LD_DEBUG=libs FREEBUFF_SHIM_LOG="$HOME/shim.log" timeout 20 freebuff --version >/dev/null 2>"$HOME/lddebug.txt"
echo "rc=$?"
grep -i 'freebuff-spawn-shim' "$HOME/lddebug.txt" | head -10
echo "== direct loader"
LD_PRELOAD="$HOME/.config/manicode/freebuff-spawn-shim.so" FREEBUFF_SHIM_LOG="$HOME/shim.log" \
    timeout 20 "$PREFIX/glibc/lib/ld-linux-x86-64.so.2" --library-path "$PREFIX/glibc/lib" \
    "$HOME/.config/manicode/freebuff" --version
echo "rc=$?"
echo "== shim log after direct"
cat "$HOME/shim.log" 2>/dev/null
EOF
    push_termux_file "$OUT/ci-app-context.sh" "$TERMUX_HOME/ci-app-context.sh"
    adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" \
        chmod 700 "$TERMUX_HOME/ci-app-context.sh" >/dev/null 2>&1 || true
    adb -s "$SERIAL" root > "$OUT/adb-root.txt" 2>&1 || true
    adb -s "$SERIAL" wait-for-device >/dev/null 2>&1 || true
    adb -s "$SERIAL" shell am start-foreground-service \
        -n com.termux/com.termux.app.RunCommandService \
        -a com.termux.RUN_COMMAND \
        --es com.termux.RUN_COMMAND_PATH "$TERMUX_HOME/ci-app-context.sh" \
        --es com.termux.RUN_COMMAND_WORKDIR "$TERMUX_HOME" \
        --es com.termux.RUN_COMMAND_RUNNER app-shell \
        > "$OUT/app-context-start.txt" 2>&1 || true
    local i
    for i in $(seq 1 60); do
        if adb -s "$SERIAL" shell run-as "$TERMUX_PACKAGE" test -s \
                "$TERMUX_HOME/app-context.txt" >/dev/null 2>&1; then
            break
        fi
        sleep 1
    done
    adb -s "$SERIAL" exec-out run-as "$TERMUX_PACKAGE" \
        cat "$TERMUX_HOME/app-context.txt" > "$OUT/app-context.txt" 2>/dev/null || true
    [ -s "$OUT/app-context.txt" ] || rm -f "$OUT/app-context.txt"
}

record_native_status() { # status reason [seconds] [cache]
    {
        printf 'status=%s\nreason=%s\n' "$1" "$2"
        if [ -n "${3:-}" ]; then printf 'seconds=%s\n' "$3"; fi
        if [ -n "${4:-}" ]; then printf 'cache=%s\n' "$4"; fi
    } > "$OUT/native-check.txt"
}

skip_native_in_provisioning() {
    NATIVE_READY=0
    # The workflow's NATIVE_CHECK=skip reason was selected at startup; keep it.
    # The CLI flag's reason applies only when no workflow reason was set.
    if [ -z "$NATIVE_REASON" ]; then
        NATIVE_REASON="--skip-native-check: the native install check was explicitly skipped"
    fi
    log "NATIVE CHECK: SKIPPED -- $NATIVE_REASON"
}

run_tests() {
    # The screenstream APK is downloaded and pinned by the workflow and handed
    # over in SCREENSTREAM_APK.  A manual run on an attached emulator can set
    # the same variable.  test/android-e2e.py records the run by default.
    local -a cmd=(python3 "$ROOT/test/android-e2e.py" --require-device
        --apk "$APK" --test-apk "$TEST_APK"
        --run-dir "$OUT/screenstream"
        --screenshots "$OUT/screenshots")
    if [ -n "${SERIAL:-}" ]; then
        cmd+=(--serial "$SERIAL")
    fi
    if [ -n "${SCREENSTREAM_APK:-}" ]; then
        cmd+=(--screenstream-apk "$SCREENSTREAM_APK")
    fi
    if [ "$NATIVE_READY" -ne 1 ]; then
        cmd+=(--skip-native)
    fi

    log "running test/android-e2e.py (screenstream recording in $OUT/screenstream)"
    local status
    set +e
    "${cmd[@]}" 2>&1 | tee "$OUT/instrumentation.txt"
    status=${PIPESTATUS[0]}
    set -e
    check_test_status "$status"
}

finish() {
    local status=$?
    if [ -n "${SERIAL:-}" ] && [ -d "${OUT:-}" ]; then
        if command -v timeout >/dev/null 2>&1; then
            timeout 20 adb -s "$SERIAL" logcat -d -t 500 \
                > "$OUT/logcat.txt" 2>&1 || true
        else
            adb -s "$SERIAL" logcat -d -t 500 > "$OUT/logcat.txt" 2>&1 || true
        fi
        if [ "${NATIVE_READY:-0}" -eq 1 ]; then
            timeout 20 adb -s "$SERIAL" exec-out run-as "$TERMUX_PACKAGE" \
                cat "$TERMUX_HOME/shim.log" > "$OUT/shim.log" 2>/dev/null || true
        fi
        adb devices > "$OUT/adb-devices.txt" 2>&1 || true
    fi
    if [ "$status" -ne 0 ]; then
        if [ -n "${NATIVE_STAGE:-}" ] && [ -n "${OUT:-}" ] \
                && [ ! -s "$OUT/native-check.txt" ]; then
            printf 'status=failed\nreason=the native install did not complete\n' \
                > "$OUT/native-check.txt"
        fi
        printf 'emulator e2e: failed (exit %s); artifacts are in %s\n' \
            "$status" "$OUT" >&2
    fi
    exit "$status"
}

parse_args() {
    while (($#)); do
        case $1 in
            --preflight) MODE=preflight ;;
            --serial)
                (($# >= 2)) || die "--serial needs a value"
                SERIAL_ARG=$2
                shift
                ;;
            --serial=*) SERIAL_ARG=${1#*=} ;;
            --out)
                (($# >= 2)) || die "--out needs a value"
                OUT=$2
                shift
                ;;
            --out=*) OUT=${1#*=} ;;
            --apk)
                (($# >= 2)) || die "--apk needs a value"
                APK=$2
                shift
                ;;
            --apk=*) APK=${1#*=} ;;
            --test-apk)
                (($# >= 2)) || die "--test-apk needs a value"
                TEST_APK=$2
                shift
                ;;
            --test-apk=*) TEST_APK=${1#*=} ;;
            --skip-native-check) NATIVE=0 ;;
            --no-build) BUILD=0 ;;
            --no-provision) PROVISION=0 ;;
            --native-timeout)
                (($# >= 2)) || die "--native-timeout needs a value"
                NATIVE_TIMEOUT=$2
                shift
                ;;
            --native-timeout=*) NATIVE_TIMEOUT=${1#*=} ;;
            -h|--help) usage; exit 0 ;;
            *) die "unknown argument: $1 (try --help)" ;;
        esac
        shift
    done

    case $NATIVE_TIMEOUT in
        ''|*[!0-9]*|0) die "--native-timeout must be a positive integer, not '$NATIVE_TIMEOUT'" ;;
    esac
}

main() {
    parse_args "$@"
    mkdir -p "$OUT" "$CACHE"
    : > "$OUT/run.log"
    trap finish EXIT

    log "freebuff-native Android setup e2e (x86_64 compatibility coverage)"
    preflight

    if [ "$MODE" = preflight ]; then
        log "preflight ok: $SERIAL (API $API, $ABI)"
        return 0
    fi

    if [ "$BUILD" -eq 1 ]; then
        build_app
    fi
    verify_apks

    if [ "$PROVISION" -eq 1 ]; then
        need curl
        provision_termux
        if [ "$NATIVE" -eq 1 ]; then
            install_native
        else
            skip_native_in_provisioning
        fi
        install_app
    else
        NATIVE_READY=0
        NATIVE_REASON="--no-provision: Termux and freebuff-native were not installed by this wrapper"
        log "NATIVE CHECK: SKIPPED -- $NATIVE_REASON"
    fi

    if [ "$NATIVE_READY" -eq 1 ]; then
        record_native_status complete "$NATIVE_REASON" "$NATIVE_SECONDS" \
            "${NATIVE_PAYLOAD_CACHE:-unknown}"
        diagnose_app_context || true
    else
        record_native_status skipped "$NATIVE_REASON"
    fi

    run_tests

    if [ "$NATIVE_READY" -eq 1 ]; then
        log "ok (including the complete native install check)"
    else
        log "ok (UI/consent/About/denied only; the native check was explicitly skipped, not passed)"
    fi
}

# Sourcing the script must not run it: the deviceless tests use check_test_status
# and the parsers directly.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
