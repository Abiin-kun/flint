//! Draws the terminal into a buffer of premultiplied ARGB pixels, for both
//! display backends: text, box drawing, the cursor and images. The backends
//! only provide the buffer and show it.

const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");
const config = @import("config.zig");
const be = @import("backend.zig");
const boxdraw = @import("boxdraw.zig");
const shape = @import("shape.zig");

const Glyph = flint.Glyph;
const Line = flint.Line;
const Rune = flint.Rune;
const die = flint.die;
const limit = flint.limit;

inline fn idx(i: anytype) usize {
    return @intCast(i);
}

pub const Window = struct {
    /// Size of the text area, the window and a cell.
    tw: i32 = 0,
    th: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    ch: i32 = 0,
    cw: i32 = 0,
    /// Where text starts in a cell that chscale made taller.
    cyo: i32 = 0,
    mode: u32 = 0,
    cursor: i32 = 0,
};

pub var win: Window = .{};

pub inline fn isSet(flag: u32) bool {
    return (win.mode & flag) != 0;
}

// Colors: 0xAARRGGBB, not premultiplied.

var colors: [@max(config.colorname.len, 256)]u32 = @splat(0xff000000);

const NamedColor = struct { []const u8, u24 };

const named_colors = [_]NamedColor{
    .{ "black", 0x000000 },     .{ "white", 0xffffff },
    .{ "red", 0xff0000 },       .{ "green", 0x00ff00 },
    .{ "blue", 0x0000ff },      .{ "yellow", 0xffff00 },
    .{ "magenta", 0xff00ff },   .{ "cyan", 0x00ffff },
    .{ "gray", 0xbebebe },      .{ "grey", 0xbebebe },
    .{ "orange", 0xffa500 },    .{ "purple", 0xa020f0 },
    .{ "brown", 0xa52a2a },     .{ "pink", 0xffc0cb },
    .{ "gray50", 0x7f7f7f },    .{ "grey50", 0x7f7f7f },
    .{ "darkgray", 0xa9a9a9 },  .{ "darkgrey", 0xa9a9a9 },
    .{ "lightgray", 0xd3d3d3 }, .{ "lightgrey", 0xd3d3d3 },
};

fn hexdigits(s: []const u8) ?u32 {
    if (s.len == 0 or s.len > 4) return null;
    var v: u32 = 0;
    for (s) |ch| v = v * 16 + (std.fmt.charToDigit(ch, 16) catch return null);
    const max: u32 = (@as(u32, 1) << @intCast(s.len * 4)) - 1;
    return (v * 0xffff / max) >> 8;
}

fn joinrgb(r: u32, g: u32, b: u32) u32 {
    return 0xff000000 | r << 16 | g << 8 | b;
}

// Looks name up in the X11 color database, a text file of "R G B name" lines.
fn rgbtxt(name: []const u8) ?u32 {
    const f = c.fopen("/usr/share/X11/rgb.txt", "r") orelse c.fopen("/etc/X11/rgb.txt", "r") orelse return null;
    defer _ = c.fclose(f);
    var buf: [256]u8 = undefined;
    while (c.fgets(&buf, buf.len, f) != null) {
        var it = std.mem.tokenizeAny(u8, std.mem.sliceTo(&buf, 0), " \t\r\n");
        var v: u32 = 0xff;
        for (0..3) |_| v = v << 8 | (std.fmt.parseInt(u8, it.next() orelse break, 10) catch break) else {
            const rest = std.mem.trim(u8, it.rest(), " \t\r\n");
            if (std.ascii.eqlIgnoreCase(rest, name)) return v;
        }
    }
    return null;
}

pub fn parsecolor(name_z: [*:0]const u8) ?u32 {
    const name = std.mem.span(name_z);
    if (name.len > 1 and name[0] == '#') {
        const hex = name[1..];
        if (hex.len % 3 != 0 or hex.len > 12) return null;
        const n = hex.len / 3;
        return joinrgb(
            hexdigits(hex[0..n]) orelse return null,
            hexdigits(hex[n .. 2 * n]) orelse return null,
            hexdigits(hex[2 * n ..]) orelse return null,
        );
    }
    if (std.mem.startsWith(u8, name, "rgb:")) {
        var it = std.mem.splitScalar(u8, name[4..], '/');
        var v: u32 = 0xff;
        for (0..3) |_| v = v << 8 | (hexdigits(it.next() orelse return null) orelse return null);
        return v;
    }
    for (named_colors) |nc| {
        if (std.ascii.eqlIgnoreCase(nc[0], name)) return 0xff000000 | @as(u32, nc[1]);
    }
    return rgbtxt(name);
}

fn loadcolor(i: usize, name: ?[*:0]const u8) ?u32 {
    if (name) |n| return parsecolor(n);
    if (i >= 16 and i <= 255) {
        const v: u32 = @intCast(i - 16);
        if (v < 6 * 6 * 6) {
            const steps = [6]u32{ 0, 0x5f, 0x87, 0xaf, 0xd7, 0xff };
            return joinrgb(steps[v / 36], steps[v / 6 % 6], steps[v % 6]);
        }
        const g = 8 + 10 * (v - 6 * 6 * 6);
        return joinrgb(g, g, g);
    }
    if (i >= config.colorname.len) return null;
    return parsecolor(config.colorname[i] orelse return null);
}

fn bgalpha() u32 {
    return @intFromFloat(@round(255 * limit(config.alpha, 0, 1)));
}

/// Whether nothing shows through the window.
pub fn isopaque() bool {
    return bgalpha() == 255;
}

pub fn loadcols() void {
    if (be.opt_alpha) |a| config.alpha = c.strtof(a, null);
    for (&colors, 0..) |*col, i| {
        col.* = loadcolor(i, null) orelse blk: {
            if (i < config.colorname.len and config.colorname[i] != null)
                std.debug.print("flint: could not parse color '{s}'\n", .{std.mem.span(config.colorname[i].?)});
            break :blk 0xff000000;
        };
    }
    setalpha();
}

fn setalpha() void {
    const bg = &colors[config.defaultbg];
    bg.* = (bg.* & 0xffffff) | bgalpha() << 24;
}

/// Sets color i, or resets it if name is null. Returns true on failure.
pub fn setcolorname(i: i32, name: ?[*:0]const u8) bool {
    if (i < 0 or i >= colors.len) return true;
    colors[idx(i)] = loadcolor(idx(i), name) orelse return true;
    setalpha();
    return false;
}

inline fn color(v: u32) u32 {
    return if (flint.isTruecol(v)) 0xff000000 | (v & 0xffffff) else colors[v];
}

inline fn invert(v: u32) u32 {
    return v ^ 0xffffff;
}

inline fn clearcolor() u32 {
    return colors[if (isSet(be.MODE_REVERSE)) config.defaultfg else config.defaultbg];
}

/// The color of the window where there is no text, as a pixel.
pub fn background() u32 {
    return premultiply(clearcolor());
}

inline fn premultiply(v: u32) u32 {
    const a = v >> 24;
    if (a == 255) return v;
    var out = a << 24;
    inline for (.{ 0, 8, 16 }) |sh| out |= (((v >> sh & 0xff) * a + 127) / 255) << sh;
    return out;
}

// The buffer being drawn.

