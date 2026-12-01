#!/usr/bin/env bash
#
# Runs the F-Droid recipe checks in test/fdroid-metadata-check.py.  The checks
# themselves need Python 3 and a YAML parser (PyYAML, Ruby's Psych, or yq);
# they do not need an Android SDK, a device, or the network.
#
# Usage: bash test/fdroid-metadata-test.sh [--allow-unmerged-commit]
#
# --allow-unmerged-commit makes a Builds.commit that is not yet reachable from
# origin/main a warning instead of a failure.  The pull-request job passes it;
# the main/tag run does not.

set -uo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)

# shellcheck source=/dev/null
source "$HERE/test/assertions.sh"

if ! command -v python3 >/dev/null 2>&1; then
    printf 'SKIP: python3 is not installed\n'
    exit 0
fi

out=$(python3 "$HERE/test/fdroid-metadata-check.py" "$@" 2>&1)
expect_status 0 $? 'the F-Droid metadata checks pass'

warnings=0
while IFS=$'\t' read -r status message detail; do
    case $status in
        ok)   ok "$message" ;;
        warn)
            printf '  WARN %s\n' "$message"
            warnings=$((warnings + 1))
            ;;
        fail) notok "$message" "${detail:-}" ;;
        '')   ;;
        *)    printf '%s\n' "$status" ;;
    esac
done <<<"$out"

printf '\n%d passed, %d failed' "$PASS" "$FAIL"
if [[ $warnings -gt 0 ]]; then
    printf ', %d warning(s)' "$warnings"
fi
printf '\n'
[[ $FAIL -eq 0 ]]
