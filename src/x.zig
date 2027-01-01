//! The X11 backend. It draws to memory shared with the X server.

const std = @import("std");
const c = @import("c");
const build_options = @import("build_options");
const flint = @import("flint.zig");
const config = @import("config.zig");
const be = @import("backend.zig");
const render = @import("render.zig");
const kitty = @import("kitty.zig");
const dynlib = @import("dynlib.zig");

const Arg = flint.Arg;
const die = flint.die;
const win = &render.win;

inline fn idx(i: anytype) usize {
    return @intCast(i);
}

inline fn isSet(flag: u32) bool {
    return render.isSet(flag);
}

// Loaded at run time, so that Wayland sessions do without it.
const Xlib = struct {
    XAllocSizeHints: *const @TypeOf(c.XAllocSizeHints),
    XChangeProperty: *const @TypeOf(c.XChangeProperty),
    XChangeWindowAttributes: *const @TypeOf(c.XChangeWindowAttributes),
    XConnectionNumber: *const @TypeOf(c.XConnectionNumber),
    XConvertSelection: *const @TypeOf(c.XConvertSelection),
    XCreateColormap: *const @TypeOf(c.XCreateColormap),
    XCreateFontCursor: *const @TypeOf(c.XCreateFontCursor),
    XCreateGC: *const @TypeOf(c.XCreateGC),
    XCreateIC: *const @TypeOf(c.XCreateIC),
    XCreateImage: *const @TypeOf(c.XCreateImage),
    XCreateWindow: *const @TypeOf(c.XCreateWindow),
    XDefaultScreen: *const @TypeOf(c.XDefaultScreen),
    XDefineCursor: *const @TypeOf(c.XDefineCursor),
    XDeleteProperty: *const @TypeOf(c.XDeleteProperty),
    XDisplayHeight: *const @TypeOf(c.XDisplayHeight),
    XDisplayHeightMM: *const @TypeOf(c.XDisplayHeightMM),
    XDisplayWidth: *const @TypeOf(c.XDisplayWidth),
    XFilterEvent: *const @TypeOf(c.XFilterEvent),
    XFlush: *const @TypeOf(c.XFlush),
    XFree: *const @TypeOf(c.XFree),
    XGetDefault: *const @TypeOf(c.XGetDefault),
    XGetSelectionOwner: *const @TypeOf(c.XGetSelectionOwner),
    XGetWMHints: *const @TypeOf(c.XGetWMHints),
    XGetWindowProperty: *const @TypeOf(c.XGetWindowProperty),
    XInternAtoms: *const @TypeOf(c.XInternAtoms),
    XLookupString: *const @TypeOf(c.XLookupString),
    XMapWindow: *const @TypeOf(c.XMapWindow),
    XMatchVisualInfo: *const @TypeOf(c.XMatchVisualInfo),
    XNextEvent: *const @TypeOf(c.XNextEvent),
    XOpenDisplay: *const @TypeOf(c.XOpenDisplay),
    XOpenIM: *const @TypeOf(c.XOpenIM),
    XPending: *const @TypeOf(c.XPending),
    XPutImage: *const @TypeOf(c.XPutImage),
    XRecolorCursor: *const @TypeOf(c.XRecolorCursor),
    XRegisterIMInstantiateCallback: *const @TypeOf(c.XRegisterIMInstantiateCallback),
    XResizeWindow: *const @TypeOf(c.XResizeWindow),
    XMoveWindow: *const @TypeOf(c.XMoveWindow),
    XRootWindow: *const @TypeOf(c.XRootWindow),
    XSendEvent: *const @TypeOf(c.XSendEvent),
    XSetErrorHandler: *const @TypeOf(c.XSetErrorHandler),
    XSetICFocus: *const @TypeOf(c.XSetICFocus),
    XSetICValues: *const @TypeOf(c.XSetICValues),
    XSetIMValues: *const @TypeOf(c.XSetIMValues),
    XSetLocaleModifiers: *const @TypeOf(c.XSetLocaleModifiers),
    XSetSelectionOwner: *const @TypeOf(c.XSetSelectionOwner),
    XSetTextProperty: *const @TypeOf(c.XSetTextProperty),
    XSetWMHints: *const @TypeOf(c.XSetWMHints),
    XSetWMProperties: *const @TypeOf(c.XSetWMProperties),
    XSetWMProtocols: *const @TypeOf(c.XSetWMProtocols),
    XSync: *const @TypeOf(c.XSync),
    XUndefineCursor: *const @TypeOf(c.XUndefineCursor),
    XUnregisterIMInstantiateCallback: *const @TypeOf(c.XUnregisterIMInstantiateCallback),
    XUnsetICFocus: *const @TypeOf(c.XUnsetICFocus),
    XVaCreateNestedList: *const @TypeOf(c.XVaCreateNestedList),
    XkbBell: *const @TypeOf(c.XkbBell),
    XkbKeycodeToKeysym: *const @TypeOf(c.XkbKeycodeToKeysym),
    Xutf8LookupString: *const @TypeOf(c.Xutf8LookupString),
    Xutf8TextListToTextProperty: *const @TypeOf(c.Xutf8TextListToTextProperty),
};

