const std = @import("std");
const c = @import("c");
const build_options = @import("build_options");
const flint = @import("flint.zig");
const config = @import("config.zig");
const hb = @import("hb.zig").Shaper([*c]c.XftFont, xftlock, xftunlock, c.XftGlyphFontSpec, addextra);

// Glyphs drawn on top of a cell (combining marks), for the specs that the
// last xmakeglyphfontspecs() call filled.
const ExtraSpec = struct { idx: usize, spec: c.XftGlyphFontSpec };
var extras: ?[*]ExtraSpec = null;
var extralen: usize = 0;
var extracap: usize = 0;
var extraowner: usize = 0;

fn addextra(specs: [*]c.XftGlyphFontSpec, i: usize, glyph: c_uint, dx: f64, dy: f64) void {
    if (extralen >= extracap) {
        extracap = @max(extracap * 2, 16);
        extras = flint.xrealloc(ExtraSpec, extras, extracap);
    }
    var spec = specs[i];
    spec.glyph = glyph;
    spec.x = @intCast(@as(i32, spec.x) + @as(i32, @intFromFloat(@round(dx))));
    spec.y = @intCast(@as(i32, spec.y) - @as(i32, @intFromFloat(@round(dy))));
    extras.?[extralen] = .{ .idx = i, .spec = spec };
    extralen += 1;
}

fn drawextras(specs: [*]const c.XftGlyphFontSpec, len: i32, fg: *c.XftColor) void {
    const at = @intFromPtr(specs);
    if (extralen == 0 or at < extraowner) return;
    const first = (at - extraowner) / @sizeOf(c.XftGlyphFontSpec);
    for (extras.?[0..extralen]) |*e| {
        if (e.idx >= first and e.idx < first + idx(len))
            c.XftDrawGlyphFontSpec(xw.draw, fg, &e.spec, 1);
    }
}

fn xftlock(f: [*c]c.XftFont) c.FT_Face {
    return c.XftLockFace(f);
}

fn xftunlock(f: [*c]c.XftFont) void {
    c.XftUnlockFace(f);
}
const boxdraw = @import("boxdraw.zig");
const conffile = @import("conffile.zig");
const builtin = @import("builtin");
const be = @import("backend.zig");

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
const MODE_KBDLOCK = be.MODE_KBDLOCK;
const MODE_HIDE = be.MODE_HIDE;
const MODE_BLINK = be.MODE_BLINK;
const MODE_FOCUS = be.MODE_FOCUS;
const MODE_BRCKTPASTE = be.MODE_BRCKTPASTE;
const MODE_NUMLOCK = be.MODE_NUMLOCK;
const MODE_MOUSE = be.MODE_MOUSE;

const XEMBED_FOCUS_IN = 4;
const XEMBED_FOCUS_OUT = 5;

inline fn isSet(flag: u32) bool {
    return (win.mode & flag) != 0;
}

inline fn truered(v: u32) u16 {
    return @truncate((v & 0xff0000) >> 8);
}
inline fn truegreen(v: u32) u16 {
    return @truncate(v & 0xff00);
}
inline fn trueblue(v: u32) u16 {
    return @truncate((v & 0xff) << 8);
}

inline fn idx(i: anytype) usize {
    return @intCast(i);
}

const TermWindow = struct {
    tw: i32 = 0,
    th: i32 = 0,
    w: i32 = 0,
    h: i32 = 0,
    hborderpx: i32 = 0,
    vborderpx: i32 = 0,
    ch: i32 = 0,
    cw: i32 = 0,
    cyo: i32 = 0,
    mode: u32 = 0,
    cursor: i32 = 0,
};

const XWindow = struct {
    dpy: ?*c.Display = null,
    cmap: c.Colormap = 0,
    win: c.Window = 0,
    buf: c.Drawable = 0,
    buf_w: i32 = 0,
    buf_h: i32 = 0,
    specbuf: [*]c.XftGlyphFontSpec = undefined,
    xembed: c.Atom = 0,
    wmdeletewin: c.Atom = 0,
    netwmname: c.Atom = 0,
    netwmicon: c.Atom = 0,
    netwmiconname: c.Atom = 0,
    netwmpid: c.Atom = 0,
    clipboard: c.Atom = 0,
    incr: c.Atom = 0,
    targets: c.Atom = 0,
    argb32_fmt: ?*c.XRenderPictFormat = null,
    img_gc: c.GC = null,
    xim: c.XIM = null,
    xic: c.XIC = null,
    draw: ?*c.XftDraw = null,
    vis: [*c]c.Visual = null,
    attrs: c.XSetWindowAttributes = .{},
    scr: c_int = 0,
    isfixed: bool = false,
    depth: c_int = 0,
    l: c_int = 0,
    t: c_int = 0,
    gm: c_int = 0,
};

const XSelection = struct {
    xtarget: c.Atom = 0,
    primary: ?[*:0]u8 = null,
    clipboard: ?[*:0]u8 = null,
    tclick1: c.struct_timespec = .{},
    tclick2: c.struct_timespec = .{},
};

const Font = struct {
    height: i32 = 0,
    width: i32 = 0,
    ascent: i32 = 0,
    descent: i32 = 0,
    badslant: bool = false,
    badweight: bool = false,
    lbearing: i16 = 0,
    rbearing: i16 = 0,
    match: [*c]c.XftFont = null,
    set: [*c]c.FcFontSet = null,
    cset: [*c]c.FcFontSet = null,
    pattern: ?*c.FcPattern = null,
    ascii: [128]c.FT_UInt = @splat(0),
    ascii_init: bool = false,
};

const DC = struct {
    col: [*]c.XftColor = undefined,
    collen: usize = 0,
    font: Font = .{},
    bfont: Font = .{},
    ifont: Font = .{},
    ibfont: Font = .{},
    gc: c.GC = null,
};

const XEventHandler = *const fn (*c.XEvent) void;

const handler: [c.LASTEvent]?XEventHandler = blk: {
    var h: [c.LASTEvent]?XEventHandler = @splat(null);
    h[c.KeyPress] = kpress;
    h[c.ClientMessage] = cmessage;
    h[c.ConfigureNotify] = resize;
    h[c.VisibilityNotify] = visibility;
    h[c.UnmapNotify] = unmap;
    h[c.Expose] = expose;
    h[c.FocusIn] = focus;
    h[c.FocusOut] = focus;
    h[c.MotionNotify] = bmotion;
    h[c.ButtonPress] = bpress;
    h[c.ButtonRelease] = brelease;
    h[c.SelectionNotify] = selnotify;
    h[c.PropertyNotify] = propnotify;
    h[c.SelectionRequest] = selrequest;
    h[c.SelectionClear] = selclear;
    break :blk h;
};

var dc: DC = .{};
var xw: XWindow = .{};
var xsel: XSelection = .{};
var win: TermWindow = .{};

const FRC_NORMAL = 0;
const FRC_ITALIC = 1;
const FRC_BOLD = 2;
const FRC_ITALICBOLD = 3;
const FRC_COLOR = 4;

const Fontcache = struct {
    font: [*c]c.XftFont,
    flags: i32,
    unicodep: Rune,
};

var frc: ?[*]Fontcache = null;
var frclen: usize = 0;
var frccap: usize = 0;
var spare_loaded = false;
var base_font_pattern: ?*c.FcPattern = null;
var usedfont: [*:0]const u8 = "";
var usedfontsize: f64 = 0;
var defaultfontsize: f64 = 0;

const GCACHE_SIZE = 1024;
const GlyphCacheEntry = struct {
    rune: Rune = 0,
    flags: i32 = -1,
    font: [*c]c.XftFont = null, // null => negative (tofu) cache
    glyph: c.FT_UInt = 0,
};
var gcache: [GCACHE_SIZE]GlyphCacheEntry = @splat(.{});

fn gcacheClear() void {
    gcache = @splat(.{});
}

inline fn gcacheSlot(rune: Rune, flags: i32) usize {
    return ((rune *% 2654435761) ^ (@as(u32, @bitCast(flags)) *% 40503)) & (GCACHE_SIZE - 1);
}

var pending_w: i32 = 0;
var pending_h: i32 = 0;
var resize_pending = false;
var expose_pending = false;
var xev_dirty = false;

var cursorblinks = false;

var cursor: c.Cursor = 0;
var xmousefg: c.XColor = .{};
var xmousebg: c.XColor = .{};

var damage: be.Damage = .{ .full = true };

inline fn drawrect(color: *const c.XftColor, x: i32, y: i32, w: i32, h: i32) void {
    if (w <= 0 or h <= 0) return;
    damage.add(y, y + h);
    c.XftDrawRect(xw.draw, color, x, y, @bitCast(w), @bitCast(h));
}

inline fn packMask(val16: u16, mask: c_ulong) c_ulong {
    if (mask == 0) return 0;
    const shift: u6 = @intCast(@ctz(mask));
    const shifted = mask >> shift;
    const bits: u6 = @intCast(@popCount(shifted));
    const v: c_ulong = if (bits >= 16) val16 else (@as(c_ulong, val16) >> @intCast(16 - bits));
    return (v << shift) & mask;
}

inline fn makeColor(r16: u16, g16: u16, b16: u16, a16: u16) c.XftColor {
    var col = c.XftColor{
        .pixel = 0,
        .color = .{ .red = r16, .green = g16, .blue = b16, .alpha = a16 },
    };
    if (xw.vis != null and xw.vis.*.class == c.TrueColor) {
        const amask: c_ulong = if (xw.depth == 32)
            (~(xw.vis.*.red_mask | xw.vis.*.green_mask | xw.vis.*.blue_mask)) & 0xffffffff
        else
            0;
        col.pixel = packMask(r16, xw.vis.*.red_mask) |
            packMask(g16, xw.vis.*.green_mask) |
            packMask(b16, xw.vis.*.blue_mask) |
            packMask(a16, amask);
    } else {
        _ = c.XftColorAllocValue(xw.dpy, xw.vis, xw.cmap, &col.color, &col);
    }
    return col;
}