pub const Surface = struct {
    /// Has TAIL pixels of slack at the end.
    px: [*]u32,
    w: i32,
    h: i32,

    /// Glyphs are drawn this many pixels at a time, whatever their width.
    pub const TAIL = 8;
};

var surf: Surface = .{ .px = undefined, .w = 0, .h = 0 };
/// What was drawn since the backend last cleared this.
pub var damage: be.Damage = .{};
// The rows of pixels that may be drawn to.
var clip: [2]i32 = .{ 0, 0 };
// Color of the borders above and below the text.
var bordercolor: u32 = 0;

/// Makes the drawing functions draw to s. Unless blank is set it holds the
/// last frame.
pub fn begin(s: Surface, blank: bool) void {
    surf = s;
    clip = .{ 0, s.h };
    const bg = clearcolor();
    if (blank) {
        fill(0, 0, s.w, s.h, bg);
        damage.setfull();
    } else if (bordercolor != bg) {
        fill(0, 0, s.w, config.borderpx, bg);
        fill(0, config.borderpx + win.th, s.w, s.h, bg);
        damage.setfull();
    }
    bordercolor = bg;
}

// Fills from (x0, y0) up to but not including (x1, y1).
fn fill(x0_in: i32, y0_in: i32, x1_in: i32, y1_in: i32, col: u32) void {
    const x0 = @max(x0_in, 0);
    const x1 = @min(x1_in, surf.w);
    const y0 = @max(y0_in, clip[0]);
    const y1 = @min(y1_in, clip[1]);
    if (x0 >= x1 or y0 >= y1) return;
    const v = premultiply(col);
    var p = surf.px + idx(y0) * idx(surf.w) + idx(x0);
    for (0..idx(y1 - y0)) |_| {
        @memset(p[0..idx(x1 - x0)], v);
        p += idx(surf.w);
    }
}

const Px8 = @Vector(32, u8);
const Wide8 = @Vector(32, u16);

inline fn div255(v: Wide8) Wide8 {
    const t = v + @as(Wide8, @splat(128));
    return (t + (t >> @splat(8))) >> @splat(8);
}

// Draws color src over 8 pixels, each channel as far as its mask says.
inline fn blend8(dst: [*]u32, src: Wide8, opaquesrc: bool, mask: Wide8) void {
    const d: Wide8 = @as(Px8, @bitCast(dst[0..8].*));
    const full: Wide8 = @splat(255);
    const out = if (opaquesrc)
        div255(src * mask + d * (full - mask))
    else blk: {
        const s = div255(src * mask);
        const a = @shuffle(u16, s, undefined, alphas);
        break :blk s + div255(d * (full - a));
    };
    dst[0..8].* = @bitCast(@as(Px8, @truncate(out)));
}

// For every channel of 8 pixels: the index of its pixel, or of its alpha.
const pixels = blk: {
    var t: [32]i32 = undefined;
    for (&t, 0..) |*v, i| v.* = i / 4;
    break :blk t;
};
const alphas = blk: {
    var t: [32]i32 = undefined;
    for (&t, 0..) |*v, i| v.* = i / 4 * 4 + 3;
    break :blk t;
};

const Bitmap = struct {
    /// gray has a byte per pixel; lcd a mask for each channel, like a pixel;
    /// color has pixels. Rows are padded to a multiple of 8 pixels.
    kind: enum { empty, gray, lcd, color } = .empty,
    /// From the pen position to the top left corner; y points up.
    x: i32 = 0,
    y: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    stride: usize = 0,
    data: [*]u8 = undefined,
};

fn drawbitmap(b: *const Bitmap, penx: i32, peny: i32, fg: u32) void {
    if (b.kind == .empty) return;
    const x = penx + b.x;
    const y = peny - b.y;
    const y0 = @max(y, clip[0]);
    const y1 = @min(y + b.h, clip[1]);
    if (y0 >= y1 or x >= surf.w or x + b.w <= 0) return;

    if (x < 0 or x + b.w > surf.w) return drawclipped(b, x, y, y0, y1, fg);

    const src: Wide8 = @as(Px8, @bitCast(@as(@Vector(8, u32), @splat(premultiply(fg)))));
    const isopaquefg = fg >> 24 == 255;
    const bpp: usize = if (b.kind == .gray) 1 else 4;
    var row = b.data + idx(y0 - y) * b.stride * bpp;
    var dst = surf.px + idx(y0) * idx(surf.w) + idx(x);
    for (0..idx(y1 - y0)) |_| {
        var i: usize = 0;
        while (i < b.w) : (i += 8) {
            switch (b.kind) {
                .gray => {
                    const m8: @Vector(8, u8) = row[i..][0..8].*;
                    if (@as(u64, @bitCast(m8)) == 0) continue;
                    blend8(dst + i, src, isopaquefg, @as(Px8, @shuffle(u8, m8, undefined, pixels)));
                },
                .lcd => blend8(dst + i, src, isopaquefg, @as(Px8, row[i * 4 ..][0..32].*)),
                .color => {
                    const s: Wide8 = @as(Px8, row[i * 4 ..][0..32].*);
                    const d: Wide8 = @as(Px8, @bitCast(dst[i..][0..8].*));
                    const a = @shuffle(u16, s, undefined, alphas);
                    dst[i..][0..8].* = @bitCast(@as(Px8, @truncate(s + div255(d * (@as(Wide8, @splat(255)) - a)))));
                },
                .empty => unreachable,
            }
        }
        row += b.stride * bpp;
        dst += idx(surf.w);
    }
}

inline fn scale(v: u32, by: u32) u32 {
    return (v * by + 127) / 255;
}

// The slow way, for glyphs that stick out of the window.
fn drawclipped(b: *const Bitmap, x: i32, y: i32, y0: i32, y1: i32, fg: u32) void {
    const src = premultiply(fg);
    var py = y0;
    while (py < y1) : (py += 1) {
        const row = idx(py - y) * b.stride;
        var px = @max(x, 0);
        while (px < @min(x + b.w, surf.w)) : (px += 1) {
            const at = row + idx(px - x);
            const dst = &surf.px[idx(py) * idx(surf.w) + idx(px)];
            const m: u32 = switch (b.kind) {
                .gray => @as(u32, b.data[at]) * 0x01010101,
                .lcd => @bitCast(b.data[at * 4 ..][0..4].*),
                .color => 0xffffffff,
                .empty => unreachable,
            };
            const s: u32 = if (b.kind == .color) @bitCast(b.data[at * 4 ..][0..4].*) else src;
            var out: u32 = 0;
            inline for (.{ 0, 8, 16, 24 }) |sh| {
                const a = scale(s >> 24, m >> sh & 0xff);
                const v: u32 = scale(s >> sh & 0xff, m >> sh & 0xff) + scale(dst.* >> sh & 0xff, 255 - a);
                out |= @as(u32, @min(v, 255)) << sh;
            }
            dst.* = out;
        }
    }
}

// Fonts.

