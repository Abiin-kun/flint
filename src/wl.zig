const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");
const config = @import("config.zig");
const be = @import("backend.zig");
const boxdraw = @import("boxdraw.zig");
const conffile = @import("conffile.zig");
const hb = @import("hb.zig").Shaper(*Font, fontface, fontunface, Spec, addextra);

const Glyph = flint.Glyph;
const Line = flint.Line;
const Rune = flint.Rune;
const Arg = flint.Arg;
const die = flint.die;
const between = flint.between;
const limit = flint.limit;
const timediff = flint.timediff;

const MODE_VISIBLE = be.MODE_VISIBLE;
const MODE_FOCUSED = be.MODE_FOCUSED;
const MODE_REVERSE = be.MODE_REVERSE;
const MODE_HIDE = be.MODE_HIDE;
const MODE_BLINK = be.MODE_BLINK;
const MODE_FOCUS = be.MODE_FOCUS;
const MODE_BRCKTPASTE = be.MODE_BRCKTPASTE;
const MODE_NUMLOCK = be.MODE_NUMLOCK;
const MODE_MOUSE = be.MODE_MOUSE;

inline fn idx(i: anytype) usize {
    return @intCast(i);
}

const TermWindow = struct {
    tw: i32 = 0,
    th: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    ch: i32 = 0,
    cw: i32 = 0,
    cyo: i32 = 0,
    mode: u32 = 0,
    cursor: i32 = 0,
};

var win: TermWindow = .{};

inline fn isSet(flag: u32) bool {
    return (win.mode & flag) != 0;
}

const ShmBuf = struct {
    wlbuf: ?*c.struct_wl_buffer = null,
    data: ?[*]u8 = null,
    surf: ?*c.cairo_surface_t = null,
    cr: ?*c.cairo_t = null,
    size: usize = 0,
    stride: usize = 0,
    w: i32 = 0,
    h: i32 = 0,
    busy: bool = false,
    stale: bool = false,
    damage: be.Damage = .{ .full = true },
};

const OfferInfo = struct {
    offer: ?*anyopaque = null,
    rank: usize = std.math.maxInt(usize),
};

var display: ?*c.struct_wl_display = null;
var registry: ?*c.struct_wl_registry = null;
var compositor: ?*c.struct_wl_compositor = null;
var shm: ?*c.struct_wl_shm = null;
var wm_base: ?*c.struct_xdg_wm_base = null;
var seat: ?*c.struct_wl_seat = null;
var keyboard: ?*c.struct_wl_keyboard = null;
var pointer: ?*c.struct_wl_pointer = null;
var ddm: ?*c.struct_wl_data_device_manager = null;
var ddev: ?*c.struct_wl_data_device = null;
var psm: ?*c.struct_zwp_primary_selection_device_manager_v1 = null;
var pdev: ?*c.struct_zwp_primary_selection_device_v1 = null;
var decoman: ?*c.struct_zxdg_decoration_manager_v1 = null;
var deco: ?*c.struct_zxdg_toplevel_decoration_v1 = null;

var surface: ?*c.struct_wl_surface = null;
var xsurface: ?*c.struct_xdg_surface = null;
var toplevel: ?*c.struct_xdg_toplevel = null;
var frame_cb: ?*c.struct_wl_callback = null;
var need_present = false;
var committed = false;
var configured = false;
var running = false;
var closed = false;
var wakeup = false;
var pending_w: i32 = 0;
var pending_h: i32 = 0;
var needs_resize = false;

var buffers: [2]ShmBuf = .{ .{}, .{} };
var active_buf: ?*ShmBuf = null;
var last_buf: ?*ShmBuf = null;
var shm_counter: u32 = 0;

var cursor_theme: ?*c.struct_wl_cursor_theme = null;
var cursor_image: ?*c.struct_wl_cursor_image = null;
var cursor_surface: ?*c.struct_wl_surface = null;
var cursor_loaded = false;

var last_serial: u32 = 0;

var xkb_ctx: ?*c.struct_xkb_context = null;
var xkb_keymap: ?*c.struct_xkb_keymap = null;
var xkb_state: ?*c.struct_xkb_state = null;
var compose_state: ?*c.struct_xkb_compose_state = null;
var compose_inited = false;
var mod_indices: [modnames.len]c.xkb_mod_index_t = @splat(c.XKB_MOD_INVALID);
var cached_modmask: u32 = 0;

var repeat_fd: c_int = -1;
var repeat_rate: i32 = 25;
var repeat_delay: i32 = 600;
var repeat_key: u32 = 0;

var ptr_x: f64 = 0;
var ptr_y: f64 = 0;
var buttons_down: u32 = 0;
var scroll_acc: f64 = 0;
var axis_finger = false;

var primary_text: ?[*:0]u8 = null;
var clipboard_text: ?[*:0]u8 = null;
var clip_source: ?*c.struct_wl_data_source = null;
var prim_source: ?*c.struct_zwp_primary_selection_source_v1 = null;
var clip_offer: ?*c.struct_wl_data_offer = null;
var prim_offer: ?*c.struct_zwp_primary_selection_offer_v1 = null;
var offers: [16]OfferInfo = @splat(.{});

var tclick1: c.struct_timespec = .{};
var tclick2: c.struct_timespec = .{};
var cursorblinks = false;

const text_mimes = [_][*:0]const u8{ "text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING" };

const Color = struct {
    red: u16 = 0,
    green: u16 = 0,
    blue: u16 = 0,
    alpha: u16 = 0xffff,
};

var colors: [*]Color = undefined;
var ncolors: usize = 0;
var colors_loaded = false;

const NamedColor = struct { name: []const u8, rgb: u24 };

const named_colors = [_]NamedColor{
    .{ .name = "black", .rgb = 0x000000 },     .{ .name = "white", .rgb = 0xffffff },
    .{ .name = "red", .rgb = 0xff0000 },       .{ .name = "green", .rgb = 0x00ff00 },
    .{ .name = "blue", .rgb = 0x0000ff },      .{ .name = "yellow", .rgb = 0xffff00 },
    .{ .name = "magenta", .rgb = 0xff00ff },   .{ .name = "cyan", .rgb = 0x00ffff },
    .{ .name = "gray", .rgb = 0xbebebe },      .{ .name = "grey", .rgb = 0xbebebe },
    .{ .name = "orange", .rgb = 0xffa500 },    .{ .name = "purple", .rgb = 0xa020f0 },
    .{ .name = "brown", .rgb = 0xa52a2a },     .{ .name = "pink", .rgb = 0xffc0cb },
    .{ .name = "gray50", .rgb = 0x7f7f7f },    .{ .name = "grey50", .rgb = 0x7f7f7f },
    .{ .name = "darkgray", .rgb = 0xa9a9a9 },  .{ .name = "darkgrey", .rgb = 0xa9a9a9 },
    .{ .name = "lightgray", .rgb = 0xd3d3d3 }, .{ .name = "lightgrey", .rgb = 0xd3d3d3 },
};

fn hexdigits(s: []const u8) ?u16 {
    if (s.len == 0 or s.len > 4) return null;
    var v: u32 = 0;
    for (s) |ch| {
        v = v * 16 + (std.fmt.charToDigit(ch, 16) catch return null);
    }
    const max: u32 = (@as(u32, 1) << @intCast(s.len * 4)) - 1;
    return @intCast(v * 0xffff / max);
}

fn parsecolor(name_z: [*:0]const u8) ?Color {
    const name = std.mem.span(name_z);
    if (name.len > 1 and name[0] == '#') {
        const hex = name[1..];
        if (hex.len % 3 != 0 or hex.len > 12) return null;
        const n = hex.len / 3;
        return .{
            .red = hexdigits(hex[0..n]) orelse return null,
            .green = hexdigits(hex[n .. 2 * n]) orelse return null,
            .blue = hexdigits(hex[2 * n ..]) orelse return null,
        };
    }
    if (std.mem.startsWith(u8, name, "rgb:")) {
        var it = std.mem.splitScalar(u8, name[4..], '/');
        const r = hexdigits(it.next() orelse return null) orelse return null;
        const g = hexdigits(it.next() orelse return null) orelse return null;
        const b = hexdigits(it.next() orelse return null) orelse return null;
        return .{ .red = r, .green = g, .blue = b };
    }
    for (named_colors) |nc| {
        if (std.ascii.eqlIgnoreCase(nc.name, name)) {
            return .{
                .red = @as(u16, @truncate(nc.rgb >> 16)) * 257,
                .green = @as(u16, @truncate((nc.rgb >> 8) & 0xff)) * 257,
                .blue = @as(u16, @truncate(nc.rgb & 0xff)) * 257,
            };
        }
    }
    return null;
}

inline fn sixd_to_16bit(v: i32) u16 {
    return if (v == 0) 0 else @intCast(0x3737 + 0x2828 * v);
}

fn loadcolor(i: i32, name_in: ?[*:0]const u8) ?Color {
    var name = name_in;
    if (name == null) {
        if (between(i, 16, 255)) {
            var col = Color{};
            if (i < 6 * 6 * 6 + 16) {
                col.red = sixd_to_16bit(@mod(@divTrunc(i - 16, 36), 6));
                col.green = sixd_to_16bit(@mod(@divTrunc(i - 16, 6), 6));
                col.blue = sixd_to_16bit(@mod(i - 16, 6));
            } else {
                col.red = @intCast(0x0808 + 0x0a0a * (i - (6 * 6 * 6 + 16)));
                col.green = col.red;
                col.blue = col.red;
            }
            return col;
        }
        if (i < 0 or i >= config.colorname.len) return null;
        name = config.colorname[idx(i)];
    }
    return parsecolor(name orelse return null);
}

pub fn xloadcols() void {
    if (!colors_loaded) {
        ncolors = @max(config.colorname.len, 256);
        colors = flint.xmalloc(Color, ncolors);
    }
    for (0..ncolors) |i| {
        colors[i] = loadcolor(@intCast(i), null) orelse blk: {
            if (i < config.colorname.len and config.colorname[i] != null)
                std.debug.print("flint: could not parse color '{s}'\n", .{std.mem.span(config.colorname[i].?)});
            break :blk Color{};
        };
    }
    if (be.opt_alpha) |a| config.alpha = c.strtof(a, null);
    colors[config.defaultbg].alpha = @intFromFloat(0xffff * limit(config.alpha, 0, 1));
    colors_loaded = true;
}

pub fn xsetcolorname(i: i32, name: ?[*:0]const u8) bool {
    if (i < 0 or i >= ncolors) return true;
    const col = loadcolor(i, name) orelse return true;
    colors[idx(i)] = col;
    if (i == config.defaultbg)
        colors[config.defaultbg].alpha = @intFromFloat(0xffff * limit(config.alpha, 0, 1));
    return false;
}

fn truecolor(v: u32) Color {
    return .{
        .red = @as(u16, @truncate((v >> 16) & 0xff)) * 257,
        .green = @as(u16, @truncate((v >> 8) & 0xff)) * 257,
        .blue = @as(u16, @truncate(v & 0xff)) * 257,
    };
}

var pending: be.Damage = .{ .full = true };
var cr: ?*c.cairo_t = null;
var last_sf: ?*c.cairo_scaled_font_t = null;

fn updateOpaqueRegion() void {
    const surf = surface orelse return;
    const comp = compositor orelse return;
    if (config.alpha >= 1.0) {
        const reg = c.wl_compositor_create_region(comp);
        c.wl_region_add(reg, 0, 0, win.w, win.h);
        c.wl_surface_set_opaque_region(surf, reg);
        c.wl_region_destroy(reg);
    } else {
        c.wl_surface_set_opaque_region(surf, null);
    }
}

