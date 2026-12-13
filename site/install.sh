#!/bin/sh
# XFileConverter installer for Linux and macOS.
#
#   curl -fsSL https://xfileconverter.github.io/xfc-distribution/install.sh | sh
#   curl -fsSL https://xfileconverter.github.io/xfc-distribution/install.sh | sh -s -- --dir ~/apps/xfc --no-path
#
# Downloads the portable bundle for this computer from the latest release of
# https://github.com/XFileConverter/xfc-distribution, checks its SHA-256 and unpacks it.
# In a terminal it asks for the folder, the PATH link, the modules to add and, after unpacking,
# whether to download newer versions; an option given below skips its question. Without a
# terminal, or with --yes, the default answers are taken.
#
# Options:
#   --dir DIR          install into DIR (default: ~/.local/share/xfileconverter); new or empty
#   --path             link xfc-cli into ~/.local/bin (the default)
#   --no-path          don't
#   --modules LIST     also install these modules (comma-separated ids; "none" = only the
#                      default ones, which is the default)
#   --update           download newer versions after unpacking, if there are any (the default)
#   --no-update        don't
#   --yes, -y          don't ask: take the defaults for what isn't given
#   --version vX.Y.Z   a given release instead of the latest
# Environment: XFC_DOWNLOAD_URL replaces the download location (a URL or a local directory).
# Exit code: 0; 1 when nothing was installed; 100 when XFileConverter was installed but a newer
# version or a module couldn't be downloaded (the message says what to run later).
#
# Nothing is written outside DIR except the link ~/.local/bin/xfc-cli. To uninstall, delete
# both. Documentation: https://xfileconverter.github.io/xfc-docs/installing/

set -eu

# Everything runs in main, called on the last line: a download cut short runs nothing.

# ---- output (pacman style: ":: " before steps and questions) ----
say() { printf '%s\n' "$*"; }
msg() { printf '%s::%s %s%s%s\n' "$BLUE" "$RESET" "$BOLD" "$*" "$RESET"; }
warn() { printf '%swarning:%s %s\n' "$YELLOW" "$RESET" "$*" >&2; }
die() { printf '%serror:%s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }
# a path for messages: ~/… for paths in the home folder
# shellcheck disable=SC2088  # a literal ~
pretty() {
    case "$1" in
        "$HOME") printf '~' ;;
        "$HOME"/*) printf '~/%s' "${1#"$HOME/"}" ;;
        *) printf '%s' "$1" ;;
    esac
}

usage() {
    say "usage: install.sh [--dir DIR] [--path | --no-path] [--modules LIST]"
    say "                  [--update | --no-update] [--yes] [--version vX.Y.Z]"
    say "Asks in a terminal; an option skips its question. --yes takes the defaults for the rest."
    say "See https://xfileconverter.github.io/xfc-docs/installing/"
}

# ask PROMPT DEFAULT: the answer in $answer (DEFAULT for an empty one, or at the end of input)
ask() {
    printf '%s::%s %s%s%s ' "$BLUE" "$RESET" "$BOLD" "$1" "$RESET" >/dev/tty
    if ! read -r answer </dev/tty; then
        answer=""
        printf '\n' >/dev/tty
    fi
    [ -n "$answer" ] || answer="$2"
}
# yesno PROMPT y|n: true for yes; the second argument is the default
yesno() {
    while :; do
        if [ "$2" = y ]; then ask "$1 [Y/n]" y; else ask "$1 [y/N]" n; fi
        case "$answer" in
            [yY]|[yY][eE][sS]) return 0 ;;
            [nN]|[nN][oO]) return 1 ;;
        esac
    done
}

# fetch NAME [progress]: $base/NAME into $tmp; false when it can't be had
fetch() {
    case "$base" in
        http://*|https://*)
            if command -v curl >/dev/null 2>&1; then
                if [ "${2:-}" = progress ]; then
                    curl -fL --proto '=https' --tlsv1.2 --retry 3 --progress-bar -o "$tmp/$1" "$base/$1"
                else
                    curl -fsSL --proto '=https' --tlsv1.2 --retry 3 -o "$tmp/$1" "$base/$1"
                fi
            elif command -v wget >/dev/null 2>&1; then
                # --show-progress: GNU wget 1.16 and newer only (not BusyBox)
                if [ "${2:-}" = progress ] && wget --help 2>&1 | grep -q -- --show-progress; then
                    wget -q --show-progress -O "$tmp/$1" "$base/$1"
                else
                    wget -q -O "$tmp/$1" "$base/$1"
                fi
            else
                die "neither curl nor wget is installed"
            fi ;;
        *) [ -f "$base/$1" ] && cp "$base/$1" "$tmp/$1" ;;
    esac
}
sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}
# listed NAME: its checksum in SHA256SUMS (empty when it isn't listed)
listed() { awk -v n="$1" '{ f = $2; sub(/^\*/, "", f) } f == n { print $1 }' "$tmp/SHA256SUMS"; }

