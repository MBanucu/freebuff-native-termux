#!/usr/bin/env bash
#
# Deviceless tests for the apt-repo version derivation and publish guard.
#
# release-version.sh: a tag names the version, and a dispatch must name a bare
# X.Y.Z. check-version.py: an unpublished version and an identical rebuild
# pass, a changed rebuild fails, and a missing required architecture fails.
# Everything runs against throwaway debs and Packages indexes: no network, no
# device, no signing key.
#
# Usage: bash test/apt-version-test.sh

set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
VERSION=$HERE/packaging/termux/repo/release-version.sh
GUARD=$HERE/packaging/termux/repo/check-version.py
WORK=$(mktemp -d 2>/dev/null || mktemp -d -t freebuff-apt-version)
trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

# shellcheck source=/dev/null
source "$HERE/test/assertions.sh"

if ! command -v python3 >/dev/null 2>&1; then
    printf 'SKIP: python3 is not installed\n'
    exit 0
fi

begin 'tag-derived version'
out=$(bash "$VERSION" tag v1.2.0 2>&1)
expect_status 0 $? 'v1.2.0 is accepted'
expect_eq '1.2.0' "$out" 'the leading v is stripped'

out=$(bash "$VERSION" tag v2.0.1-rc1 2>&1)
expect_status 0 $? 'a Debian-style suffix survives'
expect_eq '2.0.1-rc1' "$out" 'the tag is used as-is after v'

out=$(bash "$VERSION" tag 1.2.0 2>&1)
expect_status 1 $? 'a tag without the v prefix is rejected'
expect_contains "$out" 'does not start with v' 'the rejection is explained'

begin 'dispatch version'
out=$(bash "$VERSION" dispatch 1.2.0 2>&1)
expect_status 0 $? 'a bare X.Y.Z is accepted'
expect_eq '1.2.0' "$out" 'the dispatch value is used'

for invalid in main 1.2 1.2.0.0 v1.2.0 1.2.0-rc1; do
    out=$(bash "$VERSION" dispatch "$invalid" 2>&1)
    expect_status 1 $? "dispatch '$invalid' is rejected"
    expect_contains "$out" 'is not a bare X.Y.Z' "dispatch '$invalid' explains why"
done

begin 'missing arguments'
out=$(bash "$VERSION" 2>&1)
expect_status 1 $? 'no arguments is a usage error'
expect_contains "$out" 'usage:' 'usage is printed'

# --- the publish guard -------------------------------------------------------

INDEX=$WORK/index
DIST=$WORK/dist
MAIN=$INDEX/dists/stable/main
mkdir -p "$DIST" "$MAIN/binary-aarch64" "$MAIN/binary-x86_64"

AARCH64_DEB=$DIST/freebuff-native_1.2.0_aarch64.deb
X86_DEB=$DIST/freebuff-native_1.2.0_x86_64.deb
REPO_DEB=$DIST/freebuff-repo_1.2.0_all.deb
printf 'aarch64 payload\n' >"$AARCH64_DEB"
printf 'x86_64 payload\n' >"$X86_DEB"
printf 'repo payload\n' >"$REPO_DEB"

sum_file() { sha256sum "$1" | cut -d' ' -f1; }

# write_index <arch> <version>
# The index describes the 1.2.0 files above, including the Architecture: all
# freebuff-repo package that Debian repeats in every architecture.
write_index() {
    local arch=$1 version=$2 dir=$MAIN/binary-$1
    {
        printf 'Package: freebuff-native\n'
        printf 'Version: %s\n' "$version"
        printf 'Architecture: %s\n' "$arch"
        printf 'Filename: pool/main/f/freebuff-native/freebuff-native_%s_%s.deb\n' "$version" "$arch"
        printf 'Size: %s\n' "$(wc -c <"$DIST/freebuff-native_${version}_${arch}.deb")"
        printf 'SHA256: %s\n\n' "$(sum_file "$DIST/freebuff-native_${version}_${arch}.deb")"
        printf 'Package: freebuff-repo\n'
        printf 'Version: %s\n' "$version"
        printf 'Architecture: all\n'
        printf 'Filename: pool/main/f/freebuff-repo/freebuff-repo_%s_all.deb\n' "$version"
        printf 'Size: %s\n' "$(wc -c <"$DIST/freebuff-repo_${version}_all.deb")"
        printf 'SHA256: %s\n\n' "$(sum_file "$DIST/freebuff-repo_${version}_all.deb")"
    } >"$dir/Packages"
}

write_index aarch64 1.2.0
write_index x86_64 1.2.0

run_guard() { # version
    python3 "$GUARD" \
        --version "$1" \
        --deb-dir "$DIST" \
        --index-dir "$INDEX" \
        --require-arch aarch64 \
        --require-arch x86_64 2>&1
}

begin 'identical rebuild'
out=$(run_guard 1.2.0)
expect_status 0 $? 'a published version rebuilt byte-for-byte passes'
expect_contains "$out" 'already published, unchanged' 'the pass says it is unchanged'
expect_missing "$out" 'different contents' 'no conflict is reported'

begin 'index URL'
# file:// exercises the download path without a network; the repository root
# is accepted and normalized to dists/stable/main.
out=$(python3 "$GUARD" \
    --version 1.2.0 \
    --deb-dir "$DIST" \
    --index-url "file://$INDEX" \
    --require-arch aarch64 \
    --require-arch x86_64 2>&1)
expect_status 0 $? 'a repository root URL is accepted'
expect_contains "$out" 'already published, unchanged' 'the downloaded index is compared'

begin 'changed rebuild'
printf 'aarch64 payload changed\n' >"$AARCH64_DEB"
out=$(run_guard 1.2.0)
expect_status 1 $? 'changing one architecture fails'
expect_contains "$out" 'freebuff-native 1.2.0 aarch64: already published with different contents' \
    'the conflict names the package, version and architecture'
expect_contains "$out" 'Bump the version/tag' 'the failure says how to recover'
printf 'aarch64 payload\n' >"$AARCH64_DEB"

printf 'repo payload changed\n' >"$REPO_DEB"
out=$(run_guard 1.2.0)
expect_status 1 $? 'changing the Architecture: all package fails'
expect_contains "$out" 'freebuff-repo 1.2.0 all: already published with different contents' \
    'the repo package is guarded too'
printf 'repo payload\n' >"$REPO_DEB"

begin 'new version'
printf 'aarch64 payload\n' >"$DIST/freebuff-native_1.3.0_aarch64.deb"
printf 'x86_64 payload\n' >"$DIST/freebuff-native_1.3.0_x86_64.deb"
printf 'repo payload\n' >"$DIST/freebuff-repo_1.3.0_all.deb"
out=$(run_guard 1.3.0)
expect_status 0 $? 'a version missing from the index passes'
expect_contains "$out" 'not published yet' 'the pass says it is a first publish'
expect_missing "$out" 'different contents' 'the older version does not conflict'

begin 'missing required architecture'
mv "$X86_DEB" "$WORK/x86.deb"
out=$(run_guard 1.2.0)
expect_status 1 $? 'a missing x86_64 deb fails'
expect_contains "$out" 'freebuff-native 1.2.0 for x86_64 was not built' \
    'the failure names the missing architecture'
mv "$WORK/x86.deb" "$X86_DEB"

begin 'no index available'
out=$(cd "$WORK" && python3 "$GUARD" --version 1.2.0 --deb-dir "$DIST" 2>&1)
expect_status 0 $? 'no index is not an error'
expect_contains "$out" 'only the freshly built debs can be checked' \
    'the offline limitation is stated'

# ------------------------------------------------------------------- result --

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
