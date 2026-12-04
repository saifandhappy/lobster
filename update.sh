#!/bin/sh
set -eu
prefix=${LOBSTER_PREFIX:-"$HOME/.local"}
command_path="$prefix/bin/lobster-update"
target=$(readlink "$command_path" 2>/dev/null) || target=''
if [ "$target" != ../lib/lobster/current/lifecycle.py ] || [ ! -x "$command_path" ]; then
    printf 'Lobster is not installed under %s. Run install.sh first.\n' "$prefix" >&2
    exit 1
fi
exec "$command_path" "$@"
