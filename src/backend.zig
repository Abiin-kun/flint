const std = @import("std");
const c = @import("c");
const build_options = @import("build_options");
const flint = @import("flint.zig");
const config = @import("config.zig");
const conffile = @import("conffile.zig");
const render = @import("render.zig");
const x = @import("x.zig");
const wl = if (build_options.wayland) @import("wl.zig") else struct {};

const Arg = flint.Arg;
const Glyph = flint.Glyph;
const Line = flint.Line;

pub const MODE_VISIBLE: u32 = 1 << 0;
pub const MODE_FOCUSED: u32 = 1 << 1;
pub const MODE_APPKEYPAD: u32 = 1 << 2;
pub const MODE_MOUSEBTN: u32 = 1 << 3;
pub const MODE_MOUSEMOTION: u32 = 1 << 4;
pub const MODE_REVERSE: u32 = 1 << 5;
pub const MODE_KBDLOCK: u32 = 1 << 6;
pub const MODE_HIDE: u32 = 1 << 7;
pub const MODE_APPCURSOR: u32 = 1 << 8;
pub const MODE_MOUSESGR: u32 = 1 << 9;
pub const MODE_8BIT: u32 = 1 << 10;
pub const MODE_BLINK: u32 = 1 << 11;
pub const MODE_FBLINK: u32 = 1 << 12;
pub const MODE_FOCUS: u32 = 1 << 13;
pub const MODE_MOUSEX10: u32 = 1 << 14;
pub const MODE_MOUSEMANY: u32 = 1 << 15;
pub const MODE_BRCKTPASTE: u32 = 1 << 16;
pub const MODE_NUMLOCK: u32 = 1 << 17;
pub const MODE_MOUSE: u32 = MODE_MOUSEBTN | MODE_MOUSEMOTION | MODE_MOUSEX10 | MODE_MOUSEMANY;

pub const Shortcut = struct {
    mod: u32,
    keysym: c.KeySym,
    func: flint.ArgFn,
    arg: Arg,
};

pub const MouseShortcut = struct {
    b: u32,
    mask: u32,
    s: []const u8,
};

pub const Key = struct {
    k: c.KeySym,
    mask: u32,
    s: []const u8,
    appkey: i8,
    appcursor: i8,
};

pub const XK_ANY_MOD: u32 = std.math.maxInt(u32);
pub const XK_NO_MOD: u32 = 0;
pub const XK_SWITCH_MOD: u32 = (1 << 13 | 1 << 14);

pub fn shortcut(mod: anytype, keysym: anytype, func: flint.ArgFn, arg: Arg) Shortcut {
    return .{ .mod = @intCast(mod), .keysym = @intCast(keysym), .func = func, .arg = arg };
}

pub fn mousekey(b: anytype, mask: anytype, func: flint.ArgFn, arg: Arg) flint.MouseKey {
    return .{ .b = @intCast(b), .mask = @intCast(mask), .func = func, .arg = arg };
}

pub fn mouseshortcut(b: anytype, mask: anytype, s: []const u8) MouseShortcut {
    return .{ .b = @intCast(b), .mask = @intCast(mask), .s = s };
}

pub fn key(k: anytype, mask: anytype, s: []const u8, appkey: i8, appcursor: i8) Key {
    return .{ .k = @intCast(k), .mask = @intCast(mask), .s = s, .appkey = appkey, .appcursor = appcursor };
}

pub const Size = struct { w: i32, h: i32 };

pub const ImageHandle = struct { a: usize, b: usize };

pub const Kind = enum { x11, wayland };
pub var kind: Kind = .x11;

pub var argv0: [*:0]const u8 = "flint";
pub var opt_alpha: ?[*:0]const u8 = null;
pub var opt_class: ?[*:0]const u8 = null;
pub var opt_cmd: ?[*:null]?[*:0]u8 = null;
pub var opt_embed: ?[*:0]const u8 = null;
pub var opt_font: ?[*:0]const u8 = null;
pub var opt_io: ?[*:0]const u8 = null;
pub var opt_line: ?[*:0]const u8 = null;
pub var opt_name: ?[*:0]const u8 = null;
pub var opt_title: ?[*:0]const u8 = null;
pub var opt_fixed = false;
pub var geom_mask: c_int = 0;
pub var geom_x: c_int = 0;
pub var geom_y: c_int = 0;

