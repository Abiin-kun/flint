#!/bin/sh
set -eu

ZIG_VERSION=0.17.1
ZIG_MIN_MINOR=17
FLINT_VERSION=0.8.5

FLINT_REPO=${FLINT_REPO:-https://github.com/Abiin-kun/flint}
FLINT_REF=${FLINT_REF:-main}
REMOTE_DIR=${XDG_DATA_HOME:-$HOME/.local/share}/flint/src

SRC_DIR=
case $0 in
    *install.sh)
        d=$(cd "$(dirname "$0")" 2>/dev/null && pwd) || d=
        if [ -n "$d" ] && [ -f "$d/build.zig" ] && [ -f "$d/src/main.zig" ]; then SRC_DIR=$d; fi
        ;;
esac
CACHE_DIR=${XDG_CACHE_HOME:-$HOME/.cache}/flint-install
CONFIG_DIR=${XDG_CONFIG_HOME:-$HOME/.config}/flint
CONFIG_FILE=$CONFIG_DIR/config
LOG=$CACHE_DIR/build.log

PREFIX=/usr/local
USER_INSTALL=0
WAYLAND=1
ACTION=install
CONFIG_MODE=ask
ASSUME_YES=0
ZIG=
SUDO=
TMPFILES=

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    COLOR=1
    B=$(printf '\033[1m') D=$(printf '\033[2m') R=$(printf '\033[0m')
    RED=$(printf '\033[31m') GRN=$(printf '\033[32m') YLW=$(printf '\033[33m')
    BLU=$(printf '\033[34m') MAG=$(printf '\033[35m') CYN=$(printf '\033[36m')
else
    COLOR=0
    B= D= R= RED= GRN= YLW= BLU= MAG= CYN=
fi

if (exec </dev/tty) 2>/dev/null; then HAVE_TTY=1; else HAVE_TTY=0; fi

cleanup() {
    for f in $TMPFILES; do rm -f "$f"; done
    [ "$COLOR" = 1 ] && printf '\033[?25h' || :
}
trap cleanup EXIT
trap 'exit 130' INT TERM

info() { printf '  %s•%s %s\n' "$BLU" "$R" "$*"; }
ok()   { printf '  %s✔%s %s\n' "$GRN" "$R" "$*"; }
warn() { printf '  %s!%s %s\n' "$YLW" "$R" "$*" >&2; }
die()  { printf '\n  %s✘ %s%s\n\n' "$RED$B" "$*" "$R" >&2; exit 1; }

STEP=0
step() {
    STEP=$((STEP + 1))
    printf '\n%s%s[%d/%d]%s %s%s%s\n' "$B" "$MAG" "$STEP" "$STEPS" "$R" "$B" "$*" "$R"
}

mktemp_file() {
    f=$(mktemp "${TMPDIR:-/tmp}/flint-install.XXXXXX")
    TMPFILES="$TMPFILES $f"
    printf '%s' "$f"
}

ask() {
    if [ "$ASSUME_YES" = 1 ] || [ "$HAVE_TTY" = 0 ]; then
        REPLY=$2
        return
    fi
    printf '  %s?%s %s %s[%s]%s ' "$CYN" "$R" "$1" "$D" "$2" "$R" >/dev/tty
    IFS= read -r REPLY </dev/tty || REPLY=
    [ -n "$REPLY" ] || REPLY=$2
}

confirm() {
    ask "$1" "$2"
    case $REPLY in [yY]*) return 0 ;; *) return 1 ;; esac
}

banner() {
    printf '\n'
    printf '%s   ███████╗██╗     ██╗███╗   ██╗████████╗%s\n' "$MAG" "$R"
    printf '%s   ██╔════╝██║     ██║████╗  ██║╚══██╔══╝%s   %sa simple terminal%s\n' "$MAG" "$R" "$B" "$R"
    printf '%s   █████╗  ██║     ██║██╔██╗ ██║   ██║   %s   %szig · x11 + wayland · sixel + kitty images%s\n' "$BLU" "$R" "$D" "$R"
    printf '%s   ██╔══╝  ██║     ██║██║╚██╗██║   ██║   %s   %sv%s%s\n' "$BLU" "$R" "$D" "$FLINT_VERSION" "$R"
    printf '%s   ██║     ███████╗██║██║ ╚████║   ██║   %s\n' "$CYN" "$R"
    printf '%s   ╚═╝     ╚══════╝╚═╝╚═╝  ╚═══╝   ╚═╝   %s\n' "$CYN" "$R"
}

