const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");
const be = @import("backend.zig");

const MAX_STORED = 128;
const MAX_STORE_BYTES = 320 * 1024 * 1024;
const MAX_PAYLOAD = 128 * 1024 * 1024;
const MAX_DIM = 10000;
const MAX_PLACE_DIM = 8192;

const Stored = struct {
    id: u32,
    number: u32,
    w: u32,
    h: u32,
    pixels: [*]u32,
    serial: u64,
};

var store: [MAX_STORED]Stored = undefined;
var nstore: usize = 0;
var serial: u64 = 0;
var nextid: u32 = 0xF0000000;

const Cmd = struct {
    a: u8 = 't',
    t: u8 = 'd',
    o: u8 = 0,
    d: u8 = 'a',
    q: u32 = 0,
    f: u32 = 32,
    m: u32 = 0,
    s: u32 = 0,
    v: u32 = 0,
    S: u32 = 0,
    O: u32 = 0,
    i: u32 = 0,
    I: u32 = 0,
    p: u32 = 0,
    x: u32 = 0,
    y: u32 = 0,
    w: u32 = 0,
    h: u32 = 0,
    X: u32 = 0,
    Y: u32 = 0,
    c: u32 = 0,
    r: u32 = 0,
    C: u32 = 0,
    U: u32 = 0,
    z: i32 = 0,
};

const Err = error{ ENOENT, EINVAL, EBADF, ENODATA, EFBIG, ENOMEM, ENOTSUP };

var chunking = false;
var chunkcmd: Cmd = .{};
var payload: ?[*]u8 = null;
var paylen: usize = 0;
var paycap: usize = 0;
var payoverflow = false;
var b64acc: u32 = 0;
var b64bits: u5 = 0;

pub fn reset() void {
    for (store[0..nstore]) |s| c.free(s.pixels);
    nstore = 0;
    chunking = false;
    c.free(payload);
    payload = null;
    paycap = 0;
    payreset();
}

fn parseu32(v: []const u8) u32 {
    return std.fmt.parseInt(u32, v, 10) catch 0;
}

fn parsecmd(ctrl: []const u8) Cmd {
    var cmd = Cmd{};
    var it = std.mem.splitScalar(u8, ctrl, ',');
    while (it.next()) |kv| {
        if (kv.len < 3 or kv[1] != '=') continue;
        const v = kv[2..];
        switch (kv[0]) {
            'a' => cmd.a = v[0],
            't' => cmd.t = v[0],
            'o' => cmd.o = v[0],
            'd' => cmd.d = v[0],
            'q' => cmd.q = parseu32(v),
            'f' => cmd.f = parseu32(v),
            'm' => cmd.m = parseu32(v),
            's' => cmd.s = parseu32(v),
            'v' => cmd.v = parseu32(v),
            'S' => cmd.S = parseu32(v),
            'O' => cmd.O = parseu32(v),
            'i' => cmd.i = parseu32(v),
            'I' => cmd.I = parseu32(v),
            'p' => cmd.p = parseu32(v),
            'x' => cmd.x = parseu32(v),
            'y' => cmd.y = parseu32(v),
            'w' => cmd.w = parseu32(v),
            'h' => cmd.h = parseu32(v),
            'X' => cmd.X = parseu32(v),
            'Y' => cmd.Y = parseu32(v),
            'c' => cmd.c = parseu32(v),
            'r' => cmd.r = parseu32(v),
            'C' => cmd.C = parseu32(v),
            'U' => cmd.U = parseu32(v),
            'z' => cmd.z = std.fmt.parseInt(i32, v, 10) catch 0,
            else => {},
        }
    }
    return cmd;
}

const b64_lut: [256]u8 = blk: {
    var t: [256]u8 = @splat(0xff);
    for ('A'..'Z' + 1) |ch| t[ch] = @intCast(ch - 'A');
    for ('a'..'z' + 1) |ch| t[ch] = @intCast(ch - 'a' + 26);
    for ('0'..'9' + 1) |ch| t[ch] = @intCast(ch - '0' + 52);
    t['+'] = 62;
    t['/'] = 63;
    break :blk t;
};

fn payreset() void {
    paylen = 0;
    payoverflow = false;
    b64acc = 0;
    b64bits = 0;
}

