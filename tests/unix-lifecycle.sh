#!/bin/sh
# Exercise the shipped shell entry points in a private prefix with a fixture fork snapshot.
set -eu
repo=$(CDPATH='' cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/lobster-test.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
export LOBSTER_PREFIX="$tmp/install prefix"
export LOBSTER_TEST_ARCHIVE="$tmp/update.tar.gz"
src="$tmp/lobster-main"
mkdir -p "$src/scripts" "$tmp/standalone" "$tmp/tools" "$LOBSTER_PREFIX/bin"
cp "$repo/install.sh" "$repo/update.sh" "$repo/uninstall.sh" "$src/"
cp "$repo/scripts/lifecycle.py" "$src/scripts/"
cp "$repo"/*.ps1 "$src/"
for name in lobster_sources.py lobster_runtime.py lobster-progress.lua; do
    printf '\n' >"$src/$name"
done
cat >"$src/lobster.sh" <<'EOF'
if [ "$1" = --version ]; then echo "Lobster Version: one"; exit; fi
if [ "$1" = hold ]; then
    exec 3>&1 4>&2
    touch "$LOBSTER_PREFIX/ready"
    count=0
    while [ ! -f "$LOBSTER_PREFIX/finish" ] && [ "$count" -lt 300 ]; do
        sleep 0.1
        count=$((count+1))
    done
    test -f "$(dirname "$0")/lobster_sources.py" || exit 1
fi
printf "%s\n" "release one: $*"
EOF
# A private curl replacement serves a complete local update or simulates a transport failure.
cat >"$tmp/tools/curl" <<'EOF'
#!/bin/sh
while [ "$#" -gt 0 ]; do
    if [ "$1" = -o ]; then cp "$LOBSTER_TEST_ARCHIVE" "$2"; exit; fi
    shift
done
exit 1
EOF
chmod +x "$tmp/tools/curl"
PATH="$tmp/tools:$LOBSTER_PREFIX/bin:$PATH"
export PATH
snapshot() {
    python3 "$repo/scripts/manifest.py" "$src"
    tar -czf "$LOBSTER_TEST_ARCHIVE" -C "$tmp" lobster-main
}
cp "$repo/install.sh" "$tmp/standalone/"
snapshot

touch "$LOBSTER_PREFIX/bin/lobster"
if sh "$tmp/standalone/install.sh" --skip-deps; then exit 1; fi
test -f "$LOBSTER_PREFIX/bin/lobster"
rm "$LOBSTER_PREFIX/bin/lobster"
sh "$tmp/standalone/install.sh" --skip-deps
output=$(lobster 'sample title')
test "$output" = 'release one: sample title'
app="$LOBSTER_PREFIX/lib/lobster"
test -f "$app/current/lobster-progress.lua"
# An old 5.0 install has the former owner on both the app and release.
for marker in "$app/.owner" "$app/current/.owner"; do
    printf 'misterrre/lobster installer v1\n' >"$marker"
done
sh "$repo/install.sh" --skip-deps
actual=$(cat "$app/.owner")
test "$actual" = 'saifandhappy/lobster installer v1'
actual=$(lobster --version)
expected=$(sh "$repo/lobster.sh" --version)
test "$actual" = "$expected"
lobster-update --rollback
actual=$(lobster --version)
test "$actual" = 'Lobster Version: one'

touch "$LOBSTER_PREFIX/lib/lobster/current/user-notes"
lobster hold &
session=$!
count=0
while [ ! -f "$LOBSTER_PREFIX/ready" ] && [ "$count" -lt 100 ]; do
    sleep 0.1
    count=$((count + 1))
done
test -f "$LOBSTER_PREFIX/ready"

cat >"$src/lobster.sh" <<'EOF'
if [ "$1" = --version ]; then echo "Lobster Version: two"; exit; fi
printf "%s\n" "release two: $*"
EOF
snapshot
sh "$repo/update.sh" --skip-deps
output=$(lobster movie)
test "$output" = 'release two: movie'
lobster --update --rollback
actual=$(lobster movie)
test "$actual" = 'release one: movie'
lobster --update --skip-deps
before=$(readlink "$app/current")
if LOBSTER_MANIFEST_SHA256=wrong lobster-update --skip-deps; then exit 1; fi
echo '# tampered after checksums' >>"$src/lobster.sh"
tar -czf "$LOBSTER_TEST_ARCHIVE" -C "$tmp" lobster-main
if lobster-update --skip-deps; then exit 1; fi
actual=$(readlink "$app/current")
test "$actual" = "$before"
for bad in syntax runtime helper; do
    case $bad in
        syntax) echo 'if then' >"$src/lobster.sh" ;;
        runtime) echo 'exit 1' >"$src/lobster.sh" ;;
        helper)
            cp "$repo/lobster.sh" "$src/"
            echo 'invalid syntax' >"$src/lobster_runtime.py"
            ;;
        *) exit 1 ;;
    esac
    snapshot
    if lobster-update --skip-deps; then exit 1; fi
    actual=$(readlink "$app/current")
    test "$actual" = "$before"
    actual=$(lobster movie)
    test "$actual" = 'release two: movie'
done
if lobster-uninstall; then exit 1; fi
touch "$LOBSTER_PREFIX/finish"
wait "$session"
rm "$LOBSTER_TEST_ARCHIVE"
if lobster-update --skip-deps; then exit 1; fi
output=$(lobster movie)
test "$output" = 'release two: movie'

# Uninstallation must preserve user data and independent files in the prefix.
mkdir -p "$LOBSTER_PREFIX/share/lobster" "$LOBSTER_PREFIX/lib/lobster"
touch "$LOBSTER_PREFIX/share/lobster/lobster_history.txt" "$LOBSTER_PREFIX/lib/lobster/keep"
sh "$repo/uninstall.sh"
sh "$repo/uninstall.sh"
for cmd in lobster lobster-update lobster-uninstall; do test ! -L "$LOBSTER_PREFIX/bin/$cmd"; done
test ! -L "$LOBSTER_PREFIX/lib/lobster/current"
test -f "$LOBSTER_PREFIX/share/lobster/lobster_history.txt"
test -f "$LOBSTER_PREFIX/lib/lobster/keep"
test -f "$LOBSTER_PREFIX"/lib/lobster/release-*/user-notes
if sh "$repo/update.sh" --skip-deps; then exit 1; fi
printf 'Unix lifecycle tests passed\n'