const Shm = struct {
    XShmAttach: *const @TypeOf(c.XShmAttach),
    XShmCreateImage: *const @TypeOf(c.XShmCreateImage),
    XShmDetach: *const @TypeOf(c.XShmDetach),
    XShmGetEventBase: *const @TypeOf(c.XShmGetEventBase),
    XShmPutImage: *const @TypeOf(c.XShmPutImage),
    XShmQueryExtension: *const @TypeOf(c.XShmQueryExtension),
};

const Render = struct {
    XRenderQuerySubpixelOrder: *const @TypeOf(c.XRenderQuerySubpixelOrder),
};

var X: Xlib = undefined;
var xshm: ?Shm = null;

var dpy: ?*c.Display = null;
var scr: c_int = 0;
var window: c.Window = 0;
var gc: c.GC = null;
var vis: c.XVisualInfo = undefined;
var attrs: c.XSetWindowAttributes = .{};
var cursor: c.Cursor = 0;

var xembed: c.Atom = 0;
var wmdeletewin: c.Atom = 0;
var netwmname: c.Atom = 0;
var netwmiconname: c.Atom = 0;
var netwmicon: c.Atom = 0;
var netwmpid: c.Atom = 0;
var clipboard: c.Atom = 0;
var utf8string: c.Atom = 0;
var incr: c.Atom = 0;
var targets: c.Atom = 0;

const atoms = .{
    .{ &xembed, "_XEMBED" },
    .{ &wmdeletewin, "WM_DELETE_WINDOW" },
    .{ &netwmname, "_NET_WM_NAME" },
    .{ &netwmiconname, "_NET_WM_ICON_NAME" },
    .{ &netwmicon, "_NET_WM_ICON" },
    .{ &netwmpid, "_NET_WM_PID" },
    .{ &clipboard, "CLIPBOARD" },
    .{ &utf8string, "UTF8_STRING" },
    .{ &incr, "INCR" },
    .{ &targets, "TARGETS" },
};

const XEMBED_FOCUS_IN = 4;
const XEMBED_FOCUS_OUT = 5;

// Asks for all atoms at once, so that the server only has to answer once.
fn getatoms() void {
    var names: [atoms.len][*c]u8 = undefined;
    var values: [atoms.len]c.Atom = undefined;
    inline for (atoms, 0..) |a, i| names[i] = @constCast(a[1]);
    _ = X.XInternAtoms(dpy, &names, names.len, 0, &values);
    inline for (atoms, 0..) |a, i| a[0].* = values[i];
}

// Drawing.

var image: [*c]c.XImage = null;
// The memory of image, if the server can read from it directly.
var shminfo: c.XShmSegmentInfo = .{};
var isshared = false;
var shmevent: c_int = -1;
// The server still reads from it.
var busy = false;
var waiting = false;
var blank = true;
var shmfailed = false;

fn shmerror(_: ?*c.Display, _: [*c]c.XErrorEvent) callconv(.c) c_int {
    shmfailed = true;
    return 0;
}

fn freeimage() void {
    if (image == null) return;
    if (isshared) {
        _ = xshm.?.XShmDetach(dpy, &shminfo);
        _ = X.XSync(dpy, 0);
        _ = c.shmdt(shminfo.shmaddr);
    } else {
        c.free(image.*.data);
    }
    _ = X.XFree(image);
    image = null;
    isshared = false;
    busy = false;
}