fn internAtom(name: [*:0]const u8) c.Atom {
    return c.XInternAtom(xw.dpy, name, 0);
}

pub fn clipcopy(_: *const Arg) void {
    c.free(xsel.clipboard);
    xsel.clipboard = null;

    if (xsel.primary) |p| {
        xsel.clipboard = flint.xstrdup(p);
        _ = c.XSetSelectionOwner(xw.dpy, xw.clipboard, xw.win, c.CurrentTime);
    }
}

pub fn clippaste(_: *const Arg) void {
    _ = c.XConvertSelection(xw.dpy, xw.clipboard, xsel.xtarget, xw.clipboard, xw.win, c.CurrentTime);
}

pub fn selpaste(_: *const Arg) void {
    _ = c.XConvertSelection(xw.dpy, c.XA_PRIMARY, xsel.xtarget, c.XA_PRIMARY, xw.win, c.CurrentTime);
}

pub fn numlock(_: *const Arg) void {
    win.mode ^= MODE_NUMLOCK;
}

pub fn changealpha(arg: *const Arg) void {
    if (config.alpha > 1 and arg.f == 2)
        config.alpha = 1;
    if ((config.alpha > 0 and arg.f < 0) or (config.alpha < 1 and arg.f > 0))
        config.alpha += arg.f;
    if (config.alpha < 0) config.alpha = 0;
    if (config.alpha > 1) config.alpha = 1;

    xloadcols();
    flint.redraw();
}

pub fn zoom(arg: *const Arg) void {
    const larg = Arg{ .f = @floatCast(usedfontsize + arg.f) };
    zoomabs(&larg);
}

pub fn zoomabs(arg: *const Arg) void {
    xunloadfonts();
    xloadfonts(usedfont, arg.f);
    xloadsparefonts();
    cresize(0, 0);
    flint.redraw();
    xhints();
}

pub fn zoomreset(_: *const Arg) void {
    if (defaultfontsize > 0) {
        const larg = Arg{ .f = @floatCast(defaultfontsize) };
        zoomabs(&larg);
    }
}

fn evcol(e: *c.XEvent) i32 {
    const px = limit(e.xbutton.x - config.borderpx, 0, win.tw - 1);
    return @divTrunc(px, win.cw);
}

fn evrow(e: *c.XEvent) i32 {
    const py = limit(e.xbutton.y - config.borderpx - flint.scrolloffset(), 0, win.th - 1);
    return @divTrunc(py, win.ch);
}

fn mousesel(e: *c.XEvent, done: bool) void {
    var seltype = flint.SEL_REGULAR;
    const state = e.xbutton.state & ~(@as(u32, c.Button1Mask) | config.forceselmod);

    var t: usize = 1;
    while (t < config.selmasks.len) : (t += 1) {
        if (match(config.selmasks[t], state)) {
            seltype = @intCast(t);
            break;
        }
    }
    flint.selextend(evcol(e), evrow(e), seltype, done);
    if (done) setsel(flint.getsel(), e.xbutton.time);
}

fn mousereport(e: *c.XEvent) void {
    const ev: be.MouseEvent = switch (e.xbutton.type) {
        c.MotionNotify => .motion,
        c.ButtonRelease => .release,
        else => .press,
    };
    be.mousereport(ev, @intCast(e.xbutton.button), e.xbutton.state, evcol(e), evrow(e), win.mode);
}

fn bpress(e: *c.XEvent) void {
    if (isSet(MODE_MOUSE) and (e.xbutton.state & config.forceselmod) == 0) {
        mousereport(e);
        return;
    }

    if (flint.tisaltscr()) {
        for (&config.mshortcuts) |*ms| {
            if (e.xbutton.button == ms.b and match(ms.mask, e.xbutton.state)) {
                flint.ttywrite(ms.s, true);
                return;
            }
        }
    }

    for (&config.mkeys) |*mk| {
        if (e.xbutton.button == mk.b and match(mk.mask, e.xbutton.state)) {
            mk.func(&mk.arg);
            return;
        }
    }

    if (e.xbutton.button == c.Button1) {
        var now: c.struct_timespec = undefined;
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now);
        var snap: i32 = 0;
        if (timediff(now, xsel.tclick2) <= @as(f64, @floatFromInt(config.tripleclicktimeout))) {
            snap = flint.SNAP_LINE;
        } else if (timediff(now, xsel.tclick1) <= @as(f64, @floatFromInt(config.doubleclicktimeout))) {
            snap = flint.SNAP_WORD;
        }
        xsel.tclick2 = xsel.tclick1;
        xsel.tclick1 = now;

        flint.selstart(evcol(e), evrow(e), snap);
    }
}

fn selclear(e: *c.XEvent) void {
    const sel = e.xselectionclear.selection;
    if (sel == c.XA_PRIMARY) {
        c.free(xsel.primary);
        xsel.primary = null;
        flint.selclear();
    } else if (sel == xw.clipboard) {
        c.free(xsel.clipboard);
        xsel.clipboard = null;
    }
}

fn propnotify(e: *c.XEvent) void {
    const xpev = &e.xproperty;
    if (xpev.state == c.PropertyNewValue and (xpev.atom == c.XA_PRIMARY or xpev.atom == xw.clipboard))
        selnotify(e);
}

fn selnotify(e: *c.XEvent) void {
    var nitems: c_ulong = 0;
    var ofs: c_ulong = 0;
    var rem: c_ulong = 0;
    var format: c_int = 0;
    var data: [*c]u8 = null;
    var typ: c.Atom = 0;
    var property: c.Atom = c.None;

    const incratom = xw.incr;

    if (e.type == c.SelectionNotify) {
        property = e.xselection.property;
    } else if (e.type == c.PropertyNotify) {
        property = e.xproperty.atom;
    }

    if (property == c.None) return;

    while (true) {
        if (c.XGetWindowProperty(xw.dpy, xw.win, property, @intCast(ofs), c.BUFSIZ / 4, c.False, c.AnyPropertyType, &typ, &format, &nitems, &rem, &data) != 0) {
            std.debug.print("Clipboard allocation failed\n", .{});
            return;
        }

        if (e.type == c.PropertyNotify and nitems == 0 and rem == 0) {
            xw.attrs.event_mask &= ~@as(c_long, c.PropertyChangeMask);
            _ = c.XChangeWindowAttributes(xw.dpy, xw.win, c.CWEventMask, &xw.attrs);
        }

        if (typ == incratom) {
            xw.attrs.event_mask |= c.PropertyChangeMask;
            _ = c.XChangeWindowAttributes(xw.dpy, xw.win, c.CWEventMask, &xw.attrs);

            _ = c.XDeleteProperty(xw.dpy, xw.win, property);
            if (data != null) _ = c.XFree(data);
            if (rem > 0) continue else break;
        }

        const nbytes: usize = @intCast(nitems * @as(c_ulong, @intCast(format)) / 8);
        const bytes: []u8 = if (data != null) data[0..nbytes] else &.{};
        for (bytes) |*b| {
            if (b.* == '\n') b.* = '\r';
        }

        if (isSet(MODE_BRCKTPASTE) and ofs == 0) flint.ttywrite("\x1b[200~", false);
        flint.ttywrite(bytes, true);
        if (isSet(MODE_BRCKTPASTE) and rem == 0) flint.ttywrite("\x1b[201~", false);
        if (data != null) _ = c.XFree(data);
        ofs += nitems * @as(c_ulong, @intCast(format)) / 32;
        if (rem == 0) break;
    }

    _ = c.XDeleteProperty(xw.dpy, xw.win, property);
}

pub fn xclipcopy() void {
    clipcopy(&Arg{ .i = 0 });
}

fn selrequest(e: *c.XEvent) void {
    const xsre = &e.xselectionrequest;
    var xev: c.XEvent = std.mem.zeroes(c.XEvent);
    xev.xselection.type = c.SelectionNotify;
    xev.xselection.requestor = xsre.requestor;
    xev.xselection.selection = xsre.selection;
    xev.xselection.target = xsre.target;
    xev.xselection.time = xsre.time;
    if (xsre.property == c.None) xsre.property = xsre.target;

    xev.xselection.property = c.None;

    if (xsre.target == xw.targets) {
        const string: c.Atom = xsel.xtarget;
        _ = c.XChangeProperty(xsre.display, xsre.requestor, xsre.property, c.XA_ATOM, 32, c.PropModeReplace, @ptrCast(&string), 1);
        xev.xselection.property = xsre.property;
    } else if (xsre.target == xsel.xtarget or xsre.target == c.XA_STRING) {
        var seltext: ?[*:0]u8 = undefined;
        if (xsre.selection == c.XA_PRIMARY) {
            seltext = xsel.primary;
        } else if (xsre.selection == xw.clipboard) {
            seltext = xsel.clipboard;
        } else {
            std.debug.print("Unhandled clipboard selection 0x{x}\n", .{xsre.selection});
            return;
        }
        if (seltext) |t| {
            _ = c.XChangeProperty(xsre.display, xsre.requestor, xsre.property, xsre.target, 8, c.PropModeReplace, t, @intCast(c.strlen(t)));
            xev.xselection.property = xsre.property;
        }
    }

    if (c.XSendEvent(xsre.display, xsre.requestor, 1, 0, &xev) == 0)
        std.debug.print("Error sending SelectionNotify event\n", .{});
}

fn setsel(str: ?[*:0]u8, t: c.Time) void {
    const s = str orelse return;

    c.free(xsel.primary);
    xsel.primary = s;

    _ = c.XSetSelectionOwner(xw.dpy, c.XA_PRIMARY, xw.win, t);
    if (c.XGetSelectionOwner(xw.dpy, c.XA_PRIMARY) != xw.win)
        flint.selclear();
}