pub var reload_pending: bool = false;

pub fn reloadhandler(_: c_int) callconv(.c) void {
    @atomicStore(bool, &reload_pending, true, .seq_cst);
    flint.wakeup();
}

pub fn takereload() bool {
    if (!@atomicLoad(bool, &reload_pending, .seq_cst)) return false;
    @atomicStore(bool, &reload_pending, false, .seq_cst);
    return true;
}

pub fn match(mask: u32, state: u32) bool {
    return mask == XK_ANY_MOD or mask == (state & ~config.ignoremod);
}

pub fn kmap(k: c.KeySym, state: u32, mode: u32) ?[]const u8 {
    var mapped = false;
    for (config.mappedkeys) |mk| {
        if (mk == k) {
            mapped = true;
            break;
        }
    }
    if (!mapped and (k & 0xFFFF) < 0xFD00) return null;

    for (&config.keys) |*kp| {
        if (kp.k != k) continue;
        if (!match(kp.mask, state)) continue;
        if (if ((mode & MODE_APPKEYPAD) != 0) kp.appkey < 0 else kp.appkey > 0) continue;
        if ((mode & MODE_NUMLOCK) != 0 and kp.appkey == 2) continue;
        if (if ((mode & MODE_APPCURSOR) != 0) kp.appcursor < 0 else kp.appcursor > 0) continue;
        return kp.s;
    }
    return null;
}

/// Encodes a key for the "disambiguate escape codes" level of the kitty keyboard
/// protocol. Returns null for keys that keep their legacy encoding.
/// `base` is the key's symbol without any modifiers.
fn kittykey(buf: []u8, ksym: c.KeySym, base: c.KeySym, state: u32) ?[]const u8 {
    var mods: u32 = 0;
    if ((state & c.ShiftMask) != 0) mods |= 1;
    if ((state & c.Mod1Mask) != 0) mods |= 2;
    if ((state & c.ControlMask) != 0) mods |= 4;
    if ((state & c.Mod4Mask) != 0) mods |= 8;

    var num: u32 = 1;
    var final: u8 = 'u';
    switch (ksym) {
        c.XK_Escape => num = 27,
        c.XK_Return, c.XK_Tab, c.XK_ISO_Left_Tab, c.XK_BackSpace => {
            if (mods == 0) return null;
            num = switch (ksym) {
                c.XK_Return => 13,
                c.XK_BackSpace => 127,
                else => 9,
            };
        },
        c.XK_Up, c.XK_Down, c.XK_Right, c.XK_Left => {
            if (mods == 0) return null;
            final = switch (ksym) {
                c.XK_Up => 'A',
                c.XK_Down => 'B',
                c.XK_Right => 'C',
                else => 'D',
            };
        },
        c.XK_Home => final = 'H',
        c.XK_End => final = 'F',
        c.XK_Insert, c.XK_Delete, c.XK_Prior, c.XK_Next => {
            final = '~';
            num = switch (ksym) {
                c.XK_Insert => 2,
                c.XK_Delete => 3,
                c.XK_Prior => 5,
                else => 6,
            };
        },
        c.XK_F1...c.XK_F12 => {
            if (mods == 0) return null;
            switch (ksym) {
                c.XK_F1 => final = 'P',
                c.XK_F2 => final = 'Q',
                c.XK_F4 => final = 'S',
                else => {
                    // F3 is 13~ because CSI 1 ; mods R is a cursor position report.
                    const codes = [_]u8{ 11, 12, 13, 14, 15, 17, 18, 19, 20, 21, 23, 24 };
                    num = codes[@intCast(ksym - c.XK_F1)];
                    final = '~';
                },
            }
        },
        c.XK_KP_Enter => num = 57414,
        c.XK_KP_Left => num = 57417,
        c.XK_KP_Right => num = 57418,
        c.XK_KP_Up => num = 57419,
        c.XK_KP_Down => num = 57420,
        c.XK_KP_Prior => num = 57421,
        c.XK_KP_Next => num = 57422,
        c.XK_KP_Home => num = 57423,
        c.XK_KP_End => num = 57424,
        c.XK_KP_Insert => num = 57425,
        c.XK_KP_Delete => num = 57426,
        c.XK_KP_Begin => num = 57427,
        else => {
            // Plain and shifted keys stay text. So does anything typed with AltGr,
            // and keys outside ASCII, so that ctrl+c works on non-Latin layouts.
            if ((mods & ~@as(u32, 1)) == 0 or (state & c.Mod5Mask) != 0) return null;
            if (base < 0x20 or base > 0x7e) return null;
            num = std.ascii.toLower(@intCast(base));
        },
    }

    if (mods != 0) return std.fmt.bufPrint(buf, "\x1b[{d};{d}{c}", .{ num, mods + 1, final }) catch unreachable;
    if (num == 1) return std.fmt.bufPrint(buf, "\x1b[{c}", .{final}) catch unreachable;
    return std.fmt.bufPrint(buf, "\x1b[{d}{c}", .{ num, final }) catch unreachable;
}

