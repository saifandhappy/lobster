#!/bin/sh
set -eu

usage() {
    printf 'Usage: sh install.sh [--skip-deps] [--add-path]\nInstalls to LOBSTER_PREFIX (default: ~/.local).\n'
}

skip_deps=false
download=false
for arg; do
    case $arg in
        --skip-deps) skip_deps=true ;;
        --add-path) export LOBSTER_ADD_PATH=1 ;;
        --update) download=true ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            usage >&2
            exit 2
            ;;
    esac
done

# A standalone copy retrieves all files from one snapshot of the fork.
script_dir=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
if [ "$download" = true ] || [ ! -f "$script_dir/scripts/lifecycle.py" ] || [ ! -f "$script_dir/lobster.sh" ]; then
    download_source=true
else
    download_source=false
fi

as_root() {
    user_id=$(id -u)
    if [ "$user_id" = 0 ]; then
        "$@"
    else
        sudo "$@"
    fi
}

if [ "$skip_deps" != true ]; then
    os=$(uname -s)
    commands="curl fzf mpv ffmpeg python3"
    [ "$download_source" != true ] || commands="$commands tar"
    if [ "$os" = Darwin ]; then
        for dir in /opt/homebrew/bin /usr/local/bin; do
            if [ -x "$dir/brew" ] && ! command -v brew >/dev/null 2>&1; then
                PATH="$dir:$PATH"
                export PATH
                export LOBSTER_BREW_BIN="$dir"
            fi
        done
    fi
    missing=''
    for cmd in $commands; do
        if [ "$cmd" = python3 ]; then
            python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null || missing="$missing $cmd"
        elif ! command -v "$cmd" >/dev/null 2>&1; then
            missing="$missing $cmd"
        fi
    done
    if [ -n "$missing" ]; then
        printf 'Installing missing tools:%s\n' "$missing"
        if [ "$os" = Darwin ]; then
            if ! command -v brew >/dev/null 2>&1; then
                printf 'Install Homebrew from https://brew.sh or install the listed tools and rerun.\n' >&2
                exit 1
            fi
            manager=brew
        else
            manager=''
            for candidate in apt-get pacman dnf apk zypper; do
                if command -v "$candidate" >/dev/null 2>&1; then
                    manager=$candidate
                    break
                fi
            done
        fi
        set --
        for cmd in $missing; do
            case $manager:$cmd in
                brew:tar) cmd=gnu-tar ;;
                brew:python3 | pacman:python3) cmd=python ;;
                dnf:ffmpeg)
                    dnf -q list --available ffmpeg >/dev/null 2>&1 || cmd=ffmpeg-free
                    ;;
                *) : ;;
            esac
            set -- "$@" "$cmd"
        done
        case $manager in
            brew) brew install "$@" ;;
            apt-get)
                as_root apt-get update
                as_root apt-get install -y --no-install-recommends "$@"
                ;;
            pacman) as_root pacman -S --needed --noconfirm "$@" ;;
            dnf) as_root dnf install -y "$@" ;;
            apk) as_root apk add "$@" ;;
            zypper) as_root zypper --non-interactive install "$@" ;;
            *)
                printf 'Install the listed tools with your OS package manager, then rerun.\n' >&2
                exit 1
                ;;
        esac
        for cmd in $commands; do
            if ! command -v "$cmd" >/dev/null 2>&1; then
                printf '%s is still missing from PATH. Install it and rerun install.sh.\n' "$cmd" >&2
                exit 1
            fi
        done
    fi
fi
if [ "$download_source" = true ]; then
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/lobster-install.XXXXXXXX")
    trap 'rm -rf "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM
    curl -q --fail --silent --show-error --location --proto '=https' --retry 2 \
        --connect-timeout 15 --max-time 120 \
        https://codeload.github.com/saifandhappy/lobster/tar.gz/refs/heads/main -o "$tmp/source.tar.gz"
    tar -xzf "$tmp/source.tar.gz" -C "$tmp" lobster-main/install.sh lobster-main/update.sh \
        lobster-main/uninstall.sh lobster-main/scripts/lifecycle.py lobster-main/lobster.sh \
        lobster-main/lobster_runtime.py lobster-main/lobster_sources.py lobster-main/lobster-progress.lua \
        lobster-main/release.sha256
    # Verify exactly the files the Unix installer uses, before invoking it.
    # An independently supplied pin also authenticates the manifest itself.
    (
        cd "$tmp/lobster-main"
        [ ! -L release.sha256 ] && [ ! -L scripts ] || exit 1
        checksum() {
            if command -v sha256sum >/dev/null 2>&1; then
                sha256sum "$1"
            elif command -v shasum >/dev/null 2>&1; then
                shasum -a 256 "$1"
            else
                printf 'SHA-256 verification needs sha256sum or shasum.\n' >&2
                exit 1
            fi
        }
        if [ -n "${LOBSTER_MANIFEST_SHA256:-}" ]; then
            digest=$(checksum release.sha256)
            if [ "${digest%% *}" != "$LOBSTER_MANIFEST_SHA256" ]; then
                echo 'Release manifest does not match the trusted checksum.' >&2
                exit 1
            fi
        fi
        for file in install.sh update.sh uninstall.sh scripts/lifecycle.py lobster.sh lobster_runtime.py lobster_sources.py lobster-progress.lua; do
            [ -f "$file" ] && [ ! -L "$file" ] || exit 1
            digest=$(checksum "$file")
            if ! grep -Fqx "$digest" release.sha256; then
                printf 'Release verification failed for %s.\n' "$file" >&2
                exit 1
            fi
        done
    )
    [ "$download" != true ] || export LOBSTER_REQUIRE_INSTALLED=1
    set --
    [ "$skip_deps" != true ] || set -- --skip-deps
    sh "$tmp/lobster-main/install.sh" "$@"
    exit
fi
if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null; then
    printf 'Lobster requires Python 3.8 or newer on PATH.\n' >&2
    exit 1
fi
[ "$skip_deps" != true ] || export LOBSTER_SKIP_DEPS=1
exec python3 "$script_dir/scripts/lifecycle.py" "$script_dir"