/// A hash table from numbers to V.
fn Map(comptime V: type) type {
    return struct {
        keys: []u32 = &.{},
        vals: [*]V = undefined,
        count: usize = 0,

        const Self = @This();

        fn at(m: *const Self, key: u32) usize {
            var i = @as(usize, (key *% 0x9e3779b1) >> 7) & (m.keys.len - 1);
            while (m.keys[i] != 0 and m.keys[i] != key + 1) i = (i + 1) & (m.keys.len - 1);
            return i;
        }

        fn get(m: *const Self, key: u32) ?V {
            if (m.keys.len == 0) return null;
            const i = m.at(key);
            return if (m.keys[i] == 0) null else m.vals[i];
        }

        fn put(m: *Self, key: u32, v: V) void {
            if (m.count * 2 >= m.keys.len) {
                const old = m.*;
                const n = @max(old.keys.len * 2, 64);
                m.keys = flint.xmalloc(u32, n)[0..n];
                @memset(m.keys, 0);
                m.vals = flint.xmalloc(V, n);
                for (old.keys, 0..) |k, i| {
                    if (k == 0) continue;
                    const j = m.at(k - 1);
                    m.keys[j] = k;
                    m.vals[j] = old.vals[i];
                }
                old.free();
            }
            const i = m.at(key);
            if (m.keys[i] == 0) m.count += 1;
            m.keys[i] = key + 1;
            m.vals[i] = v;
        }

        fn free(m: Self) void {
            if (m.keys.len == 0) return;
            c.free(m.keys.ptr);
            c.free(@ptrCast(m.vals));
        }
    };
}

const BOLD = 1;
const ITALIC = 2;

pub const Font = struct {
    face: c.FT_Face,
    load: i32,
    mode: c.FT_Render_Mode,
    bgr: bool,
    embolden: bool,
    /// Bitmap fonts come in fixed sizes; this makes them fit.
    scale: f32 = 1,
    /// What the font was asked for; it may not be what it has.
    style: usize,
    color: bool,
    /// The style asked for was not found, so text is colored instead.
    bad: bool = false,
    bitmaps: Map(*const Bitmap) = .{},
    shaper: shape.Shaper = .{},
};

const Mapped = struct {
    font: *Font,
    bitmap: *const Bitmap,
    /// May become another glyph next to some others.
    shapes: bool,
};

var ftlib: c.FT_Library = null;
var arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
var fonts: [4]?*Font = @splat(null);
// The ones for what is missing from those, and how many of the spare fonts
// in the config are among them for each style.
var fallbacks: std.ArrayList(*Font) = .empty;
var spares: [4]usize = @splat(0);
var ascii: [4][128]?Mapped = @splat(@splat(null));
var runes: Map(Mapped) = .{};

var ascent: i32 = 0;
var fontname: [*:0]const u8 = "";
pub var fontsize: f64 = 0;
pub var defaultfontsize: f64 = 0;
var fontsready = false;

var fontconfigready = false;

fn fontinit() void {
    fontconfigready = true;
    if (c.FcInit() == 0) die("could not init fontconfig.\n", .{});
    if (ftlib == null and c.FT_Init_FreeType(&ftlib) != 0) die("could not init freetype.\n", .{});
}

// An X logical font description such as
// -misc-fixed-medium-r-normal--13-120-75-75-c-70-iso10646-1.
fn parsexlfd(name: []const u8) ?*c.FcPattern {
    var f: [14][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, name[1..], '-');
    while (it.next()) |s| : (n += 1) {
        if (n == f.len) return null;
        f[n] = s;
    }
    if (n < 2) return null;
    while (n < f.len) : (n += 1) f[n] = "*";

    const pat = c.FcPatternCreate() orelse return null;
    var buf: [256]u8 = undefined;
    for ([_]struct { []const u8, [*:0]const u8 }{ .{ f[0], c.FC_FOUNDRY }, .{ f[1], c.FC_FAMILY } }) |s| {
        if (s[0].len > 0 and !std.mem.eql(u8, s[0], "*"))
            _ = c.FcPatternAddString(pat, s[1], flint.fmtZ(&buf, "{s}", .{s[0]}).ptr);
    }
    const weights = [_]struct { []const u8, c_int }{
        .{ "light", c.FC_WEIGHT_LIGHT }, .{ "medium", c.FC_WEIGHT_MEDIUM }, .{ "demibold", c.FC_WEIGHT_DEMIBOLD },
        .{ "bold", c.FC_WEIGHT_BOLD },   .{ "black", c.FC_WEIGHT_BLACK },   .{ "regular", c.FC_WEIGHT_REGULAR },
    };
    for (weights) |w| {
        if (std.ascii.eqlIgnoreCase(f[2], w[0])) _ = c.FcPatternAddInteger(pat, c.FC_WEIGHT, w[1]);
    }
    const slants = [_]struct { []const u8, c_int }{
        .{ "r", c.FC_SLANT_ROMAN }, .{ "i", c.FC_SLANT_ITALIC }, .{ "o", c.FC_SLANT_OBLIQUE },
    };
    for (slants) |s| {
        if (std.ascii.eqlIgnoreCase(f[3], s[0])) _ = c.FcPatternAddInteger(pat, c.FC_SLANT, s[1]);
    }
    const px = std.fmt.parseFloat(f64, f[6]) catch 0;
    const pt = std.fmt.parseFloat(f64, f[7]) catch 0;
    if (px > 0) {
        _ = c.FcPatternAddDouble(pat, c.FC_PIXEL_SIZE, px);
    } else if (pt > 0) {
        _ = c.FcPatternAddDouble(pat, c.FC_SIZE, pt / 10);
    }
    return pat;
}

fn parsefontname(name: [*:0]const u8) ?*c.FcPattern {
    if (name[0] == '-') return parsexlfd(std.mem.span(name));
    return c.FcNameParse(name);
}

fn getdouble(pat: ?*c.FcPattern, what: [*:0]const u8) ?f64 {
    var v: f64 = 0;
    return if (c.FcPatternGetDouble(pat, what, 0, &v) == c.FcResultMatch) v else null;
}

fn getint(pat: ?*c.FcPattern, what: [*:0]const u8) ?c_int {
    var v: c_int = 0;
    return if (c.FcPatternGetInteger(pat, what, 0, &v) == c.FcResultMatch) v else null;
}

fn getbool(pat: ?*c.FcPattern, what: [*:0]const u8, default: bool) bool {
    var v: c.FcBool = 0;
    return if (c.FcPatternGetBool(pat, what, 0, &v) == c.FcResultMatch) v != 0 else default;
}

fn setsize(pat: ?*c.FcPattern, px: f64) void {
    _ = c.FcPatternDel(pat, c.FC_PIXEL_SIZE);
    _ = c.FcPatternDel(pat, c.FC_SIZE);
    _ = c.FcPatternAddDouble(pat, c.FC_PIXEL_SIZE, px);
}

fn setstyle(pat: ?*c.FcPattern, style: usize) void {
    if (style == 0) return;
    _ = c.FcPatternDel(pat, c.FC_SLANT);
    _ = c.FcPatternAddInteger(pat, c.FC_SLANT, if (style & ITALIC != 0) c.FC_SLANT_ITALIC else c.FC_SLANT_ROMAN);
    if (style & BOLD != 0) {
        _ = c.FcPatternDel(pat, c.FC_WEIGHT);
        _ = c.FcPatternAddInteger(pat, c.FC_WEIGHT, c.FC_WEIGHT_BOLD);
    }
}

fn substitute(pat: ?*c.FcPattern) void {
    _ = c.FcConfigSubstitute(null, pat, c.FcMatchPattern);
    be.fontdefaults(pat);
    c.FcDefaultSubstitute(pat);
}