pub fn xsetsel(str: ?[*:0]u8) void {
    setsel(str, c.CurrentTime);
}

fn brelease(e: *c.XEvent) void {
    if (isSet(MODE_MOUSE) and (e.xbutton.state & config.forceselmod) == 0) {
        mousereport(e);
        return;
    }
    if (e.xbutton.button == c.Button3) {
        selpaste(&Arg{ .i = 0 });
    } else if (e.xbutton.button == c.Button1) {
        mousesel(e, true);
    }
}

fn bmotion(e: *c.XEvent) void {
    if (isSet(MODE_MOUSE) and (e.xbutton.state & config.forceselmod) == 0) {
        mousereport(e);
        return;
    }
    mousesel(e, false);
}

fn cresize(width: i32, height: i32) void {
    if (width != 0) win.w = width;
    if (height != 0) win.h = height;

    var col = @divTrunc(win.w - 2 * config.borderpx, win.cw);
    var row = @divTrunc(win.h - 2 * config.borderpx, win.ch);
    col = @max(1, col);
    row = @max(1, row);

    flint.tresize(col, row);
    xresize(col, row);
    flint.ttyresize(win.tw, win.th);
}

fn xresize(col: i32, row: i32) void {
    win.tw = col * win.cw;
    win.th = row * win.ch;

    if (xw.buf == 0 or xw.buf_w != win.w or xw.buf_h != win.h) {
        if (xw.buf != 0) _ = c.XFreePixmap(xw.dpy, xw.buf);
        xw.buf = c.XCreatePixmap(xw.dpy, xw.win, @intCast(win.w), @intCast(win.h), @intCast(xw.depth));
        xw.buf_w = win.w;
        xw.buf_h = win.h;
        c.XftDrawChange(xw.draw, xw.buf);
        xclear(0, 0, win.w, win.h);
    }
    damage.setfull();

    xw.specbuf = flint.xrealloc(c.XftGlyphFontSpec, xw.specbuf, idx(col));
}

inline fn sixd_to_16bit(v: i32) u16 {
    return if (v == 0) 0 else @intCast(0x3737 + 0x2828 * v);
}

fn xloadcolor(i: i32, name_in: ?[*:0]const u8, ncolor: *c.XftColor) bool {
    var color = c.XRenderColor{ .alpha = 0xffff };
    var name = name_in;

    if (name == null) {
        if (between(i, 16, 255)) {
            if (i < 6 * 6 * 6 + 16) {
                color.red = sixd_to_16bit(@mod(@divTrunc(i - 16, 36), 6));
                color.green = sixd_to_16bit(@mod(@divTrunc(i - 16, 6), 6));
                color.blue = sixd_to_16bit(@mod(i - 16, 6));
            } else {
                color.red = @intCast(0x0808 + 0x0a0a * (i - (6 * 6 * 6 + 16)));
                color.green = color.red;
                color.blue = color.red;
            }
            return c.XftColorAllocValue(xw.dpy, xw.vis, xw.cmap, &color, ncolor) != 0;
        } else {
            name = config.colorname[idx(i)];
        }
    }

    return c.XftColorAllocName(xw.dpy, xw.vis, xw.cmap, name, ncolor) != 0;
}

var colors_loaded = false;

pub fn xloadcols() void {
    if (colors_loaded) {
        for (dc.col[0..dc.collen]) |*cp| c.XftColorFree(xw.dpy, xw.vis, xw.cmap, cp);
    } else {
        dc.collen = @max(config.colorname.len, 256);
        dc.col = flint.xmalloc(c.XftColor, dc.collen);
    }

    for (0..dc.collen) |i| {
        if (!xloadcolor(@intCast(i), null, &dc.col[i])) {
            if (i < config.colorname.len and config.colorname[i] != null)
                die("could not allocate color '{s}'\n", .{std.mem.span(config.colorname[i].?)})
            else
                die("could not allocate color {d}\n", .{i});
        }
    }

    if (be.opt_alpha) |a| config.alpha = c.strtof(a, null);
    const alpha = limit(config.alpha, 0, 1);
    const bg = &dc.col[config.defaultbg];
    bg.color.alpha = @intFromFloat(0xffff * alpha);
    bg.color.red = @as(u16, @intFromFloat(@as(f32, @floatFromInt(bg.color.red)) * alpha)) & 0xff00;
    bg.color.green = @as(u16, @intFromFloat(@as(f32, @floatFromInt(bg.color.green)) * alpha)) & 0xff00;
    bg.color.blue = @as(u16, @intFromFloat(@as(f32, @floatFromInt(bg.color.blue)) * alpha)) & 0xff00;
    bg.pixel &= 0x00FFFFFF;
    bg.pixel |= @as(c_ulong, @as(u8, @intFromFloat(0xff * alpha))) << 24;
    colors_loaded = true;
}

pub fn xsetcolorname(i: i32, name: ?[*:0]const u8) bool {
    if (i < 0 or i >= dc.collen) return true;

    var ncolor: c.XftColor = undefined;
    if (!xloadcolor(i, name, &ncolor)) return true;

    c.XftColorFree(xw.dpy, xw.vis, xw.cmap, &dc.col[idx(i)]);
    dc.col[idx(i)] = ncolor;
    if (i == config.defaultbg)
        dc.col[config.defaultbg].color.alpha = @intFromFloat(0xffff * limit(config.alpha, 0, 1));

    return false;
}

fn xclear(x1: i32, y1: i32, x2: i32, y2: i32) void {
    drawrect(&dc.col[if (isSet(MODE_REVERSE)) config.defaultfg else config.defaultbg], x1, y1, x2 - x1, y2 - y1);
}

pub fn xclearborders() void {
    xclear(0, 0, win.w, config.borderpx);
    xclear(0, config.borderpx + win.th, win.w, win.h);
}

pub fn xclearwin() void {
    xclear(0, 0, win.w, win.h);
}

fn xhints() void {
    var class = c.XClassHint{
        .res_name = @constCast(be.opt_name orelse "flint"),
        .res_class = @constCast(be.opt_class orelse "Flint"),
    };
    var wm = c.XWMHints{ .flags = c.InputHint, .input = 1 };

    const sizeh = c.XAllocSizeHints();
    if (sizeh == null) return;

    sizeh.*.flags = c.PSize | c.PResizeInc | c.PBaseSize | c.PMinSize;
    sizeh.*.height = win.h;
    sizeh.*.width = win.w;
    sizeh.*.height_inc = 1;
    sizeh.*.width_inc = 1;
    sizeh.*.base_height = 2 * config.borderpx;
    sizeh.*.base_width = 2 * config.borderpx;
    sizeh.*.min_height = win.ch + 2 * config.borderpx;
    sizeh.*.min_width = win.cw + 2 * config.borderpx;
    if (xw.isfixed) {
        sizeh.*.flags |= c.PMaxSize;
        sizeh.*.min_width = win.w;
        sizeh.*.max_width = win.w;
        sizeh.*.min_height = win.h;
        sizeh.*.max_height = win.h;
    }
    if ((xw.gm & (c.XValue | c.YValue)) != 0) {
        sizeh.*.flags |= c.USPosition | c.PWinGravity;
        sizeh.*.x = xw.l;
        sizeh.*.y = xw.t;
        sizeh.*.win_gravity = xgeommasktogravity(xw.gm);
    }

    c.XSetWMProperties(xw.dpy, xw.win, null, null, null, 0, sizeh, &wm, &class);
    _ = c.XFree(sizeh);
}

fn xgeommasktogravity(mask: c_int) c_int {
    return switch (mask & (c.XNegative | c.YNegative)) {
        0 => c.NorthWestGravity,
        c.XNegative => c.NorthEastGravity,
        c.YNegative => c.SouthWestGravity,
        else => c.SouthEastGravity,
    };
}

fn xloadfont(f: *Font, pattern: ?*c.FcPattern, measure_ascii: bool) bool {
    const configured = c.FcPatternDuplicate(pattern) orelse return true;

    _ = c.FcConfigSubstitute(null, configured, c.FcMatchPattern);
    c.XftDefaultSubstitute(xw.dpy, xw.scr, configured);

    var result: c.FcResult = undefined;
    const fmatch = c.FcFontMatch(null, configured, &result) orelse {
        c.FcPatternDestroy(configured);
        return true;
    };

    f.match = c.XftFontOpenPattern(xw.dpy, fmatch);
    if (f.match == null) {
        c.FcPatternDestroy(configured);
        c.FcPatternDestroy(fmatch);
        return true;
    }

    var wantattr: c_int = 0;
    var haveattr: c_int = 0;
    if (c.FcPatternGetInteger(pattern, "slant", 0, &wantattr) == c.FcResultMatch) {
        if (c.FcPatternGetInteger(f.match.*.pattern, "slant", 0, &haveattr) != c.FcResultMatch or haveattr < wantattr) {
            f.badslant = true;
            std.debug.print("font slant does not match\n", .{});
        }
    }

    if (c.FcPatternGetInteger(pattern, "weight", 0, &wantattr) == c.FcResultMatch) {
        if (c.FcPatternGetInteger(f.match.*.pattern, "weight", 0, &haveattr) != c.FcResultMatch or haveattr != wantattr) {
            f.badweight = true;
            std.debug.print("font weight does not match\n", .{});
        }
    }

    f.set = null;
    f.cset = null;
    f.pattern = configured;
    f.ascii_init = false;

    f.ascent = f.match.*.ascent;
    f.descent = f.match.*.descent;
    f.lbearing = 0;
    f.rbearing = @intCast(f.match.*.max_advance_width);

    f.height = f.ascent + f.descent;
    if (measure_ascii) {
        var extents: c.XGlyphInfo = undefined;
        c.XftTextExtentsUtf8(xw.dpy, f.match, config.ascii_printable.ptr, config.ascii_printable.len, &extents);
        f.width = flint.divceil(extents.xOff, @intCast(config.ascii_printable.len));
    } else {
        f.width = dc.font.width;
    }

    return false;
}