fn shmimage(w: c_uint, h: c_uint) bool {
    const shm = xshm orelse return false;
    image = shm.XShmCreateImage(dpy, vis.visual, @intCast(vis.depth), c.ZPixmap, null, &shminfo, w, h);
    if (image == null) return false;
    const size = idx(image.*.bytes_per_line) * h + render.Surface.TAIL * 4;
    shminfo.shmid = c.shmget(c.IPC_PRIVATE, size, c.IPC_CREAT | 0o600);
    if (shminfo.shmid >= 0) {
        const addr = c.shmat(shminfo.shmid, null, 0);
        if (@intFromPtr(addr) != std.math.maxInt(usize)) {
            shminfo.shmaddr = @ptrCast(addr);
            shminfo.readOnly = 0;
            image.*.data = shminfo.shmaddr;
            // Fails if the server is on another machine, or in a container.
            shmfailed = false;
            const old = X.XSetErrorHandler(&shmerror);
            _ = shm.XShmAttach(dpy, &shminfo);
            _ = X.XSync(dpy, 0);
            _ = X.XSetErrorHandler(old);
            _ = c.shmctl(shminfo.shmid, c.IPC_RMID, null);
            if (!shmfailed) {
                isshared = true;
                return true;
            }
            _ = c.shmdt(addr);
        } else {
            _ = c.shmctl(shminfo.shmid, c.IPC_RMID, null);
        }
    }
    _ = X.XFree(image);
    image = null;
    xshm = null;
    return false;
}

fn makeimage() void {
    const w: c_uint = @intCast(win.w);
    const h: c_uint = @intCast(win.h);
    if (!shmimage(w, h)) {
        const data = flint.xmalloc(u32, @as(usize, w) * h + render.Surface.TAIL);
        image = X.XCreateImage(dpy, vis.visual, @intCast(vis.depth), c.ZPixmap, 0, @ptrCast(data), w, h, 32, @intCast(w * 4));
        if (image == null) die("could not create an image\n", .{});
    }
    if (image.*.bits_per_pixel != 32 or image.*.bytes_per_line != w * 4)
        die("unsupported display: flint needs 32 bits per pixel\n", .{});
    image.*.byte_order = if (@import("builtin").cpu.arch.endian() == .little) c.LSBFirst else c.MSBFirst;
    blank = true;
}

pub fn startdraw() bool {
    waiting = true;
    if (!isSet(be.MODE_VISIBLE) or busy) return false;
    waiting = false;
    if (image == null) makeimage();
    if (blank) flint.forgetdrawn();
    render.begin(.{ .px = @ptrCast(@alignCast(image.*.data)), .w = win.w, .h = win.h }, blank);
    blank = false;
    return true;
}

pub fn finishdraw() void {
    var buf: [be.Damage.MAX]be.Damage.Band = undefined;
    const bands = render.damage.list(win.h, &buf);
    for (bands, 1..) |b, i| {
        const w: c_uint = @intCast(win.w);
        const h: c_uint = @intCast(b[1] - b[0]);
        if (isshared) {
            busy = i == bands.len;
            _ = xshm.?.XShmPutImage(dpy, window, gc, image, 0, b[0], 0, b[0], w, h, @intFromBool(busy));
        } else {
            _ = X.XPutImage(dpy, window, gc, image, 0, b[0], 0, b[0], w, h);
        }
    }
    render.damage.clear();
    _ = X.XFlush(dpy);
}

/// The window has a new size.
pub fn resized() void {
    freeimage();
    render.damage.clear();
    blank = true;
    be.drawnow = true;
    hints();
}

pub fn idle() void {}

fn expose(e: *c.XEvent) void {
    render.damage.add(e.xexpose.y, e.xexpose.y + e.xexpose.height);
    be.drawnow = true;
}

fn visibility(e: *c.XEvent) void {
    if (e.xvisibility.state == c.VisibilityFullyObscured) {
        win.mode &= ~be.MODE_VISIBLE;
    } else {
        win.mode |= be.MODE_VISIBLE;
        if (waiting) be.drawnow = true;
    }
}

fn unmap(_: *c.XEvent) void {
    win.mode &= ~be.MODE_VISIBLE;
}

// The size of the window according to the events so far. Dragging an edge gives
// many sizes, and only the last one that has arrived matters.
var newsize: ?[2]i32 = null;

fn configure(e: *c.XEvent) void {
    newsize = .{ e.xconfigure.width, e.xconfigure.height };
}

fn followsize() void {
    const s = newsize orelse return;
    newsize = null;
    if (s[0] != win.w or s[1] != win.h) be.resize(s[0], s[1]);
}

// Fonts: what the X resources say about them, like Xft.

fn resource(name: [*:0]const u8) ?[:0]const u8 {
    const v = X.XGetDefault(dpy, "Xft", name);
    return if (v == null) null else std.mem.span(@as([*:0]const u8, @ptrCast(v)));
}

fn resourcebool(s: [:0]const u8) ?bool {
    var v: c_int = 0;
    if (c.FcNameConstant(s.ptr, &v) != 0) return v != 0;
    if (s.len == 0) return null;
    return switch (std.ascii.toLower(s[0])) {
        't', 'y', '1' => true,
        'f', 'n', '0' => false,
        'o' => s.len > 1 and std.ascii.toLower(s[1]) == 'n',
        else => null,
    };
}