fn setsource(col: *const Color) void {
    c.cairo_set_source_rgba(cr, @as(f64, @floatFromInt(col.red)) / 65535.0, @as(f64, @floatFromInt(col.green)) / 65535.0, @as(f64, @floatFromInt(col.blue)) / 65535.0, @as(f64, @floatFromInt(col.alpha)) / 65535.0);
}

fn fillrect(col: *const Color, x: i32, y: i32, w: i32, h: i32) void {
    if (w <= 0 or h <= 0) return;
    pending.add(y, y + h);
    c.cairo_set_operator(cr, c.CAIRO_OPERATOR_SOURCE);
    setsource(col);
    c.cairo_rectangle(cr, @floatFromInt(x), @floatFromInt(y), @floatFromInt(w), @floatFromInt(h));
    c.cairo_fill(cr);
    c.cairo_set_operator(cr, c.CAIRO_OPERATOR_OVER);
}

fn xclear(x1: i32, y1: i32, x2: i32, y2: i32) void {
    fillrect(&colors[if (isSet(MODE_REVERSE)) config.defaultfg else config.defaultbg], x1, y1, x2 - x1, y2 - y1);
}

pub fn xclearborders() void {
    if (cr == null) return;
    xclear(0, 0, win.w, config.borderpx);
    xclear(0, config.borderpx + win.th, win.w, win.h);
}

pub fn xclearwin() void {
    if (cr != null) {
        xclear(0, 0, win.w, win.h);
    } else {
        pending.setfull();
        for (&buffers) |*b| b.damage.setfull();
    }
}

const Font = struct {
    height: i32 = 0,
    width: i32 = 0,
    ascent: i32 = 0,
    descent: i32 = 0,
    px: f64 = 12,
    badslant: bool = false,
    badweight: bool = false,
    loaded: bool = false,
    sf: ?*c.cairo_scaled_font_t = null,
    pattern: ?*c.FcPattern = null,
    set: [*c]c.FcFontSet = null,
    ascii_glyphs: [128]u32 = @splat(0),
};

fn fontface(f: *Font) c.FT_Face {
    return c.cairo_ft_scaled_font_lock_face(f.sf);
}

fn fontunface(f: *Font) void {
    c.cairo_ft_scaled_font_unlock_face(f.sf);
}

inline fn fontCharIndex(f: *Font, rune: Rune) c_ulong {
    if (rune < 128) return f.ascii_glyphs[rune];
    const face = c.cairo_ft_scaled_font_lock_face(f.sf);
    defer c.cairo_ft_scaled_font_unlock_face(f.sf);
    return c.FT_Get_Char_Index(face, rune);
}

const FRC_NORMAL = 0;
const FRC_ITALIC = 1;
const FRC_BOLD = 2;
const FRC_ITALICBOLD = 3;
const FRC_COLOR = 4;

const Fallback = struct {
    font: *Font,
    flags: i32,
    unicodep: Rune,
};

const FRC_CACHE_SIZE = 1024;
const FRC_EMPTY: u32 = std.math.maxInt(u32);
const FRC_TOFU: u32 = std.math.maxInt(u32) - 1;
const FrcCacheEntry = struct {
    rune: Rune = 0,
    flags: i32 = 0,
    frc_idx: u32 = FRC_EMPTY,
    glyph: u32 = 0,
};

var dfont: Font = .{};
var bfont: Font = .{};
var ifont: Font = .{};
var ibfont: Font = .{};
var base_pattern: ?*c.FcPattern = null;
var spare_loaded = false;
var frc: ?[*]Fallback = null;
var frclen: usize = 0;
var frccap: usize = 0;
var frc_cache: [FRC_CACHE_SIZE]FrcCacheEntry = @splat(.{});
var usedfont: [*:0]const u8 = "";
var usedfontsize: f64 = 0;
var defaultfontsize: f64 = 0;

const Spec = struct {
    font: *Font,
    glyph: c_ulong,
    x: f64,
    y: f64,
};

var specbuf: ?[*]Spec = null;

// Glyphs drawn on top of a cell (combining marks), for the specs that the
// last makeglyphfontspecs() call filled.
const ExtraSpec = struct { idx: usize, spec: Spec };
var extras: ?[*]ExtraSpec = null;
var extralen: usize = 0;
var extracap: usize = 0;
var extraowner: usize = 0;

fn addextra(specs: [*]Spec, i: usize, glyph: c_uint, dx: f64, dy: f64) void {
    if (extralen >= extracap) {
        extracap = @max(extracap * 2, 16);
        extras = flint.xrealloc(ExtraSpec, extras, extracap);
    }
    var spec = specs[i];
    spec.glyph = glyph;
    spec.x += dx;
    spec.y -= dy;
    extras.?[extralen] = .{ .idx = i, .spec = spec };
    extralen += 1;
}

fn drawextras(specs: [*]const Spec, len: usize, fg: *const Color) void {
    const at = @intFromPtr(specs);
    if (extralen == 0 or at < extraowner) return;
    const first = (at - extraowner) / @sizeOf(Spec);
    for (extras.?[0..extralen]) |*e| {
        if (e.idx >= first and e.idx < first + len)
            showglyphs(@ptrCast(&e.spec), 1, fg);
    }
}
var cglyphs: ?[*]c.cairo_glyph_t = null;
var speccap: usize = 0;

fn ensurespecs(n: usize) void {
    if (n <= speccap) return;
    speccap = n;
    specbuf = flint.xrealloc(Spec, specbuf, n);
    cglyphs = flint.xrealloc(c.cairo_glyph_t, cglyphs, n);
}

fn openmatch(f: *Font, fmatch: ?*c.FcPattern, measure_width: bool) bool {
    var px: f64 = 12;
    _ = c.FcPatternGetDouble(fmatch, c.FC_PIXEL_SIZE, 0, &px);

    const cface = c.cairo_ft_font_face_create_for_pattern(fmatch);
    defer c.cairo_font_face_destroy(cface);
    var fm: c.cairo_matrix_t = undefined;
    var ctm: c.cairo_matrix_t = undefined;
    var fcm: [*c]c.FcMatrix = null;
    if (c.FcPatternGetMatrix(fmatch, c.FC_MATRIX, 0, &fcm) == c.FcResultMatch and fcm != null) {
        c.cairo_matrix_init(&fm, px * fcm.*.xx, -px * fcm.*.yx, -px * fcm.*.xy, px * fcm.*.yy, 0, 0);
    } else {
        c.cairo_matrix_init_scale(&fm, px, px);
    }
    c.cairo_matrix_init_identity(&ctm);
    const opts = c.cairo_font_options_create();
    defer c.cairo_font_options_destroy(opts);
    const sf = c.cairo_scaled_font_create(cface, &fm, &ctm, opts);
    if (c.cairo_scaled_font_status(sf) != c.CAIRO_STATUS_SUCCESS) {
        c.cairo_scaled_font_destroy(sf);
        return false;
    }

    const face = c.cairo_ft_scaled_font_lock_face(sf);
    if (face == null) {
        c.cairo_scaled_font_destroy(sf);
        return false;
    }
    for (0..128) |ch| {
        f.ascii_glyphs[ch] = @intCast(c.FT_Get_Char_Index(face, @intCast(ch)));
    }
    c.cairo_ft_scaled_font_unlock_face(sf);

    f.sf = sf;
    f.px = px;
    f.loaded = true;

    var fe: c.cairo_font_extents_t = undefined;
    c.cairo_scaled_font_extents(sf, &fe);
    f.ascent = @intFromFloat(@ceil(fe.ascent));
    f.descent = @intFromFloat(@ceil(fe.descent));
    f.height = f.ascent + f.descent;

    if (measure_width) {
        var te: c.cairo_text_extents_t = undefined;
        c.cairo_scaled_font_text_extents(sf, config.ascii_printable, &te);
        f.width = flint.divceil(@intFromFloat(@ceil(te.x_advance)), @intCast(config.ascii_printable.len));
    }
    return true;
}

fn closefont(f: *Font) void {
    if (f.sf) |sf| c.cairo_scaled_font_destroy(sf);
    if (f.pattern) |p| c.FcPatternDestroy(p);
    if (f.set != null) c.FcFontSetDestroy(f.set);
    f.* = .{};
}

fn loadfont(f: *Font, pattern: ?*c.FcPattern, measure_width: bool) bool {
    const configured_pat = c.FcPatternDuplicate(pattern) orelse return false;
    _ = c.FcConfigSubstitute(null, configured_pat, c.FcMatchPattern);
    c.FcDefaultSubstitute(configured_pat);

    var result: c.FcResult = undefined;
    const fmatch = c.FcFontMatch(null, configured_pat, &result) orelse {
        c.FcPatternDestroy(configured_pat);
        return false;
    };
    defer c.FcPatternDestroy(fmatch);
    if (!openmatch(f, fmatch, measure_width)) {
        c.FcPatternDestroy(configured_pat);
        return false;
    }

    var want: c_int = 0;
    var have: c_int = 0;
    if (c.FcPatternGetInteger(pattern, "slant", 0, &want) == c.FcResultMatch) {
        if (c.FcPatternGetInteger(fmatch, "slant", 0, &have) != c.FcResultMatch or have < want) f.badslant = true;
    }
    if (c.FcPatternGetInteger(pattern, "weight", 0, &want) == c.FcResultMatch) {
        if (c.FcPatternGetInteger(fmatch, "weight", 0, &have) != c.FcResultMatch or have != want) f.badweight = true;
    }
    f.pattern = configured_pat;
    f.set = null;
    return true;
}

fn parsefontpattern(fontstr: [*:0]const u8) ?*c.FcPattern {
    if (fontstr[0] == '-') return c.XftXlfdParse(fontstr, c.False, c.False);
    return c.FcNameParse(fontstr);
}

fn loadfonts(fontstr: [*:0]const u8, fontsize: f64) void {
    var fontval: f64 = 0;
    const pattern = parsefontpattern(fontstr) orelse die("can't open font {s}\n", .{std.mem.span(fontstr)});

    if (fontsize > 1) {
        _ = c.FcPatternDel(pattern, c.FC_PIXEL_SIZE);
        _ = c.FcPatternDel(pattern, c.FC_SIZE);
        _ = c.FcPatternAddDouble(pattern, c.FC_PIXEL_SIZE, fontsize);
        usedfontsize = fontsize;
    } else {
        if (c.FcPatternGetDouble(pattern, c.FC_PIXEL_SIZE, 0, &fontval) == c.FcResultMatch) {
            usedfontsize = fontval;
        } else if (c.FcPatternGetDouble(pattern, c.FC_SIZE, 0, &fontval) == c.FcResultMatch) {
            usedfontsize = -1;
        } else {
            _ = c.FcPatternAddDouble(pattern, c.FC_PIXEL_SIZE, 12);
            usedfontsize = 12;
        }
        defaultfontsize = usedfontsize;
    }

    if (!loadfont(&dfont, pattern, true)) {
        c.FcPatternDestroy(pattern);
        die("can't open font {s}\n", .{std.mem.span(fontstr)});
    }

    if (usedfontsize < 0) {
        usedfontsize = if (dfont.px > 0) dfont.px else 12;
        if (fontsize == 0) defaultfontsize = usedfontsize;
    }

    const fw: f32 = @floatFromInt(dfont.width);
    const fh: f32 = @floatFromInt(dfont.height);
    win.cw = @intFromFloat(@ceil(fw * config.cwscale));
    win.ch = @intFromFloat(@ceil(fh * config.chscale));
    win.cyo = @intFromFloat(@ceil(fh * (config.chscale - 1) / 2));

    if (base_pattern) |old| c.FcPatternDestroy(old);
    base_pattern = pattern;
}