fn payappend(in: []const u8) void {
    if (payoverflow) return;
    const need = paylen + in.len / 4 * 3 + 3;
    if (need > MAX_PAYLOAD) {
        payoverflow = true;
        return;
    }
    if (need > paycap) {
        paycap = @max(need, paycap * 2, 4096);
        payload = flint.xrealloc(u8, payload, paycap);
    }
    const out = payload.?;
    var i: usize = 0;
    while (i < in.len) {
        if (b64bits == 0 and i + 4 <= in.len) {
            const v0 = b64_lut[in[i]];
            const v1 = b64_lut[in[i + 1]];
            const v2 = b64_lut[in[i + 2]];
            const v3 = b64_lut[in[i + 3]];
            if ((v0 | v1 | v2 | v3) < 64) {
                const triple = (@as(u32, v0) << 18) | (@as(u32, v1) << 12) | (@as(u32, v2) << 6) | @as(u32, v3);
                out[paylen] = @truncate(triple >> 16);
                out[paylen + 1] = @truncate(triple >> 8);
                out[paylen + 2] = @truncate(triple);
                paylen += 3;
                i += 4;
                continue;
            }
        }
        const v = b64_lut[in[i]];
        i += 1;
        if (v >= 64) continue;
        b64acc = (b64acc << 6) | v;
        b64bits += 6;
        if (b64bits >= 8) {
            b64bits -= 8;
            out[paylen] = @truncate(b64acc >> b64bits);
            paylen += 1;
        }
    }
}

fn payfree() void {
    if (paycap > 4 * 1024 * 1024) {
        c.free(payload);
        payload = null;
        paycap = 0;
    }
    payreset();
}

pub fn handle(data: []const u8) void {
    const semi = std.mem.findScalar(u8, data, ';');
    const ctrl = if (semi) |s| data[0..s] else data;
    const b64 = if (semi) |s| data[s + 1 ..] else data[0..0];
    const cmd = parsecmd(ctrl);

    if (chunking) {
        payappend(b64);
        if (cmd.m == 1) return;
        chunking = false;
        process(chunkcmd);
        payfree();
        return;
    }

    payreset();
    payappend(b64);
    if (cmd.m == 1 and (cmd.a == 't' or cmd.a == 'T' or cmd.a == 'q')) {
        chunking = true;
        chunkcmd = cmd;
        return;
    }
    process(cmd);
    payfree();
}

fn respond(cmd: Cmd, id: u32, err: ?Err) void {
    if (cmd.i == 0 and cmd.I == 0) return;
    if (err == null and cmd.q >= 1) return;
    if (err != null and cmd.q >= 2) return;

    var buf: [192]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.print("\x1b_Gi={d}", .{id}) catch return;
    if (cmd.I != 0) w.print(",I={d}", .{cmd.I}) catch return;
    if (cmd.p != 0 and (cmd.a == 'p' or cmd.a == 'T')) w.print(",p={d}", .{cmd.p}) catch return;
    if (err) |e| {
        const msg = switch (e) {
            Err.ENOENT => "ENOENT:image not found",
            Err.EINVAL => "EINVAL:invalid parameters",
            Err.EBADF => "EBADF:cannot read data",
            Err.ENODATA => "ENODATA:insufficient image data",
            Err.EFBIG => "EFBIG:image too large",
            Err.ENOMEM => "ENOMEM:out of memory",
            Err.ENOTSUP => "ENOTSUP:unsupported",
        };
        w.print(";{s}\x1b\\", .{msg}) catch return;
    } else {
        w.writeAll(";OK\x1b\\") catch return;
    }
    flint.ttywrite(w.buffered(), false);
}

fn process(cmd: Cmd) void {
    switch (cmd.a) {
        't', 'T', 'q' => transmit(cmd),
        'p' => {
            const id = if (cmd.i != 0) cmd.i else if (findnumber(cmd.I)) |s| s.id else 0;
            place(id, cmd) catch |e| return respond(cmd, id, e);
            respond(cmd, id, null);
        },
        'd' => delete(cmd),
        else => respond(cmd, cmd.i, Err.ENOTSUP),
    }
}

