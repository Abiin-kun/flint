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
    pixmap: *be.Pixmap,
    serial: u64,
    /// The program gave it no name, so it cannot be shown a second time.
    unnamed: bool,

    fn bytes(s: *const Stored) usize {
        return @as(usize, s.pixmap.w) * s.pixmap.h * 4;
    }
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

fn parsecmd(ctrl: []const u8) Cmd {
    var cmd = Cmd{};
    var it = std.mem.splitScalar(u8, ctrl, ',');
    while (it.next()) |kv| {
        if (kv.len < 3 or kv[1] != '=') continue;
        const v = kv[2..];
        const n: u32 = std.fmt.parseInt(u32, v, 10) catch 0;
        switch (kv[0]) {
            'a' => cmd.a = v[0],
            't' => cmd.t = v[0],
            'o' => cmd.o = v[0],
            'd' => cmd.d = v[0],
            'q' => cmd.q = n,
            'f' => cmd.f = n,
            'm' => cmd.m = n,
            's' => cmd.s = n,
            'v' => cmd.v = n,
            'S' => cmd.S = n,
            'O' => cmd.O = n,
            'i' => cmd.i = n,
            'I' => cmd.I = n,
            'p' => cmd.p = n,
            'x' => cmd.x = n,
            'y' => cmd.y = n,
            'w' => cmd.w = n,
            'h' => cmd.h = n,
            'X' => cmd.X = n,
            'Y' => cmd.Y = n,
            'c' => cmd.c = n,
            'r' => cmd.r = n,
            'C' => cmd.C = n,
            'U' => cmd.U = n,
            'z' => cmd.z = std.fmt.parseInt(i32, v, 10) catch 0,
            else => {},
        }
    }
    return cmd;
}

const b64vals = blk: {
    var t: [256]u8 = @splat(0xff);
    for ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/", 0..) |ch, i| t[ch] = i;
    break :blk t;
};

const Bytes = @Vector(32, u8);
const Words = @Vector(8, u32);

inline fn inrange(v: Bytes, lo: u8, hi: u8) @Vector(32, bool) {
    return v -% @as(Bytes, @splat(lo)) <= @as(Bytes, @splat(hi - lo));
}

// Decodes 32 characters to 24 bytes, and writes 8 more. Returns false if any
// of them is not a base64 digit.
inline fn b64decode32(in: *const [32]u8, out: *[32]u8) bool {
    const v: Bytes = in.*;
    const none: Bytes = @splat(0);
    const upper = inrange(v, 'A', 'Z');
    const lower = inrange(v, 'a', 'z');
    const digit = inrange(v, '0', '9');
    const plus = v == @as(Bytes, @splat('+'));
    const slash = v == @as(Bytes, @splat('/'));
    // What to add to get the value. It is never 0 for a digit.
    const add = @select(u8, upper, @as(Bytes, @splat(256 - 'A')), none) |
        @select(u8, lower, @as(Bytes, @splat(256 + 26 - 'a')), none) |
        @select(u8, digit, @as(Bytes, @splat(52 - '0')), none) |
        @select(u8, plus, @as(Bytes, @splat(62 - '+')), none) |
        @select(u8, slash, @as(Bytes, @splat(63 - '/')), none);
    if (@reduce(.Or, add == none)) return false;
    const x: Words = @bitCast(v +% add);
    const six: Words = @splat(0x3f);
    const y = (x & six) << @splat(18) | (x >> @splat(8) & six) << @splat(12) |
        (x >> @splat(16) & six) << @splat(6) | x >> @splat(24);
    const order = comptime blk: {
        var t: [32]i32 = @splat(0);
        for (0..8) |i| {
            for (0..3) |k| t[i * 3 + k] = @intCast(i * 4 + 2 - k);
        }
        break :blk t;
    };
    out.* = @shuffle(u8, @as(Bytes, @bitCast(y)), undefined, order);
    return true;
}

/// Forgets all images, and what has arrived of the next one.
pub fn reset() void {
    while (nstore > 0) dropstored(nstore - 1, false);
    chunking = false;
    payfree();
}

/// The image id is no longer shown in one of the places it was.
pub fn unplaced(id: u32) void {
    for (store[0..nstore], 0..) |s, i| {
        if (s.id != id) continue;
        if (s.unnamed and !flint.kittyhasplacements(id)) dropstored(i, false);
        return;
    }
}

