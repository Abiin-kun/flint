const std = @import("std");

const version = "0.8.5";

const protocols = [_][2][]const u8{
    .{ "xdg-shell", "stable/xdg-shell/xdg-shell.xml" },
    .{ "xdg-decoration-unstable-v1", "unstable/xdg-decoration/xdg-decoration-unstable-v1.xml" },
    .{ "primary-selection-unstable-v1", "unstable/primary-selection/primary-selection-unstable-v1.xml" },
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const icon = b.option(
        []const u8,
        "icon",
        "Path of the window icon PNG loaded at runtime",
    ) orelse "/usr/local/share/pixmaps/flint.png";
    const wayland = b.option(bool, "wayland", "Build the native Wayland backend (default: true)") orelse true;

    const translate_c = b.addTranslateC(.{
        .root_source_file = b.path("src/c.h"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    for ([_][]const u8{ "x11", "xrender", "xft", "fontconfig", "freetype2", "harfbuzz", "libpng", "zlib" }) |lib| {
        translate_c.linkSystemLibrary(lib, .{});
    }

    var protocol_code: [protocols.len]std.Build.LazyPath = undefined;
    if (wayland) {
        for ([_][]const u8{ "wayland-client", "wayland-cursor", "xkbcommon", "cairo" }) |lib| {
            translate_c.linkSystemLibrary(lib, .{});
        }
        translate_c.addCFlags(&.{"-DFLINT_WAYLAND"});

        const protodir = b.option([]const u8, "wayland-protocols", "wayland-protocols data directory") orelse
            std.mem.trim(u8, b.run(&.{ "pkg-config", "--variable=pkgdatadir", "wayland-protocols" }), " \t\r\n");
        for (protocols, 0..) |proto, i| {
            const xml = b.pathJoin(&.{ protodir, proto[1] });

            const header = b.addSystemCommand(&.{ "wayland-scanner", "client-header" });
            header.addArg(xml);
            const h = header.addOutputFileArg(b.fmt("{s}-client-protocol.h", .{proto[0]}));
            translate_c.addIncludePath(h.dirname());

            const code = b.addSystemCommand(&.{ "wayland-scanner", "private-code" });
            code.addArg(xml);
            protocol_code[i] = code.addOutputFileArg(b.fmt("{s}-protocol.c", .{proto[0]}));
        }
    }
    const c_mod = translate_c.createModule();

    const options = b.addOptions();
    options.addOption([]const u8, "version", version);
    options.addOption([]const u8, "icon", icon);
    options.addOption(bool, "wayland", wayland);

    const is_release = optimize != .debug;
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = is_release,
        .imports = &.{
            .{ .name = "c", .module = c_mod },
            .{ .name = "build_options", .module = options.createModule() },
        },
    });
    exe_mod.linkSystemLibrary("util", .{ .use_pkg_config = .no });
    if (wayland) {
        for (protocol_code) |code| exe_mod.addCSourceFile(.{ .file = code });
    }

    const exe = b.addExecutable(.{
        .name = "flint",
        .root_module = exe_mod,
    });
    exe.lto = if (is_release) .thin else .none;
    exe.link_gc_sections = true;
    b.installArtifact(exe);

    const run_step = b.step("run", "Run flint");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
}