pub fn handlekey(ksym: c.KeySym, base: c.KeySym, state: u32, text: []const u8, mode: u32) void {
    if ((mode & MODE_KBDLOCK) != 0) return;

    for (&config.shortcuts) |*bp| {
        if (ksym == bp.keysym and match(bp.mod, state)) {
            bp.func(&bp.arg);
            return;
        }
    }

    if (flint.kittykeyflags() != 0) {
        var kbuf: [32]u8 = undefined;
        if (kittykey(&kbuf, ksym, base, state)) |s| {
            flint.ttywrite(s, true);
            return;
        }
    }

    if (kmap(ksym, state, mode)) |customkey| {
        flint.ttywrite(customkey, true);
        return;
    }

    // Shift and such have no text.
    if (text.len == 0) return;
    if (text.len != 1 or (state & c.Mod1Mask) == 0) return flint.ttywrite(text, true);

    // Alt with a key sends an escape in front of it, or sets its top bit.
    var buf: [flint.UTF_SIZ + 1]u8 = undefined;
    if ((mode & MODE_8BIT) == 0) {
        flint.ttywrite(&.{ 0x1b, text[0] }, true);
    } else if (text[0] < 0o177) {
        flint.ttywrite(buf[0..flint.utf8encode(text[0] | 0x80, &buf)], true);
    } else {
        flint.ttywrite(text, true);
    }
}

pub const MouseEvent = enum { press, release, motion };

var oldbutton: i32 = 3;
var mr_ox: i32 = 0;
var mr_oy: i32 = 0;

pub fn mousereport(ev: MouseEvent, button_in: i32, state: u32, px: i32, py: i32, mode: u32) void {
    var button = button_in;
    var buf: [40]u8 = undefined;

    if (ev == .motion) {
        if (px == mr_ox and py == mr_oy) return;
        if ((mode & (MODE_MOUSEMOTION | MODE_MOUSEMANY)) == 0) return;
        if ((mode & MODE_MOUSEMOTION) != 0 and oldbutton == 3) return;
        button = oldbutton + 32;
        mr_ox = px;
        mr_oy = py;
    } else {
        if ((mode & MODE_MOUSESGR) == 0 and ev == .release) {
            button = 3;
        } else {
            button -= 1;
            if (button >= 7) {
                button += 128 - 7;
            } else if (button >= 3) {
                button += 64 - 3;
            }
        }
        if (ev == .press) {
            oldbutton = button;
            mr_ox = px;
            mr_oy = py;
        } else {
            oldbutton = 3;
            if ((mode & MODE_MOUSEX10) != 0) return;
            if (button == 64 or button == 65) return;
        }
    }

    if ((mode & MODE_MOUSEX10) == 0) {
        if ((state & c.ShiftMask) != 0) button += 4;
        if ((state & c.Mod4Mask) != 0) button += 8;
        if ((state & c.ControlMask) != 0) button += 16;
    }

    var s: []const u8 = undefined;
    if ((mode & MODE_MOUSESGR) != 0) {
        s = std.fmt.bufPrint(&buf, "\x1b[<{d};{d};{d}{c}", .{
            button, px + 1, py + 1, @as(u8, if (ev == .release) 'm' else 'M'),
        }) catch return;
    } else if (px < 223 and py < 223) {
        buf[0] = 0x1b;
        buf[1] = '[';
        buf[2] = 'M';
        buf[3] = @truncate(@as(u32, @bitCast(32 + button)));
        buf[4] = @intCast(32 + px + 1);
        buf[5] = @intCast(32 + py + 1);
        s = buf[0..6];
    } else {
        return;
    }
    flint.ttywrite(s, false);
}

