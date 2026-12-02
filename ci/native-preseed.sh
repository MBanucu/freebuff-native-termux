#!/usr/bin/env bash
# Host-side pre-seed for the x86_64 native install in the emulator e2e job.
#
# The emulator's slirp network is the least reliable part of the job, and the
# glibc closure (41 packages, ~81 MB) plus the freebuff linux-x64 archive
# (~52 MB) used to be downloaded through it.  This script resolves the same
# payloads on the host, verifies them, and leaves them for the workflow to cache
# and push into Termux's $CACHE:
#
#   Packages.x86_64             the published glibc index, plain text
#   debs/                       the full glibc closure, SHA-256 checked against the index
#   Packages.termux             the Termux main index, for ripgrep and pcre2
#   tools/                      ripgrep + pcre2, SHA-256 checked against that index
#   freebuff-latest.json        the npm metadata (version and archive checksum)
#   freebuff-linux-x64.tar.gz   the verified freebuff archive
#   freebuff-native.deb          the latest release .deb, digest checked
#   .complete                   the manifest that makes the entry reusable
#
# The cache key covers both index hashes, the freebuff version and the
# freebuff-native release, so a changed input is a new cache entry.  A missing
# or corrupt entry is discarded and fetched again; every .deb is still verified
# against the index SHA256 on every materialization.
#
#   ci/native-preseed.sh key [--scratch DIR]
#       resolve the current inputs and print the cache key
#   ci/native-preseed.sh materialize [--dir DIR] [--scratch DIR] [--key KEY]
#       verify the restored cache, or download it on a miss
#
# FREEBUFF_GLIBC_REPO, FREEBUFF_TERMUX_REPO, FREEBUFF_METADATA_URL,
# FREEBUFF_RELEASE_BASE and FREEBUFF_NATIVE_RELEASE_API can point at mirrors or
# local fixtures for tests.

