const std = @import("std");
pub const c = @import("c");
const config = @import("config.zig");
const x = @import("backend.zig");
const boxdraw = @import("boxdraw.zig");
const sixel = @import("sixel.zig");
const notify = @import("notify.zig");
const kitty = @import("kitty.zig");

pub const Rune = u32;

pub const ATTR_NULL: u16 = 0;
pub const ATTR_BOLD: u16 = 1 << 0;
pub const ATTR_FAINT: u16 = 1 << 1;
pub const ATTR_ITALIC: u16 = 1 << 2;
pub const ATTR_UNDERLINE: u16 = 1 << 3;
pub const ATTR_BLINK: u16 = 1 << 4;
pub const ATTR_REVERSE: u16 = 1 << 5;
pub const ATTR_INVISIBLE: u16 = 1 << 6;
pub const ATTR_STRUCK: u16 = 1 << 7;
pub const ATTR_WRAP: u16 = 1 << 8;
pub const ATTR_WIDE: u16 = 1 << 9;
pub const ATTR_WDUMMY: u16 = 1 << 10;
pub const ATTR_BOXDRAW: u16 = 1 << 11;
pub const ATTR_LIGA: u16 = 1 << 12;
pub const ATTR_BOLD_FAINT: u16 = ATTR_BOLD | ATTR_FAINT;

pub const DRAW_BG: i32 = 1 << 0;
pub const DRAW_FG: i32 = 1 << 1;

pub const SEL_IDLE: i32 = 0;
pub const SEL_EMPTY: i32 = 1;
pub const SEL_READY: i32 = 2;

pub const SEL_REGULAR: i32 = 1;
pub const SEL_RECTANGULAR: i32 = 2;

pub const SNAP_WORD: i32 = 1;
pub const SNAP_LINE: i32 = 2;

pub const Glyph = extern struct {
    u: Rune = 0,
    mode: u16 = 0,
    // codepoints that follow u in the same cell, see clusterrunes()
    ext: u16 = 0,
    fg: u32 = 0,
    bg: u32 = 0,
};

comptime {
    // ext lives in what used to be padding; cells must not grow.
    std.debug.assert(@sizeOf(Glyph) == 16);
}

// Extra codepoints of cells holding more than one: combining marks, emoji
// sequences (ZWJ, VS16, skin tones, flags). Each distinct sequence is
// interned once; Glyph.ext is its index, 0 meaning a single codepoint.
const CLUSTER_RUNES_MAX = 32;
const CLUSTER_TABLE_MAX = 1 << 17;

const ClusterEntry = struct { off: u32, len: u8 };

var cl_pool: [*]Rune = undefined;
var cl_poollen: usize = 0;
var cl_poolcap: usize = 0;
var cl_entries: [*]ClusterEntry = undefined;
var cl_count: usize = 1;
var cl_cap: usize = 0;
var cl_table: ?[*]u16 = null;
var cl_tablecap: usize = 0;

pub fn clusterrunes(ext: u16) []const Rune {
    if (ext == 0 or ext >= cl_count) return &.{};
    const e = cl_entries[ext];
    return cl_pool[e.off .. e.off + e.len];
}

fn clusterhash(runes: []const Rune) u32 {
    var h: u32 = 2166136261;
    for (runes) |r| {
        h ^= r;
        h *%= 16777619;
    }
    return h;
}

fn clustergrow() void {
    const newcap: usize = if (cl_tablecap == 0) 256 else @min(cl_tablecap * 2, CLUSTER_TABLE_MAX);
    const t = xmalloc(u16, newcap);
    @memset(t[0..newcap], 0);
    const mask = newcap - 1;
    if (cl_table) |old| {
        for (old[0..cl_tablecap]) |id| {
            if (id == 0) continue;
            var slot: usize = clusterhash(clusterrunes(id)) & mask;
            while (t[slot] != 0) slot = (slot + 1) & mask;
            t[slot] = id;
        }
        c.free(old);
    }
    cl_table = t;
    cl_tablecap = newcap;
}

// Returns the index of runes in the cluster table, adding it if needed,
// or 0 once the table is full.
fn clusterintern(runes: []const Rune) u16 {
    if (runes.len == 0 or runes.len > CLUSTER_RUNES_MAX) return 0;
    if (cl_table == null or (cl_count * 2 >= cl_tablecap and cl_tablecap < CLUSTER_TABLE_MAX)) {
        clustergrow();
    }
    const table = cl_table.?;
    const mask = cl_tablecap - 1;

    const h = clusterhash(runes);
    var i: usize = h & mask;
    while (table[i] != 0) : (i = (i + 1) & mask) {
        if (std.mem.eql(Rune, clusterrunes(table[i]), runes)) return table[i];
    }
    if (cl_count > std.math.maxInt(u16)) return 0;

    if (cl_poollen + runes.len > cl_poolcap) {
        const old: ?[*]Rune = if (cl_poolcap == 0) null else cl_pool;
        cl_poolcap = @max(cl_poolcap * 2, 1024, cl_poollen + runes.len);
        cl_pool = xrealloc(Rune, old, cl_poolcap);
    }
    if (cl_count >= cl_cap) {
        const old: ?[*]ClusterEntry = if (cl_cap == 0) null else cl_entries;
        cl_cap = @max(cl_cap * 2, 256);
        cl_entries = xrealloc(ClusterEntry, old, cl_cap);
    }
    @memcpy(cl_pool[cl_poollen .. cl_poollen + runes.len], runes);
    cl_entries[cl_count] = .{ .off = @intCast(cl_poollen), .len = @intCast(runes.len) };
    cl_poollen += runes.len;
    const id: u16 = @intCast(cl_count);
    cl_count += 1;
    table[i] = id;
    return id;
}

// Appends r to the codepoints of the cell at (x, y).
fn clusteradd(x_: i32, y: i32, r: Rune) void {
    const g = &term.line[idx(y)][idx(x_)];
    const cur = clusterrunes(g.ext);
    if (cur.len >= CLUSTER_RUNES_MAX) return;
    var buf: [CLUSTER_RUNES_MAX]Rune = undefined;
    @memcpy(buf[0..cur.len], cur);
    buf[cur.len] = r;
    const id = clusterintern(buf[0 .. cur.len + 1]);
    if (id == 0) return;
    g.ext = id;
    term.dirty[idx(y)] = true;
}

// Whether a cell is drawn as an emoji, in a colour font: regional
// indicators, the emoji blocks, and anything followed by VS16.
pub fn wantscolor(g: Glyph) bool {
    const u = g.u;
    if (between(u, 0x1F1E6, 0x1F1FF) or between(u, 0x1F300, 0x1F64F) or
        between(u, 0x1F680, 0x1F6FF) or between(u, 0x1F900, 0x1FAFF)) return true;
    for (clusterrunes(g.ext)) |r| {
        if (r == 0xFE0F) return true;
    }
    return false;
}

// Encodes every codepoint of a cell; out needs room for
// (1 + CLUSTER_RUNES_MAX) * UTF_SIZ bytes.
pub fn glyphutf8(g: Glyph, out: [*]u8) usize {
    var n = utf8encode(g.u, out);
    for (clusterrunes(g.ext)) |r| n += utf8encode(r, out + n);
    return n;
}

pub const Line = [*]Glyph;

pub const Arg = union {
    i: i32,
    ui: u32,
    f: f32,
    v: [*:null]const ?[*:0]const u8,
};

pub const ArgFn = *const fn (*const Arg) void;

pub const MouseKey = struct {
    b: u32,
    mask: u32,
    func: ArgFn,
    arg: Arg,
};

pub inline fn between(v: anytype, a: anytype, b: anytype) bool {
    return a <= v and v <= b;
}

pub inline fn limit(v: anytype, a: @TypeOf(v), b: @TypeOf(v)) @TypeOf(v) {
    return if (v < a) a else if (v > b) b else v;
}

pub inline fn divceil(n: i32, dd: i32) i32 {
    return @divTrunc(n + (dd - 1), dd);
}

pub fn attrcmp(a: Glyph, b: Glyph) bool {
    const m: u16 = ~(ATTR_WRAP | ATTR_LIGA);
    return (a.mode & m) != (b.mode & m) or a.fg != b.fg or a.bg != b.bg;
}

pub fn timediff(t1: c.struct_timespec, t2: c.struct_timespec) f64 {
    return @as(f64, @floatFromInt(t1.tv_sec - t2.tv_sec)) * 1000.0 +
        @as(f64, @floatFromInt(t1.tv_nsec - t2.tv_nsec)) / 1e6;
}

pub inline fn truecolor(r: u32, g: u32, b: u32) u32 {
    return 1 << 24 | r << 16 | g << 8 | b;
}

pub inline fn isTruecol(v: u32) bool {
    return (v & (1 << 24)) != 0;
}

pub fn errno() c_int {
    return c.__errno_location().*;
}

pub fn strerr() []const u8 {
    return std.mem.span(c.strerror(errno()));
}

pub fn die(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print(fmt, args);
    c.exit(1);
}

