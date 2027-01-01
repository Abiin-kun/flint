//! Scrollback. Lines that scroll off the top are packed into a ring buffer:
//! only the cells in use, one byte per character where possible, with the
//! attributes stored once per run. Reading unpacks them again.

const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");
const config = @import("config.zig");

const Glyph = flint.Glyph;
const Line = flint.Line;

const Record = extern struct {
    cells: u16,
    /// The last cell carries ATTR_WRAP.
    wrap: u16,
};

const Run = extern struct {
    mode: u16,
    /// Number of cells, and how they are stored in the top bits.
    len: u16,
    fg: u32,
    bg: u32,

    const MAX = 0x3fff;
    /// A byte each: the low one of u.
    const BYTES = 0;
    /// Four bytes each: u, and above it the bits of mode in PERCELL.
    const WORDS = 1 << 14;
    /// Like WORDS, followed by ext.
    const CLUSTERS = 2 << 14;
};

// These differ from cell to cell in text that looks the same otherwise.
const PERCELL = flint.ATTR_WIDE | flint.ATTR_WDUMMY | flint.ATTR_BOXDRAW;
const SHIFT = 31 - @as(comptime_int, std.math.log2_int(u16, PERCELL));

comptime {
    // They have to fit above the largest code point.
    std.debug.assert((@as(u64, PERCELL) << SHIFT) < 1 << 32);
    std.debug.assert((@as(u64, PERCELL & (~PERCELL + 1)) << SHIFT) > 0x10ffff);
}

const Cluster = extern struct { u: u32 align(2), ext: u16 };

/// Most bytes a line of n cells can take.
fn bound(n: usize) usize {
    return @sizeOf(Record) + n * (@sizeOf(Run) + @sizeOf(Cluster));
}

inline fn put(comptime T: type, p: [*]u8, v: T) void {
    @as(*align(1) T, @ptrCast(p)).* = v;
}

inline fn get(comptime T: type, p: [*]const u8) T {
    return @as(*align(1) const T, @ptrCast(p)).*;
}

