<div align="center">

<img src="data/flint.png" width="72" alt="flint icon">

# flint

**A small, fast terminal for Wayland and X11, written in Zig.**

Images, ligatures, notifications and a live-reloading config in about 10 MB of memory.

[![Zig 0.17](https://img.shields.io/badge/zig-0.17-f7a41d?logo=zig&logoColor=white)](https://ziglang.org/download/)
[![Wayland + X11](https://img.shields.io/badge/wayland%20%2B%20x11-native-7c3aed)](#wayland-and-x11)
[![Images](https://img.shields.io/badge/images-kitty%20%2B%20sixel-00f0ff)](#images)
[![License: MIT](https://img.shields.io/badge/license-MIT-00ffaa)](LICENSE)

<br>

<img src="assets/screenshot.png" width="820" alt="flint showing ligatures, true color and an image drawn with the kitty graphics protocol">

</div>

<br>

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/Abiin-kun/flint/main/install.sh | sh
```

or with wget:

```sh
wget -qO- https://raw.githubusercontent.com/Abiin-kun/flint/main/install.sh | sh
```

The installer fetches the source, offers to download Zig 0.17 and install missing
libraries (Void, Debian/Ubuntu, Arch, Fedora, openSUSE, Alpine), builds, installs,
and turns your `.Xresources` into a flint config. Run it again to update.

| Option | |
| --- | --- |
| `sh -s -- --user` | install into `~/.local`, no root needed |
| `sh -s -- --no-wayland` | X11 only, fewer dependencies |
| `sh -s -- --config ~/.Xresources` | pick the config source without asking |
| `sh -s -- --uninstall` | remove flint |

<details>
<summary><b>Build from source</b></summary>

<br>

```sh
git clone https://github.com/Abiin-kun/flint && cd flint
./install.sh
```

Or by hand, with **Zig 0.17** and the development packages for x11, xext, xrender,
fontconfig, freetype2, harfbuzz, libpng and zlib, plus wayland-client, wayland-cursor,
wayland-protocols and xkbcommon for the Wayland backend:

```sh
make && sudo make install                       # or
zig build -Doptimize=ReleaseFast                # binary in zig-out/bin/flint
zig build -Doptimize=ReleaseFast -Dwayland=false  # X11 only
```

`zig build` without `-Doptimize` gives a debug build with runtime safety checks.

</details>

## Features

**Native on Wayland and X11.** One binary that talks to your Wayland compositor
directly and falls back to X11 when there's no Wayland session.

**Images right in the terminal.** Both the kitty graphics protocol and sixel are
supported, so `chafa`, `timg`, `yazi` and `ranger` previews just work. Images scroll
with your output and can sit above or below the text.

**Text that looks right.** Ligatures through HarfBuzz, automatic font fallback,
wide CJK characters, real italics, and box-drawing characters that line up to the
pixel no matter which font you use.

**Every key combination.** The kitty keyboard protocol ("disambiguate escape codes")
lets programs that ask for it tell `ctrl+shift+h` from `ctrl+h`, `ctrl+i` from `tab`
and `ctrl+enter` from `enter`.

**Notifications.** A long build or test run can ping your desktop when it finishes
with a single escape sequence.

**One config file.** Familiar Xresources-style syntax with variables, applied to
every open window the moment you reload it.

**Light on resources.** Around 10 MB of memory, no CPU while idle, and only the
lines that changed get redrawn.

Plus smooth scrolling, 24-bit color, scrollback, transparency, zoom, URL picking,
bracketed paste and mouse reporting.

## Configuration

flint reads `~/.config/flint/config` (or `$XDG_CONFIG_HOME/flint/config`).
After editing, reload every open window with:

```sh
kill -USR1 $(pidof flint)
```

The syntax is Xresources-like, so an existing `.Xresources` mostly works as is:

```
font:        Fira Code:style:medium:pixelsize=15
borderpx:    20
alpha:       0.95

#define bg   #0d0518
background:  bg
foreground:  #e2d9f3
cursorColor: #00f0ff
color0:      bg
color1:      #ff557f

! on, off or unfocused
notify:      on
```

Every key is documented in [`config.example`](config.example). Keybindings and
compile-time defaults live in [`src/config.zig`](src/config.zig); rerun the installer
after changing them.

## Keybindings

<details>
<summary><b>Show all keybindings</b></summary>

<br>

| Keys | Action |
| --- | --- |
| <kbd>ctrl</kbd>+<kbd>shift</kbd>+<kbd>c</kbd> / <kbd>v</kbd> | copy / paste clipboard |
| <kbd>shift</kbd>+<kbd>insert</kbd> | paste clipboard |
| select / middle or right click | copy / paste primary selection |
| <kbd>alt</kbd>+<kbd>k</kbd> / <kbd>j</kbd>, <kbd>alt</kbd>+<kbd>↑</kbd> / <kbd>↓</kbd> | scroll up / down one line |
| <kbd>alt</kbd>+<kbd>u</kbd> / <kbd>d</kbd>, <kbd>shift</kbd>+<kbd>pgup</kbd> / <kbd>pgdn</kbd> | scroll up / down a page |
| mouse wheel | scroll |
| <kbd>alt</kbd>+<kbd>,</kbd> / <kbd>.</kbd> / <kbd>g</kbd> | zoom in / out / reset |
| <kbd>super</kbd>+wheel, <kbd>super</kbd>+<kbd>shift</kbd>+<kbd>k</kbd> / <kbd>j</kbd> | zoom in / out |
| <kbd>alt</kbd>+<kbd>s</kbd> / <kbd>a</kbd> / <kbd>m</kbd> | more transparent / less transparent / opaque |
| <kbd>alt</kbd>+<kbd>l</kbd> | open a URL from the screen (dmenu) |
| <kbd>alt</kbd>+<kbd>y</kbd> | copy a URL from the screen (dmenu) |
| <kbd>alt</kbd>+<kbd>o</kbd> | copy a command's output (dmenu) |
| <kbd>ctrl</kbd>+<kbd>shift</kbd>+<kbd>u</kbd> | type a unicode codepoint (dmenu) |
| <kbd>super</kbd>+<kbd>shift</kbd>+<kbd>enter</kbd> | new window in the same directory |

</details>

## Wayland and X11

flint runs natively on Wayland when `WAYLAND_DISPLAY` is set and on X11 otherwise.
Force one with `FLINT_BACKEND=wayland` or `FLINT_BACKEND=x11`. The Wayland backend
supports the clipboard and primary selection, server-side decorations, key repeat
and compose/dead keys.

## Images

Anything that speaks the kitty graphics protocol or sixel works:

```sh
chafa picture.png        # or timg, kitten icat, img2sixel, yazi, ranger
```

Images scroll with the text, go into the scrollback, and disappear on `clear`.

## Notifications

```sh
printf '\e]9;build finished\a'                    # OSC 9
printf '\e]777;notify;make;0 errors, 0 warnings\a' # OSC 777
```

Delivered through `notify-send`; set `notify: unfocused` to only get them while
flint is in the background.

## Terminfo

`TERM` is `flint-256color`. The installer adds the entry from
[`data/flint.info`](data/flint.info); by hand it is `tic -sx data/flint.info`.
If a program or remote host doesn't know it, set `termname: st-256color` in your
config.

## Credits

- [suckless st](https://st.suckless.org/) and its authors, see [LICENSE](LICENSE)
- [siduck](https://github.com/siduck) for the st build this is based on
- [Avi Halachmi](https://github.com/avih) for boxdraw
- [nimaipatel](https://github.com/nimaipatel/st) for live-reload and
  [patch_column](https://github.com/nimaipatel/st/blob/all/patches/7672445bab01cb4e861651dc540566ac22e25812.diff)
- the authors of the st ligatures, scrollback, clipboard, alpha, font2,
  externalpipe, newterm, anygeometry and sync patches

## License

MIT, see [LICENSE](LICENSE).
