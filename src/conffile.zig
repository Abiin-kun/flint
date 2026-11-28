const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");
const config = @import("config.zig");

const Settings = struct {
    font: [*:0]const u8,
    font2: @TypeOf(config.font2),
    colorname: @TypeOf(config.colorname),
    termname: [*:0]const u8,
    notify: @TypeOf(config.notify),
    notifycmd: [*:0]const u8,
    smoothscroll: bool,
    shell: [*:0]const u8,
    borderpx: c_int,
    bellvolume: c_int,
    ximspot_update_interval: c_int,
    blinktimeout: u32,
    tabspaces: u32,
    cursorshape: u32,
    cursorthickness: u32,
    alpha: f32,
    cwscale: f32,
    chscale: f32,
};

var defaults: ?Settings = null;
var filebuf: ?[*]u8 = null;

const Define = struct { name: []const u8, value: [*:0]const u8 };
const MAX_DEFINES = 256;

fn snapshot() Settings {
    return .{
        .font = config.font,
        .font2 = config.font2,
        .colorname = config.colorname,
        .termname = config.termname,
        .notify = config.notify,
        .notifycmd = config.notifycmd,
        .smoothscroll = config.smoothscroll,
        .shell = config.shell,
        .borderpx = config.borderpx,
        .bellvolume = config.bellvolume,
        .ximspot_update_interval = config.ximspot_update_interval,
        .blinktimeout = config.blinktimeout,
        .tabspaces = config.tabspaces,
        .cursorshape = config.cursorshape,
        .cursorthickness = config.cursorthickness,
        .alpha = config.alpha,
        .cwscale = config.cwscale,
        .chscale = config.chscale,
    };
}

fn restore(s: Settings) void {
    config.font = s.font;
    config.font2 = s.font2;
    config.colorname = s.colorname;
    config.termname = s.termname;
    config.notify = s.notify;
    config.notifycmd = s.notifycmd;
    config.smoothscroll = s.smoothscroll;
    config.shell = s.shell;
    config.borderpx = s.borderpx;
    config.bellvolume = s.bellvolume;
    config.ximspot_update_interval = s.ximspot_update_interval;
    config.blinktimeout = s.blinktimeout;
    config.tabspaces = s.tabspaces;
    config.cursorshape = s.cursorshape;
    config.cursorthickness = s.cursorthickness;
    config.alpha = s.alpha;
    config.cwscale = s.cwscale;
    config.chscale = s.chscale;
}

pub fn path(buf: []u8) ?[:0]u8 {
    if (c.getenv("XDG_CONFIG_HOME")) |xdg| {
        if (xdg[0] != 0) return flint.fmtZ(buf, "{s}/flint/config", .{std.mem.span(xdg)});
    }
    if (c.getenv("HOME")) |home| return flint.fmtZ(buf, "{s}/.config/flint/config", .{std.mem.span(home)});
    return null;
}

fn readfile(p: [*:0]const u8) ?[]u8 {
    const f = c.fopen(p, "rb") orelse {
        if (flint.errno() != c.ENOENT)
            std.debug.print("flint: config: cannot open {s}: {s}\n", .{ std.mem.span(p), flint.strerr() });
        return null;
    };
    defer _ = c.fclose(f);
    if (c.fseek(f, 0, c.SEEK_END) != 0) return null;
    const size = c.ftell(f);
    if (size < 0) return null;
    _ = c.fseek(f, 0, c.SEEK_SET);
    const n: usize = @intCast(size);
    const data = flint.xmalloc(u8, n + 1);
    const got = c.fread(data, 1, n, f);
    data[got] = 0;
    return data[0..got];
}

pub fn load() void {
    if (defaults) |d| restore(d) else defaults = snapshot();

    var pbuf: [4096]u8 = undefined;
    const p = path(&pbuf) orelse return;
    const data = readfile(p.ptr) orelse return;

    var defines: [MAX_DEFINES]Define = undefined;
    var ndefines: usize = 0;

    var lineno: usize = 0;
    var pos: usize = 0;
    while (pos < data.len) {
        lineno += 1;
        var end = pos;
        while (end < data.len and data[end] != '\n') end += 1;
        const next = end + 1;
        parseline(data, pos, end, lineno, &defines, &ndefines, p);
        pos = next;
    }

    if (filebuf) |old| c.free(old);
    filebuf = data.ptr;
}

inline fn isspace(ch: u8) bool {
    return ch == ' ' or ch == '\t' or ch == '\r';
}

inline fn iskeychar(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '-' or ch == '.' or ch == '*';
}

fn lookup(defines: []const Define, name: []const u8) ?[*:0]const u8 {
    var i = defines.len;
    while (i > 0) {
        i -= 1;
        if (std.mem.eql(u8, defines[i].name, name)) return defines[i].value;
    }
    return null;
}