fn transmit(cmd: Cmd) void {
    var id = cmd.i;
    if (payoverflow) return respond(cmd, id, Err.EFBIG);

    var owned: ?[]u8 = null;
    defer if (owned) |o| c.free(o.ptr);
    var data: []const u8 = if (payload) |p| p[0..paylen] else &.{};

    if (cmd.t == 'f' or cmd.t == 't' or cmd.t == 's') {
        owned = readmedium(cmd, data) catch |e| return respond(cmd, id, e);
        data = owned.?;
    } else if (cmd.t != 'd') {
        return respond(cmd, id, Err.EINVAL);
    }

    var inflated: ?[]u8 = null;
    defer if (inflated) |o| c.free(o.ptr);
    if (cmd.o == 'z') {
        inflated = inflate(cmd, data) catch |e| return respond(cmd, id, e);
        data = inflated.?;
    }

    var img = decode(cmd, data) catch |e| return respond(cmd, id, e);
    if (cmd.a == 'q') {
        c.free(img.pixels);
        return respond(cmd, id, null);
    }

    // Anonymous one-shot transmit+place: client never receives an ID, so don't pin in store[]
    if (cmd.a == 'T' and id == 0 and cmd.I == 0) {
        defer c.free(img.pixels);
        id = nextid;
        nextid +%= 1;
        if (nextid == 0) nextid = 0xF0000000;
        img.id = id;
        placeimg(&img, id, cmd) catch |e| return respond(cmd, id, e);
        return;
    }

    if (id == 0) {
        id = nextid;
        nextid +%= 1;
        if (nextid == 0) nextid = 0xF0000000;
    }
    img.id = id;
    img.number = cmd.I;
    storeimage(img);

    if (cmd.a == 'T') {
        place(id, cmd) catch |e| return respond(cmd, id, e);
    }
    respond(cmd, id, null);
}

fn forbiddenpath(path: []const u8) bool {
    for ([_][]const u8{ "/proc/", "/sys/", "/dev/" }) |pre| {
        if (std.mem.startsWith(u8, path, pre)) return true;
    }
    return false;
}

fn istemppath(path: []const u8) bool {
    if (std.mem.find(u8, path, "tty-graphics-protocol") == null) return false;
    if (std.mem.startsWith(u8, path, "/tmp/") or std.mem.startsWith(u8, path, "/dev/shm/")) return true;
    if (c.getenv("TMPDIR")) |t| {
        const tmp = std.mem.span(t);
        if (tmp.len > 0 and std.mem.startsWith(u8, path, tmp)) return true;
    }
    return false;
}

fn readmedium(cmd: Cmd, name: []const u8) Err![]u8 {
    if (name.len == 0 or name.len >= 4096) return Err.EINVAL;
    var pathbuf: [4096]u8 = undefined;
    @memcpy(pathbuf[0..name.len], name);
    pathbuf[name.len] = 0;
    const path: [*:0]const u8 = @ptrCast(&pathbuf);

    var fd: c_int = -1;
    if (cmd.t == 's') {
        fd = c.shm_open(path, c.O_RDONLY, 0);
    } else {
        if (forbiddenpath(name)) return Err.EBADF;
        fd = c.open(path, c.O_RDONLY | c.O_CLOEXEC);
    }
    if (fd < 0) return Err.EBADF;
    defer {
        _ = c.close(fd);
        if (cmd.t == 's') {
            _ = c.shm_unlink(path);
        } else if (cmd.t == 't' and istemppath(name)) {
            _ = c.unlink(path);
        }
    }

    var st: c.struct_stat = undefined;
    if (c.fstat(fd, &st) != 0) return Err.EBADF;
    if (cmd.t != 's' and (st.st_mode & c.S_IFMT) != c.S_IFREG) return Err.EBADF;
    const fsize: usize = @intCast(@max(st.st_size, 0));
    if (cmd.O > fsize) return Err.ENODATA;
    var want: usize = fsize - cmd.O;
    if (cmd.S != 0) want = @min(want, cmd.S);
    if (want > MAX_PAYLOAD) return Err.EFBIG;
    if (want == 0) return Err.ENODATA;

    const buf = flint.xmalloc(u8, want);
    var got: usize = 0;
    while (got < want) {
        const r = c.pread(fd, buf + got, want - got, @intCast(cmd.O + got));
        if (r <= 0) break;
        got += @intCast(r);
    }
    if (got == 0) {
        c.free(buf);
        return Err.ENODATA;
    }
    return buf[0..got];
}

