//! Loads libraries that are not always needed. Linking them instead would
//! make every start slower and every window bigger.

const std = @import("std");
const c = @import("c");

/// Opens the first of the names that exists and looks up the functions that
/// the fields of T are named after. Returns null if anything is missing.
pub fn load(comptime T: type, names: []const [*:0]const u8) ?T {
    const lib = for (names) |name| {
        if (c.dlopen(name, c.RTLD_NOW | c.RTLD_LOCAL)) |l| break l;
    } else return null;
    var out: T = undefined;
    inline for (comptime std.meta.fieldNames(T)) |name| {
        const sym = c.dlsym(lib, name) orelse return null;
        @field(out, name) = @ptrCast(@alignCast(sym));
    }
    return out;
}