# resolve DIR: absolute, ~ expanded, without trailing slashes; in $resolved
# shellcheck disable=SC2088  # the typed ~ is expanded here
resolve() {
    case "$1" in
        "~") resolved="$HOME" ;;
        "~/"*) resolved="$HOME/${1#"~/"}" ;;
        *) resolved="$1" ;;
    esac
    case "$resolved" in
        /*) ;;
        *) resolved="$(pwd)/$resolved" ;;
    esac
    while [ "${#resolved}" -gt 1 ] && [ "${resolved%/}" != "$resolved" ]; do
        resolved="${resolved%/}"
    done
}
# dir_problem DIR: why XFileConverter can't go there, in $problem (empty when it can)
dir_problem() {
    problem=""
    if [ -e "$1" ] && [ ! -d "$1" ]; then
        problem="$(pretty "$1") is a file"
    elif [ -d "$1" ] && [ -n "$(ls -A "$1" 2>/dev/null)" ]; then
        if [ -x "$1/xfc-cli" ]; then
            problem="XFileConverter is already installed in $(pretty "$1"). To update it: \"$1/xfc-cli\" modules update"
        else
            problem="$(pretty "$1") is not empty; choose a new or empty folder"
        fi
    fi
}

add_pick() {
    case " $picked " in
        *" $1 "*) ;;
        *) picked="${picked:+$picked }$1" ;;
    esac
}
# select_modules INPUT: numbers, ranges (1-3), module ids, "all" or "none"; in $picked, false when
# something in it isn't understood
select_modules() {
    picked=""
    set -f
    # shellcheck disable=SC2046  # split on spaces and commas, on purpose
    set -- $(printf '%s' "$1" | tr ',' ' ')
    set +f
    for token in "$@"; do
        case "$token" in
            all) picked="$(cut -f1 "$offered" | tr '\n' ' ' | sed 's/ *$//')" ;;
            none) picked="" ;;
            *[!0-9-]*|-*|*-|*-*-*)
                cut -f1 "$offered" | grep -qxF "$token" || return 1
                add_pick "$token" ;;
            *-*)
                low="${token%-*}"; high="${token#*-}"
                [ "$low" -ge 1 ] && [ "$high" -le "$count" ] && [ "$low" -le "$high" ] || return 1
                while [ "$low" -le "$high" ]; do
                    add_pick "$(sed -n "${low}p" "$offered" | cut -f1)"
                    low=$((low + 1))
                done ;;
            *)
                [ "$token" -ge 1 ] && [ "$token" -le "$count" ] || return 1
                add_pick "$(sed -n "${token}p" "$offered" | cut -f1)" ;;
        esac
    done
}

add_problem() { problems="$problems  - $*
"; }

main() {
    REPO="https://github.com/XFileConverter/xfc-distribution"
    DEFAULT_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/xfileconverter"
    BIN="$HOME/.local/bin"

    dir=""          # empty: ask
    path=ask        # ask | yes | no
    modules=ask     # ask, or the module ids separated by spaces ("" = none)
    update=ask      # ask | yes | no
    assume_yes=no
    version=""

    # ---- colours, in a terminal ----
    if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ]; then
        BOLD="$(printf '\033[1m')"; BLUE="$(printf '\033[1;34m')"; RED="$(printf '\033[1;31m')"
        YELLOW="$(printf '\033[1;33m')"; GREEN="$(printf '\033[1;32m')"; RESET="$(printf '\033[0m')"
    else
        BOLD=""; BLUE=""; RED=""; YELLOW=""; GREEN=""; RESET=""
    fi

    while [ $# -gt 0 ]; do
        case "$1" in
            --dir) [ $# -ge 2 ] || die "--dir needs a directory"; dir="$2"; shift 2 ;;
            --dir=*) dir="${1#--dir=}"; shift ;;
            --path) path=yes; shift ;;
            --no-path) path=no; shift ;;
            --modules) [ $# -ge 2 ] || die "--modules needs module ids (or none)"; modules="$2"; shift 2 ;;
            --modules=*) modules="${1#--modules=}"; shift ;;
            --update) update=yes; shift ;;
            --no-update) update=no; shift ;;
            --yes|-y) assume_yes=yes; shift ;;
            --version) [ $# -ge 2 ] || die "--version needs a tag"; version="$2"; shift 2 ;;
            --version=*) version="${1#--version=}"; shift ;;
            -h|--help) usage; exit 0 ;;
            *) die "unknown option $1 (see --help)" ;;
        esac
    done
    if [ "$modules" != ask ]; then
        modules="$(printf '%s' "$modules" | tr ',' ' ')"
        case " $modules " in *" none "*) modules="" ;; esac
    fi

    interactive=no
    if [ "$assume_yes" = no ] && [ -r /dev/tty ] && [ -w /dev/tty ] && (: </dev/tty) 2>/dev/null; then
        interactive=yes
    fi

    # ---- the platform ----
    case "$(uname -s)" in
        Linux) os=linux ;;
        Darwin) os=macos ;;
        *) die "$(uname -s) isn't supported; on Windows use install.ps1 or the installer (see the documentation)" ;;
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

    # ---- downloads ----
    if [ -n "${XFC_DOWNLOAD_URL:-}" ]; then
        base="$XFC_DOWNLOAD_URL"
    elif [ -n "$version" ]; then
        base="$REPO/releases/download/$version"
    else
        base="$REPO/releases/latest/download"
    fi

    tmp="$(mktemp -d "${TMPDIR:-/tmp}/xfc-install.XXXXXX")"
    trap 'rm -rf "$tmp"' EXIT
    trap 'rm -rf "$tmp"; printf "\n" >&2; exit 130' INT TERM

    fetch SHA256SUMS || die "can't download $base/SHA256SUMS"
    listed "$name" | grep -q . || die "SHA256SUMS lists no $name"

    # the modules to offer: those of this release that run here (older releases have no list)
    offered="$tmp/offered"
    : >"$offered"
    sum="$(listed modules.tsv)"
    if [ -n "$sum" ] && fetch modules.tsv && [ "$(sha256 "$tmp/modules.tsv")" = "$sum" ]; then
        awk -F '\t' -v os="$os" '!/^#/ && NF >= 4 {
            n = split($3, p, ","); for (i = 1; i <= n; i++) if (p[i] == os) { print $1 "\t" $4; break }
        }' "$tmp/modules.tsv" >"$offered"
    fi
    count="$(wc -l <"$offered" | tr -d ' ')"

    # ---- the folder ----

    if [ -n "$dir" ]; then
        resolve "$dir"
        dir="$resolved"
        dir_problem "$dir"
        [ -z "$problem" ] || die "$problem"
    elif [ "$interactive" = yes ]; then
        say ""
        while :; do
            ask "Install folder [$(pretty "$DEFAULT_DIR")]:" "$DEFAULT_DIR"
            resolve "$answer"
            dir_problem "$resolved"
            if [ -z "$problem" ]; then
                dir="$resolved"
                break
            fi
            printf '%serror:%s %s\n' "$RED" "$RESET" "$problem" >/dev/tty
        done
    else
        dir="$DEFAULT_DIR"
        dir_problem "$dir"
        [ -z "$problem" ] || die "$problem"
    fi

    # ---- the PATH link ----
    if [ "$path" = ask ]; then
        if [ "$interactive" = yes ]; then
            if yesno "Link xfc-cli into $(pretty "$BIN"), so it works in every terminal?" y; then
                path=yes
            else
                path=no
            fi
        else
            path=yes
        fi
    fi

    # ---- the modules ----
    if [ "$modules" = ask ]; then
        modules=""
        if [ "$interactive" = yes ] && [ "$count" -gt 0 ]; then
            columns="$(stty size </dev/tty 2>/dev/null | cut -d' ' -f2)"
            case "$columns" in ''|*[!0-9]*) columns=80 ;; esac
            [ "$columns" -ge 40 ] || columns=80   # 0 from terminals that don't say
            if [ "$count" -eq 1 ]; then s=""; else s="s"; fi
            msg "There are $count optional module$s (the command line, xfc-cli, is always installed):" >/dev/tty
            awk -F '\t' -v cols="$columns" -v n="$count" '
                { id[NR] = $1; desc[NR] = $2; if (length($1) > w) w = length($1) }
                END {
                    nw = length(n "")
                    for (i = 1; i <= NR; i++) {
                        room = cols - (3 + nw + 2 + w + 2) - 1
                        d = desc[i]
                        if (room < 10) d = ""
                        else if (length(d) > room) d = substr(d, 1, room - 3) "..."
                        printf "   %" nw "d) %-" w "s  %s\n", i, id[i], d
                    }
                }' "$offered" >/dev/tty
            printf '\n' >/dev/tty
            while :; do
                printf 'Enter a selection (e.g. 1 2, 1-%s, all; default=none): ' "$count" >/dev/tty
                read -r answer </dev/tty || answer=""
                if select_modules "$answer"; then
                    modules="$picked"
                    break
                fi
                printf '%serror:%s invalid selection: %s\n' "$RED" "$RESET" "$answer" >/dev/tty
            done
        fi
    fi

    # ---- confirm ----
    if [ "$interactive" = yes ]; then
        say ""
        printf '%-17s%s\n' "Install folder:" "$(pretty "$dir")"
        if [ "$path" = yes ]; then
            printf '%-17s%s\n' "PATH:" "link xfc-cli in $(pretty "$BIN")"
        else
            printf '%-17s%s\n' "PATH:" "no link (start it as $(pretty "$dir")/xfc-cli)"
        fi
        printf '%-17s%s\n' "Modules:" "command line (included)${modules:+, $(printf '%s' "$modules" | sed 's/ /, /g') (downloaded)}"
        printf '%-17s%s\n' "Updates:" "$(case "$update" in no) say "not checked" ;; yes) say "downloaded if there are any" ;; *) say "asked if there are any" ;; esac)"
        say ""
        yesno "Proceed with installation?" y || die "nothing was installed"
    fi

    # ---- download, check, unpack ----
    msg "Downloading $name..."
    fetch "$name" progress || die "can't download $base/$name"
    [ "$(sha256 "$tmp/$name")" = "$(listed "$name")" ] \
        || die "$name doesn't match its SHA-256 checksum; nothing was installed"

    msg "Unpacking into $(pretty "$dir")..."
    mkdir -p "$tmp/unpack"
    tar -xzf "$tmp/$name" -C "$tmp/unpack"
    [ -x "$tmp/unpack/XFileConverter/xfc-cli" ] || die "$name has an unexpected layout"
    mkdir -p "$(dirname "$dir")" || die "can't create $(dirname "$dir")"
    if [ -d "$dir" ]; then
        rmdir "$dir" || die "can't use $dir"   # empty, checked above
    fi
    mv "$tmp/unpack/XFileConverter" "$dir"

    # the first start fixes the folder for its new place; it must work before we go on
    msg "Starting XFileConverter for the first time..."
    if ! "$dir/xfc-cli" modules list </dev/null >/dev/null; then
        die "the installed folder doesn't start. Please report this: $REPO/issues"
    fi

    linked=""
    if [ "$path" = yes ]; then
        mkdir -p "$BIN"
        while read -r launcher; do
            [ -n "$launcher" ] || continue
            link="$BIN/$launcher"
            if [ -L "$link" ] || [ ! -e "$link" ]; then
                ln -sfn "$dir/$launcher" "$link"
                linked="$linked $launcher"
            else
                warn "$link exists and isn't a link; left as it is"
            fi
        done <<EOF
$(sed -n 's/^entry \([^ ]*\) .*/\1/p' "$dir/state/launch.ptr")
EOF
    fi

    # ---- newer versions, then the picked modules ----
    problems=""

    if [ "$update" != no ]; then
        msg "Checking for newer versions..."
        set +e
        "$dir/xfc-cli" modules check --exit-code </dev/null >"$tmp/check" 2>"$tmp/check.err"
        code=$?
        set -e
        case "$code" in
            10)
                sed 's/^ */   /' "$tmp/check"
                if [ "$update" = yes ] || [ "$interactive" = no ] || yesno "Download them now?" y; then
                    "$dir/xfc-cli" modules update -y </dev/null \
                        || add_problem "the newer versions couldn't be downloaded; try again later: xfc-cli modules update"
                fi ;;
            0) say " everything is up to date" ;;
            1) warn "couldn't check for newer versions (no internet connection?); later: xfc-cli modules check" ;;
            *) ;;  # a CLI without --exit-code (an older release): check later
        esac
    fi

    if [ -n "$modules" ]; then
        msg "Installing modules: $modules..."
        set -f
        # shellcheck disable=SC2086  # one argument per module id
        "$dir/xfc-cli" modules install $modules -y </dev/null \
            || add_problem "not all modules could be installed (see the messages above); later: xfc-cli modules install $modules"
        set +f
    fi
    # finishes updates of core, manager or CLI that were staged above
    "$dir/xfc-cli" modules list </dev/null >/dev/null 2>&1 || true

    # ---- done ----
    say ""
    if [ -z "$problems" ]; then
        printf '%sXFileConverter is installed in %s%s\n' "$GREEN" "$(pretty "$dir")" "$RESET"
    else
        printf '%sXFileConverter is installed in %s, but:%s\n%s' "$YELLOW" "$(pretty "$dir")" "$RESET" "$problems"
    fi
    if [ -n "$linked" ]; then
        case ":$PATH:" in
            *":$BIN:"*) say "Try: xfc-cli convert picture.png -t webp" ;;
            *)
                say "Linked$linked in $(pretty "$BIN"), which isn't on your PATH yet. Add this line to your"
                say "shell's startup file (~/.profile, ~/.bashrc or ~/.zshrc), then open a new terminal:"
                say "  export PATH=\"\$HOME/.local/bin:\$PATH\""
                say "Or start it as: $dir/xfc-cli" ;;
        esac
    else
        say "Try: \"$dir/xfc-cli\" convert picture.png -t webp"
    fi
    if [ -z "$modules" ]; then
        say "Converters are modules: xfc-cli modules search image, then xfc-cli modules install ID."
    fi
    say "Updates: xfc-cli modules update. Uninstall: delete $(pretty "$dir")${linked:+ and the link(s) in $(pretty "$BIN")}."
    [ -z "$problems" ] || exit 100
}

main "$@"