pub fn fmtZ(buf: []u8, comptime fmt: []const u8, args: anytype) [:0]u8 {
    const s = std.fmt.bufPrint(buf[0 .. buf.len - 1], fmt, args) catch buf[0 .. buf.len - 1];
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

pub fn xmalloc(comptime T: type, n: usize) [*]T {
    const p = c.malloc(n * @sizeOf(T)) orelse die("malloc: {s}\n", .{strerr()});
    return @ptrCast(@alignCast(p));
}

pub fn xrealloc(comptime T: type, old: ?[*]T, n: usize) [*]T {
    const p = c.realloc(@ptrCast(old), n * @sizeOf(T)) orelse die("realloc: {s}\n", .{strerr()});
    return @ptrCast(@alignCast(p));
}

pub fn xstrdup(s: [*:0]const u8) [*:0]u8 {
    const p = c.strdup(s);
    if (p == null) die("strdup: {s}\n", .{strerr()});
    return @ptrCast(p);
}

inline fn idx(i: i32) usize {
    return @intCast(i);
}

const UTF_INVALID: Rune = 0xFFFD;
pub const UTF_SIZ = 4;
const ESC_BUF_SIZ = 128 * UTF_SIZ;
const ESC_ARG_SIZ = 16;
const STR_BUF_SIZ = ESC_BUF_SIZ;
// OSC 52 clipboard payloads and OSC 8 links can be far larger than
// STR_BUF_SIZ; the buffer grows on demand up to this cap.
const STR_BUF_MAX = 16 << 20;
const STR_ARG_SIZ = ESC_ARG_SIZ;
pub const HISTSIZE = 2000;

const ISO14755CMD = "dmenu -w \"$WINDOWID\" -p codepoint: </dev/null";

const MODE_WRAP: u32 = 1 << 0;
const MODE_INSERT: u32 = 1 << 1;
const MODE_ALTSCREEN: u32 = 1 << 2;
const MODE_CRLF: u32 = 1 << 3;
const MODE_ECHO: u32 = 1 << 4;
const MODE_PRINT: u32 = 1 << 5;
const MODE_UTF8: u32 = 1 << 6;
const MODE_SIXEL: u32 = 1 << 7;

const CURSOR_SAVE = 0;
const CURSOR_LOAD = 1;

const CURSOR_DEFAULT: u8 = 0;
const CURSOR_WRAPNEXT: u8 = 1;
const CURSOR_ORIGIN: u8 = 2;

const CS_GRAPHIC0: u8 = 0;
const CS_USA: u8 = 3;

const ESC_START: u32 = 1;
const ESC_CSI: u32 = 2;
const ESC_STR: u32 = 4;
const ESC_ALTCHARSET: u32 = 8;
const ESC_STR_END: u32 = 16;
const ESC_TEST: u32 = 32;
const ESC_UTF8: u32 = 64;
const ESC_DCS: u32 = 128;

const TCursor = struct {
    attr: Glyph = .{},
    x: i32 = 0,
    y: i32 = 0,
    state: u8 = 0,
};

const Point = struct { x: i32 = 0, y: i32 = 0 };

const Selection = struct {
    mode: i32 = 0,
    type: i32 = 0,
    snap: i32 = 0,
    nb: Point = .{},
    ne: Point = .{},
    ob: Point = .{},
    oe: Point = .{},
    alt: bool = false,
};

const Term = struct {
    row: i32 = 0,
    col: i32 = 0,
    maxcol: i32 = 0,
    line: [*]Line = undefined,
    alt: [*]Line = undefined,
    hist: [HISTSIZE]?Line = @splat(null),
    blank_hist: ?Line = null,
    histi: i32 = 0,
    scr: i32 = 0,
    dirty: [*]bool = undefined,
    c: TCursor = .{},
    ocx: i32 = 0,
    ocy: i32 = 0,
    top: i32 = 0,
    bot: i32 = 0,
    mode: u32 = 0,
    esc: u32 = 0,
    trantbl: [4]u8 = .{ 0, 0, 0, 0 },
    charset: i32 = 0,
    icharset: i32 = 0,
    tabs: [*]bool = undefined,
    last_ximspot_update: c.struct_timespec = .{},
    last_xim_x: i32 = -1,
    last_xim_y: i32 = -1,
    has_blink: bool = false,
    kittykeys: [2]KittyKeys = .{ .{}, .{} },
};

/// Kitty keyboard protocol flags; each screen has its own stack.
const KittyKeys = struct {
    const supported = 1; // disambiguate escape codes

    stack: [16]u8 = @splat(0),
    top: usize = 0,

    fn push(k: *KittyKeys, flags: u32) void {
        if (k.top + 1 == k.stack.len) {
            std.mem.copyForwards(u8, k.stack[0 .. k.stack.len - 1], k.stack[1..]);
        } else {
            k.top += 1;
        }
        k.stack[k.top] = @intCast(flags & supported);
    }

    fn pop(k: *KittyKeys, n: u32) void {
        if (n > k.top) k.* = .{} else k.top -= n;
    }

    fn set(k: *KittyKeys, flags: u32, how: u32) bool {
        const f: u8 = @intCast(flags & supported);
        const cur = &k.stack[k.top];
        switch (how) {
            1 => cur.* = f,
            2 => cur.* |= f,
            3 => cur.* &= ~f,
            else => return false,
        }
        return true;
    }
};

const CSIEscape = struct {
    buf: [ESC_BUF_SIZ]u8 = undefined,
    len: usize = 0,
    priv: bool = false,
    arg: [ESC_ARG_SIZ]c_int = @splat(0),
    narg: usize = 0,
    mode: [2]u8 = .{ 0, 0 },
};

const STREscape = struct {
    type: u8 = 0,
    buf: []u8 = &.{},
    len: usize = 0,
    args: [STR_ARG_SIZ]?[*:0]u8 = @splat(null),
    narg: usize = 0,
};

var term: Term = .{};
var sel: Selection = .{};
var csiescseq: CSIEscape = .{};
var strescseq: STREscape = .{};
var iofd: c_int = 1;
var cmdfd: c_int = 0;
var pid: c.pid_t = 0;

const utfbyte = [UTF_SIZ + 1]u8{ 0x80, 0, 0xC0, 0xE0, 0xF0 };
const utfmask = [UTF_SIZ + 1]u8{ 0xC0, 0x80, 0xE0, 0xF0, 0xF8 };
const utfmin = [UTF_SIZ + 1]Rune{ 0, 0, 0x80, 0x800, 0x10000 };
const utfmax = [UTF_SIZ + 1]Rune{ 0x10FFFF, 0x7F, 0x7FF, 0xFFFF, 0x10FFFF };

inline fn isSet(flag: u32) bool {
    return (term.mode & flag) != 0;
}

inline fn iscontrolc0(u: Rune) bool {
    return between(u, 0, 0x1f) or u == 0x7f;
}

inline fn iscontrolc1(u: Rune) bool {
    return between(u, 0x80, 0x9f);
}

inline fn iscontrol(u: Rune) bool {
    return iscontrolc0(u) or iscontrolc1(u);
}

fn isdelim(u: Rune) bool {
    if (u == 0) return false;
    for (config.worddelimiters) |dch| {
        if (dch == u) return true;
    }
    return false;
}

inline fn isprint(ch: u8) bool {
    return ch >= 0x20 and ch < 0x7f;
}

fn tline(y: i32) Line {
    if (y < term.scr)
        return term.hist[idx(@mod(y + term.histi - term.scr + HISTSIZE + 1, HISTSIZE))] orelse term.blank_hist.?;
    return term.line[idx(y - term.scr)];
}

fn tlineHist(y: i32) Line {
    if (y <= HISTSIZE - term.row + 2 and y < HISTSIZE)
        return term.hist[idx(y)] orelse term.blank_hist.?;
    return term.line[idx(limit(y - HISTSIZE + term.row - 3, 0, term.row - 1))];
}

fn xwrite(fd: c_int, s: []const u8) isize {
    var rest = s;
    while (rest.len > 0) {
        const r = c.write(fd, rest.ptr, rest.len);
        if (r < 0) return r;
        rest = rest[@intCast(r)..];
    }
    return @intCast(s.len);
}

fn utf8decode(s: []const u8, u: *Rune) usize {
    if (s.len == 0) {
        u.* = UTF_INVALID;
        return 0;
    }
    if (s[0] < 0x80) {
        u.* = s[0];
        return 1;
    }
    u.* = UTF_INVALID;
    var len: usize = 0;
    var udecoded = utf8decodebyte(s[0], &len);
    if (!between(len, 1, UTF_SIZ)) return 1;
    var i: usize = 1;
    var j: usize = 1;
    while (i < s.len and j < len) : ({
        i += 1;
        j += 1;
    }) {
        var t: usize = 0;
        udecoded = (udecoded << 6) | utf8decodebyte(s[i], &t);
        if (t != 0) return j;
    }
    if (j < len) return 0;
    u.* = udecoded;
    _ = utf8validate(u, len);
    return len;
}

fn utf8decodebyte(ch: u8, i: *usize) Rune {
    i.* = 0;
    while (i.* < utfmask.len) : (i.* += 1) {
        if ((ch & utfmask[i.*]) == utfbyte[i.*])
            return ch & ~utfmask[i.*];
    }
    return 0;
}

pub fn utf8encode(u_in: Rune, buf: [*]u8) usize {
    var u = u_in;
    const len = utf8validate(&u, 0);
    if (len > UTF_SIZ) return 0;
    var i = len - 1;
    while (i != 0) : (i -= 1) {
        buf[i] = utf8encodebyte(u, 0);
        u >>= 6;
    }
    buf[0] = utf8encodebyte(u, len);
    return len;
}

fn utf8encodebyte(u: Rune, i: usize) u8 {
    return @truncate(@as(Rune, utfbyte[i]) | (u & ~@as(Rune, utfmask[i])));
}

fn utf8validate(u: *Rune, i: usize) usize {
    if (!between(u.*, utfmin[i], utfmax[i]) or between(u.*, 0xD800, 0xDFFF))
        u.* = UTF_INVALID;
    var j: usize = 1;
    while (u.* > utfmax[j]) j += 1;
    return j;
}

const base64_digits: [256]i8 = blk: {
    var t: [256]i8 = @splat(0);
    for ('A'..'Z' + 1, 0..) |ch, v| t[ch] = v;
    for ('a'..'z' + 1, 26..) |ch, v| t[ch] = v;
    for ('0'..'9' + 1, 52..) |ch, v| t[ch] = v;
    t['+'] = 62;
    t['/'] = 63;
    t['='] = -1;
    break :blk t;
};

fn base64dec_getc(src: *[*:0]const u8) u8 {
    while (src.*[0] != 0 and !isprint(src.*[0])) src.* += 1;
    if (src.*[0] == 0) return '=';
    const ch = src.*[0];
    src.* += 1;
    return ch;
}

fn base64dec(src_in: [*:0]const u8) [*:0]u8 {
    var src = src_in;
    var in_len = std.mem.len(src);
    if (in_len % 4 != 0) in_len += 4 - (in_len % 4);
    const result = xmalloc(u8, in_len / 4 * 3 + 1);
    var dst: usize = 0;
    while (src[0] != 0) {
        const a: i32 = base64_digits[base64dec_getc(&src)];
        const b: i32 = base64_digits[base64dec_getc(&src)];
        const cc: i32 = base64_digits[base64dec_getc(&src)];
        const dd: i32 = base64_digits[base64dec_getc(&src)];

        if (a == -1 or b == -1) break;

        result[dst] = @truncate(@as(u32, @bitCast((a << 2) | ((b & 0x30) >> 4))));
        dst += 1;
        if (cc == -1) break;
        result[dst] = @truncate(@as(u32, @bitCast(((b & 0x0f) << 4) | ((cc & 0x3c) >> 2))));
        dst += 1;
        if (dd == -1) break;
        result[dst] = @truncate(@as(u32, @bitCast(((cc & 0x03) << 6) | dd)));
        dst += 1;
    }
    result[dst] = 0;
    return @ptrCast(result);
}

pub fn selinit() void {
    sel.mode = SEL_IDLE;
    sel.snap = 0;
    sel.ob.x = -1;
}

fn tlinelen(y: i32) i32 {
    var i = term.col;
    const l = tline(y);
    if ((l[idx(i - 1)].mode & ATTR_WRAP) != 0) return i;
    while (i > 0 and l[idx(i - 1)].u == ' ') i -= 1;
    return i;
}

fn tlinehistlen(y: i32) i32 {
    var i = term.col;
    const l = tlineHist(y);
    if ((l[idx(i - 1)].mode & ATTR_WRAP) != 0) return i;
    while (i > 0 and l[idx(i - 1)].u == ' ') i -= 1;
    return i;
}

pub fn selstart(col: i32, row: i32, snap: i32) void {
    selclear();
    sel.mode = SEL_EMPTY;
    sel.type = SEL_REGULAR;
    sel.alt = isSet(MODE_ALTSCREEN);
    sel.snap = snap;
    sel.ob.x = col;
    sel.oe.x = col;
    sel.ob.y = row;
    sel.oe.y = row;
    selnormalize();

    if (sel.snap != 0) sel.mode = SEL_READY;
    tsetdirt(sel.nb.y, sel.ne.y);
}

pub fn selextend(col: i32, row: i32, typ: i32, done: bool) void {
    if (sel.mode == SEL_IDLE) return;
    if (done and sel.mode == SEL_EMPTY) {
        selclear();
        return;
    }

    const oldey = sel.oe.y;
    const oldex = sel.oe.x;
    const oldsby = sel.nb.y;
    const oldsey = sel.ne.y;
    const oldtype = sel.type;

    sel.oe.x = col;
    sel.oe.y = row;
    selnormalize();
    sel.type = typ;

    if (oldey != sel.oe.y or oldex != sel.oe.x or oldtype != sel.type or sel.mode == SEL_EMPTY)
        tsetdirt(@min(sel.nb.y, oldsby), @max(sel.ne.y, oldsey));

    sel.mode = if (done) SEL_IDLE else SEL_READY;
}

fn selnormalize() void {
    if (sel.type == SEL_REGULAR and sel.ob.y != sel.oe.y) {
        sel.nb.x = if (sel.ob.y < sel.oe.y) sel.ob.x else sel.oe.x;
        sel.ne.x = if (sel.ob.y < sel.oe.y) sel.oe.x else sel.ob.x;
    } else {
        sel.nb.x = @min(sel.ob.x, sel.oe.x);
        sel.ne.x = @max(sel.ob.x, sel.oe.x);
    }
    sel.nb.y = @min(sel.ob.y, sel.oe.y);
    sel.ne.y = @max(sel.ob.y, sel.oe.y);

    selsnap(&sel.nb.x, &sel.nb.y, -1);
    selsnap(&sel.ne.x, &sel.ne.y, 1);

    if (sel.type == SEL_RECTANGULAR) return;
    const i = tlinelen(sel.nb.y);
    if (i < sel.nb.x) sel.nb.x = i;
    if (tlinelen(sel.ne.y) <= sel.ne.x) sel.ne.x = term.col - 1;
}

pub fn selected(px: i32, py: i32) bool {
    if (sel.mode == SEL_EMPTY or sel.ob.x == -1 or sel.alt != isSet(MODE_ALTSCREEN))
        return false;

    if (sel.type == SEL_RECTANGULAR)
        return between(py, sel.nb.y, sel.ne.y) and between(px, sel.nb.x, sel.ne.x);

    return between(py, sel.nb.y, sel.ne.y) and
        (py != sel.nb.y or px >= sel.nb.x) and
        (py != sel.ne.y or px <= sel.ne.x);
}

fn selsnap(px: *i32, py: *i32, direction: i32) void {
    switch (sel.snap) {
        SNAP_WORD => {
            var prevgp = &tline(py.*)[idx(px.*)];
            var prevdelim = isdelim(prevgp.u);
            while (true) {
                var newx = px.* + direction;
                var newy = py.*;
                if (!between(newx, 0, term.col - 1)) {
                    newy += direction;
                    newx = @mod(newx + term.col, term.col);
                    if (!between(newy, 0, term.row - 1)) break;

                    var xt: i32 = undefined;
                    var yt: i32 = undefined;
                    if (direction > 0) {
                        yt = py.*;
                        xt = px.*;
                    } else {
                        yt = newy;
                        xt = newx;
                    }
                    if ((tline(yt)[idx(xt)].mode & ATTR_WRAP) == 0) break;
                }

                if (newx >= tlinelen(newy)) break;

                const gp = &tline(newy)[idx(newx)];
                const delim = isdelim(gp.u);
                if ((gp.mode & ATTR_WDUMMY) == 0 and (delim != prevdelim or (delim and gp.u != prevgp.u)))
                    break;

                px.* = newx;
                py.* = newy;
                prevgp = gp;
                prevdelim = delim;
            }
        },
        SNAP_LINE => {
            px.* = if (direction < 0) 0 else term.col - 1;
            if (direction < 0) {
                while (py.* > 0) : (py.* += direction) {
                    if ((tline(py.* - 1)[idx(term.col - 1)].mode & ATTR_WRAP) == 0) break;
                }
            } else if (direction > 0) {
                while (py.* < term.row - 1) : (py.* += direction) {
                    if ((tline(py.*)[idx(term.col - 1)].mode & ATTR_WRAP) == 0) break;
                }
            }
        },
        else => {},
    }
}

pub fn getsel() ?[*:0]u8 {
    if (sel.ob.x == -1) return null;

    var bufsize = idx((term.col + 1) * (sel.ne.y - sel.nb.y + 1) * UTF_SIZ);
    var yy = sel.nb.y;
    while (yy <= sel.ne.y) : (yy += 1) {
        for (tline(yy)[0..idx(term.col)]) |g| bufsize += clusterrunes(g.ext).len * UTF_SIZ;
    }
    const str = xmalloc(u8, bufsize + 1);
    var ptr: usize = 0;

    var y = sel.nb.y;
    while (y <= sel.ne.y) : (y += 1) {
        const linelen = tlinelen(y);
        if (linelen == 0) {
            str[ptr] = '\n';
            ptr += 1;
            continue;
        }

        const l = tline(y);
        var gp: i32 = undefined;
        var lastx: i32 = undefined;
        if (sel.type == SEL_RECTANGULAR) {
            gp = sel.nb.x;
            lastx = sel.ne.x;
        } else {
            gp = if (sel.nb.y == y) sel.nb.x else 0;
            lastx = if (sel.ne.y == y) sel.ne.x else term.col - 1;
        }
        var last = @min(lastx, linelen - 1);
        while (last >= gp and l[idx(last)].u == ' ') last -= 1;

        while (gp <= last) : (gp += 1) {
            if ((l[idx(gp)].mode & ATTR_WDUMMY) != 0) continue;
            ptr += glyphutf8(l[idx(gp)], str + ptr);
        }

        const lastwrap = last >= 0 and (l[idx(last)].mode & ATTR_WRAP) != 0;
        if ((y < sel.ne.y or lastx >= linelen) and !lastwrap) {
            str[ptr] = '\n';
            ptr += 1;
        }
    }
    str[ptr] = 0;
    return @ptrCast(str);
}

pub fn selclear() void {
    if (sel.ob.x == -1) return;
    sel.mode = SEL_IDLE;
    sel.ob.x = -1;
    tsetdirt(sel.nb.y, sel.ne.y);
}

fn setSignal(sig: c_int, handler: c.__sighandler_t) c.__sighandler_t {
    return c.signal(sig, handler);
}

fn execsh(cmd: [*:0]const u8, args: ?[*:null]?[*:0]u8) noreturn {
    const env_sh = c.getenv("SHELL");
    const env_home = c.getenv("HOME");
    const env_user = c.getenv("USER");
    const env_logname = c.getenv("LOGNAME");

    var pw_name: ?[*:0]const u8 = env_user orelse env_logname;
    var pw_dir: ?[*:0]const u8 = env_home;
    var pw_shell: ?[*:0]const u8 = env_sh;

    if (pw_name == null or pw_dir == null or pw_shell == null) {
        c.__errno_location().* = 0;
        const pw = c.getpwuid(c.getuid());
        if (pw == null) {
            if (errno() != 0)
                die("getpwuid: {s}\n", .{strerr()})
            else
                die("who are you?\n", .{});
        }
        if (pw_name == null) pw_name = pw.*.pw_name;
        if (pw_dir == null) pw_dir = pw.*.pw_dir;
        if (pw_shell == null and pw.*.pw_shell[0] != 0) pw_shell = pw.*.pw_shell;
    }

    const sh: [*:0]const u8 = pw_shell orelse cmd;

    const prog: [*:0]const u8 = if (args) |a|
        a[0].?
    else if (config.utmp) |u|
        u
    else
        sh;

    var defargs = [_:null]?[*:0]const u8{prog};
    const argv: [*:null]const ?[*:0]const u8 = if (args) |a| @ptrCast(a) else &defargs;

    _ = c.unsetenv("COLUMNS");
    _ = c.unsetenv("LINES");
    _ = c.unsetenv("TERMCAP");
    _ = c.setenv("LOGNAME", env_logname orelse pw_name.?, 1);
    _ = c.setenv("USER", env_user orelse pw_name.?, 1);
    _ = c.setenv("SHELL", sh, 1);
    _ = c.setenv("HOME", pw_dir.?, 1);
    _ = c.setenv("TERM", config.termname, 1);

    _ = setSignal(c.SIGCHLD, c.SIG_DFL);
    _ = setSignal(c.SIGHUP, c.SIG_DFL);
    _ = setSignal(c.SIGINT, c.SIG_DFL);
    _ = setSignal(c.SIGQUIT, c.SIG_DFL);
    _ = setSignal(c.SIGTERM, c.SIG_DFL);
    _ = setSignal(c.SIGALRM, c.SIG_DFL);

    _ = c.execvp(prog, @ptrCast(@constCast(argv)));
    c._exit(1);
}

fn sigchld(_: c_int) callconv(.c) void {
    var stat: c_int = 0;
    const p = c.waitpid(pid, &stat, c.WNOHANG);
    if (p < 0)
        die("waiting for pid {d} failed: {s}\n", .{ pid, strerr() });

    if (pid != p) return;

    const termsig = stat & 0x7f;
    const exitstatus = (stat >> 8) & 0xff;
    if (termsig == 0 and exitstatus != 0)
        die("child exited with status {d}\n", .{exitstatus})
    else if (termsig != 0 and termsig != 0x7f)
        die("child terminated due to signal {d}\n", .{termsig});
    c.exit(0);
}

fn stty(args: ?[*:null]?[*:0]u8) void {
    var cmd: [c._POSIX_ARG_MAX]u8 = undefined;
    const sargs = std.mem.span(config.stty_args);
    if (sargs.len > cmd.len - 1) die("incorrect stty parameters\n", .{});
    @memcpy(cmd[0..sargs.len], sargs);
    var q: usize = sargs.len;
    var siz: usize = cmd.len - sargs.len;
    if (args) |a| {
        var i: usize = 0;
        while (a[i]) |s| : (i += 1) {
            const arg = std.mem.span(s);
            if (arg.len > siz - 1) die("stty parameter length too long\n", .{});
            cmd[q] = ' ';
            q += 1;
            @memcpy(cmd[q .. q + arg.len], arg);
            q += arg.len;
            siz -= arg.len + 1;
        }
    }
    cmd[q] = 0;
    if (c.system(&cmd) != 0) c.perror("Couldn't call stty");
}

pub fn ttynew(line: ?[*:0]const u8, cmd: [*:0]const u8, out: ?[*:0]const u8, args: ?[*:null]?[*:0]u8) c_int {
    if (out) |o| {
        term.mode |= MODE_PRINT;
        iofd = if (c.strcmp(o, "-") == 0) 1 else c.open(o, c.O_WRONLY | c.O_CREAT, @as(c_uint, 0o666));
        if (iofd < 0)
            std.debug.print("Error opening {s}:{s}\n", .{ std.mem.span(o), strerr() });
    }

    if (line) |l| {
        cmdfd = c.open(l, c.O_RDWR);
        if (cmdfd < 0)
            die("open line '{s}' failed: {s}\n", .{ std.mem.span(l), strerr() });
        _ = c.dup2(cmdfd, 0);
        stty(args);
        return cmdfd;
    }

    var m: c_int = 0;
    var s: c_int = 0;
    if (c.openpty(&m, &s, null, null, null) < 0)
        die("openpty failed: {s}\n", .{strerr()});

    pid = c.fork();
    switch (pid) {
        -1 => die("fork failed: {s}\n", .{strerr()}),
        0 => {
            _ = c.close(iofd);
            _ = c.close(m);
            _ = c.setsid();
            _ = c.dup2(s, 0);
            _ = c.dup2(s, 1);
            _ = c.dup2(s, 2);
            if (c.ioctl(s, c.TIOCSCTTY, @as(?*anyopaque, null)) < 0)
                die("ioctl TIOCSCTTY failed: {s}\n", .{strerr()});
            if (s > 2) _ = c.close(s);
            execsh(cmd, args);
        },
        else => {
            _ = c.close(s);
            cmdfd = m;
            _ = setSignal(c.SIGCHLD, &sigchld);
        },
    }
    return cmdfd;
}

var ttybuf: [65536]u8 = undefined;
var ttybuflen: usize = 0;

pub fn ttyread() usize {
    const ret = c.read(cmdfd, ttybuf[ttybuflen..].ptr, ttybuf.len - ttybuflen);
    if (ret < 0) die("couldn't read from shell: {s}\n", .{strerr()});
    ttybuflen += @intCast(ret);

    const written = twrite(ttybuf[0..ttybuflen], false);
    ttybuflen -= written;
    if (ttybuflen > 0)
        std.mem.copyForwards(u8, ttybuf[0..ttybuflen], ttybuf[written .. written + ttybuflen]);

    return @intCast(ret);
}

pub fn ttywrite(s: []const u8, may_echo: bool) void {
    const arg = Arg{ .i = term.scr };
    kscrolldown(&arg);

    if (may_echo and isSet(MODE_ECHO)) _ = twrite(s, true);

    if (!isSet(MODE_CRLF)) {
        ttywriteraw(s);
        return;
    }

    var rest = s;
    while (rest.len > 0) {
        var next: usize = undefined;
        if (rest[0] == '\r') {
            next = 1;
            ttywriteraw("\r\n");
        } else {
            next = 0;
            while (next < rest.len and rest[next] != '\r') next += 1;
            ttywriteraw(rest[0..next]);
        }
        rest = rest[next..];
    }
}

pub fn fdZero(set: *c.fd_set) void {
    set.* = std.mem.zeroes(c.fd_set);
}

pub fn fdSet(fd: c_int, set: *c.fd_set) void {
    const bits: [*]usize = @ptrCast(&set.fds_bits);
    const n = @bitSizeOf(usize);
    bits[idx(@divTrunc(fd, n))] |= @as(usize, 1) << @intCast(@mod(fd, n));
}

pub fn fdIsSet(fd: c_int, set: *const c.fd_set) bool {
    const bits: [*]const usize = @ptrCast(&set.fds_bits);
    const n = @bitSizeOf(usize);
    return (bits[idx(@divTrunc(fd, n))] & (@as(usize, 1) << @intCast(@mod(fd, n)))) != 0;
}

fn ttywriteraw(s: []const u8) void {
    var wfd: c.fd_set = undefined;
    var rfd: c.fd_set = undefined;
    var lim: usize = 256;
    var rest = s;

    while (rest.len > 0) {
        fdZero(&wfd);
        fdZero(&rfd);
        fdSet(cmdfd, &wfd);
        fdSet(cmdfd, &rfd);

        if (c.pselect(cmdfd + 1, &rfd, &wfd, null, null, null) < 0) {
            if (errno() == c.EINTR) continue;
            die("select failed: {s}\n", .{strerr()});
        }
        if (fdIsSet(cmdfd, &wfd)) {
            const r = c.write(cmdfd, rest.ptr, @min(rest.len, lim));
            if (r < 0) die("write error on tty: {s}\n", .{strerr()});
            const ru: usize = @intCast(r);
            if (ru < rest.len) {
                if (rest.len < lim) lim = ttyread();
                rest = rest[ru..];
            } else {
                break;
            }
        }
        if (fdIsSet(cmdfd, &rfd)) lim = ttyread();
    }
}

pub fn ttyresize(tw: i32, th: i32) void {
    var w = c.struct_winsize{
        .ws_row = @intCast(term.row),
        .ws_col = @intCast(term.col),
        .ws_xpixel = @intCast(tw),
        .ws_ypixel = @intCast(th),
    };
    if (c.ioctl(cmdfd, c.TIOCSWINSZ, &w) < 0)
        std.debug.print("Couldn't set window size: {s}\n", .{strerr()});
}

pub fn ttyhangup() void {
    _ = setSignal(c.SIGCHLD, c.SIG_IGN);
    _ = c.kill(pid, c.SIGHUP);
    die("tty was hung up\n", .{});
}

pub fn tattrset(attr: u16) bool {
    if (attr == ATTR_BLINK and !term.has_blink) return false;
    var i: i32 = 0;
    while (i < term.row) : (i += 1) {
        var j: i32 = 0;
        while (j < term.col) : (j += 1) {
            if ((term.line[idx(i)][idx(j)].mode & attr) != 0) return true;
        }
    }
    if (attr == ATTR_BLINK) term.has_blink = false;
    return false;
}

fn tsetdirt(top_in: i32, bot_in: i32) void {
    const top = limit(top_in, 0, term.row - 1);
    const bot = limit(bot_in, 0, term.row - 1);
    if (top <= bot) @memset(term.dirty[idx(top) .. idx(bot) + 1], true);
}

pub fn tsetdirtattr(attr: u16) void {
    var i: i32 = 0;
    while (i < term.row - 1) : (i += 1) {
        var j: i32 = 0;
        while (j < term.col - 1) : (j += 1) {
            if ((term.line[idx(i)][idx(j)].mode & attr) != 0) {
                tsetdirt(i, i);
                break;
            }
        }
    }
}

fn tfulldirt() void {
    tsetdirt(0, term.row - 1);
}

var saved_cursors: [2]TCursor = .{ .{}, .{} };

fn tcursor(mode: i32) void {
    const alt: usize = if (isSet(MODE_ALTSCREEN)) 1 else 0;
    if (mode == CURSOR_SAVE) {
        saved_cursors[alt] = term.c;
    } else if (mode == CURSOR_LOAD) {
        term.c = saved_cursors[alt];
        tmoveto(saved_cursors[alt].x, saved_cursors[alt].y);
    }
}

fn treset() void {
    deleteallimages();
    term.c = .{
        .attr = .{ .mode = ATTR_NULL, .fg = config.defaultfg, .bg = config.defaultbg },
        .x = 0,
        .y = 0,
        .state = CURSOR_DEFAULT,
    };

    @memset(term.tabs[0..idx(term.col)], false);
    if (config.tabspaces > 0) {
        var i: i32 = @intCast(config.tabspaces);
        while (i < term.col) : (i += @intCast(config.tabspaces)) term.tabs[idx(i)] = true;
    }
    term.top = 0;
    term.bot = term.row - 1;
    term.mode = MODE_WRAP | MODE_UTF8;
    @memset(&term.trantbl, CS_USA);
    term.charset = 0;
    term.has_blink = false;
    term.kittykeys = .{ .{}, .{} };

    for (0..2) |_| {
        tmoveto(0, 0);
        tcursor(CURSOR_SAVE);
        tclearregion(0, 0, term.col - 1, term.row - 1);
        tswapscreen();
    }
}

pub fn tnew(col: i32, row: i32) void {
    term = .{ .c = .{ .attr = .{ .fg = config.defaultfg, .bg = config.defaultbg } } };
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &term.last_ximspot_update);
    tresize(col, row);
    treset();
}

