#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Host proof for the x86_64 glibc runtime.  This is the chain the Termux install
# uses, without Termux or an emulator:
#
#   1. resolve freebuff's version and linux-x64 checksum from the npm metadata;
#   2. download the archive and verify its sha256;
#   3. fetch the published x86_64 glibc index (Packages.gz, plain fallback);
#   4. resolve the closure with the installer's own packages_to_tsv and
#      resolve_package_closure, download every deb and verify each index SHA256;
#   5. extract the debs with dpkg-deb -x into a temporary Termux prefix;
#   6. start the real binary through the extracted loader:
#        ld.so --library-path $GLIBC_DIR/lib freebuff --version
#      and require the version to match the npm metadata, then require
#      `freebuff --help` to exit 0.
#
# The extracted 138 MB binary is never cached and never committed.  The cache
# holds only the compressed archive, the decompressed index and the debs; a
# second run re-verifies their checksums and does not download them again.
# --require-cache turns any missing or corrupt large payload into a failure, so
# CI can prove the cache path after the first run.
#
# The Android emulator e2e remains the Android-specific proof; this one isolates
# the binary + glibc + index compatibility.
#
# Usage:
#   bash test/host-runtime-test.sh [--cache DIR] [--require-cache]
#   bash test/host-runtime-test.sh --cache-key
#
# Environment:
#   FREEBUFF_HOST_CACHE  cache directory (default: $XDG_CACHE_HOME or
#                        ~/.cache, then /freebuff-native-host)
#
# --cache-key downloads only the npm metadata and the small index, prints the
# cache key on stdout (logs go to stderr) and exits; the CI workflow uses that
# key for actions/cache.  The key covers the x86_64 index hash, the freebuff
# version and a recipe suffix.

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)

# shellcheck source=/dev/null
source "$ROOT/lib/common.sh"
# shellcheck source=/dev/null
source "$ROOT/lib/glibc.sh"
# shellcheck source=/dev/null
source "$ROOT/lib/release.sh"
# shellcheck source=/dev/null
source "$ROOT/lib/config.sh"

# The published x86_64 index and loader names.  This proof is deliberately one
# architecture: the cache key and the published index are both x86_64-specific.
PKGARCH=x86_64
LOADER=ld-linux-x86-64.so.2
# Read by the sourced installer helpers; ShellCheck cannot see across them.
# shellcheck disable=SC2034
FORCE=0
# shellcheck disable=SC2034
CHANGED=0
REQUIRE_CACHE=0
CACHE_KEY=0
CACHE=${FREEBUFF_HOST_CACHE:-}
HOST_CACHE_MISSES=0
HOST_CACHE_MISS_EXAMPLES=''
WORK=''

usage() {
    cat <<'EOF'
Usage: bash test/host-runtime-test.sh [options]

  --cache DIR       cache the archive, index and debs in DIR
  --require-cache   fail instead of downloading a missing or corrupt archive/deb
  --cache-key       print the actions/cache key and exit
  -h, --help        show this help

Environment: FREEBUFF_HOST_CACHE sets the cache directory.
EOF
}

parse_cli_args() {
    while (($#)); do
        case $1 in
            --cache)
                (($# >= 2)) || die "--cache needs a directory"
                CACHE=$2
                shift
                ;;
            --cache=*) CACHE=${1#--cache=} ;;
            --require-cache) REQUIRE_CACHE=1 ;;
            --cache-key) CACHE_KEY=1 ;;
            -h|--help) usage; exit 0 ;;
            *) die "unknown option: $1 (try --help)" ;;
        esac
        shift
    done
    if [[ -z $CACHE ]]; then
        : "${HOME:?HOME is not set and FREEBUFF_HOST_CACHE is empty}"
        CACHE=${XDG_CACHE_HOME:-$HOME/.cache}/freebuff-native-host
    fi
}

require_x86_64_host() {
    local machine
    machine=$(uname -m)
    case $machine in
        x86_64|amd64) ;;
        *) die "this proof targets x86_64; host is $machine (the Android proof is emulator-e2e)" ;;
    esac
}

host_require_tools() {
    command -v tar >/dev/null 2>&1 ||
        die "tar is missing; install it before running the host proof"
    command -v dpkg-deb >/dev/null 2>&1 ||
        die "dpkg-deb is missing; install dpkg before running the host proof"
    command -v timeout >/dev/null 2>&1 ||
        die "timeout is missing; install coreutils before running the host proof"
    if ! command -v sha256sum >/dev/null 2>&1 &&
       ! command -v shasum >/dev/null 2>&1 &&
       ! command -v openssl >/dev/null 2>&1; then
        die "no sha256 tool (sha256sum, shasum or openssl); refusing to skip checksum verification"
    fi
}

