#!/usr/bin/env bash
#
# Resolve the version published by .github/workflows/apt-repo.yml.
#
#   release-version.sh tag v1.2.0      -> 1.2.0
#   release-version.sh dispatch 1.2.0  -> 1.2.0
#
# A tag carries the version after the leading v. A workflow_dispatch has no tag,
# so it must name a bare X.Y.Z; anything else is rejected instead of silently
# falling back to a script default or to main. The script prints only the
# version, which the workflow uses for both FREEBUFF_PKG_VERSION and
# FREEBUFF_REPO_VERSION: one tag is one version for both packages.
#
# build-deb.sh and build-repo-package.sh keep their defaults for a local build;
# CI always passes the value this script derives.

set -euo pipefail

die() { printf '[x] %s\n' "$*" >&2; exit 1; }

usage() {
    printf 'usage: %s tag <vX.Y.Z> | dispatch <X.Y.Z>\n' "${0##*/}" >&2
    exit 1
}

(($# == 2)) || usage

source=$1
value=$2

case $source in
    tag)
        [[ $value == v* ]] || die "tag '$value' does not start with v"
        version=${value#v}
        # A tag keeps the Debian package grammar build-deb.sh accepts, so an
        # eventual prerelease or revision suffix is not lost. v1.2.0 is 1.2.0.
        [[ $version =~ ^[0-9][A-Za-z0-9.+:~-]*$ ]] ||
            die "tag '$value' does not name a Debian package version"
        ;;
    dispatch)
        # A dispatch is the manual path: there is no tag to read the number
        # from, so require it explicitly as a bare X.Y.Z.
        [[ $value =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
            die "dispatch version '$value' is not a bare X.Y.Z"
        version=$value
        ;;
    *)
        usage
        ;;
esac

printf '%s\n' "$version"