inline fn isWl() bool {
    return build_options.wayland and kind == .wayland;
}

inline fn isSet(flag: u32) bool {
    return render.isSet(flag);
}

// What every backend does in the same way.

const win = &render.win;

pub fn numlock(_: *const Arg) void {
    win.mode ^= MODE_NUMLOCK;
}

pub fn changealpha(arg: *const Arg) void {
    if (config.alpha > 1 and arg.f == 2) config.alpha = 1;
    if ((config.alpha > 0 and arg.f < 0) or (config.alpha < 1 and arg.f > 0)) config.alpha += arg.f;
    config.alpha = flint.limit(config.alpha, 0, 1);
    opt_alpha = null;
    render.loadcols();
    flint.redraw();
}

pub fn zoom(arg: *const Arg) void {
    zoomabs(&Arg{ .f = @floatCast(@max(2, render.fontsize + arg.f)) });
}

pub fn zoomabs(arg: *const Arg) void {
    render.loadfonts(opt_font orelse config.font, arg.f);
    resize(0, 0);
    flint.redraw();
}

pub fn zoomreset(_: *const Arg) void {
    if (render.defaultfontsize > 0) zoomabs(&Arg{ .f = @floatCast(render.defaultfontsize) });
}

/// Adapts to a new size of the window, or of the cells if it is 0.
pub fn resize(w: i32, h: i32) void {
    if (w != 0) win.w = w;
    if (h != 0) win.h = h;
    const col = @max(1, @divTrunc(win.w - 2 * config.borderpx, win.cw));
    const row = @max(1, @divTrunc(win.h - 2 * config.borderpx, win.ch));
    flint.tresize(col, row);
    win.tw = col * win.cw;
    win.th = row * win.ch;
    if (isWl()) wl.resized() else x.resized();
    flint.ttyresize(win.tw, win.th);
}

/// The size of a window that fits the terminal in the config.
pub fn defaultsize() void {
    win.w = 2 * config.borderpx + @as(i32, @intCast(config.cols)) * win.cw;
    win.h = 2 * config.borderpx + @as(i32, @intCast(config.rows)) * win.ch;
}

fn reload() void {
    conffile.load();
    render.loadcols();
    render.loadfonts(opt_font orelse config.font, 0);
    _ = xsetcursor(@intCast(config.cursorshape));
    resize(0, 0);
    flint.redraw();
}

/// Passes on text that was pasted. It may come in parts.
pub fn paste(data: []u8, first: bool, last: bool) void {
    const bracketed = isSet(MODE_BRCKTPASTE);
    if (first and bracketed) flint.ttywrite("\x1b[200~", false);
    var n: usize = 0;
    for (data) |b| {
        // An escape sequence in the text could end the paste early, and what
        // follows would be taken for typed in.
        if (b == 0x1b and bracketed) continue;
        data[n] = if (b == '\n') '\r' else b;
        n += 1;
    }
    flint.ttywrite(data[0..n], true);
    if (last and bracketed) flint.ttywrite("\x1b[201~", false);
}

