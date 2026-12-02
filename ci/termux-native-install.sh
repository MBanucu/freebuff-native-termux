#!/data/data/com.termux/files/usr/bin/bash
# Install freebuff-native inside Termux on the emulator.
#
# ci/emulator-e2e.sh copies this file into Termux's home and runs it through
# `run-as com.termux` with PREFIX/HOME/PATH/LD_LIBRARY_PATH set.  It is not
# executed on the host.
#
#   ci-termux-native-install.sh [freebuff-native.deb]
#
# With a .deb it installs the release package (the preferred path).  Without
# one it falls back to the documented APT repository installer.  Either way it
# then runs `freebuff-native --download`, which installs the glibc runtime, the
# freebuff release and ripgrep, and finishes with the installer's own
# `--check`.  The final line is the marker the wrapper requires.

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
export PATH="$PREFIX/bin:/system/bin:/system/xbin"
export LD_LIBRARY_PATH=${LD_LIBRARY_PATH:-$PREFIX/lib}
export DEBIAN_FRONTEND=noninteractive

if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    echo "== installing curl"
    pkg install -y curl
fi

if [ -n "${1:-}" ]; then
    echo "== dpkg -i $1"
    if ! dpkg -i "$1"; then
        dpkg --configure -a
    fi
else
    echo "== APT installer fallback"
    curl -fsSL https://mbanucu.github.io/freebuff-native-termux/install.sh | bash
    pkg install -y freebuff-native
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
freebuff-native --check

echo "NATIVE INSTALL COMPLETE"