fn parsefontpattern(fontstr: [*:0]const u8) ?*c.FcPattern {
    if (fontstr[0] == '-')
        return c.XftXlfdParse(fontstr, c.False, c.False);
    return c.FcNameParse(fontstr);
}

fn xloadfonts(fontstr: [*:0]const u8, fontsize: f64) void {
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

    if (xloadfont(&dc.font, pattern, true))
        die("can't open font {s}\n", .{std.mem.span(fontstr)});

    if (usedfontsize < 0) {
        _ = c.FcPatternGetDouble(dc.font.match.*.pattern, c.FC_PIXEL_SIZE, 0, &fontval);
        usedfontsize = fontval;
        if (fontsize == 0) defaultfontsize = fontval;
    }

    const fw: f32 = @floatFromInt(dc.font.width);
    const fh: f32 = @floatFromInt(dc.font.height);
    win.cw = @intFromFloat(@ceil(fw * config.cwscale));
    win.ch = @intFromFloat(@ceil(fh * config.chscale));
    win.cyo = @intFromFloat(@ceil(fh * (config.chscale - 1) / 2));

    // Defer italic/bold/bold-italic font loading until first use
    if (base_font_pattern) |bp| c.FcPatternDestroy(bp);
    base_font_pattern = pattern;
    dc.ifont = .{};
    dc.bfont = .{};
    dc.ibfont = .{};
    spare_loaded = false;
    gcacheClear();
}

fn ensureStyleFont(style: i32) *Font {
    const f: *Font = switch (style) {
        FRC_ITALIC => &dc.ifont,
        FRC_BOLD => &dc.bfont,
        FRC_ITALICBOLD => &dc.ibfont,
        else => return &dc.font,
    };
    if (f.match != null) return f;
    const bp = base_font_pattern orelse return &dc.font;
    const pat = c.FcPatternDuplicate(bp) orelse return &dc.font;
    defer c.FcPatternDestroy(pat);
    if (style == FRC_ITALIC or style == FRC_ITALICBOLD) {
        _ = c.FcPatternDel(pat, c.FC_SLANT);
        _ = c.FcPatternAddInteger(pat, c.FC_SLANT, c.FC_SLANT_ITALIC);
    } else {
        _ = c.FcPatternDel(pat, c.FC_SLANT);
        _ = c.FcPatternAddInteger(pat, c.FC_SLANT, c.FC_SLANT_ROMAN);
    }
    if (style == FRC_BOLD or style == FRC_ITALICBOLD) {
        _ = c.FcPatternDel(pat, c.FC_WEIGHT);
        _ = c.FcPatternAddInteger(pat, c.FC_WEIGHT, c.FC_WEIGHT_BOLD);
    }
    if (xloadfont(f, pat, false)) return &dc.font;
    return f;
}

fn xloadsparefont(pattern: ?*c.FcPattern, flags: i32) bool {
    var result: c.FcResult = undefined;
    const fmatch = c.FcFontMatch(null, pattern, &result) orelse return true;

    const cache = frc.?;
    cache[frclen].font = c.XftFontOpenPattern(xw.dpy, fmatch);
    if (cache[frclen].font == null) {
        c.FcPatternDestroy(fmatch);
        return true;
    }

    cache[frclen].flags = flags;
    cache[frclen].unicodep = 0;
    frclen += 1;

    return false;
}

fn xloadsparefonts() void {
    if (spare_loaded) return;
    spare_loaded = true;
    var fontval: f64 = 0;

    const fc = config.font2.len;
    if (fc == 0) return;

    if (frccap < frclen + 4 * fc) {
        frccap = frclen + 4 * fc;
        frc = flint.xrealloc(Fontcache, frc, frccap);
    }

    for (config.font2) |fp| {
        if (fp[0] == 0 or std.mem.orderZ(u8, fp, usedfont) == .eq) continue;
        const pattern = parsefontpattern(fp) orelse continue;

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
        c.XftDefaultSubstitute(xw.dpy, xw.scr, pattern);

        if (xloadsparefont(pattern, FRC_NORMAL))
            die("can't open spare font {s}\n", .{std.mem.span(fp)});

        _ = c.FcPatternDel(pattern, c.FC_SLANT);
        _ = c.FcPatternAddInteger(pattern, c.FC_SLANT, c.FC_SLANT_ITALIC);
        if (xloadsparefont(pattern, FRC_ITALIC))
            die("can't open spare font {s}\n", .{std.mem.span(fp)});

        _ = c.FcPatternDel(pattern, c.FC_WEIGHT);
        _ = c.FcPatternAddInteger(pattern, c.FC_WEIGHT, c.FC_WEIGHT_BOLD);
        if (xloadsparefont(pattern, FRC_ITALICBOLD))
            die("can't open spare font {s}\n", .{std.mem.span(fp)});

        _ = c.FcPatternDel(pattern, c.FC_SLANT);
        _ = c.FcPatternAddInteger(pattern, c.FC_SLANT, c.FC_SLANT_ROMAN);
        if (xloadsparefont(pattern, FRC_BOLD))
            die("can't open spare font {s}\n", .{std.mem.span(fp)});

        c.FcPatternDestroy(pattern);
    }
}

fn xunloadfont(f: *Font) void {
    if (f.match != null) c.XftFontClose(xw.dpy, f.match);
    if (f.pattern != null) c.FcPatternDestroy(f.pattern);
    if (f.set != null) c.FcFontSetDestroy(f.set);
    if (f.cset != null) c.FcFontSetDestroy(f.cset);
    f.* = .{};
}

fn xunloadfonts() void {
    hb.unload();
    gcacheClear();
    spare_loaded = false;
    if (base_font_pattern) |bp| {
        c.FcPatternDestroy(bp);
        base_font_pattern = null;
    }

    while (frclen > 0) {
        frclen -= 1;
        c.XftFontClose(xw.dpy, frc.?[frclen].font);
    }

    xunloadfont(&dc.font);
    xunloadfont(&dc.bfont);
    xunloadfont(&dc.ifont);
    xunloadfont(&dc.ibfont);
}

const vnull: ?*anyopaque = null;

fn xstr(s: [*:0]const u8) [*c]const u8 {
    return s;
}

fn ximopen(_: ?*c.Display) void {
    var destroy = c.XIMCallback{ .client_data = null, .callback = &ximdestroy };

    xw.xim = c.XOpenIM(xw.dpy, null, null, null);
    if (xw.xim == null) {
        _ = c.XSetLocaleModifiers("@im=local");
        xw.xim = c.XOpenIM(xw.dpy, null, null, null);
        if (xw.xim == null) {
            _ = c.XSetLocaleModifiers("@im=");
            xw.xim = c.XOpenIM(xw.dpy, null, null, null);
            if (xw.xim == null)
                die("XOpenIM failed. Could not open input device.\n", .{});
        }
    }
    if (c.XSetIMValues(xw.xim, xstr(c.XNDestroyCallback), &destroy, vnull) != null)
        die("XSetIMValues failed. Could not set input method value.\n", .{});
    xw.xic = c.XCreateIC(
        xw.xim,
        xstr(c.XNInputStyle),
        @as(c_long, c.XIMPreeditNothing | c.XIMStatusNothing),
        xstr(c.XNClientWindow),
        xw.win,
        xstr(c.XNFocusWindow),
        xw.win,
        vnull,
    );
    if (xw.xic == null)
        die("XCreateIC failed. Could not obtain input method.\n", .{});
}

fn ximinstantiate(dpy: ?*c.Display, _: c.XPointer, _: c.XPointer) callconv(.c) void {
    ximopen(dpy);
    _ = c.XUnregisterIMInstantiateCallback(xw.dpy, null, null, null, &ximinstantiate, null);
}

fn ximdestroy(_: c.XIM, _: c.XPointer, _: c.XPointer) callconv(.c) void {
    xw.xim = null;
    _ = c.XRegisterIMInstantiateCallback(xw.dpy, null, null, null, &ximinstantiate, null);
}

fn setIcon() void {
    var path_buf: [4096]u8 = undefined;
    const path = flint.fmtZ(&path_buf, "{s}", .{build_options.icon});
    const file = c.fopen(path.ptr, "r") orelse return;
    const icon_rgba = c.gdImageCreateFromPng(file);
    _ = c.fclose(file);
    if (icon_rgba == null) return;
    defer c.gdImageDestroy(icon_rgba);

    const im = icon_rgba.*;
    const width: usize = @intCast(im.sx);
    const height: usize = @intCast(im.sy);
    const icon_n = width * height + 2;
    const icon_argb: [*]c_ulong = @ptrCast(@alignCast(c.calloc(icon_n, @sizeOf(c_ulong)) orelse return));
    defer c.free(icon_argb);

    icon_argb[0] = width;
    icon_argb[1] = height;
    var i: usize = 2;
    for (0..height) |py| {
        for (0..width) |px| {
            const p = c.gdImageGetPixel(icon_rgba, @intCast(px), @intCast(py));
            var r: c_int = undefined;
            var g: c_int = undefined;
            var b: c_int = undefined;
            var a: c_int = undefined;
            if (im.trueColor != 0) {
                r = (p & 0xFF0000) >> 16;
                g = (p & 0x00FF00) >> 8;
                b = p & 0x0000FF;
                a = (p & 0x7F000000) >> 24;
            } else {
                r = im.red[idx(p)];
                g = im.green[idx(p)];
                b = im.blue[idx(p)];
                a = im.alpha[idx(p)];
            }
            const alpha = 127 - a;
            const a8: c_ulong = if (alpha == 127) 255 else @intCast(alpha * 2);
            icon_argb[i] = a8 << 24 | @as(c_ulong, @intCast(r)) << 16 | @as(c_ulong, @intCast(g)) << 8 | @as(c_ulong, @intCast(b));
            i += 1;
        }
    }
    xw.netwmicon = internAtom("_NET_WM_ICON");
    _ = c.XChangeProperty(xw.dpy, xw.win, xw.netwmicon, c.XA_CARDINAL, 32, c.PropModeReplace, @ptrCast(icon_argb), @intCast(icon_n));
}

