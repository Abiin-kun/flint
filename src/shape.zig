//! Ligatures and character clusters, with HarfBuzz. That library and its
//! dependencies are only loaded once there is something for them to do: most
//! text in most fonts is drawn one character at a time.

const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");
const dynlib = @import("dynlib.zig");

pub const Glyph = struct {
    glyph: u32,
    /// Which of the characters it stands for; the first of them.
    cell: u16,
    dx: i16,
    dy: i16,
};

const Hb = struct {
    hb_buffer_create: *const @TypeOf(c.hb_buffer_create),
    hb_buffer_reset: *const @TypeOf(c.hb_buffer_reset),
    hb_buffer_add_codepoints: *const @TypeOf(c.hb_buffer_add_codepoints),
    hb_buffer_set_direction: *const @TypeOf(c.hb_buffer_set_direction),
    hb_buffer_guess_segment_properties: *const @TypeOf(c.hb_buffer_guess_segment_properties),
    hb_buffer_get_glyph_infos: *const @TypeOf(c.hb_buffer_get_glyph_infos),
    hb_buffer_get_glyph_positions: *const @TypeOf(c.hb_buffer_get_glyph_positions),
    hb_shape: *const @TypeOf(c.hb_shape),
    hb_ft_font_create: *const @TypeOf(c.hb_ft_font_create),
    hb_font_destroy: *const @TypeOf(c.hb_font_destroy),
};

var hb: ?Hb = null;
var hbtried = false;
var hbbuf: ?*c.hb_buffer_t = null;

fn loadhb() ?*const Hb {
    if (!hbtried) {
        hbtried = true;
        hb = dynlib.load(Hb, &.{ "libharfbuzz.so.0", "libharfbuzz.so" });
        if (hb) |*h| hbbuf = h.hb_buffer_create();
    }
    return if (hb) |*h| h else null;
}

// Results are kept in a table that is indexed by their hash.
const Entry = struct {
    owner: ?*const Shaper = null,
    runes: []u32 = &.{},
    glyphs: []Glyph = &.{},
};
var cache: [512]Entry = @splat(.{});

/// Empties the cache. Has to be called when fonts are closed.
pub fn forget() void {
    for (&cache) |*e| freeentry(e);
}

fn freeentry(e: *Entry) void {
    if (e.runes.len > 0) c.free(e.runes.ptr);
    if (e.glyphs.len > 0) c.free(e.glyphs.ptr);
    e.* = .{};
}

/// What is needed for shaping text in a font.
pub const Shaper = struct {
    /// The glyphs that some rule applies to, one bit each.
    covered: ?[]u32 = null,
    all: bool = false,
    font: ?*c.hb_font_t = null,

    pub fn free(s: *Shaper) void {
        if (s.covered) |v| {
            if (v.len > 0) c.free(v.ptr);
        }
        if (s.font) |f| hb.?.hb_font_destroy(f);
        s.* = .{};
    }

    /// Whether the font may replace a glyph depending on what follows it.
    pub fn mayshape(s: *Shaper, face: c.FT_Face, glyph: u32) bool {
        if (s.covered == null) {
            s.covered = &.{};
            findcovered(s, face);
        }
        if (s.all) return true;
        const v = s.covered.?;
        return glyph / 32 < v.len and v[glyph / 32] >> @intCast(glyph % 32) & 1 != 0;
    }

    /// Finds the glyphs for some text. A cluster is a single cell: what does
    /// not fit in it is left out. Returns nothing if HarfBuzz is missing.
    pub fn shape(s: *Shaper, face: c.FT_Face, runes: []const u32, cluster: bool) []const Glyph {
        const h = loadhb() orelse return &.{};
        var hash = std.hash.Wyhash.init(@intFromPtr(s));
        hash.update(std.mem.sliceAsBytes(runes));
        const e = &cache[@intCast(hash.final() % cache.len)];
        if (e.owner == s and std.mem.eql(u32, e.runes, runes)) return e.glyphs;
        freeentry(e);

        if (s.font == null) s.font = h.hb_ft_font_create(face, null) orelse return &.{};
        h.hb_buffer_reset(hbbuf);
        h.hb_buffer_add_codepoints(hbbuf, runes.ptr, @intCast(runes.len), 0, @intCast(runes.len));
        h.hb_buffer_set_direction(hbbuf, c.HB_DIRECTION_LTR);
        if (cluster) h.hb_buffer_guess_segment_properties(hbbuf);
        h.hb_shape(s.font, hbbuf, null, 0);
        var n: c_uint = 0;
        const info = h.hb_buffer_get_glyph_infos(hbbuf, &n);
        const pos = h.hb_buffer_get_glyph_positions(hbbuf, &n);
        if (n == 0) return &.{};

        const out = flint.xmalloc(Glyph, n);
        var k: usize = 0;
        var pen: i32 = 0;
        for (info[0..n], pos[0..n], 0..) |gi, p, i| {
            const cell: u16 = @intCast(gi.cluster);
            const first = i == 0 or !cluster and info[i - 1].cluster != gi.cluster;
            if (first) pen = 0;
            // Only glyphs that take no room of their own go on top of the
            // first one. A sequence the font cannot join (an emoji it lacks)
            // shows that instead of spilling into the next cells.
            if (first or p.x_advance == 0 and gi.codepoint != 0) {
                out[k] = .{ .glyph = gi.codepoint, .cell = cell, .dx = 0, .dy = 0 };
                if (!first) {
                    out[k].dx = @truncate((pen + p.x_offset + 32) >> 6);
                    out[k].dy = @truncate((p.y_offset + 32) >> 6);
                }
                k += 1;
            }
            pen += p.x_advance;
        }
        // The font lacks the character the cluster was looked up for.
        if (cluster and out[0].glyph == 0) {
            c.free(out);
            return &.{};
        }

        const key = flint.xmalloc(u32, runes.len);
        @memcpy(key[0..runes.len], runes);
        // Shrunk to what is used, so that its length can tell it from none.
        e.* = .{ .owner = s, .runes = key[0..runes.len], .glyphs = out[0..k] };
        return e.glyphs;
    }
};