# Record a payload that is not in the cache.  The first run downloads it; a
# --require-cache run fails before touching the network for it.
host_cache_miss() { # description
    HOST_CACHE_MISSES=$((HOST_CACHE_MISSES + 1))
    if ((HOST_CACHE_MISSES <= 3)); then
        HOST_CACHE_MISS_EXAMPLES+="${HOST_CACHE_MISS_EXAMPLES:+; }$1"
    fi
}

host_require_cached_payloads() {
    if ((REQUIRE_CACHE && HOST_CACHE_MISSES)); then
        die "--require-cache: $HOST_CACHE_MISSES large payload(s) are missing or corrupt (${HOST_CACHE_MISS_EXAMPLES:-unknown}); run once without --require-cache to download them"
    fi
}

# A cached deb is trusted only after the index SHA256 matches.  A mismatch is
# removed so the normal path re-fetches it; --require-cache reports it instead.
host_check_deb_cache() { # list debdir
    local list=$1 debdir=$2 pkg fn sha deb got
    while IFS=$'\t' read -r pkg _ fn sha; do
        deb=$debdir/${fn##*/}
        if [[ ! -s $deb ]]; then
            host_cache_miss "$pkg ($deb missing)"
            continue
        fi
        got=$(sha256_of_file "$deb" || true)
        if [[ -z $got || $got != "$sha" ]]; then
            host_cache_miss "$pkg ($deb checksum mismatch)"
            warn "cached $pkg does not match the index SHA256"
            if ((!REQUIRE_CACHE)); then rm -f "$deb"; fi
        fi
    done <"$list"
}

# Print the actions/cache key.  The index is fetched fresh so a changed index
# gets a new key; only the small metadata and index are fetched here.
print_cache_key() {
    local index_sha
    mkdir -p "$CACHE"
    resolve_release "$PKGARCH"
    # Read by fetch_glibc_index in lib/glibc.sh.
    # shellcheck disable=SC2034
    FORCE=1
    fetch_glibc_index
    index_sha=$(sha256_of_file "$IDX_PATH") || die "cannot hash $IDX_PATH"
    log "freebuff $RELEASE_VERSION, x86_64 index sha256 $index_sha"
    printf '%s\n' "x86_64-$RELEASE_VERSION-$index_sha-v1"
}

run_proof() {
    local started=$SECONDS
    local archive tsv closure prefix_root binary loader
    local index_count index_sha closure_count archive_bytes deb_bytes binary_bytes
    local loader_bytes libc_bytes deb size version_out help_out help_first
    mkdir -p "$CACHE"
    host_require_tools
    resolve_release "$PKGARCH"

    fetch_glibc_index
    index_count=$(grep -c '^Package: ' "$IDX_PATH" || true)
    index_sha=$(sha256_of_file "$IDX_PATH") || die "cannot hash $IDX_PATH"
    log "index: $IDX_PATH ($index_count packages, sha256 $index_sha)"

    tsv=$CACHE/Packages.$PKGARCH.tsv
    packages_to_tsv "$IDX_PATH" >"$tsv"

    closure=$CACHE/glibc-closure.list
    # The real resolver, not a copy: a missing root fails here instead of
    # producing an empty closure.
    resolve_package_closure "$tsv" glibc-runner >"$closure"
    closure_count=$(grep -c '' "$closure" || true)
    ((closure_count)) || die "the glibc closure is empty"

    archive=$CACHE/freebuff-$RELEASE_TARGET.tar.gz
    if ! release_archive_matches "$archive" "$RELEASE_SUM"; then
        if [[ -e $archive ]]; then
            host_cache_miss "freebuff archive ($archive checksum mismatch)"
            warn "discarding a cached freebuff archive that does not match the checksum"
            if ((!REQUIRE_CACHE)); then rm -f "$archive"; fi
        else
            host_cache_miss "freebuff archive ($archive missing)"
        fi
    fi
    host_check_deb_cache "$closure" "$CACHE/debs"
    host_require_cached_payloads

    if ((HOST_CACHE_MISSES)); then
        log "cache misses: $HOST_CACHE_MISSES large payload(s); downloading"
    else
        log "cache misses: 0 (archive and $closure_count debs verified from cache)"
    fi

    download_release_archive "$RELEASE_URL" "$RELEASE_SUM" "$archive"
    download_glibc_packages "$closure" "$CACHE/debs"
    # Mandatory even when every deb came from the cache: a corrupt entry must
    # never reach dpkg-deb.
    verify_glibc_packages "$closure" "$CACHE/debs"

    WORK=$(mktemp -d 2>/dev/null || mktemp -d -t freebuff-host-runtime)
    trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
    extract_release_archive "$archive" "$WORK/extract"
    binary=$WORK/extract/freebuff

    prefix_root=$WORK/prefix
    mkdir -p "$prefix_root"
    while IFS=$'\t' read -r _ _ fn _; do
        deb=$CACHE/debs/${fn##*/}
        dpkg-deb -x "$deb" "$prefix_root" || die "dpkg-deb -x failed for $deb"
    done <"$closure"

    # dpkg-deb -x keeps the Termux package root, so the prefix is the same tree
    # a real dpkg install would create under $PREFIX.
    GLIBC_DIR=$prefix_root/data/data/com.termux/files/usr/glibc
    [[ -s $GLIBC_DIR/lib/libc.so.6 ]] ||
        die "the extracted debs did not provide $GLIBC_DIR/lib/libc.so.6"
    loader=$GLIBC_DIR/bin/ld.so
    [[ -e $loader ]] || loader=$GLIBC_DIR/lib/$LOADER
    [[ -x $loader ]] || die "the extracted debs did not provide a loader at $GLIBC_DIR/bin/ld.so or $GLIBC_DIR/lib/$LOADER"

    local host_home=$WORK/home
    local host_tmp=$WORK/tmp
    mkdir -p "$host_home" "$host_tmp"
    # The real chain: the pristine binary is started by the extracted loader.
    # HOME is a throwaway directory so --version/--help never read or write the
    # runner's credentials, and the loader variables from the host are dropped.
    run_freebuff() {
        (
            unset LD_PRELOAD LD_LIBRARY_PATH
            HOME=$host_home TMPDIR=$host_tmp TERM=dumb \
                timeout -k 5 120 "$loader" --library-path "$GLIBC_DIR/lib" \
                "$binary" "$@" </dev/null
        )
    }

    if ! version_out=$(run_freebuff --version 2>&1); then
        die "freebuff --version failed through $loader:
$version_out"
    fi
    if [[ $version_out != "$RELEASE_VERSION" ]]; then
        die "freebuff --version printed '$version_out', but the npm metadata says '$RELEASE_VERSION'"
    fi
    if ! help_out=$(run_freebuff --help 2>&1); then
        die "freebuff --help failed through $loader:
$help_out"
    fi
    help_first=${help_out%%$'\n'*}

    archive_bytes=$(wc -c <"$archive")
    binary_bytes=$(wc -c <"$binary")
    loader_bytes=$(wc -c <"$loader")
    libc_bytes=$(wc -c <"$GLIBC_DIR/lib/libc.so.6")
    deb_bytes=0
    while IFS=$'\t' read -r _ _ fn _; do
        deb=$CACHE/debs/${fn##*/}
        size=$(wc -c <"$deb")
        deb_bytes=$((deb_bytes + size))
    done <"$closure"

    log "freebuff version : $RELEASE_VERSION"
    log "archive bytes    : $archive_bytes"
    log "index packages   : $index_count"
    log "closure packages : $closure_count"
    log "deb bytes        : $deb_bytes"
    log "loader bytes     : $loader_bytes ($loader)"
    log "libc bytes       : $libc_bytes"
    log "binary bytes     : $binary_bytes"
    log "version output   : $version_out"
    log "help output      : $help_first"
    log "wall time        : $((SECONDS - started))s"
    ok "freebuff $RELEASE_VERSION runs through the extracted x86_64 glibc loader"
}

main() {
    parse_cli_args "$@"
    require_x86_64_host
    # --cache-key is captured by CI; keep stdout to the key alone.
    if ((CACHE_KEY)); then
        log() { printf '%s\n' "$*" >&2; }
        ok()  { printf '[ok] %s\n' "$*" >&2; }
        act() { printf '[+] %s\n' "$*" >&2; }
        print_cache_key
        return 0
    fi
    run_proof
}

main "$@"