fn xinit(cols: c_uint, rows: c_uint) void {
    var gcvalues: c.XGCValues = std.mem.zeroes(c.XGCValues);
    var parent: c.Window = 0;
    var thispid: c_long = c.getpid();
    var attr: c.XWindowAttributes = undefined;
    var vis: c.XVisualInfo = undefined;

    xw.scr = c.XDefaultScreen(xw.dpy);

    if (be.opt_embed) |e| parent = @bitCast(c.strtol(e, null, 0));
    if (parent == 0) {
        parent = c.XRootWindow(xw.dpy, xw.scr);
        xw.depth = 32;
    } else {
        _ = c.XGetWindowAttributes(xw.dpy, parent, &attr);
        xw.depth = attr.depth;
    }

    _ = c.XMatchVisualInfo(xw.dpy, xw.scr, xw.depth, c.TrueColor, &vis);
    xw.vis = vis.visual;

    if (c.FcInit() == 0) die("could not init fontconfig.\n", .{});

    usedfont = be.opt_font orelse config.font;
    xloadfonts(usedfont, 0);

    xw.cmap = c.XCreateColormap(xw.dpy, parent, xw.vis, c.None);
    xloadcols();

    win.w = 2 * win.hborderpx + @as(i32, @intCast(cols)) * win.cw;
    win.h = 2 * win.vborderpx + @as(i32, @intCast(rows)) * win.ch;
    if ((xw.gm & c.XNegative) != 0)
        xw.l += c.XDisplayWidth(xw.dpy, xw.scr) - win.w - 2;
    if ((xw.gm & c.YNegative) != 0)
        xw.t += c.XDisplayHeight(xw.dpy, xw.scr) - win.h - 2;

    xw.attrs.background_pixel = dc.col[config.defaultbg].pixel;
    xw.attrs.border_pixel = dc.col[config.defaultbg].pixel;
    xw.attrs.bit_gravity = c.NorthWestGravity;
    xw.attrs.event_mask = c.FocusChangeMask | c.KeyPressMask |
        c.ExposureMask | c.VisibilityChangeMask | c.StructureNotifyMask |
        c.ButtonMotionMask | c.ButtonPressMask | c.ButtonReleaseMask;
    xw.attrs.colormap = xw.cmap;

    xw.win = c.XCreateWindow(xw.dpy, parent, xw.l, xw.t, @intCast(win.w), @intCast(win.h), 0, xw.depth, c.InputOutput, xw.vis, c.CWBackPixel | c.CWBorderPixel | c.CWBitGravity | c.CWEventMask | c.CWColormap, &xw.attrs);

    gcvalues.graphics_exposures = c.False;
    xw.buf = c.XCreatePixmap(xw.dpy, xw.win, @intCast(win.w), @intCast(win.h), @intCast(xw.depth));
    xw.buf_w = win.w;
    xw.buf_h = win.h;
    dc.gc = c.XCreateGC(xw.dpy, xw.buf, c.GCGraphicsExposures, &gcvalues);
    _ = c.XSetForeground(xw.dpy, dc.gc, dc.col[config.defaultbg].pixel);
    _ = c.XFillRectangle(xw.dpy, xw.buf, dc.gc, 0, 0, @intCast(win.w), @intCast(win.h));
    damage.setfull();

    xw.specbuf = flint.xmalloc(c.XftGlyphFontSpec, cols);

    xw.draw = c.XftDrawCreate(xw.dpy, xw.buf, xw.vis, xw.cmap);

    cursor = c.XCreateFontCursor(xw.dpy, config.mouseshape);
    _ = c.XDefineCursor(xw.dpy, xw.win, cursor);

    if (config.mousefg < dc.collen) {
        xmousefg.red = dc.col[config.mousefg].color.red;
        xmousefg.green = dc.col[config.mousefg].color.green;
        xmousefg.blue = dc.col[config.mousefg].color.blue;
    } else {
        xmousefg.red = 0xffff;
        xmousefg.green = 0xffff;
        xmousefg.blue = 0xffff;
    }

    if (config.mousebg < dc.collen) {
        xmousebg.red = dc.col[config.mousebg].color.red;
        xmousebg.green = dc.col[config.mousebg].color.green;
        xmousebg.blue = dc.col[config.mousebg].color.blue;
    } else {
        xmousebg.red = 0x0000;
        xmousebg.green = 0x0000;
        xmousebg.blue = 0x0000;
    }

    _ = c.XRecolorCursor(xw.dpy, cursor, &xmousefg, &xmousebg);

    var atom_names = [_][*c]u8{
        @constCast("_XEMBED"),
        @constCast("WM_DELETE_WINDOW"),
        @constCast("_NET_WM_NAME"),
        @constCast("_NET_WM_ICON_NAME"),
        @constCast("_NET_WM_ICON"),
        @constCast("_NET_WM_PID"),
        @constCast("UTF8_STRING"),
        @constCast("CLIPBOARD"),
        @constCast("INCR"),
        @constCast("TARGETS"),
    };
    var atoms: [atom_names.len]c.Atom = @splat(c.None);
    _ = c.XInternAtoms(xw.dpy, &atom_names, @intCast(atom_names.len), c.False, &atoms);
    xw.xembed = atoms[0];
    xw.wmdeletewin = atoms[1];
    xw.netwmname = atoms[2];
    xw.netwmiconname = atoms[3];
    xw.netwmicon = atoms[4];
    xw.netwmpid = atoms[5];
    xsel.xtarget = if (atoms[6] != c.None) atoms[6] else c.XA_STRING;
    xw.clipboard = atoms[7];
    xw.incr = atoms[8];
    xw.targets = atoms[9];
    _ = c.XSetWMProtocols(xw.dpy, xw.win, &xw.wmdeletewin, 1);

    _ = c.XChangeProperty(xw.dpy, xw.win, xw.netwmpid, c.XA_CARDINAL, 32, c.PropModeReplace, @ptrCast(&thispid), 1);

    win.mode = MODE_NUMLOCK;
    flint.resettitle();
    _ = c.XMapWindow(xw.dpy, xw.win);
    xhints();

    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &xsel.tclick1);
    xsel.tclick2 = xsel.tclick1;
    xsel.primary = null;
    xsel.clipboard = null;
}

// Whether Xft can actually draw glyph gi of f. Fonts whose glyphs are SVG
// documents (like EmojiOne Color) report the character but draw nothing.
fn drawable(f: [*c]c.XftFont, gi: c.FT_UInt) bool {
    var ext: c.XGlyphInfo = undefined;
    var g = gi;
    c.XftGlyphExtents(xw.dpy, f, &g, 1, &ext);
    return ext.width > 0 and ext.height > 0;
}

fn addfrc(f: [*c]c.XftFont, flags: i32, rune: Rune) usize {
    if (frclen >= frccap) {
        frccap += 16;
        frc = flint.xrealloc(Fontcache, frc, frccap);
    }
    frc.?[frclen] = .{ .font = f, .flags = flags, .unicodep = rune };
    frclen += 1;
    return frclen - 1;
}

// Finds a font for rune that none of the cached ones has, adds it to the
// cache and returns its index there.
fn xfallback(font: *Font, flags: i32, color: bool, rune: Rune, fcres: *c.FcResult) ?usize {
    const fcpattern = c.FcPatternDuplicate(font.pattern);
    defer c.FcPatternDestroy(fcpattern);
    const fccharset = c.FcCharSetCreate();
    defer c.FcCharSetDestroy(fccharset);

    _ = c.FcCharSetAddChar(fccharset, rune);
    _ = c.FcPatternAddCharSet(fcpattern, c.FC_CHARSET, fccharset);
    _ = c.FcPatternAddBool(fcpattern, c.FC_SCALABLE, 1);
    if (color) _ = c.FcPatternAddBool(fcpattern, c.FC_COLOR, 1);
    _ = c.FcConfigSubstitute(null, fcpattern, c.FcMatchPattern);
    c.FcDefaultSubstitute(fcpattern);

    const set_slot = if (color) &font.cset else &font.set;
    if (set_slot.* == null) {
        const sortpat = c.FcPatternDuplicate(font.pattern);
        defer c.FcPatternDestroy(sortpat);
        if (color) _ = c.FcPatternAddBool(sortpat, c.FC_COLOR, 1);
        _ = c.FcConfigSubstitute(null, sortpat, c.FcMatchPattern);
        c.FcDefaultSubstitute(sortpat);
        set_slot.* = c.FcFontSort(null, sortpat, 1, null, fcres);
    }

    var size: f64 = 0;
    _ = c.FcPatternGetDouble(font.match.*.pattern, c.FC_PIXEL_SIZE, 0, &size);
    if (set_slot.*) |set| {
        var tries: usize = 0;
        for (set.*.fonts[0..@intCast(set.*.nfont)]) |cand| {
            if (tries == 8) break;
            var cs: ?*c.FcCharSet = null;
            if (c.FcPatternGetCharSet(cand, c.FC_CHARSET, 0, &cs) != c.FcResultMatch or
                c.FcCharSetHasChar(cs, rune) == 0) continue;
            var colorfont: c.FcBool = 0;
            var outline: c.FcBool = 1;
            _ = c.FcPatternGetBool(cand, c.FC_COLOR, 0, &colorfont);
            _ = c.FcPatternGetBool(cand, c.FC_OUTLINE, 0, &outline);
            if (colorfont != 0 and outline != 0) continue;
            tries += 1;

            const fp = c.FcFontRenderPrepare(null, fcpattern, cand) orelse continue;
            if (size > 0) {
                _ = c.FcPatternDel(fp, c.FC_PIXEL_SIZE);
                _ = c.FcPatternAddDouble(fp, c.FC_PIXEL_SIZE, size);
            }
            const xf = c.XftFontOpenPattern(xw.dpy, fp);
            if (xf == null) {
                c.FcPatternDestroy(fp);
                continue;
            }
            const gi = c.XftCharIndex(xw.dpy, xf, rune);
            if (gi != 0 and drawable(xf, gi)) return addfrc(xf, flags, rune);
            c.XftFontClose(xw.dpy, xf);
        }
    }
    return null;
}