// The pattern of the font that text of this style is drawn with.
fn stylepattern(style: usize) ?*c.FcPattern {
    const pat = parsefontname(fontname) orelse return null;
    setsize(pat, fontsize);
    setstyle(pat, style);
    return pat;
}

fn loadtarget(mode: c_uint) i32 {
    return @intCast((mode & 15) << 16);
}

// Opens the font that fontconfig found.
fn openfont(pat: ?*c.FcPattern, style: usize, wantcolor: bool) ?*Font {
    var file: [*c]c.FcChar8 = null;
    if (c.FcPatternGetString(pat, c.FC_FILE, 0, &file) != c.FcResultMatch) return null;
    const px = getdouble(pat, c.FC_PIXEL_SIZE) orelse fontsize;

    var face: c.FT_Face = null;
    if (c.FT_New_Face(ftlib, file, getint(pat, c.FC_INDEX) orelse 0, &face) != 0) return null;

    var load: i32 = c.FT_LOAD_COLOR;
    var mode: c.FT_Render_Mode = c.FT_RENDER_MODE_NORMAL;
    const rgba = getint(pat, c.FC_RGBA) orelse c.FC_RGBA_UNKNOWN;
    const hintstyle = getint(pat, c.FC_HINT_STYLE) orelse c.FC_HINT_FULL;
    if (getbool(pat, c.FC_ANTIALIAS, true)) {
        switch (rgba) {
            c.FC_RGBA_RGB, c.FC_RGBA_BGR => mode = c.FT_RENDER_MODE_LCD,
            c.FC_RGBA_VRGB, c.FC_RGBA_VBGR => mode = c.FT_RENDER_MODE_LCD_V,
            else => {},
        }
        load |= loadtarget(switch (hintstyle) {
            c.FC_HINT_SLIGHT => c.FT_RENDER_MODE_LIGHT,
            c.FC_HINT_FULL => mode,
            else => c.FT_RENDER_MODE_NORMAL,
        });
        if (mode != c.FT_RENDER_MODE_NORMAL)
            _ = c.FT_Library_SetLcdFilter(ftlib, @intCast(getint(pat, c.FC_LCD_FILTER) orelse c.FC_LCD_DEFAULT));
    } else {
        mode = c.FT_RENDER_MODE_MONO;
        load |= loadtarget(mode);
    }
    if (!getbool(pat, c.FC_HINTING, true) or hintstyle == c.FC_HINT_NONE) load |= c.FT_LOAD_NO_HINTING;
    if (getbool(pat, c.FC_AUTOHINT, false)) load |= c.FT_LOAD_FORCE_AUTOHINT;
    const scalable = face.*.face_flags & c.FT_FACE_FLAG_SCALABLE != 0;
    if (scalable and !getbool(pat, c.FC_EMBEDDED_BITMAP, true)) load |= c.FT_LOAD_NO_BITMAP;

    const f = flint.xmalloc(Font, 1);
    f[0] = .{
        .face = face,
        .load = load,
        .mode = mode,
        .bgr = rgba == c.FC_RGBA_BGR or rgba == c.FC_RGBA_VBGR,
        .embolden = getbool(pat, c.FC_EMBOLDEN, false),
        .style = style,
        .color = wantcolor,
    };

    var matrix: [*c]c.FcMatrix = null;
    if (c.FcPatternGetMatrix(pat, c.FC_MATRIX, 0, &matrix) != c.FcResultMatch) matrix = null;
    if (scalable) {
        _ = c.FT_Set_Char_Size(face, 0, @intFromFloat(@round(px * 64)), 0, 0);
        if (matrix) |m| {
            var t = c.FT_Matrix{
                .xx = @intFromFloat(m.*.xx * 0x10000),
                .xy = @intFromFloat(m.*.xy * 0x10000),
                .yx = @intFromFloat(m.*.yx * 0x10000),
                .yy = @intFromFloat(m.*.yy * 0x10000),
            };
            c.FT_Set_Transform(face, &t, null);
        }
    } else if (face.*.num_fixed_sizes > 0) {
        // The smallest size that is large enough, else the largest.
        var best: usize = 0;
        for (0..idx(face.*.num_fixed_sizes)) |i| {
            const have = @as(f64, @floatFromInt(face.*.available_sizes[i].y_ppem)) / 64;
            const old = @as(f64, @floatFromInt(face.*.available_sizes[best].y_ppem)) / 64;
            if (if (old < px) have > old else have >= px and have < old) best = i;
        }
        _ = c.FT_Select_Size(face, @intCast(best));
        if (face.*.face_flags & c.FT_FACE_FLAG_COLOR != 0) {
            f[0].scale = @floatCast(fontsize / (@as(f64, @floatFromInt(face.*.available_sizes[best].y_ppem)) / 64));
        } else if (matrix) |m| {
            f[0].scale = @floatCast(m.*.yy);
        }
    }
    return &f[0];
}

fn closefont(f: *Font) void {
    f.shaper.free();
    f.bitmaps.free();
    _ = c.FT_Done_Face(f.face);
    c.free(f);
}

fn advance(f: *Font, rune: Rune) i32 {
    const gi = c.FT_Get_Char_Index(f.face, rune);
    if (c.FT_Load_Glyph(f.face, gi, f.load & ~@as(i32, c.FT_LOAD_COLOR)) != 0) return 0;
    const adv: f32 = @as(f32, @floatFromInt(f.face.*.glyph.*.advance.x)) * f.scale / 64;
    return @intFromFloat(@round(adv));
}

// The average width of ASCII, which is the width of any for most fonts.
fn cellwidth(f: *Font) i32 {
    const chars = config.ascii_printable;
    var first: c.FT_Fixed = -1;
    const same = for (chars) |ch| {
        var adv: c.FT_Fixed = 0;
        if (c.FT_Get_Advance(f.face, c.FT_Get_Char_Index(f.face, ch), c.FT_LOAD_NO_SCALE, &adv) != 0) break false;
        if (first < 0) first = adv;
        if (adv != first) break false;
    } else true;
    if (same) return advance(f, '0');
    var sum: i32 = 0;
    for (chars) |ch| sum += advance(f, ch);
    return flint.divceil(sum, @intCast(chars.len));
}

/// Loads the fonts at a size in pixels, or 0 for the one in the config.
pub fn loadfonts(name: [*:0]const u8, size: f64) void {
    fontinit();
    unloadfonts();
    fontname = name;
    const pat = parsefontname(name) orelse die("can't open font {s}\n", .{std.mem.span(name)});
    defer c.FcPatternDestroy(pat);
    if (size > 1) {
        setsize(pat, size);
    } else if (getdouble(pat, c.FC_PIXEL_SIZE) == null and getdouble(pat, c.FC_SIZE) == null) {
        setsize(pat, 12);
    }
    substitute(pat);

    var result: c.FcResult = undefined;
    const found = c.FcFontMatch(null, pat, &result);
    defer if (found) |m| c.FcPatternDestroy(m);
    fontsize = if (size > 1) size else getdouble(pat, c.FC_PIXEL_SIZE) orelse 12;
    if (size <= 1) defaultfontsize = fontsize;
    const f = openfont(found, 0, false) orelse die("can't open font {s}\n", .{std.mem.span(name)});
    fonts[0] = f;
    fontsready = true;

    const m = &f.face.*.size.*.metrics;
    const up = @ceil(@as(f32, @floatFromInt(m.ascender)) * f.scale / 64);
    const down = @ceil(@as(f32, @floatFromInt(-m.descender)) * f.scale / 64);
    ascent = @intFromFloat(up);
    const width: f32 = @floatFromInt(cellwidth(f));
    win.cw = @max(1, @as(i32, @intFromFloat(@ceil(width * config.cwscale))));
    win.ch = @max(1, @as(i32, @intFromFloat(@ceil((up + down) * config.chscale))));
    win.cyo = @intFromFloat(@ceil((up + down) * (config.chscale - 1) / 2));
}

