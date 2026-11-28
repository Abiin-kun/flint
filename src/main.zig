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
                'g' => be.geom_mask = c.XParseGeometry(eargf(&args, &argc, i, &brk), &be.geom_x, &be.geom_y, &config.cols, &config.rows),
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
    config.cols = @max(config.cols, 1);
    config.rows = @max(config.rows, 1);
    _ = c.signal(c.SIGUSR1, &be.reloadhandler);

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
