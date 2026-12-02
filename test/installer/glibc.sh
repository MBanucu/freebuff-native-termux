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

begin 'the closure refuses a missing root package'
cat >"$WORK/Packages.norunner.tsv" <<'TSV'
glibc	2.44	pool/stable/g/glibc/glibc_2.44_aarch64.deb	glibc-sha	linux-api-headers-glibc
TSV
out=$(helper 'PKGARCH=aarch64; resolve_package_closure "$2" glibc-runner' \
    "$WORK/Packages.norunner.tsv" 2>&1)
expect_status 1 $? 'a missing glibc-runner is fatal'
expect_contains "$out" 'glibc-runner' 'the failure names the requested package'
expect_contains "$out" 'aarch64 index' 'the failure names the index architecture'
expect_contains "$out" 'refusing an incomplete closure' 'the failure explains the refusal'

begin 'the parser refuses a stanza missing Version, Filename or SHA256'
for field in Version Filename SHA256; do
    cat >"$WORK/Packages.malformed" <<'PKG'
Package: glibc-runner
Version: 2.0-3
Filename: pool/stable/g/glibc-runner/glibc-runner_2.0-3_aarch64.deb
SHA256: runner-sha
PKG
    grep -v "^$field: " "$WORK/Packages.malformed" >"$WORK/Packages.malformed.$field"
    out=$(helper 'PKGARCH=aarch64; packages_to_tsv "$2"' \
        "$WORK/Packages.malformed.$field" 2>&1)
    expect_status 1 $? "a missing $field is fatal"
    expect_contains "$out" "package 'glibc-runner' has no $field" \
        "the failure names the missing $field"
done

begin 'the apt budget is bounded and positive'
out=$(helper 'PKGARCH=x86_64; FREEBUFF_GLIBC_APT_TIMEOUT=0; glibc_apt_timeout' 2>&1)
expect_status 1 $? 'zero is rejected (GNU timeout treats it as unbounded)'
expect_contains "$out" 'positive seconds' 'the rejection explains the budget'
expect_eq 45 "$(helper 'PKGARCH=x86_64; FREEBUFF_GLIBC_APT_TIMEOUT=; glibc_apt_timeout')" \
    'x86_64 gets the short default'
expect_eq 180 "$(helper 'PKGARCH=aarch64; FREEBUFF_GLIBC_APT_TIMEOUT=; glibc_apt_timeout')" \
    'aarch64 keeps the longer default'

# A one-package fixture whose Filename is served by the fake curl.  Tests that
# need a different hash pass one in; the fixture itself is gzip-compressed.
write_glibc_index() { # path sha [arch]
    local arch=${3:-aarch64}
    cat >"$1" <<PKG
Package: glibc-runner
Version: 2.0-3
Filename: pool/stable/g/glibc-runner/glibc-runner_2.0-3_${arch}.deb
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

# A one-package HTTP fixture for the full installer: gzipped index plus the deb
# its SHA256 names.
make_glibc_http() { # http arch
    local http=$1 arch=$2 deb sum
    rm -rf "$http"
    mkdir -p "$http"
    deb=glibc-runner_2.0-3_${arch}.deb
    printf 'published package payload\n' >"$http/$deb"
    sum=$(helper 'sha256_of_file "$2"' "$http/$deb")
    write_glibc_index "$WORK/Packages.$arch" "$sum" "$arch"
    gzip -c "$WORK/Packages.$arch" >"$http/Packages.gz"
}

# A pkg that acts like a successful apt: it writes the source for glibc-repo and
# restores the saved glibc tree for glibc-runner.
install_fake_pkg_success() { # prefix tree
    local prefix=$1 tree=$2
    cat >"$prefix/bin/pkg" <<PKG
#!/bin/sh
printf '%s\n' "\$*" >>"$prefix/pkg-invocations.log"
case "\$*" in
    *"install -y glibc-repo"*)
        mkdir -p "$prefix/etc/apt/sources.list.d"
        printf 'deb https://fake.test/glibc/ glibc stable\n' >"$prefix/etc/apt/sources.list.d/glibc.list"
        ;;
    *"install -y glibc-runner"*)
        rm -rf "$prefix/glibc"
        mv "$tree" "$prefix/glibc"
        ;;