usage() {
    cat <<EOF
Usage: ./install.sh [options]
       curl -fsSL https://raw.githubusercontent.com/Abiin-kun/flint/main/install.sh | sh -s -- [options]

Builds flint with Zig, installs it and helps you create ~/.config/flint/config.
When run outside a source checkout, the source is downloaded to
$REMOTE_DIR first.

Options:
  --prefix DIR      install prefix (default: /usr/local)
  --user            install into ~/.local, no root needed
  --no-wayland      build without the native Wayland backend
  --zig PATH        use this zig binary
  --config SOURCE   xresources | xrdb | example | skip | /path/to/file
                    (default: ask)
  --config-only     only run the config setup
  -y, --yes         never ask, use defaults
  --uninstall       remove an installed flint
  -h, --help        show this help
EOF
}

pick_sudo() {
    d=$PREFIX
    while [ ! -d "$d" ]; do d=$(dirname "$d"); done
    if [ -w "$d" ] && { [ ! -d "$BINDIR" ] || [ -w "$BINDIR" ]; }; then
        SUDO=
    elif [ "$(id -u)" = 0 ]; then
        SUDO=
    elif command -v sudo >/dev/null 2>&1; then
        SUDO=sudo
    elif command -v doas >/dev/null 2>&1; then
        SUDO=doas
    else
        die "$PREFIX is not writable and neither sudo nor doas exist (try --user)"
    fi
}

spin() {
    msg=$1
    shift
    if [ "$COLOR" = 0 ]; then
        info "$msg"
        "$@" >>"$LOG" 2>&1
        return
    fi
    "$@" >>"$LOG" 2>&1 &
    pid=$!
    n=0
    printf '\033[?25l'
    while kill -0 "$pid" 2>/dev/null; do
        case $((n % 10)) in
            0) f=⠋ ;; 1) f=⠙ ;; 2) f=⠹ ;; 3) f=⠸ ;; 4) f=⠼ ;;
            5) f=⠴ ;; 6) f=⠦ ;; 7) f=⠧ ;; 8) f=⠇ ;; *) f=⠏ ;;
        esac
        printf '\r  %s%s%s %s %s(%ds)%s ' "$CYN" "$f" "$R" "$msg" "$D" $((n / 10)) "$R"
        n=$((n + 1))
        sleep 0.1
    done
    printf '\r\033[K\033[?25h'
    wait "$pid"
}

zig_ok() {
    v=$("$1" version 2>/dev/null) || return 1
    major=${v%%.*}
    rest=${v#*.}
    minor=${rest%%.*}
    case $major$minor in *[!0-9]*|'') return 1 ;; esac
    [ "$major" -gt 0 ] || [ "$minor" -ge "$ZIG_MIN_MINOR" ]
}

fetch() {
    if command -v curl >/dev/null 2>&1; then
        if [ "$COLOR" = 1 ]; then curl -fL --progress-bar -o "$2" "$1"; else curl -fsSL -o "$2" "$1"; fi
    elif command -v wget >/dev/null 2>&1; then
        wget -q -O "$2" "$1"
    else
        die "need curl or wget to download Zig"
    fi
}