/// Where the mouse is, in pixels.
pub const Point = struct { x: i32, y: i32 };

fn cellat(p: Point) Point {
    return .{
        .x = @divTrunc(flint.limit(p.x - config.borderpx, 0, win.tw - 1), win.cw),
        .y = @divTrunc(flint.limit(p.y - config.borderpx - flint.scrolloffset(), 0, win.th - 1), win.ch),
    };
}

// Whether the program gets to see what the mouse does.
fn reportsmouse(state: u32) bool {
    return isSet(MODE_MOUSE) and (state & config.forceselmod) == 0;
}

fn mousesel(state_in: u32, p: Point, done: bool) void {
    var seltype = flint.SEL_REGULAR;
    const state = state_in & ~(@as(u32, c.Button1Mask) | config.forceselmod);
    for (config.selmasks[1..], 1..) |mask, t| {
        if (match(mask, state)) {
            seltype = @intCast(t);
            break;
        }
    }
    const at = cellat(p);
    flint.selextend(at.x, at.y, seltype, done);
    if (done) xsetsel(flint.getsel());
}

var clicks: [2]i64 = @splat(-(1 << 60));

pub fn buttonpress(button: u32, state: u32, p: Point) void {
    const at = cellat(p);
    if (reportsmouse(state)) return mousereport(.press, @intCast(button), state, at.x, at.y, win.mode);
    if (flint.tisaltscr()) {
        for (&config.mshortcuts) |*ms| {
            if (button == ms.b and match(ms.mask, state)) return flint.ttywrite(ms.s, true);
        }
    }
    for (&config.mkeys) |*mk| {
        if (button == mk.b and match(mk.mask, state)) return mk.func(&mk.arg);
    }
    if (button != 1) return;
    const now = clock();
    var snap: i32 = 0;
    if (now - clicks[1] <= @as(i64, config.tripleclicktimeout) * ms_) {
        snap = flint.SNAP_LINE;
    } else if (now - clicks[0] <= @as(i64, config.doubleclicktimeout) * ms_) {
        snap = flint.SNAP_WORD;
    }
    clicks[1] = clicks[0];
    clicks[0] = now;
    flint.selstart(at.x, at.y, snap);
}

pub fn buttonrelease(button: u32, state: u32, p: Point) void {
    if (reportsmouse(state)) {
        const at = cellat(p);
        return mousereport(.release, @intCast(button), state, at.x, at.y, win.mode);
    }
    if (button == 3) selpaste(&Arg{ .i = 0 }) else if (button == 1) mousesel(state, p, true);
}

/// The mouse moved. down tells whether that can be for selecting text.
pub fn mousemotion(state: u32, p: Point, down: bool) void {
    if (reportsmouse(state)) {
        const at = cellat(p);
        return mousereport(.motion, 0, state, at.x, at.y, win.mode);
    }
    if (down) mousesel(state, p, false);
}

pub fn setfocus(focused: bool) void {
    if (focused) win.mode |= MODE_FOCUSED else win.mode &= ~MODE_FOCUSED;
    if (isSet(MODE_FOCUS)) flint.ttywrite(if (focused) "\x1b[I" else "\x1b[O", false);
    activity = true;
}

// The event loop.

const ms_ = 1000 * 1000;

pub fn clock() i64 {
    var t: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &t);
    return @as(i64, t.tv_sec) * 1000 * ms_ + t.tv_nsec;
}

/// Something happened that may change what is shown. More may follow shortly,
/// so the event loop waits a moment before it draws.
pub var activity = false;
/// The window can be drawn to again after an attempt to do so failed.
pub var drawnow = false;

// After this long without anything to do, memory that only helps while busy is
// given back.
const IDLE = 3000 * ms_;

