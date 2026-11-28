const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");

const Glyph = flint.Glyph;

const KEEP = std.math.maxInt(c.hb_codepoint_t);

pub fn Shaper(comptime Font: type, comptime lockface: fn (Font) c.FT_Face, comptime unlockface: fn (Font) void) type {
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

        pub fn transform(specs: anytype, glyphs: [*]Glyph, n: usize, x: i32, y: i32) void {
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