esac
exit 0
PKG
    chmod +x "$prefix/bin/pkg"
}

# A dpkg that records its arguments and restores the saved tree on -i, so the
# installer's glibc_is_installed check sees a completed install.
install_fake_dpkg_glibc() { # prefix tree
    local prefix=$1 tree=$2
    cat >"$prefix/bin/dpkg" <<DPKG
#!/bin/sh
printf '%s\n' "\$*" >>"$prefix/dpkg-invocations.log"
if [ "\${1:-}" = -i ]; then
    rm -rf "$prefix/glibc"
    mv "$tree" "$prefix/glibc"
fi
exit 0
DPKG
    chmod +x "$prefix/bin/dpkg"
}

begin 'auto bounds a hung pkg and falls back to dpkg'
new_fake_termux glibc-auto-timeout
GLIBC_ARCH=$(host_pkgarch)
GLIBC_TREE=$WORK/glibc-tree
GLIBC_CACHE=$FAKE/tmp/freebuff-native
rm -rf "$GLIBC_TREE"
mv "$PREFIX_DIR/glibc" "$GLIBC_TREE"
GLIBC_HTTP=$WORK/glibc-auto-timeout-http
make_glibc_http "$GLIBC_HTTP" "$GLIBC_ARCH"
export FAKE_HTTP=$GLIBC_HTTP
install_fake_curl
cat >"$PREFIX_DIR/bin/pkg" <<PKG
#!/bin/sh
printf '%s\n' "\$*" >>"$PREFIX_DIR/pkg-invocations.log"
sleep 5
PKG
chmod +x "$PREFIX_DIR/bin/pkg"
install_fake_dpkg_glibc "$PREFIX_DIR" "$GLIBC_TREE"

out=$(FREEBUFF_GLIBC_METHOD=auto FREEBUFF_GLIBC_APT_TIMEOUT=1 \
    FREEBUFF_GLIBC_MIN_PACKAGES=1 FREEBUFF_GLIBC_REPO=https://fake.test/glibc \
    run_installer 2>&1)
expect_status 0 $? 'auto completes through dpkg after the timeout'
expect_contains "$out" "timed out after 1s: 'pkg install -y glibc-repo'" \
    'the timeout names the exact command and budget'
expect_contains "$out" 'resolving the closure with dpkg instead' 'the fallback is announced'
expect_contains "$out" 'installing 1 package(s) with dpkg' 'the dpkg closure runs'
expect_contains "$(cat "$GLIBC_CACHE/glibc-repo.log")" 'timed out after 1s' \
    'the stage log records the timeout'
grep -qx 'install -y glibc-repo' "$PREFIX_DIR/pkg-invocations.log"
expect_status 0 $? 'the hung pkg was invoked once'
grep -q -- '-i' "$PREFIX_DIR/dpkg-invocations.log"
expect_status 0 $? 'dpkg installed the closure'
[[ -f $PREFIX_DIR/glibc/lib/libc.so.6 && ! -e $GLIBC_CACHE/glibc-last-failure ]]
expect_status 0 $? 'the runtime is complete and the stale failure cleared'

begin 'auto does not run dpkg when pkg succeeds'
new_fake_termux glibc-auto-apt
GLIBC_ARCH=$(host_pkgarch)
GLIBC_TREE=$WORK/glibc-tree
rm -rf "$GLIBC_TREE"
mv "$PREFIX_DIR/glibc" "$GLIBC_TREE"
GLIBC_HTTP=$WORK/glibc-auto-apt-http
make_glibc_http "$GLIBC_HTTP" "$GLIBC_ARCH"
export FAKE_HTTP=$GLIBC_HTTP
install_fake_curl
install_fake_pkg_success "$PREFIX_DIR" "$GLIBC_TREE"
install_fake_dpkg_glibc "$PREFIX_DIR" "$GLIBC_TREE"