set -Eeuo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
ARCH=x86_64
PKGARCH=$ARCH
CHANGED=0 FORCE=0
PAYLOAD_DIR=${FREEBUFF_PRESEED_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/freebuff-native-payload}
SCRATCH_DIR=${FREEBUFF_PRESEED_SCRATCH:-${TMPDIR:-/tmp}/freebuff-native-preseed}
TERMUX_REPO=${FREEBUFF_TERMUX_REPO:-https://packages-cf.termux.dev/apt/termux-main}
TERMUX_INDEX_FORMAT=${FREEBUFF_TERMUX_INDEX_FORMAT:-auto}
TERMUX_MIN_PACKAGES=${FREEBUFF_TERMUX_MIN_PACKAGES:-1000}
TOOLS_ROOT=ripgrep
STATE_FILE=''
EXPECTED_KEY=''
COMMAND=''

# The installer modules are host-safe: common.sh is downloads and hashing,
# glibc.sh resolves the published index into the same 41-package closure, and
# release.sh reads the npm metadata and verifies the archive.  Their log output
# goes to stderr so `key` stays machine-readable on stdout.
# shellcheck source=/dev/null
source "$ROOT/lib/common.sh"
# shellcheck source=/dev/null
source "$ROOT/lib/glibc.sh"
# shellcheck source=/dev/null
source "$ROOT/lib/release.sh"

log()  { printf 'native preseed: %s\n' "$*" >&2; }
ok()   { log "[ok] $*"; }
act()  { log "[+] $*"; }
warn() { log "[!] $*"; }
die()  { log "[x] $*"; exit 1; }

usage() {
    cat <<'EOF'
Usage: bash ci/native-preseed.sh key [options]
       bash ci/native-preseed.sh materialize [options]

  --dir DIR           payload directory (default: ~/.cache/freebuff-native-payload)
  --scratch DIR       resolved index/metadata directory (default: $TMPDIR/freebuff-native-preseed)
  --key KEY           require the resolved key to match (materialize)
  --state-file FILE   write cache=hit|miss and the resolved inputs there
  -h, --help          print this help

`key` downloads the small indexes/metadata/release JSON and prints the
actions/cache key.  `materialize` verifies the restored directory; only a miss or
a corrupt or partial entry downloads the ~135 MB payloads.
EOF
}

parse_args() {
    while (($#)); do
        case $1 in
            key|materialize) COMMAND=$1 ;;
            --dir)
                (($# >= 2)) || die "--dir needs a value"
                PAYLOAD_DIR=$2
                shift
                ;;
            --dir=*) PAYLOAD_DIR=${1#*=} ;;
            --scratch)
                (($# >= 2)) || die "--scratch needs a value"
                SCRATCH_DIR=$2
                shift
                ;;
            --scratch=*) SCRATCH_DIR=${1#*=} ;;
            --key)
                (($# >= 2)) || die "--key needs a value"
                EXPECTED_KEY=$2
                shift
                ;;
            --key=*) EXPECTED_KEY=${1#*=} ;;
            --state-file)
                (($# >= 2)) || die "--state-file needs a value"
                STATE_FILE=$2
                shift
                ;;
            --state-file=*) STATE_FILE=${1#*=} ;;
            -h|--help) usage; exit 0 ;;
            *) die "unknown argument: $1 (try --help)" ;;
        esac
        shift
    done
    [[ -n $COMMAND ]] || die "choose key or materialize (try --help)"
}

runner_os() {
    printf '%s\n' "${RUNNER_OS:-$(uname -s)}"
}

runner_arch() {
    printf '%s\n' "${RUNNER_ARCH:-$(uname -m)}"
}

termux_index_url() { # format -> URL
    local file
    case $1 in
        gz)    file=Packages.gz ;;
        plain) file=Packages ;;
        *) return 1 ;;
    esac
    printf '%s/dists/stable/main/binary-%s/%s\n' "$TERMUX_REPO" "$ARCH" "$file"
}

termux_index_is_usable() { # file
    local count
    [[ -s $1 ]] || return 1
    grep -qx 'Package: ripgrep' "$1" || return 1
    grep -qx 'Package: pcre2' "$1" || return 1
    count=$(grep -c '^Package: ' "$1" || true)
    ((count >= TERMUX_MIN_PACKAGES))
}

# The glibc index has no ripgrep, and the freebuff archive does not ship one.
# The Termux main index is the source for the native ripgrep package and its
# pcre2 dependency; both are installed with dpkg from the pushed cache, so the
# device still performs no network access.  Kept separate from the glibc index
# because the two repositories publish different package sets.
fetch_termux_index() {
    local txt=$SCRATCH_DIR/Packages.termux
    local dl=$SCRATCH_DIR/Packages.termux.part
    local plain=$SCRATCH_DIR/Packages.termux.plain
    local candidate='' url='' status='' tried='' fmt
    local -a formats=()

    if ((!FORCE)) && termux_index_is_usable "$txt"; then
        TERMUX_IDX_PATH=$txt
        return 0
    fi

    case $TERMUX_INDEX_FORMAT in
        auto)        formats=(gz plain) ;;
        gz|gzip)     formats=(gz) ;;
        plain|none)  formats=(plain) ;;
        *) die "unsupported FREEBUFF_TERMUX_INDEX_FORMAT '$TERMUX_INDEX_FORMAT' (use auto, gz or plain)" ;;
    esac

    rm -f "$dl" "$plain"
    act "downloading the Termux package index ($ARCH, for ripgrep)"
    for fmt in "${formats[@]}"; do
        url=$(termux_index_url "$fmt")
        if ! download_file "$url" "$dl" status; then
            tried+="${tried:+; }$url returned HTTP ${status:-unknown}"
            continue
        fi
        if [[ $fmt == gz ]]; then
            if ! command -v gzip >/dev/null 2>&1; then
                tried+="${tried:+; }$url returned HTTP $status but gzip is not installed"
                continue
            fi
            if ! gzip -dc "$dl" >"$plain"; then
                tried+="${tried:+; }$url returned HTTP $status but gzip decompression failed"
                continue
            fi
            candidate=$plain
        else
            candidate=$dl
        fi
        if termux_index_is_usable "$candidate"; then
            mv -f "$candidate" "$txt"
            rm -f "$dl" "$plain"
            TERMUX_IDX_PATH=$txt
            return 0
        fi
        tried+="${tried:+; }$url returned HTTP $status but the index is incomplete"
    done
    rm -f "$dl" "$plain"
    die "cannot fetch a usable Termux package index for $ARCH: ${tried:-no URL tried}"
}