download_zig() {
    case $(uname -m) in
        x86_64|amd64) arch=x86_64 ;;
        aarch64|arm64) arch=aarch64 ;;
        armv7l|armv7*) arch=arm ;;
        riscv64) arch=riscv64 ;;
        i686|i386) arch=x86 ;;
        *) die "no prebuilt Zig for $(uname -m); install Zig $ZIG_VERSION yourself" ;;
    esac
    name=zig-$arch-linux-$ZIG_VERSION
    if [ -x "$CACHE_DIR/$name/zig" ]; then
        ZIG=$CACHE_DIR/$name/zig
        return
    fi
    mkdir -p "$CACHE_DIR"
    tarball=$CACHE_DIR/$name.tar.xz
    info "downloading ${B}$name${R} from ziglang.org"
    fetch "https://ziglang.org/download/$ZIG_VERSION/$name.tar.xz" "$tarball"

    if command -v python3 >/dev/null 2>&1 && command -v sha256sum >/dev/null 2>&1; then
        idx=$(mktemp_file)
        fetch "https://ziglang.org/download/index.json" "$idx" 2>/dev/null || :
        want=$(python3 -I -c 'import json,sys
try: print(json.load(open(sys.argv[1]))[sys.argv[2]][sys.argv[3]]["shasum"])
except Exception: pass' "$idx" "$ZIG_VERSION" "$arch-linux" 2>/dev/null || :)
        if [ -n "$want" ]; then
            have=$(sha256sum "$tarball" | cut -d' ' -f1)
            if [ "$have" != "$want" ]; then
                rm -f "$tarball"
                die "checksum mismatch for $name (expected $want, got $have)"
            fi
            ok "checksum verified"
        else
            warn "could not fetch checksums, skipping verification"
        fi
    else
        warn "python3/sha256sum missing, skipping checksum verification"
    fi

    tar -xJf "$tarball" -C "$CACHE_DIR" || die "failed to extract $tarball (is xz installed?)"
    rm -f "$tarball"
    ZIG=$CACHE_DIR/$name/zig
}

find_zig() {
    if [ -n "$ZIG" ]; then
        zig_ok "$ZIG" || die "$ZIG is not Zig 0.$ZIG_MIN_MINOR or newer"
    elif command -v zig >/dev/null 2>&1 && zig_ok zig; then
        ZIG=$(command -v zig)
    else
        for z in "$CACHE_DIR"/zig-*-linux-"$ZIG_VERSION"/zig; do
            if [ -x "$z" ] && zig_ok "$z"; then ZIG=$z; break; fi
        done
    fi
    if [ -z "$ZIG" ]; then
        if command -v zig >/dev/null 2>&1; then
            warn "found zig $(zig version 2>/dev/null), but flint needs 0.$ZIG_MIN_MINOR+"
        else
            warn "zig is not installed"
        fi
        confirm "Download Zig $ZIG_VERSION into $CACHE_DIR?" y || die "Zig 0.$ZIG_MIN_MINOR+ is required"
        download_zig
    fi
    ok "zig $("$ZIG" version) ${D}($ZIG)${R}"
}

pkg_hint() {
    if command -v xbps-install >/dev/null 2>&1; then
        echo "xbps-install -S pkg-config libX11-devel libXrender-devel libXft-devel fontconfig-devel freetype-devel harfbuzz-devel gd-devel zlib-devel ncurses wayland-devel wayland-protocols libxkbcommon-devel cairo-devel libnotify"
    elif command -v apt-get >/dev/null 2>&1; then
        echo "apt-get install -y pkg-config libx11-dev libxrender-dev libxft-dev libfontconfig-dev libfreetype-dev libharfbuzz-dev libgd-dev zlib1g-dev ncurses-bin libwayland-dev wayland-protocols libxkbcommon-dev libcairo2-dev libnotify-bin"
    elif command -v pacman >/dev/null 2>&1; then
        echo "pacman -S --needed pkgconf libx11 libxrender libxft fontconfig freetype2 harfbuzz gd zlib ncurses wayland wayland-protocols libxkbcommon cairo libnotify"
    elif command -v dnf >/dev/null 2>&1; then
        echo "dnf install -y pkgconf-pkg-config libX11-devel libXrender-devel libXft-devel fontconfig-devel freetype-devel harfbuzz-devel gd-devel zlib-devel ncurses wayland-devel wayland-protocols-devel libxkbcommon-devel cairo-devel libnotify"
    elif command -v zypper >/dev/null 2>&1; then
        echo "zypper install -y pkg-config libX11-devel libXrender-devel libXft-devel fontconfig-devel freetype2-devel harfbuzz-devel gd-devel zlib-devel ncurses-utils wayland-devel wayland-protocols-devel libxkbcommon-devel cairo-devel libnotify-tools"
    elif command -v apk >/dev/null 2>&1; then
        echo "apk add pkgconf libx11-dev libxrender-dev libxft-dev fontconfig-dev freetype-dev harfbuzz-dev gd-dev zlib-dev ncurses wayland-dev wayland-protocols libxkbcommon-dev cairo-dev libnotify"
    fi
}