pub fn unloadfonts() void {
    if (!fontsready) return;
    fontsready = false;
    for (fallbacks.items) |f| closefont(f);
    fallbacks.clearRetainingCapacity();
    for (&fonts) |*f| {
        if (f.*) |ff| closefont(ff);
        f.* = null;
    }
    shape.forget();
    spares = @splat(0);
    ascii = @splat(@splat(null));
    runes.free();
    runes = .{};
    _ = arena.reset(.free_all);
}

/// Gives back the memory that fontconfig uses. It loads its data again when
/// another font is needed.
pub fn idle() void {
    if (!fontconfigready) return;
    fontconfigready = false;
    c.FcFini();
    _ = c.malloc_trim(0);
}

fn stylefont(style: usize) *Font {
    if (fonts[style]) |f| return f;
    fonts[style] = fonts[0];
    fontinit();

    const pat = stylepattern(style) orelse return fonts[0].?;
    defer c.FcPatternDestroy(pat);
    substitute(pat);
    var result: c.FcResult = undefined;
    const m = c.FcFontMatch(null, pat, &result) orelse return fonts[0].?;
    defer c.FcPatternDestroy(m);
    const f = openfont(m, style, false) orelse return fonts[0].?;
    if (style & ITALIC != 0 and (getint(m, c.FC_SLANT) orelse 0) < c.FC_SLANT_ITALIC) f.bad = true;
    if (style & BOLD != 0 and (getint(m, c.FC_WEIGHT) orelse 0) != c.FC_WEIGHT_BOLD) f.bad = true;
    fonts[style] = f;
    return f;
}

// Opens the next spare font from the config for this style.
fn nextspare(style: usize) ?*Font {
    if (spares[style] < config.font2.len) fontinit();
    while (spares[style] < config.font2.len) {
        const name = config.font2[spares[style]];
        spares[style] += 1;
        const pat = parsefontname(name) orelse continue;
        defer c.FcPatternDestroy(pat);
        // Zooming changes them by as much as the main font.
        if (getdouble(pat, c.FC_PIXEL_SIZE)) |px| setsize(pat, @max(1, px + fontsize - defaultfontsize));
        setstyle(pat, style);
        _ = c.FcPatternAddBool(pat, c.FC_SCALABLE, 1);
        substitute(pat);
        var result: c.FcResult = undefined;
        const m = c.FcFontMatch(null, pat, &result) orelse continue;
        defer c.FcPatternDestroy(m);
        return openfont(m, style, false) orelse continue;
    }
    return null;
}

fn tryfont(f: *Font, rune: Rune) ?Mapped {
    const gi = c.FT_Get_Char_Index(f.face, rune);
    if (gi == 0) return null;
    const m = mapglyph(f, gi);
    // Some color fonts have glyphs in formats that FreeType cannot draw.
    return if (m.bitmap.kind == .empty) null else m;
}

// Asks fontconfig for a font that has rune and uses it if it can draw it.
fn findfont(rune: Rune, style: usize, wantcolor: bool) ?Mapped {
    fontinit();
    const pat = stylepattern(style) orelse return null;
    defer c.FcPatternDestroy(pat);
    const chars = c.FcCharSetCreate();
    defer c.FcCharSetDestroy(chars);
    _ = c.FcCharSetAddChar(chars, rune);
    _ = c.FcPatternAddCharSet(pat, c.FC_CHARSET, chars);
    _ = c.FcPatternAddBool(pat, c.FC_SCALABLE, 1);
    if (wantcolor) _ = c.FcPatternAddBool(pat, c.FC_COLOR, 1);
    substitute(pat);

    var result: c.FcResult = undefined;
    if (c.FcFontMatch(null, pat, &result)) |m| {
        defer c.FcPatternDestroy(m);
        if (usefont(m, rune, style, wantcolor)) |found| return found;
    }
    const set = c.FcFontSort(null, pat, 0, null, &result) orelse return null;
    defer c.FcFontSetDestroy(set);
    var tries: usize = 0;
    for (set.*.fonts[0..idx(set.*.nfont)]) |cand| {
        if (!hasrune(cand, rune)) continue;
        tries += 1;
        if (tries > 8) break;
        const m = c.FcFontRenderPrepare(null, pat, cand) orelse continue;
        defer c.FcPatternDestroy(m);
        if (usefont(m, rune, style, wantcolor)) |found| return found;
    }
    return null;
}

fn hasrune(pat: ?*c.FcPattern, rune: Rune) bool {
    var chars: ?*c.FcCharSet = null;
    return c.FcPatternGetCharSet(pat, c.FC_CHARSET, 0, &chars) == c.FcResultMatch and
        c.FcCharSetHasChar(chars, rune) != 0;
}

fn usefont(pat: ?*c.FcPattern, rune: Rune, style: usize, wantcolor: bool) ?Mapped {
    if (!hasrune(pat, rune) or getbool(pat, c.FC_COLOR, false) != wantcolor) return null;
    const f = openfont(pat, style, wantcolor) orelse return null;
    if (tryfont(f, rune)) |m| {
        fallbacks.append(std.heap.c_allocator, f) catch die("out of memory\n", .{});
        return m;
    }
    closefont(f);
    return null;
}

fn mapglyph(f: *Font, glyph: u32) Mapped {
    return .{ .font = f, .bitmap = getbitmap(f, glyph), .shapes = f.shaper.mayshape(f.face, glyph) };
}

fn findrune(rune: Rune, style: usize, wantcolor: bool) Mapped {
    if (!wantcolor) {
        const f = stylefont(style);
        const gi = c.FT_Get_Char_Index(f.face, rune);
        if (gi != 0) return mapglyph(f, gi);
    }
    for (fallbacks.items) |f| {
        if (f.style != style or f.color != wantcolor) continue;
        if (tryfont(f, rune)) |m| return m;
    }
    if (!wantcolor) {
        while (nextspare(style)) |f| {
            fallbacks.append(std.heap.c_allocator, f) catch die("out of memory\n", .{});
            if (tryfont(f, rune)) |m| return m;
        }
    }
    if (findfont(rune, style, wantcolor)) |m| return m;
    // Better in black and white than not at all.
    if (wantcolor) return lookup(rune, style, false);
    // The box for missing characters.
    return mapglyph(stylefont(style), 0);
}

inline fn lookup(rune: Rune, style: usize, wantcolor: bool) Mapped {
    if (rune < 128 and !wantcolor) {
        if (ascii[style][rune]) |m| return m;
    } else if (runes.get(runekey(rune, style, wantcolor))) |m| {
        return m;
    }
    return lookupnew(rune, style, wantcolor);
}

fn lookupnew(rune: Rune, style: usize, wantcolor: bool) Mapped {
    @branchHint(.cold);
    const m = findrune(rune, style, wantcolor);
    if (rune < 128 and !wantcolor) ascii[style][rune] = m else runes.put(runekey(rune, style, wantcolor), m);
    return m;
}