fn ensureVariant(kind: i32) *Font {
    const target: *Font = switch (kind) {
        FRC_ITALIC => &ifont,
        FRC_BOLD => &bfont,
        FRC_ITALICBOLD => &ibfont,
        else => return &dfont,
    };
    if (target.loaded) return target;
    const bp = base_pattern orelse return &dfont;
    const pat = c.FcPatternDuplicate(bp) orelse return &dfont;
    defer c.FcPatternDestroy(pat);
    switch (kind) {
        FRC_ITALIC => {
            _ = c.FcPatternDel(pat, c.FC_SLANT);
            _ = c.FcPatternAddInteger(pat, c.FC_SLANT, c.FC_SLANT_ITALIC);
        },
        FRC_BOLD => {
            _ = c.FcPatternDel(pat, c.FC_WEIGHT);
            _ = c.FcPatternAddInteger(pat, c.FC_WEIGHT, c.FC_WEIGHT_BOLD);
            _ = c.FcPatternDel(pat, c.FC_SLANT);
            _ = c.FcPatternAddInteger(pat, c.FC_SLANT, c.FC_SLANT_ROMAN);
        },
        FRC_ITALICBOLD => {
            _ = c.FcPatternDel(pat, c.FC_SLANT);
            _ = c.FcPatternAddInteger(pat, c.FC_SLANT, c.FC_SLANT_ITALIC);
            _ = c.FcPatternDel(pat, c.FC_WEIGHT);
            _ = c.FcPatternAddInteger(pat, c.FC_WEIGHT, c.FC_WEIGHT_BOLD);
        },
        else => {},
    }
    if (!loadfont(target, pat, false)) return &dfont;
    return target;
}

fn addfallback(fmatch: ?*c.FcPattern, flags: i32, unicodep: Rune) ?usize {
    const f = flint.xmalloc(Font, 1);
    f[0] = .{};
    if (!openmatch(&f[0], fmatch, false)) {
        c.free(f);
        return null;
    }
    if (frclen >= frccap) {
        frccap += 16;
        frc = flint.xrealloc(Fallback, frc, frccap);
    }
    frc.?[frclen] = .{ .font = &f[0], .flags = flags, .unicodep = unicodep };
    frclen += 1;
    return frclen - 1;
}

const SpareVariant = struct { slant: ?c_int, weight: ?c_int, flags: i32 };

fn loadsparefonts() void {
    if (spare_loaded) return;
    spare_loaded = true;
    var fontval: f64 = 0;
    const primary = std.mem.span(usedfont);
    for (config.font2) |fp| {
        if (std.mem.eql(u8, std.mem.span(fp), primary)) continue;
        const pattern = parsefontpattern(fp) orelse continue;
        defer c.FcPatternDestroy(pattern);
        if (defaultfontsize > 0) {
            const sizeshift = usedfontsize - defaultfontsize;
            if (sizeshift != 0 and c.FcPatternGetDouble(pattern, c.FC_PIXEL_SIZE, 0, &fontval) == c.FcResultMatch) {
                fontval += sizeshift;
                _ = c.FcPatternDel(pattern, c.FC_PIXEL_SIZE);
                _ = c.FcPatternDel(pattern, c.FC_SIZE);
                _ = c.FcPatternAddDouble(pattern, c.FC_PIXEL_SIZE, fontval);
            }
        }
        _ = c.FcPatternAddBool(pattern, c.FC_SCALABLE, 1);
        _ = c.FcConfigSubstitute(null, pattern, c.FcMatchPattern);
        c.FcDefaultSubstitute(pattern);

        const variants = [_]SpareVariant{
            .{ .slant = null, .weight = null, .flags = FRC_NORMAL },
            .{ .slant = c.FC_SLANT_ITALIC, .weight = null, .flags = FRC_ITALIC },
            .{ .slant = null, .weight = c.FC_WEIGHT_BOLD, .flags = FRC_ITALICBOLD },
            .{ .slant = c.FC_SLANT_ROMAN, .weight = null, .flags = FRC_BOLD },
        };
        for (variants) |v| {
            if (v.slant) |s| {
                _ = c.FcPatternDel(pattern, c.FC_SLANT);
                _ = c.FcPatternAddInteger(pattern, c.FC_SLANT, s);
            }
            if (v.weight) |wt| {
                _ = c.FcPatternDel(pattern, c.FC_WEIGHT);
                _ = c.FcPatternAddInteger(pattern, c.FC_WEIGHT, wt);
            }
            var result: c.FcResult = undefined;
            const fmatch = c.FcFontMatch(null, pattern, &result) orelse continue;
            defer c.FcPatternDestroy(fmatch);
            _ = addfallback(fmatch, v.flags, 0);
        }
    }
}

fn unloadfonts() void {
    hb.unload();
    while (frclen > 0) {
        frclen -= 1;
        const f = frc.?[frclen].font;
        closefont(f);
        c.free(f);
    }
    frc_cache = @splat(.{});
    spare_loaded = false;
    last_sf = null;
    if (base_pattern) |bp| {
        c.FcPatternDestroy(bp);
        base_pattern = null;
    }
    closefont(&dfont);
    closefont(&bfont);
    closefont(&ifont);
    closefont(&ibfont);
}

fn makeglyphfontspecs(specs: [*]Spec, glyphs: [*]Glyph, len: i32, x: i32, y: i32) i32 {
    extralen = 0;
    extraowner = @intFromPtr(specs);
    const winx: f64 = @floatFromInt(config.borderpx + x * win.cw);
    const winy: f64 = @floatFromInt(config.borderpx + y * win.ch + flint.scrolloffset());
    var prevmode: u16 = std.math.maxInt(u16);
    var font: *Font = &dfont;
    var frcflags: i32 = FRC_NORMAL;
    var runewidth: f64 = @floatFromInt(win.cw);
    var fcres: c.FcResult = undefined;
    var numspecs: usize = 0;

    var xp = winx;
    var yp = winy + @as(f64, @floatFromInt(font.ascent + win.cyo));
    for (0..idx(len)) |i| {
        const rune = glyphs[i].u;
        const mode = glyphs[i].mode;
        if ((mode & flint.ATTR_WDUMMY) != 0) continue;

        if (prevmode != mode) {
            prevmode = mode;
            font = &dfont;
            frcflags = FRC_NORMAL;
            runewidth = @as(f64, @floatFromInt(win.cw)) * (if ((mode & flint.ATTR_WIDE) != 0) @as(f64, 2.0) else 1.0);
            if ((mode & flint.ATTR_ITALIC) != 0 and (mode & flint.ATTR_BOLD) != 0) {
                font = ensureVariant(FRC_ITALICBOLD);
                frcflags = FRC_ITALICBOLD;
            } else if ((mode & flint.ATTR_ITALIC) != 0) {
                font = ensureVariant(FRC_ITALIC);
                frcflags = FRC_ITALIC;
            } else if ((mode & flint.ATTR_BOLD) != 0) {
                font = ensureVariant(FRC_BOLD);
                frcflags = FRC_BOLD;
            }
            yp = winy + @as(f64, @floatFromInt(font.ascent + win.cyo));
        }

        // Emoji need a colour font, which the text fonts are not asked for.
        const color = flint.wantscolor(glyphs[i]);
        const flags: i32 = frcflags | @as(i32, if (color) FRC_COLOR else 0);

        var glyphidx: c_ulong = 0;
        if ((mode & flint.ATTR_BOXDRAW) != 0) {
            glyphidx = boxdraw.boxdrawindex(&glyphs[i]);
        } else if (!color) {
            glyphidx = fontCharIndex(font, rune);
        }
        if (glyphidx != 0) {
            specs[numspecs] = .{ .font = font, .glyph = glyphidx, .x = xp, .y = yp };
            xp += runewidth;
            numspecs += 1;
            continue;
        }

        const slot = ((rune *% 2654435761) ^ @as(u32, @bitCast(flags))) & (FRC_CACHE_SIZE - 1);
        const ce = &frc_cache[slot];
        if (ce.frc_idx != FRC_EMPTY and ce.rune == rune and ce.flags == flags) {
            if (ce.frc_idx == FRC_TOFU) {
                specs[numspecs] = .{ .font = font, .glyph = 0, .x = xp, .y = yp };
            } else {
                specs[numspecs] = .{ .font = frc.?[ce.frc_idx].font, .glyph = ce.glyph, .x = xp, .y = yp };
            }
            xp += runewidth;
            numspecs += 1;
            continue;
        }

        if (!spare_loaded) loadsparefonts();

        var f: usize = 0;
        while (f < frclen) : (f += 1) {
            const fe = &frc.?[f];
            if (fe.flags != flags) continue;
            glyphidx = fontCharIndex(fe.font, rune);
            if (glyphidx != 0) break;
        }

        if (f >= frclen) {
            if (font.set == null) font.set = c.FcFontSort(null, font.pattern, 1, null, &fcres);
            var fcsets = [_][*c]c.FcFontSet{font.set};
            const fcpattern = c.FcPatternDuplicate(font.pattern);
            const fccharset = c.FcCharSetCreate();
            _ = c.FcCharSetAddChar(fccharset, rune);
            _ = c.FcPatternAddCharSet(fcpattern, c.FC_CHARSET, fccharset);
            _ = c.FcPatternAddBool(fcpattern, c.FC_SCALABLE, 1);
            if (color) _ = c.FcPatternAddBool(fcpattern, c.FC_COLOR, 1);
            _ = c.FcConfigSubstitute(null, fcpattern, c.FcMatchPattern);
            c.FcDefaultSubstitute(fcpattern);
            const fontpattern = c.FcFontSetMatch(null, &fcsets, 1, fcpattern, &fcres);
            c.FcPatternDestroy(fcpattern);
            c.FcCharSetDestroy(fccharset);

            const added = if (fontpattern != null) addfallback(fontpattern, flags, rune) else null;
            if (fontpattern) |fp| c.FcPatternDestroy(fp);
            if (added) |a| {
                f = a;
                glyphidx = fontCharIndex(frc.?[f].font, rune);
                if (glyphidx == 0) {
                    ce.* = .{ .rune = rune, .flags = flags, .frc_idx = FRC_TOFU, .glyph = 0 };
                    specs[numspecs] = .{ .font = font, .glyph = 0, .x = xp, .y = yp };
                    xp += runewidth;
                    numspecs += 1;
                    continue;
                }
            } else {
                ce.* = .{ .rune = rune, .flags = flags, .frc_idx = FRC_TOFU, .glyph = 0 };
                specs[numspecs] = .{ .font = font, .glyph = 0, .x = xp, .y = yp };
                xp += runewidth;
                numspecs += 1;
                continue;
            }
        }

        ce.* = .{ .rune = rune, .flags = flags, .frc_idx = @intCast(f), .glyph = @intCast(glyphidx) };
        specs[numspecs] = .{ .font = frc.?[f].font, .glyph = glyphidx, .x = xp, .y = yp };
        xp += runewidth;
        numspecs += 1;
    }

    hb.transform(specs, glyphs, idx(len), x, y);
    return @intCast(numspecs);
}

const BoxPainter = struct {
    fg: *const Color,
    bg: *const Color,
    has_rects: bool = false,

    pub fn begin(p: *BoxPainter) void {
        c.cairo_set_operator(cr, c.CAIRO_OPERATOR_SOURCE);
        setsource(p.fg);
    }

    pub fn flush(p: *BoxPainter) void {
        if (p.has_rects) {
            c.cairo_fill(cr);
            p.has_rects = false;
        }
    }

    pub fn end(p: *BoxPainter) void {
        p.flush();
        c.cairo_set_operator(cr, c.CAIRO_OPERATOR_OVER);
    }

    pub fn rect(p: *BoxPainter, x: i32, y: i32, w: i32, h: i32) void {
        if (w <= 0 or h <= 0) return;
        pending.add(y, y + h);
        c.cairo_rectangle(cr, @floatFromInt(x), @floatFromInt(y), @floatFromInt(w), @floatFromInt(h));
        p.has_rects = true;
    }

    pub fn shade(p: *BoxPainter, x: i32, y: i32, w: i32, h: i32, d: i32) void {
        if (w <= 0 or h <= 0) return;
        p.flush();
        pending.add(y, y + h);
        const col = Color{
            .red = @intCast(@divTrunc(@as(i32, p.fg.red) * d + @as(i32, p.bg.red) * (4 - d) + 2, 4)),
            .green = @intCast(@divTrunc(@as(i32, p.fg.green) * d + @as(i32, p.bg.green) * (4 - d) + 2, 4)),
            .blue = @intCast(@divTrunc(@as(i32, p.fg.blue) * d + @as(i32, p.bg.blue) * (4 - d) + 2, 4)),
        };
        setsource(&col);
        c.cairo_rectangle(cr, @floatFromInt(x), @floatFromInt(y), @floatFromInt(w), @floatFromInt(h));
        c.cairo_fill(cr);
        setsource(p.fg);
    }
};