checklibs() {
    for lib in "$@"; do
        if pkg-config --exists "$lib"; then
            printf '  %s✔%s %-18s %s%s%s\n' "$GRN" "$R" "$lib" "$D" "$(pkg-config --modversion "$lib")" "$R"
        else
            printf '  %s✘%s %-18s %smissing%s\n' "$RED" "$R" "$lib" "$RED" "$R"
            missing="$missing $lib"
        fi
    done
}

offer_install() {
    hint=$(pkg_hint)
    [ -n "$hint" ] || return 1
    printf '\n  install with: %s%s%s\n' "$B" "$hint" "$R"
    [ "$ASSUME_YES" = 0 ] && confirm "Run that now (with sudo)?" y || return 1
    if [ "$(id -u)" = 0 ]; then sh -c "$hint"; else sudo sh -c "$hint"; fi
}

check_deps() {
    command -v pkg-config >/dev/null 2>&1 || { offer_install && check_deps && return; die "pkg-config is required"; }

    missing=
    checklibs x11 xrender xft fontconfig freetype2 harfbuzz gdlib zlib
    core_missing=$missing

    if [ "$WAYLAND" = 1 ]; then
        missing=
        checklibs wayland-client wayland-cursor wayland-protocols xkbcommon cairo
        command -v wayland-scanner >/dev/null 2>&1 || missing="$missing wayland-scanner"
        wl_missing=$missing
    else
        wl_missing=
        info "native Wayland backend disabled (--no-wayland)"
    fi

    command -v tic >/dev/null 2>&1 || warn "tic not found: the flint-256color terminfo entry won't be installed (ncurses)"
    command -v notify-send >/dev/null 2>&1 || warn "notify-send not found: desktop notifications won't show (libnotify)"
    [ -z "$core_missing$wl_missing" ] && return

    printf '\n  missing:%s%s%s\n' "$RED" "$core_missing$wl_missing" "$R"
    if offer_install; then
        check_deps
        return
    fi
    [ -n "$core_missing" ] && die "install the missing libraries and run ./install.sh again"
    if [ "$ASSUME_YES" = 1 ] || confirm "Build without native Wayland support (X11 and XWayland only)?" y; then
        WAYLAND=0
        warn "building without the native Wayland backend"
    else
        die "install the missing Wayland libraries or use --no-wayland"
    fi
}

build() {
    cd "$SRC_DIR"
    for d in zig-out .zig-cache; do
        if [ -e "$d" ] && [ ! -w "$d" ]; then
            die "$SRC_DIR/$d is not writable (left over from 'sudo make'?). Remove it: sudo rm -rf $SRC_DIR/$d"
        fi
    done
    mkdir -p "$CACHE_DIR"
    : >"$LOG"
    if [ "$WAYLAND" = 1 ]; then wlflag=-Dwayland=true; else wlflag=-Dwayland=false; fi
    if ! spin "compiling flint (ReleaseFast)" "$ZIG" build -Doptimize=ReleaseFast "-Dicon=$ICON" "$wlflag"; then
        printf '\n%s--- last lines of %s ---%s\n' "$D" "$LOG" "$R" >&2
        tail -n 25 "$LOG" >&2
        die "build failed"
    fi
    size=$(du -h zig-out/bin/flint | cut -f1)
    ok "built zig-out/bin/flint ${D}($size)${R}"
}

install_files() {
    cd "$SRC_DIR"
    pick_sudo
    [ -n "$SUDO" ] && info "installing to ${B}$PREFIX${R} with $SUDO"
    $SUDO mkdir -p "$BINDIR" "$MANDIR/man1" "$SHAREDIR/pixmaps" "$SHAREDIR/applications" "$SHAREDIR/flint"
    $SUDO install -m 755 zig-out/bin/flint scripts/flint-copyout scripts/flint-urlhandler "$BINDIR/"
    ok "binaries     ${D}$BINDIR/{flint,flint-copyout,flint-urlhandler}${R}"
    sed "s/VERSION/$FLINT_VERSION/g" data/flint.1 | $SUDO tee "$MANDIR/man1/flint.1" >/dev/null
    $SUDO chmod 644 "$MANDIR/man1/flint.1"
    ok "man page     ${D}$MANDIR/man1/flint.1${R}"
    $SUDO install -m 644 data/flint.png "$ICON"
    $SUDO install -m 644 data/flint.desktop "$SHAREDIR/applications/flint.desktop"
    $SUDO install -m 644 config.example "$SHAREDIR/flint/config.example"
    ok "icon, desktop entry, config.example"

    if command -v tic >/dev/null 2>&1; then
        if [ "$USER_INSTALL" = 1 ] || { [ -z "$SUDO" ] && [ "$(id -u)" != 0 ]; }; then
            tic -sx -o "$HOME/.terminfo" data/flint.info >/dev/null 2>&1 && ok "terminfo     ${D}~/.terminfo${R}" || warn "tic failed"
        else
            $SUDO tic -sx data/flint.info >/dev/null 2>&1 && ok "terminfo     ${D}system${R}" || warn "tic failed"
        fi
    fi

    case ":$PATH:" in
        *":$BINDIR:"*) ;;
        *) warn "$BINDIR is not in your PATH" ;;
    esac
}

