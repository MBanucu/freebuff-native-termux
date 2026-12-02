# shellcheck shell=bash

# The glibc dependency resolver and the package index fetch/verify path.

begin 'dependency resolver'
# glibc's Pre-Depends has no version constraint before the "|", so taking the
# wrong branch (or not splitting alternatives) drops libz from the closure.
cat >"$WORK/Packages" <<'PKG'
Package: glibc-runner
Version: 2.0-3
Depends: glibc (>= 2.44), bash
Filename: pool/main/g/glibc-runner/glibc-runner_2.0-3_aarch64.deb
SHA256: runner-sha

Package: glibc
Version: 2.44
Pre-Depends: libz | liby
Filename: pool/main/g/glibc/glibc_2.44_aarch64.deb
SHA256: glibc-sha

Package: bash
Version: 5.2.37-1
Depends: libcap-ng (>= 0.8)
Filename: pool/main/b/bash/bash_5.2.37-1_aarch64.deb
SHA256: bash-sha

Package: libcap-ng
Version: 0.8.5
Filename: pool/main/l/libcap-ng/libcap-ng_0.8.5_aarch64.deb
SHA256: libcap-ng-sha

Package: libz
Version: 1.3
Filename: pool/main/l/libz/libz_1.3_aarch64.deb
SHA256: libz-sha
PKG
helper 'PKGARCH=aarch64; packages_to_tsv "$2" > "$3"; resolve_package_closure "$3" glibc-runner > "$4"' \
    "$WORK/Packages" "$WORK/tsv" "$WORK/closure"
expect_status 0 $? 'resolver runs'
expect_eq 5 "$(grep -c '' "$WORK/tsv")" 'parsed every stanza'
expect_eq 5 "$(grep -c '' "$WORK/closure")" 'closure has 5 packages'
expect_eq 0 "$(cut -f1 "$WORK/closure" | sort | uniq -d | grep -c '')" 'no duplicates in the closure'
cut -f1 "$WORK/closure" | grep -qx 'libz'
expect_status 0 $? 'takes the first alternative of "libz | liby"'
cut -f1 "$WORK/closure" | grep -qx 'glibc-runner'
expect_status 0 $? 'includes the requested root package'
cut -f1 "$WORK/closure" | grep -qx 'liby'
expect_status 1 $? 'does not resolve the unused alternative'
expect_eq 'runner-sha' "$(grep '^glibc-runner' "$WORK/tsv" | cut -f4)" \
    'the TSV carries the index SHA256'

# A one-package fixture whose Filename is served by the fake curl.  Tests that
# need a different hash pass one in; the fixture itself is gzip-compressed.
write_glibc_index() { # path sha
    cat >"$1" <<PKG
Package: glibc-runner
Version: 2.0-3
Filename: pool/stable/g/glibc-runner/glibc-runner_2.0-3_aarch64.deb
SHA256: $2
PKG
}

# Run fetch_glibc_index against the fake server in $1, with cache $2, minimum
# stanza count $3 and format $4.
run_fetch_index() { # http cache min format
    helper 'export PATH="$2:$PATH" FAKE_HTTP="$3"; GLIBC_REPO="$3"; CACHE="$4"; PKGARCH=aarch64; GLIBC_MIN_PACKAGES="$5"; GLIBC_INDEX_FORMAT="$6"; fetch_glibc_index; printf "index=%s\n" "$IDX_PATH"' \
        "$PREFIX_DIR/bin" "$1" "$2" "$3" "$4" 2>&1
}

# Run the whole dpkg path against the fake server in $1 with cache $2.
run_dpkg_install() { # http cache min
    helper 'export PATH="$2:$PATH" FAKE_HTTP="$3"; GLIBC_REPO="$3"; CACHE="$4"; PKGARCH=aarch64; GLIBC_MIN_PACKAGES="$5"; GLIBC_INDEX_FORMAT=auto; install_glibc_with_dpkg' \
        "$PREFIX_DIR/bin" "$1" "$2" "$3" 2>&1
}

begin 'the Packages.gz index is fetched and decompressed'
new_fake_termux glibc-index
IDX_HTTP=$WORK/glibc-index-http
rm -rf "$IDX_HTTP" "$WORK/cache-index"
mkdir -p "$IDX_HTTP"
write_glibc_index "$WORK/Packages.index" runner-sha
gzip -c "$WORK/Packages.index" >"$IDX_HTTP/Packages.gz"
export FAKE_HTTP=$IDX_HTTP
install_fake_curl

out=$(run_fetch_index "$IDX_HTTP" "$WORK/cache-index" 1 auto)
expect_status 0 $? 'a gz index downloads'
expect_contains "$out" "index=$WORK/cache-index/Packages.aarch64" \
    'IDX_PATH points at the cached plain index'
grep -qx 'Package: glibc-runner' "$WORK/cache-index/Packages.aarch64"
expect_status 0 $? 'the decompressed index contains glibc-runner'
expect_contains "$(cat "$IDX_HTTP/requests.log")" 'Packages.gz' 'the gz variant is requested'
expect_missing "$(cat "$IDX_HTTP/requests.log")" 'Packages.xz' '.xz is never requested'

begin 'plain Packages is the fallback'
rm -f "$IDX_HTTP/Packages.gz"
cp "$WORK/Packages.index" "$IDX_HTTP/Packages"
rm -rf "$WORK/cache-index"
rm -f "$IDX_HTTP/requests.log"
out=$(run_fetch_index "$IDX_HTTP" "$WORK/cache-index" 1 auto)
expect_status 0 $? 'the plain index downloads when gz is missing'
requests=$(cat "$IDX_HTTP/requests.log")
expect_contains "$requests" 'Packages.gz' 'gz is tried first'
expect_contains "$requests" 'Packages' 'plain Packages is the fallback'
expect_missing "$requests" 'Packages.xz' 'the fallback never requests .xz'
grep -qx 'Package: glibc-runner' "$WORK/cache-index/Packages.aarch64"
expect_status 0 $? 'the fallback index is cached'