fn showglyphs(specs: [*]const Spec, len: usize, fg: *const Color) void {
    const glyphs = cglyphs.?;
    setsource(fg);
    c.cairo_set_operator(cr, c.CAIRO_OPERATOR_OVER);
    var i: usize = 0;
    while (i < len) {
        const font = specs[i].font;
        var n: usize = 0;
        while (i + n < len and specs[i + n].font == font) : (n += 1) {
            const s = specs[i + n];
            glyphs[n] = .{ .index = s.glyph, .x = s.x, .y = s.y };
        }
        if (last_sf != font.sf) {
            c.cairo_set_scaled_font(cr, font.sf);
            last_sf = font.sf;
        }
        c.cairo_show_glyphs(cr, glyphs, @intCast(n));
        i += n;
    }
}

fn drawglyphfontspecs(specs: [*]const Spec, base_in: Glyph, len: i32, x: i32, y: i32, dmode: i32) void {
    var base = base_in;
    const charlen = len * (if ((base.mode & flint.ATTR_WIDE) != 0) @as(i32, 2) else 1);
    const winx = config.borderpx + x * win.cw;
    const winy = config.borderpx + y * win.ch + flint.scrolloffset();
    const width = charlen * win.cw;

    if ((base.mode & flint.ATTR_ITALIC) != 0 and (base.mode & flint.ATTR_BOLD) != 0) {
        if (ibfont.badslant or ibfont.badweight) base.fg = config.defaultattr;
    } else if (((base.mode & flint.ATTR_ITALIC) != 0 and ifont.badslant) or
        ((base.mode & flint.ATTR_BOLD) != 0 and bfont.badweight))
    {
        base.fg = config.defaultattr;
    }

    const fgdefault = !flint.isTruecol(base.fg) and base.fg == config.defaultfg;
    const bgdefault = !flint.isTruecol(base.bg) and base.bg == config.defaultbg;
    var fg: Color = if (flint.isTruecol(base.fg)) truecolor(base.fg) else colors[base.fg];
    var bg: Color = if (flint.isTruecol(base.bg)) truecolor(base.bg) else colors[base.bg];

    if (isSet(MODE_REVERSE)) {
        if (fgdefault) {
            fg = colors[config.defaultbg];
        } else {
            fg = .{ .red = ~fg.red, .green = ~fg.green, .blue = ~fg.blue, .alpha = fg.alpha };
        }
        if (bgdefault) {
            bg = colors[config.defaultfg];
        } else {
            bg = .{ .red = ~bg.red, .green = ~bg.green, .blue = ~bg.blue, .alpha = bg.alpha };
        }
    }

    if ((base.mode & flint.ATTR_BOLD_FAINT) == flint.ATTR_FAINT) {
        fg = .{ .red = fg.red / 2, .green = fg.green / 2, .blue = fg.blue / 2, .alpha = fg.alpha };
    }

    if ((base.mode & flint.ATTR_REVERSE) != 0) std.mem.swap(Color, &fg, &bg);
    if ((base.mode & flint.ATTR_BLINK) != 0 and (win.mode & MODE_BLINK) != 0) fg = bg;
    if ((base.mode & flint.ATTR_INVISIBLE) != 0) fg = bg;

    const bpx = config.borderpx;
    if ((dmode & flint.DRAW_BG) != 0) {
        if (bpx > 0 and x == 0) {
            xclear(0, if (y == 0) 0 else winy, bpx, if (winy + win.ch >= bpx + win.th) win.h else (winy + win.ch));
        }
        if (winx + width >= bpx + win.tw and winx + width < win.w) {
            xclear(winx + width, if (y == 0) 0 else winy, win.w, if (winy + win.ch >= bpx + win.th) win.h else (winy + win.ch));
        }
        if (bpx > 0 and y == 0) xclear(winx, 0, winx + width, bpx);
        if (winy + win.ch >= bpx + win.th and winy + win.ch < win.h) xclear(winx, winy + win.ch, winx + width, win.h);
        fillrect(&bg, winx, winy, width, win.ch);
    }

    if ((dmode & flint.DRAW_FG) != 0) {
        if ((base.mode & flint.ATTR_BOXDRAW) != 0) {
            var bp = BoxPainter{ .fg = &fg, .bg = &bg };
            bp.begin();
            boxdraw.drawboxes(&bp, winx, winy, @divTrunc(width, len), win.ch, specs, len);
            bp.end();
        } else {
            pending.add(winy, winy + win.ch);
            showglyphs(specs, idx(len), &fg);
            drawextras(specs, idx(len), &fg);
        }
        if ((base.mode & flint.ATTR_UNDERLINE) != 0)
            fillrect(&fg, winx, winy + win.cyo + dfont.ascent + 1, width, 1);
        if ((base.mode & flint.ATTR_STRUCK) != 0)
            fillrect(&fg, winx, winy + win.cyo + @divTrunc(2 * dfont.ascent, 3), width, 1);
    }
}

fn drawglyph(g_in: Glyph, x: i32, y: i32) void {
    var g = g_in;
    var spec: [1]Spec = undefined;
    const numspecs = makeglyphfontspecs(&spec, @ptrCast(&g), 1, x, y);
    drawglyphfontspecs(&spec, g, numspecs, x, y, flint.DRAW_BG | flint.DRAW_FG);
}

fn drawline(line: Line, x1: i32, y1: i32, x2: i32, firstmode: i32) void {
    if (cr == null) return;
    ensurespecs(idx(@max(x2 - x1, 1)));
    const numspecs_cached = makeglyphfontspecs(specbuf.?, line + idx(x1), x2 - x1, x1, y1);
    var dmode = firstmode;
    while (dmode <= flint.DRAW_FG) : (dmode <<= 1) {
        var specs = specbuf.?;
        var numspecs = numspecs_cached;
        var i: i32 = 0;
        var ox: i32 = 0;
        var base: Glyph = .{};
        var x = x1;
        while (x < x2 and i < numspecs) : (x += 1) {
            var g = line[idx(x)];
            if (g.mode == flint.ATTR_WDUMMY) continue;
            if (flint.selected(x, y1)) g.mode ^= flint.ATTR_REVERSE;
            if (i > 0 and flint.attrcmp(base, g)) {
                drawglyphfontspecs(specs, base, i, ox, y1, dmode);
                specs += idx(i);
                numspecs -= i;
                i = 0;
            }
            if (i == 0) {
                ox = x;
                base = g;
            }
            i += 1;
        }
        if (i > 0) drawglyphfontspecs(specs, base, i, ox, y1, dmode);
    }
}

pub fn xdrawline(line: Line, x1: i32, y1: i32, x2: i32) void {
    drawline(line, x1, y1, x2, flint.DRAW_BG);
}

pub fn xdrawlinefg(line: Line, x1: i32, y1: i32, x2: i32) void {
    drawline(line, x1, y1, x2, flint.DRAW_FG);
}

pub fn xdrawcursor(cx: i32, cy: i32, g_in: Glyph, ox: i32, oy: i32, og_in: Glyph, line: Line, len: i32) void {
    var g = g_in;
    var og = og_in;
    if (flint.selected(ox, oy)) og.mode ^= flint.ATTR_REVERSE;
    if ((og.mode & (flint.ATTR_WIDE | flint.ATTR_WDUMMY)) == 0 and
        (ox >= len or (line[idx(ox)].mode & flint.ATTR_LIGA) == 0))
    {
        drawglyph(og, ox, oy);
    } else {
        xdrawline(line, 0, oy, len);
    }
    if (isSet(MODE_HIDE) or !isSet(MODE_FOCUSED)) return;

    g.mode &= flint.ATTR_BOLD | flint.ATTR_ITALIC | flint.ATTR_UNDERLINE | flint.ATTR_STRUCK | flint.ATTR_WIDE | flint.ATTR_BOXDRAW;
    var drawcol: Color = undefined;
    if (isSet(MODE_REVERSE)) {
        g.mode |= flint.ATTR_REVERSE;
        g.bg = config.defaultfg;
        if (flint.selected(cx, cy)) {
            drawcol = colors[config.defaultcs];
            g.fg = config.defaultrcs;
        } else {
            drawcol = colors[config.defaultrcs];
            g.fg = config.defaultcs;
        }
    } else {
        if (flint.selected(cx, cy)) {
            g.fg = config.defaultfg;
            g.bg = config.defaultrcs;
        } else {
            g.fg = config.defaultbg;
            g.bg = config.defaultcs;
        }
        drawcol = colors[g.bg];
    }

    const bpx = config.borderpx;
    const blink = isSet(MODE_BLINK);
    const thick: i32 = @intCast(config.cursorthickness);
    switch (win.cursor) {
        0, 1, 2 => if (win.cursor == 2 or !blink) drawglyph(g, cx, cy),
        3, 4 => if (win.cursor == 4 or !blink)
            fillrect(&drawcol, bpx + cx * win.cw, bpx + (cy + 1) * win.ch - thick, win.cw, thick),
        5, 6 => if (win.cursor == 6 or !blink)
            fillrect(&drawcol, bpx + cx * win.cw, bpx + cy * win.ch, thick, win.ch),
        else => {},
    }
}

pub fn xstartdraw() bool {
    if (!configured or !isSet(MODE_VISIBLE)) return false;
    if (active_buf == null) {
        const b = getbuf() orelse {
            need_present = true;
            return false;
        };
        active_buf = b;
        cr = b.cr;
        last_sf = null;
        if (last_buf) |prev| {
            if (prev != b and prev.w == b.w and prev.h == b.h and prev.data != null and !b.damage.isempty()) {
                var bands: [be.Damage.MAX]be.Damage.Band = undefined;
                for (b.damage.list(win.h, &bands)) |bd| {
                    const off = idx(bd[0]) * b.stride;
                    const end = idx(bd[1]) * b.stride;
                    @memcpy(b.data.?[off..end], prev.data.?[off..end]);
                }
                b.damage.clear();
            } else if (b.damage.full) {
                xclear(0, 0, win.w, win.h);
                b.damage.clear();
            }
        } else if (b.damage.full) {
            xclear(0, 0, win.w, win.h);
            b.damage.clear();
        }
    }
    return cr != null;
}

pub fn xcellsize() be.Size {
    return .{ .w = win.cw, .h = win.ch };
}

pub fn xtextarea() be.Size {
    return .{ .w = win.tw, .h = win.th };
}

pub fn xcreateimage(pixels: [*]u32, w: u32, h: u32) ?be.ImageHandle {
    const n = @as(usize, w) * h;
    const copy = flint.xmalloc(u32, n);
    @memcpy(copy[0..n], pixels[0..n]);
    const surf = c.cairo_image_surface_create_for_data(@ptrCast(copy), c.CAIRO_FORMAT_ARGB32, @intCast(w), @intCast(h), @intCast(w * 4));
    if (c.cairo_surface_status(surf) != c.CAIRO_STATUS_SUCCESS) {
        c.cairo_surface_destroy(surf);
        c.free(copy);
        return null;
    }
    return .{ .a = @intFromPtr(surf), .b = @intFromPtr(copy) };
}