fn payreset() void {
    paylen = 0;
    payoverflow = false;
    b64acc = 0;
    b64bits = 0;
}

fn payappend(in: []const u8) void {
    if (payoverflow) return;
    const need = paylen + in.len / 4 * 3 + 32;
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
    while (i < in.len) : (i += 1) {
        while (b64bits == 0 and in.len - i >= 32 and b64decode32(in[i..][0..32], out[paylen..][0..32])) {
            i += 32;
            paylen += 24;
        }
        if (i == in.len) break;
        const v = b64vals[in[i]];
        if (v == 0xff) continue;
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

    const pixmap = decode(cmd, data) catch |e| return respond(cmd, id, e);
    if (cmd.a == 'q') {
        pixmap.unref();
        return respond(cmd, id, null);
    }

    if (id == 0) {
        id = nextid;
        nextid +%= 1;
        if (nextid == 0) nextid = 0xF0000000;
        if (cmd.I == 0) return showunnamed(id, cmd, pixmap);
    }
    storeimage(id, cmd.I, pixmap, false);

    if (cmd.a == 'T') {
        place(id, cmd) catch |e| return respond(cmd, id, e);
    }
    respond(cmd, id, null);
}

// Shows an image that nothing can refer to afterwards. Only what is shown of
// it is kept, and only for as long as it is shown.
fn showunnamed(id: u32, cmd: Cmd, pixmap: *be.Pixmap) void {
    defer pixmap.unref();
    if (cmd.a != 'T') return;
    const v = view(pixmap, id, cmd) catch return;
    storeimage(id, 0, v.pixmap.ref(), true);
    flint.placeimage(v.pixmap, v.placement);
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
        24 => @as(usize, cmd.s) *| cmd.v *| 3,
        32 => @as(usize, cmd.s) *| cmd.v *| 4,
        // Only the data tells how long a PNG is.
        else => @min(@max(data.len * 4, 4096), MAX_PAYLOAD),
    };
    if (cap == 0) return Err.EINVAL;
    if (cap > MAX_PAYLOAD) return Err.EFBIG;

    var z: c.z_stream = std.mem.zeroes(c.z_stream);
    if (c.inflateInit(&z) != c.Z_OK) return Err.ENOMEM;
    defer _ = c.inflateEnd(&z);
    z.next_in = @constCast(data.ptr);
    z.avail_in = @intCast(data.len);

    var out = flint.xmalloc(u8, cap);
    errdefer c.free(out);
    var n: usize = 0;
    while (true) {
        z.next_out = out + n;
        z.avail_out = @intCast(cap - n);
        const rc = c.inflate(&z, c.Z_NO_FLUSH);
        n = cap - z.avail_out;
        if (rc == c.Z_STREAM_END) return out[0..n];
        if (rc != c.Z_OK and rc != c.Z_BUF_ERROR) return Err.EINVAL;
        if (z.avail_out > 0) return Err.ENODATA;
        if (cmd.f == 24 or cmd.f == 32) return Err.EINVAL;
        if (cap == MAX_PAYLOAD) return Err.EFBIG;
        cap = @min(cap * 2, MAX_PAYLOAD);
        out = flint.xrealloc(u8, out, cap);
    }
}

// Turns 8 pixels with red first into ours, premultiplied.
inline fn convert8(rgba: Bytes) Words {
    const order = comptime blk: {
        var t: [32]i32 = undefined;
        for (0..8) |i| {
            for ([_]i32{ 2, 1, 0, 3 }, 0..) |k, j| t[i * 4 + j] = @as(i32, @intCast(i * 4)) + k;
        }
        break :blk t;
    };
    const v: Words = @bitCast(@shuffle(u8, rgba, undefined, order));
    const a = v >> @splat(24);
    if (@reduce(.And, a == @as(Words, @splat(255)))) return v;
    // The top byte becomes that of the alpha times 1.
    const pairs: Words = @splat(0xff00ff);
    const half: Words = @splat(0x800080);
    const rb = (v & pairs) * a + half;
    const ag = ((v >> @splat(8) & @as(Words, @splat(0xff))) | @as(Words, @splat(0xff0000))) * a + half;
    return ((rb + (rb >> @splat(8) & pairs)) >> @splat(8) & pairs) |
        ((ag + (ag >> @splat(8) & pairs)) & @as(Words, @splat(0xff00ff00)));
}