fn inflate(cmd: Cmd, data: []const u8) Err![]u8 {
    var cap: usize = switch (cmd.f) {
        24 => @as(usize, cmd.s) * cmd.v * 3,
        32 => @as(usize, cmd.s) * cmd.v * 4,
        else => @max(data.len * 4, 4096),
    };
    if (cap == 0) return Err.EINVAL;
    if (cap > MAX_PAYLOAD) return Err.EFBIG;

    var strm: c.z_stream = std.mem.zeroes(c.z_stream);
    if (c.inflateInit(&strm) != c.Z_OK) return Err.ENOMEM;
    defer _ = c.inflateEnd(&strm);

    if (data.len > std.math.maxInt(c.uInt)) return Err.EFBIG;
    strm.next_in = @constCast(data.ptr);
    strm.avail_in = @intCast(data.len);

    var out = flint.xmalloc(u8, cap);
    errdefer c.free(out);
    var outlen: usize = 0;

    while (true) {
        const avail = @min(cap - outlen, std.math.maxInt(c.uInt));
        strm.next_out = out + outlen;
        strm.avail_out = @intCast(avail);
        const rc = c.inflate(&strm, c.Z_NO_FLUSH);
        outlen = @intCast(strm.total_out);
        if (rc == c.Z_STREAM_END) return out[0..outlen];
        if (rc != c.Z_OK and rc != c.Z_BUF_ERROR) return Err.EINVAL;
        if (strm.avail_out == 0) {
            if (cmd.f != 100 or cap >= MAX_PAYLOAD) return Err.EFBIG;
            cap = @min(cap * 2, MAX_PAYLOAD);
            out = flint.xrealloc(u8, out, cap);
        } else if (strm.avail_in == 0) {
            return Err.ENODATA;
        }
    }
}

inline fn div255(v: u32) u32 {
    const t = v + 128;
    return (t + (t >> 8)) >> 8;
}

inline fn premul(r: u32, g: u32, b: u32, a: u32) u32 {
    if (a == 0) return 0;
    if (a == 255) return 0xff000000 | r << 16 | g << 8 | b;
    return a << 24 | div255(r * a) << 16 | div255(g * a) << 8 | div255(b * a);
}

fn decode(cmd: Cmd, data: []const u8) Err!Stored {
    switch (cmd.f) {
        24 => {
            const w = cmd.s;
            const h = cmd.v;
            if (w == 0 or h == 0) return Err.EINVAL;
            if (w > MAX_DIM or h > MAX_DIM) return Err.EFBIG;
            const n = @as(usize, w) * h;
            if (data.len < n * 3) return Err.ENODATA;
            const px = flint.xmalloc(u32, n);
            var src = data.ptr;
            for (0..n) |i| {
                px[i] = 0xff000000 | (@as(u32, src[0]) << 16) | (@as(u32, src[1]) << 8) | @as(u32, src[2]);
                src += 3;
            }
            return .{ .id = 0, .number = 0, .w = w, .h = h, .pixels = px, .serial = 0 };
        },
        32 => {
            const w = cmd.s;
            const h = cmd.v;
            if (w == 0 or h == 0) return Err.EINVAL;
            if (w > MAX_DIM or h > MAX_DIM) return Err.EFBIG;
            const n = @as(usize, w) * h;
            if (data.len < n * 4) return Err.ENODATA;
            const px = flint.xmalloc(u32, n);
            var src = data.ptr;
            for (0..n) |i| {
                px[i] = premul(src[0], src[1], src[2], src[3]);
                src += 4;
            }
            return .{ .id = 0, .number = 0, .w = w, .h = h, .pixels = px, .serial = 0 };
        },
        100 => {
            var pim: c.png_image = std.mem.zeroes(c.png_image);
            pim.version = c.PNG_IMAGE_VERSION;
            if (c.png_image_begin_read_from_memory(&pim, data.ptr, data.len) == 0) return Err.EINVAL;
            defer c.png_image_free(&pim);

            const w: u32 = pim.width;
            const h: u32 = pim.height;
            if (w == 0 or h == 0) return Err.EINVAL;
            if (w > MAX_DIM or h > MAX_DIM) return Err.EFBIG;
            pim.format = c.PNG_FORMAT_RGBA;

            const n = @as(usize, w) * h;
            const px = flint.xmalloc(u32, n);
            errdefer c.free(px);
            if (c.png_image_finish_read(&pim, null, px, 0, null) == 0) return Err.EINVAL;

            const bytes: [*]const u8 = @ptrCast(px);
            for (0..n) |i| {
                const off = i * 4;
                px[i] = premul(bytes[off], bytes[off + 1], bytes[off + 2], bytes[off + 3]);
            }
            return .{ .id = 0, .number = 0, .w = w, .h = h, .pixels = px, .serial = 0 };
        },
        else => return Err.EINVAL,
    }
}