pub fn xfreeimage(h: be.ImageHandle) void {
    const surf: ?*c.cairo_surface_t = @ptrFromInt(h.a);
    c.cairo_surface_destroy(surf);
    c.free(@as(?*anyopaque, @ptrFromInt(h.b)));
}

pub fn xdrawimage(h: be.ImageHandle, w: i32, hgt: i32, px: i32, py: i32) void {
    if (cr == null) return;
    const bpx = config.borderpx;
    const dx = bpx + px;
    const dy = bpx + py;
    const x0 = @max(dx, bpx);
    const y0 = @max(dy, bpx);
    const x1 = @min(dx + w, bpx + win.tw);
    const y1 = @min(dy + hgt, bpx + win.th);
    if (x1 <= x0 or y1 <= y0) return;
    const surf: ?*c.cairo_surface_t = @ptrFromInt(h.a);
    pending.add(y0, y1);
    c.cairo_save(cr);
    c.cairo_set_operator(cr, c.CAIRO_OPERATOR_OVER);
    c.cairo_set_source_surface(cr, surf, @floatFromInt(dx), @floatFromInt(dy));
    c.cairo_rectangle(cr, @floatFromInt(x0), @floatFromInt(y0), @floatFromInt(x1 - x0), @floatFromInt(y1 - y0));
    c.cairo_fill(cr);
    c.cairo_restore(cr);
}

fn bufrelease(data: ?*anyopaque, _: ?*c.struct_wl_buffer) callconv(.c) void {
    const b: *ShmBuf = @ptrCast(@alignCast(data.?));
    b.busy = false;
    if (b.stale) {
        if (last_buf == b) last_buf = null;
        destroybuf(b);
    }
    if (need_present) {
        if (active_buf != null and frame_cb == null) {
            present();
        } else {
            wakeup = true;
        }
    }
}

const buffer_listener = c.struct_wl_buffer_listener{ .release = bufrelease };

fn destroybuf(b: *ShmBuf) void {
    if (active_buf == b) {
        active_buf = null;
        cr = null;
        last_sf = null;
    }
    if (last_buf == b) last_buf = null;
    if (b.cr) |bcr| c.cairo_destroy(bcr);
    if (b.surf) |s| c.cairo_surface_destroy(s);
    if (b.wlbuf) |wb| c.wl_buffer_destroy(wb);
    if (b.data) |d| _ = c.munmap(d, b.size);
    b.* = .{};
}

fn createbuf(b: *ShmBuf, w: i32, h: i32) bool {
    const stride = c.cairo_format_stride_for_width(c.CAIRO_FORMAT_ARGB32, w);
    const size: usize = @intCast(stride * h);
    var fd: c_int = @intCast(@as(isize, @bitCast(std.os.linux.memfd_create("flint-shm", std.os.linux.MFD.CLOEXEC))));
    if (fd < 0) {
        var name: [64]u8 = undefined;
        shm_counter +%= 1;
        const n = flint.fmtZ(&name, "/flint-{d}-{d}", .{ c.getpid(), shm_counter });
        fd = c.shm_open(n.ptr, c.O_RDWR | c.O_CREAT | c.O_EXCL, @as(c_uint, 0o600));
        if (fd < 0) return false;
        _ = c.shm_unlink(n.ptr);
    }
    defer _ = c.close(fd);
    if (c.ftruncate(fd, @intCast(size)) != 0) return false;
    const mem = c.mmap(null, size, c.PROT_READ | c.PROT_WRITE, c.MAP_SHARED, fd, 0);
    if (mem == c.MAP_FAILED) return false;
    const surf = c.cairo_image_surface_create_for_data(@ptrCast(mem), c.CAIRO_FORMAT_ARGB32, w, h, stride);
    if (c.cairo_surface_status(surf) != c.CAIRO_STATUS_SUCCESS) {
        c.cairo_surface_destroy(surf);
        _ = c.munmap(mem, size);
        return false;
    }
    const bcr = c.cairo_create(surf);
    const pool = c.wl_shm_create_pool(shm, fd, @intCast(size));
    const wb = c.wl_shm_pool_create_buffer(pool, 0, w, h, stride, c.WL_SHM_FORMAT_ARGB8888);
    c.wl_shm_pool_destroy(pool);
    b.* = .{
        .wlbuf = wb,
        .data = @ptrCast(mem),
        .surf = surf,
        .cr = bcr,
        .size = size,
        .stride = @intCast(stride),
        .w = w,
        .h = h,
        .damage = .{ .full = true },
    };
    _ = c.wl_buffer_add_listener(wb, &buffer_listener, b);
    return true;
}

fn getbuf() ?*ShmBuf {
    for (&buffers) |*b| {
        if (b.wlbuf != null and !b.busy and !b.stale and b.w == win.w and b.h == win.h) return b;
    }
    for (&buffers) |*b| {
        if (b.wlbuf != null and !b.busy and (b.w != win.w or b.h != win.h)) destroybuf(b);
        if (b.wlbuf == null) return if (createbuf(b, win.w, win.h)) b else null;
    }
    return null;
}

fn framedone(_: ?*anyopaque, cb: ?*c.struct_wl_callback, _: u32) callconv(.c) void {
    c.wl_callback_destroy(cb);
    frame_cb = null;
    if (need_present) present();
    if (flint.smoothactive() or need_present) wakeup = true;
}

const frame_listener = c.struct_wl_callback_listener{ .done = framedone };

fn present() void {
    if (!configured) return;
    if (committed and pending.isempty()) {
        need_present = false;
        return;
    }
    if (frame_cb != null) {
        need_present = true;
        return;
    }
    const b = active_buf orelse {
        need_present = true;
        return;
    };
    need_present = false;
    c.cairo_surface_flush(b.surf);

    for (&buffers) |*o| {
        if (o != b and o.wlbuf != null and !o.stale) o.damage.merge(&pending);
    }

    var bands: [be.Damage.MAX]be.Damage.Band = undefined;
    c.wl_surface_attach(surface, b.wlbuf, 0, 0);
    for (pending.list(win.h, &bands)) |bd| c.wl_surface_damage_buffer(surface, 0, bd[0], win.w, bd[1] - bd[0]);
    pending.clear();
    frame_cb = c.wl_surface_frame(surface);
    _ = c.wl_callback_add_listener(frame_cb, &frame_listener, null);
    c.wl_surface_commit(surface);
    committed = true;
    b.busy = true;
    last_buf = b;
    active_buf = null;
    cr = null;
    last_sf = null;
}

pub fn xfinishdraw() void {
    present();
}

fn cresize(width: i32, height: i32) void {
    if (width != 0) win.w = width;
    if (height != 0) win.h = height;

    const col = @max(1, @divTrunc(win.w - 2 * config.borderpx, win.cw));
    const row = @max(1, @divTrunc(win.h - 2 * config.borderpx, win.ch));

    flint.tresize(col, row);
    win.tw = col * win.cw;
    win.th = row * win.ch;
    active_buf = null;
    last_buf = null;
    cr = null;
    last_sf = null;
    pending.setfull();
    for (&buffers) |*b| {
        if (b.wlbuf == null) continue;
        if (b.busy) b.stale = true else destroybuf(b);
    }
    updateOpaqueRegion();
    flint.ttyresize(win.tw, win.th);
}

pub fn xsettitle(p: ?[*:0]const u8) void {
    if (toplevel) |t| c.xdg_toplevel_set_title(t, p orelse be.opt_title.?);
}

pub fn xseticontitle(_: ?[*:0]const u8) void {}

pub fn xsetmode(set: bool, flags: u32) void {
    const mode = win.mode;
    if (set) win.mode |= flags else win.mode &= ~flags;
    if ((win.mode & MODE_REVERSE) != (mode & MODE_REVERSE)) flint.redraw();
}

pub fn xsetcursor(cursor_in: i32) bool {
    const cur = if (cursor_in == 0) 1 else cursor_in;
    if (!between(cur, 0, 8)) return true;
    win.cursor = cur;
    cursorblinks = win.cursor == 0 or win.cursor == 1 or win.cursor == 3 or win.cursor == 5 or win.cursor == 7;
    return false;
}

pub fn xsetpointermotion(_: bool) void {}
pub fn xximspot(_: i32, _: i32) void {}
pub fn xbell() void {}

pub fn xisfocused() bool {
    return isSet(MODE_FOCUSED);
}

pub fn numlock(_: *const Arg) void {
    win.mode ^= MODE_NUMLOCK;
}

pub fn changealpha(arg: *const Arg) void {
    if (config.alpha > 1 and arg.f == 2) config.alpha = 1;
    if ((config.alpha > 0 and arg.f < 0) or (config.alpha < 1 and arg.f > 0)) config.alpha += arg.f;
    config.alpha = limit(config.alpha, 0, 1);
    xloadcols();
    updateOpaqueRegion();
    flint.redraw();
}

pub fn zoom(arg: *const Arg) void {
    const larg = Arg{ .f = @floatCast(usedfontsize + arg.f) };
    zoomabs(&larg);
}

pub fn zoomabs(arg: *const Arg) void {
    unloadfonts();
    loadfonts(usedfont, arg.f);
    cresize(0, 0);
    flint.redraw();
}

pub fn zoomreset(_: *const Arg) void {
    if (defaultfontsize > 0) {
        const larg = Arg{ .f = @floatCast(defaultfontsize) };
        zoomabs(&larg);
    }
}

fn sendtext(text: ?[*:0]u8, fd: i32) void {
    defer _ = c.close(fd);
    const t = text orelse return;
    var rest: []const u8 = std.mem.span(t);
    while (rest.len > 0) {
        const r = c.write(fd, rest.ptr, rest.len);
        if (r <= 0) return;
        rest = rest[@intCast(r)..];
    }
}

fn clipsend(_: ?*anyopaque, _: ?*c.struct_wl_data_source, _: [*c]const u8, fd: i32) callconv(.c) void {
    sendtext(clipboard_text, fd);
}

fn clipcancelled(_: ?*anyopaque, src: ?*c.struct_wl_data_source) callconv(.c) void {
    c.wl_data_source_destroy(src);
    if (clip_source == src) clip_source = null;
}

fn clipnoop_target(_: ?*anyopaque, _: ?*c.struct_wl_data_source, _: [*c]const u8) callconv(.c) void {}
fn clipnoop(_: ?*anyopaque, _: ?*c.struct_wl_data_source) callconv(.c) void {}
fn clipnoop_action(_: ?*anyopaque, _: ?*c.struct_wl_data_source, _: u32) callconv(.c) void {}

const clip_source_listener = c.struct_wl_data_source_listener{
    .target = clipnoop_target,
    .send = clipsend,
    .cancelled = clipcancelled,
    .dnd_drop_performed = clipnoop,
    .dnd_finished = clipnoop,
    .action = clipnoop_action,
};

fn primsend(_: ?*anyopaque, _: ?*c.struct_zwp_primary_selection_source_v1, _: [*c]const u8, fd: i32) callconv(.c) void {
    sendtext(primary_text, fd);
}

fn primcancelled(_: ?*anyopaque, src: ?*c.struct_zwp_primary_selection_source_v1) callconv(.c) void {
    c.zwp_primary_selection_source_v1_destroy(src);
    if (prim_source == src) prim_source = null;
}

const prim_source_listener = c.struct_zwp_primary_selection_source_v1_listener{
    .send = primsend,
    .cancelled = primcancelled,
};