uninstall() {
    pick_sudo
    for f in "$BINDIR/flint" "$BINDIR/flint-copyout" "$BINDIR/flint-urlhandler" \
        "$MANDIR/man1/flint.1" "$ICON" "$SHAREDIR/applications/flint.desktop"; do
        if [ -e "$f" ]; then $SUDO rm -f "$f" && ok "removed $f"; fi
    done
    [ -d "$SHAREDIR/flint" ] && $SUDO rm -rf "$SHAREDIR/flint" && ok "removed $SHAREDIR/flint"
    if [ -e "$CONFIG_FILE" ] && confirm "Also delete your config $CONFIG_FILE?" n; then
        rm -f "$CONFIG_FILE" && ok "removed $CONFIG_FILE"
    fi
    if [ -d "$CACHE_DIR" ] && confirm "Delete downloaded Zig and build logs in $CACHE_DIR?" n; then
        rm -rf "$CACHE_DIR" && ok "removed $CACHE_DIR"
    fi
}

convert_config() {
    awk -v src="$2" -v share="$SHAREDIR" -v date="$(date '+%Y-%m-%d %H:%M')" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    BEGIN {
        known = " font font2 fontalt0 foreground background cursorColor cursor reverseCursor reverse-cursor termname shell borderpx bellvolume ximspot_update_interval blinktimeout tabspaces cursorshape cursorthickness alpha cwscale chscale "
    }
    {
        t = trim($0)
        if (t == "") next
        if (t ~ /^#define[ \t]/) { defs[++nd] = t; next }
        if (t ~ /^[!#;]/) next
        i = index(t, ":"); j = index(t, "=")
        if (i == 0 || (j > 0 && j < i)) i = j
        if (i == 0) next
        key = trim(substr(t, 1, i - 1)); val = trim(substr(t, i + 1))
        if (key ~ /^(flint|Flint)\./) key = substr(key, 7)
        else if (key ~ /^(st|St)\./) key = substr(key, 4)
        else if (key ~ /^\*\./) key = substr(key, 3)
        else if (key ~ /^\*/) key = substr(key, 2)
        else if (key ~ /\./) next
        if (key !~ /^color([0-9]|[1-9][0-9]|1[0-9][0-9]|2[0-4][0-9]|25[0-5])$/ && index(known, " " key " ") == 0) next
        if (!(key in seen)) order[++n] = key
        seen[key] = val
    }
    END {
        print "! flint config, generated by install.sh from " src " (" date ")"
        print "! Reload a running flint with: kill -USR1 $(pidof flint)"
        print "! All keys: " share "/flint/config.example"
        if (nd) { print ""; for (k = 1; k <= nd; k++) print defs[k] }
        print ""
        for (k = 1; k <= n; k++) printf "%-14s %s\n", order[k] ":", seen[order[k]]
        if (n == 0) exit 3
    }' "$1"
}

preview_config() {
    awk -v color="$COLOR" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function hexval(h,   i, v) { h = tolower(h); v = 0; for (i = 1; i <= length(h); i++) v = v * 16 + index("0123456789abcdef", substr(h, i, 1)) - 1; return v }
    function rgb(c,   h) {
        if (c in def) c = def[c]
        if (c !~ /^#[0-9a-fA-F]+$/) return ""
        h = substr(c, 2)
        if (length(h) == 3) h = substr(h,1,1) substr(h,1,1) substr(h,2,1) substr(h,2,1) substr(h,3,1) substr(h,3,1)
        if (length(h) != 6) return ""
        return hexval(substr(h, 1, 2)) ";" hexval(substr(h, 3, 2)) ";" hexval(substr(h, 5, 2))
    }
    function sw(key,   c) {
        c = rgb(v[key])
        if (c == "" || !color) return "  ··  "
        return "\033[48;2;" c "m      \033[0m"
    }
    /^#define[ \t]/ { split($0, a, /[ \t]+/); def[a[2]] = (a[3] in def) ? def[a[3]] : a[3]; next }
    /^[ \t]*[!#;]/ { next }
    {
        t = trim($0); i = index(t, ":"); j = index(t, "=")
        if (i == 0 || (j > 0 && j < i)) i = j
        if (i == 0) next
        k = trim(substr(t, 1, i - 1)); val = trim(substr(t, i + 1))
        if (val in def) val = def[val]
        v[k] = val
    }
    END {
        printf "\n    font     %s\n", ("font" in v) ? v["font"] : "(default)"
        printf "    borderpx %s   alpha %s\n\n", ("borderpx" in v) ? v["borderpx"] : "-", ("alpha" in v) ? v["alpha"] : "-"
        line = "    "; for (i = 0; i < 8; i++) line = line sw("color" i); print line
        line = "    "; for (i = 8; i < 16; i++) line = line sw("color" i); print line
        fg = rgb(v["foreground"]); bg = rgb(v["background"]); cu = rgb(v["cursorColor"])
        if (color && fg != "" && bg != "") {
            printf "\n    \033[38;2;%s;48;2;%sm  ~ $ echo hello from flint", fg, bg
            if (cu != "") printf "\033[48;2;%sm \033[48;2;%sm", cu, bg
            printf "       \033[0m\n"
        }
        print ""
    }' "$1"
}

choose_config_source() {
    have_xres=0; have_xrdb=0
    [ -f "$HOME/.Xresources" ] && have_xres=1
    if command -v xrdb >/dev/null 2>&1 && [ -n "${DISPLAY:-}" ] && xrdb -query 2>/dev/null | grep -qE '^((flint|Flint|st|St)\.|\*\.?)(color[0-9]|foreground|background|font)'; then
        have_xrdb=1
    fi
    if [ "$CONFIG_MODE" != ask ]; then
        SRC_KIND=$CONFIG_MODE
        return
    fi
    if [ "$ASSUME_YES" = 1 ] || [ "$HAVE_TTY" = 0 ]; then
        if [ "$have_xres" = 1 ]; then SRC_KIND=xresources; else SRC_KIND=example; fi
        return
    fi
    printf '  Where should your colors and font come from?\n\n'
    n=0; MENU=
    if [ "$have_xres" = 1 ]; then n=$((n + 1)); MENU="$MENU xresources"; printf '    %s%d)%s convert %s~/.Xresources%s\n' "$B" $n "$R" "$CYN" "$R"; fi
    if [ "$have_xrdb" = 1 ]; then n=$((n + 1)); MENU="$MENU xrdb"; printf '    %s%d)%s import the X resources loaded right now %s(xrdb -query)%s\n' "$B" $n "$R" "$D" "$R"; fi
    n=$((n + 1)); MENU="$MENU example"; printf '    %s%d)%s bundled example %s(purple neon)%s\n' "$B" $n "$R" "$D" "$R"
    n=$((n + 1)); MENU="$MENU file"; printf '    %s%d)%s my own file %s(Xresources or flint config)%s\n' "$B" $n "$R" "$D" "$R"
    n=$((n + 1)); MENU="$MENU skip"; printf '    %s%d)%s skip, use built-in defaults\n\n' "$B" $n "$R"
    while :; do
        ask "Choose 1-$n" 1
        case $REPLY in *[!0-9]*|'') continue ;; esac
        if [ "$REPLY" -ge 1 ] && [ "$REPLY" -le "$n" ]; then
            set -- $MENU
            shift $((REPLY - 1))
            SRC_KIND=$1
            break
        fi
    done
    if [ "$SRC_KIND" = file ]; then
        while :; do
            ask "Path to your file" "$HOME/.Xresources"
            case $REPLY in
                "~") f=$HOME ;;
                "~/"*) f=$HOME/${REPLY#"~/"} ;;
                *) f=$REPLY ;;
            esac
            [ -f "$f" ] && { SRC_KIND=$f; break; }
            warn "no such file: $f"
        done
    fi
}

setup_config() {
    choose_config_source
    [ "$SRC_KIND" = skip ] && { info "skipped, flint will use its built-in defaults"; return; }

    out=$(mktemp_file)
    case $SRC_KIND in
        example)
            cp "$(example_file)" "$out"
            label="bundled example" ;;
        xresources)
            [ -f "$HOME/.Xresources" ] || die "~/.Xresources not found"
            convert_config "$HOME/.Xresources" "~/.Xresources" >"$out" || die "no flint settings found in ~/.Xresources"
            label="~/.Xresources" ;;
        xrdb)
            raw=$(mktemp_file)
            xrdb -query >"$raw" 2>/dev/null || die "xrdb -query failed (is X running?)"
            convert_config "$raw" "xrdb -query" >"$out" || die "no flint settings found in the loaded X resources"
            label="xrdb -query" ;;
        *)
            [ -f "$SRC_KIND" ] || die "config source not found: $SRC_KIND"
            convert_config "$SRC_KIND" "$SRC_KIND" >"$out" || die "no flint settings found in $SRC_KIND"
            label=$SRC_KIND ;;
    esac

    printf '\n  preview of %s%s%s:\n' "$B" "$label" "$R"
    preview_config "$out"

    if [ -f "$CONFIG_FILE" ]; then
        if cmp -s "$out" "$CONFIG_FILE"; then
            ok "your config is already identical, nothing to do"
            return
        fi
        confirm "Replace your existing $CONFIG_FILE? (a backup is kept)" n || { info "kept your existing config"; return; }
        backup=$CONFIG_FILE.bak.$(date +%Y%m%d-%H%M%S)
        cp "$CONFIG_FILE" "$backup"
        ok "backup       ${D}$backup${R}"
    else
        confirm "Write this to $CONFIG_FILE?" y || { info "not written"; return; }
    fi
    mkdir -p "$CONFIG_DIR"
    cp "$out" "$CONFIG_FILE"
    chmod 644 "$CONFIG_FILE"
    ok "config       ${D}$CONFIG_FILE${R}"

    if [ "$ASSUME_YES" = 0 ] && [ "$HAVE_TTY" = 1 ] && command -v pidof >/dev/null 2>&1 &&
        pids=$(pidof flint 2>/dev/null) && [ -n "$pids" ]; then
        if confirm "Reload running flint windows now?" n; then
            kill -USR1 $pids 2>/dev/null && ok "reloaded $(echo $pids | wc -w) window(s)"
        fi
    fi
}