fn resourceint(s: [:0]const u8) ?c_int {
    var v: c_int = 0;
    if (c.FcNameConstant(s.ptr, &v) != 0) return v;
    return std.fmt.parseInt(c_int, s, 10) catch null;
}

fn subpixelorder() c_int {
    const r = dynlib.load(Render, &.{ "libXrender.so.1", "libXrender.so" }) orelse return c.FC_RGBA_UNKNOWN;
    return switch (r.XRenderQuerySubpixelOrder(dpy, scr)) {
        c.SubPixelHorizontalRGB => c.FC_RGBA_RGB,
        c.SubPixelHorizontalBGR => c.FC_RGBA_BGR,
        c.SubPixelVerticalRGB => c.FC_RGBA_VRGB,
        c.SubPixelVerticalBGR => c.FC_RGBA_VBGR,
        c.SubPixelNone => c.FC_RGBA_NONE,
        else => c.FC_RGBA_UNKNOWN,
    };
}

pub fn fontdefaults(pat: ?*c.FcPattern) void {
    var v: c.FcValue = undefined;
    for ([_][*:0]const u8{ c.FC_ANTIALIAS, c.FC_EMBOLDEN, c.FC_HINTING, c.FC_AUTOHINT }) |name| {
        if (c.FcPatternGet(pat, name, 0, &v) != c.FcResultNoMatch) continue;
        const b = resourcebool(resource(name) orelse continue) orelse continue;
        _ = c.FcPatternAddBool(pat, name, @intFromBool(b));
    }
    for ([_][*:0]const u8{ c.FC_HINT_STYLE, c.FC_LCD_FILTER, c.FC_RGBA }) |name| {
        if (c.FcPatternGet(pat, name, 0, &v) != c.FcResultNoMatch) continue;
        const n = (if (resource(name)) |s| resourceint(s) else null) orelse
            (if (std.mem.eql(u8, std.mem.span(name), c.FC_RGBA)) subpixelorder() else continue);
        _ = c.FcPatternAddInteger(pat, name, n);
    }
    if (c.FcPatternGet(pat, c.FC_DPI, 0, &v) == c.FcResultNoMatch) {
        const mm = @max(X.XDisplayHeightMM(dpy, scr), 1);
        const screendpi = @as(f64, @floatFromInt(X.XDisplayHeight(dpy, scr))) * 25.4 / @as(f64, @floatFromInt(mm));
        const dpi = if (resource(c.FC_DPI)) |s| std.fmt.parseFloat(f64, s) catch screendpi else screendpi;
        _ = c.FcPatternAddDouble(pat, c.FC_DPI, dpi);
    }
}

// Selections.

var primary_text: ?[*:0]u8 = null;
var clipboard_text: ?[*:0]u8 = null;
// A selection is arriving in parts, each announced by an event.
var incoming = false;
var incomingfirst = false;

pub fn clipcopy(_: *const Arg) void {
    c.free(clipboard_text);
    clipboard_text = null;
    const p = primary_text orelse return;
    clipboard_text = flint.xstrdup(p);
    _ = X.XSetSelectionOwner(dpy, clipboard, window, c.CurrentTime);
}

pub fn clippaste(_: *const Arg) void {
    _ = X.XConvertSelection(dpy, clipboard, utf8string, clipboard, window, c.CurrentTime);
}

pub fn selpaste(_: *const Arg) void {
    _ = X.XConvertSelection(dpy, c.XA_PRIMARY, utf8string, c.XA_PRIMARY, window, c.CurrentTime);
}

var eventtime: c.Time = c.CurrentTime;

/// Takes over s.
pub fn setsel(s: [*:0]u8) void {
    c.free(primary_text);
    primary_text = s;
    _ = X.XSetSelectionOwner(dpy, c.XA_PRIMARY, window, eventtime);
    if (X.XGetSelectionOwner(dpy, c.XA_PRIMARY) != window) flint.selclear();
}

fn propnotify(e: *c.XEvent) void {
    const p = &e.xproperty;
    if (incoming and p.state == c.PropertyNewValue and (p.atom == c.XA_PRIMARY or p.atom == clipboard))
        readselection(p.atom);
}

fn selnotify(e: *c.XEvent) void {
    if (e.xselection.property == c.None) return;
    incoming = false;
    readselection(e.xselection.property);
}

fn watchproperties(on: bool) void {
    if (on) attrs.event_mask |= c.PropertyChangeMask else attrs.event_mask &= ~@as(c_long, c.PropertyChangeMask);
    _ = X.XChangeWindowAttributes(dpy, window, c.CWEventMask, &attrs);
}