out=$(FREEBUFF_GLIBC_METHOD=auto FREEBUFF_GLIBC_APT_TIMEOUT=5 \
    FREEBUFF_GLIBC_MIN_PACKAGES=1 FREEBUFF_GLIBC_REPO=https://fake.test/glibc \
    run_installer 2>&1)
expect_status 0 $? 'auto exits 0 when pkg succeeds'
expect_contains "$out" "glibc apt stage 'apt-install' finished" 'the apt install stage runs'
expect_missing "$out" 'installing 1 package(s) with dpkg' 'dpkg is not used after a successful apt'
[[ ! -e $PREFIX_DIR/dpkg-invocations.log ]]
expect_status 0 $? 'dpkg was never invoked'

begin 'the dpkg method never calls pkg'
new_fake_termux glibc-dpkg-only
GLIBC_ARCH=$(host_pkgarch)
GLIBC_TREE=$WORK/glibc-tree
rm -rf "$GLIBC_TREE"
mv "$PREFIX_DIR/glibc" "$GLIBC_TREE"
GLIBC_HTTP=$WORK/glibc-dpkg-only-http
make_glibc_http "$GLIBC_HTTP" "$GLIBC_ARCH"
export FAKE_HTTP=$GLIBC_HTTP
install_fake_curl
install_fake_pkg_success "$PREFIX_DIR" "$GLIBC_TREE"
install_fake_dpkg_glibc "$PREFIX_DIR" "$GLIBC_TREE"