fn kittykeys() *KittyKeys {
    return &term.kittykeys[if (isSet(MODE_ALTSCREEN)) 1 else 0];
}

pub fn kittykeyflags() u8 {
    const k = kittykeys();
    return k.stack[k.top];
}

/// CSI > flags u, CSI < count u and CSI = flags ; mode u
fn kittykeyscsi() bool {
    const e = &csiescseq;
    if (e.len < 2 or e.buf[e.len - 1] != 'u') return false;
    var args = [_]?u32{ null, null };
    var it = std.mem.splitScalar(u8, e.buf[1 .. e.len - 1], ';');
    var i: usize = 0;
    while (it.next()) |s| : (i += 1) {
        if (i == args.len) return false;
        if (s.len > 0) args[i] = std.fmt.parseUnsigned(u32, s, 10) catch return false;
    }
    switch (e.buf[0]) {
        '>' => kittykeys().push(args[0] orelse 0),
        '<' => kittykeys().pop(@max(args[0] orelse 1, 1)),
        '=' => return kittykeys().set(args[0] orelse 0, args[1] orelse 1),
        else => return false,
    }
    return true;
}

pub fn tisaltscr() bool {
    return isSet(MODE_ALTSCREEN);
}

fn tswapscreen() void {
    const tmp = term.line;
    term.line = term.alt;
    term.alt = tmp;
    term.mode ^= MODE_ALTSCREEN;
    tfulldirt();
}

pub fn newterm(_: *const Arg) void {
    switch (c.fork()) {
        -1 => die("fork failed: {s}\n", .{strerr()}),
        0 => {
            if (getcwd_by_pid(pid)) |cwd| _ = c.chdir(cwd);
            const argv = [_:null]?[*:0]const u8{"flint"};
            _ = c.execvp("flint", @ptrCast(@constCast(&argv)));
        },
        else => {},
    }
}

fn getcwd_by_pid(p: c.pid_t) ?[*:0]u8 {
    var buf: [32]u8 = undefined;
    const path = fmtZ(&buf, "/proc/{d}/cwd", .{p});
    return @ptrCast(c.realpath(path.ptr, null));
}

pub fn kscrolldown(a: *const Arg) void {
    var n = a.i;
    if (n < 0) n = term.row + n;
    if (n > term.scr) n = term.scr;

    if (term.scr > 0) {
        term.scr -= n;
        selscroll(0, -n);
        tfulldirt();
    }
    smoothreset();
}

pub fn kscrollup(a: *const Arg) void {
    var n = a.i;
    if (n < 0) n = term.row + n;

    if (term.scr <= HISTSIZE - n) {
        term.scr += n;
        selscroll(0, n);
        tfulldirt();
    }
    smoothreset();
}

pub fn wheelup(a: *const Arg) void {
    if (!config.smoothscroll) return kscrollup(a);
    smoothscroll(@as(f64, @floatFromInt(a.i)) * cellh(), true);
}

