#!/bin/sh
# Smoke test of a Linux/macOS bundle, through the install script:
#   sh tests/smoke.sh DIST_DIR
# DIST_DIR holds the bundle and SHA256SUMS. Run it where no Python is on the PATH: the folder
# must bring everything. It uses a temporary HOME, so the PATH link doesn't touch yours.
set -eu

dist="$(cd "$1" && pwd)"
here="$(cd "$(dirname "$0")" && pwd)"
install="$here/../site/install.sh"
w="$(mktemp -d "${TMPDIR:-/tmp}/xfc-smoke.XXXXXX")"
export HOME="$w/home"
mkdir -p "$HOME"
export XFC_DOWNLOAD_URL="$dist"
step() { printf '\n==> %s\n' "$*"; }
fail() { printf 'FAILED: %s\n' "$*" >&2; exit 1; }

if command -v python3 >/dev/null 2>&1 || command -v python >/dev/null 2>&1; then
    printf 'note: a Python is on the PATH (%s); the bundle must not use it\n' "$(command -v python3 || command -v python)"
fi

step "install with --yes (the PATH link)"
sh "$install" --dir "$w/apps/XFileConverter" --yes
[ -L "$HOME/.local/bin/xfc-cli" ] || fail "no link in ~/.local/bin"

step "a second install into the same folder is refused"
if sh "$install" --dir "$w/apps/XFileConverter" --no-path 2>"$w/err"; then
    fail "the existing folder was overwritten"
fi
grep -q "already installed" "$w/err" || fail "unexpected message: $(cat "$w/err")"

step "with no converter installed, convert names the module to install"
cp "$here/sample.png" "$w/in.png"
"$HOME/.local/bin/xfc-cli" modules uninstall --yes conv.pillow fmt.raster >/dev/null 2>&1 || true
if "$HOME/.local/bin/xfc-cli" convert "$w/in.png" -t webp 2>"$w/err"; then
    fail "converted without a converter"
fi
grep -q "modules install conv.pillow" "$w/err" || fail "no install hint: $(cat "$w/err")"

step "install conv.pillow (it is not a default module)"
"$HOME/.local/bin/xfc-cli" modules install --yes conv.pillow

step "convert PNG -> WebP through the link"
"$HOME/.local/bin/xfc-cli" convert "$w/in.png" -t webp
[ -s "$w/in.webp" ] || fail "no WebP written"

step "modules list / check"
"$w/apps/XFileConverter/xfc-cli" modules list
"$w/apps/XFileConverter/xfc-cli" modules check

step "a failing conversion passes its exit code on"
set +e
"$w/apps/XFileConverter/xfc-cli" convert "$w/missing.png" -t webp
code=$?
set -e
[ "$code" -ne 0 ] || fail "exit code 0 for a missing input"

step "move the folder (to a path with a space) and convert again"
mv "$w/apps/XFileConverter" "$w/moved folder"
"$w/moved folder/xfc-cli" convert "$w/in.png" -t gif -o "$w/out.gif"
[ -s "$w/out.gif" ] || fail "no GIF written after the move"
"$w/moved folder/xfc-cli" --xfc-launcher status | tee "$w/status"
grep -q "uv [0-9]" "$w/status" || fail "status names no uv version"

step "--no-path leaves ~/.local/bin alone; --modules into an empty folder"
rm -rf "$HOME/.local/bin"
mkdir "$w/second"
sh "$install" --dir "$w/second" --no-path --modules conv.pillow </dev/null
[ ! -e "$HOME/.local/bin" ] || fail "--no-path created ~/.local/bin"
"$w/second/xfc-cli" modules list | grep -q "^conv.pillow " || fail "--modules didn't install conv.pillow"

step "a folder that isn't empty is refused"
mkdir "$w/full" && echo mine >"$w/full/file"
if sh "$install" --dir "$w/full" --yes 2>"$w/err"; then fail "installed into a folder that isn't empty"; fi
grep -q "not empty" "$w/err" || fail "unexpected message: $(cat "$w/err")"
[ "$(cat "$w/full/file")" = mine ] || fail "a file in the chosen folder changed"

step "a module that can't be installed: installed anyway, exit code 100 (script read from stdin, as with curl | sh)"
set +e
sh -s -- --dir "$w/third" --no-path --modules conv.does-not-exist <"$install"
code=$?
set -e
[ "$code" -eq 100 ] || fail "exit code $code instead of 100"
[ -x "$w/third/xfc-cli" ] || fail "not installed"

step "a download cut short runs nothing (each length of install.sh)"
lines="$(wc -l <"$install")"
n=1
while [ "$n" -lt "$lines" ]; do
    out="$(head -n "$n" "$install" | sh -s -- --dir "$w/cut" --yes 2>/dev/null)" || true
    [ -z "$out" ] || fail "the first $n lines of install.sh printed: $out"
    [ ! -e "$w/cut" ] || fail "the first $n lines of install.sh created $w/cut"
    n=$((n + 1))
done

# the questions, answered through a pseudo-terminal (util-linux script; not on macOS)
if [ "$(uname -s)" = Linux ] && command -v script >/dev/null 2>&1; then
    step "interactive: folder, no PATH link, module 1 of the list, proceed"
    first="$(awk -F '\t' '!/^#/ && $3 ~ /linux/ { print $1; exit }' "$dist/modules.tsv")"
    printf '%s\nn\n1\ny\n' "$w/fourth" | script -qec "sh '$install'" /dev/null | tr -d '\r' | tee "$w/out"
    grep -q "Proceed with installation" "$w/out" || fail "no confirmation question"
    [ ! -e "$HOME/.local/bin" ] || fail "answered no, but ~/.local/bin was created"
    "$w/fourth/xfc-cli" modules list | grep -q "^$first " || fail "the picked module $first isn't installed"

    step "interactive: answering no installs nothing"
    printf '%s\n\n\nn\n' "$w/fifth" | script -qec "sh '$install'" /dev/null >/dev/null || true
    [ ! -e "$w/fifth" ] || fail "answered no, but $w/fifth was created"
fi

rm -rf "$w"
printf '\nsmoke test passed\n'