fn convert(px: [*]u32, data: []const u8, n: usize, bpp: usize) void {
    const spread = comptime blk: {
        var t: [32]i32 = undefined;
        for (0..8) |i| {
            for (0..3) |k| t[i * 4 + k] = @intCast(i * 3 + k);
            t[i * 4 + 3] = -1;
        }
        break :blk t;
    };
    var i: usize = 0;
    while (i < n) : (i += 8) {
        var buf: [32]u8 = @splat(0);
        const rest = data[i * bpp ..];
        // It reads 32 bytes either way.
        const in: Bytes = if (rest.len >= 32) rest[0..32].* else blk: {
            @memcpy(buf[0..rest.len], rest);
            break :blk buf;
        };
        const out: [8]u32 = convert8(if (bpp == 4) in else @shuffle(u8, in, @as(@Vector(1, u8), .{255}), spread));
        if (n - i >= 8) px[i..][0..8].* = out else @memcpy(px[i..n], out[0 .. n - i]);
    }
}

pub const Png = struct { px: [*]u32, w: u32, h: u32 };

/// Decodes a PNG to memory from malloc.
pub fn decodepng(data: []const u8, premultiplied: bool) ?Png {
    var img = std.mem.zeroes(c.png_image);
    img.version = c.PNG_IMAGE_VERSION;
    if (c.png_image_begin_read_from_memory(&img, data.ptr, data.len) == 0) return null;
    defer c.png_image_free(&img);
    const n = @as(usize, img.width) * img.height;
    if (n == 0 or img.width > MAX_DIM or img.height > MAX_DIM) return null;
    img.format = if (premultiplied) c.PNG_FORMAT_RGBA else c.PNG_FORMAT_BGRA;
    const px = flint.xmalloc(u32, n);
    if (c.png_image_finish_read(&img, null, px, 0, null) == 0) {
        c.free(px);
        return null;
    }
    if (premultiplied) convert(px, std.mem.sliceAsBytes(px[0..n]), n, 4);
    return .{ .px = px, .w = img.width, .h = img.height };
}

fn decode(cmd: Cmd, data: []const u8) Err!*be.Pixmap {
    switch (cmd.f) {
        24, 32 => {
            const w = cmd.s;
            const h = cmd.v;
            if (w == 0 or h == 0) return Err.EINVAL;
            if (w > MAX_DIM or h > MAX_DIM) return Err.EFBIG;
            const bpp: usize = if (cmd.f == 24) 3 else 4;
            const n = @as(usize, w) * h;
            if (data.len < n * bpp) return Err.ENODATA;
            const px = flint.xmalloc(u32, n);
            convert(px, data[0 .. n * bpp], n, bpp);
            return .create(px, w, h);
        },
        100 => {
            const png = decodepng(data, true) orelse return Err.EINVAL;
            return .create(png.px, png.w, png.h);
        },
        else => return Err.EINVAL,
    }
}

fn storedbytes() usize {
    var n: usize = 0;
    for (store[0..nstore]) |s| n += s.bytes();
    return n;
}