pub fn wheeldown(a: *const Arg) void {
    if (!config.smoothscroll) return kscrolldown(a);
    smoothscroll(-@as(f64, @floatFromInt(a.i)) * cellh(), true);
}

var scrollpx: i32 = 0;
var smooth_pos: f64 = 0;
var smooth_target: f64 = 0;
var smooth_anim = false;
var smooth_last: c.struct_timespec = .{};

pub fn scrolloffset() i32 {
    return scrollpx;
}

fn cellh() f64 {
    return @floatFromInt(@max(1, x.xcellsize().h));
}

fn smoothsync() void {
    smooth_pos = @as(f64, @floatFromInt(term.scr)) * cellh() + @as(f64, @floatFromInt(scrollpx));
    smooth_target = smooth_pos;
    smooth_anim = false;
}

fn smoothreset() void {
    if (scrollpx != 0) {
        scrollpx = 0;
        tfulldirt();
    }
    smoothsync();
}

fn smoothapply() void {
    const ch = cellh();
    var lines: i32 = @intFromFloat(@floor(smooth_pos / ch));
    var px: i32 = @intFromFloat(@round(smooth_pos - @as(f64, @floatFromInt(lines)) * ch));
    if (px >= @as(i32, @intFromFloat(ch))) {
        lines += 1;
        px = 0;
    }
    if (lines != term.scr) {
        selscroll(0, lines - term.scr);
        term.scr = lines;
        tfulldirt();
    }
    if (px != scrollpx) {
        scrollpx = px;
        tfulldirt();
    }
}

pub fn smoothscroll(dpx: f64, animate: bool) void {
    const maxpx = @as(f64, HISTSIZE - 1) * cellh();
    smooth_target = std.math.clamp(smooth_target + dpx, 0, maxpx);
    if (!animate) {
        smooth_pos = smooth_target;
        smooth_anim = false;
        smoothapply();
    } else if (!smooth_anim) {
        smooth_anim = true;
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &smooth_last);
    }
}

pub fn smoothsettle() void {
    const ch = cellh();
    smooth_target = @round(smooth_target / ch) * ch;
    if (smooth_target != smooth_pos and !smooth_anim) {
        smooth_anim = true;
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &smooth_last);
    }
}

pub fn smoothactive() bool {
    return smooth_anim;
}

pub fn smoothstep() bool {
    if (!smooth_anim) return false;
    var now: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now);
    const dt = @max(timediff(now, smooth_last), 0);
    smooth_last = now;
    smooth_pos += (smooth_target - smooth_pos) * (1 - @exp(-dt / 35.0));
    if (@abs(smooth_target - smooth_pos) < 0.5) {
        smooth_pos = smooth_target;
        smooth_anim = false;
    }
    smoothapply();
    return true;
}

fn swapLines(a: *Line, b: *Line) void {
    const tmp = a.*;
    a.* = b.*;
    b.* = tmp;
}

fn swapHistLine(h: *?Line, l: *Line) void {
    if (h.*) |hl| {
        h.* = l.*;
        l.* = hl;
    } else {
        h.* = l.*;
        l.* = xmalloc(Glyph, idx(term.maxcol));
    }
}

fn tscrolldown(orig: i32, n_in: i32, copyhist: bool) void {
    const n = limit(n_in, 0, term.bot - orig + 1);
    if (n <= 0) return;

    if (copyhist) {
        term.histi = @mod(term.histi - 1 + HISTSIZE, HISTSIZE);
        swapHistLine(&term.hist[idx(term.histi)], &term.line[idx(term.bot)]);
    }

    tsetdirt(orig, term.bot - n);
    tclearregion(0, term.bot - n + 1, term.col - 1, term.bot);

    if (n == 1) {
        const bot_line = term.line[idx(term.bot)];
        if (term.bot > orig) {
            std.mem.copyBackwards(Line, term.line[idx(orig + 1) .. idx(term.bot) + 1], term.line[idx(orig)..idx(term.bot)]);
        }
        term.line[idx(orig)] = bot_line;
    } else {
        var i = term.bot;
        while (i >= orig + n) : (i -= 1)
            swapLines(&term.line[idx(i)], &term.line[idx(i - n)]);
    }

    selscroll(orig, n);
    scrollimages(orig, n, false);
}

fn tscrollup(orig: i32, n_in: i32, copyhist: bool) void {
    const n = limit(n_in, 0, term.bot - orig + 1);
    if (n <= 0) return;

    if (copyhist) {
        term.histi = @mod(term.histi + 1, HISTSIZE);
        swapHistLine(&term.hist[idx(term.histi)], &term.line[idx(orig)]);
    }

    if (term.scr > 0 and term.scr < HISTSIZE) {
        term.scr = @min(term.scr + n, HISTSIZE - 1);
        smoothsync();
    }

    tclearregion(0, orig, term.col - 1, orig + n - 1);
    tsetdirt(orig + n, term.bot);

    if (n == 1) {
        const top_line = term.line[idx(orig)];
        if (term.bot > orig) {
            std.mem.copyForwards(Line, term.line[idx(orig)..idx(term.bot)], term.line[idx(orig + 1) .. idx(term.bot) + 1]);
        }
        term.line[idx(term.bot)] = top_line;
    } else {
        var i = orig;
        while (i <= term.bot - n) : (i += 1)
            swapLines(&term.line[idx(i)], &term.line[idx(i + n)]);
    }

    selscroll(orig, -n);
    scrollimages(orig, -n, copyhist);
}

fn selscroll(orig: i32, n: i32) void {
    if (sel.ob.x == -1) return;

    if (between(sel.ob.y, orig, term.bot) or between(sel.oe.y, orig, term.bot)) {
        sel.ob.y += n;
        if (sel.ob.y > term.bot) {
            selclear();
            return;
        }
        sel.oe.y += n;
        if (sel.oe.y < term.top) {
            selclear();
            return;
        }
        if (sel.type == SEL_RECTANGULAR) {
            if (sel.ob.y < term.top) sel.ob.y = term.top;
            if (sel.oe.y > term.bot) sel.oe.y = term.bot;
        } else {
            if (sel.ob.y < term.top) {
                sel.ob.y = term.top;
                sel.ob.x = 0;
            }
            if (sel.oe.y > term.bot) {
                sel.oe.y = term.bot;
                sel.oe.x = term.col;
            }
        }
        selnormalize();
    }
}

fn tnewline(first_col: bool) void {
    var y = term.c.y;
    if (y == term.bot) {
        tscrollup(term.top, 1, true);
    } else {
        y += 1;
    }
    tmoveto(if (first_col) 0 else term.c.x, y);
}

fn csiparse() void {
    const e = &csiescseq;
    var p: usize = 0;

    e.narg = 0;
    if (e.buf[0] == '?') {
        e.priv = true;
        p += 1;
    }

    e.buf[e.len] = 0;
    while (p < e.len) {
        var neg = false;
        var v: i64 = 0;
        if (e.buf[p] == '-') {
            neg = true;
            p += 1;
        } else if (e.buf[p] == '+') {
            p += 1;
        }
        var overflow = false;
        while (p < e.len and e.buf[p] >= '0' and e.buf[p] <= '9') : (p += 1) {
            const d: i64 = e.buf[p] - '0';
            if (v > @divTrunc(std.math.maxInt(i32), 10)) {
                overflow = true;
            } else {
                v = v * 10 + d;
            }
        }
        e.arg[e.narg] = if (overflow) -1 else @truncate(if (neg) -v else v);
        e.narg += 1;
        if (e.buf[p] != ';' or e.narg == ESC_ARG_SIZ) break;
        p += 1;
    }
    e.mode[0] = e.buf[p];
    p += 1;
    e.mode[1] = if (p < e.len) e.buf[p] else 0;
}

fn tmoveato(px: i32, py: i32) void {
    tmoveto(px, py + (if ((term.c.state & CURSOR_ORIGIN) != 0) term.top else 0));
}

fn tmoveto(px: i32, py: i32) void {
    var miny: i32 = undefined;
    var maxy: i32 = undefined;
    if ((term.c.state & CURSOR_ORIGIN) != 0) {
        miny = term.top;
        maxy = term.bot;
    } else {
        miny = 0;
        maxy = term.row - 1;
    }
    term.c.state &= ~CURSOR_WRAPNEXT;
    term.c.x = limit(px, 0, term.col - 1);
    term.c.y = limit(py, miny, maxy);
}

const vt100_0 = [62]?[]const u8{
    "↑",
    "↓",
    "→",
    "←",
    "█",
    "▚",
    "☃",
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    null,
    " ",
    "◆",
    "▒",
    "␉",
    "␌",
    "␍",
    "␊",
    "°",
    "±",
    "␤",
    "␋",
    "┘",
    "┐",
    "┌",
    "└",
    "┼",
    "⎺",
    "⎻",
    "─",
    "⎼",
    "⎽",
    "├",
    "┤",
    "┴",
    "┬",
    "│",
    "≤",
    "≥",
    "π",
    "≠",
    "£",
    "·",
};

fn tsetchar(u_in: Rune, attr: *const Glyph, px: i32, py: i32) void {
    var u = u_in;
    if (term.trantbl[idx(term.charset)] == CS_GRAPHIC0 and between(u, 0x41, 0x7e)) {
        if (vt100_0[u - 0x41]) |s| _ = utf8decode(s, &u);
    }

    const l = term.line[idx(py)];
    const xi = idx(px);
    if ((l[xi].mode & ATTR_WIDE) != 0) {
        if (px + 1 < term.col) {
            l[xi + 1].u = ' ';
            l[xi + 1].ext = 0;
            l[xi + 1].mode &= ~ATTR_WDUMMY;
        }
    } else if ((l[xi].mode & ATTR_WDUMMY) != 0 and px > 0) {
        l[xi - 1].u = ' ';
        l[xi - 1].ext = 0;
        l[xi - 1].mode &= ~ATTR_WIDE;
    }

    term.dirty[idx(py)] = true;
    l[xi] = attr.*;
    l[xi].u = u;
    l[xi].ext = 0;

    if ((attr.mode & ATTR_BLINK) != 0) term.has_blink = true;
    if (boxdraw.isboxdraw(u)) l[xi].mode |= ATTR_BOXDRAW;
}

fn tclearregion(x1_in: i32, y1_in: i32, x2_in: i32, y2_in: i32) void {
    var x1 = x1_in;
    var y1 = y1_in;
    var x2 = x2_in;
    var y2 = y2_in;
    if (x1 > x2) std.mem.swap(i32, &x1, &x2);
    if (y1 > y2) std.mem.swap(i32, &y1, &y2);

    x1 = limit(x1, 0, term.maxcol - 1);
    x2 = limit(x2, 0, term.maxcol - 1);
    y1 = limit(y1, 0, term.row - 1);
    y2 = limit(y2, 0, term.row - 1);

    if (sel.ob.x != -1 and sel.mode != SEL_EMPTY and sel.alt == isSet(MODE_ALTSCREEN)) {
        if (sel.nb.y <= y2 and sel.ne.y >= y1) {
            if (sel.type == SEL_RECTANGULAR) {
                if (sel.nb.x <= x2 and sel.ne.x >= x1) selclear();
            } else {
                const start_after = (y2 < sel.nb.y) or (y2 == sel.nb.y and x2 < sel.nb.x);
                const end_before = (y1 > sel.ne.y) or (y1 == sel.ne.y and x1 > sel.ne.x);
                if (!start_after and !end_before) selclear();
            }
        }
    }

    const blank = Glyph{
        .u = ' ',
        .mode = 0,
        .ext = 0,
        .fg = term.c.attr.fg,
        .bg = term.c.attr.bg,
    };
    const ux1 = idx(x1);
    const ux2 = idx(x2) + 1;
    @memset(term.dirty[idx(y1) .. idx(y2) + 1], true);
    var y = y1;
    while (y <= y2) : (y += 1) {
        @memset(term.line[idx(y)][ux1..ux2], blank);
    }
}

fn tdeletechar(n_in: i32) void {
    const n = limit(n_in, 0, term.col - term.c.x);
    const dst = idx(term.c.x);
    const src = idx(term.c.x + n);
    const size = idx(term.col) - src;
    const l = term.line[idx(term.c.y)];

    std.mem.copyForwards(Glyph, l[dst .. dst + size], l[src .. src + size]);
    tclearregion(term.col - n, term.c.y, term.col - 1, term.c.y);
}

fn tinsertblank(n_in: i32) void {
    const n = limit(n_in, 0, term.col - term.c.x);
    const dst = idx(term.c.x + n);
    const src = idx(term.c.x);
    const size = idx(term.col) - dst;
    const l = term.line[idx(term.c.y)];

    std.mem.copyBackwards(Glyph, l[dst .. dst + size], l[src .. src + size]);
    tclearregion(term.c.x, term.c.y, term.c.x + n - 1, term.c.y);
}

fn tinsertblankline(n: i32) void {
    if (between(term.c.y, term.top, term.bot)) tscrolldown(term.c.y, n, false);
}

fn tdeleteline(n: i32) void {
    if (between(term.c.y, term.top, term.bot)) tscrollup(term.c.y, n, false);
}

fn csiarg(attr: *const [ESC_ARG_SIZ]c_int, i: usize) c_int {
    return if (i < ESC_ARG_SIZ) attr[i] else 0;
}

fn tdefcolor(attr: *const [ESC_ARG_SIZ]c_int, npar: *usize, l: usize) i32 {
    var cidx: i32 = -1;
    switch (csiarg(attr, npar.* + 1)) {
        2 => {
            if (npar.* + 4 >= l) {
                std.debug.print("erresc(38): Incorrect number of parameters ({d})\n", .{npar.*});
            } else {
                const r = csiarg(attr, npar.* + 2);
                const g = csiarg(attr, npar.* + 3);
                const b = csiarg(attr, npar.* + 4);
                npar.* += 4;
                if (!between(r, 0, 255) or !between(g, 0, 255) or !between(b, 0, 255))
                    std.debug.print("erresc: bad rgb color ({d},{d},{d})\n", .{ @as(u32, @bitCast(r)), @as(u32, @bitCast(g)), @as(u32, @bitCast(b)) })
                else
                    cidx = @intCast(truecolor(@intCast(r), @intCast(g), @intCast(b)));
            }
        },
        5 => {
            if (npar.* + 2 >= l) {
                std.debug.print("erresc(38): Incorrect number of parameters ({d})\n", .{npar.*});
            } else {
                npar.* += 2;
                const v = csiarg(attr, npar.*);
                if (!between(v, 0, 255))
                    std.debug.print("erresc: bad fgcolor {d}\n", .{v})
                else
                    cidx = v;
            }
        },
        else => std.debug.print("erresc(38): gfx attr {d} unknown\n", .{csiarg(attr, npar.*)}),
    }
    return cidx;
}