fn storedbytes() usize {
    var n: usize = 0;
    for (store[0..nstore]) |s| n += @as(usize, s.w) * s.h * 4;
    return n;
}

fn dropstored(i: usize, withplacements: bool) void {
    const id = store[i].id;
    c.free(store[i].pixels);
    std.mem.copyForwards(Stored, store[i .. nstore - 1], store[i + 1 .. nstore]);
    nstore -= 1;
    if (withplacements) {
        var ids: [1]u32 = undefined;
        _ = flint.kittydelete(.{ .what = 'i', .id = id }, &ids);
    }
}

fn evict(need: usize) void {
    while (nstore > 0 and (nstore >= MAX_STORED or storedbytes() + need > MAX_STORE_BYTES)) {
        var victim: ?usize = null;
        for (store[0..nstore], 0..) |s, i| {
            if (flint.kittyhasplacements(s.id)) continue;
            if (victim == null or s.serial < store[victim.?].serial) victim = i;
        }
        if (victim) |v| {
            dropstored(v, false);
        } else {
            var oldest: usize = 0;
            for (store[0..nstore], 0..) |s, i| {
                if (s.serial < store[oldest].serial) oldest = i;
            }
            dropstored(oldest, true);
        }
    }
}

fn find(id: u32) ?*Stored {
    for (store[0..nstore]) |*s| {
        if (s.id == id) return s;
    }
    return null;
}

fn findnumber(number: u32) ?*Stored {
    if (number == 0) return null;
    var best: ?*Stored = null;
    for (store[0..nstore]) |*s| {
        if (s.number == number and (best == null or s.serial > best.?.serial)) best = s;
    }
    return best;
}

fn storeimage(img_in: Stored) void {
    var img = img_in;
    for (store[0..nstore], 0..) |s, i| {
        if (s.id == img.id) {
            dropstored(i, true);
            break;
        }
    }
    evict(@as(usize, img.w) * img.h * 4);
    serial += 1;
    img.serial = serial;
    store[nstore] = img;
    nstore += 1;
}

inline fn lerpPacked(p0: u32, p1: u32, w: u32) u32 {
    const iw = 256 - w;
    const rb = (((p0 & 0x00ff00ff) * iw + (p1 & 0x00ff00ff) * w + 0x00800080) >> 8) & 0x00ff00ff;
    const ag = ((((p0 >> 8) & 0x00ff00ff) * iw + ((p1 >> 8) & 0x00ff00ff) * w + 0x00800080) & 0xff00ff00);
    return rb | ag;
}

fn scaleBilinear(src: *const Stored, sx: u32, sy: u32, sw: u32, sh: u32, out: [*]u32, dw: u32, dh: u32) void {
    const maxx: i64 = @as(i64, src.w - 1) << 16;
    const maxy: i64 = @as(i64, src.h - 1) << 16;
    const stepx: i64 = @divTrunc(@as(i64, sw) << 16, dw);
    const stepy: i64 = @divTrunc(@as(i64, sh) << 16, dh);
    const startx: i64 = (@as(i64, sx) << 16) + (stepx >> 1) - 32768;
    const starty: i64 = (@as(i64, sy) << 16) + (stepy >> 1) - 32768;

    var fy = starty;
    for (0..dh) |y| {
        const cy = std.math.clamp(fy, 0, maxy);
        const y0: usize = @intCast(cy >> 16);
        const y1: usize = @min(y0 + 1, src.h - 1);
        const wy: u32 = @intCast((cy >> 8) & 0xff);
        const row0 = src.pixels + y0 * src.w;
        const row1 = src.pixels + y1 * src.w;
        const dst = out + y * dw;

        var fx = startx;
        for (0..dw) |xx| {
            const cx = std.math.clamp(fx, 0, maxx);
            const x0: usize = @intCast(cx >> 16);
            const x1: usize = @min(x0 + 1, src.w - 1);
            const wx: u32 = @intCast((cx >> 8) & 0xff);
            const top = lerpPacked(row0[x0], row0[x1], wx);
            const bot = lerpPacked(row1[x0], row1[x1], wx);
            dst[xx] = lerpPacked(top, bot, wy);
            fx += stepx;
        }
        fy += stepy;
    }
}

fn place(id: u32, cmd: Cmd) Err!void {
    if (id == 0) return Err.ENOENT;
    const img = find(id) orelse return Err.ENOENT;
    return placeimg(img, id, cmd);
}