fn readselection(property: c.Atom) void {
    var ofs: c_long = 0;
    while (true) {
        var nitems: c_ulong = 0;
        var rem: c_ulong = 0;
        var format: c_int = 0;
        var typ: c.Atom = 0;
        var data: [*c]u8 = null;
        if (X.XGetWindowProperty(dpy, window, property, ofs, 64 << 10, 0, c.AnyPropertyType, &typ, &format, &nitems, &rem, &data) != 0) {
            std.debug.print("could not read the selection\n", .{});
            return;
        }
        defer if (data != null) {
            _ = X.XFree(data);
        };

        if (typ == incr) {
            // Deleting it asks for the first part.
            incoming = true;
            incomingfirst = true;
            watchproperties(true);
            break;
        }
        const bytes: []u8 = if (data != null and format == 8) data[0..nitems] else &.{};
        if (!incoming) {
            be.paste(bytes, ofs == 0, rem == 0);
        } else if (bytes.len > 0) {
            be.paste(bytes, incomingfirst, false);
            incomingfirst = false;
        } else if (ofs == 0) {
            if (!incomingfirst) be.paste(&.{}, false, true);
            incoming = false;
            watchproperties(false);
        }
        ofs += @intCast(nitems / 4);
        if (rem == 0) break;
    }
    _ = X.XDeleteProperty(dpy, window, property);
}

fn selrequest(e: *c.XEvent) void {
    const req = &e.xselectionrequest;
    var ev: c.XEvent = std.mem.zeroes(c.XEvent);
    ev.xselection.type = c.SelectionNotify;
    ev.xselection.requestor = req.requestor;
    ev.xselection.selection = req.selection;
    ev.xselection.target = req.target;
    ev.xselection.time = req.time;
    ev.xselection.property = c.None;
    if (req.property == c.None) req.property = req.target;

    if (req.target == targets) {
        const list = [_]c.Atom{ targets, utf8string, c.XA_STRING };
        _ = X.XChangeProperty(dpy, req.requestor, req.property, c.XA_ATOM, 32, c.PropModeReplace, @ptrCast(&list), list.len);
        ev.xselection.property = req.property;
    } else if (req.target == utf8string or req.target == c.XA_STRING) {
        const text = if (req.selection == c.XA_PRIMARY) primary_text else if (req.selection == clipboard) clipboard_text else null;
        if (text) |t| {
            _ = X.XChangeProperty(dpy, req.requestor, req.property, req.target, 8, c.PropModeReplace, t, @intCast(c.strlen(t)));
            ev.xselection.property = req.property;
        }
    }
    if (X.XSendEvent(dpy, req.requestor, 1, 0, &ev) == 0)
        std.debug.print("Error sending SelectionNotify event\n", .{});
}

// The keyboard and the mouse.

var xim: c.XIM = null;
var xic: c.XIC = null;
var ximtried = false;

const vnull: ?*anyopaque = null;

fn str(s: [*:0]const u8) [*c]const u8 {
    return s;
}

// Input methods take a while to set up, so that waits for the first key.
fn openim() void {
    ximtried = true;
    if (xim != null) return;
    for ([_]?[*:0]const u8{ null, "@im=local", "@im=" }) |modifiers| {
        if (modifiers) |m| _ = X.XSetLocaleModifiers(m);
        xim = X.XOpenIM(dpy, null, null, null);
        if (xim != null) break;
    } else {
        std.debug.print("flint: could not open an input method\n", .{});
        return;
    }
    var destroy = c.XIMCallback{ .client_data = null, .callback = &imdestroyed };
    _ = X.XSetIMValues(xim, str(c.XNDestroyCallback), &destroy, vnull);
    xic = X.XCreateIC(
        xim,
        str(c.XNInputStyle),
        @as(c_long, c.XIMPreeditNothing | c.XIMStatusNothing),
        str(c.XNClientWindow),
        window,
        str(c.XNFocusWindow),
        window,
        vnull,
    );
    if (xic != null and isSet(be.MODE_FOCUSED)) X.XSetICFocus(xic);
}

fn iminstantiate(_: ?*c.Display, _: c.XPointer, _: c.XPointer) callconv(.c) void {
    openim();
    _ = X.XUnregisterIMInstantiateCallback(dpy, null, null, null, &iminstantiate, null);
}

fn imdestroyed(_: c.XIM, _: c.XPointer, _: c.XPointer) callconv(.c) void {
    xim = null;
    xic = null;
    _ = X.XRegisterIMInstantiateCallback(dpy, null, null, null, &iminstantiate, null);
}