fn tsetattr(attr: *const [ESC_ARG_SIZ]c_int, l: usize) void {
    const a = &term.c.attr;
    var i: usize = 0;
    while (i < l) : (i += 1) {
        switch (attr[i]) {
            0 => {
                a.mode &= ~(ATTR_BOLD | ATTR_FAINT | ATTR_ITALIC | ATTR_UNDERLINE |
                    ATTR_BLINK | ATTR_REVERSE | ATTR_INVISIBLE | ATTR_STRUCK);
                a.fg = config.defaultfg;
                a.bg = config.defaultbg;
            },
            1 => a.mode |= ATTR_BOLD,
            2 => a.mode |= ATTR_FAINT,
            3 => a.mode |= ATTR_ITALIC,
            4 => a.mode |= ATTR_UNDERLINE,
            5, 6 => a.mode |= ATTR_BLINK,
            7 => a.mode |= ATTR_REVERSE,
            8 => a.mode |= ATTR_INVISIBLE,
            9 => a.mode |= ATTR_STRUCK,
            22 => a.mode &= ~(ATTR_BOLD | ATTR_FAINT),
            23 => a.mode &= ~ATTR_ITALIC,
            24 => a.mode &= ~ATTR_UNDERLINE,
            25 => a.mode &= ~ATTR_BLINK,
            27 => a.mode &= ~ATTR_REVERSE,
            28 => a.mode &= ~ATTR_INVISIBLE,
            29 => a.mode &= ~ATTR_STRUCK,
            38 => {
                const v = tdefcolor(attr, &i, l);
                if (v >= 0) a.fg = @intCast(v);
            },
            39 => a.fg = config.defaultfg,
            48 => {
                const v = tdefcolor(attr, &i, l);
                if (v >= 0) a.bg = @intCast(v);
            },
            49 => a.bg = config.defaultbg,
            else => {
                const v = attr[i];
                if (between(v, 30, 37)) {
                    a.fg = @intCast(v - 30);
                } else if (between(v, 40, 47)) {
                    a.bg = @intCast(v - 40);
                } else if (between(v, 90, 97)) {
                    a.fg = @intCast(v - 90 + 8);
                } else if (between(v, 100, 107)) {
                    a.bg = @intCast(v - 100 + 8);
                } else {
                    std.debug.print("erresc(default): gfx attr {d} unknown\n", .{v});
                    csidump();
                }
            },
        }
    }
}

fn tsetscroll(t_in: i32, b_in: i32) void {
    var t = limit(t_in, 0, term.row - 1);
    var b = limit(b_in, 0, term.row - 1);
    if (t > b) std.mem.swap(i32, &t, &b);
    term.top = t;
    term.bot = b;
}

inline fn modbit(v: anytype, set: bool, bit: @TypeOf(v.*)) void {
    if (set) v.* |= bit else v.* &= ~bit;
}

fn tsetmode(priv: bool, set: bool, args: []const c_int) void {
    for (args) |arg| {
        if (priv) {
            switch (arg) {
                1 => x.xsetmode(set, x.MODE_APPCURSOR),
                5 => x.xsetmode(set, x.MODE_REVERSE),
                6 => {
                    modbit(&term.c.state, set, CURSOR_ORIGIN);
                    tmoveato(0, 0);
                },
                7 => modbit(&term.mode, set, MODE_WRAP),
                0,
                2,
                3,
                4,
                8,
                18,
                19,
                42,
                12,
                => {},
                25 => x.xsetmode(!set, x.MODE_HIDE),
                9 => {
                    x.xsetpointermotion(false);
                    x.xsetmode(false, x.MODE_MOUSE);
                    x.xsetmode(set, x.MODE_MOUSEX10);
                },
                1000 => {
                    x.xsetpointermotion(false);
                    x.xsetmode(false, x.MODE_MOUSE);
                    x.xsetmode(set, x.MODE_MOUSEBTN);
                },
                1002 => {
                    x.xsetpointermotion(false);
                    x.xsetmode(false, x.MODE_MOUSE);
                    x.xsetmode(set, x.MODE_MOUSEMOTION);
                },
                1003 => {
                    x.xsetpointermotion(set);
                    x.xsetmode(false, x.MODE_MOUSE);
                    x.xsetmode(set, x.MODE_MOUSEMANY);
                },
                1004 => x.xsetmode(set, x.MODE_FOCUS),
                1006 => x.xsetmode(set, x.MODE_MOUSESGR),
                1034 => x.xsetmode(set, x.MODE_8BIT),
                1049,
                47,
                1047,
                1048,
                => {
                    if (arg != 1048) {
                        if (!config.allowaltscreen) continue;
                        if (arg == 1049) tcursor(if (set) CURSOR_SAVE else CURSOR_LOAD);
                        const alt = isSet(MODE_ALTSCREEN);
                        if (alt) {
                            tclearregion(0, 0, term.col - 1, term.row - 1);
                            clearimages(0, term.row - 1);
                        }
                        if (set != alt) tswapscreen();
                        if (arg != 1049) continue;
                    }
                    tcursor(if (set) CURSOR_SAVE else CURSOR_LOAD);
                },
                2004 => x.xsetmode(set, x.MODE_BRCKTPASTE),
                1001,
                1005,
                1015,
                => {},
                else => std.debug.print("erresc: unknown private set/reset mode {d}\n", .{arg}),
            }
        } else {
            switch (arg) {
                0 => {},
                2 => x.xsetmode(set, x.MODE_KBDLOCK),
                4 => modbit(&term.mode, set, MODE_INSERT),
                12 => modbit(&term.mode, !set, MODE_ECHO),
                20 => modbit(&term.mode, set, MODE_CRLF),
                else => std.debug.print("erresc: unknown set/reset mode {d}\n", .{arg}),
            }
        }
    }
}

inline fn csidefault(i: usize, v: c_int) void {
    if (csiescseq.arg[i] == 0) csiescseq.arg[i] = v;
}

fn csihandle() void {
    if (!csihandleKnown()) {
        std.debug.print("erresc: unknown csi ", .{});
        csidump();
    }
}

fn csihandleKnown() bool {
    const e = &csiescseq;
    const arg = &e.arg;
    switch (e.mode[0]) {
        '@' => {
            csidefault(0, 1);
            tinsertblank(arg[0]);
        },
        'A' => {
            csidefault(0, 1);
            tmoveto(term.c.x, term.c.y - arg[0]);
        },
        'B', 'e' => {
            csidefault(0, 1);
            tmoveto(term.c.x, term.c.y + arg[0]);
        },
        'i' => switch (arg[0]) {
            0 => tdump(),
            1 => tdumpline(term.c.y),
            2 => tdumpsel(),
            4 => term.mode &= ~MODE_PRINT,
            5 => term.mode |= MODE_PRINT,
            else => {},
        },
        'c' => {
            if (arg[0] == 0) ttywrite(std.mem.span(config.vtiden), false);
        },
        'C', 'a' => {
            csidefault(0, 1);
            tmoveto(term.c.x + arg[0], term.c.y);
        },
        'D' => {
            csidefault(0, 1);
            tmoveto(term.c.x - arg[0], term.c.y);
        },
        'E' => {
            csidefault(0, 1);
            tmoveto(0, term.c.y + arg[0]);
        },
        'F' => {
            csidefault(0, 1);
            tmoveto(0, term.c.y - arg[0]);
        },
        'g' => switch (arg[0]) {
            0 => term.tabs[idx(term.c.x)] = false,
            3 => @memset(term.tabs[0..idx(term.col)], false),
            else => return false,
        },
        'G', '`' => {
            csidefault(0, 1);
            tmoveto(arg[0] - 1, term.c.y);
        },
        'H', 'f' => {
            csidefault(0, 1);
            csidefault(1, 1);
            tmoveato(arg[1] - 1, arg[0] - 1);
        },
        'I' => {
            csidefault(0, 1);
            tputtab(arg[0]);
        },
        'J' => switch (arg[0]) {
            0 => {
                tclearregion(term.c.x, term.c.y, term.col - 1, term.c.y);
                if (term.c.y < term.row - 1) {
                    tclearregion(0, term.c.y + 1, term.col - 1, term.row - 1);
                    clearimages(term.c.y + 1, term.row - 1);
                }
            },
            1 => {
                if (term.c.y > 1) tclearregion(0, 0, term.col - 1, term.c.y - 1);
                tclearregion(0, term.c.y, term.c.x, term.c.y);
                clearimages(0, term.c.y - 1);
            },
            2 => {
                tclearregion(0, 0, term.col - 1, term.row - 1);
                clearimages(0, term.row - 1);
            },
            else => return false,
        },
        'K' => switch (arg[0]) {
            0 => tclearregion(term.c.x, term.c.y, term.col - 1, term.c.y),
            1 => tclearregion(0, term.c.y, term.c.x, term.c.y),
            2 => tclearregion(0, term.c.y, term.col - 1, term.c.y),
            else => {},
        },
        'S' => {
            if (e.priv) {
                xtsmgraphics(arg[0], arg[1]);
                return true;
            }
            csidefault(0, 1);
            tscrollup(term.top, arg[0], false);
        },
        'T' => {
            csidefault(0, 1);
            tscrolldown(term.top, arg[0], false);
        },
        'L' => {
            csidefault(0, 1);
            tinsertblankline(arg[0]);
        },
        'l' => tsetmode(e.priv, false, arg[0..e.narg]),
        'M' => {
            csidefault(0, 1);
            tdeleteline(arg[0]);
        },
        'X' => {
            csidefault(0, 1);
            tclearregion(term.c.x, term.c.y, term.c.x + arg[0] - 1, term.c.y);
        },
        'P' => {
            csidefault(0, 1);
            tdeletechar(arg[0]);
        },
        'Z' => {
            csidefault(0, 1);
            tputtab(-arg[0]);
        },
        'd' => {
            csidefault(0, 1);
            tmoveato(term.c.x, arg[0] - 1);
        },
        'h' => tsetmode(e.priv, true, arg[0..e.narg]),
        'm' => {
            // CSI ? Pm m is the XTQMODKEYS query, not SGR.
            if (e.priv) return false;
            tsetattr(arg, e.narg);
        },
        'n' => {
            if (arg[0] == 6) {
                // CSI ? 6 n (DECXCPR) is answered with CSI ? row ; col ; page R.
                var buf: [40]u8 = undefined;
                const s = (if (e.priv)
                    std.fmt.bufPrint(&buf, "\x1b[?{d};{d};1R", .{ term.c.y + 1, term.c.x + 1 })
                else
                    std.fmt.bufPrint(&buf, "\x1b[{d};{d}R", .{ term.c.y + 1, term.c.x + 1 })) catch unreachable;
                ttywrite(s, false);
            }
        },
        'r' => {
            if (e.priv) return false;
            csidefault(0, 1);
            csidefault(1, term.row);
            tsetscroll(arg[0] - 1, arg[1] - 1);
            tmoveato(0, 0);
        },
        '>', '<', '=' => return kittykeyscsi(),
        // CSI ? Pm s is XTSAVE and CSI ? u is the kitty keyboard query;
        // neither may touch the saved cursor.
        's' => {
            if (e.priv) return false;
            tcursor(CURSOR_SAVE);
        },
        'u' => {
            if (e.priv) {
                var buf: [16]u8 = undefined;
                ttywrite(std.fmt.bufPrint(&buf, "\x1b[?{d}u", .{kittykeyflags()}) catch unreachable, false);
                return true;
            }
            tcursor(CURSOR_LOAD);
        },
        't' => {
            if (e.priv) return false;
            const cell = x.xcellsize();
            const area = x.xtextarea();
            var buf: [64]u8 = undefined;
            const reply = switch (arg[0]) {
                14 => std.fmt.bufPrint(&buf, "\x1b[4;{d};{d}t", .{ area.h, area.w }),
                16 => std.fmt.bufPrint(&buf, "\x1b[6;{d};{d}t", .{ cell.h, cell.w }),
                18 => std.fmt.bufPrint(&buf, "\x1b[8;{d};{d}t", .{ term.row, term.col }),
                else => return false,
            } catch unreachable;
            ttywrite(reply, false);
        },
        ' ' => switch (e.mode[1]) {
            'q' => {
                if (x.xsetcursor(arg[0])) return false;
            },
            else => return false,
        },
        else => return false,
    }
    return true;
}

fn dumpchar(ch: u8) void {
    if (isprint(ch)) {
        std.debug.print("{c}", .{ch});
    } else if (ch == '\n') {
        std.debug.print("(\\n)", .{});
    } else if (ch == '\r') {
        std.debug.print("(\\r)", .{});
    } else if (ch == 0x1b) {
        std.debug.print("(\\e)", .{});
    } else {
        std.debug.print("({x:0>2})", .{ch});
    }
}

fn csidump() void {
    std.debug.print("ESC[", .{});
    for (csiescseq.buf[0..csiescseq.len]) |ch| dumpchar(ch);
    std.debug.print("\n", .{});
}

fn csireset() void {
    csiescseq.len = 0;
    csiescseq.priv = false;
    csiescseq.narg = 0;
    csiescseq.mode = .{ 0, 0 };
    csiescseq.arg[0] = 0;
    csiescseq.arg[1] = 0;
}