pub fn History(comptime MAX: usize) type {
    return struct {
        const Self = @This();

        buf: []u8 = &.{},
        /// Where each line starts in buf; a ring of count entries from first.
        off: [*]u32 = undefined,
        offcap: usize = 0,
        first: usize = 0,
        count: usize = 0,
        head: usize = 0,
        /// Lines ever added; numbers them for the unpacked ones below.
        total: u64 = 0,

        /// Unpacked lines: enough for a screenful plus a partial row.
        views: [*]Line = undefined,
        viewnum: [*]u64 = undefined,
        nviews: usize = 0,
        viewcols: usize = 0,

        pub fn len(h: *const Self) i32 {
            return @intCast(h.count);
        }

        /// Forgets every line and gives their memory back.
        pub fn clear(h: *Self) void {
            if (h.buf.len > 0) c.free(h.buf.ptr);
            h.buf = &.{};
            h.first = 0;
            h.count = 0;
            h.head = 0;
            h.freeviews();
        }

        pub fn freeviews(h: *Self) void {
            if (h.nviews == 0) return;
            for (h.views[0..h.nviews]) |l| flint.linefree(l);
            c.free(@ptrCast(h.views));
            c.free(@ptrCast(h.viewnum));
            h.nviews = 0;
        }

        inline fn slot(h: *const Self, i: usize) usize {
            const s = h.first + i;
            return if (s >= h.offcap) s - h.offcap else s;
        }

        /// Makes sure need bytes can be written at head.
        fn reserve(h: *Self, need: usize) void {
            if (h.count == 0) {
                h.head = 0;
                if (need <= h.buf.len) return;
            } else {
                const tail = h.off[h.first];
                if (h.head > tail) {
                    if (h.buf.len - h.head >= need) return;
                    if (tail > need) {
                        h.head = 0;
                        return;
                    }
                } else if (tail - h.head > need) return;
            }

            const cap = @max(h.buf.len + h.buf.len / 2, h.buf.len + need, 16 << 10);
            const new = flint.xmalloc(u8, cap);
            var at: usize = 0;
            for (0..h.count) |i| {
                const s = h.slot(i);
                const n = size(h.buf.ptr + h.off[s]);
                @memcpy(new[at .. at + n], h.buf[h.off[s] .. h.off[s] + n]);
                h.off[s] = @intCast(at);
                at += n;
            }
            if (h.buf.len > 0) c.free(h.buf.ptr);
            h.buf = new[0..cap];
            h.head = at;
        }

        fn growindex(h: *Self) void {
            const cap = @min(@max(h.offcap * 2, 128), MAX);
            const new = flint.xmalloc(u32, cap);
            for (0..h.count) |i| new[i] = h.off[h.slot(i)];
            if (h.offcap > 0) c.free(@ptrCast(h.off));
            h.off = new;
            h.offcap = cap;
            h.first = 0;
        }

        /// Adds l as the newest line, dropping the oldest when full.
        pub fn push(h: *Self, l: Line) void {
            if (h.count == MAX) {
                h.first = h.slot(1);
                h.count -= 1;
            } else if (h.count == h.offcap) {
                h.growindex();
            }
            const n: usize = @min(flint.lineinfo(l).used, std.math.maxInt(u16));
            h.reserve(bound(n));
            h.off[h.slot(h.count)] = @intCast(h.head);
            h.head += pack(h.buf.ptr + h.head, l, n);
            h.count += 1;
            h.total += 1;
        }

        /// Line i, counted from the oldest. Stays valid while the lines
        /// around it are looked at.
        pub fn line(h: *Self, i: i32) Line {
            const cols: usize = @intCast(flint.term.maxcol);
            const rows: usize = @intCast(flint.term.row);
            if (h.nviews != rows + 2 or h.viewcols != cols) {
                h.freeviews();
                h.nviews = rows + 2;
                h.viewcols = cols;
                h.views = flint.xmalloc(Line, h.nviews);
                h.viewnum = flint.xmalloc(u64, h.nviews);
                for (0..h.nviews) |k| {
                    h.views[k] = flint.linealloc(null, 0, cols);
                    h.viewnum[k] = std.math.maxInt(u64);
                }
            }
            if (i < 0 or i >= h.count) {
                // Above the oldest line; only ever a partial row.
                const l = h.views[h.nviews - 1];
                h.viewnum[h.nviews - 1] = std.math.maxInt(u64);
                @memset(l[0..cols], flint.blankcell());
                flint.lineinfo(l).* = .{ .used = 0, .shown = -1, .dirty = true };
                return l;
            }
            const k: usize = @intCast(i);
            const num = h.total - h.count + k;
            const v: usize = @intCast(num % (h.nviews - 1));
            const l = h.views[v];
            if (h.viewnum[v] != num) {
                h.viewnum[v] = num;
                unpack(l, h.buf.ptr + h.off[h.slot(k)], cols);
            }
            return l;
        }
    };
}

inline fn cellsize(r: Run) usize {
    return switch (r.len & ~@as(u16, Run.MAX)) {
        Run.BYTES => 1,
        Run.WORDS => 4,
        else => @sizeOf(Cluster),
    };
}

const Cells = @Vector(32, u32);

inline fn load8(l: [*]const Glyph) Cells {
    return @as(*align(4) const Cells, @ptrCast(l)).*;
}

inline fn eight(v: flint.CellVec) Cells {
    const two = std.simd.join(v, v);
    const four = std.simd.join(two, two);
    return std.simd.join(four, four);
}

// Every fourth element of the cells: the same field of each.
inline fn field(cells: Cells, comptime i: i32) @Vector(8, u32) {
    return @shuffle(u32, cells, undefined, [8]i32{ i, 4 + i, 8 + i, 12 + i, 16 + i, 20 + i, 24 + i, 28 + i });
}

// Whether the cells from e on have the same bits as want where mask is set.
inline fn same8(l: Line, e: usize, mask: flint.CellVec, want: flint.CellVec) bool {
    return @reduce(.Or, (load8(l + e) & eight(mask)) ^ eight(want)) == 0;
}

inline fn same1(l: Line, e: usize, mask: flint.CellVec, want: flint.CellVec) bool {
    return @reduce(.Or, (flint.cellvec(&l[e]) & mask) ^ want) == 0;
}

