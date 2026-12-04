#!/bin/sh
set -eu
prefix=${LOBSTER_PREFIX:-"$HOME/.local"}
command_path="$prefix/bin/lobster-uninstall"
target=$(readlink "$command_path" 2>/dev/null) || target=''
if [ "$target" != ../lib/lobster/current/lifecycle.py ] || [ ! -x "$command_path" ]; then
    printf 'No managed Lobster installation under %s.\n' "$prefix"
    exit 0
fi
exec "$command_path" "$@"