download_tool_packages() { # list debdir
    local list=$1 debdir=$2 pkg ver fn sha deb
    mkdir -p "$debdir"
    while IFS=$'\t' read -r pkg ver fn sha; do
        deb=$debdir/${fn##*/}
        if [[ ! -s $deb ]]; then
            act "downloading $pkg $ver"
            download_file "$TERMUX_REPO/$fn" "$deb" || die "download failed: $TERMUX_REPO/$fn"
            CHANGED=$((CHANGED + 1))
        fi
    done <"$list"
}

# The key names every input that can change the payload: both published indexes,
# the freebuff version, the freebuff-native release, and the runner.  The -v1
# suffix is the recipe version, so a layout change forces a clean miss.
compute_key() {
    printf 'native-payload-%s-%s-%s-freebuff-%s-native-%s-%s-%s-v1\n' \
        "$ARCH" "$INDEX_SHA256" "$TOOLS_INDEX_SHA256" "$RELEASE_VERSION" \
        "$NATIVE_RELEASE_VERSION" "$(runner_os)" "$(runner_arch)"
}

fetch_native_release() {
    local api=${FREEBUFF_NATIVE_RELEASE_API:-https://api.github.com/repos/MBanucu/freebuff-native-termux/releases/latest}
    local json=$SCRATCH_DIR/native-release.json
    local -a headers=(-H 'Accept: application/vnd.github+json')
    if [[ -n ${GITHUB_TOKEN:-} ]]; then
        headers+=(-H "Authorization: Bearer $GITHUB_TOKEN")
    fi
    act "resolving the latest freebuff-native release"
    rm -f "$json.part"
    if ! curl -fsSL --retry 3 --connect-timeout 20 "${headers[@]}" \
            "$api" -o "$json.part"; then
        rm -f "$json.part"
        die "cannot read the freebuff-native release API: $api"
    fi
    mv -f "$json.part" "$json"

    NATIVE_RELEASE_VERSION=$(python3 - "$json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    release = json.load(handle)
version = release.get("tag_name") if isinstance(release, dict) else None
if not isinstance(version, str) or not version:
    raise SystemExit("the release JSON has no tag_name")
print(version)
PY
    ) || die "the freebuff-native release JSON has no tag_name"
    [[ $NATIVE_RELEASE_VERSION =~ ^[A-Za-z0-9._-]+$ ]] ||
        die "the freebuff-native release tag '$NATIVE_RELEASE_VERSION' cannot be used in a cache key"

    local line
    line=$(python3 "$ROOT/ci/emulator_probe.py" release --json "$json" --arch "$ARCH") ||
        die "the latest release has no usable $ARCH .deb"
    IFS=$'\t' read -r NATIVE_DEB_NAME NATIVE_DEB_URL NATIVE_DEB_SHA256 <<<"$line"
}

write_expected() {
    local file=$SCRATCH_DIR/expected.env
    {
        printf 'INDEX_SHA256=%q\n' "$INDEX_SHA256"
        printf 'TOOLS_INDEX_SHA256=%q\n' "$TOOLS_INDEX_SHA256"
        printf 'RELEASE_VERSION=%q\n' "$RELEASE_VERSION"
        printf 'RELEASE_TARGET=%q\n' "$RELEASE_TARGET"
        printf 'RELEASE_SUM=%q\n' "$RELEASE_SUM"
        printf 'RELEASE_URL=%q\n' "$RELEASE_URL"
        printf 'NATIVE_RELEASE_VERSION=%q\n' "$NATIVE_RELEASE_VERSION"
        printf 'NATIVE_DEB_NAME=%q\n' "$NATIVE_DEB_NAME"
        printf 'NATIVE_DEB_URL=%q\n' "$NATIVE_DEB_URL"
        printf 'NATIVE_DEB_SHA256=%q\n' "$NATIVE_DEB_SHA256"
        printf 'KEY=%q\n' "$(compute_key)"
    } >"$file.part"
    mv -f "$file.part" "$file"
}

# Resolve the small inputs: the npm metadata, both published indexes, and the
# latest freebuff-native release.  The indexes and metadata stay in the scratch
# directory so materialize can reuse them after the cache restore.
resolve_expected() {
    mkdir -p "$SCRATCH_DIR"
    rm -f "$SCRATCH_DIR/expected.env"

    export CACHE=$SCRATCH_DIR PKGARCH=$ARCH
    CHANGED=0 FORCE=1
    resolve_release "$ARCH"
    fetch_glibc_index
    INDEX_SHA256=$(sha256_of_file "$IDX_PATH") ||
        die "cannot hash the glibc index at $IDX_PATH"
    fetch_termux_index
    TOOLS_INDEX_SHA256=$(sha256_of_file "$TERMUX_IDX_PATH") ||
        die "cannot hash the Termux index at $TERMUX_IDX_PATH"

    fetch_native_release
    write_expected
}

load_expected() {
    local saved_index saved_tools
    [[ -s $SCRATCH_DIR/expected.env ]] || return 1
    INDEX_SHA256='' TOOLS_INDEX_SHA256='' RELEASE_VERSION=''
    RELEASE_TARGET='' RELEASE_SUM='' RELEASE_URL=''
    NATIVE_RELEASE_VERSION='' NATIVE_DEB_NAME='' NATIVE_DEB_URL=''
    NATIVE_DEB_SHA256=''
    # shellcheck source=/dev/null
    source "$SCRATCH_DIR/expected.env"
    [[ -n $INDEX_SHA256 && -n $TOOLS_INDEX_SHA256 && -n $RELEASE_VERSION \
            && -n $RELEASE_TARGET && -n $RELEASE_SUM && -n $RELEASE_URL \
            && -n $NATIVE_RELEASE_VERSION && -n $NATIVE_DEB_NAME \
            && -n $NATIVE_DEB_URL && -n $NATIVE_DEB_SHA256 ]] || return 1
    [[ -s $SCRATCH_DIR/Packages.$ARCH ]] || return 1
    saved_index=$(sha256_of_file "$SCRATCH_DIR/Packages.$ARCH" || true)
    [[ $saved_index == "$INDEX_SHA256" ]] || return 1
    [[ -s $SCRATCH_DIR/Packages.termux ]] || return 1
    saved_tools=$(sha256_of_file "$SCRATCH_DIR/Packages.termux" || true)
    [[ $saved_tools == "$TOOLS_INDEX_SHA256" ]] || return 1
    [[ -s $SCRATCH_DIR/freebuff-latest.json ]] || return 1
    IDX_PATH=$SCRATCH_DIR/Packages.$ARCH
    TERMUX_IDX_PATH=$SCRATCH_DIR/Packages.termux
    return 0
}

write_manifest() { # closure tools_closure
    local closure=$1 tools=$2 count tools_count
    count=$(grep -c '' "$closure")
    tools_count=$(grep -c '' "$tools")
    {
        printf 'key=%q\n' "$(compute_key)"
        printf 'index_sha256=%q\n' "$INDEX_SHA256"
        printf 'tools_index_sha256=%q\n' "$TOOLS_INDEX_SHA256"
        printf 'freebuff_version=%q\n' "$RELEASE_VERSION"
        printf 'native_release_version=%q\n' "$NATIVE_RELEASE_VERSION"
        printf 'archive_sha256=%q\n' "$RELEASE_SUM"
        printf 'native_deb_sha256=%q\n' "$NATIVE_DEB_SHA256"
        printf 'debs=%q\n' "$count"
        printf 'tools_debs=%q\n' "$tools_count"
    } >"$PAYLOAD_DIR/.complete.part"
    mv -f "$PAYLOAD_DIR/.complete.part" "$PAYLOAD_DIR/.complete"
}

# Mandatory integrity check: both index hashes, the archive checksum from the
# npm metadata, the release .deb digest, and the index SHA256 of every closure
# and tool .deb.
verify_payload() { # closure tools_closure
    local closure=$1 tools=$2 pkg ver fn sha deb got failed=0
    if [[ ! -s $PAYLOAD_DIR/Packages.$ARCH ]]; then
        warn "missing payload: $PAYLOAD_DIR/Packages.$ARCH"
        failed=1
    else
        got=$(sha256_of_file "$PAYLOAD_DIR/Packages.$ARCH" || true)
        if [[ $got != "$INDEX_SHA256" ]]; then
            warn "index checksum mismatch: $PAYLOAD_DIR/Packages.$ARCH (expected $INDEX_SHA256, got ${got:-missing})"
            failed=1
        fi
    fi
    if [[ ! -s $PAYLOAD_DIR/Packages.termux ]]; then
        warn "missing payload: $PAYLOAD_DIR/Packages.termux"
        failed=1
    else
        got=$(sha256_of_file "$PAYLOAD_DIR/Packages.termux" || true)
        if [[ $got != "$TOOLS_INDEX_SHA256" ]]; then
            warn "Termux index checksum mismatch: $PAYLOAD_DIR/Packages.termux (expected $TOOLS_INDEX_SHA256, got ${got:-missing})"
            failed=1
        fi
    fi
    if [[ ! -s $PAYLOAD_DIR/freebuff-latest.json ]]; then
        warn "missing payload: $PAYLOAD_DIR/freebuff-latest.json"
        failed=1
    else
        got=$(read_json_string version "$PAYLOAD_DIR/freebuff-latest.json" || true)
        if [[ $got != "$RELEASE_VERSION" ]]; then
            warn "release metadata version mismatch (expected $RELEASE_VERSION, got ${got:-none})"
            failed=1
        fi
        got=$(read_json_string "$RELEASE_TARGET" "$PAYLOAD_DIR/freebuff-latest.json" || true)
        if [[ $got != "$RELEASE_SUM" ]]; then
            warn "release metadata checksum mismatch for $RELEASE_TARGET (expected $RELEASE_SUM, got ${got:-none})"
            failed=1
        fi
    fi
    if [[ ! -s $PAYLOAD_DIR/freebuff-linux-x64.tar.gz ]]; then
        warn "missing payload: $PAYLOAD_DIR/freebuff-linux-x64.tar.gz"
        failed=1
    else
        got=$(sha256_of_file "$PAYLOAD_DIR/freebuff-linux-x64.tar.gz" || true)
        if [[ $got != "$RELEASE_SUM" ]]; then
            warn "freebuff archive checksum mismatch (expected $RELEASE_SUM, got ${got:-missing})"
            failed=1
        fi
    fi
    if [[ ! -s $PAYLOAD_DIR/freebuff-native.deb ]]; then
        warn "missing payload: $PAYLOAD_DIR/freebuff-native.deb ($NATIVE_DEB_NAME)"
        failed=1
    else
        got=$(sha256_of_file "$PAYLOAD_DIR/freebuff-native.deb" || true)
        if [[ $got != "$NATIVE_DEB_SHA256" ]]; then
            warn "freebuff-native .deb checksum mismatch: $NATIVE_DEB_NAME (expected $NATIVE_DEB_SHA256, got ${got:-missing})"
            failed=1
        fi
    fi
    while IFS=$'\t' read -r pkg ver fn sha; do
        deb=$PAYLOAD_DIR/debs/${fn##*/}
        if [[ ! -s $deb ]]; then
            warn "missing payload: $pkg $ver ($deb)"
            failed=1
            continue
        fi
        if [[ -z $sha ]]; then
            warn "the index has no SHA256 for $pkg ($fn); refusing an unverified package"
            failed=1
            continue
        fi
        got=$(sha256_of_file "$deb" || true)
        if [[ $got != "$sha" ]]; then
            warn "glibc package checksum mismatch: $pkg $ver ($deb; expected $sha, got ${got:-missing})"
            failed=1
        fi
    done <"$closure"
    while IFS=$'\t' read -r pkg ver fn sha; do
        deb=$PAYLOAD_DIR/tools/${fn##*/}
        if [[ ! -s $deb ]]; then
            warn "missing payload: $pkg $ver ($deb)"
            failed=1
            continue
        fi
        if [[ -z $sha ]]; then
            warn "the Termux index has no SHA256 for $pkg ($fn); refusing an unverified package"
            failed=1
            continue
        fi
        got=$(sha256_of_file "$deb" || true)
        if [[ $got != "$sha" ]]; then
            warn "ripgrep package checksum mismatch: $pkg $ver ($deb; expected $sha, got ${got:-missing})"
            failed=1
        fi
    done <"$tools"
    return "$failed"
}

cache_is_complete() { # closure tools_closure
    local closure=$1 tools=$2
    local key='' index_sha256='' tools_index_sha256='' freebuff_version=''
    local native_release_version='' archive_sha256='' native_deb_sha256=''
    local debs='' tools_debs=''
    [[ -s $PAYLOAD_DIR/.complete ]] || return 1
    # shellcheck source=/dev/null
    source "$PAYLOAD_DIR/.complete"
    [[ $key == "$(compute_key)" ]] || return 1
    [[ $index_sha256 == "$INDEX_SHA256" ]] || return 1
    [[ $tools_index_sha256 == "$TOOLS_INDEX_SHA256" ]] || return 1
    [[ $freebuff_version == "$RELEASE_VERSION" ]] || return 1
    [[ $native_release_version == "$NATIVE_RELEASE_VERSION" ]] || return 1
    [[ $archive_sha256 == "$RELEASE_SUM" ]] || return 1
    [[ $native_deb_sha256 == "$NATIVE_DEB_SHA256" ]] || return 1
    [[ $debs == "$(grep -c '' "$closure")" ]] || return 1
    [[ $tools_debs == "$(grep -c '' "$tools")" ]] || return 1
    verify_payload "$closure" "$tools"
}

fetch_payload() { # closure tools_closure
    local closure=$1 tools=$2
    act "materializing the x86_64 native payloads in $PAYLOAD_DIR"
    rm -rf "$PAYLOAD_DIR"
    mkdir -p "$PAYLOAD_DIR/debs" "$PAYLOAD_DIR/tools"

    cp "$SCRATCH_DIR/Packages.$ARCH" "$PAYLOAD_DIR/Packages.$ARCH"
    cp "$SCRATCH_DIR/Packages.termux" "$PAYLOAD_DIR/Packages.termux"
    cp "$SCRATCH_DIR/freebuff-latest.json" "$PAYLOAD_DIR/freebuff-latest.json"

    export CACHE=$PAYLOAD_DIR PKGARCH=$ARCH
    packages_to_tsv "$PAYLOAD_DIR/Packages.$ARCH" >"$SCRATCH_DIR/all-packages.tsv"
    resolve_package_closure "$SCRATCH_DIR/all-packages.tsv" glibc-runner >"$closure"
    packages_to_tsv "$PAYLOAD_DIR/Packages.termux" >"$SCRATCH_DIR/termux-packages.tsv"
    resolve_package_closure "$SCRATCH_DIR/termux-packages.tsv" "$TOOLS_ROOT" >"$tools"

    download_glibc_packages "$closure" "$PAYLOAD_DIR/debs"
    download_tool_packages "$tools" "$PAYLOAD_DIR/tools"
    download_release_archive "$RELEASE_URL" "$RELEASE_SUM" \
        "$PAYLOAD_DIR/freebuff-linux-x64.tar.gz"

    act "downloading $NATIVE_DEB_NAME"
    download_file "$NATIVE_DEB_URL" "$PAYLOAD_DIR/freebuff-native.deb" ||
        die "download failed: $NATIVE_DEB_URL"

    verify_payload "$closure" "$tools" ||
        die "the freshly downloaded native payloads are incomplete or corrupt"
    write_manifest "$closure" "$tools"
    ok "native payloads verified ($(grep -c '' "$closure") glibc packages, $(grep -c '' "$tools") tools packages)"
}

write_state() { # cache seconds
    local cache=$1 seconds=$2 dir
    [[ -n $STATE_FILE ]] || return 0
    dir=${STATE_FILE%/*}
    [ "$dir" = "$STATE_FILE" ] || mkdir -p "$dir"
    {
        printf 'cache=%s\n' "$cache"
        printf 'seconds=%s\n' "$seconds"
        printf 'key=%s\n' "$(compute_key)"
        printf 'index_sha256=%s\n' "$INDEX_SHA256"
        printf 'tools_index_sha256=%s\n' "$TOOLS_INDEX_SHA256"
        printf 'freebuff_version=%s\n' "$RELEASE_VERSION"
        printf 'native_release_version=%s\n' "$NATIVE_RELEASE_VERSION"
        printf 'native_deb=%s\n' "$NATIVE_DEB_NAME"
        printf 'debs=%s\n' "$(grep -c '' "$SCRATCH_DIR/closure.tsv")"
        printf 'tools_debs=%s\n' "$(grep -c '' "$SCRATCH_DIR/tools-closure.tsv")"
    } >"$STATE_FILE"
}

materialize() {
    local started=$SECONDS cache
    if ! load_expected; then
        resolve_expected
    fi

    local closure=$SCRATCH_DIR/closure.tsv
    local tools=$SCRATCH_DIR/tools-closure.tsv
    resolve_package_closure <(packages_to_tsv "$SCRATCH_DIR/Packages.$ARCH") \
        glibc-runner >"$closure" || die "cannot resolve the glibc closure"
    resolve_package_closure <(packages_to_tsv "$SCRATCH_DIR/Packages.termux") \
        "$TOOLS_ROOT" >"$tools" || die "cannot resolve the ripgrep closure"

    local key
    key=$(compute_key)
    if [[ -n $EXPECTED_KEY && $EXPECTED_KEY != "$key" ]]; then
        die "the resolved native payload key changed during the run (workflow $EXPECTED_KEY, now $key)"
    fi

    if cache_is_complete "$closure" "$tools"; then
        cache=hit
        ok "payload cache hit for $key"
    else
        cache=miss
        if [[ -e $PAYLOAD_DIR ]]; then
            warn "discarding a partial or corrupt payload cache at $PAYLOAD_DIR"
        fi
        fetch_payload "$closure" "$tools"
        cache_is_complete "$closure" "$tools" ||
            die "the materialized payload cache still does not verify"
    fi

    local seconds=$((SECONDS - started))
    write_state "$cache" "$seconds"
    log "cache=$cache seconds=$seconds key=$key"
}

main() {
    parse_args "$@"
    mkdir -p "$SCRATCH_DIR"
    case $COMMAND in
        key)
            resolve_expected
            compute_key
            ;;
        materialize) materialize ;;
    esac
}

main "$@"
