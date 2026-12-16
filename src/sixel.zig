const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");

pub const Image = struct {
    pixels: [*]u32,
    width: u32,
    height: u32,

    pub fn deinit(self: Image) void {
        c.free(self.pixels);
    }
};

const MAX_DIM = 8192;
const MAX_PIXELS = 4096 * 4096;

fn pct(v: u32) u32 {
    const m: u32 = @min(v, 100);
    return (m * 255 + 50) / 100;
}

fn rgb(r: u32, g: u32, b: u32) u32 {
    return 0xff000000 | r << 16 | g << 8 | b;
}

fn huetorgb(p: f64, q: f64, t_in: f64) f64 {
    var t = t_in;
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1.0 / 6.0) return p + (q - p) * 6 * t;
    if (t < 1.0 / 2.0) return q;
    if (t < 2.0 / 3.0) return p + (q - p) * (2.0 / 3.0 - t) * 6;
    return p;
}

fn hls(h: u32, l: u32, s: u32) u32 {
    const hue = @as(f64, @floatFromInt((h + 240) % 360)) / 360.0;
    const lum = @as(f64, @floatFromInt(@min(l, 100))) / 100.0;
    const sat = @as(f64, @floatFromInt(@min(s, 100))) / 100.0;
    if (sat == 0) {
        const v: u32 = @intFromFloat(@round(lum * 255));
        return rgb(v, v, v);
    }
    const q = if (lum < 0.5) lum * (1 + sat) else lum + sat - lum * sat;
    const p = 2 * lum - q;
    const r: u32 = @intFromFloat(@round(huetorgb(p, q, hue + 1.0 / 3.0) * 255));
    const g: u32 = @intFromFloat(@round(huetorgb(p, q, hue) * 255));
    const b: u32 = @intFromFloat(@round(huetorgb(p, q, hue - 1.0 / 3.0) * 255));
    return rgb(r, g, b);
}

const default_palette = [16]u32{
    rgb(pct(0), pct(0), pct(0)),
    rgb(pct(20), pct(20), pct(80)),
    rgb(pct(80), pct(13), pct(13)),
    rgb(pct(20), pct(80), pct(20)),
    rgb(pct(80), pct(20), pct(80)),
    rgb(pct(20), pct(80), pct(80)),
    rgb(pct(80), pct(80), pct(20)),
    rgb(pct(53), pct(53), pct(53)),
    rgb(pct(26), pct(26), pct(26)),
    rgb(pct(33), pct(33), pct(60)),
    rgb(pct(60), pct(26), pct(26)),
    rgb(pct(33), pct(60), pct(33)),
    rgb(pct(60), pct(33), pct(60)),
    rgb(pct(33), pct(60), pct(60)),
    rgb(pct(60), pct(60), pct(33)),
    rgb(pct(80), pct(80), pct(80)),
};

const Decoder = struct {
    palette: [256]u32,
    pix: ?[*]u32 = null,
    stride: usize = 0,
    rows: usize = 0,
    x: usize = 0,
    y: usize = 0,
    color: u32,
    width: usize = 0,
    height: usize = 0,
    overflow: bool = false,

    fn ensure(d: *Decoder, w: usize, h: usize) bool {
        if (w <= d.stride and h <= d.rows) return true;
        if (w > MAX_DIM or h > MAX_DIM) {
            d.overflow = true;
            return false;
        }
        const nw: usize = @min(MAX_DIM, @max(w, d.stride * 2, 64));
        const nh: usize = @min(MAX_DIM, @max(h, d.rows * 2, 64));
        if (nw * nh > MAX_PIXELS) {
            d.overflow = true;
            return false;
        }
        const np: [*]u32 = @ptrCast(@alignCast(c.calloc(nw * nh, @sizeOf(u32)) orelse {
            d.overflow = true;
            return false;
        }));
        if (d.pix) |old| {
            for (0..d.rows) |r| @memcpy(np[r * nw ..][0..d.stride], old[r * d.stride ..][0..d.stride]);
            c.free(old);
        }
        d.pix = np;
        d.stride = nw;
        d.rows = nh;
        return true;
    }

    inline fn put(d: *Decoder, bits: u8, rep: usize) void {
        if (bits != 0) {
            const top: usize = 7 - @as(usize, @clz(bits));
            if (!d.ensure(d.x + rep, d.y + top + 1)) return;
            const stride = d.stride;
            const col = d.color;
            var row = d.pix.? + d.y * stride + d.x;
            if (rep == 1) {
                var m = bits;
                while (m != 0) {
                    if ((m & 1) != 0) row[0] = col;
                    m >>= 1;
                    row += stride;
                }
            } else {
                var m = bits;
                while (m != 0) {
                    if ((m & 1) != 0) @memset(row[0..rep], col);
                    m >>= 1;
                    row += stride;
                }
            }
            d.height = @max(d.height, d.y + top + 1);
        }
        d.x += rep;
    }
};