pub fn ximspot(x: i32, y: i32) void {
    if (xic == null) return;
    var spot = c.XPoint{
        .x = @intCast(config.borderpx + x * win.cw),
        .y = @intCast(config.borderpx + (y + 1) * win.ch),
    };
    const attr = X.XVaCreateNestedList(0, str(c.XNSpotLocation), &spot, vnull);
    _ = X.XSetICValues(xic, str(c.XNPreeditAttributes), attr, vnull);
    _ = X.XFree(attr);
}

fn keypress(ev: *c.XEvent) void {
    const e = &ev.xkey;
    var ksym: c.KeySym = c.NoSymbol;
    var small: [64]u8 = undefined;
    var buf: []u8 = &small;
    defer if (buf.ptr != &small) c.free(buf.ptr);
    var len: c_int = 0;
    if (xic != null) {
        var status: c.Status = 0;
        len = X.Xutf8LookupString(xic, e, buf.ptr, @intCast(buf.len), &ksym, &status);
        if (status == c.XBufferOverflow) {
            buf = flint.xmalloc(u8, idx(len))[0..idx(len)];
            len = X.Xutf8LookupString(xic, e, buf.ptr, @intCast(buf.len), &ksym, &status);
        }
        if (status == c.XLookupNone) len = 0;
        if (status == c.XLookupChars or status == c.XLookupNone) ksym = c.NoSymbol;
    } else {
        len = X.XLookupString(e, buf.ptr, @intCast(buf.len), &ksym, null);
    }
    // Text committed by an input method has keycode 0, which has no symbol.
    const group: c_int = @intCast((e.state >> 13) & 3);
    const base = X.XkbKeycodeToKeysym(dpy, @intCast(e.keycode), group, 0);
    be.handlekey(ksym, base, e.state, buf[0..idx(@max(len, 0))], win.mode);
}

fn button(e: *c.XEvent) void {
    const b = &e.xbutton;
    const at = be.Point{ .x = b.x, .y = b.y };
    eventtime = b.time;
    if (e.type == c.ButtonPress) be.buttonpress(b.button, b.state, at) else be.buttonrelease(b.button, b.state, at);
    eventtime = c.CurrentTime;
}

fn motion(e: *c.XEvent) void {
    const m = &e.xmotion;
    be.mousemotion(m.state, .{ .x = m.x, .y = m.y }, (m.state & c.Button1Mask) != 0);
}

/// Without MODE_MOUSE the pointer shows that text can be selected.
pub fn setpointer(text: bool) void {
    if (window == 0) return;
    _ = if (text) X.XDefineCursor(dpy, window, cursor) else X.XUndefineCursor(dpy, window);
}

pub fn setpointermotion(set: bool) void {
    if (window == 0) return;
    if (set) attrs.event_mask |= c.PointerMotionMask else attrs.event_mask &= ~@as(c_long, c.PointerMotionMask);
    _ = X.XChangeWindowAttributes(dpy, window, c.CWEventMask, &attrs);
}

// The window.

fn hints() void {
    var class = c.XClassHint{
        .res_name = @constCast(be.opt_name orelse "flint"),
        .res_class = @constCast(be.opt_class orelse "Flint"),
    };
    var wm = c.XWMHints{ .flags = c.InputHint, .input = 1 };
    const size = X.XAllocSizeHints();
    if (size == null) return;
    defer _ = X.XFree(size);
    const h = &size.*;
    h.flags = c.PSize | c.PResizeInc | c.PBaseSize | c.PMinSize;
    h.height = win.h;
    h.width = win.w;
    h.height_inc = 1;
    h.width_inc = 1;
    h.base_height = 2 * config.borderpx;
    h.base_width = 2 * config.borderpx;
    h.min_height = win.ch + 2 * config.borderpx;
    h.min_width = win.cw + 2 * config.borderpx;
    if (be.opt_fixed) {
        h.flags |= c.PMaxSize;
        h.min_width = win.w;
        h.max_width = win.w;
        h.min_height = win.h;
        h.max_height = win.h;
    }
    if ((be.geom_mask & (c.XValue | c.YValue)) != 0) {
        h.flags |= c.USPosition | c.PWinGravity;
        h.x = be.geom_x;
        h.y = be.geom_y;
        h.win_gravity = switch (be.geom_mask & (c.XNegative | c.YNegative)) {
            0 => c.NorthWestGravity,
            c.XNegative => c.NorthEastGravity,
            c.YNegative => c.SouthWestGravity,
            else => c.SouthEastGravity,
        };
    }
    X.XSetWMProperties(dpy, window, null, null, null, 0, size, &wm, &class);
}