fn strhandle() void {
    term.esc &= ~(ESC_STR_END | ESC_STR);
    strparse();
    const e = &strescseq;
    const narg = e.narg;
    const par: c_int = if (narg > 0) c.atoi(e.args[0]) else 0;

    switch (e.type) {
        ']' => osc: {
            switch (par) {
                0 => {
                    if (narg > 1) {
                        x.xsettitle(e.args[1]);
                        x.xseticontitle(e.args[1]);
                    }
                    return;
                },
                1 => {
                    if (narg > 1) x.xseticontitle(e.args[1]);
                    return;
                },
                2 => {
                    if (narg > 1) x.xsettitle(e.args[1]);
                    return;
                },
                9 => {
                    if (narg > 1) {
                        if (narg > 2 and std.mem.eql(u8, std.mem.span(e.args[1].?), "4")) return;
                        notify.send("", std.mem.span(strrest(1).?), .normal, false);
                    }
                    return;
                },
                777 => {
                    if (narg > 2 and std.mem.eql(u8, std.mem.span(e.args[1].?), "notify")) {
                        const body: []const u8 = if (strrest(3)) |b| std.mem.span(b) else "";
                        notify.send(std.mem.span(e.args[2].?), body, .normal, false);
                    }
                    return;
                },
                99 => {
                    if (narg > 1) {
                        const payload: []const u8 = if (strrest(2)) |b| std.mem.span(b) else "";
                        notify.osc99(std.mem.span(e.args[1].?), payload);
                    }
                    return;
                },
                52 => {
                    if (narg > 2) {
                        const dec = base64dec(e.args[2].?);
                        x.xsetsel(dec);
                        x.xclipcopy();
                    }
                    return;
                },
                4,
                10,
                11,
                12,
                104,
                => {
                    var p: ?[*:0]u8 = null;
                    if (par != 104) {
                        if ((par == 4 and narg < 3) or narg < 2) break :osc;
                        p = e.args[if (par == 4) 2 else 1];
                    }
                    const j: i32 = if (par == 10)
                        @intCast(config.defaultfg)
                    else if (par == 11)
                        @intCast(config.defaultbg)
                    else if (par == 12)
                        @intCast(config.defaultcs)
                    else if (narg > 1)
                        c.atoi(e.args[1])
                    else
                        -1;

                    if (x.xsetcolorname(j, p)) {
                        if (par == 104 and narg <= 1) return;
                        std.debug.print("erresc: invalid color j={d}, p={s}\n", .{ j, if (p) |pp| std.mem.span(pp) else "(null)" });
                    } else {
                        if (j == config.defaultbg) x.xclearwin();
                        redraw();
                    }
                    return;
                },
                else => {},
            }
        },
        'k' => {
            x.xsettitle(e.args[0]);
            return;
        },
        'P',
        '_',
        '^',
        => return,
        else => {},
    }

    std.debug.print("erresc: unknown str ", .{});
    strdump();
}

fn strrest(k: usize) ?[*:0]u8 {
    const e = &strescseq;
    if (k >= e.narg) return null;
    const start = @intFromPtr(e.args[k].?) - @intFromPtr(e.buf.ptr);
    for (e.buf[start..e.len]) |*ch| {
        if (ch.* == 0) ch.* = ';';
    }
    e.buf[e.len] = 0;
    return e.args[k];
}

fn strparse() void {
    const e = &strescseq;
    var p: usize = 0;

    e.narg = 0;
    e.buf[e.len] = 0;

    if (e.buf[0] == 0) return;

    while (e.narg < STR_ARG_SIZ) {
        e.args[e.narg] = @ptrCast(e.buf[p..].ptr);
        e.narg += 1;
        while (e.buf[p] != ';' and e.buf[p] != 0) p += 1;
        if (e.buf[p] == 0) return;
        e.buf[p] = 0;
        p += 1;
    }
}

fn strdump() void {
    std.debug.print("ESC{c}", .{strescseq.type});
    for (strescseq.buf[0..strescseq.len]) |ch| {
        if (ch == 0) {
            std.debug.print("\n", .{});
            return;
        }
        dumpchar(ch);
    }
    std.debug.print("ESC\\\n", .{});
}

fn strreset() void {
    const e = &strescseq;
    // Give back the memory of an unusually large sequence.
    if (e.buf.len > 64 << 10) {
        e.buf = xrealloc(u8, e.buf.ptr, STR_BUF_SIZ)[0..STR_BUF_SIZ];
    }
    e.type = 0;
    e.len = 0;
    e.narg = 0;
    e.args = @splat(null);
}

// Makes room for n bytes in the string-sequence buffer. Fails only past
// STR_BUF_MAX, where the rest of the sequence is dropped.
fn strreserve(n: usize) bool {
    const e = &strescseq;
    if (n <= e.buf.len) return true;
    if (n > STR_BUF_MAX) return false;
    var cap = @max(e.buf.len, STR_BUF_SIZ);
    while (cap < n) cap *= 2;
    cap = @min(cap, STR_BUF_MAX);
    const old: ?[*]u8 = if (e.buf.len == 0) null else e.buf.ptr;
    e.buf = xrealloc(u8, old, cap)[0..cap];
    return true;
}

pub fn sendbreak(_: *const Arg) void {
    if (c.tcsendbreak(cmdfd, 0) != 0) c.perror("Error sending break");
}

fn tprinter(s: []const u8) void {
    if (iofd != -1 and xwrite(iofd, s) < 0) {
        c.perror("Error writing to output file");
        _ = c.close(iofd);
        iofd = -1;
    }
}

pub fn externalpipe(arg: *const Arg) void {
    var to: [2]c_int = undefined;
    var buf: [(1 + CLUSTER_RUNES_MAX) * UTF_SIZ]u8 = undefined;

    if (c.pipe(&to) == -1) return;

    switch (c.fork()) {
        -1 => {
            _ = c.close(to[0]);
            _ = c.close(to[1]);
            return;
        },
        0 => {
            _ = c.dup2(to[0], c.STDIN_FILENO);
            _ = c.close(to[0]);
            _ = c.close(to[1]);
            _ = c.execvp(arg.v[0], @ptrCast(@constCast(arg.v)));
            std.debug.print("flint: execvp {s}\n", .{std.mem.span(arg.v[0].?)});
            c.perror("failed");
            c.exit(0);
        },
        else => {},
    }

    _ = c.close(to[0]);
    const oldsigpipe = setSignal(c.SIGPIPE, c.SIG_IGN);
    var outbuf: [4096]u8 = undefined;
    var outlen: usize = 0;
    var newline = false;
    var n: i32 = 0;
    var write_err = false;
    while (n <= HISTSIZE + 2 and !write_err) : (n += 1) {
        const bp = tlineHist(n);
        const lastpos = @min(tlinehistlen(n) + 1, term.col) - 1;
        if (lastpos < 0) break;
        if (lastpos == 0) continue;
        var i: i32 = 0;
        while (i <= lastpos) : (i += 1) {
            const glen = glyphutf8(bp[idx(i)], &buf);
            if (outlen + glen > outbuf.len) {
                if (xwrite(to[1], outbuf[0..outlen]) < 0) {
                    write_err = true;
                    break;
                }
                outlen = 0;
            }
            @memcpy(outbuf[outlen .. outlen + glen], buf[0..glen]);
            outlen += glen;
        }
        if (write_err) break;
        newline = (bp[idx(lastpos)].mode & ATTR_WRAP) != 0;
        if (newline) continue;
        if (outlen + 1 > outbuf.len) {
            if (xwrite(to[1], outbuf[0..outlen]) < 0) break;
            outlen = 0;
        }
        outbuf[outlen] = '\n';
        outlen += 1;
        newline = false;
    }
    if (!write_err and newline) {
        if (outlen + 1 > outbuf.len) {
            _ = xwrite(to[1], outbuf[0..outlen]);
            outlen = 0;
        }
        outbuf[outlen] = '\n';
        outlen += 1;
    }
    if (outlen > 0) _ = xwrite(to[1], outbuf[0..outlen]);
    _ = c.close(to[1]);
    _ = setSignal(c.SIGPIPE, oldsigpipe);
}

pub fn iso14755(_: *const Arg) void {
    var codepoint: [9]u8 = undefined;
    var uc: [UTF_SIZ]u8 = undefined;

    const p = c.popen(ISO14755CMD, "r") orelse return;
    const us = c.fgets(&codepoint, codepoint.len, p);
    _ = c.pclose(p);

    if (us == null or us[0] == 0 or us[0] == '-' or c.strlen(us) > 7) return;
    var e: [*c]u8 = null;
    const utf32 = c.strtoul(us, &e, 16);
    if (utf32 == std.math.maxInt(c_ulong) or (e[0] != '\n' and e[0] != 0)) return;

    ttywrite(uc[0..utf8encode(@truncate(utf32), &uc)], true);
}

pub fn toggleprinter(_: *const Arg) void {
    term.mode ^= MODE_PRINT;
}

pub fn printscreen(_: *const Arg) void {
    tdump();
}

pub fn printsel(_: *const Arg) void {
    tdumpsel();
}

fn tdumpsel() void {
    if (getsel()) |ptr| {
        tprinter(std.mem.span(ptr));
        c.free(ptr);
    }
}

fn tdumpline(n: i32) void {
    var buf: [(1 + CLUSTER_RUNES_MAX) * UTF_SIZ]u8 = undefined;
    const bp = term.line[idx(n)];
    const end = @min(tlinelen(n), term.col) - 1;
    if (end != 0 or bp[0].u != ' ') {
        var i: i32 = 0;
        while (i <= end) : (i += 1)
            tprinter(buf[0..glyphutf8(bp[idx(i)], &buf)]);
    }
    tprinter("\n");
}

fn tdump() void {
    var i: i32 = 0;
    while (i < term.row) : (i += 1) tdumpline(i);
}

fn tputtab(n_in: i32) void {
    var n = n_in;
    var px = term.c.x;
    if (n > 0) {
        while (px < term.col and n != 0) {
            n -= 1;
            px += 1;
            while (px < term.col and !term.tabs[idx(px)]) px += 1;
        }
    } else if (n < 0) {
        while (px > 0 and n != 0) {
            n += 1;
            px -= 1;
            while (px > 0 and !term.tabs[idx(px)]) px -= 1;
        }
    }
    term.c.x = limit(px, 0, term.col - 1);
}

fn tdefutf8(ascii: u8) void {
    if (ascii == 'G')
        term.mode |= MODE_UTF8
    else if (ascii == '@')
        term.mode &= ~MODE_UTF8;
}

fn tdeftran(ascii: u8) void {
    switch (ascii) {
        '0' => term.trantbl[idx(term.icharset)] = CS_GRAPHIC0,
        'B' => term.trantbl[idx(term.icharset)] = CS_USA,
        else => std.debug.print("esc unhandled charset: ESC ( {c}\n", .{ascii}),
    }
}

fn tdectest(ch: u8) void {
    if (ch == '8') {
        var px: i32 = 0;
        while (px < term.col) : (px += 1) {
            var py: i32 = 0;
            while (py < term.row) : (py += 1) tsetchar('E', &term.c.attr, px, py);
        }
    }
}

fn tstrsequence(ch_in: u8) void {
    var ch = ch_in;
    strreset();
    _ = strreserve(STR_BUF_SIZ);

    switch (ch) {
        0x90 => {
            ch = 'P';
            term.esc |= ESC_DCS;
        },
        0x9f => ch = '_',
        0x9e => ch = '^',
        0x9d => ch = ']',
        else => {},
    }
    if (ch == 'P') term.esc |= ESC_DCS;
    strescseq.type = ch;
    term.esc |= ESC_STR;
}

fn tcontrolcode(ascii: u8) void {
    switch (ascii) {
        '\t' => {
            tputtab(1);
            return;
        },
        0x08 => {
            tmoveto(term.c.x - 1, term.c.y);
            return;
        },
        '\r' => {
            tmoveto(0, term.c.y);
            return;
        },
        0x0c, 0x0b, '\n' => {
            tnewline(isSet(MODE_CRLF));
            return;
        },
        0x07 => {
            if ((term.esc & ESC_STR_END) != 0) {
                strhandle();
            } else {
                x.xbell();
            }
        },
        0x1b => {
            csireset();
            term.esc &= ~(ESC_CSI | ESC_ALTCHARSET | ESC_TEST);
            term.esc |= ESC_START;
            return;
        },
        0x0e, 0x0f => {
            term.charset = 1 - (@as(i32, ascii) - 0x0e);
            return;
        },
        0x1a, 0x18 => {
            if (ascii == 0x1a) tsetchar('?', &term.c.attr, term.c.x, term.c.y);
            csireset();
        },
        0x05,
        0x00,
        0x11,
        0x13,
        0x7f,
        => return,
        0x80...0x84,
        0x86,
        0x87,
        0x89...0x8f,
        0x91...0x99,
        0x9b,
        0x9c,
        => {},
        0x85 => tnewline(true),
        0x88 => term.tabs[idx(term.c.x)] = true,
        0x9a => ttywrite(std.mem.span(config.vtiden), false),
        0x90,
        0x9d,
        0x9e,
        0x9f,
        => {
            tstrsequence(ascii);
            return;
        },
        else => {},
    }
    term.esc &= ~(ESC_STR_END | ESC_STR);
}

fn eschandle(ascii: u8) bool {
    switch (ascii) {
        '[' => {
            term.esc |= ESC_CSI;
            return false;
        },
        '#' => {
            term.esc |= ESC_TEST;
            return false;
        },
        '%' => {
            term.esc |= ESC_UTF8;
            return false;
        },
        'P',
        '_',
        '^',
        ']',
        'k',
        => {
            tstrsequence(ascii);
            return false;
        },
        'n', 'o' => term.charset = 2 + (@as(i32, ascii) - 'n'),
        '(',
        ')',
        '*',
        '+',
        => {
            term.icharset = @as(i32, ascii) - '(';
            term.esc |= ESC_ALTCHARSET;
            return false;
        },
        'D' => {
            if (term.c.y == term.bot) {
                tscrollup(term.top, 1, true);
            } else {
                tmoveto(term.c.x, term.c.y + 1);
            }
        },
        'E' => tnewline(true),
        'H' => term.tabs[idx(term.c.x)] = true,
        'M' => {
            if (term.c.y == term.top) {
                tscrolldown(term.top, 1, true);
            } else {
                tmoveto(term.c.x, term.c.y - 1);
            }
        },
        'Z' => ttywrite(std.mem.span(config.vtiden), false),
        'c' => {
            treset();
            resettitle();
            x.xloadcols();
        },
        '=' => x.xsetmode(true, x.MODE_APPKEYPAD),
        '>' => x.xsetmode(false, x.MODE_APPKEYPAD),
        '7' => tcursor(CURSOR_SAVE),
        '8' => tcursor(CURSOR_LOAD),
        '\\' => {
            if ((term.esc & ESC_STR_END) != 0) strhandle();
        },
        else => std.debug.print("erresc: unknown sequence ESC 0x{X:0>2} '{c}'\n", .{ ascii, if (isprint(ascii)) ascii else '.' }),
    }
    return true;
}

// Tracks the last character printed so that the codepoints which extend it
// into one emoji (VS16, ZWJ sequences, skin tones, flag pairs) take the
// width applications expect: two columns for the whole emoji.
var grapheme: struct {
    valid: bool = false,
    // cell of the last printed character
    x: i32 = 0,
    y: i32 = 0,
    wide: bool = false,
    // an unpaired regional indicator, waiting for the second half of a flag
    ri: bool = false,
    // a ZWJ followed a wide character: the next character joins it
    zwj: bool = false,
    // cursor state right after it; anything else in between breaks the cluster
    cx: i32 = 0,
    cy: i32 = 0,
    wrap: bool = false,
} = .{};

fn graphemeat() bool {
    const g = &grapheme;
    return g.valid and term.c.x == g.cx and term.c.y == g.cy and
        ((term.c.state & CURSOR_WRAPNEXT) != 0) == g.wrap;
}