fn setsel(str: ?[*:0]u8) void {
    const s = str orelse return;
    c.free(primary_text);
    primary_text = s;
    const mgr = psm orelse return;
    const dev = pdev orelse return;
    if (prim_source) |old| c.zwp_primary_selection_source_v1_destroy(old);
    const src = c.zwp_primary_selection_device_manager_v1_create_source(mgr);
    for (text_mimes) |m| c.zwp_primary_selection_source_v1_offer(src, m);
    _ = c.zwp_primary_selection_source_v1_add_listener(src, &prim_source_listener, null);
    c.zwp_primary_selection_device_v1_set_selection(dev, src, last_serial);
    prim_source = src;
}

pub fn xsetsel(str: ?[*:0]u8) void {
    setsel(str);
}

pub fn clipcopy(_: *const Arg) void {
    c.free(clipboard_text);
    clipboard_text = null;
    const p = primary_text orelse return;
    clipboard_text = flint.xstrdup(p);
    const mgr = ddm orelse return;
    const dev = ddev orelse return;
    if (clip_source) |old| c.wl_data_source_destroy(old);
    const src = c.wl_data_device_manager_create_data_source(mgr);
    for (text_mimes) |m| c.wl_data_source_offer(src, m);
    _ = c.wl_data_source_add_listener(src, &clip_source_listener, null);
    c.wl_data_device_set_selection(dev, src, last_serial);
    clip_source = src;
}

pub fn xclipcopy() void {
    clipcopy(&Arg{ .i = 0 });
}

fn offerslot(offer: ?*anyopaque) ?*OfferInfo {
    for (&offers) |*o| {
        if (o.offer != null and o.offer == offer) return o;
    }
    return null;
}

fn offerfree(offer: ?*anyopaque) void {
    if (offerslot(offer)) |o| o.* = .{};
}

fn offeradd(offer: ?*anyopaque) void {
    for (&offers) |*o| {
        if (o.offer == null) {
            o.* = .{ .offer = offer };
            return;
        }
    }
}

fn offermime(offer: ?*anyopaque, mime: [*c]const u8) void {
    const o = offerslot(offer) orelse return;
    const m = std.mem.span(mime);
    for (text_mimes, 0..) |tm, i| {
        if (std.mem.eql(u8, std.mem.span(tm), m) and i < o.rank) o.rank = i;
    }
}

fn pastedata(data: []u8) void {
    for (data) |*b| {
        if (b.* == '\n') b.* = '\r';
    }
    if (isSet(MODE_BRCKTPASTE)) flint.ttywrite("\x1b[200~", false);
    flint.ttywrite(data, true);
    if (isSet(MODE_BRCKTPASTE)) flint.ttywrite("\x1b[201~", false);
}

fn pasteown(text: ?[*:0]u8) void {
    const t = text orelse return;
    const copy = flint.xstrdup(t);
    defer c.free(copy);
    pastedata(std.mem.span(copy));
}

fn readpipe(fd: c_int) void {
    defer _ = c.close(fd);
    var buf: ?[*]u8 = null;
    var len: usize = 0;
    var cap: usize = 0;
    defer if (buf) |b| c.free(b);
    while (len < 64 * 1024 * 1024) {
        var pfd = c.struct_pollfd{ .fd = fd, .events = c.POLLIN, .revents = 0 };
        if (c.poll(&pfd, 1, 2000) <= 0) break;
        if (len + 4096 > cap) {
            cap = @max(cap * 2, 8192);
            buf = flint.xrealloc(u8, buf, cap);
        }
        const r = c.read(fd, buf.? + len, 4096);
        if (r <= 0) break;
        len += @intCast(r);
    }
    if (buf) |b| pastedata(b[0..len]);
}

fn pastefrom(offer: ?*anyopaque, primary: bool) void {
    const o = offerslot(offer) orelse return;
    if (o.rank >= text_mimes.len) return;
    var fds: [2]c_int = undefined;
    if (c.pipe(&fds) != 0) return;
    if (primary) {
        c.zwp_primary_selection_offer_v1_receive(@ptrCast(offer), text_mimes[o.rank], fds[1]);
    } else {
        c.wl_data_offer_receive(@ptrCast(offer), text_mimes[o.rank], fds[1]);
    }
    _ = c.close(fds[1]);
    _ = c.wl_display_flush(display);
    readpipe(fds[0]);
}

pub fn clippaste(_: *const Arg) void {
    if (clip_source != null) return pasteown(clipboard_text);
    if (clip_offer) |o| pastefrom(o, false);
}

pub fn selpaste(_: *const Arg) void {
    if (prim_source != null) return pasteown(primary_text);
    if (prim_offer) |o| pastefrom(o, true);
}

fn dataoffer_offer(_: ?*anyopaque, offer: ?*c.struct_wl_data_offer, mime: [*c]const u8) callconv(.c) void {
    offermime(offer, mime);
}
fn dataoffer_actions(_: ?*anyopaque, _: ?*c.struct_wl_data_offer, _: u32) callconv(.c) void {}

const data_offer_listener = c.struct_wl_data_offer_listener{
    .offer = dataoffer_offer,
    .source_actions = dataoffer_actions,
    .action = dataoffer_actions,
};

fn ddev_offer(_: ?*anyopaque, _: ?*c.struct_wl_data_device, offer: ?*c.struct_wl_data_offer) callconv(.c) void {
    offeradd(offer);
    _ = c.wl_data_offer_add_listener(offer, &data_offer_listener, null);
}
fn ddev_enter(_: ?*anyopaque, _: ?*c.struct_wl_data_device, _: u32, _: ?*c.struct_wl_surface, _: c.wl_fixed_t, _: c.wl_fixed_t, offer: ?*c.struct_wl_data_offer) callconv(.c) void {
    if (offer) |o| {
        offerfree(o);
        c.wl_data_offer_destroy(o);
    }
}
fn ddev_leave(_: ?*anyopaque, _: ?*c.struct_wl_data_device) callconv(.c) void {}
fn ddev_motion(_: ?*anyopaque, _: ?*c.struct_wl_data_device, _: u32, _: c.wl_fixed_t, _: c.wl_fixed_t) callconv(.c) void {}
fn ddev_selection(_: ?*anyopaque, _: ?*c.struct_wl_data_device, offer: ?*c.struct_wl_data_offer) callconv(.c) void {
    if (clip_offer) |old| {
        if (old != offer) {
            offerfree(old);
            c.wl_data_offer_destroy(old);
        }
    }
    clip_offer = offer;
}

const data_device_listener = c.struct_wl_data_device_listener{
    .data_offer = ddev_offer,
    .enter = ddev_enter,
    .leave = ddev_leave,
    .motion = ddev_motion,
    .drop = ddev_leave,
    .selection = ddev_selection,
};

fn primoffer_offer(_: ?*anyopaque, offer: ?*c.struct_zwp_primary_selection_offer_v1, mime: [*c]const u8) callconv(.c) void {
    offermime(offer, mime);
}

const prim_offer_listener = c.struct_zwp_primary_selection_offer_v1_listener{ .offer = primoffer_offer };

fn pdev_offer(_: ?*anyopaque, _: ?*c.struct_zwp_primary_selection_device_v1, offer: ?*c.struct_zwp_primary_selection_offer_v1) callconv(.c) void {
    offeradd(offer);
    _ = c.zwp_primary_selection_offer_v1_add_listener(offer, &prim_offer_listener, null);
}
fn pdev_selection(_: ?*anyopaque, _: ?*c.struct_zwp_primary_selection_device_v1, offer: ?*c.struct_zwp_primary_selection_offer_v1) callconv(.c) void {
    if (prim_offer) |old| {
        if (old != offer) {
            offerfree(old);
            c.zwp_primary_selection_offer_v1_destroy(old);
        }
    }
    prim_offer = offer;
}

const prim_device_listener = c.struct_zwp_primary_selection_device_v1_listener{
    .data_offer = pdev_offer,
    .selection = pdev_selection,
};

const ModName = struct { name: [*:0]const u8, mask: u32 };

const modnames = [_]ModName{
    .{ .name = "Shift", .mask = c.ShiftMask },
    .{ .name = "Lock", .mask = c.LockMask },
    .{ .name = "Control", .mask = c.ControlMask },
    .{ .name = "Mod1", .mask = c.Mod1Mask },
    .{ .name = "Mod2", .mask = c.Mod2Mask },
    .{ .name = "Mod3", .mask = c.Mod3Mask },
    .{ .name = "Mod4", .mask = c.Mod4Mask },
    .{ .name = "Mod5", .mask = c.Mod5Mask },
};

fn updateModmask() void {
    const st = xkb_state orelse {
        cached_modmask = 0;
        return;
    };
    var m: u32 = 0;
    for (modnames, 0..) |md, i| {
        if (mod_indices[i] != c.XKB_MOD_INVALID and
            c.xkb_state_mod_index_is_active(st, mod_indices[i], c.XKB_STATE_MODS_EFFECTIVE) > 0)
        {
            m |= md.mask;
        }
    }
    cached_modmask = m;
}

inline fn modmask() u32 {
    return cached_modmask;
}

fn ensureCompose() void {
    if (compose_inited) return;
    compose_inited = true;
    var locale: [*c]const u8 = c.getenv("LC_ALL");
    if (locale == null or locale[0] == 0) locale = c.getenv("LC_CTYPE");
    if (locale == null or locale[0] == 0) locale = c.getenv("LANG");
    if (locale == null or locale[0] == 0) locale = "C";
    if (c.xkb_compose_table_new_from_locale(xkb_ctx, locale, c.XKB_COMPOSE_COMPILE_NO_FLAGS)) |table| {
        compose_state = c.xkb_compose_state_new(table, c.XKB_COMPOSE_STATE_NO_FLAGS);
        c.xkb_compose_table_unref(table);
    }
}

fn handlekeycode(keycode: u32) void {
    const st = xkb_state orelse return;
    ensureCompose();
    var sym = c.xkb_state_key_get_one_sym(st, keycode);
    var buf: [64]u8 = undefined;
    var n: usize = 0;

    if (compose_state) |cs| {
        if (c.xkb_compose_state_feed(cs, sym) == c.XKB_COMPOSE_FEED_ACCEPTED) {
            switch (c.xkb_compose_state_get_status(cs)) {
                c.XKB_COMPOSE_COMPOSING => return,
                c.XKB_COMPOSE_COMPOSED => {
                    const r = c.xkb_compose_state_get_utf8(cs, &buf, buf.len);
                    n = @intCast(std.math.clamp(r, 0, buf.len - 1));
                    sym = c.xkb_compose_state_get_one_sym(cs);
                    c.xkb_compose_state_reset(cs);
                    be.handlekey(sym, c.XKB_KEY_NoSymbol, modmask(), buf[0..n], win.mode);
                    return;
                },
                c.XKB_COMPOSE_CANCELLED => {
                    c.xkb_compose_state_reset(cs);
                    return;
                },
                else => {},
            }
        }
    }

    const r = c.xkb_state_key_get_utf8(st, keycode, &buf, buf.len);
    n = @intCast(std.math.clamp(r, 0, buf.len - 1));
    be.handlekey(sym, basesym(st, keycode), modmask(), buf[0..n], win.mode);
}

fn basesym(st: *c.struct_xkb_state, keycode: u32) c.KeySym {
    const layout = c.xkb_state_key_get_layout(st, keycode);
    var syms: [*c]const c.xkb_keysym_t = null;
    if (c.xkb_keymap_key_get_syms_by_level(xkb_keymap, keycode, layout, 0, &syms) != 1) return c.XKB_KEY_NoSymbol;
    return syms[0];
}

fn armrepeat(on: bool) void {
    if (repeat_fd < 0) return;
    var its = std.mem.zeroes(c.struct_itimerspec);
    if (on and repeat_rate > 0) {
        its.it_value.tv_sec = @divTrunc(repeat_delay, 1000);
        its.it_value.tv_nsec = @as(c_long, @mod(repeat_delay, 1000)) * 1000000;
        const interval: c_long = @divTrunc(1000000000, @as(c_long, repeat_rate));
        its.it_interval.tv_sec = @divTrunc(interval, 1000000000);
        its.it_interval.tv_nsec = @mod(interval, 1000000000);
    }
    _ = c.timerfd_settime(repeat_fd, 0, &its, null);
}

