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

step "--no-path leaves ~/.local/bin alone"
rm -rf "$HOME/.local/bin"
sh "$install" --dir "$w/second" --no-path
[ ! -e "$HOME/.local/bin" ] || fail "--no-path created ~/.local/bin"

rm -rf "$w"
printf '\nsmoke test passed\n'