fn xmakeglyphfontspecs(specs: [*]c.XftGlyphFontSpec, glyphs: [*]Glyph, len: i32, x: i32, y: i32) i32 {
    extralen = 0;
    extraowner = @intFromPtr(specs);
    const winx: f32 = @floatFromInt(config.borderpx + x * win.cw);
    const winy: f32 = @floatFromInt(config.borderpx + y * win.ch + flint.scrolloffset());
    var prevmode: u16 = std.math.maxInt(u16);
    var font: *Font = &dc.font;
    var frcflags: i32 = FRC_NORMAL;
    var runewidth: f32 = @floatFromInt(win.cw);
    var fcres: c.FcResult = undefined;
    var numspecs: usize = 0;

    var xp = winx;
    var yp = winy + @as(f32, @floatFromInt(font.ascent + win.cyo));
    for (0..idx(len)) |i| {
        const rune = glyphs[i].u;
        const mode = glyphs[i].mode;

        if ((mode & flint.ATTR_WDUMMY) != 0) continue;

        if (prevmode != mode) {
            prevmode = mode;
            font = &dc.font;
            frcflags = FRC_NORMAL;
            runewidth = @as(f32, @floatFromInt(win.cw)) * (if ((mode & flint.ATTR_WIDE) != 0) @as(f32, 2.0) else 1.0);
            if ((mode & flint.ATTR_ITALIC) != 0 and (mode & flint.ATTR_BOLD) != 0) {
                font = ensureStyleFont(FRC_ITALICBOLD);
                frcflags = FRC_ITALICBOLD;
            } else if ((mode & flint.ATTR_ITALIC) != 0) {
                font = ensureStyleFont(FRC_ITALIC);
                frcflags = FRC_ITALIC;
            } else if ((mode & flint.ATTR_BOLD) != 0) {
                font = ensureStyleFont(FRC_BOLD);
                frcflags = FRC_BOLD;
            }
            yp = winy + @as(f32, @floatFromInt(font.ascent + win.cyo));
        }

        // Emoji need a colour font, which the text fonts are not asked for.
        const color = flint.wantscolor(glyphs[i]);
        const flags: i32 = frcflags | @as(i32, if (color) FRC_COLOR else 0);

        var glyphidx: c.FT_UInt = 0;
        if ((mode & flint.ATTR_BOXDRAW) != 0) {
            glyphidx = boxdraw.boxdrawindex(&glyphs[i]);
        } else if (!color) {
            if (rune < 128) {
                if (!font.ascii_init) {
                    for (0..128) |ch| font.ascii[ch] = c.XftCharIndex(xw.dpy, font.match, @intCast(ch));
                    font.ascii_init = true;
                }
                glyphidx = font.ascii[rune];
            } else {
                glyphidx = c.XftCharIndex(xw.dpy, font.match, rune);
            }
        }
        if (glyphidx != 0) {
            specs[numspecs] = .{ .font = font.match, .glyph = glyphidx, .x = @intFromFloat(xp), .y = @intFromFloat(yp) };
            xp += runewidth;
            numspecs += 1;
            continue;
        }

        const slot = gcacheSlot(rune, flags);
        const ge = &gcache[slot];
        if (ge.rune == rune and ge.flags == flags) {
            specs[numspecs] = .{ .font = ge.font orelse font.match, .glyph = ge.glyph, .x = @intFromFloat(xp), .y = @intFromFloat(yp) };
            xp += runewidth;
            numspecs += 1;
            continue;
        }

        if (!spare_loaded) xloadsparefonts();

        var found_font: [*c]c.XftFont = null;
        var f: usize = 0;
        while (f < frclen) : (f += 1) {
            const fe = &frc.?[f];
            if (fe.flags != flags) continue;
            glyphidx = c.XftCharIndex(xw.dpy, fe.font, rune);
            if (glyphidx != 0) {
                found_font = fe.font;
                break;
            }
        }

        if (found_font == null) {
            if (xfallback(font, flags, color, rune, &fcres)) |fi| {
                found_font = frc.?[fi].font;
                glyphidx = c.XftCharIndex(xw.dpy, found_font, rune);
            } else {
                glyphidx = 0;
            }
        }

        ge.* = .{ .rune = rune, .flags = flags, .font = found_font, .glyph = glyphidx };
        specs[numspecs] = .{ .font = found_font orelse font.match, .glyph = glyphidx, .x = @intFromFloat(xp), .y = @intFromFloat(yp) };
        xp += runewidth;
        numspecs += 1;
    }

    hb.transform(specs, glyphs, idx(len), x, y);

    return @intCast(numspecs);
}

fn xdrawglyphfontspecs(specs: [*]const c.XftGlyphFontSpec, base_in: Glyph, len: i32, x: i32, y: i32, dmode: i32) void {
    var base = base_in;
    const charlen = len * (if ((base.mode & flint.ATTR_WIDE) != 0) @as(i32, 2) else 1);
    const winx = config.borderpx + x * win.cw;
    const winy = config.borderpx + y * win.ch + flint.scrolloffset();
    const width = charlen * win.cw;
    var revfg: c.XftColor = undefined;
    var revbg: c.XftColor = undefined;
    var truefg: c.XftColor = undefined;
    var truebg: c.XftColor = undefined;
    var colfg: c.XRenderColor = undefined;
    var colbg: c.XRenderColor = undefined;
    var fg: *c.XftColor = undefined;
    var bg: *c.XftColor = undefined;

    if ((base.mode & flint.ATTR_ITALIC) != 0 and (base.mode & flint.ATTR_BOLD) != 0) {
        if (dc.ibfont.badslant or dc.ibfont.badweight)
            base.fg = config.defaultattr;
    } else if (((base.mode & flint.ATTR_ITALIC) != 0 and dc.ifont.badslant) or
        ((base.mode & flint.ATTR_BOLD) != 0 and dc.bfont.badweight))
    {
        base.fg = config.defaultattr;
    }

    _ = &colfg;
    _ = &colbg;
    if (flint.isTruecol(base.fg)) {
        truefg = makeColor(truered(base.fg), truegreen(base.fg), trueblue(base.fg), 0xffff);
        fg = &truefg;
    } else {
        fg = &dc.col[base.fg];
    }

    if (flint.isTruecol(base.bg)) {
        truebg = makeColor(truered(base.bg), truegreen(base.bg), trueblue(base.bg), 0xffff);
        bg = &truebg;
    } else {
        bg = &dc.col[base.bg];
    }

    if (isSet(MODE_REVERSE)) {
        if (fg == &dc.col[config.defaultfg]) {
            fg = &dc.col[config.defaultbg];
        } else {
            revfg = makeColor(~fg.color.red, ~fg.color.green, ~fg.color.blue, fg.color.alpha);
            fg = &revfg;
        }

        if (bg == &dc.col[config.defaultbg]) {
            bg = &dc.col[config.defaultfg];
        } else {
            revbg = makeColor(~bg.color.red, ~bg.color.green, ~bg.color.blue, bg.color.alpha);
            bg = &revbg;
        }
    }

    if ((base.mode & flint.ATTR_BOLD_FAINT) == flint.ATTR_FAINT) {
        revfg = makeColor(fg.color.red / 2, fg.color.green / 2, fg.color.blue / 2, fg.color.alpha);
        fg = &revfg;
    }

    if ((base.mode & flint.ATTR_REVERSE) != 0) {
        const temp = fg;
        fg = bg;
        bg = temp;
    }

    if ((base.mode & flint.ATTR_BLINK) != 0 and (win.mode & MODE_BLINK) != 0)
        fg = bg;

    if ((base.mode & flint.ATTR_INVISIBLE) != 0)
        fg = bg;

    const bpx = config.borderpx;
    if ((dmode & flint.DRAW_BG) != 0) {
        if (bpx > 0 and x == 0) {
            xclear(0, if (y == 0) 0 else winy, bpx, if (winy + win.ch >= bpx + win.th) win.h else (winy + win.ch));
        }
        if (winx + width >= bpx + win.tw) {
            xclear(winx + width, if (y == 0) 0 else winy, win.w, if (winy + win.ch >= bpx + win.th) win.h else (winy + win.ch));
        }
        if (bpx > 0 and y == 0)
            xclear(winx, 0, winx + width, bpx);
        if (winy + win.ch >= bpx + win.th)
            xclear(winx, winy + win.ch, winx + width, win.h);

        drawrect(bg, winx, winy, width, win.ch);
    }

    if ((dmode & flint.DRAW_FG) != 0) {
        if ((base.mode & flint.ATTR_BOXDRAW) != 0) {
            damage.add(winy, winy + win.ch);
            var bp = BoxPainter{ .fg = fg, .bg = bg };
            boxdraw.drawboxes(&bp, winx, winy, @divTrunc(width, len), win.ch, specs, len);
            bp.flush();
        } else {
            damage.add(winy, winy + win.ch);
            c.XftDrawGlyphFontSpec(xw.draw, fg, specs, len);
            drawextras(specs, len, fg);
        }

        if ((base.mode & flint.ATTR_UNDERLINE) != 0)
            drawrect(fg, winx, winy + win.cyo + dc.font.ascent + 1, width, 1);

        if ((base.mode & flint.ATTR_STRUCK) != 0)
            drawrect(fg, winx, winy + win.cyo + @divTrunc(2 * dc.font.ascent, 3), width, 1);
    }
}

