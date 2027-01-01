const std = @import("std");
const c = @import("c");
const build_options = @import("build_options");
const flint = @import("flint.zig");
const config = @import("config.zig");
const conffile = @import("conffile.zig");
const be = @import("backend.zig");
const x = @import("x.zig");
const wl = if (build_options.wayland) @import("wl.zig") else struct {};

const die = flint.die;

// A signal stack would sit in every thread's memory, and only helps to print
// a trace after a stack overflow.
pub const std_options: std.Options = .{ .signal_stack_size = null };

fn usage() noreturn {
    const a = std.mem.span(be.argv0);
    die("usage: {s} [-aiv] [-c class] [-f font] [-g geometry]" ++
        " [-n name] [-o file]\n" ++
        "          [-T title] [-t title] [-w windowid]" ++
        " [[-e] command [args ...]]\n" ++
        "       {s} [-aiv] [-c class] [-f font] [-g geometry]" ++
        " [-n name] [-o file]\n" ++
        "          [-T title] [-t title] [-w windowid] -l line" ++
        " [stty_args ...]\n" ++
        "\nSet FLINT_BACKEND=x11 or FLINT_BACKEND=wayland to pick the display backend.\n", .{ a, a });
}

fn eargf(args: *[*:null]?[*:0]u8, argc: *c_int, i: usize, brk: *bool) [*:0]u8 {
    const a0 = args.*[0].?;
    if (a0[i + 1] == 0 and args.*[1] == null) usage();
    brk.* = true;
    if (a0[i + 1] != 0) return a0[i + 1 ..];
    argc.* -= 1;
    args.* += 1;
    return args.*[0].?;
}

// Reads a size and position like 80x24+0-0, where each part is optional.
fn parsegeometry(s_in: []const u8) c_int {
    var s = s_in;
    var mask: c_int = 0;
    if (s.len > 0 and s[0] == '=') s = s[1..];
    if (number(&s)) |w| {
        config.cols = w;
        mask |= c.WidthValue;
    }
    if (s.len > 0 and (s[0] == 'x' or s[0] == 'X')) {
        s = s[1..];
        config.rows = number(&s) orelse return 0;
        mask |= c.HeightValue;
    }
    inline for (.{ &be.geom_x, &be.geom_y }, .{ c.XValue, c.YValue }, .{ c.XNegative, c.YNegative }) |out, has, neg| {
        if (s.len == 0) return mask;
        const minus = s[0] == '-';
        if (!minus and s[0] != '+') return 0;
        s = s[1..];
        const v: c_int = @intCast(@min(number(&s) orelse return 0, 1 << 20));
        out.* = if (minus) -v else v;
        mask |= has | @as(c_int, if (minus) neg else 0);
    }
    return mask;
}

fn number(s: *[]const u8) ?c_uint {
    var n: usize = 0;
    while (n < s.len and std.ascii.isDigit(s.*[n])) n += 1;
    defer s.* = s.*[n..];
    return std.fmt.parseInt(c_uint, s.*[0..n], 10) catch null;
}

fn envis(name: [*:0]const u8, value: []const u8) bool {
    const v = c.getenv(name) orelse return false;
    return std.mem.eql(u8, std.mem.span(v), value);
}

fn wantwayland() bool {
    if (!build_options.wayland) return false;
    if (envis("FLINT_BACKEND", "x11")) return false;
    if (envis("FLINT_BACKEND", "wayland")) return true;
    if (be.opt_embed != null) return false;
    const wd = c.getenv("WAYLAND_DISPLAY") orelse return false;
    return wd[0] != 0;
}

pub export fn main(argc_in: c_int, argv_in: [*:null]?[*:0]u8) callconv(.c) c_int {
    var argc = argc_in;
    var args = argv_in;

    be.argv0 = args[0].?;
    args += 1;
    argc -= 1;
    argloop: while (args[0]) |a0| : ({
        argc -= 1;
        args += 1;
    }) {
        if (!(a0[0] == '-' and a0[1] != 0)) break;
        if (a0[1] == '-' and a0[2] == 0) {
            args += 1;
            argc -= 1;
            break;
        }
        var brk = false;
        var i: usize = 1;
        while (a0[i] != 0 and !brk) : (i += 1) {
            switch (a0[i]) {
                'a' => config.allowaltscreen = false,
                'A' => be.opt_alpha = eargf(&args, &argc, i, &brk),
                'c' => be.opt_class = eargf(&args, &argc, i, &brk),
                'e' => {
                    if (argc > 0) {
                        argc -= 1;
                        args += 1;
                    }
                    break :argloop;
                },
                'f' => be.opt_font = eargf(&args, &argc, i, &brk),
                'g' => be.geom_mask = parsegeometry(std.mem.span(eargf(&args, &argc, i, &brk))),
                'i' => be.opt_fixed = true,
                'o' => be.opt_io = eargf(&args, &argc, i, &brk),
                'l' => be.opt_line = eargf(&args, &argc, i, &brk),
                'n' => be.opt_name = eargf(&args, &argc, i, &brk),
                't', 'T' => be.opt_title = eargf(&args, &argc, i, &brk),
                'w' => be.opt_embed = eargf(&args, &argc, i, &brk),
                'v' => die("{s} " ++ build_options.version ++ "\n", .{std.mem.span(be.argv0)}),
                else => usage(),
            }
        }
    }

    if (argc > 0) be.opt_cmd = args;

    if (be.opt_title == null)
        be.opt_title = if (be.opt_line != null or be.opt_cmd == null) "flint" else be.opt_cmd.?[0];

    _ = c.setlocale(c.LC_CTYPE, "");
    conffile.load();
    config.cols = std.math.clamp(config.cols, 1, 4096);
    config.rows = std.math.clamp(config.rows, 1, 4096);
    flint.wakeinit();
    _ = c.signal(c.SIGUSR1, &be.reloadhandler);
    // Programs that flint writes to may go away at any time.
    _ = c.signal(c.SIGPIPE, c.SIG_IGN);

    if (build_options.wayland and wantwayland()) {
        be.kind = .wayland;
        _ = be.xsetcursor(@intCast(config.cursorshape));
        if (wl.start()) return 0;
        if (envis("FLINT_BACKEND", "wayland")) die("flint: cannot connect to the Wayland compositor\n", .{});
        be.kind = .x11;
    }
    _ = be.xsetcursor(@intCast(config.cursorshape));
    x.start();
    return 0;
}
