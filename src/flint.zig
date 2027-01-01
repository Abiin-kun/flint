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

/// A cell as the vector { u, mode | ext << 16, fg, bg }.
pub const CellVec = @Vector(4, u32);

pub inline fn cellvec(g: *const Glyph) CellVec {
    return @as(*align(4) const CellVec, @ptrCast(g)).*;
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
// Finds a sequence by its hash. At least half of it is empty.
var cl_table: []u16 = &.{};

pub fn clusterrunes(ext: u16) []const Rune {
    if (ext == 0 or ext >= cl_count) return &.{};
    const e = cl_entries[ext];
    return cl_pool[e.off .. e.off + e.len];
}

// Returns the index of runes in the cluster table, adding it if needed,
// or 0 once the table is full.
fn clusterintern(runes: []const Rune) u16 {
    if (runes.len == 0 or runes.len > CLUSTER_RUNES_MAX) return 0;
    if (cl_count * 2 > cl_table.len and cl_table.len < CLUSTER_TABLE_MAX) clustergrow();
    const slot = clusterslot(runes);
    if (slot.* != 0) return slot.*;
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
    slot.* = id;
    return id;
}

// Where in the table runes are, or belong.
fn clusterslot(runes: []const Rune) *u16 {
    var h: u32 = 2166136261;
    for (runes) |r| {
        h ^= r;
        h *%= 16777619;
    }
    var i: usize = h & (cl_table.len - 1);
    while (cl_table[i] != 0 and !std.mem.eql(Rune, clusterrunes(cl_table[i]), runes)) i = (i + 1) & (cl_table.len - 1);
    return &cl_table[i];
}

fn clustergrow() void {
    c.free(if (cl_table.len == 0) null else cl_table.ptr);
    const n = @max(cl_table.len * 4, 512);
    cl_table = xmalloc(u16, n)[0..n];
    @memset(cl_table, 0);
    for (1..cl_count) |id| clusterslot(clusterrunes(@intCast(id))).* = @intCast(id);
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
    touch(term.line[idx(y)], idx(x_) + 1);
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

/// Bookkeeping of a line, stored in the cell right before its first one so
/// that it moves along with the line when the screen scrolls.
pub const LineInfo = extern struct {
    /// Every cell from here on is blank with the default colors.
    used: u32,
    /// Row of the window its pixels were last drawn at, see draw().
    shown: i32,
    /// The pixels no longer match the cells.
    dirty: bool,
};

comptime {
    std.debug.assert(@sizeOf(LineInfo) <= @sizeOf(Glyph));
}

pub inline fn lineinfo(l: Line) *LineInfo {
    return @ptrCast(@alignCast(l - 1));
}

// Notes that cells of l before end were written.
inline fn touch(l: Line, end: usize) void {
    const li = lineinfo(l);
    li.dirty = true;
    if (end > li.used) li.used = @intCast(end);
}

pub inline fn blankcell() Glyph {
    return .{ .u = ' ', .fg = config.defaultfg, .bg = config.defaultbg };
}

// Allocates a blank line, or widens l from oldcols.
pub fn linealloc(l: ?Line, oldcols: usize, cols: usize) Line {
    const p = xrealloc(Glyph, if (l) |o| o - 1 else null, cols + 1) + 1;
    if (l == null) lineinfo(p).* = .{ .used = 0, .shown = -1, .dirty = true };
    const from = if (l == null) 0 else oldcols;
    if (cols > from) @memset(p[from..cols], blankcell());
    return p;
}

pub fn linefree(l: Line) void {
    c.free(@ptrCast(l - 1));
}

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

inline fn samecolors(a: Glyph, b: Glyph) bool {
    return a.fg == b.fg and a.bg == b.bg;
}

pub inline fn limit(v: anytype, a: @TypeOf(v), b: @TypeOf(v)) @TypeOf(v) {
    return if (v < a) a else if (v > b) b else v;
}

pub inline fn divceil(n: i32, dd: i32) i32 {
    return @divTrunc(n + (dd - 1), dd);
}

pub fn attrcmp(a: Glyph, b: Glyph) bool {
    return ((a.mode ^ b.mode) & ~ATTR_WRAP) != 0 or a.fg != b.fg or a.bg != b.bg;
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
const ESC_ARG_SIZ = 32;
// No parameter means anything beyond this; it keeps the arithmetic on them safe.
const ESC_ARG_MAX = 99999;
const STR_BUF_SIZ = ESC_BUF_SIZ;
// OSC 52 clipboard payloads and OSC 8 links can be far larger than
// STR_BUF_SIZ; the buffer grows on demand up to this cap.
const STR_BUF_MAX = 16 << 20;
const STR_ARG_SIZ = 16;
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
    ob: Point = .{ .x = -1 },
    oe: Point = .{},
    alt: bool = false,
};

const Term = struct {
    row: i32 = 0,
    col: i32 = 0,
    maxcol: i32 = 0,
    line: [*]Line = undefined,
    alt: [*]Line = undefined,
    /// Where the memory of line and alt starts. There is more of it than
    /// there are rows, so that scrolling can move the start along instead of
    /// moving every line.
    linebase: [*]Line = undefined,
    altbase: [*]Line = undefined,
    scr: i32 = 0,
    c: TCursor = .{},
    top: i32 = 0,
    bot: i32 = 0,
    mode: u32 = 0,
    esc: u32 = 0,
    trantbl: [4]u8 = .{ 0, 0, 0, 0 },
    charset: i32 = 0,
    icharset: i32 = 0,
    tabs: [*]bool = undefined,
    last_ximspot_update: c.struct_timespec = .{},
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
    /// The sequence after "ESC [", in buf or still in the input.
    raw: []const u8 = &.{},
    priv: bool = false,
    arg: [ESC_ARG_SIZ]c_int = @splat(0),
    narg: usize = 0,
    /// Bit i is set when arg[i] came after a colon: a subparameter.
    sub: u32 = 0,
    mode: [2]u8 = .{ 0, 0 },
};

const STREscape = struct {
    type: u8 = 0,
    buf: []u8 = &.{},
    len: usize = 0,
    args: [STR_ARG_SIZ]?[*:0]u8 = @splat(null),
    narg: usize = 0,
};

pub var term: Term = .{};
var hist: @import("history.zig").History(HISTSIZE) = .{};
var sel: Selection = .{};
var csiescseq: CSIEscape = .{};
var strescseq: STREscape = .{};
var iofd: c_int = 1;
var cmdfd: c_int = 0;
var pid: c.pid_t = 0;
// -o was given: print everything from the start
var printfrom = false;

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
    if (y < term.scr) return hist.line(hist.len() - term.scr + y);
    return term.line[idx(y - term.scr)];
}

// Lines that can be scrolled back to; the alternate screen has none.
fn histlen() i32 {
    return if (isSet(MODE_ALTSCREEN)) 0 else hist.len();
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
    u.* = UTF_INVALID;
    if (s.len == 0) return 0;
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
    return linelength(tline(y));
}

fn linelength(l: Line) i32 {
    if ((l[idx(term.col - 1)].mode & ATTR_WRAP) != 0) return term.col;
    var i: i32 = @min(term.col, @as(i32, @intCast(lineinfo(l).used)));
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

/// The first and last selected column of row y of the window, if any.
pub fn selectedcols(y: i32) ?[2]usize {
    if (sel.ob.x == -1 or sel.mode == SEL_EMPTY or sel.alt != isSet(MODE_ALTSCREEN)) return null;
    if (!between(y, sel.nb.y, sel.ne.y)) return null;
    const rect = sel.type == SEL_RECTANGULAR;
    const from = if (rect or y == sel.nb.y) sel.nb.x else 0;
    const to = if (rect or y == sel.ne.y) sel.ne.x else term.col - 1;
    return if (from > to or to < 0) null else .{ idx(@max(from, 0)), idx(to) };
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

// The value of an environment variable, unless it is empty.
fn getenv(name: [*:0]const u8) ?[*:0]const u8 {
    const v = c.getenv(name) orelse return null;
    return if (v[0] == 0) null else v;
}

fn execsh(cmd: [*:0]const u8, args: ?[*:null]?[*:0]u8) noreturn {
    var user = getenv("USER") orelse getenv("LOGNAME");
    var home = getenv("HOME");
    var shell = getenv("SHELL");
    // Asking who the user is may take a while, and mostly is not needed.
    if (user == null or home == null or shell == null) {
        c.__errno_location().* = 0;
        const pw = c.getpwuid(c.getuid());
        if (pw == null) {
            if (errno() != 0)
                die("getpwuid: {s}\n", .{strerr()})
            else
                die("who are you?\n", .{});
        }
        user = user orelse pw.*.pw_name;
        home = home orelse pw.*.pw_dir;
        if (shell == null and pw.*.pw_shell[0] != 0) shell = pw.*.pw_shell;
    }
    const sh = shell orelse cmd;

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
    _ = c.setenv("LOGNAME", user.?, 1);
    _ = c.setenv("USER", user.?, 1);
    _ = c.setenv("SHELL", sh, 1);
    _ = c.setenv("HOME", home.?, 1);
    _ = c.setenv("TERM", config.termname, 1);

    childsignals();

    _ = c.execvp(prog, @ptrCast(@constCast(argv)));
    c._exit(1);
}

/// Signals only write a byte here; the event loop, which polls wakefd, acts
/// on them. Nothing but that is safe to do in a handler.
pub var wakefd: c_int = -1;
var wakewfd: c_int = -1;
var childpending = false;

pub fn wakeup() void {
    const e = errno();
    _ = c.write(wakewfd, "", 1);
    c.__errno_location().* = e;
}

pub fn wakeinit() void {
    var fds: [2]c_int = undefined;
    if (c.pipe(&fds) != 0) die("pipe failed: {s}\n", .{strerr()});
    for (fds) |fd| {
        _ = c.fcntl(fd, c.F_SETFD, c.FD_CLOEXEC);
        _ = c.fcntl(fd, c.F_SETFL, c.O_NONBLOCK);
    }
    wakefd = fds[0];
    wakewfd = fds[1];
}

/// Empties wakefd and deals with children that exited.
pub fn wakehandle() void {
    var buf: [64]u8 = undefined;
    while (c.read(wakefd, &buf, buf.len) > 0) {}
    if (@atomicRmw(bool, &childpending, .Xchg, false, .seq_cst)) reap();
}

fn sigchld(_: c_int) callconv(.c) void {
    @atomicStore(bool, &childpending, true, .seq_cst);
    wakeup();
}

// Collects every child that exited, and exits itself if one was the shell.
fn reap() void {
    var stat: c_int = 0;
    while (true) {
        const p = c.waitpid(-1, &stat, c.WNOHANG);
        if (p <= 0) return;
        if (p == pid) childexited(stat);
    }
}

fn childexited(stat: c_int) noreturn {
    // What it printed last still goes to the -o file.
    while (ttyreadonce()) {}
    const termsig = stat & 0x7f;
    const exitstatus = (stat >> 8) & 0xff;
    if (termsig == 0 and exitstatus != 0)
        die("child exited with status {d}\n", .{exitstatus})
    else if (termsig != 0 and termsig != 0x7f)
        die("child terminated due to signal {d}\n", .{termsig});
    c.exit(0);
}

/// Undoes in a child what would be inherited through exec.
pub fn childsignals() void {
    for ([_]c_int{ c.SIGCHLD, c.SIGHUP, c.SIGINT, c.SIGQUIT, c.SIGTERM, c.SIGALRM, c.SIGPIPE, c.SIGUSR1 }) |sig|
        _ = setSignal(sig, c.SIG_DFL);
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

/// Starts the shell. The window does not need to exist yet: the size of the
/// terminal is corrected with ttyresize() once it is known.
pub fn ttynew(line: ?[*:0]const u8, cmd: [*:0]const u8, out: ?[*:0]const u8, args: ?[*:null]?[*:0]u8) c_int {
    // The other backend got here before it gave up.
    if (cmdfd != 0) return cmdfd;

    if (out) |o| {
        printfrom = true;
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
        _ = c.fcntl(cmdfd, c.F_SETFL, c.fcntl(cmdfd, c.F_GETFL) | c.O_NONBLOCK);
        return cmdfd;
    }

    var m: c_int = 0;
    var s: c_int = 0;
    var size = c.struct_winsize{ .ws_row = @intCast(config.rows), .ws_col = @intCast(config.cols) };
    if (c.openpty(&m, &s, null, null, &size) < 0)
        die("openpty failed: {s}\n", .{strerr()});

    _ = setSignal(c.SIGCHLD, &sigchld);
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
            _ = c.fcntl(m, c.F_SETFD, c.FD_CLOEXEC);
            _ = c.fcntl(m, c.F_SETFL, c.O_NONBLOCK);
        },
    }
    return cmdfd;
}

var ttybuf: [64 << 10]u8 = undefined;
var ttybuflen: usize = 0;
// Most to read before looking at other events again.
const TTY_BURST = 512 << 10;

// Reads and interprets one chunk; false if there is nothing to read.
fn ttyreadonce() bool {
    const ret = c.read(cmdfd, ttybuf[ttybuflen..].ptr, ttybuf.len - ttybuflen);
    if (ret < 0) {
        return switch (errno()) {
            c.EINTR => true,
            c.EAGAIN => false,
            // The other end is closed: the shell is gone or about to be.
            c.EIO => {
                ttyeof = true;
                return false;
            },
            else => die("couldn't read from shell: {s}\n", .{strerr()}),
        };
    }
    if (ret == 0) {
        ttyeof = true;
        return false;
    }
    ttybuflen += @intCast(ret);
    ttyreadlen = @intCast(ret);

    const written = twrite(ttybuf[0..ttybuflen], false);
    ttybuflen -= written;
    if (ttybuflen > 0)
        std.mem.copyForwards(u8, ttybuf[0..ttybuflen], ttybuf[written .. written + ttybuflen]);
    return true;
}

var ttyeof = false;
var ttyreadlen: usize = 0;

/// Interprets the output that is waiting.
pub fn ttyread() void {
    var total: usize = 0;
    while (total < TTY_BURST and ttyreadonce()) {
        total += ttyreadlen;
        // A short read took everything; do not ask again just to hear so.
        if (ttyreadlen < 1024) return;
    }
    if (!ttyeof) return;

    if (pid == 0) die("tty was hung up\n", .{});
    var stat: c_int = 0;
    while (c.waitpid(pid, &stat, 0) < 0) {
        if (errno() != c.EINTR) c.exit(0);
    }
    childexited(stat);
}

/// Sends s to the program. may_echo is set for what the user typed, unlike
/// replies to the program itself, which also leave the scrollback alone.
pub fn ttywrite(s: []const u8, may_echo: bool) void {
    if (may_echo) kscrolldown(&.{ .i = term.scr });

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

// What the program has not taken yet. Waiting for it here instead would hang
// flint, or deadlock with a program that is itself blocked on printing.
var outq: []u8 = &.{};
var outoff: usize = 0;
var outlen: usize = 0;

/// Whether ttyflush() has something to do once the tty can be written to.
pub fn ttypending() bool {
    return outlen > 0;
}

// Writes what fits now, returns how much that was.
fn ttywritesome(s: []const u8) usize {
    var n: usize = 0;
    while (n < s.len) {
        const r = c.write(cmdfd, s.ptr + n, s.len - n);
        if (r < 0) {
            switch (errno()) {
                c.EINTR => continue,
                // EIO: nobody is left to read it, ttyread() will notice.
                c.EAGAIN, c.EIO => break,
                else => die("write error on tty: {s}\n", .{strerr()}),
            }
        }
        n += @intCast(r);
    }
    return n;
}

pub fn ttyflush() void {
    const n = ttywritesome(outq[outoff .. outoff + outlen]);
    outoff += n;
    outlen -= n;
    if (outlen > 0) return;
    outoff = 0;
    if (outq.len > 64 << 10) {
        c.free(outq.ptr);
        outq = &.{};
    }
}

fn ttywriteraw(s_in: []const u8) void {
    var s = s_in;
    if (outlen == 0) s = s[ttywritesome(s)..];
    if (s.len == 0) return;

    if (outoff + outlen + s.len > outq.len) {
        std.mem.copyForwards(u8, outq[0..outlen], outq[outoff .. outoff + outlen]);
        outoff = 0;
        if (outlen + s.len > outq.len) {
            const old: ?[*]u8 = if (outq.len == 0) null else outq.ptr;
            const cap = @max(outq.len * 2, outlen + s.len, 4096);
            outq = xrealloc(u8, old, cap)[0..cap];
        }
    }
    @memcpy(outq[outoff + outlen ..][0..s.len], s);
    outlen += s.len;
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

/// Tells the shell that the window was closed.
pub fn ttyhangup() void {
    _ = setSignal(c.SIGCHLD, c.SIG_IGN);
    if (pid > 0) _ = c.kill(pid, c.SIGHUP);
}

// Set once SGR 5 is seen, so that screens without it are not searched.
var blinkseen = false;

fn linehasattr(l: Line, attr: u16) bool {
    for (l[0..@min(idx(term.col), lineinfo(l).used)]) |g| {
        if ((g.mode & attr) != 0) return true;
    }
    return false;
}

/// Whether anything on the screen blinks.
pub fn tblinks() bool {
    if (!blinkseen) return false;
    for (term.line[0..idx(term.row)]) |l| {
        if (linehasattr(l, ATTR_BLINK)) return true;
    }
    return false;
}

// Marks the lines shown in rows top to bot for redrawing. The mark is on the
// line, not the row: it still holds after the line scrolls elsewhere.
fn tsetdirt(top_in: i32, bot_in: i32) void {
    if (term.row == 0) return;
    const top = limit(top_in, 0, term.row - 1);
    const bot = limit(bot_in, 0, term.row - 1);
    var i = top;
    while (i <= bot) : (i += 1) lineinfo(tline(i)).dirty = true;
}

/// Marks the lines with blinking cells for redrawing.
pub fn tblinkdirt() void {
    if (!blinkseen) return;
    for (term.line[0..idx(term.row)]) |l| {
        if (linehasattr(l, ATTR_BLINK)) lineinfo(l).dirty = true;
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
    kscrolldown(&.{ .i = term.scr });
    deleteallimages();
    kitty.reset();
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
    term.kittykeys = .{ .{}, .{} };
    blinkseen = false;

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
    if (printfrom) term.mode |= MODE_PRINT;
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
    const raw = csiescseq.raw;
    if (raw.len < 2 or raw[raw.len - 1] != 'u') return false;
    var args = [_]?u32{ null, null };
    var it = std.mem.splitScalar(u8, raw[1 .. raw.len - 1], ';');
    var i: usize = 0;
    while (it.next()) |s| : (i += 1) {
        if (i == args.len) return false;
        if (s.len > 0) args[i] = std.fmt.parseUnsigned(u32, s, 10) catch return false;
    }
    switch (raw[0]) {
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
    std.mem.swap([*]Line, &term.line, &term.alt);
    std.mem.swap([*]Line, &term.linebase, &term.altbase);
    term.mode ^= MODE_ALTSCREEN;
    tfulldirt();
}

pub fn newterm(_: *const Arg) void {
    switch (c.fork()) {
        -1 => die("fork failed: {s}\n", .{strerr()}),
        0 => {
            if (getcwd_by_pid(pid)) |cwd| _ = c.chdir(cwd);
            childsignals();
            const argv = [_:null]?[*:0]const u8{"flint"};
            _ = c.execvp("flint", @ptrCast(@constCast(&argv)));
            c._exit(1);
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
        selshift(-n);
    }
    smoothreset();
}

pub fn kscrollup(a: *const Arg) void {
    var n = a.i;
    if (n < 0) n = term.row + n;
    n = @min(n, histlen() - term.scr);

    if (n > 0) {
        term.scr += n;
        selshift(n);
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
    scrollpx = 0;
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
        const by = lines - term.scr;
        term.scr = lines;
        selshift(by);
    }
    scrollpx = px;
}

pub fn smoothscroll(dpx: f64, animate: bool) void {
    const maxpx = @as(f64, @floatFromInt(histlen())) * cellh();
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

// How many lines there is memory for with so many rows.
fn linecap(rows: usize) usize {
    return rows * 4 + 64;
}

// Moves the lines of rows orig to bot up by n, or down if n is negative. The
// ones that fall off come back blank at the other end.
fn rotatelines(orig: i32, n: i32) void {
    const k: usize = @abs(n);
    const rows = idx(term.row);
    const whole = orig == 0 and term.bot == term.row - 1 and n > 0 and k < rows;
    if (whole) {
        if (@intFromPtr(term.line + rows + k) > @intFromPtr(term.linebase + linecap(rows))) {
            @memcpy(term.linebase[0..rows], term.line[0..rows]);
            term.line = term.linebase;
        }
        @memcpy(term.line[rows .. rows + k], term.line[0..k]);
        term.line += k;
    }
    const ls = term.line[idx(orig)..idx(term.bot + 1)];
    if (whole or k == ls.len) {
        // all of them stay where they are
    } else if (n == 1) {
        const l = ls[0];
        @memmove(ls[0 .. ls.len - 1], ls[1..]);
        ls[ls.len - 1] = l;
    } else if (n > 0) {
        std.mem.rotate(Line, ls, k);
    } else {
        std.mem.rotate(Line, ls, ls.len - k);
    }
    const blanks = if (n > 0) ls[ls.len - k ..] else ls[0..k];
    for (blanks) |l| clearcells(l, 0, idx(term.maxcol));
}

fn tscrolldown(orig: i32, n_in: i32) void {
    const n = limit(n_in, 0, term.bot - orig + 1);
    if (n == 0) return;
    rotatelines(orig, -n);
    selscroll(orig, n, false, 0);
    if (nimages > 0) scrollimages(orig, n, false);
}

// With tohist, lines leaving the top of the main screen go to the scrollback.
fn tscrollup(orig: i32, n_in: i32, tohist: bool) void {
    const n = limit(n_in, 0, term.bot - orig + 1);
    if (n == 0) return;
    const keep = tohist and orig == 0 and !isSet(MODE_ALTSCREEN);

    var scrby: i32 = 0;
    if (keep) {
        for (term.line[0..idx(n)]) |l| hist.push(l);
        // Keep showing the same lines while scrolled back.
        if (term.scr > 0) {
            scrby = @min(n, hist.len() - term.scr);
            term.scr += scrby;
            smoothsync();
        }
    }
    rotatelines(orig, n);
    selscroll(orig, -n, keep, scrby);
    if (nimages > 0) scrollimages(orig, -n, keep);
}

/// Moves the selection along with what is shown.
fn selshift(n: i32) void {
    if (sel.ob.x == -1) return;
    inline for (.{ &sel.ob, &sel.oe, &sel.nb, &sel.ne }) |pt| pt.y += n;
}

// Follows lines orig to term.bot moving by n; with tohist, the ones above
// them too. The view itself scrolled back by scrby at the same time.
fn selscroll(orig: i32, n: i32, tohist: bool, scrby: i32) void {
    if (sel.ob.x == -1 or sel.alt != isSet(MODE_ALTSCREEN)) return;
    const a = sel.nb.y - (term.scr - scrby);
    const b = sel.ne.y - (term.scr - scrby);
    const top = if (tohist) -HISTSIZE else orig;
    if (b < top or a > term.bot) return selshift(scrby);
    const first = if (tohist) -hist.len() else orig;
    if (a < top or b > term.bot or a + n < first or b + n > term.bot) return selclear();
    selshift(n + scrby);
}

// Drops the selection if it covers any of these cells of the screen.
fn seloverwrite(x1: i32, y1: i32, x2: i32, y2: i32) void {
    if (sel.ob.x == -1 or sel.mode == SEL_EMPTY or sel.alt != isSet(MODE_ALTSCREEN)) return;
    var y = @max(y1 + term.scr, sel.nb.y);
    while (y <= @min(y2 + term.scr, sel.ne.y)) : (y += 1) {
        var px = x1;
        while (px <= x2) : (px += 1) {
            if (selected(px, y)) return selclear();
        }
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

// Parses the sequence in s, starting after "ESC [". Returns its length, or 0
// if it is incomplete or has parts that need csiparse().
fn csiparsefast(s: []const u8) usize {
    const e = &csiescseq;
    var i: usize = 0;
    e.priv = false;
    if (s.len > 0 and s[0] == '?') {
        e.priv = true;
        i = 1;
    }
    e.arg = @splat(0);
    e.sub = 0;
    var narg: usize = 0;
    var v: u32 = 0;
    while (i < s.len) : (i += 1) {
        const ch = s[i];
        switch (ch) {
            '0'...'9' => v = @min(v * 10 + (ch - '0'), ESC_ARG_MAX),
            ';', ':' => {
                if (narg == ESC_ARG_SIZ - 1) return 0;
                e.arg[narg] = @intCast(v);
                narg += 1;
                v = 0;
                if (ch == ':') e.sub |= @as(u32, 1) << @intCast(narg);
            },
            0x40...0x7e => {
                e.arg[narg] = @intCast(v);
                e.narg = narg + 1;
                e.mode = .{ ch, 0 };
                e.raw = s[0 .. i + 1];
                return i + 1;
            },
            else => return 0,
        }
    }
    return 0;
}

fn csiparse() void {
    const e = &csiescseq;
    var p: usize = 0;

    e.raw = e.buf[0..e.len];
    e.arg = @splat(0);
    e.sub = 0;
    e.narg = 0;
    e.priv = false;
    if (e.buf[0] == '?') {
        e.priv = true;
        p += 1;
    }
    e.buf[e.len] = 0;

    while (p < e.len) {
        var v: u32 = 0;
        while (e.buf[p] >= '0' and e.buf[p] <= '9') : (p += 1) v = @min(v * 10 + (e.buf[p] - '0'), ESC_ARG_MAX);
        // Parameters beyond what fits are read but dropped.
        if (e.narg < ESC_ARG_SIZ) {
            e.arg[e.narg] = @intCast(v);
            e.narg += 1;
        }
        if (e.buf[p] != ';' and e.buf[p] != ':') break;
        if (e.buf[p] == ':' and e.narg < ESC_ARG_SIZ) e.sub |= @as(u32, 1) << @intCast(e.narg);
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

// Blanks the other half of a wide character before cell xi is overwritten.
// The right half of a wide character. It looks the same but holds nothing.
inline fn dummycell(g: Glyph) Glyph {
    return .{ .mode = g.mode & ~(ATTR_WIDE | ATTR_BOXDRAW | ATTR_WRAP) | ATTR_WDUMMY, .fg = g.fg, .bg = g.bg };
}

inline fn splitwide(l: Line, xi: usize) void {
    const mode = l[xi].mode;
    if ((mode & (ATTR_WIDE | ATTR_WDUMMY)) == 0) return;
    if ((mode & ATTR_WIDE) != 0) {
        if (xi + 1 < term.col and (l[xi + 1].mode & ATTR_WDUMMY) != 0) {
            l[xi + 1].u = ' ';
            l[xi + 1].ext = 0;
            l[xi + 1].mode &= ~ATTR_WDUMMY;
        }
    } else if (xi > 0 and (l[xi - 1].mode & ATTR_WIDE) != 0) {
        l[xi - 1].u = ' ';
        l[xi - 1].ext = 0;
        l[xi - 1].mode &= ~ATTR_WIDE;
    }
}

fn tsetchar(u_in: Rune, attr: *const Glyph, px: i32, py: i32) void {
    var u = u_in;
    if (term.trantbl[idx(term.charset)] == CS_GRAPHIC0 and between(u, 0x41, 0x7e)) {
        if (vt100_0[u - 0x41]) |s| _ = utf8decode(s, &u);
    }

    const l = term.line[idx(py)];
    const xi = idx(px);
    splitwide(l, xi);
    touch(l, xi + 1);

    var g = attr.*;
    g.u = u;
    g.ext = 0;
    if (boxdraw.isboxdraw(u)) g.mode |= ATTR_BOXDRAW;
    l[xi] = g;
}

// Blanks cells a to b (exclusive) with the current colors.
fn clearcells(l: Line, a: usize, b: usize) void {
    const li = lineinfo(l);
    li.dirty = true;
    var g = blankcell();
    if (samecolors(g, term.c.attr)) {
        // Cells past used are like this already.
        if (b >= li.used) {
            if (a >= li.used) return;
            @memset(l[a..li.used], g);
            li.used = @intCast(a);
            return;
        }
    } else {
        g.fg = term.c.attr.fg;
        g.bg = term.c.attr.bg;
        li.used = @max(li.used, @as(u32, @intCast(b)));
    }
    @memset(l[a..b], g);
}

fn tclearregion(x1_in: i32, y1_in: i32, x2_in: i32, y2_in: i32) void {
    const x1 = limit(@min(x1_in, x2_in), 0, term.maxcol - 1);
    const x2 = limit(@max(x1_in, x2_in), 0, term.maxcol - 1);
    const y1 = limit(@min(y1_in, y2_in), 0, term.row - 1);
    const y2 = limit(@max(y1_in, y2_in), 0, term.row - 1);

    seloverwrite(x1, y1, x2, y2);

    for (term.line[idx(y1)..idx(y2 + 1)]) |l| {
        // Do not leave half of a wide character behind.
        if ((l[idx(x1)].mode & ATTR_WDUMMY) != 0) splitwide(l, idx(x1));
        if ((l[idx(x2)].mode & ATTR_WIDE) != 0) splitwide(l, idx(x2));
        clearcells(l, idx(x1), idx(x2 + 1));
    }
}

fn tdeletechar(n_in: i32) void {
    const n = limit(n_in, 0, term.col - term.c.x);
    if (n == 0) return;
    const dst = idx(term.c.x);
    const src = idx(term.c.x + n);
    const size = idx(term.col) - src;
    const l = term.line[idx(term.c.y)];

    seloverwrite(term.c.x, term.c.y, term.col - 1, term.c.y);
    if ((l[dst].mode & ATTR_WDUMMY) != 0) splitwide(l, dst);
    if (size > 0 and (l[src].mode & ATTR_WDUMMY) != 0) splitwide(l, src);
    @memmove(l[dst .. dst + size], l[src .. src + size]);
    tclearregion(term.col - n, term.c.y, term.col - 1, term.c.y);
}

fn tinsertblank(n_in: i32) void {
    const n = limit(n_in, 0, term.col - term.c.x);
    if (n == 0) return;
    const dst = idx(term.c.x + n);
    const src = idx(term.c.x);
    const size = idx(term.col) - dst;
    const l = term.line[idx(term.c.y)];

    seloverwrite(term.c.x, term.c.y, term.col - 1, term.c.y);
    if ((l[src].mode & ATTR_WDUMMY) != 0) splitwide(l, src);
    if (size > 0 and (l[src + size - 1].mode & ATTR_WIDE) != 0) splitwide(l, src + size - 1);
    @memmove(l[dst .. dst + size], l[src .. src + size]);
    touch(l, idx(term.col));
    tclearregion(term.c.x, term.c.y, term.c.x + n - 1, term.c.y);
}

fn tinsertblankline(n: i32) void {
    if (between(term.c.y, term.top, term.bot)) tscrolldown(term.c.y, n);
}

fn tdeleteline(n: i32) void {
    if (between(term.c.y, term.top, term.bot)) tscrollup(term.c.y, n, false);
}

fn csiarg(attr: *const [ESC_ARG_SIZ]c_int, i: usize) c_int {
    return if (i < ESC_ARG_SIZ) attr[i] else 0;
}

// Reads the color after a 38, 48 or 58 at npar: 2;r;g;b or 5;n, or the same
// with colons, where 2 may be followed by a color space: 2::r:g:b.
fn tdefcolor(attr: *const [ESC_ARG_SIZ]c_int, npar: *usize, l: usize) i32 {
    const at = npar.*;
    const colons = csisub(at + 1);
    var n: usize = 0;
    if (colons) {
        while (at + 1 + n < l and csisub(at + 1 + n)) n += 1;
        npar.* += n;
    }
    switch (csiarg(attr, at + 1)) {
        2 => {
            const p = if (colons and n >= 5) at + 3 else at + 2;
            if (p + 2 >= l or (colons and n < 4)) {
                std.debug.print("erresc(38): Incorrect number of parameters ({d})\n", .{at});
                return -1;
            }
            if (!colons) npar.* = at + 4;
            const r = csiarg(attr, p);
            const g = csiarg(attr, p + 1);
            const b = csiarg(attr, p + 2);
            if (r > 255 or g > 255 or b > 255) {
                std.debug.print("erresc: bad rgb color ({d},{d},{d})\n", .{ r, g, b });
                return -1;
            }
            return @intCast(truecolor(@intCast(r), @intCast(g), @intCast(b)));
        },
        5 => {
            if (at + 2 >= l or (colons and n < 2)) {
                std.debug.print("erresc(38): Incorrect number of parameters ({d})\n", .{at});
                return -1;
            }
            if (!colons) npar.* = at + 2;
            const v = csiarg(attr, at + 2);
            if (v > 255) {
                std.debug.print("erresc: bad fgcolor {d}\n", .{v});
                return -1;
            }
            return v;
        },
        else => {
            std.debug.print("erresc(38): gfx attr {d} unknown\n", .{csiarg(attr, at)});
            return -1;
        },
    }
}

/// Whether parameter i came after a colon.
inline fn csisub(i: usize) bool {
    return i < ESC_ARG_SIZ and (csiescseq.sub >> @intCast(i)) & 1 != 0;
}

fn tsetattr(attr: *const [ESC_ARG_SIZ]c_int, l: usize) void {
    const a = &term.c.attr;
    var i: usize = 0;
    while (i < l) : (i += 1) {
        // Left over from a parameter that does not use them.
        if (csisub(i)) continue;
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
            // 4:0 is no underline, 4:1 to 4:5 are styles of it
            4 => if (i + 1 < l and csisub(i + 1) and attr[i + 1] == 0) {
                a.mode &= ~ATTR_UNDERLINE;
            } else {
                a.mode |= ATTR_UNDERLINE;
            },
            5, 6 => {
                a.mode |= ATTR_BLINK;
                blinkseen = true;
            },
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
            // Underline color, which is not supported: skip its parameters.
            58 => _ = tdefcolor(attr, &i, l),
            59 => {},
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
                        if (set != alt) kscrolldown(&.{ .i = term.scr });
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
                if (term.c.y > 0) tclearregion(0, 0, term.col - 1, term.c.y - 1);
                tclearregion(0, term.c.y, term.c.x, term.c.y);
                clearimages(0, term.c.y - 1);
            },
            2 => {
                tclearregion(0, 0, term.col - 1, term.row - 1);
                clearimages(0, term.row - 1);
            },
            3 => {
                kscrolldown(&.{ .i = term.scr });
                hist.clear();
                // only the ones above the screen are left there
                clearscrolledimages();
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
            tscrolldown(term.top, arg[0]);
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

// Prints an escape sequence to stderr in one write.
fn dumpseq(intro: []const u8, seq: []const u8, end: []const u8) void {
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.writeAll(intro) catch {};
    for (seq) |ch| {
        // Leave room for the end.
        if (w.end + 16 > buf.len) {
            w.writeAll("...") catch {};
            break;
        }
        (if (isprint(ch))
            w.writeByte(ch)
        else if (ch == '\n')
            w.writeAll("(\\n)")
        else if (ch == '\r')
            w.writeAll("(\\r)")
        else if (ch == 0x1b)
            w.writeAll("(\\e)")
        else
            w.print("({x:0>2})", .{ch})) catch break;
    }
    w.writeAll(end) catch {};
    std.debug.print("{s}", .{w.buffered()});
}

fn csidump() void {
    dumpseq("ESC[", csiescseq.raw, "\n");
}

fn csireset() void {
    csiescseq.len = 0;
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
    const all = strescseq.buf[0..strescseq.len];
    const s = all[0 .. std.mem.findScalar(u8, all, 0) orelse all.len];
    dumpseq(&.{ 'E', 'S', 'C', strescseq.type }, s, "ESC\\\n");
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

fn strappend(s: []const u8) void {
    const e = &strescseq;
    if (!strreserve(e.len + s.len + 1)) return;
    @memcpy(e.buf[e.len .. e.len + s.len], s);
    e.len += s.len;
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
            childsignals();
            _ = c.execvp(arg.v[0], @ptrCast(@constCast(arg.v)));
            std.debug.print("flint: execvp {s}\n", .{std.mem.span(arg.v[0].?)});
            c.perror("failed");
            c._exit(1);
        },
        else => {},
    }

    _ = c.close(to[0]);
    var out: [16 << 10]u8 = undefined;
    var len: usize = 0;
    const lines = hist.len() + term.row;
    var wrapped = false;
    var n: i32 = 0;
    send: while (n < lines) : (n += 1) {
        const bp = if (n < hist.len()) hist.line(n) else term.line[idx(n - hist.len())];
        // One blank after the text keeps lines apart once a script joins them.
        const cells = @min(linelength(bp) + 1, term.col);
        if (linelength(bp) == 0) continue;
        for (bp[0..idx(cells)]) |g| {
            if ((g.mode & ATTR_WDUMMY) != 0) continue;
            if (len + buf.len + 1 > out.len) {
                if (xwrite(to[1], out[0..len]) < 0) break :send;
                len = 0;
            }
            const text = buf[0..glyphutf8(g, &buf)];
            @memcpy(out[len..][0..text.len], text);
            len += text.len;
        }
        wrapped = (bp[idx(cells - 1)].mode & ATTR_WRAP) != 0;
        if (!wrapped) {
            out[len] = '\n';
            len += 1;
        }
    } else {
        if (wrapped) {
            out[len] = '\n';
            len += 1;
        }
        _ = xwrite(to[1], out[0..len]);
    }
    _ = c.close(to[1]);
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
                tscrolldown(term.top, 1);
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
    if ((l[nx].mode & ATTR_WIDE) != 0) splitwide(l, nx);
    l[idx(g.x)].mode |= ATTR_WIDE;
    l[nx] = dummycell(l[idx(g.x)]);
    touch(l, nx + 1);
    g.wide = true;

    if (g.x + 2 < term.col) {
        tmoveto(g.x + 2, g.y);
    } else {
        tmoveto(g.x, g.y);
        term.c.state |= CURSOR_WRAPNEXT;
    }
    graphememark();
}

// Columns of each character as told by wcwidth(3), filled in as they come up.
const WIDTH_UNKNOWN = 3;
var widths: [0x20000 / 4]u8 = @splat(0xff);

fn runewidth(u: Rune) i32 {
    if (u < 0x7f) return 1;
    if (u >= 0x20000) return lookupwidth(u);
    const shift: u3 = @intCast((u & 3) * 2);
    const known = (widths[u >> 2] >> shift) & 3;
    if (known != WIDTH_UNKNOWN) return known;
    const w = lookupwidth(u);
    widths[u >> 2] = (widths[u >> 2] & ~(@as(u8, 3) << shift)) | (@as(u8, @intCast(w)) << shift);
    return w;
}

fn lookupwidth(u: Rune) i32 {
    const w = c.wcwidth(@bitCast(u));
    return if (w < 0) 1 else @min(w, 2);
}

// Handles one character in any state. twrite() has shorter ways for most.
fn tputc(u: Rune) void {
    var cbuf: [UTF_SIZ]u8 = undefined;
    var len: usize = 1;
    const control = iscontrol(u);
    const utf8 = isSet(MODE_UTF8) or isSet(MODE_SIXEL);
    if (utf8) {
        len = utf8encode(u, &cbuf);
    } else {
        cbuf[0] = @truncate(u);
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

            strappend(cbuf[0..len]);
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
            csiescseq.buf[csiescseq.len] = if (u < 0x100) @truncate(u) else '?';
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
    tputglyph(u, if (utf8) runewidth(u) else 1);
}

// Notes that the line of the cursor goes on in the next one.
fn markwrap() void {
    const l = term.line[idx(term.c.y)];
    l[idx(term.c.x)].mode |= ATTR_WRAP;
    touch(l, idx(term.c.x) + 1);
}

// Puts a printable character at the cursor.
fn tputglyph(u: Rune, width: i32) void {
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

    seltyped();

    var l = term.line[idx(term.c.y)];
    var gp = l + idx(term.c.x);
    if (isSet(MODE_WRAP) and (term.c.state & CURSOR_WRAPNEXT) != 0) {
        markwrap();
        tnewline(true);
        l = term.line[idx(term.c.y)];
        gp = l + idx(term.c.x);
    }

    if (isSet(MODE_INSERT) and term.c.x + width < term.col) {
        const cnt = idx(term.col - term.c.x - width);
        const w = idx(width);
        if ((gp[0].mode & ATTR_WDUMMY) != 0) splitwide(l, idx(term.c.x));
        if ((gp[cnt - 1].mode & ATTR_WIDE) != 0) splitwide(l, idx(term.c.x) + cnt - 1);
        @memmove(gp[w .. w + cnt], gp[0..cnt]);
        touch(l, idx(term.col));
    }

    if (term.c.x + width > term.col) {
        if (isSet(MODE_WRAP)) tnewline(true) else tmoveto(term.col - width, term.c.y);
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
            if ((gp[1].mode & ATTR_WIDE) != 0) splitwide(l, idx(term.c.x) + 1);
            gp[1] = dummycell(gp[0]);
            touch(l, idx(term.c.x) + 2);
        }
    }
    if (term.c.x + width < term.col) {
        tmoveto(term.c.x + width, term.c.y);
    } else {
        term.c.state |= CURSOR_WRAPNEXT;
    }
    graphememark();
}

// Drops the selection when something is printed into it.
inline fn seltyped() void {
    if (sel.ob.x == -1 or sel.alt != isSet(MODE_ALTSCREEN)) return;
    if (between(term.c.y + term.scr, sel.nb.y, sel.ne.y)) selclear();
}

const Bytes = @Vector(32, u8);

// Length of the printable ASCII that s starts with.
inline fn asciirun(s: []const u8) usize {
    var n: usize = 0;
    while (n + 32 <= s.len) : (n += 32) {
        const v: Bytes = s[n..][0..32].*;
        const bad: u32 = @bitCast(v -% @as(Bytes, @splat(0x20)) >= @as(Bytes, @splat(0x5f)));
        if (bad != 0) return n + @ctz(bad);
    }
    while (n < s.len and isprint(s[n])) n += 1;
    return n;
}

// Puts a run of printable ASCII at the cursor.
fn tputascii(s_in: []const u8) void {
    var s = s_in;
    if (isSet(MODE_INSERT) or grapheme.zwj or term.trantbl[idx(term.charset)] == CS_GRAPHIC0) {
        for (s) |ch| tputglyph(ch, 1);
        return;
    }
    const g0 = Glyph{ .mode = term.c.attr.mode, .fg = term.c.attr.fg, .bg = term.c.attr.bg };
    const attr = cellvec(&g0);
    const col = idx(term.col);
    while (true) {
        if ((term.c.state & CURSOR_WRAPNEXT) != 0) {
            if (isSet(MODE_WRAP)) {
                markwrap();
                tnewline(true);
            } else {
                // They all land on the last column.
                s = s[s.len - 1 ..];
            }
        }
        seltyped();
        const l = term.line[idx(term.c.y)];
        const xi = idx(term.c.x);
        const n = @min(s.len, col - xi);
        splitwide(l, xi);
        if (n > 1) splitwide(l, xi + n - 1);
        for (l[xi .. xi + n], s[0..n]) |*g, ch| {
            @as(*align(4) CellVec, @ptrCast(g)).* = attr | CellVec{ ch, 0, 0, 0 };
        }
        touch(l, xi + n);

        const last = xi + n - 1;
        if (last + 1 < col) {
            term.c.x = @intCast(last + 1);
            term.c.state &= ~CURSOR_WRAPNEXT;
        } else {
            term.c.x = @intCast(last);
            term.c.state |= CURSOR_WRAPNEXT;
        }
        s = s[n..];
        if (s.len == 0) {
            grapheme = .{ .valid = true, .x = @intCast(last), .y = term.c.y };
            graphememark();
            return;
        }
    }
}

// Decodes a well-formed multibyte character. Returns 0 for anything that is
// not one, which utf8decode() then sorts out.
inline fn utf8fast(s: []const u8, u: *Rune) usize {
    const b0: Rune = s[0];
    if (s.len < 4 or b0 < 0xc2 or b0 > 0xf4) return 0;
    const b1: Rune = s[1] ^ 0x80;
    const b2: Rune = s[2] ^ 0x80;
    const b3: Rune = s[3] ^ 0x80;
    if (b0 < 0xe0) {
        if (b1 > 0x3f) return 0;
        u.* = (b0 & 0x1f) << 6 | b1;
        return 2;
    }
    if (b0 < 0xf0) {
        if ((b1 | b2) > 0x3f) return 0;
        u.* = (b0 & 0x0f) << 12 | b1 << 6 | b2;
        return if (u.* < 0x800 or between(u.*, 0xd800, 0xdfff)) 0 else 3;
    }
    if ((b1 | b2 | b3) > 0x3f) return 0;
    u.* = (b0 & 0x07) << 18 | b1 << 12 | b2 << 6 | b3;
    return if (u.* < 0x10000 or u.* > 0x10ffff) 0 else 4;
}

// Interprets output of the program. Returns how much of buf was used; what
// is left is the start of a character whose rest has not arrived yet.
/// Prints the part of s that is plain text, up to the first character that
/// needs tputglyph() or is not for printing. Returns its length.
fn tputrun(s: []const u8) usize {
    if (isSet(MODE_INSERT) or !isSet(MODE_WRAP) or sel.ob.x != -1 or
        term.trantbl[idx(term.charset)] == CS_GRAPHIC0 or
        grapheme.zwj) return 0;

    const narrow = Glyph{ .mode = term.c.attr.mode, .fg = term.c.attr.fg, .bg = term.c.attr.bg };
    const attr = cellvec(&narrow);
    const dummy = dummycell(narrow);
    const col = idx(term.col);
    var l = term.line[idx(term.c.y)];
    var xi = idx(term.c.x);
    var full = (term.c.state & CURSOR_WRAPNEXT) != 0;
    var n: usize = 0;
    // Whether something was printed to this line, and the last character.
    var any = false;
    var last: usize = 0;
    while (n < s.len) {
        var u: Rune = s[n];
        var len: usize = 1;
        var width: usize = 1;
        if (!isprint(s[n])) {
            len = utf8fast(s[n..], &u);
            if (len == 0 or u < 0xa0 or between(u, 0x1F1E6, 0x1F3FF)) break;
            width = idx(runewidth(u));
            if (width == 0) break;
        }
        if (full or xi + width > col) {
            if (any) endrun(l, xi, last, full);
            if (width > col) break;
            if (full) markwrap();
            tnewline(true);
            l = term.line[idx(term.c.y)];
            xi = 0;
            full = false;
            any = false;
        }
        if (!any) splitwide(l, xi);
        any = true;
        var mode: u32 = 0;
        if (width == 2) {
            mode = ATTR_WIDE;
            l[xi + 1] = dummy;
        }
        if (boxdraw.isboxdraw(u)) mode |= ATTR_BOXDRAW;
        @as(*align(4) CellVec, @ptrCast(l + xi)).* = attr | CellVec{ u, mode, 0, 0 };
        last = xi;
        xi += width;
        full = xi == col;
        n += len;
    }
    if (any) endrun(l, xi, last, full);
    return n;
}

// Puts the cursor after what tputrun() printed up to column xi.
fn endrun(l: Line, xi: usize, last: usize, full: bool) void {
    // It may have covered the left half of a wide character.
    if (!full and (l[xi].mode & ATTR_WDUMMY) != 0) {
        l[xi].u = ' ';
        l[xi].ext = 0;
        l[xi].mode &= ~ATTR_WDUMMY;
    }
    touch(l, xi);
    term.c.x = @intCast(if (full) last else xi);
    if (full) term.c.state |= CURSOR_WRAPNEXT else term.c.state &= ~CURSOR_WRAPNEXT;
    grapheme = .{ .valid = true, .x = @intCast(last), .y = term.c.y, .wide = (l[last].mode & ATTR_WIDE) != 0 };
    graphememark();
}

fn twrite(buf: []const u8, show_ctrl: bool) usize {
    var n: usize = 0;
    while (n < buf.len) {
        var u: Rune = undefined;
        if (!show_ctrl) {
            if (isSet(MODE_SIXEL) and (term.esc & ESC_STR) != 0) {
                const e = n + capturerun(buf[n..]);
                if (e > n) {
                    sixelappend(buf[n..e]);
                    n = e;
                    continue;
                }
            } else if (term.esc == 0 and (term.mode & (MODE_UTF8 | MODE_PRINT | MODE_SIXEL)) == MODE_UTF8) {
                const b = buf[n];
                if (isprint(b)) {
                    const len = asciirun(buf[n..]);
                    tputascii(buf[n .. n + len]);
                    n += len;
                    continue;
                }
                if (b == 0x1b) {
                    if (n + 1 < buf.len and buf[n + 1] == '[') {
                        const len = csiparsefast(buf[n + 2 ..]);
                        if (len > 0) {
                            grapheme.valid = false;
                            csihandle();
                            n += len + 2;
                            continue;
                        }
                    }
                } else if (b < 0x20) {
                    grapheme.valid = false;
                    tcontrolcode(b);
                    n += 1;
                    continue;
                } else {
                    const run = tputrun(buf[n..]);
                    if (run > 0) {
                        n += run;
                        continue;
                    }
                    const len = utf8fast(buf[n..], &u);
                    if (len > 0 and u >= 0xa0) {
                        tputglyph(u, runewidth(u));
                        n += len;
                        continue;
                    }
                }
            } else if ((term.esc & ESC_STR) != 0 and strescseq.len > 0 and strescseq.type != 'P' and !isSet(MODE_PRINT)) {
                const len = asciirun(buf[n..]);
                if (len > 0) {
                    strappend(buf[n .. n + len]);
                    n += len;
                    continue;
                }
            }
        }

        var charsize: usize = 1;
        if (isSet(MODE_UTF8) and !isSet(MODE_SIXEL)) {
            charsize = utf8decode(buf[n..], &u);
            if (charsize == 0) break;
        } else {
            u = buf[n];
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

pub fn tresize(newcol: i32, row: i32) void {
    if (newcol < 1 or row < 1) {
        std.debug.print("tresize: error resizing to {d}x{d}\n", .{ newcol, row });
        return;
    }
    // Cells past the right edge are kept for when the window grows again.
    const oldcol = term.maxcol;
    const oldrow = term.row;
    const col = @max(newcol, oldcol);
    const first = oldrow == 0;
    if (!first) selclear();

    // Slide the screen up to keep the cursor in it.
    const slide: i32 = if (first) 0 else @max(0, term.c.y - row + 1);
    if (slide > 0) {
        const main = if (isSet(MODE_ALTSCREEN)) term.alt else term.line;
        for (main[0..idx(slide)]) |l| hist.push(l);
        for ([_][*]Line{ term.line, term.alt }) |ls| {
            for (ls[0..idx(slide)]) |l| linefree(l);
            std.mem.copyForwards(Line, ls[0..idx(oldrow - slide)], ls[idx(slide)..idx(oldrow)]);
        }
        shiftallimages(-slide);
    }
    const keep: i32 = @min(row, oldrow - slide);
    if (!first) {
        for ([_][*]Line{ term.line, term.alt }) |ls| {
            for (ls[idx(keep)..idx(oldrow - slide)]) |l| linefree(l);
        }
    }

    inline for (.{ &term.line, &term.alt }, .{ &term.linebase, &term.altbase }) |ls, base| {
        const new = xmalloc(Line, linecap(idx(row)));
        if (!first) {
            @memcpy(new[0..idx(keep)], ls.*[0..idx(keep)]);
            c.free(@ptrCast(base.*));
        }
        ls.* = new;
        base.* = new;
        for (ls.*[0..idx(row)], 0..) |*l, i| {
            if (i < keep) {
                if (col > oldcol) l.* = linealloc(l.*, idx(oldcol), idx(col));
            } else {
                l.* = linealloc(null, 0, idx(col));
            }
            const li = lineinfo(l.*);
            li.dirty = true;
            li.shown = -1;
        }
    }
    owner = xrealloc(?Line, if (first) null else owner, idx(row));
    @memset(owner[0..idx(row)], null);

    if (col > oldcol) {
        term.tabs = xrealloc(bool, if (first) null else term.tabs, idx(col));
        var bp = oldcol;
        @memset(term.tabs[idx(bp)..idx(col)], false);
        if (config.tabspaces > 0) {
            bp -= 1;
            while (bp > 0 and !term.tabs[idx(bp)]) bp -= 1;
            bp = @max(bp, 0) + @as(i32, @intCast(config.tabspaces));
            while (bp < col) : (bp += @intCast(config.tabspaces)) term.tabs[idx(bp)] = true;
        }
    }
    term.col = newcol;
    term.maxcol = col;
    term.row = row;
    tsetscroll(0, row - 1);
    tmoveto(term.c.x, term.c.y);
    for (&saved_cursors) |*sc| {
        sc.x = limit(sc.x, 0, newcol - 1);
        sc.y = limit(sc.y - slide, 0, row - 1);
    }
    term.scr = @min(term.scr, histlen());
    smoothreset();
}

pub fn resettitle() void {
    x.xsettitle(null);
}

// The line whose pixels are in each row of the window.
var owner: [*]?Line = undefined;

// What the cursor looked like when it was last drawn, and on which line.
const CursorView = struct {
    line: ?Line = null,
    x: i32 = 0,
    look: u32 = 0,
};
var drawncursor: CursorView = .{};
var drawnoffset: i32 = 0;

/// Forgets what is in the window, so that the next draw() draws all of it.
pub fn forgetdrawn() void {
    if (term.row == 0) return;
    @memset(owner[0..idx(term.row)], null);
    drawncursor = .{};
}

// Whether the pixels of l can be taken from another row.
fn drawnat(l: Line) ?i32 {
    const li = lineinfo(l);
    if (li.dirty or !between(li.shown, 0, term.row - 1)) return null;
    return if (owner[idx(li.shown)] == l) li.shown else null;
}

// Scrolls what is already in the window instead of drawing it again. Only
// done when all the lines that moved did so by the same distance.
fn movelines() void {
    var by: i32 = 0;
    var y: i32 = 0;
    while (y < term.row) : (y += 1) {
        const l = tline(y);
        if (owner[idx(y)] == l) continue;
        const from = drawnat(l) orelse continue;
        if (by == 0) by = from - y;
        if (from - y != by) return;
    }
    if (by == 0) return;

    // Go in the direction that reads every row before it is written.
    y = if (by > 0) 0 else term.row - 1;
    const step: i32 = if (by > 0) 1 else -1;
    while (between(y, 0, term.row - 1)) {
        const start = y;
        while (between(y, 0, term.row - 1)) : (y += step) {
            const l = tline(y);
            if (owner[idx(y)] == l or drawnat(l) == null) break;
        }
        const n: i32 = @intCast(@abs(y - start));
        if (n == 0) {
            y += step;
            continue;
        }
        const top = @min(start, y - step);
        x.xmoverows(top + by, top, n);
        // Only now: the rows of a block take their pixels from each other.
        for (idx(top)..idx(top + n)) |i| {
            const l = tline(@intCast(i));
            owner[i] = l;
            lineinfo(l).shown = @intCast(i);
        }
    }
}

pub fn draw() void {
    if (!x.xstartdraw()) return;

    var cx = term.c.x;
    const cl = term.line[idx(term.c.y)];
    if ((cl[idx(cx)].mode & ATTR_WDUMMY) != 0 and cx > 0) cx -= 1;

    // Redraw the lines the cursor leaves or changes on.
    const wantcursor = term.scr == 0 and scrollpx == 0;
    const cv: CursorView = if (wantcursor) .{ .line = cl, .x = cx, .look = x.xcursorlook() } else .{};
    if (!std.meta.eql(cv, drawncursor)) {
        if (drawncursor.line) |l| lineinfo(l).dirty = true;
        lineinfo(cl).dirty = true;
    }

    if (scrollpx != drawnoffset) forgetdrawn();
    drawnoffset = scrollpx;
    if (scrollpx > 0) x.xdrawline(tline(-1), -1, false);
    if (sel.ob.x == -1 and nimages == 0 and scrollpx == 0) movelines();

    if (nimages > 0) dirtyimagerows();
    var redrawcursor = false;
    for (0..idx(term.row)) |i| {
        const y: i32 = @intCast(i);
        const l = tline(y);
        const li = lineinfo(l);
        if (!li.dirty and owner[i] == l) continue;
        li.dirty = false;
        li.shown = y;
        owner[i] = l;
        x.xdrawline(l, y, false);
        if (l == cl) redrawcursor = true;
    }
    if (wantcursor and redrawcursor) x.xdrawcursor(cx, term.c.y, cl[idx(cx)]);
    drawncursor = cv;

    if (nimages > 0) {
        drawimages(true);
        drawimages(false);
    }
    x.xfinishdraw();

    if (config.ximspot_update_interval != 0) {
        var now: c.struct_timespec = undefined;
        _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now);
        if (timediff(now, term.last_ximspot_update) > @as(f64, @floatFromInt(config.ximspot_update_interval))) {
            x.xximspot(cx, term.c.y);
            term.last_ximspot_update = now;
        }
    }
}

pub fn redraw() void {
    forgetdrawn();
    draw();
}

const MAX_IMAGES = 256;
const MAX_SIXEL_DATA = 64 * 1024 * 1024;

pub const Image = struct {
    pixmap: *x.Pixmap,
    /// The part of it that is shown.
    srcx: i32,
    srcy: i32,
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
    switch (capture) {
        .sixel => sixelfinish(),
        .kitty => if (!sixeloverflow) kitty.handle(if (sixelbuf) |b| b[0..sixellen] else &.{}),
    }
    sixellen = 0;
    if (sixelcap > 1024 * 1024) {
        c.free(sixelbuf);
        sixelbuf = null;
        sixelcap = 0;
    }
}

fn issixelterm(b: u8) bool {
    return b == 0x07 or b == 0x18 or b == 0x1a or b == 0x1b or (b >= 0x80 and b <= 0x9f);
}

// Length of the image data that s starts with.
fn capturerun(s: []const u8) usize {
    var n: usize = 0;
    while (n < s.len) {
        // Nearly all of it is printable.
        const k = asciirun(s[n..]);
        n += k;
        if (n == s.len or issixelterm(s[n])) return n;
        n += 1;
    }
    return n;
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
    if (sixeloverflow or sixellen == 0) return;
    const img = sixel.decode(sixelbuf.?[0..sixellen], sixeltransparent) orelse return;
    placeimage(img, .{});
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
    images[i].pixmap.unref();
    const kid = images[i].kid;
    std.mem.copyForwards(Image, images[i .. nimages - 1], images[i + 1 .. nimages]);
    nimages -= 1;
    if (kid != 0) kitty.unplaced(kid);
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
    /// What to show of the image; all of it if the width is 0.
    srcx: u32 = 0,
    srcy: u32 = 0,
    srcw: u32 = 0,
    srch: u32 = 0,
};

/// Puts an image at the cursor. Takes over a reference to it.
pub fn placeimage(pixmap: *x.Pixmap, pl: Placement) void {
    if (pl.kid != 0 and pl.pid != 0) {
        var i = nimages;
        while (i > 0) {
            i -= 1;
            if (images[i].kid == pl.kid and images[i].pid == pl.pid) deleteimage(i);
        }
    }
    if (nimages == MAX_IMAGES) deleteimage(0);
    images[nimages] = .{
        .pixmap = pixmap,
        .srcx = @intCast(pl.srcx),
        .srcy = @intCast(pl.srcy),
        .width = @intCast(if (pl.srcw == 0) pixmap.w else pl.srcw),
        .height = @intCast(if (pl.srcw == 0) pixmap.h else pl.srch),
        .col = term.c.x,
        .row = term.c.y,
        .alt = isSet(MODE_ALTSCREEN),
        .xoff = pl.xoff,
        .yoff = pl.yoff,
        .kid = pl.kid,
        .pid = pl.pid,
        .z = pl.z,
    };
    const rows = imagerows(&images[nimages]);
    const cols = imagecols(&images[nimages]);
    nimages += 1;
    dirtyimage(&images[nimages - 1]);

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

fn clearscrolledimages() void {
    var i = nimages;
    while (i > 0) {
        i -= 1;
        if (!images[i].alt and images[i].row + imagerows(&images[i]) <= 0) deleteimage(i);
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
    const l = tline(y);
    return lineinfo(l).dirty or owner[idx(y)] != l;
}

fn dirtyimagerows() void {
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
    var order: [MAX_IMAGES]u16 = undefined;
    for (0..nimages) |i| {
        var j = i;
        while (j > 0 and images[order[j - 1]].z > images[i].z) : (j -= 1) order[j] = order[j - 1];
        order[j] = @intCast(i);
    }
    var textrows: [2]i32 = .{ std.math.maxInt(i32), -1 };
    const cell = x.xcellsize();
    for (order[0..nimages]) |oi| {
        const img = &images[oi];
        if (!imgdraw[oi] or (img.z < 0) != below) continue;
        const rows = visiblerows(img) orelse continue;
        const row = img.row + term.scr;
        x.xdrawimage(img.pixmap, img.srcx, img.srcy, img.width, img.height, img.col * cell.w + img.xoff, row * cell.h + img.yoff + scrollpx);
        textrows = .{ @min(textrows[0], rows[0]), @max(textrows[1], rows[1]) };
    }
    if (below) {
        var y = textrows[0];
        while (y <= textrows[1]) : (y += 1) x.xdrawline(tline(y), y, true);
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