const BoxPainter = struct {
    fg: *c.XftColor,
    bg: *c.XftColor,
    rects: [256]c.XRectangle = undefined,
    nrects: usize = 0,

    pub fn flush(p: *BoxPainter) void {
        if (p.nrects == 0) return;
        c.XRenderFillRectangles(xw.dpy, c.PictOpSrc, c.XftDrawPicture(xw.draw), &p.fg.color, &p.rects, @intCast(p.nrects));
        p.nrects = 0;
    }

    pub fn rect(p: *BoxPainter, x: i32, y: i32, w: i32, h: i32) void {
        if (w <= 0 or h <= 0) return;
        if (p.nrects == p.rects.len) p.flush();
        p.rects[p.nrects] = .{
            .x = @intCast(x),
            .y = @intCast(y),
            .width = @intCast(w),
            .height = @intCast(h),
        };
        p.nrects += 1;
    }

    pub fn shade(p: *BoxPainter, x: i32, y: i32, w: i32, h: i32, d: i32) void {
        if (w <= 0 or h <= 0) return;
        p.flush();
        const r: u16 = @intCast(@divTrunc(@as(i32, p.fg.color.red) * d + @as(i32, p.bg.color.red) * (4 - d) + 2, 4));
        const g: u16 = @intCast(@divTrunc(@as(i32, p.fg.color.green) * d + @as(i32, p.bg.color.green) * (4 - d) + 2, 4));
        const b: u16 = @intCast(@divTrunc(@as(i32, p.fg.color.blue) * d + @as(i32, p.bg.color.blue) * (4 - d) + 2, 4));
        const xfc = makeColor(r, g, b, 0xffff);
        c.XftDrawRect(xw.draw, &xfc, x, y, @bitCast(w), @bitCast(h));
    }
};

fn xdrawglyph(g_in: Glyph, x: i32, y: i32) void {
    var g = g_in;
    var spec: c.XftGlyphFontSpec = undefined;
    const numspecs = xmakeglyphfontspecs(@ptrCast(&spec), @ptrCast(&g), 1, x, y);
    xdrawglyphfontspecs(@ptrCast(&spec), g, numspecs, x, y, flint.DRAW_BG | flint.DRAW_FG);
}

