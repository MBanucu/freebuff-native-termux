#!/usr/bin/env bash
#
# Deviceless tests for packaging/termux/repo/check-signing-key.sh.
#
# Everything runs against throwaway keys in a temporary GNUPGHOME: no network,
# no device, and never the real APT_GPG_PRIVATE_KEY.  Only public fingerprints
# are printed.
#
# Usage: bash test/signing-key-test.sh

set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
CHECK=$HERE/packaging/termux/repo/check-signing-key.sh
WORK=$(mktemp -d 2>/dev/null || mktemp -d -t freebuff-key-test)
trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

# shellcheck source=/dev/null
source "$HERE/test/assertions.sh"

if ! command -v gpg >/dev/null 2>&1; then
    printf 'SKIP: gpg is not installed\n'
    exit 0
fi

# A private GNUPGHOME keeps the caller's keyring and the real secret out of
# reach; the keys below are generated here and removed with WORK.
export GNUPGHOME=$WORK/gnupg
mkdir -m 700 -p "$GNUPGHOME"

generate_key() { # uid
    gpg --batch --pinentry-mode loopback --passphrase '' \
        --quick-generate-key "$1" ed25519 sign 1d >/dev/null 2>&1 ||
        { printf 'FAIL: could not generate a throwaway key\n' >&2; exit 1; }
}

primary_fpr() { # uid
    gpg --batch --with-colons --list-secret-keys "$1" 2>/dev/null |
        awk -F: '/^sec:/ { want = 1; next } want && /^fpr:/ { print $10; exit }'
}

generate_key 'freebuff test one <one@example.invalid>'
first=$(primary_fpr 'one@example.invalid')
[[ -n $first ]] || { printf 'FAIL: no fingerprint for the first key\n' >&2; exit 1; }
gpg --batch --export "$first" >"$WORK/published.gpg"

begin 'the matching pair'
out=$(bash "$CHECK" "$WORK/published.gpg" "$first" 2>&1)
expect_status 0 $? 'a matching secret and published key pass'
expect_contains "$out" "$first" 'the matching fingerprint is reported'

begin 'a rotated secret'
generate_key 'freebuff test two <two@example.invalid>'
second=$(primary_fpr 'two@example.invalid')
[[ -n $second ]] || { printf 'FAIL: no fingerprint for the second key\n' >&2; exit 1; }

out=$(bash "$CHECK" "$WORK/published.gpg" "$second" 2>&1)
expect_status 1 $? 'a secret that no longer matches the published key fails'
expect_contains "$out" "signing key   (APT_GPG_PRIVATE_KEY): $second" \
    'the failure names the secret key fingerprint'
expect_contains "$out" "published key ($WORK/published.gpg): $first" \
    'the failure names the published key fingerprint'
expect_contains "$out" 'NO_PUBKEY' 'the failure explains what clients would see'
expect_contains "$out" "--export --armor $second" 'the failure says how to re-export the key'
expect_missing "$out" 'PRIVATE KEY' 'no private key material is printed'

begin 'unusable inputs'
out=$(bash "$CHECK" "$WORK/published.gpg" 'NOSUCHKEY' 2>&1)
expect_status 1 $? 'an unknown key fails instead of passing'

# Two secret keys and no explicit choice is ambiguous, not a match.
out=$(bash "$CHECK" "$WORK/published.gpg" 2>&1)
expect_status 1 $? 'an ambiguous keyring fails'
expect_contains "$out" 'pass the fingerprint to check' 'the failure asks for a fingerprint'

printf 'this is not a key\n' >"$WORK/garbage.gpg"
out=$(bash "$CHECK" "$WORK/garbage.gpg" "$first" 2>&1)
expect_status 1 $? 'a key file with no public key fails'
expect_contains "$out" 'cannot read a public key' 'the failure names the unreadable file'

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