fn placeimg(img: *const Stored, id: u32, cmd: Cmd) Err!void {
    const sx = @min(cmd.x, img.w - 1);
    const sy = @min(cmd.y, img.h - 1);
    const sw = if (cmd.w > 0) @min(cmd.w, img.w - sx) else img.w - sx;
    const sh = if (cmd.h > 0) @min(cmd.h, img.h - sy) else img.h - sy;
    if (sw == 0 or sh == 0) return Err.EINVAL;

    const cell = be.xcellsize();
    const cw: u32 = @intCast(@max(1, cell.w));
    const ch: u32 = @intCast(@max(1, cell.h));
    var dw: u32 = sw;
    var dh: u32 = sh;
    if (cmd.c > 0 and cmd.r > 0) {
        dw = cmd.c * cw;
        dh = cmd.r * ch;
    } else if (cmd.c > 0) {
        dw = cmd.c * cw;
        dh = @max(1, @as(u32, @intCast(@as(u64, sh) * dw / sw)));
    } else if (cmd.r > 0) {
        dh = cmd.r * ch;
        dw = @max(1, @as(u32, @intCast(@as(u64, sw) * dh / sh)));
    }
    if (dw > MAX_PLACE_DIM or dh > MAX_PLACE_DIM) return Err.EFBIG;

    const opts: flint.Placement = .{
        .kid = id,
        .pid = cmd.p,
        .z = cmd.z,
        .xoff = @intCast(@min(cmd.X, cw - 1)),
        .yoff = @intCast(@min(cmd.Y, ch - 1)),
        .cursor = if (cmd.C == 1) .none else .right,
    };

    // Zero-copy fast path for 1:1 uncropped placement
    if (dw == sw and dh == sh and sx == 0 and sy == 0 and sw == img.w and sh == img.h) {
        if (!flint.placepixels(img.pixels, dw, dh, opts)) return Err.ENOMEM;
        return;
    }

    const out = flint.xmalloc(u32, @as(usize, dw) * dh);
    defer c.free(out);
    if (dw == sw and dh == sh) {
        for (0..dh) |y| {
            @memcpy(out[y * dw ..][0..dw], img.pixels[(sy + y) * img.w + sx ..][0..dw]);
        }
    } else {
        scaleBilinear(img, sx, sy, sw, sh, out, dw, dh);
    }

    if (!flint.placepixels(out, dw, dh, opts)) return Err.ENOMEM;
}

fn delete(cmd: Cmd) void {
    const free = cmd.d >= 'A' and cmd.d <= 'Z';
    const what = std.ascii.toLower(cmd.d);
    var ids: [256]u32 = undefined;
    var n: usize = 0;

    switch (what) {
        'a', 'c', 'p', 'q', 'x', 'y', 'z' => {
            n = flint.kittydelete(.{
                .what = what,
                .x = @intCast(@min(cmd.x, 100000)),
                .y = @intCast(@min(cmd.y, 100000)),
                .z = cmd.z,
            }, &ids);
        },
        'i' => {
            n = flint.kittydelete(.{ .what = 'i', .id = cmd.i, .pid = cmd.p }, &ids);
            if (free and cmd.p == 0 and n < ids.len) {
                ids[n] = cmd.i;
                n += 1;
            }
        },
        'n' => {
            const s = findnumber(cmd.I) orelse return;
            const id = s.id;
            n = flint.kittydelete(.{ .what = 'i', .id = id, .pid = cmd.p }, &ids);
            if (free and cmd.p == 0 and n < ids.len) {
                ids[n] = id;
                n += 1;
            }
        },
        'r' => {
            if (cmd.x == 0 or cmd.y < cmd.x) return;
            n = flint.kittydelete(.{ .what = 'r', .id = cmd.x, .idmax = cmd.y }, &ids);
        },
        else => return,
    }

    if (!free) return;
    if (what == 'a') {
        var i = nstore;
        while (i > 0) {
            i -= 1;
            if (!flint.kittyhasplacements(store[i].id)) dropstored(i, false);
        }
        return;
    }
    if (what == 'r') {
        var i = nstore;
        while (i > 0) {
            i -= 1;
            const sid = store[i].id;
            if (sid >= cmd.x and sid <= cmd.y and !flint.kittyhasplacements(sid)) dropstored(i, false);
        }
        return;
    }
    for (ids[0..n]) |id| {
        if (flint.kittyhasplacements(id)) continue;
        for (store[0..nstore], 0..) |s, i| {
            if (s.id == id) {
                dropstored(i, false);
                break;
            }
        }
    }
}