fn settext(title: [*:0]const u8, old: c.Atom, new: c.Atom) void {
    var prop: c.XTextProperty = undefined;
    var list: [*c]u8 = @constCast(title);
    if (X.Xutf8TextListToTextProperty(dpy, &list, 1, c.XUTF8StringStyle, &prop) != c.Success) return;
    X.XSetTextProperty(dpy, window, &prop, old);
    X.XSetTextProperty(dpy, window, &prop, new);
    _ = X.XFree(prop.value);
}

pub fn settitle(title: [*:0]const u8) void {
    if (window != 0) settext(title, c.XA_WM_NAME, netwmname);
}

pub fn seticontitle(title: [*:0]const u8) void {
    if (window != 0) settext(title, c.XA_WM_ICON_NAME, netwmiconname);
}

fn seticon() void {
    const f = c.fopen(build_options.icon ++ "", "rb") orelse return;
    defer _ = c.fclose(f);
    const buf = flint.xmalloc(u8, 1 << 20);
    defer c.free(buf);
    const n = c.fread(buf, 1, 1 << 20, f);
    const img = kitty.decodepng(buf[0..n], false) orelse return;
    defer c.free(img.px);
    const count = @as(usize, img.w) * img.h;
    const prop = flint.xmalloc(c_ulong, count + 2);
    defer c.free(prop);
    prop[0] = img.w;
    prop[1] = img.h;
    for (prop[2 .. count + 2], img.px[0..count]) |*out, v| out.* = v;
    _ = X.XChangeProperty(dpy, window, netwmicon, c.XA_CARDINAL, 32, c.PropModeReplace, @ptrCast(prop), @intCast(count + 2));
}

fn seturgency(add: bool) void {
    const h = X.XGetWMHints(dpy, window);
    if (h == null) return;
    if (add) h.*.flags |= c.XUrgencyHint else h.*.flags &= ~@as(c_long, c.XUrgencyHint);
    _ = X.XSetWMHints(dpy, window, h);
    _ = X.XFree(h);
}

pub fn bell() void {
    if (!isSet(be.MODE_FOCUSED)) seturgency(true);
    if (config.bellvolume != 0) _ = X.XkbBell(dpy, window, config.bellvolume, 0);
}

fn setfocus(focused: bool) void {
    if (xic != null) if (focused) X.XSetICFocus(xic) else X.XUnsetICFocus(xic);
    if (focused) seturgency(false);
    be.setfocus(focused);
}

fn message(e: *c.XEvent) void {
    const m = &e.xclient;
    if (m.message_type == xembed and m.format == 32) {
        if (m.data.l[1] == XEMBED_FOCUS_IN) setfocus(true);
        if (m.data.l[1] == XEMBED_FOCUS_OUT) setfocus(false);
    } else if (@as(c.Atom, @bitCast(m.data.l[0])) == wmdeletewin) {
        flint.ttyhangup();
        c.exit(0);
    }
}

fn handle(e: *c.XEvent) void {
    if (shmevent >= 0 and e.type == shmevent) {
        busy = false;
        if (waiting) be.drawnow = true;
        return;
    }
    switch (e.type) {
        c.KeyPress, c.ButtonPress, c.ButtonRelease, c.MotionNotify, c.SelectionNotify, c.PropertyNotify => be.activity = true,
        else => {},
    }
    switch (e.type) {
        c.KeyPress => keypress(e),
        c.ButtonPress, c.ButtonRelease => button(e),
        c.MotionNotify => motion(e),
        c.ConfigureNotify => configure(e),
        c.Expose => expose(e),
        c.VisibilityNotify => visibility(e),
        c.UnmapNotify => unmap(e),
        c.FocusIn => if (e.xfocus.mode != c.NotifyGrab) setfocus(true),
        c.FocusOut => if (e.xfocus.mode != c.NotifyGrab) setfocus(false),
        c.ClientMessage => message(e),
        c.SelectionNotify => selnotify(e),
        c.SelectionRequest => selrequest(e),
        c.PropertyNotify => propnotify(e),
        else => {},
    }
}

/// Adds the file descriptors that events come from to fds.
pub fn prepare(fds: []c.struct_pollfd) usize {
    fds[0] = .{ .fd = X.XConnectionNumber(dpy), .events = c.POLLIN, .revents = 0 };
    // Some events may have been read already, which poll does not know.
    drain();
    return 1;
}

pub fn dispatch(_: []const c.struct_pollfd) void {
    drain();
}

