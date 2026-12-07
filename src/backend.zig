const std = @import("std");
const c = @import("c");
const build_options = @import("build_options");
const flint = @import("flint.zig");
const config = @import("config.zig");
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

pub fn handlekey(ksym: c.KeySym, base: c.KeySym, state: u32, text_in: []const u8, mode: u32) void {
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

    if (text_in.len == 0) return;
    var buf: [64]u8 = undefined;
    var len: usize = @min(text_in.len, buf.len - 1);
    @memcpy(buf[0..len], text_in[0..len]);
    if (len == 1 and (state & c.Mod1Mask) != 0) {
        if ((mode & MODE_8BIT) != 0) {
            const sb: i8 = @bitCast(buf[0]);
            if (sb < 0o177) {
                const cp: flint.Rune = @bitCast(@as(i32, sb) | 0x80);
                len = flint.utf8encode(cp, &buf);
            }
        } else {
            buf[1] = buf[0];
            buf[0] = 0x1b;
            len = 2;
        }
    }
    flint.ttywrite(buf[0..len], true);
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

pub fn clipcopy(a: *const Arg) void {
    if (isWl()) wl.clipcopy(a) else x.clipcopy(a);
}
pub fn clippaste(a: *const Arg) void {
    if (isWl()) wl.clippaste(a) else x.clippaste(a);
}
pub fn selpaste(a: *const Arg) void {
    if (isWl()) wl.selpaste(a) else x.selpaste(a);
}
pub fn numlock(a: *const Arg) void {
    if (isWl()) wl.numlock(a) else x.numlock(a);
}
pub fn changealpha(a: *const Arg) void {
    if (isWl()) wl.changealpha(a) else x.changealpha(a);
}
pub fn zoom(a: *const Arg) void {
    if (isWl()) wl.zoom(a) else x.zoom(a);
}
pub fn zoomabs(a: *const Arg) void {
    if (isWl()) wl.zoomabs(a) else x.zoomabs(a);
}
pub fn zoomreset(a: *const Arg) void {
    if (isWl()) wl.zoomreset(a) else x.zoomreset(a);
}

pub fn xclipcopy() void {
    if (isWl()) wl.xclipcopy() else x.xclipcopy();
}
pub fn xsetsel(str: ?[*:0]u8) void {
    if (isWl()) wl.xsetsel(str) else x.xsetsel(str);
}
pub fn xloadcols() void {
    if (isWl()) wl.xloadcols() else x.xloadcols();
}
pub fn xsetcolorname(i: i32, name: ?[*:0]const u8) bool {
    return if (isWl()) wl.xsetcolorname(i, name) else x.xsetcolorname(i, name);
}
pub fn xclearborders() void {
    if (isWl()) wl.xclearborders() else x.xclearborders();
}
pub fn xclearwin() void {
    if (isWl()) wl.xclearwin() else x.xclearwin();
}
pub fn xdrawcursor(cx: i32, cy: i32, g: Glyph, ox: i32, oy: i32, og: Glyph, line: Line, len: i32) void {
    if (isWl()) wl.xdrawcursor(cx, cy, g, ox, oy, og, line, len) else x.xdrawcursor(cx, cy, g, ox, oy, og, line, len);
}
pub fn xseticontitle(p: ?[*:0]const u8) void {
    if (isWl()) wl.xseticontitle(p) else x.xseticontitle(p);
}
pub fn xsettitle(p: ?[*:0]const u8) void {
    if (isWl()) wl.xsettitle(p) else x.xsettitle(p);
}
pub fn xstartdraw() bool {
    return if (isWl()) wl.xstartdraw() else x.xstartdraw();
}
pub fn xdrawline(line: Line, x1: i32, y1: i32, x2: i32) void {
    if (isWl()) wl.xdrawline(line, x1, y1, x2) else x.xdrawline(line, x1, y1, x2);
}
pub fn xdrawlinefg(line: Line, x1: i32, y1: i32, x2: i32) void {
    if (isWl()) wl.xdrawlinefg(line, x1, y1, x2) else x.xdrawlinefg(line, x1, y1, x2);
}
pub fn xcellsize() Size {
    return if (isWl()) wl.xcellsize() else x.xcellsize();
}
pub fn xtextarea() Size {
    return if (isWl()) wl.xtextarea() else x.xtextarea();
}
pub fn xcreateimage(pixels: [*]u32, w: u32, h: u32) ?ImageHandle {
    return if (isWl()) wl.xcreateimage(pixels, w, h) else x.xcreateimage(pixels, w, h);
}
pub fn xfreeimage(h: ImageHandle) void {
    if (isWl()) wl.xfreeimage(h) else x.xfreeimage(h);
}
pub fn xdrawimage(h: ImageHandle, w: i32, hgt: i32, px: i32, py: i32) void {
    if (isWl()) wl.xdrawimage(h, w, hgt, px, py) else x.xdrawimage(h, w, hgt, px, py);
}
pub fn xfinishdraw() void {
    if (isWl()) wl.xfinishdraw() else x.xfinishdraw();
}
pub fn xximspot(px: i32, py: i32) void {
    if (isWl()) wl.xximspot(px, py) else x.xximspot(px, py);
}
pub fn xsetpointermotion(set: bool) void {
    if (isWl()) wl.xsetpointermotion(set) else x.xsetpointermotion(set);
}
pub fn xsetmode(set: bool, flags: u32) void {
    if (isWl()) wl.xsetmode(set, flags) else x.xsetmode(set, flags);
}
pub fn xsetcursor(cursor: i32) bool {
    return if (isWl()) wl.xsetcursor(cursor) else x.xsetcursor(cursor);
}
pub fn xbell() void {
    if (isWl()) wl.xbell() else x.xbell();
}
pub fn xisfocused() bool {
    return if (isWl()) wl.xisfocused() else x.xisfocused();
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
