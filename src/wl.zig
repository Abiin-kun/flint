//! The Wayland backend.

const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");
const config = @import("config.zig");
const be = @import("backend.zig");
const render = @import("render.zig");
const dynlib = @import("dynlib.zig");

const Arg = flint.Arg;
const die = flint.die;
const win = &render.win;

inline fn idx(i: anytype) usize {
    return @intCast(i);
}

const ShmBuf = struct {
    wlbuf: ?*c.struct_wl_buffer = null,
    data: []align(std.heap.page_size_min) u8 = &.{},
    /// The compositor still reads from it.
    busy: bool = false,
    /// It has the wrong size and goes away when the compositor is done.
    stale: bool = false,
    /// What changed since it was the last one to be drawn to.
    damage: be.Damage = .{},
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
var running = false;
var closed = false;
/// The size the compositor asked for; 0 leaves it to us.
var configured = false;
var reconfigured = false;
var want_w: i32 = 0;
var want_h: i32 = 0;

var last_serial: u32 = 0;

// Drawing.

var buffers: [3]ShmBuf = .{ .{}, .{}, .{} };
// The buffer that holds the last frame, and the one being drawn to.
var front: ?*ShmBuf = null;
var back: ?*ShmBuf = null;
// Tells when it makes sense to draw the next frame.
var frame_cb: ?*c.struct_wl_callback = null;
// Something wanted to draw and could not.
var waiting = false;
// The next frame has to be sent even if it looks the same.
var mustcommit = false;
var opaque_w: i32 = 0;
var opaque_h: i32 = 0;

fn bufrelease(data: ?*anyopaque, _: ?*c.struct_wl_buffer) callconv(.c) void {
    const b: *ShmBuf = @ptrCast(@alignCast(data.?));
    b.busy = false;
    if (b.stale) destroybuf(b);
    if (waiting) be.drawnow = true;
}

const buffer_listener = c.struct_wl_buffer_listener{ .release = bufrelease };

fn destroybuf(b: *ShmBuf) void {
    if (b.wlbuf) |wb| c.wl_buffer_destroy(wb);
    if (b.data.len > 0) _ = c.munmap(b.data.ptr, b.data.len);
    b.* = .{};
}

fn createbuf(b: *ShmBuf) bool {
    const stride = win.w * 4;
    const size = idx(stride) * idx(win.h) + render.Surface.TAIL * 4;
    const fd: c_int = @bitCast(@as(u32, @truncate(std.os.linux.memfd_create("flint", std.os.linux.MFD.CLOEXEC))));
    if (fd < 0) return false;
    defer _ = c.close(fd);
    if (c.ftruncate(fd, @intCast(size)) != 0) return false;
    const mem = c.mmap(null, size, c.PROT_READ | c.PROT_WRITE, c.MAP_SHARED, fd, 0);
    if (mem == c.MAP_FAILED) return false;
    const pool = c.wl_shm_create_pool(shm, fd, @intCast(size));
    const wb = c.wl_shm_pool_create_buffer(pool, 0, win.w, win.h, stride, c.WL_SHM_FORMAT_ARGB8888);
    c.wl_shm_pool_destroy(pool);
    const data: [*]align(std.heap.page_size_min) u8 = @ptrCast(@alignCast(mem));
    b.* = .{ .wlbuf = wb, .data = data[0..size], .damage = .{ .full = true } };
    _ = c.wl_buffer_add_listener(wb, &buffer_listener, b);
    return true;
}

fn getbuf() ?*ShmBuf {
    // The last one drawn to needs the least to be brought up to date.
    if (front) |b| {
        if (!b.busy) return b;
    }
    for (&buffers) |*b| {
        if (b.wlbuf != null and !b.busy) return b;
    }
    for (&buffers) |*b| {
        if (b.wlbuf == null) return if (createbuf(b)) b else null;
    }
    return null;
}

pub fn startdraw() bool {
    waiting = true;
    if (!configured or frame_cb != null) return false;
    const b = getbuf() orelse return false;
    waiting = false;
    back = b;
    if (front) |f| {
        if (f != b) {
            const stride = idx(win.w) * 4;
            var bands: [be.Damage.MAX]be.Damage.Band = undefined;
            for (b.damage.list(win.h, &bands)) |bd|
                @memcpy(b.data[idx(bd[0]) * stride .. idx(bd[1]) * stride], f.data[idx(bd[0]) * stride .. idx(bd[1]) * stride]);
        }
    } else {
        flint.forgetdrawn();
    }
    b.damage.clear();
    render.begin(.{ .px = @ptrCast(@alignCast(b.data.ptr)), .w = win.w, .h = win.h }, front == null);
    front = b;
    return true;
}

fn framedone(_: ?*anyopaque, cb: ?*c.struct_wl_callback, _: u32) callconv(.c) void {
    c.wl_callback_destroy(cb);
    frame_cb = null;
    if (waiting) be.drawnow = true;
}

const frame_listener = c.struct_wl_callback_listener{ .done = framedone };

pub fn finishdraw() void {
    const b = back orelse return;
    back = null;
    const damage = &render.damage;
    if (damage.isempty() and !mustcommit) return;
    mustcommit = false;
    for (&buffers) |*o| {
        if (o != b and o.wlbuf != null) o.damage.merge(damage);
    }

    setopaque();
    c.wl_surface_attach(surface, b.wlbuf, 0, 0);
    var bands: [be.Damage.MAX]be.Damage.Band = undefined;
    for (damage.list(win.h, &bands)) |bd| c.wl_surface_damage_buffer(surface, 0, bd[0], win.w, bd[1] - bd[0]);
    damage.clear();
    frame_cb = c.wl_surface_frame(surface);
    _ = c.wl_callback_add_listener(frame_cb, &frame_listener, null);
    c.wl_surface_commit(surface);
    b.busy = true;
}

// Tells the compositor that it need not draw what is behind the window.
fn setopaque() void {
    const w = if (render.isopaque()) win.w else 0;
    const h = if (render.isopaque()) win.h else 0;
    if (w == opaque_w and h == opaque_h) return;
    opaque_w = w;
    opaque_h = h;
    if (w == 0) return c.wl_surface_set_opaque_region(surface, null);
    const region = c.wl_compositor_create_region(compositor);
    c.wl_region_add(region, 0, 0, w, h);
    c.wl_surface_set_opaque_region(surface, region);
    c.wl_region_destroy(region);
}

/// The window has a new size.
pub fn resized() void {
    front = null;
    for (&buffers) |*b| {
        if (b.wlbuf == null) continue;
        if (b.busy) b.stale = true else destroybuf(b);
    }
    // The compositor may be waiting for the window to follow.
    if (frame_cb) |cb| c.wl_callback_destroy(cb);
    frame_cb = null;
    render.damage.clear();
    mustcommit = true;
    be.drawnow = true;
    setminsize();
}

fn setminsize() void {
    c.xdg_toplevel_set_min_size(toplevel, win.cw + 2 * config.borderpx, win.ch + 2 * config.borderpx);
}

/// Gives back what is only good for drawing often.
pub fn idle() void {
    for (&buffers) |*b| {
        if (b != front and b.wlbuf != null and !b.busy) destroybuf(b);
    }
}

pub fn settitle(title: [*:0]const u8) void {
    if (toplevel) |t| c.xdg_toplevel_set_title(t, title);
}

// Selections.

const text_mimes = [_][*:0]const u8{ "text/plain;charset=utf-8", "UTF8_STRING", "text/plain", "TEXT", "STRING" };

var primary_text: ?[*:0]u8 = null;
var clipboard_text: ?[*:0]u8 = null;
var clip_source: ?*c.struct_wl_data_source = null;
var prim_source: ?*c.struct_zwp_primary_selection_source_v1 = null;
var clip_offer: ?*c.struct_wl_data_offer = null;
var prim_offer: ?*c.struct_zwp_primary_selection_offer_v1 = null;
var offers: [16]OfferInfo = @splat(.{});

// Text on its way to other programs, which take it when they like to.
const Transfer = struct { fd: c_int = -1, text: [*:0]u8 = undefined, rest: []const u8 = &.{} };
var transfers: [6]Transfer = @splat(.{});

fn sendtext(text: ?[*:0]u8, fd: i32) void {
    const t = text orelse return void_(c.close(fd));
    for (&transfers) |*tr| {
        if (tr.fd >= 0) continue;
        _ = c.fcntl(fd, c.F_SETFL, c.O_NONBLOCK);
        _ = c.fcntl(fd, c.F_SETFD, c.FD_CLOEXEC);
        const copy = flint.xstrdup(t);
        tr.* = .{ .fd = fd, .text = copy, .rest = std.mem.span(copy) };
        return continuesend(tr);
    }
    _ = c.close(fd);
}

inline fn void_(_: anytype) void {}

fn continuesend(tr: *Transfer) void {
    while (tr.rest.len > 0) {
        const r = c.write(tr.fd, tr.rest.ptr, tr.rest.len);
        if (r < 0 and flint.errno() == c.EAGAIN) return;
        if (r < 0 and flint.errno() == c.EINTR) continue;
        if (r <= 0) break;
        tr.rest = tr.rest[@intCast(r)..];
    }
    _ = c.close(tr.fd);
    c.free(tr.text);
    tr.* = .{};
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

/// Takes over s.
pub fn setsel(s: [*:0]u8) void {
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

// Text that another program is sending.
var pastefd: c_int = -1;
var pastefirst = true;

fn readpaste() void {
    var buf: [16 << 10]u8 = undefined;
    const r = c.read(pastefd, &buf, buf.len);
    if (r < 0 and (flint.errno() == c.EAGAIN or flint.errno() == c.EINTR)) return;
    if (r > 0) {
        be.paste(buf[0..@intCast(r)], pastefirst, false);
        pastefirst = false;
        return;
    }
    endpaste();
}

fn endpaste() void {
    if (pastefd < 0) return;
    _ = c.close(pastefd);
    pastefd = -1;
    if (!pastefirst) be.paste(&.{}, false, true);
}

fn pasteown(text: ?[*:0]u8) void {
    const t = text orelse return;
    const copy = flint.xstrdup(t);
    defer c.free(copy);
    be.paste(std.mem.span(copy), true, true);
}

fn pastefrom(offer: ?*anyopaque, primary: bool) void {
    const o = offerslot(offer) orelse return;
    if (o.rank >= text_mimes.len) return;
    endpaste();
    var fds: [2]c_int = undefined;
    if (c.pipe(&fds) != 0) return;
    for (fds) |fd| _ = c.fcntl(fd, c.F_SETFD, c.FD_CLOEXEC);
    if (primary) {
        c.zwp_primary_selection_offer_v1_receive(@ptrCast(offer), text_mimes[o.rank], fds[1]);
    } else {
        c.wl_data_offer_receive(@ptrCast(offer), text_mimes[o.rank], fds[1]);
    }
    // The file descriptor is only sent along on flushing.
    _ = c.wl_display_flush(display);
    _ = c.close(fds[1]);
    _ = c.fcntl(fds[0], c.F_SETFL, c.O_NONBLOCK);
    pastefd = fds[0];
    pastefirst = true;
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

// The keyboard.

var xkb_ctx: ?*c.struct_xkb_context = null;
var xkb_keymap: ?*c.struct_xkb_keymap = null;
var xkb_state: ?*c.struct_xkb_state = null;
// A keymap that was received but not looked at yet.
var keymap_fd: c_int = -1;
var keymap_size: u32 = 0;
// Depressed, latched and locked modifiers, and the layout.
var mods: [4]u32 = @splat(0);

var compose_state: ?*c.struct_xkb_compose_state = null;
var compose_loaded = false;

var repeat_fd: c_int = -1;
var repeat_rate: i32 = 25;
var repeat_delay: i32 = 600;
var repeat_key: u32 = 0;

// The keyboard state, for which the keymap is compiled the first time it is
// needed: that takes longer than all else there is to do at startup.
fn kbstate() ?*c.struct_xkb_state {
    if (keymap_fd < 0) return xkb_state;
    const fd = keymap_fd;
    keymap_fd = -1;
    defer _ = c.close(fd);
    const map = c.mmap(null, keymap_size, c.PROT_READ, c.MAP_PRIVATE, fd, 0);
    if (map == c.MAP_FAILED) return xkb_state;
    defer _ = c.munmap(map, keymap_size);
    if (xkb_ctx == null) xkb_ctx = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS);
    const km = c.xkb_keymap_new_from_string(xkb_ctx, @ptrCast(map), c.XKB_KEYMAP_FORMAT_TEXT_V1, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse return xkb_state;
    const st = c.xkb_state_new(km) orelse {
        c.xkb_keymap_unref(km);
        return xkb_state;
    };
    if (xkb_state) |old| c.xkb_state_unref(old);
    if (xkb_keymap) |old| c.xkb_keymap_unref(old);
    xkb_keymap = km;
    xkb_state = st;
    _ = c.xkb_state_update_mask(st, mods[0], mods[1], mods[2], 0, 0, mods[3]);
    return st;
}

fn getlocale() [*:0]const u8 {
    for ([_][*:0]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |name| {
        if (c.getenv(name)) |v| {
            if (v[0] != 0) return v;
        }
    }
    return "C";
}

// Whether there are compose sequences other than those for the locale, or
// ones that start with a key that is not for composing.
fn customcompose() bool {
    if (c.getenv("XCOMPOSEFILE") != null) return true;
    if (std.mem.startsWith(u8, std.mem.span(getlocale()), "am_ET")) return true;
    var buf: [4096]u8 = undefined;
    const home: []const u8 = if (c.getenv("HOME")) |h| std.mem.span(h) else "";
    if (c.access(flint.fmtZ(&buf, "{s}/.XCompose", .{home}).ptr, c.R_OK) == 0) return true;
    const path = if (c.getenv("XDG_CONFIG_HOME")) |dir|
        flint.fmtZ(&buf, "{s}/XCompose", .{std.mem.span(dir)})
    else
        flint.fmtZ(&buf, "{s}/.config/XCompose", .{home});
    return c.access(path.ptr, c.R_OK) == 0;
}

// The state of composing characters. The table for it is big and slow to
// load, so that waits for a key that may start a sequence.
fn composestate(sym: c.xkb_keysym_t) ?*c.struct_xkb_compose_state {
    if (compose_loaded) return compose_state;
    const plain = sym < 0x100 or sym >= 0xff00 and sym <= 0xffff and sym != c.XKB_KEY_Multi_key;
    const S = struct {
        var custom: ?bool = null;
    };
    if (S.custom == null) S.custom = customcompose();
    if (plain and !S.custom.?) return null;
    compose_loaded = true;
    if (c.xkb_compose_table_new_from_locale(xkb_ctx, getlocale(), c.XKB_COMPOSE_COMPILE_NO_FLAGS)) |table| {
        compose_state = c.xkb_compose_state_new(table, c.XKB_COMPOSE_STATE_NO_FLAGS);
        c.xkb_compose_table_unref(table);
    }
    return compose_state;
}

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

fn modmask() u32 {
    const st = kbstate() orelse return 0;
    var m: u32 = 0;
    for (modnames) |md| {
        if (c.xkb_state_mod_name_is_active(st, md.name, c.XKB_STATE_MODS_EFFECTIVE) > 0) m |= md.mask;
    }
    return m;
}

fn handlekeycode(keycode: u32) void {
    const st = kbstate() orelse return;
    var sym = c.xkb_state_key_get_one_sym(st, keycode);
    var buf: [64]u8 = undefined;
    var n: usize = 0;

    if (composestate(sym)) |cs| {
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
    if (repeat_fd < 0) {
        if (!on) return;
        repeat_fd = c.timerfd_create(c.CLOCK_MONOTONIC, c.TFD_NONBLOCK | c.TFD_CLOEXEC);
        if (repeat_fd < 0) return;
    }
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
    if (format != c.WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) return void_(c.close(fd));
    if (keymap_fd >= 0) _ = c.close(keymap_fd);
    _ = c.fcntl(fd, c.F_SETFD, c.FD_CLOEXEC);
    keymap_fd = fd;
    keymap_size = size;
}

fn kb_enter(_: ?*anyopaque, _: ?*c.struct_wl_keyboard, serial: u32, _: ?*c.struct_wl_surface, _: [*c]c.struct_wl_array) callconv(.c) void {
    last_serial = serial;
    be.setfocus(true);
}

fn kb_leave(_: ?*anyopaque, _: ?*c.struct_wl_keyboard, _: u32, _: ?*c.struct_wl_surface) callconv(.c) void {
    armrepeat(false);
    be.setfocus(false);
}

fn kb_key(_: ?*anyopaque, _: ?*c.struct_wl_keyboard, serial: u32, _: u32, key: u32, state: u32) callconv(.c) void {
    last_serial = serial;
    if (!running) return;
    be.activity = true;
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
    mods = .{ depressed, latched, locked, group };
    if (keymap_fd >= 0) return;
    if (xkb_state) |st| _ = c.xkb_state_update_mask(st, depressed, latched, locked, 0, 0, group);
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

// The mouse.

var mouse: be.Point = .{ .x = 0, .y = 0 };
var buttons_down: u32 = 0;
var scroll_acc: f64 = 0;
var axis_finger = false;

// cursor-shape-v1. It is written out here because the file that describes it
// needs another one for graphics tablets, and is missing on older systems.
var shape_types = [_]?*const c.struct_wl_interface{ &shape_device_interface, null };
const shape_manager_interface = c.struct_wl_interface{
    .name = "wp_cursor_shape_manager_v1",
    .version = 1,
    .method_count = 3,
    .methods = &[_]c.struct_wl_message{
        .{ .name = "destroy", .signature = "", .types = @ptrCast(&shape_types) },
        .{ .name = "get_pointer", .signature = "no", .types = @ptrCast(&shape_types) },
        .{ .name = "get_tablet_tool_v2", .signature = "no", .types = @ptrCast(&shape_types) },
    },
    .event_count = 0,
    .events = null,
};
var shape_uints = [_]?*const c.struct_wl_interface{ null, null };
const shape_device_interface = c.struct_wl_interface{
    .name = "wp_cursor_shape_device_v1",
    .version = 1,
    .method_count = 2,
    .methods = &[_]c.struct_wl_message{
        .{ .name = "destroy", .signature = "", .types = @ptrCast(&shape_uints) },
        .{ .name = "set_shape", .signature = "uu", .types = @ptrCast(&shape_uints) },
    },
    .event_count = 0,
    .events = null,
};
const SHAPE_TEXT: u32 = 9;

var shape_manager: ?*c.struct_wl_proxy = null;
var shape_device: ?*c.struct_wl_proxy = null;

const Cursors = struct {
    wl_cursor_theme_load: *const @TypeOf(c.wl_cursor_theme_load),
    wl_cursor_theme_get_cursor: *const @TypeOf(c.wl_cursor_theme_get_cursor),
    wl_cursor_image_get_buffer: *const @TypeOf(c.wl_cursor_image_get_buffer),
};

var cursor_loaded = false;
var cursor_image: ?*c.struct_wl_cursor_image = null;
var cursor_surface: ?*c.struct_wl_surface = null;

// Loads the cursor from the theme, for compositors that cannot do it.
fn loadcursor() void {
    if (cursor_loaded) return;
    cursor_loaded = true;
    const lib = dynlib.load(Cursors, &.{ "libwayland-cursor.so.0", "libwayland-cursor.so" }) orelse return;
    var size: c_int = 24;
    if (c.getenv("XCURSOR_SIZE")) |s| {
        const v = c.atoi(s);
        if (v > 0) size = v;
    }
    const theme = lib.wl_cursor_theme_load(c.getenv("XCURSOR_THEME"), size, shm) orelse return;
    const cur = for ([_][*:0]const u8{ "xterm", "text", "left_ptr" }) |name| {
        if (lib.wl_cursor_theme_get_cursor(theme, name)) |found| break found;
    } else return;
    if (cur.*.image_count == 0) return;
    const img = cur.*.images[0];
    cursor_image = img;
    cursor_surface = c.wl_compositor_create_surface(compositor);
    c.wl_surface_attach(cursor_surface, lib.wl_cursor_image_get_buffer(img), 0, 0);
    c.wl_surface_damage(cursor_surface, 0, 0, @intCast(img.*.width), @intCast(img.*.height));
    c.wl_surface_commit(cursor_surface);
}

fn ptr_enter(_: ?*anyopaque, ptr: ?*c.struct_wl_pointer, serial: u32, _: ?*c.struct_wl_surface, sx: c.wl_fixed_t, sy: c.wl_fixed_t) callconv(.c) void {
    mouse = .{ .x = c.wl_fixed_to_int(sx), .y = c.wl_fixed_to_int(sy) };
    if (shape_manager) |sm| {
        if (shape_device == null)
            shape_device = c.wl_proxy_marshal_flags(sm, 1, &shape_device_interface, 1, 0, @as(?*anyopaque, null), ptr);
        _ = c.wl_proxy_marshal_flags(shape_device, 1, null, 1, 0, serial, SHAPE_TEXT);
        return;
    }
    loadcursor();
    if (cursor_image) |img|
        c.wl_pointer_set_cursor(ptr, serial, cursor_surface, @intCast(img.*.hotspot_x), @intCast(img.*.hotspot_y));
}

fn ptr_leave(_: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, _: ?*c.struct_wl_surface) callconv(.c) void {
    buttons_down = 0;
}

fn ptr_motion(_: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, sx: c.wl_fixed_t, sy: c.wl_fixed_t) callconv(.c) void {
    mouse = .{ .x = c.wl_fixed_to_int(sx), .y = c.wl_fixed_to_int(sy) };
    const down = (buttons_down & 1) != 0;
    if (!running or !down and !render.isSet(be.MODE_MOUSE)) return;
    be.activity = true;
    be.mousemotion(modmask(), mouse, down);
}

fn ptr_button(_: ?*anyopaque, _: ?*c.struct_wl_pointer, serial: u32, _: u32, button: u32, state: u32) callconv(.c) void {
    last_serial = serial;
    if (!running) return;
    be.activity = true;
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
        be.buttonpress(b, modmask(), mouse);
    } else {
        buttons_down &= ~bit;
        be.buttonrelease(b, modmask(), mouse);
    }
}

fn ptr_axis(_: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, axis: u32, value: c.wl_fixed_t) callconv(.c) void {
    if (!running or axis != c.WL_POINTER_AXIS_VERTICAL_SCROLL) return;
    be.activity = true;
    const state = modmask();
    if (axis_finger and config.smoothscroll and !render.isSet(be.MODE_MOUSE) and !flint.tisaltscr() and state & ~config.ignoremod == 0) {
        flint.smoothscroll(-c.wl_fixed_to_double(value), false);
        return;
    }
    scroll_acc += c.wl_fixed_to_double(value);
    while (@abs(scroll_acc) >= 10) {
        const button: u32 = if (scroll_acc < 0) 4 else 5;
        scroll_acc += if (scroll_acc < 0) 10 else -10;
        be.buttonpress(button, state, mouse);
        be.buttonrelease(button, state, mouse);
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
        be.activity = true;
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
        armrepeat(false);
        c.wl_keyboard_destroy(keyboard);
        keyboard = null;
    }
    if ((caps & c.WL_SEAT_CAPABILITY_POINTER) != 0 and pointer == null) {
        pointer = c.wl_seat_get_pointer(s);
        _ = c.wl_pointer_add_listener(pointer, &pointer_listener, null);
    } else if ((caps & c.WL_SEAT_CAPABILITY_POINTER) == 0 and pointer != null) {
        if (shape_device) |sd| _ = c.wl_proxy_marshal_flags(sd, 0, null, 1, c.WL_MARSHAL_FLAG_DESTROY);
        shape_device = null;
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
    configured = true;
    reconfigured = true;
}

// Dragging an edge of the window gives many sizes, and only the last one that
// has arrived matters.
fn followsize() void {
    if (!reconfigured) return;
    reconfigured = false;
    const w = if (want_w > 0) want_w else win.w;
    const h = if (want_h > 0) want_h else win.h;
    if (w != win.w or h != win.h) return be.resize(w, h);
    // The answer only takes effect with a commit, even of nothing new.
    if (!mustcommit) c.wl_surface_commit(surface);
}

const xsurface_listener = c.struct_xdg_surface_listener{ .configure = xsurface_configure };

fn top_configure(_: ?*anyopaque, _: ?*c.struct_xdg_toplevel, w: i32, h: i32, _: [*c]c.struct_wl_array) callconv(.c) void {
    want_w = w;
    want_h = h;
}

fn top_close(_: ?*anyopaque, _: ?*c.struct_xdg_toplevel) callconv(.c) void {
    closed = true;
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
    } else if (eq(u8, iface, "wp_cursor_shape_manager_v1")) {
        shape_manager = @ptrCast(bind(reg, name, &shape_manager_interface, version, 1));
    }
}

fn reg_remove(_: ?*anyopaque, _: ?*c.struct_wl_registry, _: u32) callconv(.c) void {}

const registry_listener = c.struct_wl_registry_listener{ .global = reg_global, .global_remove = reg_remove };

/// Adds the file descriptors that events come from to fds.
pub fn prepare(fds: []c.struct_pollfd) usize {
    if (closed) {
        flint.ttyhangup();
        c.exit(0);
    }
    while (c.wl_display_prepare_read(display) != 0) _ = c.wl_display_dispatch_pending(display);
    followsize();
    fds[0] = .{ .fd = c.wl_display_get_fd(display), .events = c.POLLIN, .revents = 0 };
    if (c.wl_display_flush(display) < 0 and flint.errno() == c.EAGAIN) fds[0].events |= c.POLLOUT;
    fds[1] = .{ .fd = repeat_fd, .events = c.POLLIN, .revents = 0 };
    fds[2] = .{ .fd = pastefd, .events = c.POLLIN, .revents = 0 };
    for (&transfers, fds[3..][0..transfers.len]) |tr, *fd| fd.* = .{ .fd = tr.fd, .events = c.POLLOUT, .revents = 0 };
    return 3 + transfers.len;
}

pub fn dispatch(fds: []const c.struct_pollfd) void {
    if (fds[0].revents & c.POLLIN != 0) {
        if (c.wl_display_read_events(display) != 0) lost();
    } else {
        c.wl_display_cancel_read(display);
    }
    if (c.wl_display_dispatch_pending(display) < 0 or fds[0].revents & (c.POLLHUP | c.POLLERR) != 0) lost();
    followsize();

    if (fds[1].revents & c.POLLIN != 0) {
        var n: u64 = 0;
        if (c.read(repeat_fd, &n, 8) == 8) {
            for (0..@intCast(@min(n, 8))) |_| handlekeycode(repeat_key);
            be.activity = true;
        }
    }
    if (pastefd >= 0 and fds[2].fd == pastefd and fds[2].revents != 0) {
        readpaste();
        be.activity = true;
    }
    for (&transfers, fds[3..][0..transfers.len]) |*tr, fd| {
        if (tr.fd >= 0 and fd.fd == tr.fd and fd.revents != 0) continuesend(tr);
    }
}

fn lost() noreturn {
    die("lost the Wayland connection\n", .{});
}

pub fn start() bool {
    win.mode = be.MODE_NUMLOCK | be.MODE_VISIBLE;
    display = c.wl_display_connect(null) orelse return false;
    registry = c.wl_display_get_registry(display);
    _ = c.wl_registry_add_listener(registry, &registry_listener, null);
    _ = c.wl_display_flush(display);

    // Starting the shell, connecting to the compositor and loading fonts all
    // take a while. None needs the others, so let them run side by side.
    const ttyfd = flint.ttynew(be.opt_line, config.shell, be.opt_io, be.opt_cmd);

    _ = c.wl_display_roundtrip(display);
    if (compositor == null or shm == null or wm_base == null) {
        c.wl_display_disconnect(display);
        display = null;
        return false;
    }
    if (ddm != null and seat != null) {
        ddev = c.wl_data_device_manager_get_data_device(ddm, seat);
        _ = c.wl_data_device_add_listener(ddev, &data_device_listener, null);
    }
    if (psm != null and seat != null) {
        pdev = c.zwp_primary_selection_device_manager_v1_get_device(psm, seat);
        _ = c.zwp_primary_selection_device_v1_add_listener(pdev, &prim_device_listener, null);
    }

    surface = c.wl_compositor_create_surface(compositor);
    xsurface = c.xdg_wm_base_get_xdg_surface(wm_base, surface);
    _ = c.xdg_surface_add_listener(xsurface, &xsurface_listener, null);
    toplevel = c.xdg_surface_get_toplevel(xsurface);
    _ = c.xdg_toplevel_add_listener(toplevel, &toplevel_listener, null);
    c.xdg_toplevel_set_app_id(toplevel, be.opt_class orelse "flint");
    be.xsettitle(null);
    if (decoman) |dm| {
        deco = c.zxdg_decoration_manager_v1_get_toplevel_decoration(dm, toplevel);
        _ = c.zxdg_toplevel_decoration_v1_add_listener(deco, &deco_listener, null);
        c.zxdg_toplevel_decoration_v1_set_mode(deco, c.ZXDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
    }
    c.wl_surface_commit(surface);
    _ = c.wl_display_flush(display);

    render.loadcols();
    render.loadfonts(be.opt_font orelse config.font, 0);
    flint.tnew(@intCast(config.cols), @intCast(config.rows));
    flint.selinit();
    while (!configured) {
        if (c.wl_display_dispatch(display) < 0) lost();
    }
    be.defaultsize();
    running = true;
    reconfigured = false;
    be.resize(want_w, want_h);
    be.run(@This(), ttyfd);
}