fn dropstored(i: usize, withplacements: bool) void {
    const id = store[i].id;
    store[i].pixmap.unref();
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

fn storeimage(id: u32, number: u32, pixmap: *be.Pixmap, unnamed: bool) void {
    for (store[0..nstore], 0..) |s, i| {
        if (s.id == id) {
            dropstored(i, true);
            break;
        }
    }
    const img = Stored{ .id = id, .number = number, .pixmap = pixmap, .serial = serial + 1, .unnamed = unnamed };
    evict(img.bytes());
    serial += 1;
    store[nstore] = img;
    nstore += 1;
}

// Where a pixel of a scaled image comes from: between two pixels, and how
// much there is of the second one, out of 256.
const From = struct { a: u32, b: u32, t: u16 };

fn scalemap(from: u32, n: u32, out: u32) []From {
    const map = flint.xmalloc(From, out)[0..out];
    const step = @as(f64, @floatFromInt(n)) / @as(f64, @floatFromInt(out));
    for (map, 0..) |*m, i| {
        const pos = std.math.clamp((@as(f64, @floatFromInt(i)) + 0.5) * step - 0.5, 0, @as(f64, @floatFromInt(n - 1)));
        const first: u32 = @intFromFloat(pos);
        m.* = .{
            .a = from + first,
            .b = from + @min(first + 1, n - 1),
            .t = @intFromFloat((pos - @floor(pos)) * 256),
        };
    }
    return map;
}

fn scaled(img: *const be.Pixmap, sx: u32, sy: u32, sw: u32, sh: u32, dw: u32, dh: u32) *be.Pixmap {
    const V = @Vector(4, u32);
    const out = flint.xmalloc(u32, @as(usize, dw) * dh);
    const cols = scalemap(sx, sw, dw);
    defer c.free(cols.ptr);
    const rows = scalemap(sy, sh, dh);
    defer c.free(rows.ptr);
    for (rows, 0..) |r, y| {
        const top = img.px + @as(usize, r.a) * img.w;
        const bottom = img.px + @as(usize, r.b) * img.w;
        const ty: V = @splat(r.t);
        const full: V = @splat(256);
        for (out[y * dw ..][0..dw], cols) |*o, m| {
            const tx: V = @splat(m.t);
            const four = struct {
                inline fn split(v: u32) V {
                    return @as(@Vector(4, u8), @bitCast(v));
                }
            }.split;
            const t = four(top[m.a]) * (full - tx) + four(top[m.b]) * tx;
            const b = four(bottom[m.a]) * (full - tx) + four(bottom[m.b]) * tx;
            const v = (t * (full - ty) + b * ty + @as(V, @splat(1 << 15))) >> @splat(16);
            o.* = @bitCast(@as(@Vector(4, u8), @truncate(v)));
        }
    }
    return .create(out, dw, dh);
}

fn place(id: u32, cmd: Cmd) Err!void {
    if (id == 0) return Err.ENOENT;
    const v = try view((find(id) orelse return Err.ENOENT).pixmap, id, cmd);
    flint.placeimage(v.pixmap, v.placement);
}

const View = struct { pixmap: *be.Pixmap, placement: flint.Placement };

// What cmd wants to show of img. The pixmap is a new reference.
fn view(img: *be.Pixmap, id: u32, cmd: Cmd) Err!View {
    const sx = @min(cmd.x, img.w - 1);
    const sy = @min(cmd.y, img.h - 1);
    const sw = if (cmd.w > 0) @min(cmd.w, img.w - sx) else img.w - sx;
    const sh = if (cmd.h > 0) @min(cmd.h, img.h - sy) else img.h - sy;
    if (sw == 0 or sh == 0) return Err.EINVAL;

    const cell = be.xcellsize();
    const cw: u32 = @intCast(@max(1, cell.w));
    const ch: u32 = @intCast(@max(1, cell.h));
    var dw: u64 = sw;
    var dh: u64 = sh;
    if (cmd.c > 0) dw = @as(u64, cmd.c) * cw;
    if (cmd.r > 0) dh = @as(u64, cmd.r) * ch;
    if (dw > MAX_PLACE_DIM or dh > MAX_PLACE_DIM) return Err.EFBIG;
    if (cmd.c > 0 and cmd.r == 0) dh = @max(1, sh * dw / sw);
    if (cmd.r > 0 and cmd.c == 0) dw = @max(1, sw * dh / sh);
    if (dw > MAX_PLACE_DIM or dh > MAX_PLACE_DIM) return Err.EFBIG;

    var pl = flint.Placement{
        .kid = id,
        .pid = cmd.p,
        .z = cmd.z,
        .xoff = @intCast(@min(cmd.X, cw - 1)),
        .yoff = @intCast(@min(cmd.Y, ch - 1)),
        .cursor = if (cmd.C == 1) .none else .right,
    };
    if (dw == sw and dh == sh) {
        pl.srcx = sx;
        pl.srcy = sy;
        pl.srcw = sw;
        pl.srch = sh;
        return .{ .pixmap = img.ref(), .placement = pl };
    }
    return .{ .pixmap = scaled(img, sx, sy, sw, sh, @intCast(dw), @intCast(dh)), .placement = pl };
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
    if (what == 'a' or what == 'r') {
        // Images count even if they are not shown anywhere.
        var i = nstore;
        while (i > 0) {
            i -= 1;
            const id = store[i].id;
            if (what == 'r' and (id < cmd.x or id > cmd.y)) continue;
            if (!flint.kittyhasplacements(id)) dropstored(i, false);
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