fn graphememark() void {
    grapheme.cx = term.c.x;
    grapheme.cy = term.c.y;
    grapheme.wrap = (term.c.state & CURSOR_WRAPNEXT) != 0;
}

fn isregional(u: Rune) bool {
    return between(u, 0x1F1E6, 0x1F1FF);
}

// Turns the narrow character of the current cluster into a wide one.
fn graphemewiden() void {
    const g = &grapheme;
    if (g.wide) return;
    // At the right margin there is no column to grow into.
    if (g.wrap or g.x + 1 >= term.col) return;

    const l = term.line[idx(g.y)];
    const nx = idx(g.x + 1);
    if ((l[nx].mode & ATTR_WIDE) != 0 and g.x + 2 < term.col) {
        l[nx + 1].u = ' ';
        l[nx + 1].ext = 0;
        l[nx + 1].mode &= ~ATTR_WDUMMY;
    }
    l[idx(g.x)].mode |= ATTR_WIDE;
    l[nx].u = 0;
    l[nx].ext = 0;
    l[nx].mode = ATTR_WDUMMY;
    term.dirty[idx(g.y)] = true;
    g.wide = true;

    if (g.x + 2 < term.col) {
        tmoveto(g.x + 2, g.y);
    } else {
        tmoveto(g.x, g.y);
        term.c.state |= CURSOR_WRAPNEXT;
    }
    graphememark();
}

fn tputc(u: Rune) void {
    var cbuf: [UTF_SIZ]u8 = undefined;
    var width: i32 = 1;
    var len: usize = 0;

    const control = iscontrol(u);
    const need_utf8 = isSet(MODE_PRINT) or (term.esc & ESC_STR) != 0;
    if (!isSet(MODE_UTF8) and !isSet(MODE_SIXEL)) {
        cbuf[0] = @truncate(u);
        width = 1;
        len = 1;
    } else if (u < 0x80) {
        cbuf[0] = @truncate(u);
        len = 1;
        width = 1;
    } else {
        if (need_utf8) len = utf8encode(u, &cbuf);
        if (!control) {
            width = c.wcwidth(@bitCast(u));
            if (width == -1) {
                cbuf = "\xef\xbf\xbd\x00".*;
                len = 3;
                width = 1;
            }
        }
    }

    if (isSet(MODE_PRINT)) tprinter(cbuf[0..len]);

    if ((term.esc & ESC_STR) != 0) {
        if (u == 0x07 or u == 0o30 or u == 0o32 or u == 0o33 or iscontrolc1(u)) {
            term.esc &= ~(ESC_START | ESC_STR | ESC_DCS);
            if (isSet(MODE_SIXEL)) {
                term.mode &= ~MODE_SIXEL;
                capturefinish();
            } else {
                term.esc |= ESC_STR_END;
            }
        } else {
            if (isSet(MODE_SIXEL)) {
                sixelappend(&.{@truncate(u)});
                return;
            }
            if ((term.esc & ESC_DCS) != 0 and u == 'q' and strisparams()) {
                sixelstart();
                return;
            }
            if (strescseq.type == '_' and strescseq.len == 0 and u == 'G') {
                capturestart(.kitty);
                return;
            }

            if (!strreserve(strescseq.len + len + 1)) return;

            @memcpy(strescseq.buf[strescseq.len .. strescseq.len + len], cbuf[0..len]);
            strescseq.len += len;
            return;
        }
    }

    if (control) {
        grapheme.valid = false;
        tcontrolcode(@truncate(u));
        return;
    } else if ((term.esc & ESC_START) != 0) {
        grapheme.valid = false;
        if ((term.esc & ESC_CSI) != 0) {
            csiescseq.buf[csiescseq.len] = @truncate(u);
            csiescseq.len += 1;
            if (between(u, 0x40, 0x7E) or csiescseq.len >= csiescseq.buf.len - 1) {
                term.esc = 0;
                csiparse();
                csihandle();
            }
            return;
        } else if ((term.esc & ESC_UTF8) != 0) {
            tdefutf8(@truncate(u));
        } else if ((term.esc & ESC_ALTCHARSET) != 0) {
            tdeftran(@truncate(u));
        } else if ((term.esc & ESC_TEST) != 0) {
            tdectest(@truncate(u));
        } else {
            if (!eschandle(@truncate(u))) return;
        }
        term.esc = 0;
        return;
    }
    // Zero-width characters (combining marks, ZWJ, variation selectors) join
    // the cell of the character before them. Without one right before, they
    // are dropped: printing them into the next cell would leave stray glyphs,
    // and at the right margin force a pending wrap.
    if (width == 0) {
        if (graphemeat()) {
            clusteradd(grapheme.x, grapheme.y, u);
            switch (u) {
                0xFE0F => graphemewiden(),
                0x200D => grapheme.zwj = grapheme.wide,
                else => {},
            }
        }
        return;
    }

    if (graphemeat()) {
        // The rest of a ZWJ sequence, a skin tone or the second half of a
        // flag belongs to the emoji already on screen.
        if (grapheme.zwj) {
            grapheme.zwj = false;
            clusteradd(grapheme.x, grapheme.y, u);
            return;
        }
        if (grapheme.wide and between(u, 0x1F3FB, 0x1F3FF)) {
            clusteradd(grapheme.x, grapheme.y, u);
            return;
        }
        if (grapheme.ri and isregional(u)) {
            grapheme.ri = false;
            clusteradd(grapheme.x, grapheme.y, u);
            graphemewiden();
            return;
        }
    }

    if (sel.ob.x != -1 and between(term.c.y, sel.ob.y, sel.oe.y)) selclear();

    var l = term.line[idx(term.c.y)];
    var gp = l + idx(term.c.x);
    if (isSet(MODE_WRAP) and (term.c.state & CURSOR_WRAPNEXT) != 0) {
        gp[0].mode |= ATTR_WRAP;
        tnewline(true);
        l = term.line[idx(term.c.y)];
        gp = l + idx(term.c.x);
    }

    if (isSet(MODE_INSERT) and term.c.x + width < term.col) {
        const cnt = idx(term.col - term.c.x - width);
        const w = idx(width);
        std.mem.copyBackwards(Glyph, gp[w .. w + cnt], gp[0..cnt]);
    }

    if (term.c.x + width > term.col) {
        tnewline(true);
        l = term.line[idx(term.c.y)];
        gp = l + idx(term.c.x);
    }

    tsetchar(u, &term.c.attr, term.c.x, term.c.y);
    grapheme = .{
        .valid = true,
        .x = term.c.x,
        .y = term.c.y,
        .wide = width == 2,
        .ri = isregional(u),
    };

    if (width == 2) {
        gp[0].mode |= ATTR_WIDE;
        if (term.c.x + 1 < term.col) {
            if (gp[1].mode == ATTR_WIDE and term.c.x + 2 < term.col) {
                gp[2].u = ' ';
                gp[2].ext = 0;
                gp[2].mode &= ~ATTR_WDUMMY;
            }
            gp[1].u = 0;
            gp[1].ext = 0;
            gp[1].mode = ATTR_WDUMMY;
        }
    }
    if (term.c.x + width < term.col) {
        tmoveto(term.c.x + width, term.c.y);
    } else {
        term.c.state |= CURSOR_WRAPNEXT;
    }
    graphememark();
}

fn twrite(buf: []const u8, show_ctrl: bool) usize {
    var n: usize = 0;
    while (n < buf.len) {
        if (!show_ctrl and term.esc == 0 and (term.mode & (MODE_PRINT | MODE_INSERT | MODE_SIXEL)) == 0 and
            term.trantbl[idx(term.charset)] == CS_USA and !grapheme.zwj and !grapheme.ri)
        {
            const b0 = buf[n];
            if (b0 >= 0x20 and b0 < 0x7f) {
                var e = n + 1;
                while (e < buf.len and buf[e] >= 0x20 and buf[e] < 0x7f) : (e += 1) {}
                const run = buf[n..e];
                var ri: usize = 0;
                const attr = term.c.attr;
                if ((attr.mode & ATTR_BLINK) != 0) term.has_blink = true;
                while (ri < run.len) {
                    if (isSet(MODE_WRAP) and (term.c.state & CURSOR_WRAPNEXT) != 0) {
                        term.line[idx(term.c.y)][idx(term.c.x)].mode |= ATTR_WRAP;
                        tnewline(true);
                    }
                    const y = term.c.y;
                    if (sel.ob.x != -1 and between(y, sel.ob.y, sel.oe.y)) selclear();
                    const l = term.line[idx(y)];
                    const avail: usize = @intCast(term.col - term.c.x);
                    const chunk = @min(avail, run.len - ri);
                    const start_x: usize = idx(term.c.x);
                    for (0..chunk) |k| {
                        const xi = start_x + k;
                        const prev_mode = l[xi].mode;
                        if ((prev_mode & (ATTR_WIDE | ATTR_WDUMMY)) != 0) {
                            if ((prev_mode & ATTR_WIDE) != 0 and xi + 1 < idx(term.col)) {
                                l[xi + 1].u = ' ';
                                l[xi + 1].ext = 0;
                                l[xi + 1].mode &= ~ATTR_WDUMMY;
                            } else if ((prev_mode & ATTR_WDUMMY) != 0 and xi > 0) {
                                l[xi - 1].u = ' ';
                                l[xi - 1].ext = 0;
                                l[xi - 1].mode &= ~ATTR_WIDE;
                            }
                        }
                        l[xi] = attr;
                        l[xi].u = run[ri + k];
                        l[xi].ext = 0;
                    }
                    term.dirty[idx(y)] = true;
                    const end_x = term.c.x + @as(i32, @intCast(chunk));
                    grapheme = .{
                        .valid = true,
                        .x = end_x - 1,
                        .y = y,
                        .wide = false,
                        .ri = false,
                    };
                    if (end_x < term.col) {
                        term.c.state &= ~CURSOR_WRAPNEXT;
                        term.c.x = end_x;
                    } else {
                        term.c.x = term.col - 1;
                        term.c.state |= CURSOR_WRAPNEXT;
                    }
                    ri += chunk;
                }
                graphememark();
                n = e;
                continue;
            }
        } else if (!show_ctrl and (term.esc & ESC_STR) != 0 and !isSet(MODE_PRINT)) {
            if (isSet(MODE_SIXEL)) {
                var e = n;
                while (e < buf.len and !issixelterm(buf[e])) e += 1;
                if (e > n) {
                    sixelappend(buf[n..e]);
                    n = e;
                    continue;
                }
            } else if ((term.esc & ESC_DCS) == 0 and !(strescseq.type == '_' and strescseq.len == 0)) {
                var e = n;
                while (e < buf.len and buf[e] >= 0x20 and buf[e] != 0x7f and !(buf[e] >= 0x80 and buf[e] <= 0x9f)) e += 1;
                if (e > n) {
                    const chunk = buf[n..e];
                    if (strreserve(strescseq.len + chunk.len + 1)) {
                        @memcpy(strescseq.buf[strescseq.len .. strescseq.len + chunk.len], chunk);
                        strescseq.len += chunk.len;
                    }
                    n = e;
                    continue;
                }
            }
        }
        var u: Rune = undefined;
        var charsize: usize = undefined;
        if (isSet(MODE_UTF8) and !isSet(MODE_SIXEL)) {
            charsize = utf8decode(buf[n..], &u);
            if (charsize == 0) break;
        } else {
            u = buf[n];
            charsize = 1;
        }
        if (show_ctrl and iscontrol(u)) {
            if ((u & 0x80) != 0) {
                u &= 0x7f;
                tputc('^');
                tputc('[');
            } else if (u != '\n' and u != '\r' and u != '\t') {
                u ^= 0x40;
                tputc('^');
            }
        }
        tputc(u);
        n += charsize;
    }
    return n;
}

pub fn tresize(col_in: i32, row: i32) void {
    const tmp = col_in;
    if (term.maxcol == 0) term.maxcol = term.col;
    const col = @max(col_in, term.maxcol);
    const minrow = @min(row, term.row);
    const mincol = @min(col, term.maxcol);
    const first = term.row == 0;

    if (col < 1 or row < 1) {
        std.debug.print("tresize: error resizing to {d}x{d}\n", .{ col, row });
        return;
    }

    var i: i32 = 0;
    while (i <= term.c.y - row) : (i += 1) {
        c.free(term.line[idx(i)]);
        c.free(term.alt[idx(i)]);
    }
    if (i > 0) {
        const r = idx(row);
        const s = idx(i);
        std.mem.copyForwards(Line, term.line[0..r], term.line[s .. s + r]);
        std.mem.copyForwards(Line, term.alt[0..r], term.alt[s .. s + r]);
        shiftallimages(-i);
    }
    i += row;
    while (i < term.row) : (i += 1) {
        c.free(term.line[idx(i)]);
        c.free(term.alt[idx(i)]);
    }

    term.line = xrealloc(Line, if (first) null else term.line, idx(row));
    term.alt = xrealloc(Line, if (first) null else term.alt, idx(row));
    term.dirty = xrealloc(bool, if (first) null else term.dirty, idx(row));
    term.tabs = xrealloc(bool, if (first) null else term.tabs, idx(col));

    if (first or col > term.maxcol) {
        const blank = Glyph{
            .u = ' ',
            .mode = 0,
            .ext = 0,
            .fg = term.c.attr.fg,
            .bg = term.c.attr.bg,
        };
        const bhl = xrealloc(Glyph, term.blank_hist, idx(col));
        @memset(bhl[idx(mincol)..idx(col)], blank);
        term.blank_hist = bhl;

        for (&term.hist) |*h| {
            if (h.*) |existing| {
                const resized = xrealloc(Glyph, existing, idx(col));
                @memset(resized[idx(mincol)..idx(col)], blank);
                h.* = resized;
            }
        }

        i = 0;
        while (i < minrow) : (i += 1) {
            term.line[idx(i)] = xrealloc(Glyph, term.line[idx(i)], idx(col));
            term.alt[idx(i)] = xrealloc(Glyph, term.alt[idx(i)], idx(col));
        }
    } else {
        i = minrow;
    }

    while (i < row) : (i += 1) {
        term.line[idx(i)] = xmalloc(Glyph, idx(col));
        term.alt[idx(i)] = xmalloc(Glyph, idx(col));
    }

    if (col > term.maxcol) {
        var bp = term.maxcol;
        @memset(term.tabs[idx(bp)..idx(col)], false);
        bp -= 1;
        while (bp > 0 and !term.tabs[idx(bp)]) bp -= 1;
        if (config.tabspaces > 0) {
            bp += @intCast(config.tabspaces);
            while (bp < col) : (bp += @intCast(config.tabspaces)) term.tabs[idx(bp)] = true;
        }
    }
    term.col = tmp;
    term.maxcol = col;
    term.row = row;
    tsetscroll(0, row - 1);
    tmoveto(term.c.x, term.c.y);
    if (!first) {
        const saved = term.c;
        for (0..2) |_| {
            if (mincol < col and 0 < minrow) tclearregion(mincol, 0, col - 1, minrow - 1);
            if (0 < col and minrow < row) tclearregion(0, minrow, col - 1, row - 1);
            tswapscreen();
            tcursor(CURSOR_LOAD);
        }
        term.c = saved;
    }
    smoothreset();
}

