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

fn b64val(ch: u8) ?u32 {
    return switch (ch) {
        'A'...'Z' => ch - 'A',
        'a'...'z' => ch - 'a' + 26,
        '0'...'9' => ch - '0' + 52,
        '+' => 62,
        '/' => 63,
        else => null,
    };
}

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
    for (in) |ch| {
        const v = b64val(ch) orelse continue;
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
    while (cap <= MAX_PAYLOAD) {
        const out = flint.xmalloc(u8, cap);
        var outlen: c.uLongf = cap;
        const rc = c.uncompress(out, &outlen, data.ptr, data.len);
        if (rc == c.Z_OK) return out[0..outlen];
        c.free(out);
        if (rc != c.Z_BUF_ERROR or cmd.f != 100) return Err.EINVAL;
        cap *= 2;
    }
    return Err.EFBIG;
}

fn premul(r: u32, g: u32, b: u32, a: u32) u32 {
    if (a == 0) return 0;
    if (a == 255) return 0xff000000 | r << 16 | g << 8 | b;
    return a << 24 | ((r * a + 127) / 255) << 16 | ((g * a + 127) / 255) << 8 | ((b * a + 127) / 255);
}

fn decode(cmd: Cmd, data: []const u8) Err!Stored {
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
            for (0..n) |i| {
                const p = data[i * bpp ..];
                const a: u32 = if (bpp == 4) p[3] else 255;
                px[i] = premul(p[0], p[1], p[2], a);
            }
            return .{ .id = 0, .number = 0, .w = w, .h = h, .pixels = px, .serial = 0 };
        },
        100 => {
            if (data.len > std.math.maxInt(c_int)) return Err.EFBIG;
            const im = c.gdImageCreateFromPngPtr(@intCast(data.len), @constCast(data.ptr));
            if (im == null) return Err.EINVAL;
            defer c.gdImageDestroy(im);
            const w: u32 = @intCast(im.*.sx);
            const h: u32 = @intCast(im.*.sy);
            if (w == 0 or h == 0) return Err.EINVAL;
            if (w > MAX_DIM or h > MAX_DIM) return Err.EFBIG;
            const px = flint.xmalloc(u32, @as(usize, w) * h);
            for (0..h) |y| {
                for (0..w) |xx| {
                    const p = c.gdImageGetPixel(im, @intCast(xx), @intCast(y));
                    var r: c_int = undefined;
                    var g: c_int = undefined;
                    var b: c_int = undefined;
                    var a: c_int = undefined;
                    if (im.*.trueColor != 0) {
                        r = (p >> 16) & 0xff;
                        g = (p >> 8) & 0xff;
                        b = p & 0xff;
                        a = (p >> 24) & 0x7f;
                    } else {
                        const pi: usize = @intCast(p);
                        r = im.*.red[pi];
                        g = im.*.green[pi];
                        b = im.*.blue[pi];
                        a = im.*.alpha[pi];
                    }
                    const alpha: u32 = @intCast(@divTrunc((127 - a) * 255 + 63, 127));
                    px[y * w + xx] = premul(@intCast(r), @intCast(g), @intCast(b), alpha);
                }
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

fn sample(src: *const Stored, fx: f32, fy: f32) u32 {
    const maxx: f32 = @floatFromInt(src.w - 1);
    const maxy: f32 = @floatFromInt(src.h - 1);
    const xx = std.math.clamp(fx, 0, maxx);
    const yy = std.math.clamp(fy, 0, maxy);
    const x0: u32 = @intFromFloat(@floor(xx));
    const y0: u32 = @intFromFloat(@floor(yy));
    const x1 = @min(x0 + 1, src.w - 1);
    const y1 = @min(y0 + 1, src.h - 1);
    const tx = xx - @as(f32, @floatFromInt(x0));
    const ty = yy - @as(f32, @floatFromInt(y0));
    const p00 = src.pixels[y0 * src.w + x0];
    const p10 = src.pixels[y0 * src.w + x1];
    const p01 = src.pixels[y1 * src.w + x0];
    const p11 = src.pixels[y1 * src.w + x1];
    var out: u32 = 0;
    inline for (.{ 0, 8, 16, 24 }) |sh| {
        const a: f32 = @floatFromInt((p00 >> sh) & 0xff);
        const b: f32 = @floatFromInt((p10 >> sh) & 0xff);
        const cc: f32 = @floatFromInt((p01 >> sh) & 0xff);
        const d: f32 = @floatFromInt((p11 >> sh) & 0xff);
        const top = a + (b - a) * tx;
        const bot = cc + (d - cc) * tx;
        const v: u32 = @intFromFloat(@round(top + (bot - top) * ty));
        const vv: u32 = @min(v, 255);
        out |= vv << sh;
    }
    return out;
}

fn place(id: u32, cmd: Cmd) Err!void {
    if (id == 0) return Err.ENOENT;
    const img = find(id) orelse return Err.ENOENT;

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

    const out = flint.xmalloc(u32, @as(usize, dw) * dh);
    defer c.free(out);
    if (dw == sw and dh == sh) {
        for (0..dh) |y| {
            @memcpy(out[y * dw ..][0..dw], img.pixels[(sy + y) * img.w + sx ..][0..dw]);
        }
    } else {
        const scx = @as(f32, @floatFromInt(sw)) / @as(f32, @floatFromInt(dw));
        const scy = @as(f32, @floatFromInt(sh)) / @as(f32, @floatFromInt(dh));
        for (0..dh) |y| {
            const fy = @as(f32, @floatFromInt(sy)) + (@as(f32, @floatFromInt(y)) + 0.5) * scy - 0.5;
            for (0..dw) |xx| {
                const fx = @as(f32, @floatFromInt(sx)) + (@as(f32, @floatFromInt(xx)) + 0.5) * scx - 0.5;
                out[y * dw + xx] = sample(img, fx, fy);
            }
        }
    }

    const ok = flint.placepixels(out, dw, dh, .{
        .kid = id,
        .pid = cmd.p,
        .z = cmd.z,
        .xoff = @intCast(@min(cmd.X, cw - 1)),
        .yoff = @intCast(@min(cmd.Y, ch - 1)),
        .cursor = if (cmd.C == 1) .none else .right,
    });
    if (!ok) return Err.ENOMEM;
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