inline fn runekey(rune: Rune, style: usize, wantcolor: bool) u32 {
    return (rune & 0x1fffff) | @as(u32, @intCast(style)) << 21 | @as(u32, @intFromBool(wantcolor)) << 23;
}

const nobitmap: Bitmap = .{};

fn getbitmap(f: *Font, glyph: u32) *const Bitmap {
    if (f.bitmaps.get(glyph)) |b| return b;
    const b = rasterize(f, glyph) orelse &nobitmap;
    f.bitmaps.put(glyph, b);
    return b;
}

fn newbitmap(b: Bitmap) *Bitmap {
    const a = arena.allocator();
    const out = a.create(Bitmap) catch die("out of memory\n", .{});
    out.* = b;
    out.stride = (idx(b.w) + 7) & ~@as(usize, 7);
    const n = out.stride * idx(b.h) * @as(usize, if (b.kind == .gray) 1 else 4);
    const data = a.alignedAlloc(u8, .@"8", n) catch die("out of memory\n", .{});
    @memset(data, 0);
    out.data = data.ptr;
    return out;
}

fn rasterize(f: *Font, glyph: u32) ?*const Bitmap {
    if (c.FT_Load_Glyph(f.face, glyph, f.load) != 0) return null;
    const slot = f.face.*.glyph;
    const isbitmap = slot.*.format == c.FT_GLYPH_FORMAT_BITMAP;
    if (f.embolden) c.FT_GlyphSlot_Embolden(slot);
    if (!isbitmap and c.FT_Render_Glyph(slot, f.mode) != 0) return null;
    const src = &slot.*.bitmap;
    if (src.width == 0 or src.rows == 0) return null;

    const pitch: isize = src.pitch;
    const w: i32 = @intCast(src.width);
    const h: i32 = @intCast(src.rows);
    var b = Bitmap{ .kind = .gray, .x = slot.*.bitmap_left, .y = slot.*.bitmap_top, .w = w, .h = h };
    switch (src.pixel_mode) {
        c.FT_PIXEL_MODE_MONO, c.FT_PIXEL_MODE_GRAY => {},
        c.FT_PIXEL_MODE_LCD => {
            b.kind = .lcd;
            b.w = @divTrunc(w, 3);
        },
        c.FT_PIXEL_MODE_LCD_V => {
            b.kind = .lcd;
            b.h = @divTrunc(h, 3);
        },
        c.FT_PIXEL_MODE_BGRA => b.kind = .color,
        else => return null,
    }
    const out = newbitmap(b);
    for (0..idx(out.h)) |y| {
        const lines: isize = if (src.pixel_mode == c.FT_PIXEL_MODE_LCD_V) 3 else 1;
        const s: [*]const u8 = @ptrFromInt(@as(usize, @bitCast(@as(isize, @bitCast(@intFromPtr(src.buffer))) + @as(isize, @intCast(y)) * lines * pitch)));
        const d = out.data + y * out.stride * @as(usize, if (b.kind == .gray) 1 else 4);
        for (0..idx(out.w)) |x| {
            switch (src.pixel_mode) {
                c.FT_PIXEL_MODE_MONO => d[x] = if (s[x / 8] >> @intCast(7 - x % 8) & 1 != 0) 255 else 0,
                c.FT_PIXEL_MODE_GRAY => d[x] = s[x],
                c.FT_PIXEL_MODE_BGRA => d[x * 4 ..][0..4].* = s[x * 4 ..][0..4].*,
                else => {
                    const step: usize = if (lines == 3) idx(pitch) else 1;
                    const at = if (lines == 3) x else x * 3;
                    const r = s[at + step * @as(usize, if (f.bgr) 2 else 0)];
                    const g = s[at + step];
                    const bl = s[at + step * @as(usize, if (f.bgr) 0 else 2)];
                    d[x * 4 ..][0..4].* = .{ bl, g, r, @max(r, g, bl) };
                },
            }
        }
    }
    if (!isbitmap) return out;
    var by = f.scale;
    // Color glyphs are emoji, which have two cells.
    if (out.kind == .color) by = @min(by, @as(f32, @floatFromInt(2 * win.cw)) / @as(f32, @floatFromInt(out.w)));
    return if (@abs(by - 1) < 0.01) out else resize(out, by);
}

// Scales a bitmap down or up, averaging the pixels that end up in one.
fn resize(b: *const Bitmap, by: f32) *const Bitmap {
    const fw: f32 = @floatFromInt(b.w);
    const fh: f32 = @floatFromInt(b.h);
    const out = newbitmap(.{
        .kind = b.kind,
        .x = @intFromFloat(@round(@as(f32, @floatFromInt(b.x)) * by)),
        .y = @intFromFloat(@round(@as(f32, @floatFromInt(b.y)) * by)),
        .w = @max(1, @as(i32, @intFromFloat(@round(fw * by)))),
        .h = @max(1, @as(i32, @intFromFloat(@round(fh * by)))),
    });
    const n: usize = if (b.kind == .gray) 1 else 4;
    const sx = fw / @as(f32, @floatFromInt(out.w));
    const sy = fh / @as(f32, @floatFromInt(out.h));
    for (0..idx(out.h)) |y| {
        const y0 = @as(f32, @floatFromInt(y)) * sy;
        for (0..idx(out.w)) |x| {
            const x0 = @as(f32, @floatFromInt(x)) * sx;
            var sum: [4]f32 = @splat(0);
            var total: f32 = 0;
            var py = @floor(y0);
            while (py < @min(y0 + sy, fh)) : (py += 1) {
                const wy = @min(py + 1, y0 + sy) - @max(py, y0);
                var px = @floor(x0);
                while (px < @min(x0 + sx, fw)) : (px += 1) {
                    const weight = wy * (@min(px + 1, x0 + sx) - @max(px, x0));
                    const s = b.data + (@as(usize, @intFromFloat(py)) * b.stride + @as(usize, @intFromFloat(px))) * n;
                    for (0..n) |k| sum[k] += weight * @as(f32, @floatFromInt(s[k]));
                    total += weight;
                }
            }
            if (total <= 0) continue;
            for (0..n) |k| out.data[(y * out.stride + x) * n + k] = @intFromFloat(@min(255, @round(sum[k] / total)));
        }
    }
    return out;
}

// Text.

const Colors = struct { fg: u32, bg: u32 };

fn cellcolors(g: Glyph, selected: bool) Colors {
    var mode = g.mode;
    if (selected) mode ^= flint.ATTR_REVERSE;
    const style = styleof(mode);
    const basefg = if (style != 0 and stylefont(style).bad) config.defaultattr else g.fg;

    var fg = color(basefg);
    var bg = color(g.bg);
    if (isSet(be.MODE_REVERSE)) {
        fg = if (basefg == config.defaultfg) colors[config.defaultbg] else invert(fg);
        bg = if (g.bg == config.defaultbg) colors[config.defaultfg] else invert(bg);
    }
    if ((mode & flint.ATTR_BOLD_FAINT) == flint.ATTR_FAINT) fg = (fg & 0xff000000) | (fg >> 1 & 0x7f7f7f);
    if (mode & flint.ATTR_REVERSE != 0) std.mem.swap(u32, &fg, &bg);
    if (mode & flint.ATTR_BLINK != 0 and isSet(be.MODE_BLINK)) fg = bg;
    if (mode & flint.ATTR_INVISIBLE != 0) fg = bg;
    return .{ .fg = fg, .bg = bg };
}

