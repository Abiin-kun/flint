const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");

const Glyph = flint.Glyph;

const KEEP = std.math.maxInt(c.hb_codepoint_t);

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
        var cache: ?[*]Match = null;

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
        }

        fn find(match: Font) *c.hb_font_t {
            if (cache) |cc| {
                for (cc[0..len]) |m| {
                    if (m.match == match) return m.font;
                }
            }
            const cc = flint.xrealloc(Match, cache, len + 1);
            cache = cc;
            const face = lockface(match);
            const font = c.hb_ft_font_create(face, null) orelse flint.die("Failed to load Harfbuzz font.", .{});
            cc[len] = .{ .match = match, .font = font };
            len += 1;
            return font;
        }

        pub fn transform(specs: [*]Spec, glyphs: [*]Glyph, n: usize, x: i32, y: i32) void {
            if (n == 0) return;

            var start: usize = 0;
            var length: usize = 1;
            var gstart: usize = 0;
            const codepoints: [*]c.hb_codepoint_t = @ptrCast(@alignCast(c.calloc(n, @sizeOf(c.hb_codepoint_t)) orelse
                flint.die("calloc: {s}\n", .{flint.strerr()})));
            defer c.free(codepoints);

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
                    segment(specs[start].font, glyphs, codepoints, gstart, length);
                    length = 1;
                    start = specidx;
                    gstart = i;
                } else {
                    length += 1;
                }
                specidx += 1;
            }

            segment(specs[start].font, glyphs, codepoints, gstart, length);

            specidx = 0;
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
            const buffer = c.hb_buffer_create();
            defer c.hb_buffer_destroy(buffer);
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

        fn segment(font_in: Font, string: [*]const Glyph, codepoints: [*]c.hb_codepoint_t, start: usize, length: usize) void {
            const font = find(font_in);

            const buffer = c.hb_buffer_create();
            defer c.hb_buffer_destroy(buffer);
            c.hb_buffer_set_direction(buffer, c.HB_DIRECTION_LTR);

            for (start..start + length) |i| {
                var rune: c.hb_codepoint_t = string[i].u;
                if ((string[i].mode & flint.ATTR_WDUMMY) != 0) rune = 0x0020;
                c.hb_buffer_add_codepoints(buffer, &rune, 1, 0, 1);
            }

            c.hb_shape(font, buffer, null, 0);

            var count: c_uint = 0;
            const info = c.hb_buffer_get_glyph_infos(buffer, &count);

            for (0..length) |i| {
                codepoints[start + i] = if (i < count) info[i].codepoint else KEEP;
            }
        }
    };
}