fn pack(out: [*]u8, l: Line, n: usize) usize {
    const wrap = n > 0 and (l[n - 1].mode & flint.ATTR_WRAP) != 0;
    put(Record, out, .{ .cells = @intCast(n), .wrap = @intFromBool(wrap) });
    var p = out + @sizeOf(Record);
    if (wrap) l[n - 1].mode &= ~flint.ATTR_WRAP;
    defer if (wrap) {
        l[n - 1].mode |= flint.ATTR_WRAP;
    };

    // What the cells of a run have in common: all but the low byte of u, or
    // all but u and some bits of mode.
    const bytes: flint.CellVec = .{ 0xffffff00, 0xffffffff, 0xffffffff, 0xffffffff };
    const words: flint.CellVec = .{ 0, 0xffffffff & ~@as(u32, PERCELL), 0xffffffff, 0xffffffff };
    var i: usize = 0;
    while (i < n) {
        const first = l[i];
        const max = @min(n, i + Run.MAX);
        const data = p + @sizeOf(Run);
        var run = Run{ .mode = first.mode, .len = 0, .fg = first.fg, .bg = first.bg };
        var e = i;
        if (first.u < 0x100 and first.ext == 0) {
            const want = flint.cellvec(&l[i]) & bytes;
            while (e + 8 <= max and same8(l, e, bytes, want)) : (e += 8)
                data[e - i ..][0..8].* = @as(@Vector(8, u8), @truncate(field(load8(l + e), 0)));
            while (e < max and same1(l, e, bytes, want)) : (e += 1) data[e - i] = @truncate(l[e].u);
        }
        // Spaces and digits between other characters would not pay off as a
        // run of their own, so a short one turns into the other kind.
        const mixed = e - i < 8 and e < max and l[e].u >= 0x100 and l[e].ext == 0 and
            same1(l, e, words, flint.cellvec(&l[i]) & words);
        if (mixed or e == i) {
            e = i;
            run.mode = first.mode & ~PERCELL;
            const want = flint.cellvec(&l[i]) & words;
            if (first.ext == 0) {
                run.len = Run.WORDS;
                const percell: @Vector(8, u32) = @splat(PERCELL);
                while (e + 8 <= max and same8(l, e, words, want)) : (e += 8) {
                    const cells = load8(l + e);
                    put(@Vector(8, u32), data + (e - i) * 4, field(cells, 0) | (field(cells, 1) & percell) << @splat(SHIFT));
                }
                while (e < max and same1(l, e, words, want)) : (e += 1) put(u32, data + (e - i) * 4, word(l[e]));
            } else {
                run.len = Run.CLUSTERS;
                const any: flint.CellVec = words & flint.CellVec{ 0, 0xffff, 0xffffffff, 0xffffffff };
                while (e < max and l[e].ext != 0 and same1(l, e, any, want & any)) : (e += 1)
                    put(Cluster, data + (e - i) * @sizeOf(Cluster), .{ .u = word(l[e]), .ext = l[e].ext });
            }
        }
        run.len |= @intCast(e - i);
        put(Run, p, run);
        p = data + (e - i) * cellsize(run);
        i = e;
    }
    return @intFromPtr(p) - @intFromPtr(out);
}

inline fn word(g: Glyph) u32 {
    return g.u | @as(u32, g.mode & PERCELL) << SHIFT;
}

/// Bytes a packed line takes.
fn size(rec: [*]const u8) usize {
    const n = get(Record, rec).cells;
    var p = rec + @sizeOf(Record);
    var i: usize = 0;
    while (i < n) {
        const r = get(Run, p);
        const cells: usize = r.len & Run.MAX;
        p += @sizeOf(Run) + cells * cellsize(r);
        i += cells;
    }
    return @intFromPtr(p) - @intFromPtr(rec);
}

fn unpack(l: Line, rec: [*]const u8, cols: usize) void {
    const hdr = get(Record, rec);
    const n: usize = @min(hdr.cells, cols);
    var p = rec + @sizeOf(Record);
    var i: usize = 0;
    while (i < n) {
        const r = get(Run, p);
        p += @sizeOf(Run);
        const cells: usize = r.len & Run.MAX;
        const each = cellsize(r);
        for (0..@min(cells, n - i)) |k| {
            const g = &l[i + k];
            g.* = .{ .mode = r.mode, .fg = r.fg, .bg = r.bg };
            const at = p + k * each;
            if (each == 1) {
                g.u = at[0];
            } else {
                const v = get(u32, at);
                g.u = v & 0x1fffff;
                g.mode |= @as(u16, @truncate(v >> SHIFT)) & PERCELL;
                if (each == @sizeOf(Cluster)) g.ext = get(Cluster, at).ext;
            }
        }
        p += cells * each;
        i += cells;
    }
    if (hdr.wrap != 0 and hdr.cells <= cols) l[n - 1].mode |= flint.ATTR_WRAP;
    @memset(l[n..cols], flint.blankcell());
    flint.lineinfo(l).* = .{ .used = @intCast(n), .shown = -1, .dirty = true };
}