fn params(data: []const u8, i: *usize, out: []u32) usize {
    var n: usize = 0;
    var cur: u32 = 0;
    var have = false;
    while (i.* < data.len) : (i.* += 1) {
        const ch = data[i.*];
        if (ch >= '0' and ch <= '9') {
            cur = cur *| 10 +| (ch - '0');
            have = true;
        } else if (ch == ';') {
            if (n < out.len) out[n] = cur;
            n += 1;
            cur = 0;
            have = false;
        } else {
            break;
        }
    }
    if (have or n > 0) {
        if (n < out.len) out[n] = cur;
        n += 1;
    }
    return @min(n, out.len);
}

pub fn decode(data: []const u8, transparent: bool) ?Image {
    var d = Decoder{ .palette = undefined, .color = default_palette[0] };
    @memcpy(d.palette[0..16], &default_palette);
    @memset(d.palette[16..256], rgb(0, 0, 0));
    d.color = d.palette[0];

    var rw: usize = 0;
    var rh: usize = 0;
    var i: usize = 0;
    while (i < data.len and !d.overflow) {
        const ch = data[i];
        i += 1;
        switch (ch) {
            '"' => {
                var p: [4]u32 = .{ 0, 0, 0, 0 };
                const n = params(data, &i, &p);
                if (n >= 4 and p[2] > 0 and p[3] > 0) {
                    rw = @min(p[2], MAX_DIM);
                    rh = @min(p[3], MAX_DIM);
                    _ = d.ensure(rw, rh);
                }
            },
            '#' => {
                var p: [5]u32 = .{ 0, 0, 0, 0, 0 };
                const n = params(data, &i, &p);
                if (n == 0) continue;
                const reg = p[0] & 0xff;
                if (n >= 5) {
                    d.palette[reg] = switch (p[1]) {
                        1 => hls(p[2], p[3], p[4]),
                        2 => rgb(pct(p[2]), pct(p[3]), pct(p[4])),
                        else => d.palette[reg],
                    };
                }
                d.color = d.palette[reg];
            },
            '!' => {
                var p: [1]u32 = .{0};
                _ = params(data, &i, &p);
                const rep: usize = @max(1, @min(p[0], MAX_DIM));
                if (i < data.len and data[i] >= 0x3f and data[i] <= 0x7e) {
                    d.put(data[i] - 0x3f, rep);
                    i += 1;
                }
            },
            '$' => {
                d.width = @max(d.width, @min(d.x, MAX_DIM));
                d.x = 0;
            },
            '-' => {
                d.width = @max(d.width, @min(d.x, MAX_DIM));
                d.x = 0;
                d.y += 6;
                if (d.y >= MAX_DIM) d.overflow = true;
            },
            0x3f...0x7e => d.put(ch - 0x3f, 1),
            else => {},
        }
    }
    d.width = @max(d.width, @min(d.x, MAX_DIM));

    const w = @max(d.width, rw);
    const h = @max(d.height, rh);
    if (w == 0 or h == 0 or !d.ensure(w, h)) {
        if (d.pix) |p| c.free(p);
        return null;
    }
    const pix = d.pix.?;

    if (d.stride == w) {
        if (!transparent) {
            const bg = d.palette[0];
            for (pix[0 .. w * h]) |*px| {
                if (px.* == 0) px.* = bg;
            }
        }
        return .{ .pixels = pix, .width = @intCast(w), .height = @intCast(h) };
    }

    const bg = if (transparent) 0 else d.palette[0];
    for (0..h) |r| {
        const srow = pix[r * d.stride ..][0..w];
        const drow = pix[r * w ..][0..w];
        if (transparent) {
            if (r > 0) std.mem.copyForwards(u32, drow, srow);
        } else {
            for (0..w) |col_i| {
                const s = srow[col_i];
                drow[col_i] = if (s == 0) bg else s;
            }
        }
    }
    const shrunk: [*]u32 = if (c.realloc(pix, w * h * @sizeOf(u32))) |p| @ptrCast(@alignCast(p)) else pix;
    return .{ .pixels = shrunk, .width = @intCast(w), .height = @intCast(h) };
}
