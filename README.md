# flint

A small, fast terminal emulator for Wayland and X11, written in Zig.

- native Wayland and X11 backends in one binary
- images: kitty graphics protocol and sixel (chafa, timg, yazi, ranger, img2sixel, ...)
- desktop notifications from programs (OSC 9, 777 and 99)
- plain-text config file with live reload
- ligatures, scrollback, transparency, true color
- pixel-perfect box drawing, block elements and braille

## Install

One line, with curl or wget:

```sh
curl -fsSL https://raw.githubusercontent.com/Abiin-kun/flint/main/install.sh | sh
wget -qO- https://raw.githubusercontent.com/Abiin-kun/flint/main/install.sh | sh
```

Pass options after `sh -s --`, for example a no-root install into `~/.local`:

```sh
curl -fsSL https://raw.githubusercontent.com/Abiin-kun/flint/main/install.sh | sh -s -- --user
```

The installer downloads the source to `~/.local/share/flint/src`, offers to fetch
Zig 0.17 and to install missing libraries (Void, Debian/Ubuntu, Arch, Fedora,
openSUSE, Alpine), builds, installs and helps you create a config from your
`.Xresources`. Running it again updates and rebuilds.

From a clone:

```sh
git clone https://github.com/Abiin-kun/flint && cd flint
./install.sh            # or ./install.sh --help for all options
```

Manual build: you need **Zig 0.17** and the development packages for x11,
xrender, xft, fontconfig, freetype2, harfbuzz, gd and zlib, plus wayland-client,
wayland-cursor, wayland-protocols, xkbcommon and cairo for the Wayland backend
(build without it with `-Dwayland=false` or `./install.sh --no-wayland`).

```sh
make && sudo make install                 # or:
zig build -Doptimize=ReleaseFast          # binary in zig-out/bin/flint
```

`zig build` without `-Doptimize` gives a debug build with runtime safety checks.

## Wayland and X11

flint runs natively on Wayland when `WAYLAND_DISPLAY` is set and on X11
otherwise. Force one with `FLINT_BACKEND=wayland` or `FLINT_BACKEND=x11`.
The Wayland backend supports the clipboard and primary selection, server-side
decorations where the compositor offers them, key repeat and compose/dead keys.

## Config

flint reads `~/.config/flint/config` (or `$XDG_CONFIG_HOME/flint/config`) at
startup. Reload a running flint after editing:

```sh
kill -USR1 $(pidof flint)
```

The syntax is Xresources-like, so an existing `.Xresources` mostly works as is
(`./install.sh --config-only` converts one for you):

```
font:        Fira Code:style:medium:pixelsize=15
borderpx:    20
alpha:       0.9

#define bg   #0d0518
background:  bg
foreground:  #e2d9f3
cursorColor: #00f0ff
color0:      bg
color1:      #ff557f
```

Desktop notifications use `notify-send` by default:

```
! on, off or unfocused
notify:      on
notifycmd:   notify-send
```

See [`config.example`](config.example) for every key. Keybindings and
compile-time defaults live in [`src/config.zig`](src/config.zig); rebuild after
changing them.

## Keybindings

| Keys                         | Action                              |
| ---------------------------- | ----------------------------------- |
| ctrl+shift+c / ctrl+shift+v  | copy / paste clipboard              |
| shift+insert                 | paste clipboard                     |
| select / right click         | copy / paste primary selection      |
| alt+k / alt+j, alt+up / alt+down | scroll up / down one line       |
| alt+u / alt+d, shift+pgup / shift+pgdn | scroll up / down a page   |
| mouse wheel                  | scroll                              |
| alt+, / alt+. / alt+g        | zoom in / out / reset               |
| super+wheel, super+shift+k/j | zoom in / out                       |
| alt+s / alt+a / alt+m        | more / less transparent / opaque    |
| alt+l                        | open a URL from the screen (dmenu)  |
| alt+y                        | copy a URL from the screen (dmenu)  |
| alt+o                        | copy a command's output (dmenu)     |
| ctrl+shift+u                 | enter a unicode codepoint (dmenu)   |
| super+shift+enter            | new window in the same directory    |

## Images

Programs can show images with the kitty graphics protocol (PNG, RGB/RGBA,
zlib compression, file/shared-memory transfer, placement, scaling, z-index and
deletion) or with sixel. Images scroll with the text and are removed by
`clear`. Try `chafa picture.png` or `timg picture.png`.

## Notifications

Programs can raise desktop notifications with OSC 9
(`printf '\e]9;done\a'`), OSC 777 (`printf '\e]777;notify;Title;Body\a'`) or
kitty's OSC 99.

## Terminfo

`TERM` is `flint-256color`; the entry lives in `data/flint.info` and is installed by
`install.sh` (or `tic -sx data/flint.info`). If a program or remote host doesn't know
it, set `termname: st-256color` in your config.

## Credits

flint started as a Zig port of [siduck/st](https://github.com/siduck/st), which
is a build of [suckless st](https://st.suckless.org/). The original C sources
are kept in `legacy-c/`.

- [suckless st](https://st.suckless.org/) and its authors, see [LICENSE](LICENSE)
- [siduck](https://github.com/siduck) for the st build this is based on
- [Avi Halachmi](https://github.com/avih) for boxdraw
- [nimaipatel](https://github.com/nimaipatel/st) for live-reload and
  [patch_column](https://github.com/nimaipatel/st/blob/all/patches/7672445bab01cb4e861651dc540566ac22e25812.diff)
- the authors of the st ligatures, scrollback, clipboard, alpha, font2,
  externalpipe, newterm, anygeometry and sync patches

MIT licensed, see [LICENSE](LICENSE).
