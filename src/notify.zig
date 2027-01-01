const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");
const config = @import("config.zig");
const win = @import("backend.zig");

pub const Mode = enum { always, unfocused, off };

pub const Urgency = enum { low, normal, critical };

const MAX_TEXT = 1024;

const Pending = struct {
    id: [64]u8 = undefined,
    idlen: usize = 0,
    title: [MAX_TEXT]u8 = undefined,
    titlelen: usize = 0,
    body: [MAX_TEXT]u8 = undefined,
    bodylen: usize = 0,
    urgency: Urgency = .normal,
    only_unfocused: bool = false,
    active: bool = false,
};

var pending: Pending = .{};

pub fn send(title: []const u8, body: []const u8, urgency: Urgency, only_unfocused: bool) void {
    if (config.notify == .off) return;
    if ((config.notify == .unfocused or only_unfocused) and win.xisfocused()) return;
    if (title.len == 0 and body.len == 0) return;

    var tbuf: [MAX_TEXT + 1]u8 = undefined;
    var bbuf: [MAX_TEXT + 1]u8 = undefined;
    const t = terminate(&tbuf, if (title.len > 0) title else "flint");
    const b = terminate(&bbuf, body);

    const level: [*:0]const u8 = switch (urgency) {
        .low => "low",
        .normal => "normal",
        .critical => "critical",
    };
    var argv = [_:null]?[*:0]const u8{ config.notifycmd, "-a", "flint", "-u", level, "--", t, b };
    if (body.len == 0) argv[7] = null;

    const child = c.fork();
    if (child < 0) return;
    if (child == 0) {
        if (c.fork() == 0) {
            _ = c.setsid();
            flint.childsignals();
            const devnull = c.open("/dev/null", c.O_RDWR);
            if (devnull >= 0) {
                _ = c.dup2(devnull, 0);
                _ = c.dup2(devnull, 1);
                _ = c.dup2(devnull, 2);
            }
            _ = c.execvp(config.notifycmd, @ptrCast(&argv));
        }
        c._exit(0);
    }
    var status: c_int = 0;
    _ = c.waitpid(child, &status, 0);
}

fn terminate(buf: *[MAX_TEXT + 1]u8, s: []const u8) [*:0]const u8 {
    var n: usize = 0;
    for (s) |ch| {
        if (n >= MAX_TEXT) break;
        if (ch == 0) continue;
        buf[n] = if (ch < 0x20 and ch != '\n' and ch != '\t') ' ' else ch;
        n += 1;
    }
    buf[n] = 0;
    return @ptrCast(buf[0..n :0].ptr);
}

fn append(dst: []u8, len: *usize, src: []const u8) void {
    const n = @min(src.len, dst.len - len.*);
    @memcpy(dst[len.* .. len.* + n], src[0..n]);
    len.* += n;
}

fn b64val(ch: u8) ?u6 {
    return switch (ch) {
        'A'...'Z' => @intCast(ch - 'A'),
        'a'...'z' => @intCast(ch - 'a' + 26),
        '0'...'9' => @intCast(ch - '0' + 52),
        '+', '-' => 62,
        '/', '_' => 63,
        else => null,
    };
}

fn b64decode(out: []u8, in: []const u8) usize {
    var acc: u32 = 0;
    var bits: u5 = 0;
    var n: usize = 0;
    for (in) |ch| {
        const v = b64val(ch) orelse continue;
        acc = (acc << 6) | v;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            if (n < out.len) {
                out[n] = @truncate(acc >> bits);
                n += 1;
            }
        }
    }
    return n;
}

pub fn osc99(metadata: []const u8, payload: []const u8) void {
    var id: []const u8 = "";
    var done = true;
    var is_body = false;
    var base64 = false;
    var urgency: ?Urgency = null;
    var only_unfocused = false;

    var it = std.mem.splitScalar(u8, metadata, ':');
    while (it.next()) |kv| {
        if (kv.len < 2 or kv[1] != '=') continue;
        const v = kv[2..];
        switch (kv[0]) {
            'i' => id = v,
            'd' => done = !std.mem.eql(u8, v, "0"),
            'p' => {
                if (std.mem.eql(u8, v, "body")) {
                    is_body = true;
                } else if (!std.mem.eql(u8, v, "title")) {
                    return;
                }
            },
            'e' => base64 = std.mem.eql(u8, v, "1"),
            'u' => urgency = if (std.mem.eql(u8, v, "0")) .low else if (std.mem.eql(u8, v, "2")) .critical else .normal,
            'o' => only_unfocused = !std.mem.eql(u8, v, "always"),
            else => {},
        }
    }

    if (pending.active and !std.mem.eql(u8, pending.id[0..pending.idlen], id)) pending = .{};
    if (!pending.active) {
        pending = .{ .active = true };
        append(&pending.id, &pending.idlen, id);
    }
    if (urgency) |u| pending.urgency = u;
    if (only_unfocused) pending.only_unfocused = true;

    var tmp: [MAX_TEXT]u8 = undefined;
    const text = if (base64) tmp[0..b64decode(&tmp, payload)] else payload;
    if (is_body) {
        append(&pending.body, &pending.bodylen, text);
    } else {
        append(&pending.title, &pending.titlelen, text);
    }

    if (done) {
        send(pending.title[0..pending.titlelen], pending.body[0..pending.bodylen], pending.urgency, pending.only_unfocused);
        pending = .{};
    }
}