pub fn run(comptime B: type, ttyfd: c_int) noreturn {
    const never = std.math.maxInt(i64);
    // When to go on even if nothing happens.
    var next: i64 = never;
    var drawing = false;
    var trigger: i64 = 0;
    var lastblink: i64 = clock();
    var lastactive = lastblink;
    var idle = false;
    while (true) {
        if (takereload()) reload();

        var fds: [12]c.struct_pollfd = undefined;
        fds[0] = .{ .fd = ttyfd, .events = c.POLLIN, .revents = 0 };
        if (flint.ttypending()) fds[0].events |= c.POLLOUT;
        fds[1] = .{ .fd = flint.wakefd, .events = c.POLLIN, .revents = 0 };
        const nfds = 2 + B.prepare(fds[2..]);
        if (activity or drawnow) next = 0;
        var until = next;
        const before = clock();
        if (!idle) {
            if (before < lastactive + IDLE) {
                until = @min(until, lastactive + IDLE);
            } else if (next != 0) {
                idle = true;
                render.idle();
                B.idle();
            }
        }
        const ms: c_int = if (until == never)
            -1
        else
            @intCast(std.math.clamp(@divTrunc(until - before + ms_ - 1, ms_), 0, 1 << 30));
        const n = c.poll(&fds, @intCast(nfds), ms);
        if (n < 0) {
            if (flint.errno() != c.EINTR) flint.die("poll failed: {s}\n", .{flint.strerr()});
            for (fds[0..nfds]) |*fd| fd.revents = 0;
        }
        const now = clock();

        const tty = fds[0].revents;
        if (tty & c.POLLOUT != 0) flint.ttyflush();
        if (tty & ~@as(c_short, c.POLLOUT) != 0) {
            flint.ttyread();
            activity = true;
        }
        if (fds[1].revents != 0) flint.wakehandle();
        B.dispatch(fds[2..nfds]);

        const active = activity;
        activity = false;
        if (now < next and !active and !drawnow and !flint.smoothactive()) continue;
        if (active or drawnow) {
            lastactive = now;
            idle = false;
        }
        const animating = flint.smoothstep();
        if (active and !animating) {
            if (!drawing) {
                drawing = true;
                trigger = now;
                // Keep the cursor visible while typing.
                win.mode &= ~MODE_BLINK;
                lastblink = now;
            }
            const waited = @as(f64, @floatFromInt(now - trigger)) / ms_;
            const left = (config.maxlatency - waited) / @max(config.maxlatency, 0.001) * config.minlatency;
            next = now + @as(i64, @intFromFloat(left * ms_));
            if (next > now and !drawnow) continue;
        }

        next = never;
        const blinks = render.cursorblinks() and isSet(MODE_FOCUSED) and !isSet(MODE_HIDE);
        if (config.blinktimeout != 0 and (blinks or flint.tblinks())) {
            const every = @as(i64, config.blinktimeout) * ms_;
            if (now - lastblink >= every) {
                win.mode ^= MODE_BLINK;
                flint.tblinkdirt();
                lastblink = now;
            }
            next = lastblink + every;
        } else {
            win.mode &= ~MODE_BLINK;
        }
        if (flint.smoothactive()) next = @min(next, now + 8 * ms_);
        drawnow = false;
        flint.draw();
        drawing = false;
    }
}

// What they do differently.

pub fn clipcopy(a: *const Arg) void {
    if (isWl()) wl.clipcopy(a) else x.clipcopy(a);
}
pub fn clippaste(a: *const Arg) void {
    if (isWl()) wl.clippaste(a) else x.clippaste(a);
}
pub fn selpaste(a: *const Arg) void {
    if (isWl()) wl.selpaste(a) else x.selpaste(a);
}
pub fn xclipcopy() void {
    clipcopy(&Arg{ .i = 0 });
}
/// Makes str, from malloc, the selected text. Does nothing if it is null.
pub fn xsetsel(str: ?[*:0]u8) void {
    const s = str orelse return;
    if (isWl()) wl.setsel(s) else x.setsel(s);
}
pub fn xseticontitle(p: ?[*:0]const u8) void {
    if (!isWl()) x.seticontitle(p orelse opt_title.?);
}
pub fn xsettitle(p: ?[*:0]const u8) void {
    const t = p orelse opt_title.?;
    if (isWl()) wl.settitle(t) else x.settitle(t);
}
pub fn xstartdraw() bool {
    return if (isWl()) wl.startdraw() else x.startdraw();
}
pub fn xfinishdraw() void {
    if (isWl()) wl.finishdraw() else x.finishdraw();
}
pub fn xximspot(px: i32, py: i32) void {
    if (!isWl()) x.ximspot(px, py);
}
pub fn xsetpointermotion(set: bool) void {
    if (!isWl()) x.setpointermotion(set);
}
pub fn xbell() void {
    if (!isWl()) x.bell();
}
/// Adds what the display says about fonts to what is being looked for.
pub fn fontdefaults(pat: ?*c.FcPattern) void {
    if (!isWl()) x.fontdefaults(pat);
}