inline fn styleof(mode: u16) usize {
    comptime std.debug.assert(flint.ATTR_BOLD == BOLD and flint.ATTR_ITALIC >> 1 == ITALIC);
    return (mode & flint.ATTR_BOLD) | (mode & flint.ATTR_ITALIC) >> 1;
}

// The colors of every cell in the line being drawn.
var rowcolors: []Colors = &.{};

fn isblank(u: Rune) bool {
    return u <= ' ' or u == 0xa0 or flint.between(u, 0x2000, 0x200a) or u == 0x202f or u == 0x205f or u == 0x3000 or
        flint.between(u, 0x200b, 0x200f) or flint.between(u, 0xfe00, 0xfe0f);
}

/// Draws the line l in row y of the window, which is -1 for the one that
/// smooth scrolling shows part of. fgonly leaves the background alone.
pub fn drawline(l: Line, y: i32, fgonly: bool) void {
    const bpx = config.borderpx;
    const top = bpx + y * win.ch + flint.scrolloffset();
    clip = .{ @max(top, bpx), @min(top + win.ch, bpx + win.th, surf.h) };
    if (clip[0] >= clip[1]) return;
    damage.add(clip[0], clip[1]);

    const cols = idx(flint.term.col);
    if (rowcolors.len < cols) {
        if (rowcolors.len > 0) c.free(rowcolors.ptr);
        rowcolors = flint.xmalloc(Colors, cols)[0..cols];
    }
    const sel = flint.selectedcols(y);
    const used = @min(cols, if (sel != null) cols else idx(flint.lineinfo(l).used));

    // Runs of cells mostly look the same.
    const same: flint.CellVec = .{ 0, 0xffff, 0xffffffff, 0xffffffff };
    var last: flint.CellVec = undefined;
    var lastsel = false;
    for (rowcolors[0..used], 0..) |*rc, x| {
        const v = flint.cellvec(&l[x]) & same;
        const issel = if (sel) |s| x >= s[0] and x <= s[1] else false;
        if (x > 0 and issel == lastsel and @reduce(.And, v == last)) {
            rc.* = rowcolors[x - 1];
        } else {
            rc.* = cellcolors(l[x], issel);
            last = v;
            lastsel = issel;
        }
    }

    if (!fgonly) {
        const bg = clearcolor();
        var x: usize = 0;
        while (x < used) {
            var e = x + 1;
            while (e < used and rowcolors[e].bg == rowcolors[x].bg) e += 1;
            fill(cellx(x), top, cellx(e), top + win.ch, rowcolors[x].bg);
            x = e;
        }
        fill(0, top, bpx, top + win.ch, bg);
        fill(cellx(used), top, surf.w, top + win.ch, bg);
    }

    const base = top + win.cyo + ascent;
    var x: usize = 0;
    while (x < used) {
        const g = l[x];
        const fg = rowcolors[x].fg;
        if (g.mode & (flint.ATTR_UNDERLINE | flint.ATTR_STRUCK) != 0) drawrules(g.mode, x, 1, top, fg);
        // Hidden text, mostly; drawing it shows at most where it is.
        if (isblank(g.u) and g.ext == 0 or fg == rowcolors[x].bg) {
            x += 1;
            continue;
        }
        if (g.mode & flint.ATTR_BOXDRAW != 0) {
            drawbox(g, x, top, rowcolors[x]);
            x += 1;
            continue;
        }
        const m = lookup(g.u, styleof(g.mode), flint.wantscolor(g));
        if (g.ext != 0) {
            drawcluster(m.font, g, cellx(x), base, fg);
            x += 1;
        } else if (m.shapes) {
            x = drawshaped(l, x, used, m.font, top, base);
        } else {
            drawbitmap(m.bitmap, cellx(x), base, fg);
            x += 1;
        }
    }
}

inline fn cellx(x: usize) i32 {
    return config.borderpx + @as(i32, @intCast(x)) * win.cw;
}

fn drawrules(mode: u16, x: usize, n: i32, top: i32, fg: u32) void {
    const x0 = cellx(x);
    const x1 = x0 + n * win.cw;
    if (mode & flint.ATTR_UNDERLINE != 0) {
        const y = top + @min(win.cyo + ascent + 1, win.ch - 1);
        fill(x0, y, x1, y + 1, fg);
    }
    if (mode & flint.ATTR_STRUCK != 0) {
        const y = top + win.cyo + @divTrunc(2 * ascent, 3);
        fill(x0, y, x1, y + 1, fg);
    }
}

const BoxPainter = struct {
    col: Colors,

    pub fn rect(p: BoxPainter, x: i32, y: i32, w: i32, h: i32) void {
        fill(x, y, x + w, y + h, p.col.fg);
    }

    pub fn shade(p: BoxPainter, x: i32, y: i32, w: i32, h: i32, d: i32) void {
        var v: u32 = 0xff000000;
        const n: u32 = @intCast(d);
        inline for (.{ 0, 8, 16 }) |sh|
            v |= (((p.col.fg >> sh & 0xff) * n + (p.col.bg >> sh & 0xff) * (4 - n) + 2) / 4) << sh;
        fill(x, y, x + w, y + h, v);
    }
};

fn drawbox(g: Glyph, x: usize, top: i32, col: Colors) void {
    const w = win.cw * @as(i32, if (g.mode & flint.ATTR_WIDE != 0) 2 else 1);
    boxdraw.drawbox(BoxPainter{ .col = col }, cellx(x), top, w, win.ch, boxdraw.boxdrawindex(&g));
}

// A cell with more than one character: emoji sequences become the one glyph
// the font has for them, and combining marks are placed over their base.
fn drawcluster(f: *Font, g: Glyph, x: i32, base: i32, fg: u32) void {
    var buf: [64]u32 = undefined;
    buf[0] = g.u;
    const extra = flint.clusterrunes(g.ext);
    const n = @min(extra.len, buf.len - 1);
    @memcpy(buf[1 .. n + 1], extra[0..n]);
    const out = f.shaper.shape(f.face, buf[0 .. n + 1], true);
    if (out.len == 0) return drawbitmap(lookup(g.u, f.style, f.color).bitmap, x, base, fg);
    for (out) |s| drawbitmap(getbitmap(f, s.glyph), x + s.dx, base - s.dy, fg);
}

