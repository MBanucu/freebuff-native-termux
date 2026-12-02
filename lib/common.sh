# shellcheck shell=bash

# Shared plumbing for the installer: messages, downloads, package installs and
# hashing.  Sourced by freebuff-native-termux.sh; not executable on its own.

log()  { printf '%s\n' "$*"; }
ok()   { printf '[ok] %s\n' "$*"; }
act()  { printf '[+] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }
die()  { printf '[x] %s\n' "$*" >&2; exit 1; }

# A stalled body must not hang an install.  curl --max-time bounds the whole
# transfer (not just connect/idle time) and FREEBUFF_DOWNLOAD_MAX_TIME overrides
# the default.  The existing retries stay; each attempt gets its own cap.
DOWNLOAD_MAX_TIME=${FREEBUFF_DOWNLOAD_MAX_TIME:-600}
DOWNLOAD_HTTP_STATUS=''

# Download a URL to a file with whichever of curl/wget exists.  The caller names
# the source in its error message; this only reports a missing client.  When a
# third argument names a variable, the last HTTP status is stored there.
download_file() { # url destination [status variable]
    local url=$1 dest=$2 status_var=${3:-} code='' rc=0 log=''
    DOWNLOAD_HTTP_STATUS=''
    if command -v curl >/dev/null 2>&1; then
        code=$(curl -fL --retry 3 --connect-timeout 20 --max-time "$DOWNLOAD_MAX_TIME" \
            -w '%{http_code}' -o "$dest" "$url") || rc=$?
        code=${code: -3}
        DOWNLOAD_HTTP_STATUS=${code:-000}
    elif command -v wget >/dev/null 2>&1; then
        log=$dest.wget.log
        if wget -S --tries=3 --timeout="$DOWNLOAD_MAX_TIME" -O "$dest" "$url" 2>"$log"; then
            rc=0
        else
            rc=$?
        fi
        code=$(grep -o 'HTTP/[0-9.]* [0-9][0-9][0-9]' "$log" 2>/dev/null | tail -n 1) || true
        code=${code##* }
        DOWNLOAD_HTTP_STATUS=${code:-000}
        rm -f "$log"
    else
        die "neither curl nor wget is installed; run: pkg install curl"
    fi
    if [[ -n $status_var ]]; then
        printf -v "$status_var" '%s' "$DOWNLOAD_HTTP_STATUS"
    fi
    return "$rc"
}

install_tool_if_missing() { # package name
    if command -v "$1" >/dev/null 2>&1; then return 0; fi
    act "installing $1"
    if ((DRY_RUN)); then return 0; fi
    pkg install -y "$1" >/dev/null 2>&1 || die "could not install $1"
    CHANGED=$((CHANGED + 1))
}

sha256_of_file() { # file
    local out
    if command -v sha256sum >/dev/null 2>&1; then
        out=$(sha256sum "$1") || return 1
        out=${out%% *}
    elif command -v shasum >/dev/null 2>&1; then
        out=$(shasum -a 256 "$1") || return 1
        out=${out%% *}
    elif command -v openssl >/dev/null 2>&1; then
        out=$(openssl dgst -sha256 "$1") || return 1
        out=${out##* }
    else
        return 1
    fi
    printf '%s\n' "$out"
}