fn parseline(data: []u8, start: usize, end_in: usize, lineno: usize, defines: *[MAX_DEFINES]Define, ndefines: *usize, file: [:0]const u8) void {
    var s = start;
    var end = end_in;
    while (s < end and isspace(data[s])) s += 1;
    while (end > s and isspace(data[end - 1])) end -= 1;
    if (s >= end) return;
    const line = data[s..end];

    if (std.mem.startsWith(u8, line, "#define") and line.len > 7 and isspace(line[7])) {
        var i: usize = 7;
        while (i < line.len and isspace(line[i])) i += 1;
        const ns = i;
        while (i < line.len and !isspace(line[i])) i += 1;
        const name = line[ns..i];
        while (i < line.len and isspace(line[i])) i += 1;
        if (name.len == 0 or i >= line.len) return warn(file, lineno, "malformed #define");
        if (ndefines.* >= MAX_DEFINES) return warn(file, lineno, "too many #defines");
        data.ptr[end] = 0;
        const raw: [*:0]const u8 = @ptrCast(data[s + i ..].ptr);
        defines[ndefines.*] = .{ .name = name, .value = lookup(defines[0..ndefines.*], line[i..]) orelse raw };
        ndefines.* += 1;
        return;
    }
    if (line[0] == '#' or line[0] == '!' or line[0] == ';') return;

    var i: usize = 0;
    while (i < line.len and iskeychar(line[i])) i += 1;
    var key = line[0..i];
    while (i < line.len and isspace(line[i])) i += 1;
    if (key.len == 0 or i >= line.len or (line[i] != ':' and line[i] != '='))
        return warn(file, lineno, "expected 'key: value' or 'key = value'");
    i += 1;
    while (i < line.len and isspace(line[i])) i += 1;
    if (i >= line.len) return warn(file, lineno, "missing value");

    data.ptr[end] = 0;
    const rawval = line[i..];
    const value: [*:0]const u8 = lookup(defines[0..ndefines.*], rawval) orelse @ptrCast(data[s + i ..].ptr);

    if (std.mem.startsWith(u8, key, "flint.")) {
        key = key[6..];
    } else if (std.mem.startsWith(u8, key, "st.")) {
        key = key[3..];
    } else if (std.mem.startsWith(u8, key, "*.")) {
        key = key[2..];
    } else if (key[0] == '*') {
        key = key[1..];
    } else if (std.mem.findScalar(u8, key, '.') != null) {
        return;
    }

    if (!apply(key, value)) {
        var msg: [128]u8 = undefined;
        warn(file, lineno, flint.fmtZ(&msg, "unknown key '{s}'", .{key}));
    }
}

fn warn(file: [:0]const u8, lineno: usize, msg: []const u8) void {
    std.debug.print("flint: config: {s}:{d}: {s}\n", .{ file, lineno, msg });
}

fn int(v: [*:0]const u8) c_int {
    return @truncate(c.strtol(v, null, 10));
}

fn uint(v: [*:0]const u8) u32 {
    return @truncate(c.strtoul(v, null, 10));
}

fn apply(key: []const u8, v: [*:0]const u8) bool {
    const eq = std.mem.eql;
    if (eq(u8, key, "font")) {
        config.font = v;
    } else if (eq(u8, key, "font2") or eq(u8, key, "fontalt0")) {
        config.font2[0] = v;
    } else if (eq(u8, key, "foreground")) {
        config.colorname[config.defaultfg] = v;
    } else if (eq(u8, key, "background")) {
        config.colorname[config.defaultbg] = v;
    } else if (eq(u8, key, "cursorColor") or eq(u8, key, "cursor")) {
        config.colorname[config.defaultcs] = v;
    } else if (eq(u8, key, "reverseCursor") or eq(u8, key, "reverse-cursor")) {
        config.colorname[config.defaultrcs] = v;
    } else if (std.mem.startsWith(u8, key, "color") and key.len > 5) {
        const n = std.fmt.parseInt(u8, key[5..], 10) catch return false;
        config.colorname[n] = v;
    } else if (eq(u8, key, "termname")) {
        config.termname = v;
    } else if (eq(u8, key, "notify")) {
        const val = std.mem.span(v);
        if (eq(u8, val, "off") or eq(u8, val, "false") or eq(u8, val, "no") or eq(u8, val, "0")) {
            config.notify = .off;
        } else if (eq(u8, val, "unfocused")) {
            config.notify = .unfocused;
        } else {
            config.notify = .always;
        }
    } else if (eq(u8, key, "smoothscroll")) {
        const val = std.mem.span(v);
        config.smoothscroll = !(eq(u8, val, "off") or eq(u8, val, "false") or eq(u8, val, "no") or eq(u8, val, "0"));
    } else if (eq(u8, key, "notifycmd")) {
        config.notifycmd = v;
    } else if (eq(u8, key, "shell")) {
        config.shell = v;
    } else if (eq(u8, key, "borderpx")) {
        config.borderpx = int(v);
    } else if (eq(u8, key, "bellvolume")) {
        config.bellvolume = int(v);
    } else if (eq(u8, key, "ximspot_update_interval")) {
        config.ximspot_update_interval = int(v);
    } else if (eq(u8, key, "blinktimeout")) {
        config.blinktimeout = uint(v);
    } else if (eq(u8, key, "tabspaces")) {
        config.tabspaces = uint(v);
    } else if (eq(u8, key, "cursorshape")) {
        config.cursorshape = uint(v);
    } else if (eq(u8, key, "cursorthickness")) {
        config.cursorthickness = uint(v);
    } else if (eq(u8, key, "alpha")) {
        config.alpha = c.strtof(v, null);
    } else if (eq(u8, key, "cwscale")) {
        config.cwscale = c.strtof(v, null);
    } else if (eq(u8, key, "chscale")) {
        config.chscale = c.strtof(v, null);
    } else {
        return false;
    }
    return true;
}
