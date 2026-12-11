#!/bin/sh
# XFileConverter installer for Linux and macOS.
#
#   curl -fsSL https://xfileconverter.github.io/xfc-distribution/install.sh | sh
#   curl -fsSL https://xfileconverter.github.io/xfc-distribution/install.sh | sh -s -- --dir ~/apps/xfc --no-path
#
# Downloads the portable bundle for this computer from the latest release of
# https://github.com/XFileConverter/xfc-distribution, checks its SHA-256 and unpacks it.
# Options:
#   --dir DIR          install into DIR (default: ~/.local/share/xfileconverter); it must not exist yet
#   --no-path          don't add the xfc-cli link to ~/.local/bin
#   --yes              don't ask (add the link)
#   --version vX.Y.Z   a given release instead of the latest
# Environment: XFC_DOWNLOAD_URL replaces the download location (a URL or a local directory).
#
# Nothing is written outside DIR except the link ~/.local/bin/xfc-cli. To uninstall, delete
# both. Documentation: https://xfileconverter.github.io/xfc-docs/installing/

set -eu

REPO="https://github.com/XFileConverter/xfc-distribution"
dir="${XDG_DATA_HOME:-$HOME/.local/share}/xfileconverter"
path=ask
version=""

say() { printf '%s\n' "$*"; }
die() { printf 'xfc install: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --dir) [ $# -ge 2 ] || die "--dir needs a directory"; dir="$2"; shift 2 ;;
        --dir=*) dir="${1#--dir=}"; shift ;;
        --no-path) path=no; shift ;;
        --yes|-y) [ "$path" = no ] || path=yes; shift ;;
        --version) [ $# -ge 2 ] || die "--version needs a tag"; version="$2"; shift 2 ;;
        --version=*) version="${1#--version=}"; shift ;;
        -h|--help)
            say "usage: install.sh [--dir DIR] [--no-path] [--yes] [--version vX.Y.Z]"
            say "See https://xfileconverter.github.io/xfc-docs/installing/"
            exit 0 ;;
        *) die "unknown option $1 (see --help)" ;;
    esac
done

# ---- the platform ----
case "$(uname -s)" in
    Linux) os=linux ;;
    Darwin) os=macos ;;
    *) die "$(uname -s) isn't supported; on Windows use install.ps1 (see the documentation)" ;;
esac
case "$(uname -m)" in
    x86_64|amd64) arch=x86_64 ;;
    aarch64|arm64) arch=aarch64 ;;
    *) die "this processor ($(uname -m)) isn't supported" ;;
esac
if [ "$os" = macos ] && [ "$arch" = x86_64 ]; then
    die "Intel Macs aren't supported yet (only Apple silicon)"
fi
if [ "$os" = linux ] && (ldd --version 2>&1 || true) | grep -qi musl; then
    die "Linux with musl (for example Alpine) isn't supported: the bundle needs glibc"
fi
name="xfileconverter-$os-$arch.tar.gz"

# ---- the folder ----
case "$dir" in
    "~"/*) dir="$HOME/${dir#"~/"}" ;;
esac
case "$dir" in
    /*) ;;
    *) dir="$(pwd)/$dir" ;;
esac
if [ -e "$dir" ]; then
    if [ -x "$dir/xfc-cli" ]; then
        die "XFileConverter is already installed in $dir. To update it: \"$dir/xfc-cli\" modules update"
    fi
    die "$dir already exists; choose another folder with --dir"
fi

# ---- download and check ----
if [ -n "${XFC_DOWNLOAD_URL:-}" ]; then
    base="$XFC_DOWNLOAD_URL"
elif [ -n "$version" ]; then
    base="$REPO/releases/download/$version"
else
    base="$REPO/releases/latest/download"
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/xfc-install.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT INT TERM

get() {  # get NAME: $base/NAME into $tmp
    case "$base" in
        http://*|https://*)
            if command -v curl >/dev/null 2>&1; then
                curl -fL --proto '=https' --tlsv1.2 --retry 3 --progress-bar -o "$tmp/$1" "$base/$1" \
                    || die "can't download $base/$1"
            elif command -v wget >/dev/null 2>&1; then
                wget -q --show-progress -O "$tmp/$1" "$base/$1" || die "can't download $base/$1"
            else
                die "neither curl nor wget is installed"
            fi ;;
        *) cp "$base/$1" "$tmp/$1" || die "no $1 in $base" ;;
    esac
}

say "Downloading $name"
get SHA256SUMS
get "$name"
expected="$(awk -v n="$name" '{ f = $2; sub(/^\*/, "", f) } f == n { print $1 }' "$tmp/SHA256SUMS")"
[ -n "$expected" ] || die "SHA256SUMS lists no $name"
if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "$tmp/$name" | awk '{print $1}')"
else
    actual="$(shasum -a 256 "$tmp/$name" | awk '{print $1}')"
fi
[ "$actual" = "$expected" ] || die "$name doesn't match its SHA-256 checksum; nothing was installed"

# ---- unpack ----
say "Unpacking into $dir"
mkdir -p "$tmp/unpack"
tar -xzf "$tmp/$name" -C "$tmp/unpack"
[ -x "$tmp/unpack/XFileConverter/xfc-cli" ] || die "$name has an unexpected layout"
mkdir -p "$(dirname "$dir")"
mv "$tmp/unpack/XFileConverter" "$dir"

# the first start fixes the folder for its new place; it must work before we go on
if ! "$dir/xfc-cli" modules list </dev/null >/dev/null; then
    die "the installed folder doesn't start. Please report this: $REPO/issues"
fi

# ---- the PATH ----
bin="$HOME/.local/bin"
if [ "$path" = ask ]; then
    if [ -r /dev/tty ] && [ -w /dev/tty ] && (: </dev/tty) 2>/dev/null; then
        printf 'Add xfc-cli to your PATH (a link in %s)? [Y/n] ' "$bin" >/dev/tty
        read -r answer </dev/tty || answer=""
        case "$answer" in
            [nN]*) path=no ;;
            *) path=yes ;;
        esac
    else
        path=yes
    fi
fi
linked=""
if [ "$path" = yes ]; then
    mkdir -p "$bin"
    while read -r launcher; do
        [ -n "$launcher" ] || continue
        link="$bin/$launcher"
        if [ -L "$link" ] || [ ! -e "$link" ]; then
            ln -sfn "$dir/$launcher" "$link"
            linked="$linked $launcher"
        else
            say "warning: $link exists and isn't a link; left as it is"
        fi
    done <<EOF
$(sed -n 's/^entry \([^ ]*\) .*/\1/p' "$dir/state/launch.ptr")
EOF
fi

say ""
say "XFileConverter is installed in $dir"
if [ -n "$linked" ]; then
    case ":$PATH:" in
        *":$bin:"*) say "Try: xfc-cli convert picture.png -t webp" ;;
        *)
            say "Linked$linked in $bin, which isn't on your PATH yet. Add this line to your"
            say "shell's startup file (~/.profile, ~/.bashrc or ~/.zshrc), then open a new terminal:"
            say "  export PATH=\"\$HOME/.local/bin:\$PATH\""
            say "Or start it as: $dir/xfc-cli" ;;
    esac
else
    say "Try: \"$dir/xfc-cli\" convert picture.png -t webp"
fi
say "Updates: xfc-cli modules update. Uninstall: delete $dir${linked:+ and the link(s) in $bin}."
