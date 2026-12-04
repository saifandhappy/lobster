#!/bin/sh
set -eu

usage() {
    printf 'Usage: sh install.sh [--skip-deps]\nInstalls to LOBSTER_PREFIX (default: ~/.local).\n'
}

skip_deps=false
download=false
for arg; do
    case $arg in
        --skip-deps) skip_deps=true ;;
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
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/lobster-install.XXXXXXXX")
    trap 'rm -rf "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM
    curl --fail --silent --show-error --location --proto '=https' --retry 2 \
        --connect-timeout 15 --max-time 120 \
        https://codeload.github.com/saifandhappy/lobster/tar.gz/refs/heads/main -o "$tmp/source.tar.gz"
    tar -xzf "$tmp/source.tar.gz" -C "$tmp"
    [ "$download" != true ] || export LOBSTER_REQUIRE_INSTALLED=1
    set --
    [ "$skip_deps" != true ] || set -- --skip-deps
    sh "$tmp/lobster-main/install.sh" "$@"
    exit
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
    [ "$os" != Darwin ] || commands="$commands gsed"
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
                brew:gsed) cmd=gnu-sed ;;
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
if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null; then
    printf 'Lobster requires Python 3.8 or newer on PATH.\n' >&2
    exit 1
fi
exec python3 "$script_dir/scripts/lifecycle.py" "$script_dir"