movaside() {
    [ -e "$1" ] || return 0
    old=$1.old.$(date +%Y%m%d-%H%M%S)
    mv "$1" "$old"
    warn "kept the previous copy as $old"
}

fetch_source() {
    if [ -n "$SRC_DIR" ]; then
        ok "source       ${D}$SRC_DIR${R}"
        return
    fi
    SRC_DIR=$REMOTE_DIR
    mkdir -p "$(dirname "$SRC_DIR")" "$CACHE_DIR"

    if [ "${FLINT_FETCH:-}" != tarball ] && command -v git >/dev/null 2>&1; then
        if [ -d "$SRC_DIR/.git" ]; then
            if spin "updating $SRC_DIR" git -C "$SRC_DIR" pull --ff-only -q; then
                ok "updated      ${D}$SRC_DIR${R}"
            else
                warn "could not update $SRC_DIR (local changes?), building it as it is"
            fi
        else
            movaside "$SRC_DIR"
            spin "cloning $FLINT_REPO" git clone -q --depth 1 -b "$FLINT_REF" "$FLINT_REPO" "$SRC_DIR" ||
                die "git clone of $FLINT_REPO failed (see $LOG)"
            ok "cloned       ${D}$SRC_DIR${R}"
        fi
    else
        tmp=$(mktemp -d "${TMPDIR:-/tmp}/flint-src.XXXXXX")
        info "downloading ${B}$FLINT_REPO${R} ($FLINT_REF)"
        fetch "$FLINT_REPO/archive/refs/heads/$FLINT_REF.tar.gz" "$tmp/src.tar.gz" || { rm -rf "$tmp"; die "download failed"; }
        tar -xzf "$tmp/src.tar.gz" -C "$tmp" || { rm -rf "$tmp"; die "could not unpack the source"; }
        top=$(find "$tmp" -mindepth 1 -maxdepth 1 -type d | head -n 1)
        [ -n "$top" ] && [ -f "$top/build.zig" ] || { rm -rf "$tmp"; die "the download does not look like flint"; }
        movaside "$SRC_DIR"
        mv "$top" "$SRC_DIR"
        rm -rf "$tmp"
        ok "downloaded   ${D}$SRC_DIR${R}"
    fi
    [ -f "$SRC_DIR/build.zig" ] || die "no flint source in $SRC_DIR"
}

