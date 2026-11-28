const flint = @import("flint.zig");
const config = @import("config.zig");
const d = @import("boxdraw_data.zig");

const Glyph = flint.Glyph;
const Rune = flint.Rune;

inline fn div(n: i32, dd: i32) i32 {
    return @divTrunc(n + @divTrunc(dd, 2), dd);
}

pub fn isboxdraw(u: Rune) bool {
    const block = u & ~@as(Rune, 0xff);
    return (config.boxdraw and block == 0x2500 and d.boxdata[u & 0xff] != 0) or
        (config.boxdraw_braille and block == 0x2800);
}

pub fn boxdrawindex(g: *const Glyph) u16 {
    if (config.boxdraw_braille and (g.u & ~@as(Rune, 0xff)) == 0x2800)
        return d.BRL | @as(u16, @truncate(g.u & 0xff));
    if (config.boxdraw_bold and (g.mode & flint.ATTR_BOLD) != 0)
        return d.BDB | d.boxdata[g.u & 0xff];
    return d.boxdata[g.u & 0xff];
}

pub fn drawboxes(pt: anytype, x0: i32, y: i32, cw: i32, ch: i32, specs: anytype, len: i32) void {
    var x = x0;
    var i: usize = 0;
    while (i < len) : (i += 1) {
        drawbox(pt, x, y, cw, ch, @truncate(specs[i].glyph));
        x += cw;
    }
}

fn drawbox(pt: anytype, x: i32, y: i32, w: i32, h: i32, bd: u16) void {
    const cat = bd & ~(d.BDB | 0xff);
    const data: i32 = bd & 0xff;
    if ((bd & (d.BDL | d.BDA)) != 0) {
        drawboxlines(pt, x, y, w, h, bd);
    } else if (cat == d.BBD) {
        const dd = div(data * h, 8);
        pt.rect(x, y + dd, w, h - dd);
    } else if (cat == d.BBU) {
        pt.rect(x, y, w, div(data * h, 8));
    } else if (cat == d.BBL) {
        pt.rect(x, y, div(data * w, 8), h);
    } else if (cat == d.BBR) {
        const dd = div(data * w, 8);
        pt.rect(x + dd, y, w - dd, h);
    } else if (cat == d.BBQ) {
        const w2 = div(w, 2);
        const h2 = div(h, 2);
        if ((bd & d.TL) != 0) pt.rect(x, y, w2, h2);
        if ((bd & d.TR) != 0) pt.rect(x + w2, y, w - w2, h2);
        if ((bd & d.BL) != 0) pt.rect(x, y + h2, w2, h - h2);
        if ((bd & d.BR) != 0) pt.rect(x + w2, y + h2, w - w2, h - h2);
    } else if ((bd & d.BBS) != 0) {
        pt.shade(x, y, w, h, data);
    } else if (cat == d.BRL) {
        const w1 = div(w, 2);
        const h1 = div(h, 4);
        const h2 = div(h, 2);
        const h3 = div(3 * h, 4);

        if ((bd & 1) != 0) pt.rect(x, y, w1, h1);
        if ((bd & 2) != 0) pt.rect(x, y + h1, w1, h2 - h1);
        if ((bd & 4) != 0) pt.rect(x, y + h2, w1, h3 - h2);
        if ((bd & 8) != 0) pt.rect(x + w1, y, w - w1, h1);
        if ((bd & 16) != 0) pt.rect(x + w1, y + h1, w - w1, h2 - h1);
        if ((bd & 32) != 0) pt.rect(x + w1, y + h2, w - w1, h3 - h2);
        if ((bd & 64) != 0) pt.rect(x, y + h3, w1, h - h3);
        if ((bd & 128) != 0) pt.rect(x + w1, y + h3, w - w1, h - h3);
    }
}

fn drawboxlines(pt: anytype, x: i32, y: i32, w: i32, h: i32, bd: u16) void {
    const mwh: i32 = @min(w, h);
    const base_s: i32 = @max(1, div(mwh, 8));
    const bold = (bd & d.BDB) != 0 and mwh >= 6;
    const s: i32 = if (bold) @max(base_s + 1, div(3 * base_s, 2)) else base_s;
    const w2 = div(w - s, 2);
    const h2 = div(h - s, 2);

    const light = bd & (d.LL | d.LU | d.LR | d.LD);
    const double_ = bd & (d.DL | d.DU | d.DR | d.DD);

    if (light != 0) {
        const arc = (bd & d.BDA) != 0;
        const multi_light = (light & (light -% 1)) != 0;
        const multi_double = (double_ & (double_ -% 1)) != 0;
        const dd: i32 = if (arc or (multi_double and !multi_light)) -s else 0;

        if ((bd & d.LL) != 0) pt.rect(x, y + h2, w2 + s + dd, s);
        if ((bd & d.LU) != 0) pt.rect(x + w2, y, s, h2 + s + dd);
        if ((bd & d.LR) != 0) pt.rect(x + w2 - dd, y + h2, w - w2 + dd, s);
        if ((bd & d.LD) != 0) pt.rect(x + w2, y + h2 - dd, s, h - h2 + dd);
    }

    if (double_ != 0) {
        const dl = (bd & d.DL) != 0;
        const du = (bd & d.DU) != 0;
        const dr = (bd & d.DR) != 0;
        const ddn = (bd & d.DD) != 0;
        if (dl) {
            const p: i32 = if (ddn) -s else 0;
            const n: i32 = if (du) -s else if (ddn) s else 0;
            pt.rect(x, y + h2 + s, w2 + s + p, s);
            pt.rect(x, y + h2 - s, w2 + s + n, s);
        }
        if (du) {
            const p: i32 = if (dl) -s else 0;
            const n: i32 = if (dr) -s else if (dl) s else 0;
            pt.rect(x + w2 - s, y, s, h2 + s + p);
            pt.rect(x + w2 + s, y, s, h2 + s + n);
        }
        if (dr) {
            const p: i32 = if (du) -s else 0;
            const n: i32 = if (ddn) -s else if (du) s else 0;
            pt.rect(x + w2 - p, y + h2 - s, w - w2 + p, s);
            pt.rect(x + w2 - n, y + h2 + s, w - w2 + n, s);
        }
        if (ddn) {
            const p: i32 = if (dr) -s else 0;
            const n: i32 = if (dl) -s else if (dr) s else 0;
            pt.rect(x + w2 + s, y + h2 - p, s, h - h2 + p);
            pt.rect(x + w2 - s, y + h2 - n, s, h - h2 + n);
        }
    }
}