out=$(FREEBUFF_GLIBC_METHOD=dpkg FREEBUFF_GLIBC_MIN_PACKAGES=1 \
    FREEBUFF_GLIBC_REPO=https://fake.test/glibc run_installer 2>&1)
expect_status 0 $? 'the forced dpkg method installs'
expect_contains "$out" '(method dpkg)' 'the selected method is named'
expect_contains "$out" 'installing 1 package(s) with dpkg' 'the closure is installed with dpkg'
[[ ! -e $PREFIX_DIR/pkg-invocations.log ]]
expect_status 0 $? 'pkg was never invoked'
grep -q -- '-i' "$PREFIX_DIR/dpkg-invocations.log"
expect_status 0 $? 'dpkg installed the closure'

begin 'a pkg failure is logged and falls back to dpkg'
new_fake_termux glibc-auto-fail
GLIBC_ARCH=$(host_pkgarch)
GLIBC_TREE=$WORK/glibc-tree
rm -rf "$GLIBC_TREE"
mv "$PREFIX_DIR/glibc" "$GLIBC_TREE"
GLIBC_HTTP=$WORK/glibc-auto-fail-http
make_glibc_http "$GLIBC_HTTP" "$GLIBC_ARCH"
export FAKE_HTTP=$GLIBC_HTTP
install_fake_curl
cat >"$PREFIX_DIR/bin/pkg" <<PKG
#!/bin/sh
printf '%s\n' "\$*" >>"$PREFIX_DIR/pkg-invocations.log"
echo 'pkg: simulated failure' >&2
exit 7
PKG
chmod +x "$PREFIX_DIR/bin/pkg"
install_fake_dpkg_glibc "$PREFIX_DIR" "$GLIBC_TREE"

out=$(FREEBUFF_GLIBC_METHOD=auto FREEBUFF_GLIBC_APT_TIMEOUT=5 \
    FREEBUFF_GLIBC_MIN_PACKAGES=1 FREEBUFF_GLIBC_REPO=https://fake.test/glibc \
    run_installer 2>&1)
expect_status 0 $? 'auto completes through dpkg after a pkg failure'
expect_contains "$out" "failed (exit 7): 'pkg install -y glibc-repo'" \
    'the failure names the exact command'
expect_contains "$out" 'resolving the closure with dpkg instead' 'the fallback runs'
expect_contains "$(cat "$FAKE/tmp/freebuff-native/glibc-repo.log")" \
    'pkg: simulated failure' 'the stage log captures the pkg output'
grep -q 'install -y glibc-repo' "$PREFIX_DIR/pkg-invocations.log"
expect_status 0 $? 'the failing pkg was invoked'
grep -q -- '-i' "$PREFIX_DIR/dpkg-invocations.log"
expect_status 0 $? 'dpkg installed the closure'

begin '--check reports the method and missing count without changing anything'
new_fake_termux glibc-check
GLIBC_ARCH=$(host_pkgarch)
GLIBC_CACHE=$FAKE/tmp/freebuff-native
rm -rf "$PREFIX_DIR/glibc" "$GLIBC_CACHE"
mkdir -p "$GLIBC_CACHE"
write_glibc_index "$GLIBC_CACHE/Packages.$GLIBC_ARCH" runner-sha "$GLIBC_ARCH"

out=$(FREEBUFF_GLIBC_METHOD=auto FREEBUFF_GLIBC_MIN_PACKAGES=1 \
    FREEBUFF_GLIBC_REPO=https://fake.test/glibc run_installer --check 2>&1)
expect_status 1 $? '--check fails while the glibc runtime is missing'
expect_contains "$out" 'glibc method : auto' '--check names the selected method'
expect_contains "$out" "glibc index  : https://fake.test/glibc/dists/glibc/stable/binary-$GLIBC_ARCH/Packages.gz" \
    '--check names the index URL'
expect_contains "$out" 'glibc missing: 1 package(s)' '--check counts the missing closure'
expect_contains "$out" 'glibc last failed stage: none' '--check says no stage failed yet'
[[ ! -e $PREFIX_DIR/glibc && ! -e $PREFIX_DIR/pkg-invocations.log && ! -e $PREFIX_DIR/dpkg-invocations.log ]]
expect_status 0 $? '--check changed nothing'
[[ ! -e $GLIBC_CACHE/debs ]]
expect_status 0 $? '--check did not start a download'

begin '--check distinguishes a timed-out apt from a missing package'
new_fake_termux glibc-check-timeout
GLIBC_ARCH=$(host_pkgarch)
GLIBC_CACHE=$FAKE/tmp/freebuff-native
rm -rf "$PREFIX_DIR/glibc"
GLIBC_HTTP=$WORK/glibc-check-timeout-http
make_glibc_http "$GLIBC_HTTP" "$GLIBC_ARCH"
export FAKE_HTTP=$GLIBC_HTTP
install_fake_curl
cat >"$PREFIX_DIR/bin/pkg" <<PKG
#!/bin/sh
printf '%s\n' "\$*" >>"$PREFIX_DIR/pkg-invocations.log"
sleep 5
PKG
chmod +x "$PREFIX_DIR/bin/pkg"
cat >"$PREFIX_DIR/bin/dpkg" <<DPKG
#!/bin/sh
printf '%s\n' "\$*" >>"$PREFIX_DIR/dpkg-invocations.log"
exit 1
DPKG
chmod +x "$PREFIX_DIR/bin/dpkg"

out=$(FREEBUFF_GLIBC_METHOD=auto FREEBUFF_GLIBC_APT_TIMEOUT=1 \
    FREEBUFF_GLIBC_MIN_PACKAGES=1 FREEBUFF_GLIBC_REPO=https://fake.test/glibc \
    run_installer 2>&1)
expect_status 1 $? 'the install fails when the dpkg closure also fails'

out=$(FREEBUFF_GLIBC_METHOD=auto FREEBUFF_GLIBC_APT_TIMEOUT=1 \
    FREEBUFF_GLIBC_MIN_PACKAGES=1 FREEBUFF_GLIBC_REPO=https://fake.test/glibc \
    run_installer --check 2>&1)
expect_status 1 $? '--check still fails'
expect_contains "$out" 'glibc method : auto' '--check names the method after a failure'
expect_contains "$out" 'glibc missing: 1 package(s)' '--check still reports the missing count'
expect_contains "$out" 'stage=glibc-repo' '--check names the last failed stage'
expect_contains "$out" 'result=timeout' 'a timeout is not reported as a missing package'
expect_contains "$out" 'command=pkg install -y glibc-repo' 'the failed command is named'