pub fn xisfocused() bool {
    return isSet(MODE_FOCUSED);
}

pub fn xsetmode(set: bool, flags: u32) void {
    const mode = win.mode;
    if (set) win.mode |= flags else win.mode &= ~flags;
    if (!isWl() and (flags & MODE_MOUSE) != 0) x.setpointer((win.mode & MODE_MOUSE) == 0);
    if ((win.mode ^ mode) & MODE_REVERSE != 0) flint.forgetdrawn();
}

pub fn xsetcursor(cursor: i32) bool {
    if (!flint.between(cursor, 0, 8)) return true;
    win.cursor = if (cursor == 0) 1 else cursor;
    return false;
}

pub const xloadcols = render.loadcols;
pub const xsetcolorname = render.setcolorname;
pub const xdrawline = render.drawline;
pub const xdrawcursor = render.drawcursor;
pub const xcursorlook = render.cursorlook;
pub const xmoverows = render.moverows;
pub const xdrawimage = render.drawimage;
pub const Pixmap = render.Pixmap;

pub fn xcellsize() Size {
    return .{ .w = win.cw, .h = win.ch };
}
pub fn xtextarea() Size {
    return .{ .w = win.tw, .h = win.th };
}

pub const Damage = struct {
    pub const MAX = 16;
    pub const Band = [2]i32;

    bands: [MAX]Band = undefined,
    n: usize = 0,
    full: bool = false,

    pub fn clear(d: *Damage) void {
        d.n = 0;
        d.full = false;
    }

    pub fn setfull(d: *Damage) void {
        d.full = true;
        d.n = 0;
    }

    pub fn isempty(d: *const Damage) bool {
        return !d.full and d.n == 0;
    }

    pub fn add(d: *Damage, y0: i32, y1: i32) void {
        if (d.full or y1 <= y0) return;
        var a = y0;
        var b = y1;
        var i: usize = 0;
        while (i < d.n) {
            if (d.bands[i][0] <= b and a <= d.bands[i][1]) {
                a = @min(a, d.bands[i][0]);
                b = @max(b, d.bands[i][1]);
                d.bands[i] = d.bands[d.n - 1];
                d.n -= 1;
            } else {
                i += 1;
            }
        }
        if (d.n == MAX) {
            for (d.bands[0..d.n]) |bd| {
                a = @min(a, bd[0]);
                b = @max(b, bd[1]);
            }
            d.n = 0;
        }
        d.bands[d.n] = .{ a, b };
        d.n += 1;
    }

    pub fn merge(d: *Damage, o: *const Damage) void {
        if (o.full) return d.setfull();
        for (o.bands[0..o.n]) |bd| d.add(bd[0], bd[1]);
    }

    pub fn list(d: *const Damage, height: i32, out: *[MAX]Band) []const Band {
        if (d.full) {
            out[0] = .{ 0, height };
            return out[0..if (height > 0) 1 else 0];
        }
        var n: usize = 0;
        for (d.bands[0..d.n]) |bd| {
            const a = @max(bd[0], 0);
            const b = @min(bd[1], height);
            if (b > a) {
                out[n] = .{ a, b };
                n += 1;
            }
        }
        return out[0..n];
    }
};