fn kb_keymap(_: ?*anyopaque, _: ?*c.struct_wl_keyboard, format: u32, fd: i32, size: u32) callconv(.c) void {
    defer _ = c.close(fd);
    if (format != c.WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) return;
    const map = c.mmap(null, size, c.PROT_READ, c.MAP_PRIVATE, fd, 0);
    if (map == c.MAP_FAILED) return;
    defer _ = c.munmap(map, size);
    const km = c.xkb_keymap_new_from_string(xkb_ctx, @ptrCast(map), c.XKB_KEYMAP_FORMAT_TEXT_V1, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse return;
    const st = c.xkb_state_new(km) orelse {
        c.xkb_keymap_unref(km);
        return;
    };
    if (xkb_state) |old| c.xkb_state_unref(old);
    if (xkb_keymap) |old| c.xkb_keymap_unref(old);
    xkb_keymap = km;
    xkb_state = st;
    for (modnames, 0..) |md, i| {
        mod_indices[i] = c.xkb_keymap_mod_get_index(km, md.name);
    }
    updateModmask();
}

fn kb_enter(_: ?*anyopaque, _: ?*c.struct_wl_keyboard, serial: u32, _: ?*c.struct_wl_surface, _: [*c]c.struct_wl_array) callconv(.c) void {
    last_serial = serial;
    wakeup = true;
    win.mode |= MODE_FOCUSED;
    if (isSet(MODE_FOCUS)) flint.ttywrite("\x1b[I", false);
    if (running) flint.redraw();
}

fn kb_leave(_: ?*anyopaque, _: ?*c.struct_wl_keyboard, _: u32, _: ?*c.struct_wl_surface) callconv(.c) void {
    win.mode &= ~MODE_FOCUSED;
    wakeup = true;
    armrepeat(false);
    if (isSet(MODE_FOCUS)) flint.ttywrite("\x1b[O", false);
    if (running) flint.redraw();
}

fn kb_key(_: ?*anyopaque, _: ?*c.struct_wl_keyboard, serial: u32, _: u32, key: u32, state: u32) callconv(.c) void {
    last_serial = serial;
    if (!running) return;
    wakeup = true;
    const keycode = key + 8;
    if (state == c.WL_KEYBOARD_KEY_STATE_PRESSED) {
        handlekeycode(keycode);
        if (xkb_keymap != null and c.xkb_keymap_key_repeats(xkb_keymap, keycode) != 0) {
            repeat_key = keycode;
            armrepeat(true);
        }
    } else if (keycode == repeat_key) {
        armrepeat(false);
    }
}

fn kb_modifiers(_: ?*anyopaque, _: ?*c.struct_wl_keyboard, _: u32, depressed: u32, latched: u32, locked: u32, group: u32) callconv(.c) void {
    if (xkb_state) |st| {
        _ = c.xkb_state_update_mask(st, depressed, latched, locked, 0, 0, group);
        updateModmask();
    }
}

fn kb_repeat(_: ?*anyopaque, _: ?*c.struct_wl_keyboard, rate: i32, delay: i32) callconv(.c) void {
    repeat_rate = rate;
    repeat_delay = delay;
}

const keyboard_listener = c.struct_wl_keyboard_listener{
    .keymap = kb_keymap,
    .enter = kb_enter,
    .leave = kb_leave,
    .key = kb_key,
    .modifiers = kb_modifiers,
    .repeat_info = kb_repeat,
};

fn evcol() i32 {
    const px: i32 = @intFromFloat(ptr_x);
    return @divTrunc(limit(px - config.borderpx, 0, win.tw - 1), win.cw);
}

fn evrow() i32 {
    const py: i32 = @intFromFloat(ptr_y);
    return @divTrunc(limit(py - config.borderpx - flint.scrolloffset(), 0, win.th - 1), win.ch);
}

fn mousesel(done: bool) void {
    var seltype = flint.SEL_REGULAR;
    const state = modmask() & ~(@as(u32, c.Button1Mask) | config.forceselmod);
    var t: usize = 1;
    while (t < config.selmasks.len) : (t += 1) {
        if (be.match(config.selmasks[t], state)) {
            seltype = @intCast(t);
            break;
        }
    }
    flint.selextend(evcol(), evrow(), seltype, done);
    if (done) setsel(flint.getsel());
}

fn bpress(button: u32) void {
    const state = modmask();
    if (isSet(MODE_MOUSE) and (state & config.forceselmod) == 0) {
        be.mousereport(.press, @intCast(button), state, evcol(), evrow(), win.mode);
        return;
    }
    if (flint.tisaltscr()) {
        for (&config.mshortcuts) |*ms| {
            if (button == ms.b and be.match(ms.mask, state)) {
                flint.ttywrite(ms.s, true);
                return;
            }
        }
    }
    for (&config.mkeys) |*mk| {
        if (button == mk.b and be.match(mk.mask, state)) {
            mk.func(&mk.arg);
            return;
        }
    }
    if (button == 1) {
        var now: c.struct_timespec = undefined;
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now);
        var snap: i32 = 0;
        if (timediff(now, tclick2) <= @as(f64, @floatFromInt(config.tripleclicktimeout))) {
            snap = flint.SNAP_LINE;
        } else if (timediff(now, tclick1) <= @as(f64, @floatFromInt(config.doubleclicktimeout))) {
            snap = flint.SNAP_WORD;
        }
        tclick2 = tclick1;
        tclick1 = now;
        flint.selstart(evcol(), evrow(), snap);
    }
}

fn brelease(button: u32) void {
    const state = modmask();
    if (isSet(MODE_MOUSE) and (state & config.forceselmod) == 0) {
        be.mousereport(.release, @intCast(button), state, evcol(), evrow(), win.mode);
        return;
    }
    if (button == 3) {
        selpaste(&Arg{ .i = 0 });
    } else if (button == 1) {
        mousesel(true);
    }
}

fn ptr_enter(_: ?*anyopaque, ptr: ?*c.struct_wl_pointer, serial: u32, _: ?*c.struct_wl_surface, sx: c.wl_fixed_t, sy: c.wl_fixed_t) callconv(.c) void {
    ptr_x = c.wl_fixed_to_double(sx);
    ptr_y = c.wl_fixed_to_double(sy);
    if (!cursor_loaded) {
        cursor_loaded = true;
        loadcursor();
    }
    if (cursor_image) |img| {
        c.wl_pointer_set_cursor(ptr, serial, cursor_surface, @intCast(img.*.hotspot_x), @intCast(img.*.hotspot_y));
    }
}

fn ptr_leave(_: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, _: ?*c.struct_wl_surface) callconv(.c) void {
    buttons_down = 0;
}

fn ptr_motion(_: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, sx: c.wl_fixed_t, sy: c.wl_fixed_t) callconv(.c) void {
    ptr_x = c.wl_fixed_to_double(sx);
    ptr_y = c.wl_fixed_to_double(sy);
    if (!running) return;
    const state = modmask();
    if (isSet(MODE_MOUSE) and (state & config.forceselmod) == 0) {
        wakeup = true;
        be.mousereport(.motion, 0, state, evcol(), evrow(), win.mode);
        return;
    }
    if ((buttons_down & 1) != 0) {
        wakeup = true;
        mousesel(false);
    }
}

fn ptr_button(_: ?*anyopaque, _: ?*c.struct_wl_pointer, serial: u32, _: u32, button: u32, state: u32) callconv(.c) void {
    last_serial = serial;
    if (!running) return;
    wakeup = true;
    const b: u32 = switch (button) {
        c.BTN_LEFT => 1,
        c.BTN_MIDDLE => 2,
        c.BTN_RIGHT => 3,
        c.BTN_SIDE => 8,
        c.BTN_EXTRA => 9,
        else => return,
    };
    const bit = @as(u32, 1) << @intCast(b - 1);
    if (state == c.WL_POINTER_BUTTON_STATE_PRESSED) {
        buttons_down |= bit;
        bpress(b);
    } else {
        buttons_down &= ~bit;
        brelease(b);
    }
}

fn ptr_axis(_: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, axis: u32, value: c.wl_fixed_t) callconv(.c) void {
    if (!running or axis != c.WL_POINTER_AXIS_VERTICAL_SCROLL) return;
    wakeup = true;
    if (axis_finger and config.smoothscroll and !isSet(MODE_MOUSE) and !flint.tisaltscr() and modmask() & ~config.ignoremod == 0) {
        flint.smoothscroll(-c.wl_fixed_to_double(value), false);
        return;
    }
    scroll_acc += c.wl_fixed_to_double(value);
    while (scroll_acc <= -10) : (scroll_acc += 10) {
        bpress(4);
        brelease(4);
    }
    while (scroll_acc >= 10) : (scroll_acc -= 10) {
        bpress(5);
        brelease(5);
    }
}

fn ptr_frame(_: ?*anyopaque, _: ?*c.struct_wl_pointer) callconv(.c) void {
    axis_finger = false;
}
fn ptr_axis_source(_: ?*anyopaque, _: ?*c.struct_wl_pointer, source: u32) callconv(.c) void {
    axis_finger = source == c.WL_POINTER_AXIS_SOURCE_FINGER;
}
fn ptr_axis_stop(_: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, _: u32) callconv(.c) void {
    scroll_acc = 0;
    if (running and config.smoothscroll) {
        flint.smoothsettle();
        wakeup = true;
    }
}
fn ptr_axis_discrete(_: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, _: i32) callconv(.c) void {}

const pointer_listener = c.struct_wl_pointer_listener{
    .enter = ptr_enter,
    .leave = ptr_leave,
    .motion = ptr_motion,
    .button = ptr_button,
    .axis = ptr_axis,
    .frame = ptr_frame,
    .axis_source = ptr_axis_source,
    .axis_stop = ptr_axis_stop,
    .axis_discrete = ptr_axis_discrete,
};

fn seat_caps(_: ?*anyopaque, s: ?*c.struct_wl_seat, caps: u32) callconv(.c) void {
    if ((caps & c.WL_SEAT_CAPABILITY_KEYBOARD) != 0 and keyboard == null) {
        keyboard = c.wl_seat_get_keyboard(s);
        _ = c.wl_keyboard_add_listener(keyboard, &keyboard_listener, null);
    } else if ((caps & c.WL_SEAT_CAPABILITY_KEYBOARD) == 0 and keyboard != null) {
        c.wl_keyboard_destroy(keyboard);
        keyboard = null;
    }
    if ((caps & c.WL_SEAT_CAPABILITY_POINTER) != 0 and pointer == null) {
        pointer = c.wl_seat_get_pointer(s);
        _ = c.wl_pointer_add_listener(pointer, &pointer_listener, null);
    } else if ((caps & c.WL_SEAT_CAPABILITY_POINTER) == 0 and pointer != null) {
        c.wl_pointer_destroy(pointer);
        pointer = null;
    }
}

fn seat_name(_: ?*anyopaque, _: ?*c.struct_wl_seat, _: [*c]const u8) callconv(.c) void {}

const seat_listener = c.struct_wl_seat_listener{ .capabilities = seat_caps, .name = seat_name };

fn wm_ping(_: ?*anyopaque, base: ?*c.struct_xdg_wm_base, serial: u32) callconv(.c) void {
    c.xdg_wm_base_pong(base, serial);
}

const wm_base_listener = c.struct_xdg_wm_base_listener{ .ping = wm_ping };

