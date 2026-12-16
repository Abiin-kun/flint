const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");

const Glyph = flint.Glyph;

const KEEP = std.math.maxInt(c.hb_codepoint_t);

// ASCII punctuation/operator characters that can participate in programming ligatures.
const liga_punct_mask: u128 = blk: {
    var m: u128 = 0;
    for ("!#$%&*+-./:<=>?@\\^|~_") |ch| {
        m |= @as(u128, 1) << ch;
    }
    break :blk m;
};

inline fn isLigaPunct(u: u32) bool {
    return u < 128 and ((liga_punct_mask >> @intCast(u)) & 1) != 0;
}

// addextra(specs, i, glyph, dx, dy) draws one more glyph in the cell of
// specs[i], offset by (dx, dy) pixels: the combining marks of a cluster.
pub fn Shaper(
    comptime Font: type,
    comptime lockface: fn (Font) c.FT_Face,
    comptime unlockface: fn (Font) void,
    comptime Spec: type,
    comptime addextra: fn ([*]Spec, usize, c_uint, f64, f64) void,
) type {
    return struct {
        const Match = struct {
            match: Font,
            font: *c.hb_font_t,
        };

        var len: usize = 0;
        var cap: usize = 0;
        var cache: ?[*]Match = null;
        var last_match: ?Font = null;
        var last_font: ?*c.hb_font_t = null;
        var shbuf: ?*c.hb_buffer_t = null;
        var cp_heap: ?[*]c.hb_codepoint_t = null;
        var cp_cap: usize = 0;

        pub fn unload() void {
            if (cache) |cc| {
                for (cc[0..len]) |m| {
                    c.hb_font_destroy(m.font);
                    unlockface(m.match);
                }
                c.free(cc);
                cache = null;
            }
            len = 0;
            cap = 0;
            last_match = null;
            last_font = null;
            if (shbuf) |b| {
                c.hb_buffer_destroy(b);
                shbuf = null;
            }
            if (cp_heap) |p| {
                c.free(p);
                cp_heap = null;
                cp_cap = 0;
            }
        }

        fn getbuf() *c.hb_buffer_t {
            if (shbuf) |b| {
                c.hb_buffer_clear_contents(b);
                return b;
            }
            const b = c.hb_buffer_create() orelse flint.die("hb_buffer_create failed\n", .{});
            shbuf = b;
            return b;
        }

        fn find(match: Font) *c.hb_font_t {
            if (last_match) |lm| {
                if (lm == match) return last_font.?;
            }
            if (cache) |cc| {
                for (cc[0..len]) |m| {
                    if (m.match == match) {
                        last_match = match;
                        last_font = m.font;
                        return m.font;
                    }
                }
            }
            if (len >= cap) {
                cap = @max(cap * 2, 8);
                cache = flint.xrealloc(Match, cache, cap);
            }
            const cc = cache.?;
            const face = lockface(match);
            const font = c.hb_ft_font_create(face, null) orelse flint.die("Failed to load Harfbuzz font.", .{});
            cc[len] = .{ .match = match, .font = font };
            len += 1;
            last_match = match;
            last_font = font;
            return font;
        }

        fn needsShaping(string: [*]const Glyph, start: usize, length: usize) bool {
            if (length <= 1) return false;
            if ((string[start].mode & flint.ATTR_BOXDRAW) != 0) return false;
            var prev_punct = false;
            for (start..start + length) |i| {
                const u = string[i].u;
                if (u >= 0x80) return true;
                const punct = isLigaPunct(u);
                if (punct and prev_punct) return true;
                prev_punct = punct;
            }
            return false;
        }

        pub fn transform(specs: [*]Spec, glyphs: [*]Glyph, n: usize, x: i32, y: i32) void {
            if (n == 0) return;

            var cp_stack: [512]c.hb_codepoint_t = undefined;
            const codepoints: [*]c.hb_codepoint_t = if (n <= cp_stack.len)
                &cp_stack
            else blk: {
                if (n > cp_cap) {
                    cp_cap = @max(cp_cap * 2, n);
                    cp_heap = flint.xrealloc(c.hb_codepoint_t, cp_heap, cp_cap);
                }
                break :blk cp_heap.?;
            };

            var start: usize = 0;
            var length: usize = 1;
            var gstart: usize = 0;
            var any_shaped = false;

            var i: usize = 1;
            var specidx: usize = 1;
            while (i < n) : (i += 1) {
                if ((glyphs[i].mode & flint.ATTR_WDUMMY) != 0) {
                    length += 1;
                    continue;
                }

                const xi: i32 = @intCast(i);
                const xg: i32 = @intCast(gstart);
                if (specs[specidx].font != specs[start].font or
                    flint.attrcmp(glyphs[gstart], glyphs[i]) or
                    flint.selected(x + xi, y) != flint.selected(x + xg, y))
                {
                    if (segment(specs[start].font, glyphs, codepoints, gstart, length)) any_shaped = true;
                    length = 1;
                    start = specidx;
                    gstart = i;
                } else {
                    length += 1;
                }
                specidx += 1;
            }

            if (segment(specs[start].font, glyphs, codepoints, gstart, length)) any_shaped = true;

            specidx = 0;
            if (!any_shaped) {
                for (0..n) |g| {
                    if ((glyphs[g].mode & flint.ATTR_WDUMMY) != 0) continue;
                    if (glyphs[g].ext != 0 and (glyphs[g].mode & flint.ATTR_BOXDRAW) == 0) {
                        cluster(specs, specidx, glyphs[g]);
                    }
                    specidx += 1;
                }
                return;
            }

            for (0..n) |g| {
                if ((glyphs[g].mode & flint.ATTR_WDUMMY) != 0) continue;
                if (glyphs[g].ext != 0 and (glyphs[g].mode & flint.ATTR_BOXDRAW) == 0) {
                    cluster(specs, specidx, glyphs[g]);
                    specidx += 1;
                    continue;
                }
                if ((glyphs[g].mode & flint.ATTR_BOXDRAW) != 0 or codepoints[g] == KEEP) {
                    specidx += 1;
                    continue;
                }
                if (codepoints[g] != specs[specidx].glyph)
                    glyphs[g].mode |= flint.ATTR_LIGA;
                specs[specidx].glyph = @intCast(codepoints[g]);
                specidx += 1;
            }
        }

        // Shapes a cell holding several codepoints on its own, in the font
        // found for its first one: emoji sequences become the one glyph the
        // font has for them, and combining marks are placed over their base.
        fn cluster(specs: [*]Spec, specidx: usize, g: Glyph) void {
            const extra = flint.clusterrunes(g.ext);
            var runes: [64]c.hb_codepoint_t = undefined;
            const n = @min(extra.len + 1, runes.len);
            runes[0] = g.u;
            for (1..n) |i| runes[i] = extra[i - 1];

            const font = find(specs[specidx].font);
            const buffer = getbuf();
            c.hb_buffer_add_codepoints(buffer, &runes, @intCast(n), 0, @intCast(n));
            c.hb_buffer_set_direction(buffer, c.HB_DIRECTION_LTR);
            c.hb_buffer_guess_segment_properties(buffer);
            c.hb_shape(font, buffer, null, 0);

            var count: c_uint = 0;
            const info = c.hb_buffer_get_glyph_infos(buffer, &count);
            var pcount: c_uint = 0;
            const pos = c.hb_buffer_get_glyph_positions(buffer, &pcount);
            if (count == 0 or pcount < count) return;

            if (info[0].codepoint != 0) specs[specidx].glyph = @intCast(info[0].codepoint);

            // Only glyphs that take no room of their own are drawn on top;
            // a sequence the font cannot join (an emoji it lacks) shows
            // its first glyph instead of spilling into the next cells.
            var pen: i32 = pos[0].x_advance;
            for (1..count) |i| {
                const p = pos[i];
                if (p.x_advance == 0 and info[i].codepoint != 0) {
                    const dx = @as(f64, @floatFromInt(pen + p.x_offset)) / 64.0;
                    const dy = @as(f64, @floatFromInt(p.y_offset)) / 64.0;
                    addextra(specs, specidx, info[i].codepoint, dx, dy);
                }
                pen += p.x_advance;
            }
        }

        fn segment(font_in: Font, string: [*]const Glyph, codepoints: [*]c.hb_codepoint_t, start: usize, length: usize) bool {
            if (!needsShaping(string, start, length)) {
                @memset(codepoints[start .. start + length], KEEP);
                return false;
            }

            const font = find(font_in);
            const buffer = getbuf();
            c.hb_buffer_set_direction(buffer, c.HB_DIRECTION_LTR);

            var runes: [512]c.hb_codepoint_t = undefined;
            var off: usize = 0;
            while (off < length) {
                const chunk = @min(length - off, runes.len);
                for (0..chunk) |k| {
                    const g = string[start + off + k];
                    runes[k] = if ((g.mode & flint.ATTR_WDUMMY) != 0) 0x0020 else g.u;
                }
                c.hb_buffer_add_codepoints(buffer, &runes, @intCast(chunk), 0, @intCast(chunk));
                off += chunk;
            }

            c.hb_shape(font, buffer, null, 0);

            var count: c_uint = 0;
            const info = c.hb_buffer_get_glyph_infos(buffer, &count);

            for (0..length) |i| {
                codepoints[start + i] = if (i < count) info[i].codepoint else KEEP;
            }
            return true;
        }
    };
}