pub fn resettitle() void {
    x.xsettitle(null);
}

fn drawregion(x1: i32, y1: i32, x2: i32, y2: i32) void {
    if (scrollpx > 0) x.xdrawline(tline(y1 - 1), x1, y1 - 1, x2);
    var y = y1;
    while (y < y2) : (y += 1) {
        if (!term.dirty[idx(y)]) continue;
        term.dirty[idx(y)] = false;
        x.xdrawline(tline(y), x1, y, x2);
    }
}

pub fn draw() void {
    var cx = term.c.x;

    if (!x.xstartdraw()) return;

    term.ocx = limit(term.ocx, 0, term.col - 1);
    term.ocy = limit(term.ocy, 0, term.row - 1);
    if ((term.line[idx(term.ocy)][idx(term.ocx)].mode & ATTR_WDUMMY) != 0 and term.ocx > 0)
        term.ocx -= 1;
    if ((term.line[idx(term.c.y)][idx(cx)].mode & ATTR_WDUMMY) != 0 and cx > 0)
        cx -= 1;

    dirtyimagerows();
    drawregion(0, 0, term.col, term.row);
    if (term.scr == 0 and scrollpx == 0) {
        x.xdrawcursor(cx, term.c.y, term.line[idx(term.c.y)][idx(cx)], term.ocx, term.ocy, term.line[idx(term.ocy)][idx(term.ocx)], term.line[idx(term.ocy)], term.col);
    }
    term.ocx = cx;
    term.ocy = term.c.y;
    drawimages(true);
    drawimages(false);
    if (scrollpx != 0) x.xclearborders();
    x.xfinishdraw();

    if (config.ximspot_update_interval != 0 and (term.ocx != term.last_xim_x or term.ocy != term.last_xim_y)) {
        var now: c.struct_timespec = undefined;
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now);
        if (timediff(now, term.last_ximspot_update) > @as(f64, @floatFromInt(config.ximspot_update_interval))) {
            x.xximspot(term.ocx, term.ocy);
            term.last_ximspot_update = now;
            term.last_xim_x = term.ocx;
            term.last_xim_y = term.ocy;
        }
    }
}

pub fn redraw() void {
    tfulldirt();
    draw();
}

const MAX_IMAGES = 256;
const MAX_SIXEL_DATA = 64 * 1024 * 1024;

pub const Image = struct {
    handle: x.ImageHandle,
    width: i32,
    height: i32,
    col: i32,
    row: i32,
    alt: bool,
    xoff: i32 = 0,
    yoff: i32 = 0,
    kid: u32 = 0,
    pid: u32 = 0,
    z: i32 = 0,
};

var images: [MAX_IMAGES]Image = undefined;
var nimages: usize = 0;

const Capture = enum { sixel, kitty };

var capture: Capture = .sixel;
var sixelbuf: ?[*]u8 = null;
var sixellen: usize = 0;
var sixelcap: usize = 0;
var sixeltransparent = false;
var sixeloverflow = false;

fn capturestart(kind: Capture) void {
    capture = kind;
    sixellen = 0;
    sixeloverflow = false;
    term.mode |= MODE_SIXEL;
}

fn capturefinish() void {
    defer {
        sixellen = 0;
        if (sixelcap > 1024 * 1024) {
            c.free(sixelbuf);
            sixelbuf = null;
            sixelcap = 0;
        }
    }
    switch (capture) {
        .sixel => sixelfinish(),
        .kitty => {
            if (!sixeloverflow) kitty.handle(if (sixelbuf) |b| b[0..sixellen] else &.{});
        },
    }
}

fn issixelterm(b: u8) bool {
    return b == 0x07 or b == 0x18 or b == 0x1a or b == 0x1b or (b >= 0x80 and b <= 0x9f);
}

fn strisparams() bool {
    for (strescseq.buf[0..strescseq.len]) |ch| {
        if (!((ch >= '0' and ch <= '9') or ch == ';')) return false;
    }
    return true;
}

fn sixelstart() void {
    var p: [3]u32 = .{ 0, 0, 0 };
    var n: usize = 0;
    for (strescseq.buf[0..strescseq.len]) |ch| {
        if (ch == ';') {
            n += 1;
            if (n >= p.len) break;
        } else {
            p[n] = p[n] *| 10 +| (ch - '0');
        }
    }
    sixeltransparent = p[1] == 1;
    capturestart(.sixel);
}

fn sixelappend(data: []const u8) void {
    if (sixeloverflow) return;
    if (sixellen + data.len > MAX_SIXEL_DATA) {
        sixeloverflow = true;
        return;
    }
    if (sixellen + data.len > sixelcap) {
        sixelcap = @max(sixellen + data.len, sixelcap * 2, 4096);
        sixelbuf = xrealloc(u8, sixelbuf, sixelcap);
    }
    @memcpy(sixelbuf.?[sixellen .. sixellen + data.len], data);
    sixellen += data.len;
}

fn sixelfinish() void {
    defer {
        sixellen = 0;
        if (sixelcap > 1024 * 1024) {
            c.free(sixelbuf);
            sixelbuf = null;
            sixelcap = 0;
        }
    }
    if (sixeloverflow or sixellen == 0) return;
    const img = sixel.decode(sixelbuf.?[0..sixellen], sixeltransparent) orelse return;
    defer img.deinit();
    _ = placepixels(img.pixels, img.width, img.height, .{});
}

fn imagerows(img: *const Image) i32 {
    const ch: i32 = @max(1, x.xcellsize().h);
    return @divTrunc(img.height + img.yoff + ch - 1, ch);
}

fn imagecols(img: *const Image) i32 {
    const cw: i32 = @max(1, x.xcellsize().w);
    return @divTrunc(img.width + img.xoff + cw - 1, cw);
}

fn dirtyimage(img: *const Image) void {
    if (img.alt != isSet(MODE_ALTSCREEN)) return;
    const top = img.row + term.scr;
    const bot = top + imagerows(img) - 1;
    if (bot < 0 or top > term.row - 1) return;
    tsetdirt(top, bot);
}

fn deleteimage(i: usize) void {
    dirtyimage(&images[i]);
    x.xfreeimage(images[i].handle);
    std.mem.copyForwards(Image, images[i .. nimages - 1], images[i + 1 .. nimages]);
    nimages -= 1;
}

fn deleteallimages() void {
    while (nimages > 0) deleteimage(nimages - 1);
}

pub const CursorMove = enum { below, right, none };

pub const Placement = struct {
    kid: u32 = 0,
    pid: u32 = 0,
    z: i32 = 0,
    xoff: i32 = 0,
    yoff: i32 = 0,
    cursor: CursorMove = .below,
};

pub fn placepixels(pixels: [*]u32, w: u32, h: u32, pl: Placement) bool {
    const handle = x.xcreateimage(pixels, w, h) orelse return false;
    if (pl.kid != 0 and pl.pid != 0) {
        var i = nimages;
        while (i > 0) {
            i -= 1;
            if (images[i].kid == pl.kid and images[i].pid == pl.pid) deleteimage(i);
        }
    }
    if (nimages == MAX_IMAGES) deleteimage(0);
    const new_img = Image{
        .handle = handle,
        .width = @intCast(w),
        .height = @intCast(h),
        .col = term.c.x,
        .row = term.c.y,
        .alt = isSet(MODE_ALTSCREEN),
        .xoff = pl.xoff,
        .yoff = pl.yoff,
        .kid = pl.kid,
        .pid = pl.pid,
        .z = pl.z,
    };
    var pos: usize = nimages;
    while (pos > 0 and images[pos - 1].z > new_img.z) : (pos -= 1) {
        images[pos] = images[pos - 1];
    }
    images[pos] = new_img;
    const rows = imagerows(&images[pos]);
    const cols = imagecols(&images[pos]);
    nimages += 1;
    dirtyimage(&images[pos]);

    const startx = term.c.x;
    switch (pl.cursor) {
        .below => {
            var r: i32 = 0;
            while (r < rows) : (r += 1) tnewline(false);
            tmoveto(startx, term.c.y);
        },
        .right => {
            var r: i32 = 1;
            while (r < rows) : (r += 1) tnewline(false);
            tmoveto(startx + cols, term.c.y);
        },
        .none => {},
    }
    return true;
}

pub const KittyDelete = struct {
    what: u8,
    id: u32 = 0,
    pid: u32 = 0,
    x: i32 = 0,
    y: i32 = 0,
    z: i32 = 0,
    idmax: u32 = 0,
};

fn kittymatches(img: *const Image, d: KittyDelete) bool {
    const top = img.row;
    const bot = img.row + imagerows(img) - 1;
    const left = img.col;
    const right = img.col + imagecols(img) - 1;
    const cx = d.x - 1;
    const cy = d.y - 1;
    return switch (d.what) {
        'a' => true,
        'i' => img.kid == d.id and (d.pid == 0 or img.pid == d.pid),
        'r' => img.kid >= d.id and img.kid <= d.idmax,
        'c' => between(term.c.x, left, right) and between(term.c.y, top, bot),
        'p' => between(cx, left, right) and between(cy, top, bot),
        'q' => between(cx, left, right) and between(cy, top, bot) and img.z == d.z,
        'x' => between(cx, left, right),
        'y' => between(cy, top, bot),
        'z' => img.z == d.z,
        else => false,
    };
}

pub fn kittydelete(d: KittyDelete, ids: []u32) usize {
    var n: usize = 0;
    var i = nimages;
    while (i > 0) {
        i -= 1;
        const img = &images[i];
        if (img.kid == 0 or img.alt != isSet(MODE_ALTSCREEN)) continue;
        if (!kittymatches(img, d)) continue;
        if (n < ids.len) {
            ids[n] = img.kid;
            n += 1;
        }
        deleteimage(i);
    }
    return n;
}

pub fn kittyhasplacements(id: u32) bool {
    for (images[0..nimages]) |*img| {
        if (img.kid == id) return true;
    }
    return false;
}

fn clearimages(y1: i32, y2: i32) void {
    if (y2 < y1) return;
    var i = nimages;
    while (i > 0) {
        i -= 1;
        const img = &images[i];
        if (img.alt != isSet(MODE_ALTSCREEN)) continue;
        if (img.row <= y2 and img.row + imagerows(img) - 1 >= y1) deleteimage(i);
    }
}

fn scrollimages(orig: i32, n: i32, copyhist: bool) void {
    const intohist = copyhist and orig == 0;
    var i = nimages;
    while (i > 0) {
        i -= 1;
        const img = &images[i];
        if (img.alt != isSet(MODE_ALTSCREEN)) continue;
        if (img.row > term.bot or (img.row < orig and !intohist)) continue;
        img.row += n;
        const rows = imagerows(img);
        const gone = if (img.row > term.bot)
            true
        else if (img.row >= orig)
            false
        else if (!intohist)
            true
        else if (img.alt)
            img.row + rows <= 0
        else
            img.row + rows <= -HISTSIZE;
        if (gone) deleteimage(i);
    }
}

fn shiftallimages(n: i32) void {
    var i = nimages;
    while (i > 0) {
        i -= 1;
        images[i].row += n;
        if (images[i].row + imagerows(&images[i]) <= 0) deleteimage(i);
    }
}

fn visiblerows(img: *const Image) ?[2]i32 {
    if (img.alt != isSet(MODE_ALTSCREEN)) return null;
    const top = img.row + term.scr;
    const bot = top + imagerows(img) - 1;
    if (top >= term.row or bot < 0) return null;
    return .{ @max(top, 0), @min(bot, term.row - 1) };
}

var imgdraw: [MAX_IMAGES]bool = undefined;

fn rowtouched(y: i32) bool {
    if (term.dirty[idx(y)]) return true;
    return term.scr == 0 and (y == term.ocy or y == term.c.y);
}

fn dirtyimagerows() void {
    if (nimages == 0) return;
    @memset(imgdraw[0..nimages], false);
    var changed = true;
    while (changed) {
        changed = false;
        for (images[0..nimages], 0..) |*img, i| {
            if (imgdraw[i]) continue;
            const r = visiblerows(img) orelse continue;
            var y = r[0];
            while (y <= r[1]) : (y += 1) {
                if (rowtouched(y)) break;
            }
            if (y > r[1]) continue;
            imgdraw[i] = true;
            tsetdirt(r[0], r[1]);
            changed = true;
        }
    }
}

fn drawimages(below: bool) void {
    if (nimages == 0) return;
    var textrows: [2]i32 = .{ std.math.maxInt(i32), -1 };
    const cell = x.xcellsize();
    for (images[0..nimages], 0..) |*img, oi| {
        if (!imgdraw[oi] or (img.z < 0) != below) continue;
        const rows = visiblerows(img) orelse continue;
        const row = img.row + term.scr;
        x.xdrawimage(img.handle, img.width, img.height, img.col * cell.w + img.xoff, row * cell.h + img.yoff + scrollpx);
        textrows = .{ @min(textrows[0], rows[0]), @max(textrows[1], rows[1]) };
    }
    if (below) {
        var y = textrows[0];
        while (y <= textrows[1]) : (y += 1) x.xdrawlinefg(tline(y), 0, y, term.col);
    }
}

fn xtsmgraphics(item: c_int, action: c_int) void {
    var buf: [64]u8 = undefined;
    const area = x.xtextarea();
    const reply = switch (item) {
        1 => if (action == 1 or action == 4)
            std.fmt.bufPrint(&buf, "\x1b[?1;0;{d}S", .{256})
        else
            std.fmt.bufPrint(&buf, "\x1b[?1;3;0S", .{}),
        2 => if (action == 1 or action == 4)
            std.fmt.bufPrint(&buf, "\x1b[?2;0;{d};{d}S", .{ area.w, area.h })
        else
            std.fmt.bufPrint(&buf, "\x1b[?2;3;0S", .{}),
        else => std.fmt.bufPrint(&buf, "\x1b[?{d};1;0S", .{item}),
    } catch unreachable;
    ttywrite(reply, false);
}