fn xsurface_configure(_: ?*anyopaque, xs: ?*c.struct_xdg_surface, serial: u32) callconv(.c) void {
    c.xdg_surface_ack_configure(xs, serial);
    wakeup = true;
    const w = if (pending_w > 0) pending_w else win.w;
    const h = if (pending_h > 0) pending_h else win.h;
    if (!configured or w != win.w or h != win.h) {
        if (running) {
            win.w = w;
            win.h = h;
            needs_resize = true;
        } else {
            win.w = w;
            win.h = h;
        }
    }
    configured = true;
    need_present = true;
}

const xsurface_listener = c.struct_xdg_surface_listener{ .configure = xsurface_configure };

fn top_configure(_: ?*anyopaque, _: ?*c.struct_xdg_toplevel, w: i32, h: i32, _: [*c]c.struct_wl_array) callconv(.c) void {
    pending_w = w;
    pending_h = h;
}

fn top_close(_: ?*anyopaque, _: ?*c.struct_xdg_toplevel) callconv(.c) void {
    closed = true;
    wakeup = true;
}

fn top_bounds(_: ?*anyopaque, _: ?*c.struct_xdg_toplevel, _: i32, _: i32) callconv(.c) void {}
fn top_caps(_: ?*anyopaque, _: ?*c.struct_xdg_toplevel, _: [*c]c.struct_wl_array) callconv(.c) void {}

const toplevel_listener = c.struct_xdg_toplevel_listener{
    .configure = top_configure,
    .close = top_close,
    .configure_bounds = top_bounds,
    .wm_capabilities = top_caps,
};

fn deco_configure(_: ?*anyopaque, _: ?*c.struct_zxdg_toplevel_decoration_v1, _: u32) callconv(.c) void {}

const deco_listener = c.struct_zxdg_toplevel_decoration_v1_listener{ .configure = deco_configure };

fn bind(reg: ?*c.struct_wl_registry, name: u32, iface: *const c.struct_wl_interface, version: u32, want: u32) ?*anyopaque {
    return c.wl_registry_bind(reg, name, iface, @min(version, want));
}

fn reg_global(_: ?*anyopaque, reg: ?*c.struct_wl_registry, name: u32, iface_c: [*c]const u8, version: u32) callconv(.c) void {
    const iface = std.mem.span(iface_c);
    const eq = std.mem.eql;
    if (eq(u8, iface, "wl_compositor")) {
        compositor = @ptrCast(bind(reg, name, &c.wl_compositor_interface, version, 4));
    } else if (eq(u8, iface, "wl_shm")) {
        shm = @ptrCast(bind(reg, name, &c.wl_shm_interface, version, 1));
    } else if (eq(u8, iface, "xdg_wm_base")) {
        wm_base = @ptrCast(bind(reg, name, &c.xdg_wm_base_interface, version, 2));
        _ = c.xdg_wm_base_add_listener(wm_base, &wm_base_listener, null);
    } else if (eq(u8, iface, "wl_seat") and seat == null) {
        seat = @ptrCast(bind(reg, name, &c.wl_seat_interface, version, 5));
        _ = c.wl_seat_add_listener(seat, &seat_listener, null);
    } else if (eq(u8, iface, "wl_data_device_manager")) {
        ddm = @ptrCast(bind(reg, name, &c.wl_data_device_manager_interface, version, 3));
    } else if (eq(u8, iface, "zwp_primary_selection_device_manager_v1")) {
        psm = @ptrCast(bind(reg, name, &c.zwp_primary_selection_device_manager_v1_interface, version, 1));
    } else if (eq(u8, iface, "zxdg_decoration_manager_v1")) {
        decoman = @ptrCast(bind(reg, name, &c.zxdg_decoration_manager_v1_interface, version, 1));
    }
}

fn reg_remove(_: ?*anyopaque, _: ?*c.struct_wl_registry, _: u32) callconv(.c) void {}

const registry_listener = c.struct_wl_registry_listener{ .global = reg_global, .global_remove = reg_remove };

fn loadcursor() void {
    var size: c_int = 24;
    if (c.getenv("XCURSOR_SIZE")) |s| {
        const v = c.atoi(s);
        if (v > 0) size = v;
    }
    cursor_theme = c.wl_cursor_theme_load(c.getenv("XCURSOR_THEME"), size, shm);
    const theme = cursor_theme orelse return;
    var cur = c.wl_cursor_theme_get_cursor(theme, "xterm");
    if (cur == null) cur = c.wl_cursor_theme_get_cursor(theme, "text");
    if (cur == null) cur = c.wl_cursor_theme_get_cursor(theme, "left_ptr");
    if (cur == null) return;
    if (cur.*.image_count == 0) return;
    const img = cur.*.images[0];
    cursor_image = img;
    cursor_surface = c.wl_compositor_create_surface(compositor);
    c.wl_surface_attach(cursor_surface, c.wl_cursor_image_get_buffer(img), 0, 0);
    c.wl_surface_damage(cursor_surface, 0, 0, @intCast(img.*.width), @intCast(img.*.height));
    c.wl_surface_commit(cursor_surface);
}

fn setupxkb() void {
    xkb_ctx = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS);
    repeat_fd = c.timerfd_create(c.CLOCK_MONOTONIC, c.TFD_NONBLOCK | c.TFD_CLOEXEC);
}

fn doreload() void {
    conffile.load();
    xloadcols();
    unloadfonts();
    usedfont = be.opt_font orelse config.font;
    loadfonts(usedfont, 0);
    _ = xsetcursor(@intCast(config.cursorshape));
    cresize(win.w, win.h);
    flint.redraw();
}

fn run() void {
    const ttyfd = flint.ttynew(be.opt_line, config.shell, be.opt_io, be.opt_cmd);
    running = true;
    cresize(win.w, win.h);
    flint.redraw();

    const wlfd = c.wl_display_get_fd(display);
    var now: c.struct_timespec = undefined;
    var lastblink: c.struct_timespec = .{};
    var trigger: c.struct_timespec = .{};
    const blinktimeout: f64 = @floatFromInt(config.blinktimeout);
    var timeout: f64 = -1;
    var drawing = false;

    while (true) {
        if (closed) {
            flint.ttyhangup();
            c.exit(0);
        }
        if (be.takereload()) doreload();

        while (c.wl_display_prepare_read(display) != 0) _ = c.wl_display_dispatch_pending(display);
        _ = c.wl_display_flush(display);

        var fds = [_]c.struct_pollfd{
            .{ .fd = wlfd, .events = c.POLLIN, .revents = 0 },
            .{ .fd = ttyfd, .events = c.POLLIN, .revents = 0 },
            .{ .fd = repeat_fd, .events = c.POLLIN, .revents = 0 },
        };
        const ms: c_int = if (timeout < 0) -1 else @intFromFloat(@ceil(timeout));
        const pr = c.poll(&fds, if (repeat_fd >= 0) 3 else 2, ms);
        if (pr < 0) {
            c.wl_display_cancel_read(display);
            if (flint.errno() == c.EINTR) continue;
            die("poll failed: {s}\n", .{flint.strerr()});
        }
        if ((fds[0].revents & c.POLLIN) != 0) {
            if (c.wl_display_read_events(display) != 0) die("lost the Wayland connection\n", .{});
        } else {
            c.wl_display_cancel_read(display);
        }
        if ((fds[0].revents & (c.POLLHUP | c.POLLERR)) != 0) die("lost the Wayland connection\n", .{});
        _ = c.wl_display_dispatch_pending(display);
        if (needs_resize) {
            needs_resize = false;
            cresize(win.w, win.h);
            flint.redraw();
        }
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now);

        const ttyready = (fds[1].revents & (c.POLLIN | c.POLLHUP)) != 0;
        if (ttyready) _ = flint.ttyread();

        var keyrepeat = false;
        if (repeat_fd >= 0 and (fds[2].revents & c.POLLIN) != 0) {
            var expirations: u64 = 0;
            if (c.read(repeat_fd, &expirations, 8) == 8) {
                var i: u64 = 0;
                while (i < @min(expirations, 8)) : (i += 1) handlekeycode(repeat_key);
                keyrepeat = true;
            }
        }

        const xev = wakeup or keyrepeat;
        wakeup = false;
        if (pr > 0 and !ttyready and !xev and !flint.smoothactive()) continue;
        const animating = flint.smoothstep();
        if ((ttyready or xev) and !animating) {
            if (!drawing) {
                trigger = now;
                if (isSet(MODE_BLINK)) win.mode ^= MODE_BLINK;
                lastblink = now;
                drawing = true;
            }
            timeout = (config.maxlatency - timediff(now, trigger)) / config.maxlatency * config.minlatency;
            if (timeout > 0) continue;
        }

        timeout = -1;
        if (blinktimeout != 0 and (cursorblinks or flint.tattrset(flint.ATTR_BLINK))) {
            timeout = blinktimeout - timediff(now, lastblink);
            if (timeout <= 0) {
                if (-timeout > blinktimeout) win.mode |= MODE_BLINK;
                win.mode ^= MODE_BLINK;
                flint.tsetdirtattr(flint.ATTR_BLINK);
                lastblink = now;
                timeout = blinktimeout;
            }
        }

        if (flint.smoothactive() and frame_cb == null) timeout = if (timeout < 0) 8 else @min(timeout, 8);
        flint.draw();
        drawing = false;
    }
}

pub fn start() bool {
    display = c.wl_display_connect(null) orelse return false;
    registry = c.wl_display_get_registry(display);
    _ = c.wl_registry_add_listener(registry, &registry_listener, null);
    _ = c.wl_display_roundtrip(display);
    if (compositor == null or shm == null or wm_base == null) {
        c.wl_display_disconnect(display);
        display = null;
        return false;
    }
    setupxkb();

    if (ddm != null and seat != null) {
        ddev = c.wl_data_device_manager_get_data_device(ddm, seat);
        _ = c.wl_data_device_add_listener(ddev, &data_device_listener, null);
    }
    if (psm != null and seat != null) {
        pdev = c.zwp_primary_selection_device_manager_v1_get_device(psm, seat);
        _ = c.zwp_primary_selection_device_v1_add_listener(pdev, &prim_device_listener, null);
    }

    if (c.FcInit() == 0) die("could not init fontconfig.\n", .{});
    usedfont = be.opt_font orelse config.font;
    loadfonts(usedfont, 0);
    xloadcols();

    flint.tnew(@intCast(config.cols), @intCast(config.rows));

    const bpx = config.borderpx;
    win.w = 2 * bpx + @as(i32, @intCast(config.cols)) * win.cw;
    win.h = 2 * bpx + @as(i32, @intCast(config.rows)) * win.ch;
    win.mode = MODE_NUMLOCK | MODE_VISIBLE;

    surface = c.wl_compositor_create_surface(compositor);
    xsurface = c.xdg_wm_base_get_xdg_surface(wm_base, surface);
    _ = c.xdg_surface_add_listener(xsurface, &xsurface_listener, null);
    toplevel = c.xdg_surface_get_toplevel(xsurface);
    _ = c.xdg_toplevel_add_listener(toplevel, &toplevel_listener, null);
    c.xdg_toplevel_set_app_id(toplevel, be.opt_class orelse "flint");
    flint.resettitle();
    c.xdg_toplevel_set_min_size(toplevel, win.cw + 2 * bpx, win.ch + 2 * bpx);
    if (decoman) |dm| {
        deco = c.zxdg_decoration_manager_v1_get_toplevel_decoration(dm, toplevel);
        _ = c.zxdg_toplevel_decoration_v1_add_listener(deco, &deco_listener, null);
        c.zxdg_toplevel_decoration_v1_set_mode(deco, c.ZXDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
    }
    c.wl_surface_commit(surface);
    while (!configured) {
        if (c.wl_display_dispatch(display) < 0) die("lost the Wayland connection\n", .{});
    }

    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &tclick1);
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &tclick2);
    flint.selinit();
    run();
    return true;
}