begin 'an explicit plain format skips the gz request'
gzip -c "$WORK/Packages.index" >"$IDX_HTTP/Packages.gz"
rm -rf "$WORK/cache-index"
rm -f "$IDX_HTTP/requests.log"
out=$(run_fetch_index "$IDX_HTTP" "$WORK/cache-index" 1 plain)
expect_status 0 $? 'the plain override downloads'
expect_contains "$out" "index=$WORK/cache-index/Packages.aarch64" 'the override caches the index'
expect_missing "$(cat "$IDX_HTTP/requests.log")" 'Packages.gz' 'the gz variant is not requested'

begin 'an index without glibc-runner is rejected'
cat >"$WORK/Packages.norunner" <<'PKG'
Package: glibc
Version: 2.44
Filename: pool/stable/g/glibc/glibc_2.44_aarch64.deb
SHA256: glibc-sha
PKG
gzip -c "$WORK/Packages.norunner" >"$IDX_HTTP/Packages.gz"
rm -f "$IDX_HTTP/Packages"
rm -rf "$WORK/cache-index"
out=$(run_fetch_index "$IDX_HTTP" "$WORK/cache-index" 1 auto)
expect_status 1 $? 'the missing root package is fatal'
expect_contains "$out" 'cannot download the glibc index' 'the failure names the index'
expect_contains "$out" 'Packages.gz' 'the failure names the gz URL'
expect_contains "$out" 'HTTP 200' 'the failure names the HTTP status'
expect_contains "$out" 'glibc-runner' 'the failure explains what is missing'
if [[ ! -e $WORK/cache-index/Packages.aarch64 ]]; then
    ok 'the failed index is not cached'
else
    notok 'the failed index is not cached'
fi

begin 'a bad SHA256 is rejected before dpkg'
new_fake_termux glibc-hash
HASH_HTTP=$WORK/glibc-hash-http
rm -rf "$HASH_HTTP" "$WORK/cache-hash"
mkdir -p "$HASH_HTTP"
DEB=glibc-runner_2.0-3_aarch64.deb
printf 'not the published package\n' >"$HASH_HTTP/$DEB"
actual=$(helper 'sha256_of_file "$2"' "$HASH_HTTP/$DEB")
wrong=0000000000000000000000000000000000000000000000000000000000000000
write_glibc_index "$WORK/Packages.bad" "$wrong"
gzip -c "$WORK/Packages.bad" >"$HASH_HTTP/Packages.gz"
export FAKE_HTTP=$HASH_HTTP
install_fake_curl
cat >"$PREFIX_DIR/bin/dpkg" <<DPKG
#!/bin/sh
printf '%s\n' "\$*" >>"$PREFIX_DIR/dpkg-invocations.log"
exit 0
DPKG
chmod +x "$PREFIX_DIR/bin/dpkg"
out=$(run_dpkg_install "$HASH_HTTP" "$WORK/cache-hash" 1)
expect_status 1 $? 'the checksum mismatch is fatal'
expect_contains "$out" 'checksum mismatch' 'the mismatch is named'
expect_contains "$out" 'glibc-runner' 'the package is named'
expect_contains "$out" "$DEB" 'the filename is named'
expect_contains "$out" "$wrong" 'the expected hash is named'
expect_contains "$out" "$actual" 'the actual hash is named'
expect_contains "$out" "$HASH_HTTP/pool/stable/g/glibc-runner/$DEB" 'the URL is named'
expect_missing "$(cat "$PREFIX_DIR/dpkg-invocations.log" 2>/dev/null)" '-i' \
    'dpkg -i is not reached with a bad hash'

begin 'a valid cached index and deb are not re-downloaded'
new_fake_termux glibc-cache
CACHE_HTTP=$WORK/glibc-cache-http
rm -rf "$CACHE_HTTP" "$WORK/cache-good"
mkdir -p "$CACHE_HTTP"
printf 'published package payload\n' >"$CACHE_HTTP/$DEB"
sum=$(helper 'sha256_of_file "$2"' "$CACHE_HTTP/$DEB")
write_glibc_index "$WORK/Packages.good" "$sum"
gzip -c "$WORK/Packages.good" >"$CACHE_HTTP/Packages.gz"
export FAKE_HTTP=$CACHE_HTTP
install_fake_curl
cat >"$PREFIX_DIR/bin/dpkg" <<DPKG
#!/bin/sh
printf '%s\n' "\$*" >>"$PREFIX_DIR/dpkg-invocations.log"
exit 0
DPKG
chmod +x "$PREFIX_DIR/bin/dpkg"

out=$(run_dpkg_install "$CACHE_HTTP" "$WORK/cache-good" 1)
expect_status 0 $? 'a verified deb installs'
expect_contains "$out" 'installing 1 package(s) with dpkg' 'dpkg gets the verified package'
requests=$(cat "$CACHE_HTTP/requests.log")
expect_contains "$requests" 'Packages.gz' 'the first run downloads the index'
expect_contains "$requests" "$DEB" 'the first run downloads the deb'
grep -q -- '-i' "$PREFIX_DIR/dpkg-invocations.log"
expect_status 0 $? 'dpkg -i ran'

: >"$CACHE_HTTP/requests.log"
out=$(run_dpkg_install "$CACHE_HTTP" "$WORK/cache-good" 1)
expect_status 0 $? 'the second run exits 0'
[[ ! -s $CACHE_HTTP/requests.log ]]
expect_status 0 $? 'a valid cached index and deb are not re-downloaded'