// Draws the word around cell start, from there on, with the ligatures that
// the font has for it. Returns where it ends.
fn drawshaped(l: Line, start: usize, used: usize, f: *Font, top: i32, base: i32) usize {
    const col = rowcolors[start];
    const mode = l[start].mode & ~flint.ATTR_WRAP;
    const Word = struct {
        fn has(ll: Line, x: usize, m: u16, colors_: Colors, font: *Font) bool {
            const g = ll[x];
            return g.mode & ~flint.ATTR_WRAP == m and g.ext == 0 and !isblank(g.u) and
                std.meta.eql(rowcolors[x], colors_) and lookup(g.u, styleof(m), flint.wantscolor(g)).font == font;
        }
    };
    var from = start;
    while (from > 0 and Word.has(l, from - 1, mode, col, f)) from -= 1;
    var end = start + 1;
    while (end < used and Word.has(l, end, mode, col, f)) end += 1;
    // Rules for ligatures may look at what is next to them.
    const a = if (from > 0 and l[from - 1].u == ' ' and l[from - 1].ext == 0) from - 1 else from;
    const b = if (end < used and l[end].u == ' ' and l[end].ext == 0) end + 1 else end;

    if (wordbuf.len < b - a) {
        if (wordbuf.len > 0) c.free(wordbuf.ptr);
        const n = @max(b - a, 256);
        wordbuf = flint.xmalloc(u32, n)[0..n];
    }
    for (wordbuf[0 .. b - a], l[a..b]) |*u, g| u.* = g.u;

    for (start + 1..end) |x| {
        if (mode & (flint.ATTR_UNDERLINE | flint.ATTR_STRUCK) != 0) drawrules(mode, x, 1, top, col.fg);
    }
    const out = f.shaper.shape(f.face, wordbuf[0 .. b - a], false);
    if (out.len == 0) {
        for (start..end) |x| drawbitmap(lookup(l[x].u, styleof(mode), false).bitmap, cellx(x), base, col.fg);
        return end;
    }
    for (out) |s| {
        const x = a + s.cell;
        if (x < start or x >= end) continue;
        drawbitmap(getbitmap(f, s.glyph), cellx(x) + s.dx, base - s.dy, col.fg);
    }
    return end;
}

var wordbuf: []u32 = &.{};

// The cursor.

/// Identifies what the cursor looks like, to notice when that changes.
pub fn cursorlook() u32 {
    if (isSet(be.MODE_HIDE) or !isSet(be.MODE_FOCUSED)) return 0;
    const hidden = cursorblinks() and isSet(be.MODE_BLINK);
    return 1 | @as(u32, @intCast(win.cursor)) << 1 | @as(u32, @intFromBool(hidden)) << 5;
}

pub fn cursorblinks() bool {
    return switch (win.cursor) {
        0, 1, 3, 5, 7 => true,
        else => false,
    };
}

/// Draws the cursor over cell g of a line that was just drawn.
pub fn drawcursor(cx: i32, cy: i32, g_in: Glyph) void {
    const look = cursorlook();
    if (look == 0 or look >> 5 != 0) return;

    var g = g_in;
    g.mode &= flint.ATTR_BOLD | flint.ATTR_ITALIC | flint.ATTR_UNDERLINE | flint.ATTR_STRUCK |
        flint.ATTR_WIDE | flint.ATTR_BOXDRAW;
    const selected = flint.selected(cx, cy);
    const block = win.cursor <= 2;
    const col: Colors = if (!isSet(be.MODE_REVERSE)) .{
        .fg = colors[if (selected) config.defaultfg else config.defaultbg] | 0xff000000,
        .bg = colors[if (selected) config.defaultrcs else config.defaultcs],
    } else if (block) .{
        .fg = invert(colors[config.defaultfg]),
        .bg = invert(colors[if (selected) config.defaultrcs else config.defaultcs]),
    } else .{
        .fg = 0,
        .bg = colors[if (selected) config.defaultcs else config.defaultrcs],
    };

    const top = config.borderpx + cy * win.ch;
    clip = .{ top, @min(top + win.ch, surf.h) };
    damage.add(clip[0], clip[1]);
    const x = idx(cx);
    const x0 = cellx(x);
    const thick: i32 = @intCast(config.cursorthickness);
    switch (win.cursor) {
        0, 1, 2 => {
            const n: i32 = if (g.mode & flint.ATTR_WIDE != 0) 2 else 1;
            fill(x0, top, x0 + n * win.cw, top + win.ch, col.bg);
            drawrules(g.mode, x, n, top, col.fg);
            if (isblank(g.u) and g.ext == 0) return;
            if (g.mode & flint.ATTR_BOXDRAW != 0) return drawbox(g, x, top, col);
            const m = lookup(g.u, styleof(g.mode), flint.wantscolor(g));
            const base = top + win.cyo + ascent;
            if (g.ext != 0) drawcluster(m.font, g, x0, base, col.fg) else drawbitmap(m.bitmap, x0, base, col.fg);
        },
        3, 4 => fill(x0, top + win.ch - thick, x0 + win.cw, top + win.ch, col.bg),
        5, 6 => fill(x0, top, x0 + thick, top + win.ch, col.bg),
        else => {},
    }
}

/// Copies n rows of text from row src to row dst.
pub fn moverows(src: i32, dst: i32, n: i32) void {
    const w = idx(surf.w);
    const bpx = config.borderpx;
    const len = idx(n * win.ch) * w;
    const from = idx(bpx + src * win.ch) * w;
    const to = idx(bpx + dst * win.ch) * w;
    @memmove(surf.px[to .. to + len], surf.px[from .. from + len]);
    damage.add(bpx + dst * win.ch, bpx + (dst + n) * win.ch);
}

// Images.

pub const Pixmap = struct {
    refs: u32 = 1,
    w: u32,
    h: u32,
    /// Premultiplied, from malloc.
    px: [*]u32,
    isopaque: bool,

    /// Takes over px.
    pub fn create(px: [*]u32, w: u32, h: u32) *Pixmap {
        var all: u32 = 0xffffffff;
        for (px[0 .. @as(usize, w) * h]) |v| all &= v;
        const p = flint.xmalloc(Pixmap, 1);
        p[0] = .{ .w = w, .h = h, .px = px, .isopaque = all >> 24 == 255 };
        return &p[0];
    }

    pub fn ref(p: *Pixmap) *Pixmap {
        p.refs += 1;
        return p;
    }

    pub fn unref(p: *Pixmap) void {
        p.refs -= 1;
        if (p.refs > 0) return;
        c.free(p.px);
        c.free(p);
    }
};

/// Draws the w by h pixels from (sx, sy) on of an image at (px, py) in the
/// text area, leaving out what is outside of it.
pub fn drawimage(p: *const Pixmap, sx: i32, sy: i32, w: i32, h: i32, px: i32, py: i32) void {
    const bpx = config.borderpx;
    const dx = bpx + px;
    const dy = bpx + py;
    const x0 = @max(dx, bpx);
    const y0 = @max(dy, bpx);
    const x1 = @min(dx + w, bpx + win.tw, surf.w);
    const y1 = @min(dy + h, bpx + win.th, surf.h);
    if (x1 <= x0 or y1 <= y0) return;
    damage.add(y0, y1);

    const n = idx(x1 - x0);
    for (idx(y0)..idx(y1)) |y| {
        const src = p.px + (y - idx(y0) + idx(y0 - dy + sy)) * p.w + idx(x0 - dx + sx);
        const dst = surf.px + y * idx(surf.w) + idx(x0);
        if (p.isopaque) {
            @memcpy(dst[0..n], src[0..n]);
            continue;
        }
        for (dst[0..n], src[0..n]) |*d, s| {
            const a = 255 - (s >> 24);
            // Two channels at a time.
            const rb = (d.* & 0xff00ff) * a + 0x800080;
            const ag = (d.* >> 8 & 0xff00ff) * a + 0x800080;
            d.* = s +% (((rb + (rb >> 8 & 0xff00ff)) >> 8 & 0xff00ff) | ((ag + (ag >> 8 & 0xff00ff)) & 0xff00ff00));
        }
    }
}
