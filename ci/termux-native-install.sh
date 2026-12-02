#!/data/data/com.termux/files/usr/bin/bash
# Install freebuff-native inside Termux on the emulator.
#
# ci/emulator-e2e.sh copies this file into Termux's home and runs it through
# `run-as com.termux` with PREFIX/HOME/PATH/LD_LIBRARY_PATH set.  It is not
# executed on the host.
#
#   ci-termux-native-install.sh freebuff-native.deb
#
# With a .deb it installs the release package (the CI path).  Without one it
# falls back to the documented APT repository installer for manual runs.  The
# CI wrapper pre-seeds the glibc index, the 41-package closure, the freebuff
# archive, the npm metadata, and the ripgrep/pcre2 packages in
# $PREFIX/tmp/freebuff-native, sets FREEBUFF_GLIBC_METHOD=dpkg and
# FREEBUFF_RELEASE_CACHE_ONLY=1, and leaves curl/wget/pkg untouched: the device
# only runs dpkg and the installer's local checks.  It then runs
# `freebuff-native --download`, which installs the glibc runtime and the
# freebuff release, and finishes with the installer's own `--check`.  The final
# line is the marker the wrapper requires.

set -euo pipefail

# Keep a copy on the device: the host reads the streamed output, but a run that
# is killed by the job timeout never delivers it (run 46296957999 arrived with
# an empty native-install.txt). Every stage below is echoed before it runs, so
# this file names the step that hung.
if [ -z "${CI_NATIVE_LOG_ACTIVE:-}" ]; then
    export CI_NATIVE_LOG_ACTIVE=1
    exec > >(tee -a "$HOME/ci-native-install.log") 2>&1
fi

PREFIX=${PREFIX:-/data/data/com.termux/files/usr}
HOME=${HOME:-/data/data/com.termux/files/home}
export PREFIX HOME
export TMPDIR=${TMPDIR:-$PREFIX/tmp}
CACHE=$TMPDIR/freebuff-native
export PATH="$PREFIX/bin:/system/bin:/system/xbin"
export LD_LIBRARY_PATH=${LD_LIBRARY_PATH:-$PREFIX/lib}
export DEBIAN_FRONTEND=noninteractive

if [ -n "${1:-}" ]; then
    echo "== dpkg -i $1"
    if ! dpkg -i "$1"; then
        echo "NATIVE INSTALL BLOCKED: dpkg -i failed for $1"
        exit 4
    fi
else
    # Only the manual APT fallback needs curl.  The CI path is pre-seeded, so it
    # must not invoke pkg just to install a downloader it never uses.
    if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
        echo "== installing curl"
        pkg install -y curl
    fi
    echo "== APT installer fallback"
    curl -fsSL https://mbanucu.github.io/freebuff-native-termux/install.sh | bash
    pkg install -y freebuff-native
fi

# The freebuff archive has no ripgrep, and the installer's --download path would
# otherwise call `pkg install ripgrep`, which needs the flaky slirp network.  The
# host pre-seeded the Termux packages; install them locally.  The directory only
# exists on the CI path; the manual fallback gets ripgrep from pkg.
if [ -d "$CACHE/tools" ]; then
    echo "== dpkg -i the pre-seeded ripgrep"
    shopt -s nullglob
    tools=("$CACHE"/tools/*.deb)
    shopt -u nullglob
    if [ "${#tools[@]}" -eq 0 ]; then
        echo "NATIVE INSTALL BLOCKED: no pre-seeded ripgrep packages in $CACHE/tools"
        exit 6
    fi
    echo "== dpkg -i ${tools[*]##*/}"
    if ! dpkg -i "${tools[@]}"; then
        echo "NATIVE INSTALL BLOCKED: dpkg -i failed for the pre-seeded ripgrep: ${tools[*]##*/}"
        exit 7
    fi
    if ! "$PREFIX/bin/rg" --version >/dev/null 2>&1; then
        echo "NATIVE INSTALL BLOCKED: the pre-seeded ripgrep at $PREFIX/bin/rg does not run"
        exit 8
    fi
fi

# Bun 1.3.x issues statx directly on Android, where the app seccomp policy
# traps it instead of returning ENOSYS; the released freebuff-native 1.2.1
# prebuilt shim does not handle that yet.  The e2e builds the workspace shim and
# installs it before --download, so the installer keeps it (ensure_shim skips a
# present shim) and the app's RUN_COMMAND check gets the ENOSYS fallback.
if [ -n "${FREEBUFF_SHIM_PREBUILT:-}" ]; then
    echo "== install the e2e spawn/SIGSYS shim"
    if [ ! -s "$FREEBUFF_SHIM_PREBUILT" ]; then
        echo "NATIVE INSTALL BLOCKED: missing $FREEBUFF_SHIM_PREBUILT"
        exit 9
    fi
    if [ "$(head -c 4 "$FREEBUFF_SHIM_PREBUILT")" != $'\177ELF' ]; then
        echo "NATIVE INSTALL BLOCKED: $FREEBUFF_SHIM_PREBUILT is not an ELF object"
        exit 9
    fi
    mkdir -p "$HOME/.config/manicode"
    cp "$FREEBUFF_SHIM_PREBUILT" "$HOME/.config/manicode/freebuff-spawn-shim.so"
    chmod 700 "$HOME/.config/manicode/freebuff-spawn-shim.so"
fi

echo "== freebuff-native --download"
# Two runs burned the whole job budget here. 46300095810 reached the wrapper,
# where `freebuff --version` failed; 46301698885 stopped at the glibc apt source
# and the host never saw an exit because `adb exec-in` keeps the stream open
# until stdin closes (the wrapper now redirects /dev/null). Bound the step and
# dump the real error, so the blocker is written down instead of hidden.
if ! timeout --kill-after=30s 420 freebuff-native --download; then
    echo "== diagnostics: the install did not finish"
    echo "---- freebuff --version"
    timeout 60 freebuff --version 2>&1 | tail -40 || true
    echo "---- freebuff doctor"
    timeout 90 freebuff doctor 2>&1 | tail -80 || true
    echo "---- freebuff-native --check"
    timeout 60 freebuff-native --check 2>&1 | tail -40 || true
    echo "NATIVE INSTALL BLOCKED: freebuff-native --download did not finish on x86_64; the last step above is where it stopped"
    exit 3
fi

echo "== freebuff-native --check"
if ! freebuff-native --check; then
    echo "NATIVE INSTALL BLOCKED: freebuff-native --check failed"
    exit 5
fi

# The app runs its check with Termux's own environment, whose PATH is only
# $PREFIX/bin (no /system/bin).  Reproduce that here so a status-card failure
# names the exact command: this diagnostic is non-fatal, the marker and the
# installer's own check above remain the gate.
echo "== app-like check environment"
(
    export PATH="$PREFIX/bin"
    unset LD_LIBRARY_PATH LD_PRELOAD
    echo "timeout=$(command -v timeout || echo missing)"
    echo "freebuff=$(command -v freebuff || echo missing)"
    if out=$(timeout 20 freebuff --version </dev/null 2>&1); then rc=0; else rc=$?; fi
    echo "freebuff --version rc=$rc out=$out"
) || true

echo "NATIVE INSTALL COMPLETE"