example_file() {
    if [ -n "$SRC_DIR" ] && [ -f "$SRC_DIR/config.example" ]; then
        printf '%s' "$SRC_DIR/config.example"
    elif [ -f "$SHAREDIR/flint/config.example" ]; then
        printf '%s' "$SHAREDIR/flint/config.example"
    else
        fetch_source >&2
        printf '%s' "$SRC_DIR/config.example"
    fi
}

summary() {
    printf '\n%s%s  ✨ flint is installed%s\n\n' "$B" "$GRN" "$R"
    printf '    run            %sflint%s\n' "$B" "$R"
    printf '    config         %s\n' "$CONFIG_FILE"
    printf '    reload config  %skill -USR1 $(pidof flint)%s\n' "$B" "$R"
    printf '    keybindings    %s/src/config.zig %s(rebuild: sh %s/install.sh)%s\n' "$SRC_DIR" "$D" "$SRC_DIR" "$R"
    printf '    show an image  %schafa pic.png%s  or  %simg2sixel pic.png%s\n' "$B" "$R" "$B" "$R"
    printf '    backend        %sFLINT_BACKEND=x11%s or %swayland%s (default: Wayland when available)\n' "$B" "$R" "$B" "$R"
    printf '    uninstall      %ssh %s/install.sh --uninstall%s\n\n' "$B" "$SRC_DIR" "$R"
}