// The features that HarfBuzz applies to all text. Others are off.
const features = [_]*const [4]u8{
    "rvrn", "ltra", "ltrm", "rand", "ccmp", "locl", "rlig", "calt",
    "clig", "liga", "rclt", "abvm", "blwm",
};

const Table = struct {
    data: []const u8,

    fn get16(t: Table, at: usize) usize {
        return if (at + 2 <= t.data.len) std.mem.readInt(u16, t.data[at..][0..2], .big) else 0;
    }

    fn get32(t: Table, at: usize) usize {
        return if (at + 4 <= t.data.len) std.mem.readInt(u32, t.data[at..][0..4], .big) else 0;
    }
};

// Reads from the font's substitution table which glyphs a rule can start at.
fn findcovered(s: *Shaper, face: c.FT_Face) void {
    const gsub = 'G' << 24 | 'S' << 16 | 'U' << 8 | 'B';
    const morx = 'm' << 24 | 'o' << 16 | 'r' << 8 | 'x';
    var len: c.FT_ULong = 0;
    if (c.FT_Load_Sfnt_Table(face, gsub, 0, null, &len) != 0 or len < 10) {
        // Apple's format for the same thing.
        len = 0;
        s.all = c.FT_Load_Sfnt_Table(face, morx, 0, null, &len) == 0 and len > 0;
        return;
    }
    const data = flint.xmalloc(u8, len);
    defer c.free(data);
    if (c.FT_Load_Sfnt_Table(face, gsub, 0, data, &len) != 0) return;
    const t = Table{ .data = data[0..len] };

    const nlookups = t.get16(t.get16(8));
    const lookups = flint.xmalloc(bool, nlookups + 1);
    defer c.free(lookups);
    // Variations can swap features for others.
    const variations = t.get16(2) >= 1 and t.get32(10) != 0;
    @memset(lookups[0..nlookups], variations);

    const list = t.get16(6);
    for (0..t.get16(list)) |i| {
        const rec = list + 2 + i * 6;
        if (rec + 6 > t.data.len) break;
        const wanted = for (features) |f| {
            if (std.mem.eql(u8, t.data[rec..][0..4], f)) break true;
        } else isrequired(t, i);
        if (!wanted) continue;
        const feature = list + t.get16(rec + 4);
        for (0..t.get16(feature + 2)) |k| {
            const l = t.get16(feature + 4 + k * 2);
            if (l < nlookups) lookups[l] = true;
        }
    }

    const nglyphs: usize = @intCast(face.*.num_glyphs);
    const n = (nglyphs + 31) / 32;
    const bits = flint.xmalloc(u32, n + 1)[0 .. n + 1];
    @memset(bits, 0);
    s.covered = bits;
    const base = t.get16(8);
    for (0..nlookups) |i| {
        if (!lookups[i]) continue;
        const lookup = base + t.get16(base + 2 + i * 2);
        for (0..t.get16(lookup + 4)) |k| {
            var kind = t.get16(lookup);
            var sub = lookup + t.get16(lookup + 6 + k * 2);
            if (kind == 7) {
                kind = t.get16(sub + 2);
                sub += t.get32(sub + 4);
            }
            const format = t.get16(sub);
            const cov = if (kind == 5 and format == 3)
                t.get16(sub + 6)
            else if (kind == 6 and format == 3)
                // After the glyphs to look back at.
                t.get16(sub + 4 + t.get16(sub + 2) * 2 + 2)
            else
                t.get16(sub + 2);
            addcoverage(t, sub + cov, bits);
        }
    }
}

fn addcoverage(t: Table, at: usize, bits: []u32) void {
    const n = t.get16(at + 2);
    if (t.get16(at) == 1) {
        for (0..n) |i| addglyphs(t.get16(at + 4 + i * 2), t.get16(at + 4 + i * 2), bits);
    } else {
        for (0..n) |i| addglyphs(t.get16(at + 4 + i * 6), t.get16(at + 6 + i * 6), bits);
    }
}

fn addglyphs(first: usize, last: usize, bits: []u32) void {
    var g = first;
    while (g <= last) : (g += 1) {
        if (g / 32 < bits.len) bits[g / 32] |= @as(u32, 1) << @intCast(g % 32);
    }
}

// Whether some script always applies feature i, whatever it is called.
fn isrequired(t: Table, i: usize) bool {
    const list = t.get16(4);
    for (0..t.get16(list)) |k| {
        const script = list + t.get16(list + 2 + k * 6 + 4);
        const default = t.get16(script);
        if (default != 0 and t.get16(script + default + 2) == i) return true;
        for (0..t.get16(script + 2)) |j| {
            const lang = script + t.get16(script + 4 + j * 6 + 4);
            if (t.get16(lang + 2) == i) return true;
        }
    }
    return false;
}