pub fn xdrawcursor(cx: i32, cy: i32, g_in: Glyph, ox: i32, oy: i32, og_in: Glyph, line: Line, len: i32) void {
    var g = g_in;
    var og = og_in;
    var drawcol: c.XftColor = undefined;

    if (flint.selected(ox, oy)) og.mode ^= flint.ATTR_REVERSE;

    if ((og.mode & (flint.ATTR_LIGA | flint.ATTR_WIDE | flint.ATTR_WDUMMY)) != 0) {
        xdrawline(line, 0, oy, len);
    } else {
        xdrawglyph(og, ox, oy);
    }

    if (isSet(MODE_HIDE) or !isSet(MODE_FOCUSED)) return;

    g.mode &= flint.ATTR_BOLD | flint.ATTR_ITALIC | flint.ATTR_UNDERLINE | flint.ATTR_STRUCK | flint.ATTR_WIDE | flint.ATTR_BOXDRAW;

    if (isSet(MODE_REVERSE)) {
        g.mode |= flint.ATTR_REVERSE;
        g.bg = config.defaultfg;
        if (flint.selected(cx, cy)) {
            drawcol = dc.col[config.defaultcs];
            g.fg = config.defaultrcs;
        } else {
            drawcol = dc.col[config.defaultrcs];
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
        drawcol = dc.col[g.bg];
    }

    const bpx = config.borderpx;
    if (isSet(MODE_FOCUSED)) {
        const blink = isSet(MODE_BLINK);
        switch (win.cursor) {
            0, 1, 2 => {
                if (win.cursor == 2 or !blink) xdrawglyph(g, cx, cy);
            },
            3, 4 => {
                if (win.cursor == 4 or !blink)
                    drawrect(&drawcol, bpx + cx * win.cw, bpx + (cy + 1) * win.ch - @as(i32, @intCast(config.cursorthickness)), win.cw, @intCast(config.cursorthickness));
            },
            5, 6 => {
                if (win.cursor == 6 or !blink)
                    drawrect(&drawcol, bpx + cx * win.cw, bpx + cy * win.ch, @intCast(config.cursorthickness), win.ch);
            },
            else => {},
        }
    } else {
        drawrect(&drawcol, bpx + cx * win.cw, bpx + cy * win.ch, win.cw - 1, 1);
        drawrect(&drawcol, bpx + cx * win.cw, bpx + cy * win.ch, 1, win.ch - 1);
        drawrect(&drawcol, bpx + (cx + 1) * win.cw - 1, bpx + cy * win.ch, 1, win.ch - 1);
        drawrect(&drawcol, bpx + cx * win.cw, bpx + (cy + 1) * win.ch - 1, win.cw, 1);
    }
}

fn xsetenv() void {
    var buf: [@sizeOf(c_long) * 8 + 1]u8 = undefined;
    const s = flint.fmtZ(&buf, "{d}", .{xw.win});
    _ = c.setenv("WINDOWID", s.ptr, 1);
}

pub fn xseticontitle(p: ?[*:0]const u8) void {
    var prop: c.XTextProperty = undefined;
    var list: [*c]u8 = @constCast(p orelse be.opt_title.?);

    if (c.Xutf8TextListToTextProperty(xw.dpy, &list, 1, c.XUTF8StringStyle, &prop) != c.Success)
        return;
    c.XSetWMIconName(xw.dpy, xw.win, &prop);
    c.XSetTextProperty(xw.dpy, xw.win, &prop, xw.netwmiconname);
    _ = c.XFree(prop.value);
}

pub fn xsettitle(p: ?[*:0]const u8) void {
    var prop: c.XTextProperty = undefined;
    var list: [*c]u8 = @constCast(p orelse be.opt_title.?);

    if (c.Xutf8TextListToTextProperty(xw.dpy, &list, 1, c.XUTF8StringStyle, &prop) != c.Success)
        return;
    c.XSetWMName(xw.dpy, xw.win, &prop);
    c.XSetTextProperty(xw.dpy, xw.win, &prop, xw.netwmname);
    _ = c.XFree(prop.value);
}

pub fn xstartdraw() bool {
    return isSet(MODE_VISIBLE);
}

pub fn xdrawline(line: Line, x1: i32, y1: i32, x2: i32) void {
    drawline(line, x1, y1, x2, flint.DRAW_BG);
}

pub fn xdrawlinefg(line: Line, x1: i32, y1: i32, x2: i32) void {
    drawline(line, x1, y1, x2, flint.DRAW_FG);
}

fn drawline(line: Line, x1: i32, y1: i32, x2: i32, firstmode: i32) void {
    const numspecs_cached = xmakeglyphfontspecs(xw.specbuf, line + idx(x1), x2 - x1, x1, y1);

    var dmode = firstmode;
    while (dmode <= flint.DRAW_FG) : (dmode <<= 1) {
        var specs = xw.specbuf;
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
                xdrawglyphfontspecs(specs, base, i, ox, y1, dmode);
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
        if (i > 0) xdrawglyphfontspecs(specs, base, i, ox, y1, dmode);
    }
}

const ImageHandle = be.ImageHandle;
const Size = be.Size;

pub fn xcellsize() Size {
    return .{ .w = win.cw, .h = win.ch };
}

pub fn xtextarea() Size {
    return .{ .w = win.tw, .h = win.th };
}

pub fn xcreateimage(pixels: [*]u32, w: u32, h: u32) ?ImageHandle {
    const fmt = xw.argb32_fmt orelse blk: {
        const f = c.XRenderFindStandardFormat(xw.dpy, c.PictStandardARGB32) orelse return null;
        xw.argb32_fmt = f;
        break :blk f;
    };

    const pixmap = c.XCreatePixmap(xw.dpy, xw.win, w, h, 32);
    const gc = xw.img_gc orelse blk: {
        const g = c.XCreateGC(xw.dpy, pixmap, 0, null);
        xw.img_gc = g;
        break :blk g;
    };

    const img = c.XCreateImage(xw.dpy, null, 32, c.ZPixmap, 0, @ptrCast(pixels), w, h, 32, @intCast(w * 4));
    if (img == null) {
        _ = c.XFreePixmap(xw.dpy, pixmap);
        return null;
    }
    img.*.byte_order = if (builtin.cpu.arch.endian() == .little) c.LSBFirst else c.MSBFirst;
    _ = c.XPutImage(xw.dpy, pixmap, gc, img, 0, 0, 0, 0, w, h);
    img.*.data = null;
    _ = c.XFree(img);

    const picture = c.XRenderCreatePicture(xw.dpy, pixmap, fmt, 0, null);
    return .{ .a = pixmap, .b = picture };
}

pub fn xfreeimage(h: ImageHandle) void {
    c.XRenderFreePicture(xw.dpy, h.b);
    _ = c.XFreePixmap(xw.dpy, h.a);
}

pub fn xdrawimage(h: ImageHandle, w: i32, hgt: i32, px: i32, py: i32) void {
    const bpx = config.borderpx;
    var dx = bpx + px;
    var dy = bpx + py;
    var sx: i32 = 0;
    var sy: i32 = 0;
    var ww = w;
    var hh = hgt;

    if (dx < bpx) {
        sx = bpx - dx;
        ww -= sx;
        dx = bpx;
    }
    if (dy < bpx) {
        sy = bpx - dy;
        hh -= sy;
        dy = bpx;
    }
    ww = @min(ww, bpx + win.tw - dx);
    hh = @min(hh, bpx + win.th - dy);
    if (ww <= 0 or hh <= 0) return;

    damage.add(dy, dy + hh);
    c.XRenderComposite(xw.dpy, c.PictOpOver, h.b, c.None, c.XftDrawPicture(xw.draw), sx, sy, 0, 0, dx, dy, @intCast(ww), @intCast(hh));
}

pub fn xfinishdraw() void {
    if (damage.isempty()) return;
    var bands: [be.Damage.MAX]be.Damage.Band = undefined;
    for (damage.list(win.h, &bands)) |bd| {
        _ = c.XCopyArea(xw.dpy, xw.buf, xw.win, dc.gc, 0, bd[0], @intCast(win.w), @intCast(bd[1] - bd[0]), 0, bd[0]);
    }
    damage.clear();
}

pub fn xximspot(x: i32, y: i32) void {
    if (xw.xic == null) return;
    var spot = c.XPoint{
        .x = @intCast(config.borderpx + x * win.cw),
        .y = @intCast(config.borderpx + (y + 1) * win.ch),
    };
    const attr = c.XVaCreateNestedList(0, xstr(c.XNSpotLocation), &spot, vnull);

    _ = c.XSetICValues(xw.xic, xstr(c.XNPreeditAttributes), attr, vnull);
    _ = c.XFree(attr);
}

fn expose(ev: *c.XEvent) void {
    if (ev.xexpose.count == 0) {
        expose_pending = true;
        xev_dirty = true;
    }
}

fn visibility(ev: *c.XEvent) void {
    const e = &ev.xvisibility;
    if (e.state != c.VisibilityFullyObscured) win.mode |= MODE_VISIBLE else win.mode &= ~MODE_VISIBLE;
}

fn unmap(_: *c.XEvent) void {
    win.mode &= ~MODE_VISIBLE;
}

pub fn xsetpointermotion(set: bool) void {
    if (set) xw.attrs.event_mask |= c.PointerMotionMask else xw.attrs.event_mask &= ~@as(c_long, c.PointerMotionMask);
    _ = c.XChangeWindowAttributes(xw.dpy, xw.win, c.CWEventMask, &xw.attrs);
}

pub fn xsetmode(set: bool, flags: u32) void {
    const mode = win.mode;
    if (set) win.mode |= flags else win.mode &= ~flags;
    if ((flags & MODE_MOUSE) != 0) {
        if ((win.mode & MODE_MOUSE) != 0) {
            _ = c.XUndefineCursor(xw.dpy, xw.win);
        } else {
            _ = c.XDefineCursor(xw.dpy, xw.win, cursor);
        }
    }
    if ((win.mode & MODE_REVERSE) != (mode & MODE_REVERSE))
        flint.redraw();
}

pub fn xsetcursor(cursor_in: i32) bool {
    const cur = if (cursor_in == 0) 1 else cursor_in;
    if (!between(cur, 0, 8))
        return true;
    win.cursor = cur;
    cursorblinks = win.cursor == 0 or win.cursor == 1 or
        win.cursor == 3 or win.cursor == 5 or
        win.cursor == 7;
    return false;
}

fn xseturgency(add: bool) void {
    const h = c.XGetWMHints(xw.dpy, xw.win);
    if (h == null) return;
    if (add) h.*.flags |= c.XUrgencyHint else h.*.flags &= ~@as(c_long, c.XUrgencyHint);
    _ = c.XSetWMHints(xw.dpy, xw.win, h);
    _ = c.XFree(h);
}

pub fn xbell() void {
    if (!isSet(MODE_FOCUSED)) xseturgency(true);
    if (config.bellvolume != 0)
        _ = c.XkbBell(xw.dpy, xw.win, config.bellvolume, 0);
}

fn focus(ev: *c.XEvent) void {
    const e = &ev.xfocus;

    if (e.mode == c.NotifyGrab) return;

    if (ev.type == c.FocusIn) {
        if (xw.xic != null) c.XSetICFocus(xw.xic);
        win.mode |= MODE_FOCUSED;
        xseturgency(false);
        if (isSet(MODE_FOCUS)) flint.ttywrite("\x1b[I", false);
    } else {
        if (xw.xic != null) c.XUnsetICFocus(xw.xic);
        win.mode &= ~MODE_FOCUSED;
        if (isSet(MODE_FOCUS)) flint.ttywrite("\x1b[O", false);
    }
}

const match = be.match;

fn kpress(ev: *c.XEvent) void {
    const e = &ev.xkey;
    var ksym: c.KeySym = c.NoSymbol;
    var buf: [32]u8 = undefined;
    var status: c.Status = 0;

    if (isSet(MODE_KBDLOCK)) return;

    const len: usize = if (xw.xic != null)
        @intCast(@max(0, c.XmbLookupString(xw.xic, e, &buf, buf.len, &ksym, &status)))
    else
        @intCast(@max(0, c.XLookupString(e, &buf, buf.len, &ksym, null)));

    // Text committed by an input method has keycode 0, which has no symbol.
    const base: c.KeySym = if (flint.kittykeyflags() != 0) blk: {
        const group: c_int = @intCast((e.state >> 13) & 3);
        break :blk c.XkbKeycodeToKeysym(xw.dpy, @intCast(e.keycode), group, 0);
    } else c.NoSymbol;
    be.handlekey(ksym, base, e.state, buf[0..len], win.mode);
}

pub fn xisfocused() bool {
    return isSet(MODE_FOCUSED);
}

fn cmessage(e: *c.XEvent) void {
    if (e.xclient.message_type == xw.xembed and e.xclient.format == 32) {
        if (e.xclient.data.l[1] == XEMBED_FOCUS_IN) {
            win.mode |= MODE_FOCUSED;
            xseturgency(false);
        } else if (e.xclient.data.l[1] == XEMBED_FOCUS_OUT) {
            win.mode &= ~MODE_FOCUSED;
        }
    } else if (@as(c.Atom, @bitCast(e.xclient.data.l[0])) == xw.wmdeletewin) {
        flint.ttyhangup();
        c.exit(0);
    }
}

fn resize(e: *c.XEvent) void {
    if (e.xconfigure.width == win.w and e.xconfigure.height == win.h and !resize_pending) return;
    pending_w = e.xconfigure.width;
    pending_h = e.xconfigure.height;
    resize_pending = true;
    xev_dirty = true;
}

fn run() void {
    var ev: c.XEvent = undefined;
    var w = win.w;
    var h = win.h;
    const xfd = c.XConnectionNumber(xw.dpy);
    var now: c.struct_timespec = undefined;
    var lastblink: c.struct_timespec = .{};
    var trigger: c.struct_timespec = .{};
    const blinktimeout: f64 = @floatFromInt(config.blinktimeout);

    // Spawn shell before waiting on MapNotify so shell init overlaps WM mapping
    const ttyfd = flint.ttynew(be.opt_line, config.shell, be.opt_io, be.opt_cmd);

    while (true) {
        _ = c.XNextEvent(xw.dpy, &ev);
        if (c.XFilterEvent(&ev, c.None) == 0 and ev.type == c.ConfigureNotify) {
            w = ev.xconfigure.width;
            h = ev.xconfigure.height;
        }
        if (ev.type == c.MapNotify) break;
    }

    cresize(w, h);
    ximopen(xw.dpy);
    setIcon();

    var pfds = [2]c.struct_pollfd{
        .{ .fd = ttyfd, .events = c.POLLIN, .revents = 0 },
        .{ .fd = xfd, .events = c.POLLIN, .revents = 0 },
    };

    var timeout: f64 = -1;
    var drawing = false;
    while (true) {
        if (be.takereload()) doreload();

        if (c.XPending(xw.dpy) != 0)
            timeout = 0;

        const poll_ms: c_int = if (timeout < 0) -1 else @intFromFloat(@ceil(timeout));
        if (c.poll(&pfds, 2, poll_ms) < 0) {
            if (flint.errno() == c.EINTR) continue;
            die("poll failed: {s}\n", .{flint.strerr()});
        }
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now);

        const ttyready = (pfds[0].revents & (c.POLLIN | c.POLLHUP)) != 0;
        if (ttyready) _ = flint.ttyread();

        xev_dirty = false;
        while (c.XPending(xw.dpy) != 0) {
            _ = c.XNextEvent(xw.dpy, &ev);
            if (c.XFilterEvent(&ev, c.None) != 0) continue;
            if (ev.type >= 0 and ev.type < c.LASTEvent) {
                if (handler[idx(ev.type)]) |hfn| {
                    if (ev.type != c.ConfigureNotify and ev.type != c.Expose) xev_dirty = true;
                    hfn(&ev);
                }
            }
        }
        if (resize_pending) {
            resize_pending = false;
            if (pending_w != win.w or pending_h != win.h) cresize(pending_w, pending_h);
        }
        if (expose_pending) {
            expose_pending = false;
            damage.setfull();
            flint.redraw();
        }
        const xev = xev_dirty;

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
                if (-timeout > blinktimeout)
                    win.mode |= MODE_BLINK;
                win.mode ^= MODE_BLINK;
                flint.tsetdirtattr(flint.ATTR_BLINK);
                lastblink = now;
                timeout = blinktimeout;
            }
        }

        if (flint.smoothactive()) timeout = if (timeout < 0) 8 else @min(timeout, 8);
        flint.draw();
        _ = c.XFlush(xw.dpy);
        drawing = false;
    }
}

fn doreload() void {
    conffile.load();

    xloadcols();
    xunloadfonts();
    usedfont = be.opt_font orelse config.font;
    xloadfonts(usedfont, 0);
    _ = xsetcursor(@intCast(config.cursorshape));

    cresize(win.w, win.h);
    xclearwin();
    flint.redraw();
    xhints();
}

pub fn start() void {
    xw.l = be.geom_x;
    xw.t = be.geom_y;
    xw.gm = be.geom_mask;
    xw.isfixed = be.opt_fixed;

    _ = c.XSetLocaleModifiers("");
    xw.dpy = c.XOpenDisplay(null) orelse die("Can't open display\n", .{});

    flint.tnew(@intCast(config.cols), @intCast(config.rows));
    xinit(config.cols, config.rows);
    xsetenv();
    flint.selinit();
    run();
}