fn drain() void {
    while (X.XPending(dpy) != 0) {
        var e: c.XEvent = undefined;
        _ = X.XNextEvent(dpy, &e);
        if (!ximtried and e.type == c.KeyPress) openim();
        if (X.XFilterEvent(&e, c.None) == 0) handle(&e);
    }
    followsize();
}

fn makewindow() void {
    scr = X.XDefaultScreen(dpy);
    var parent: c.Window = 0;
    if (be.opt_embed) |e| parent = @bitCast(c.strtol(e, null, 0));
    if (parent == 0) parent = X.XRootWindow(dpy, scr);

    // Only with 32 bits can the background be transparent.
    if (X.XMatchVisualInfo(dpy, scr, 32, c.TrueColor, &vis) == 0 and
        X.XMatchVisualInfo(dpy, scr, 24, c.TrueColor, &vis) == 0)
        die("unsupported display: flint needs 24 or 32 bit colors\n", .{});

    attrs.background_pixel = render.background();
    attrs.border_pixel = attrs.background_pixel;
    attrs.bit_gravity = c.NorthWestGravity;
    attrs.event_mask = c.FocusChangeMask | c.KeyPressMask | c.ExposureMask |
        c.VisibilityChangeMask | c.StructureNotifyMask |
        c.ButtonMotionMask | c.ButtonPressMask | c.ButtonReleaseMask;
    attrs.colormap = X.XCreateColormap(dpy, parent, vis.visual, c.None);
    window = X.XCreateWindow(dpy, parent, 0, 0, 1, 1, 0, vis.depth, c.InputOutput, vis.visual, c.CWBackPixel | c.CWBorderPixel | c.CWBitGravity | c.CWEventMask | c.CWColormap, &attrs);
    gc = X.XCreateGC(dpy, window, 0, null);
}

fn xcolor(i: u32, default: u32) c.XColor {
    const name = if (i < config.colorname.len) config.colorname[i] else null;
    const v = (if (name) |n| render.parsecolor(n) else null) orelse default;
    return .{
        .red = @intCast((v >> 16 & 0xff) * 257),
        .green = @intCast((v >> 8 & 0xff) * 257),
        .blue = @intCast((v & 0xff) * 257),
    };
}

pub fn start() void {
    X = dynlib.load(Xlib, &.{ "libX11.so.6", "libX11.so" }) orelse die("can't load libX11: {s}\n", .{std.mem.span(c.dlerror())});
    _ = X.XSetLocaleModifiers("");
    dpy = X.XOpenDisplay(null) orelse die("Can't open display\n", .{});
    if (dynlib.load(Shm, &.{ "libXext.so.6", "libXext.so" })) |shm| {
        if (shm.XShmQueryExtension(dpy) != 0) {
            xshm = shm;
            shmevent = shm.XShmGetEventBase(dpy) + c.ShmCompletion;
        }
    }
    win.mode = be.MODE_NUMLOCK;
    render.loadcols();
    makewindow();

    // The shell starts while the fonts are loaded.
    var buf: [32]u8 = undefined;
    _ = c.setenv("WINDOWID", flint.fmtZ(&buf, "{d}", .{window}).ptr, 1);
    const ttyfd = flint.ttynew(be.opt_line, config.shell, be.opt_io, be.opt_cmd);

    render.loadfonts(be.opt_font orelse config.font, 0);
    flint.tnew(@intCast(config.cols), @intCast(config.rows));
    flint.selinit();
    be.defaultsize();
    if ((be.geom_mask & c.XNegative) != 0) be.geom_x += X.XDisplayWidth(dpy, scr) - win.w - 2;
    if ((be.geom_mask & c.YNegative) != 0) be.geom_y += X.XDisplayHeight(dpy, scr) - win.h - 2;
    _ = X.XMoveWindow(dpy, window, be.geom_x, be.geom_y);
    _ = X.XResizeWindow(dpy, window, @intCast(win.w), @intCast(win.h));

    cursor = X.XCreateFontCursor(dpy, config.mouseshape);
    var fg = xcolor(config.mousefg, 0xffffff);
    var bg = xcolor(config.mousebg, 0);
    _ = X.XRecolorCursor(dpy, cursor, &fg, &bg);
    setpointer(true);

    getatoms();
    _ = X.XSetWMProtocols(dpy, window, &wmdeletewin, 1);
    const pid: c_long = c.getpid();
    _ = X.XChangeProperty(dpy, window, netwmpid, c.XA_CARDINAL, 32, c.PropModeReplace, @ptrCast(&pid), 1);
    be.xsettitle(null);
    be.resize(0, 0);
    _ = X.XMapWindow(dpy, window);
    _ = X.XFlush(dpy);
    seticon();
    be.run(@This(), ttyfd);
}
