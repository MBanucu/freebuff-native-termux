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
# freebuff release, and finishes with the installer's own `--check`.  On x86_64
# it also patches the glibc loader's early `access` call for the app seccomp
# policy and runs the exact app-like `freebuff --version`; that check must pass
# before the final line, which is the marker the wrapper requires.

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

# Android's x86_64 app seccomp policy traps access(2) with SECCOMP_RET_TRAP.
# Termux's glibc loader calls access("/etc/ld.so.preload") before it processes
# LD_PRELOAD, so a process started by the Termux app (RUN_COMMAND) dies before
# the spawn/SIGSYS shim's constructors run.  aarch64 glibc uses faccessat and is
# unaffected.  Rewrite the loader's __access to faccessat at the fixed 24-byte
# site; the error path immediately after it is untouched.  Both hashes are
# pinned, so a different loader fails closed instead of shipping a guess.
X86_64_LOADER=ld-linux-x86-64.so.2
X86_64_LOADER_SHA256=34f2963710e5606e3598f00f16d5efb37b00d68b4d73bc45ac5ae1accc72a7f6
X86_64_LOADER_PATCHED_SHA256=ad6da47720793cdb5008934d4cd5c480a9673692d39e9b15d1ba63a878cc5b2d
X86_64_LOADER_PATCH_OFFSET=$((0x274d0))
# endbr64; mov %esi,%edx; mov %rdi,%rsi; push $-100; pop %rdi; mov $269,%eax;
# syscall; test %eax,%eax; js <error>; ret
X86_64_LOADER_PATCH='\0363\0017\0036\0372\0211\0362\0110\0211\0376\0152\0234\0137\0270\0015\0001\0000\0000\0017\0005\0205\0300\0170\0001\0303'

sha256_of() { # file
    local out
    out=$(sha256sum "$1") || return 1
    printf '%s\n' "${out%% *}"
}

# Patch a copy, verify the exact patched digest, then rename it over the loader
# atomically.  A re-run accepts the patched digest and does nothing.
patch_x86_64_loader() {
    local loader=$PREFIX/glibc/lib/$X86_64_LOADER
    local tmp=$loader.patched got

    [ "$(uname -m)" = x86_64 ] || return 0
    echo "== patch the x86_64 glibc loader for the app seccomp policy"
    if [ ! -f "$loader" ]; then
        echo "NATIVE INSTALL BLOCKED: missing glibc loader $loader"
        return 10
    fi
    got=$(sha256_of "$loader") || {
        echo "NATIVE INSTALL BLOCKED: cannot hash $loader"
        return 10
    }
    if [ "$got" = "$X86_64_LOADER_PATCHED_SHA256" ]; then
        echo "x86_64 glibc loader already patched ($got)"
        return 0
    fi
    if [ "$got" != "$X86_64_LOADER_SHA256" ]; then
        echo "NATIVE INSTALL BLOCKED: $loader has sha256 $got, expected $X86_64_LOADER_SHA256 (or the patched $X86_64_LOADER_PATCHED_SHA256)"
        return 10
    fi
    rm -f "$tmp"
    if ! cp -f "$loader" "$tmp"; then
        echo "NATIVE INSTALL BLOCKED: cannot copy $loader"
        return 10
    fi
    if ! printf '%b' "$X86_64_LOADER_PATCH" |
            dd of="$tmp" bs=1 seek="$X86_64_LOADER_PATCH_OFFSET" \
                conv=notrunc status=none; then
        rm -f "$tmp"
        echo "NATIVE INSTALL BLOCKED: cannot write the loader patch to $loader"
        return 10
    fi
    got=$(sha256_of "$tmp") || {
        rm -f "$tmp"
        echo "NATIVE INSTALL BLOCKED: cannot hash the patched loader"
        return 10
    }
    if [ "$got" != "$X86_64_LOADER_PATCHED_SHA256" ]; then
        rm -f "$tmp"
        echo "NATIVE INSTALL BLOCKED: the patched loader has sha256 $got, expected $X86_64_LOADER_PATCHED_SHA256"
        return 10
    fi
    chmod 700 "$tmp" || {
        rm -f "$tmp"
        echo "NATIVE INSTALL BLOCKED: cannot set the loader mode"
        return 10
    }
    if ! mv -f "$tmp" "$loader"; then
        rm -f "$tmp"
        echo "NATIVE INSTALL BLOCKED: cannot replace $loader"
        return 10
    fi
    echo "x86_64 glibc loader patched ($got)"
}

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

if ! patch_x86_64_loader; then
    exit 10
fi

# The app runs its status check with Termux's own environment, whose PATH is
# only $PREFIX/bin (no /system/bin), and under the app seccomp policy.
# Reproduce that exact command; the UI's status card requires Installed, so a
# failure must fail the native step instead of surfacing later as an opaque
# assertion.
echo "== app-like check environment"
app_rc=0
app_out=$(
    export PATH="$PREFIX/bin"
    unset LD_LIBRARY_PATH LD_PRELOAD
    echo "timeout=$(command -v timeout || echo missing)" >&2
    echo "freebuff=$(command -v freebuff || echo missing)" >&2
    timeout 20 freebuff --version </dev/null 2>&1
) || app_rc=$?
echo "freebuff --version rc=$app_rc out=$app_out"
if [ "$app_rc" -ne 0 ]; then
    echo "NATIVE INSTALL BLOCKED: the app-like freebuff --version failed (exit $app_rc)"
    exit 11
fi

echo "NATIVE INSTALL COMPLETE"