main() {
    while [ $# -gt 0 ]; do
        case $1 in
            --prefix) [ $# -ge 2 ] || die "--prefix needs a directory"; PREFIX=$2; shift ;;
            --prefix=*) PREFIX=${1#*=} ;;
            --user) USER_INSTALL=1; PREFIX=$HOME/.local ;;
            --no-wayland) WAYLAND=0 ;;
            --zig) [ $# -ge 2 ] || die "--zig needs a path"; ZIG=$2; shift ;;
            --zig=*) ZIG=${1#*=} ;;
            --config) [ $# -ge 2 ] || die "--config needs a value"; CONFIG_MODE=$2; shift ;;
            --config=*) CONFIG_MODE=${1#*=} ;;
            --config-only) ACTION=config ;;
            -y|--yes) ASSUME_YES=1 ;;
            --uninstall) ACTION=uninstall ;;
            -h|--help) usage; exit 0 ;;
            *) usage >&2; die "unknown option: $1" ;;
        esac
        shift
    done

    BINDIR=$PREFIX/bin
    MANDIR=$PREFIX/share/man
    SHAREDIR=$PREFIX/share
    ICON=$SHAREDIR/pixmaps/flint.png

    if [ "$(id -u)" = 0 ] && [ -n "${SUDO_USER:-}" ]; then
        warn "you ran this with sudo; the config would end up in /root and the build would be owned by root"
        warn "run it as your normal user, it asks for sudo only when installing"
        confirm "Continue anyway?" n || exit 1
    fi

    banner
    case $ACTION in
        uninstall)
            STEPS=1
            step "Uninstalling flint from $PREFIX"
            uninstall
            printf '\n'
            ;;
        config)
            STEPS=1
            step "Config file"
            setup_config
            printf '\n'
            ;;
        install)
            STEPS=6
            step "Getting the source"
            mkdir -p "$CACHE_DIR"
            fetch_source
            step "Checking for Zig"
            find_zig
            step "Checking libraries"
            check_deps
            step "Building"
            build
            step "Installing to $PREFIX"
            install_files
            step "Config file"
            setup_config
            summary
            ;;
    esac
}

main "$@"
