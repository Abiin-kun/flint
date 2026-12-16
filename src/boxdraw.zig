const flint = @import("flint.zig");
const config = @import("config.zig");
const d = @import("boxdraw_data.zig");

const Glyph = flint.Glyph;
const Rune = flint.Rune;

inline fn div(n: i32, dd: i32) i32 {
    return @divTrunc(n + @divTrunc(dd, 2), dd);
}

const BoxMetrics = struct {
    s_norm: i32,
    w2_norm: i32,
    h2_norm: i32,
    s_bold: i32,
    w2_bold: i32,
    h2_bold: i32,

    fn init(w: i32, h: i32) BoxMetrics {
        const mwh: i32 = @min(w, h);
        const base_s: i32 = @max(1, div(mwh, 8));
        const sb: i32 = if (mwh >= 6) @max(base_s + 1, div(3 * base_s, 2)) else base_s;
        return .{
            .s_norm = base_s,
            .w2_norm = div(w - base_s, 2),
            .h2_norm = div(h - base_s, 2),
            .s_bold = sb,
            .w2_bold = div(w - sb, 2),
            .h2_bold = div(h - sb, 2),
        };
    }
};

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
    const ulen: usize = @intCast(@max(0, len));
    if (ulen == 0) return;
    const m = BoxMetrics.init(cw, ch);
    var x = x0;
    var i: usize = 0;
    while (i < ulen) {
        const bd: u16 = @truncate(specs[i].glyph);
        const cat = bd & ~(d.BDB | 0xff);
        const data: i32 = bd & 0xff;

        // Coalesce horizontal runs of identical full-width horizontal boxdraw glyphs
        if (bd == (d.BDL | d.LH) or bd == (d.BDL | d.BDB | d.LH)) {
            var run: usize = 1;
            while (i + run < ulen and @as(u16, @truncate(specs[i + run].glyph)) == bd) : (run += 1) {}
            const bold = (bd & d.BDB) != 0;
            const s = if (bold) m.s_bold else m.s_norm;
            const h2 = if (bold) m.h2_bold else m.h2_norm;
            const rw: i32 = @as(i32, @intCast(run)) * cw;
            pt.rect(x, y + h2, rw, s);
            x += rw;
            i += run;
            continue;
        }
        if (bd == (d.BDL | d.DH) or bd == (d.BDL | d.BDB | d.DH)) {
            var run: usize = 1;
            while (i + run < ulen and @as(u16, @truncate(specs[i + run].glyph)) == bd) : (run += 1) {}
            const bold = (bd & d.BDB) != 0;
            const s = if (bold) m.s_bold else m.s_norm;
            const h2 = if (bold) m.h2_bold else m.h2_norm;
            const rw: i32 = @as(i32, @intCast(run)) * cw;
            pt.rect(x, y + h2 - s, rw, s);
            pt.rect(x, y + h2 + s, rw, s);
            x += rw;
            i += run;
            continue;
        }
        if (cat == d.BBD) {
            var run: usize = 1;
            while (i + run < ulen and @as(u16, @truncate(specs[i + run].glyph)) == bd) : (run += 1) {}
            const dd = div(data * ch, 8);
            const rw: i32 = @as(i32, @intCast(run)) * cw;
            pt.rect(x, y + dd, rw, ch - dd);
            x += rw;
            i += run;
            continue;
        }
        if (cat == d.BBU) {
            var run: usize = 1;
            while (i + run < ulen and @as(u16, @truncate(specs[i + run].glyph)) == bd) : (run += 1) {}
            const rw: i32 = @as(i32, @intCast(run)) * cw;
            pt.rect(x, y, rw, div(data * ch, 8));
            x += rw;
            i += run;
            continue;
        }
        if ((bd & d.BBS) != 0) {
            var run: usize = 1;
            while (i + run < ulen and @as(u16, @truncate(specs[i + run].glyph)) == bd) : (run += 1) {}
            const rw: i32 = @as(i32, @intCast(run)) * cw;
            pt.shade(x, y, rw, ch, data);
            x += rw;
            i += run;
            continue;
        }

        drawbox(pt, x, y, cw, ch, bd, m);
        x += cw;
        i += 1;
    }
}

fn drawbox(pt: anytype, x: i32, y: i32, w: i32, h: i32, bd: u16, m: BoxMetrics) void {
    const cat = bd & ~(d.BDB | 0xff);
    const data: i32 = bd & 0xff;
    if ((bd & (d.BDL | d.BDA)) != 0) {
        drawboxlines(pt, x, y, w, h, bd, m);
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

fn drawboxlines(pt: anytype, x: i32, y: i32, w: i32, h: i32, bd: u16, m: BoxMetrics) void {
    const bold = (bd & d.BDB) != 0;
    const s = if (bold) m.s_bold else m.s_norm;
    const w2 = if (bold) m.w2_bold else m.w2_norm;
    const h2 = if (bold) m.h2_bold else m.h2_norm;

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
