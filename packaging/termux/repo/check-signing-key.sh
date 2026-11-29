#!/usr/bin/env bash
#
# Check that the signing key in GNUPGHOME is the key the repository publishes.
#
#   packaging/termux/repo/check-signing-key.sh [KEYFILE] [GPG_KEY]
#
# KEYFILE defaults to the freebuff.gpg next to this script: the key that
# build-repo.sh serves and build-repo-package.sh installs into
# $PREFIX/etc/apt/trusted.gpg.d.  GPG_KEY is a key id or fingerprint already
# imported into GNUPGHOME; without one GNUPGHOME must hold exactly one secret
# key.
#
# Only public material is compared and printed.  Fingerprints are compared
# rather than file bytes, so armor, comments and export order in KEYFILE do not
# matter.  The full fingerprint set is compared too, so a published key that
# lost a signing subkey fails as well.
#
# Exits 0 when the keys match and 1 (with both fingerprints named) when they do
# not, so a rotating secret cannot deploy a repository no client can verify.

set -euo pipefail

HERE=$(cd "${BASH_SOURCE[0]%/*}" && pwd)
KEYFILE=${1:-$HERE/freebuff.gpg}
KEY=${2:-}

die() { printf '[x] %s\n' "$*" >&2; exit 1; }
say() { printf '[+] %s\n' "$*"; }

command -v gpg >/dev/null 2>&1 || die "gpg is missing; cannot compare signing keys"
[[ -s $KEYFILE ]] || die "missing public key: $KEYFILE"

secret_keys() { gpg --batch --with-colons --list-secret-keys "$@" 2>/dev/null || true; }

# The primary fingerprint is the identity: it is what freebuff-repo pins and
# what a client reports in NO_PUBKEY.  A subkey fingerprint is not.
if [[ -n $KEY ]]; then
    key_ref=$KEY
else
    mapfile -t secret_primaries < <(secret_keys |
        awk -F: '/^sec:/ { want = 1; next } want && /^fpr:/ { print $10; want = 0 }')
    ((${#secret_primaries[@]})) || die "no secret key in ${GNUPGHOME:-$HOME/.gnupg}"
    ((${#secret_primaries[@]} == 1)) ||
        die "${#secret_primaries[@]} secret keys in ${GNUPGHOME:-$HOME/.gnupg}; pass the fingerprint to check"
    key_ref=${secret_primaries[0]}
fi

mapfile -t signer_fprs < <(secret_keys "$key_ref" | awk -F: '/^fpr:/ { print $10 }')
((${#signer_fprs[@]})) || die "no secret key matching '$key_ref' in ${GNUPGHOME:-$HOME/.gnupg}"
signer=${signer_fprs[0]}

mapfile -t published_fprs < <(
    { gpg --batch --with-colons --show-keys "$KEYFILE" 2>/dev/null || true; } |
        awk -F: '/^fpr:/ { print $10 }'
)
((${#published_fprs[@]})) || die "cannot read a public key from $KEYFILE"

mapfile -t published_primary < <(
    { gpg --batch --with-colons --show-keys "$KEYFILE" 2>/dev/null || true; } |
        awk -F: '/^pub:/ { want = 1; next } want && /^fpr:/ { print $10; want = 0 }'
)

if ! printf '%s\n' "${published_primary[@]}" | grep -qxF -- "$signer"; then
    published_list=${published_primary[*]}
    printf '[x] the signing key is not the key %s publishes\n' "$KEYFILE" >&2
    printf '    signing key   (APT_GPG_PRIVATE_KEY): %s\n' "$signer" >&2
    printf '    published key (%s): %s\n' "$KEYFILE" "$published_list" >&2
    printf '\n' >&2
    printf 'Clients verify against the published key, so every signature from the\n' >&2
    printf 'signing key would fail with NO_PUBKEY while the deploy reported success.\n' >&2
    printf 'Restore the secret that matches the published key, or re-export the new\n' >&2
    printf 'public key and release a new freebuff-repo version:\n' >&2
    printf '    gpg --export --armor %s > %s\n' "$signer" "$KEYFILE" >&2
    exit 1
fi

# Same primary, but a subkey missing from the published key also breaks
# verification for signatures made by that subkey.
if ! diff -q <(printf '%s\n' "${signer_fprs[@]}" | sort) \
             <(printf '%s\n' "${published_fprs[@]}" | sort) >/dev/null; then
    printf '[x] %s publishes %s but not the same key material\n' "$KEYFILE" "$signer" >&2
    printf '    signing key   (APT_GPG_PRIVATE_KEY): %s\n' "${signer_fprs[*]}" >&2
    printf '    published key (%s): %s\n' "$KEYFILE" "${published_fprs[*]}" >&2
    printf '\n' >&2
    printf 'The primary key matches but a subkey fingerprint does not, so signatures\n' >&2
    printf 'would not verify. Re-export the whole public key:\n' >&2
    printf '    gpg --export --armor %s > %s\n' "$signer" "$KEYFILE" >&2
    exit 1
fi

say "signing key $signer is the key $KEYFILE publishes"
