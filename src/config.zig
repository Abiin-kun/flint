const std = @import("std");
const c = @import("c");
const flint = @import("flint.zig");
const x = @import("backend.zig");

const Arg = flint.Arg;
const XK_ANY_MOD = x.XK_ANY_MOD;
const XK_NO_MOD = x.XK_NO_MOD;
const XK_SWITCH_MOD = x.XK_SWITCH_MOD;
const key = x.key;
const shortcut = x.shortcut;

pub var font: [*:0]const u8 = "JetBrainsMono Nerd Font :pixelsize=15:antialias=true:autohint=true";
pub var font2 = [_][*:0]const u8{"JetBrainsMono Nerd Font :pixelsize=15:antialias=true:autohint=true"};
pub var borderpx: c_int = 0;

pub var shell: [*:0]const u8 = "/bin/sh";
pub var utmp: ?[*:0]const u8 = null;
pub var stty_args: [*:0]const u8 = "stty raw pass8 nl -echo -iexten -cstopb 38400";

pub var vtiden: [*:0]const u8 = "\x1b[?62;4c";

pub var cwscale: f32 = 1.0;
pub var chscale: f32 = 1.0;

pub const worddelimiters = [_]flint.Rune{' '};

pub var doubleclicktimeout: u32 = 300;
pub var tripleclicktimeout: u32 = 600;

pub var allowaltscreen = true;

pub var minlatency: f64 = 8;
pub var maxlatency: f64 = 33;

pub var su_timeout: u32 = 200;

pub var blinktimeout: u32 = 800;

pub var ximspot_update_interval: c_int = 1000;

pub var cursorthickness: u32 = 2;

pub const boxdraw = true;
pub const boxdraw_bold = true;

pub const boxdraw_braille = true;

pub var bellvolume: c_int = 0;

pub var termname: [*:0]const u8 = "flint-256color";

pub var notify: @import("notify.zig").Mode = .always;
pub var notifycmd: [*:0]const u8 = "notify-send";

pub var tabspaces: u32 = 8;

pub var alpha: f32 = 1.0;

pub var colorname: [260]?[*:0]const u8 = blk: {
    var t: [260]?[*:0]const u8 = @splat(null);
    t[0] = "#282828";
    t[1] = "#cc241d";
    t[2] = "#98971a";
    t[3] = "#d79921";
    t[4] = "#458588";
    t[5] = "#b16286";
    t[6] = "#689d6a";
    t[7] = "#a89984";
    t[8] = "#928374";
    t[9] = "#fb4934";
    t[10] = "#b8bb26";
    t[11] = "#fabd2f";
    t[12] = "#83a598";
    t[13] = "#d3869b";
    t[14] = "#8ec07c";
    t[15] = "#ebdbb2";
    t[256] = "#add8e6";
    t[257] = "#555555";
    t[258] = "#282828";
    t[259] = "#ffffff";
    break :blk t;
};

pub var defaultfg: u32 = 259;
pub var defaultbg: u32 = 258;
pub var defaultcs: u32 = 256;
pub var defaultrcs: u32 = 257;

pub var cursorshape: u32 = 1;

pub var cols: c_uint = 80;
pub var rows: c_uint = 24;

pub var mouseshape: c_uint = c.XC_xterm;
pub var mousefg: u32 = 7;
pub var mousebg: u32 = 0;

pub var defaultattr: u32 = 11;

pub const mousescrollincrement: i32 = 3;
pub const mshortcuts = [_]x.MouseShortcut{
    x.mouseshortcut(c.Button4, XK_NO_MOD, "\x19"),
    x.mouseshortcut(c.Button5, XK_NO_MOD, "\x05"),
};

const MODKEY = c.Mod1Mask;
const TERMMOD = c.Mod4Mask | c.ShiftMask;

pub const mkeys = [_]flint.MouseKey{
    x.mousekey(c.Button4, XK_NO_MOD, flint.kscrollup, .{ .i = mousescrollincrement }),
    x.mousekey(c.Button5, XK_NO_MOD, flint.kscrolldown, .{ .i = mousescrollincrement }),
    x.mousekey(c.Button4, c.Mod4Mask, x.zoom, .{ .f = 1 }),
    x.mousekey(c.Button5, c.Mod4Mask, x.zoom, .{ .f = -1 }),
};

const openurlcmd = [_:null]?[*:0]const u8{ "/bin/sh", "-c", "flint-urlhandler", "externalpipe" };

const copyurlcmd = [_:null]?[*:0]const u8{
    "/bin/sh",
    "-c",
    "tmp=$(sed 's/.*│//g' | tr -d '\n' | grep -aEo '(((http|https|gopher|gemini|ftp|ftps|git)://|www\\.)[a-zA-Z0-9.]*[:]?[a-zA-Z0-9./@$&%?$#=_-~]*)|((magnet:\\?xt=urn:btih:)[a-zA-Z0-9]*)' | uniq | sed 's/^www./http:\\/\\/www\\./g' ); IFS=; [ ! -z $tmp ] && echo $tmp | dmenu -i -p 'Copy which url?' -l 10 | tr -d '\n' | xclip -selection clipboard",
    "externalpipe",
};

const copyoutput = [_:null]?[*:0]const u8{ "/bin/sh", "-c", "flint-copyout", "externalpipe" };

pub const shortcuts = [_]x.Shortcut{
    shortcut(XK_ANY_MOD, c.XK_Break, flint.sendbreak, .{ .i = 0 }),
    shortcut(c.ControlMask, c.XK_Print, flint.toggleprinter, .{ .i = 0 }),
    shortcut(c.ShiftMask, c.XK_Print, flint.printscreen, .{ .i = 0 }),
    shortcut(XK_ANY_MOD, c.XK_Print, flint.printsel, .{ .i = 0 }),
    shortcut(MODKEY, c.XK_comma, x.zoom, .{ .f = 1 }),
    shortcut(MODKEY, c.XK_period, x.zoom, .{ .f = -1 }),
    shortcut(MODKEY, c.XK_g, x.zoomreset, .{ .f = 0 }),
    shortcut(c.ControlMask | c.ShiftMask, c.XK_C, x.clipcopy, .{ .i = 0 }),
    shortcut(c.ShiftMask, c.XK_Insert, x.clippaste, .{ .i = 0 }),
    shortcut(c.ControlMask | c.ShiftMask, c.XK_V, x.clippaste, .{ .i = 0 }),
    shortcut(XK_ANY_MOD, c.Button2, x.selpaste, .{ .i = 0 }),
    shortcut(MODKEY, c.XK_Num_Lock, x.numlock, .{ .i = 0 }),
    shortcut(c.ControlMask | c.ShiftMask, c.XK_U, flint.iso14755, .{ .i = 0 }),
    shortcut(c.ShiftMask, c.XK_Page_Up, flint.kscrollup, .{ .i = -1 }),
    shortcut(c.ShiftMask, c.XK_Page_Down, flint.kscrolldown, .{ .i = -1 }),
    shortcut(MODKEY, c.XK_Page_Up, flint.kscrollup, .{ .i = -1 }),
    shortcut(MODKEY, c.XK_Page_Down, flint.kscrolldown, .{ .i = -1 }),
    shortcut(MODKEY, c.XK_k, flint.kscrollup, .{ .i = 1 }),
    shortcut(MODKEY, c.XK_j, flint.kscrolldown, .{ .i = 1 }),
    shortcut(MODKEY, c.XK_Up, flint.kscrollup, .{ .i = 1 }),
    shortcut(MODKEY, c.XK_Down, flint.kscrolldown, .{ .i = 1 }),
    shortcut(MODKEY, c.XK_u, flint.kscrollup, .{ .i = -1 }),
    shortcut(MODKEY, c.XK_d, flint.kscrolldown, .{ .i = -1 }),
    shortcut(MODKEY, c.XK_s, x.changealpha, .{ .f = -0.05 }),
    shortcut(MODKEY, c.XK_a, x.changealpha, .{ .f = 0.05 }),
    shortcut(MODKEY, c.XK_m, x.changealpha, .{ .f = 2.00 }),
    shortcut(TERMMOD, c.XK_Up, x.zoom, .{ .f = 1 }),
    shortcut(TERMMOD, c.XK_Down, x.zoom, .{ .f = -1 }),
    shortcut(TERMMOD, c.XK_K, x.zoom, .{ .f = 1 }),
    shortcut(TERMMOD, c.XK_J, x.zoom, .{ .f = -1 }),
    shortcut(TERMMOD, c.XK_U, x.zoom, .{ .f = 2 }),
    shortcut(TERMMOD, c.XK_D, x.zoom, .{ .f = -2 }),
    shortcut(MODKEY, c.XK_l, flint.externalpipe, .{ .v = &openurlcmd }),
    shortcut(MODKEY, c.XK_y, flint.externalpipe, .{ .v = &copyurlcmd }),
    shortcut(MODKEY, c.XK_o, flint.externalpipe, .{ .v = &copyoutput }),
    shortcut(TERMMOD, c.XK_Return, flint.newterm, .{ .i = 0 }),
};

pub const mappedkeys = [_]c.KeySym{std.math.maxInt(c.KeySym)};

pub const ignoremod: u32 = c.Mod2Mask | XK_SWITCH_MOD;

pub const forceselmod: u32 = c.ShiftMask;

pub const keys = [_]x.Key{
    key(c.XK_KP_Home, c.ShiftMask, "\x1b[2J", 0, -1),
    key(c.XK_KP_Home, c.ShiftMask, "\x1b[1;2H", 0, 1),
    key(c.XK_KP_Home, XK_ANY_MOD, "\x1b[H", 0, -1),
    key(c.XK_KP_Home, XK_ANY_MOD, "\x1b[1~", 0, 1),
    key(c.XK_KP_Up, XK_ANY_MOD, "\x1bOx", 1, 0),
    key(c.XK_KP_Up, XK_ANY_MOD, "\x1b[A", 0, -1),
    key(c.XK_KP_Up, XK_ANY_MOD, "\x1bOA", 0, 1),
    key(c.XK_KP_Down, XK_ANY_MOD, "\x1bOr", 1, 0),
    key(c.XK_KP_Down, XK_ANY_MOD, "\x1b[B", 0, -1),
    key(c.XK_KP_Down, XK_ANY_MOD, "\x1bOB", 0, 1),
    key(c.XK_KP_Left, XK_ANY_MOD, "\x1bOt", 1, 0),
    key(c.XK_KP_Left, XK_ANY_MOD, "\x1b[D", 0, -1),
    key(c.XK_KP_Left, XK_ANY_MOD, "\x1bOD", 0, 1),
    key(c.XK_KP_Right, XK_ANY_MOD, "\x1bOv", 1, 0),
    key(c.XK_KP_Right, XK_ANY_MOD, "\x1b[C", 0, -1),
    key(c.XK_KP_Right, XK_ANY_MOD, "\x1bOC", 0, 1),
    key(c.XK_KP_Prior, c.ShiftMask, "\x1b[5;2~", 0, 0),
    key(c.XK_KP_Prior, XK_ANY_MOD, "\x1b[5~", 0, 0),
    key(c.XK_KP_Begin, XK_ANY_MOD, "\x1b[E", 0, 0),
    key(c.XK_KP_End, c.ControlMask, "\x1b[J", -1, 0),
    key(c.XK_KP_End, c.ControlMask, "\x1b[1;5F", 1, 0),
    key(c.XK_KP_End, c.ShiftMask, "\x1b[K", -1, 0),
    key(c.XK_KP_End, c.ShiftMask, "\x1b[1;2F", 1, 0),
    key(c.XK_KP_End, XK_ANY_MOD, "\x1b[4~", 0, 0),
    key(c.XK_KP_Next, c.ShiftMask, "\x1b[6;2~", 0, 0),
    key(c.XK_KP_Next, XK_ANY_MOD, "\x1b[6~", 0, 0),
    key(c.XK_KP_Insert, c.ShiftMask, "\x1b[2;2~", 1, 0),
    key(c.XK_KP_Insert, c.ShiftMask, "\x1b[4l", -1, 0),
    key(c.XK_KP_Insert, c.ControlMask, "\x1b[L", -1, 0),
    key(c.XK_KP_Insert, c.ControlMask, "\x1b[2;5~", 1, 0),
    key(c.XK_KP_Insert, XK_ANY_MOD, "\x1b[4h", -1, 0),
    key(c.XK_KP_Insert, XK_ANY_MOD, "\x1b[2~", 1, 0),
    key(c.XK_KP_Delete, c.ControlMask, "\x1b[M", -1, 0),
    key(c.XK_KP_Delete, c.ControlMask, "\x1b[3;5~", 1, 0),
    key(c.XK_KP_Delete, c.ShiftMask, "\x1b[2K", -1, 0),
    key(c.XK_KP_Delete, c.ShiftMask, "\x1b[3;2~", 1, 0),
    key(c.XK_KP_Delete, XK_ANY_MOD, "\x1b[3~", -1, 0),
    key(c.XK_KP_Delete, XK_ANY_MOD, "\x1b[3~", 1, 0),
    key(c.XK_KP_Multiply, XK_ANY_MOD, "\x1bOj", 2, 0),
    key(c.XK_KP_Add, XK_ANY_MOD, "\x1bOk", 2, 0),
    key(c.XK_KP_Enter, XK_ANY_MOD, "\x1bOM", 2, 0),
    key(c.XK_KP_Enter, XK_ANY_MOD, "\r", -1, 0),
    key(c.XK_KP_Subtract, XK_ANY_MOD, "\x1bOm", 2, 0),
    key(c.XK_KP_Decimal, XK_ANY_MOD, "\x1bOn", 2, 0),
    key(c.XK_KP_Divide, XK_ANY_MOD, "\x1bOo", 2, 0),
    key(c.XK_KP_0, XK_ANY_MOD, "\x1bOp", 2, 0),
    key(c.XK_KP_1, XK_ANY_MOD, "\x1bOq", 2, 0),
    key(c.XK_KP_2, XK_ANY_MOD, "\x1bOr", 2, 0),
    key(c.XK_KP_3, XK_ANY_MOD, "\x1bOs", 2, 0),
    key(c.XK_KP_4, XK_ANY_MOD, "\x1bOt", 2, 0),
    key(c.XK_KP_5, XK_ANY_MOD, "\x1bOu", 2, 0),
    key(c.XK_KP_6, XK_ANY_MOD, "\x1bOv", 2, 0),
    key(c.XK_KP_7, XK_ANY_MOD, "\x1bOw", 2, 0),
    key(c.XK_KP_8, XK_ANY_MOD, "\x1bOx", 2, 0),
    key(c.XK_KP_9, XK_ANY_MOD, "\x1bOy", 2, 0),
    key(c.XK_Up, c.ShiftMask, "\x1b[1;2A", 0, 0),
    key(c.XK_Up, c.Mod1Mask, "\x1b[1;3A", 0, 0),
    key(c.XK_Up, c.ShiftMask | c.Mod1Mask, "\x1b[1;4A", 0, 0),
    key(c.XK_Up, c.ControlMask, "\x1b[1;5A", 0, 0),
    key(c.XK_Up, c.ShiftMask | c.ControlMask, "\x1b[1;6A", 0, 0),
    key(c.XK_Up, c.ControlMask | c.Mod1Mask, "\x1b[1;7A", 0, 0),
    key(c.XK_Up, c.ShiftMask | c.ControlMask | c.Mod1Mask, "\x1b[1;8A", 0, 0),
    key(c.XK_Up, XK_ANY_MOD, "\x1b[A", 0, -1),
    key(c.XK_Up, XK_ANY_MOD, "\x1bOA", 0, 1),
    key(c.XK_Down, c.ShiftMask, "\x1b[1;2B", 0, 0),
    key(c.XK_Down, c.Mod1Mask, "\x1b[1;3B", 0, 0),
    key(c.XK_Down, c.ShiftMask | c.Mod1Mask, "\x1b[1;4B", 0, 0),
    key(c.XK_Down, c.ControlMask, "\x1b[1;5B", 0, 0),
    key(c.XK_Down, c.ShiftMask | c.ControlMask, "\x1b[1;6B", 0, 0),
    key(c.XK_Down, c.ControlMask | c.Mod1Mask, "\x1b[1;7B", 0, 0),
    key(c.XK_Down, c.ShiftMask | c.ControlMask | c.Mod1Mask, "\x1b[1;8B", 0, 0),
    key(c.XK_Down, XK_ANY_MOD, "\x1b[B", 0, -1),
    key(c.XK_Down, XK_ANY_MOD, "\x1bOB", 0, 1),
    key(c.XK_Left, c.ShiftMask, "\x1b[1;2D", 0, 0),
    key(c.XK_Left, c.Mod1Mask, "\x1b[1;3D", 0, 0),
    key(c.XK_Left, c.ShiftMask | c.Mod1Mask, "\x1b[1;4D", 0, 0),
    key(c.XK_Left, c.ControlMask, "\x1b[1;5D", 0, 0),
    key(c.XK_Left, c.ShiftMask | c.ControlMask, "\x1b[1;6D", 0, 0),
    key(c.XK_Left, c.ControlMask | c.Mod1Mask, "\x1b[1;7D", 0, 0),
    key(c.XK_Left, c.ShiftMask | c.ControlMask | c.Mod1Mask, "\x1b[1;8D", 0, 0),
    key(c.XK_Left, XK_ANY_MOD, "\x1b[D", 0, -1),
    key(c.XK_Left, XK_ANY_MOD, "\x1bOD", 0, 1),
    key(c.XK_Right, c.ShiftMask, "\x1b[1;2C", 0, 0),
    key(c.XK_Right, c.Mod1Mask, "\x1b[1;3C", 0, 0),
    key(c.XK_Right, c.ShiftMask | c.Mod1Mask, "\x1b[1;4C", 0, 0),
    key(c.XK_Right, c.ControlMask, "\x1b[1;5C", 0, 0),
    key(c.XK_Right, c.ShiftMask | c.ControlMask, "\x1b[1;6C", 0, 0),
    key(c.XK_Right, c.ControlMask | c.Mod1Mask, "\x1b[1;7C", 0, 0),
    key(c.XK_Right, c.ShiftMask | c.ControlMask | c.Mod1Mask, "\x1b[1;8C", 0, 0),
    key(c.XK_Right, XK_ANY_MOD, "\x1b[C", 0, -1),
    key(c.XK_Right, XK_ANY_MOD, "\x1bOC", 0, 1),
    key(c.XK_ISO_Left_Tab, c.ShiftMask, "\x1b[Z", 0, 0),
    key(c.XK_Return, c.Mod1Mask, "\x1b\r", 0, 0),
    key(c.XK_Return, XK_ANY_MOD, "\r", 0, 0),
    key(c.XK_Insert, c.ShiftMask, "\x1b[4l", -1, 0),
    key(c.XK_Insert, c.ShiftMask, "\x1b[2;2~", 1, 0),
    key(c.XK_Insert, c.ControlMask, "\x1b[L", -1, 0),
    key(c.XK_Insert, c.ControlMask, "\x1b[2;5~", 1, 0),
    key(c.XK_Insert, XK_ANY_MOD, "\x1b[4h", -1, 0),
    key(c.XK_Insert, XK_ANY_MOD, "\x1b[2~", 1, 0),
    key(c.XK_Delete, c.ControlMask, "\x1b[M", -1, 0),
    key(c.XK_Delete, c.ControlMask, "\x1b[3;5~", 1, 0),
    key(c.XK_Delete, c.ShiftMask, "\x1b[2K", -1, 0),
    key(c.XK_Delete, c.ShiftMask, "\x1b[3;2~", 1, 0),
    key(c.XK_Delete, XK_ANY_MOD, "\x1b[3~", -1, 0),
    key(c.XK_Delete, XK_ANY_MOD, "\x1b[3~", 1, 0),
    key(c.XK_BackSpace, XK_NO_MOD, "\x7f", 0, 0),
    key(c.XK_BackSpace, c.Mod1Mask, "\x1b\x7f", 0, 0),
    key(c.XK_Home, c.ShiftMask, "\x1b[2J", 0, -1),
    key(c.XK_Home, c.ShiftMask, "\x1b[1;2H", 0, 1),
    key(c.XK_Home, XK_ANY_MOD, "\x1b[H", 0, -1),
    key(c.XK_Home, XK_ANY_MOD, "\x1b[1~", 0, 1),
    key(c.XK_End, c.ControlMask, "\x1b[J", -1, 0),
    key(c.XK_End, c.ControlMask, "\x1b[1;5F", 1, 0),
    key(c.XK_End, c.ShiftMask, "\x1b[K", -1, 0),
    key(c.XK_End, c.ShiftMask, "\x1b[1;2F", 1, 0),
    key(c.XK_End, XK_ANY_MOD, "\x1b[4~", 0, 0),
    key(c.XK_Prior, c.ControlMask, "\x1b[5;5~", 0, 0),
    key(c.XK_Prior, c.ShiftMask, "\x1b[5;2~", 0, 0),
    key(c.XK_Prior, XK_ANY_MOD, "\x1b[5~", 0, 0),
    key(c.XK_Next, c.ControlMask, "\x1b[6;5~", 0, 0),
    key(c.XK_Next, c.ShiftMask, "\x1b[6;2~", 0, 0),
    key(c.XK_Next, XK_ANY_MOD, "\x1b[6~", 0, 0),
    key(c.XK_F1, XK_NO_MOD, "\x1bOP", 0, 0),
    key(c.XK_F1, c.ShiftMask, "\x1b[1;2P", 0, 0),
    key(c.XK_F1, c.ControlMask, "\x1b[1;5P", 0, 0),
    key(c.XK_F1, c.Mod4Mask, "\x1b[1;6P", 0, 0),
    key(c.XK_F1, c.Mod1Mask, "\x1b[1;3P", 0, 0),
    key(c.XK_F1, c.Mod3Mask, "\x1b[1;4P", 0, 0),
    key(c.XK_F2, XK_NO_MOD, "\x1bOQ", 0, 0),
    key(c.XK_F2, c.ShiftMask, "\x1b[1;2Q", 0, 0),
    key(c.XK_F2, c.ControlMask, "\x1b[1;5Q", 0, 0),
    key(c.XK_F2, c.Mod4Mask, "\x1b[1;6Q", 0, 0),
    key(c.XK_F2, c.Mod1Mask, "\x1b[1;3Q", 0, 0),
    key(c.XK_F2, c.Mod3Mask, "\x1b[1;4Q", 0, 0),
    key(c.XK_F3, XK_NO_MOD, "\x1bOR", 0, 0),
    key(c.XK_F3, c.ShiftMask, "\x1b[1;2R", 0, 0),
    key(c.XK_F3, c.ControlMask, "\x1b[1;5R", 0, 0),
    key(c.XK_F3, c.Mod4Mask, "\x1b[1;6R", 0, 0),
    key(c.XK_F3, c.Mod1Mask, "\x1b[1;3R", 0, 0),
    key(c.XK_F3, c.Mod3Mask, "\x1b[1;4R", 0, 0),
    key(c.XK_F4, XK_NO_MOD, "\x1bOS", 0, 0),
    key(c.XK_F4, c.ShiftMask, "\x1b[1;2S", 0, 0),
    key(c.XK_F4, c.ControlMask, "\x1b[1;5S", 0, 0),
    key(c.XK_F4, c.Mod4Mask, "\x1b[1;6S", 0, 0),
    key(c.XK_F4, c.Mod1Mask, "\x1b[1;3S", 0, 0),
    key(c.XK_F5, XK_NO_MOD, "\x1b[15~", 0, 0),
    key(c.XK_F5, c.ShiftMask, "\x1b[15;2~", 0, 0),
    key(c.XK_F5, c.ControlMask, "\x1b[15;5~", 0, 0),
    key(c.XK_F5, c.Mod4Mask, "\x1b[15;6~", 0, 0),
    key(c.XK_F5, c.Mod1Mask, "\x1b[15;3~", 0, 0),
    key(c.XK_F6, XK_NO_MOD, "\x1b[17~", 0, 0),
    key(c.XK_F6, c.ShiftMask, "\x1b[17;2~", 0, 0),
    key(c.XK_F6, c.ControlMask, "\x1b[17;5~", 0, 0),
    key(c.XK_F6, c.Mod4Mask, "\x1b[17;6~", 0, 0),
    key(c.XK_F6, c.Mod1Mask, "\x1b[17;3~", 0, 0),
    key(c.XK_F7, XK_NO_MOD, "\x1b[18~", 0, 0),
    key(c.XK_F7, c.ShiftMask, "\x1b[18;2~", 0, 0),
    key(c.XK_F7, c.ControlMask, "\x1b[18;5~", 0, 0),
    key(c.XK_F7, c.Mod4Mask, "\x1b[18;6~", 0, 0),
    key(c.XK_F7, c.Mod1Mask, "\x1b[18;3~", 0, 0),
    key(c.XK_F8, XK_NO_MOD, "\x1b[19~", 0, 0),
    key(c.XK_F8, c.ShiftMask, "\x1b[19;2~", 0, 0),
    key(c.XK_F8, c.ControlMask, "\x1b[19;5~", 0, 0),
    key(c.XK_F8, c.Mod4Mask, "\x1b[19;6~", 0, 0),
    key(c.XK_F8, c.Mod1Mask, "\x1b[19;3~", 0, 0),
    key(c.XK_F9, XK_NO_MOD, "\x1b[20~", 0, 0),
    key(c.XK_F9, c.ShiftMask, "\x1b[20;2~", 0, 0),
    key(c.XK_F9, c.ControlMask, "\x1b[20;5~", 0, 0),
    key(c.XK_F9, c.Mod4Mask, "\x1b[20;6~", 0, 0),
    key(c.XK_F9, c.Mod1Mask, "\x1b[20;3~", 0, 0),
    key(c.XK_F10, XK_NO_MOD, "\x1b[21~", 0, 0),
    key(c.XK_F10, c.ShiftMask, "\x1b[21;2~", 0, 0),
    key(c.XK_F10, c.ControlMask, "\x1b[21;5~", 0, 0),
    key(c.XK_F10, c.Mod4Mask, "\x1b[21;6~", 0, 0),
    key(c.XK_F10, c.Mod1Mask, "\x1b[21;3~", 0, 0),
    key(c.XK_F11, XK_NO_MOD, "\x1b[23~", 0, 0),
    key(c.XK_F11, c.ShiftMask, "\x1b[23;2~", 0, 0),
    key(c.XK_F11, c.ControlMask, "\x1b[23;5~", 0, 0),
    key(c.XK_F11, c.Mod4Mask, "\x1b[23;6~", 0, 0),
    key(c.XK_F11, c.Mod1Mask, "\x1b[23;3~", 0, 0),
    key(c.XK_F12, XK_NO_MOD, "\x1b[24~", 0, 0),
    key(c.XK_F12, c.ShiftMask, "\x1b[24;2~", 0, 0),
    key(c.XK_F12, c.ControlMask, "\x1b[24;5~", 0, 0),
    key(c.XK_F12, c.Mod4Mask, "\x1b[24;6~", 0, 0),
    key(c.XK_F12, c.Mod1Mask, "\x1b[24;3~", 0, 0),
    key(c.XK_F13, XK_NO_MOD, "\x1b[1;2P", 0, 0),
    key(c.XK_F14, XK_NO_MOD, "\x1b[1;2Q", 0, 0),
    key(c.XK_F15, XK_NO_MOD, "\x1b[1;2R", 0, 0),
    key(c.XK_F16, XK_NO_MOD, "\x1b[1;2S", 0, 0),
    key(c.XK_F17, XK_NO_MOD, "\x1b[15;2~", 0, 0),
    key(c.XK_F18, XK_NO_MOD, "\x1b[17;2~", 0, 0),
    key(c.XK_F19, XK_NO_MOD, "\x1b[18;2~", 0, 0),
    key(c.XK_F20, XK_NO_MOD, "\x1b[19;2~", 0, 0),
    key(c.XK_F21, XK_NO_MOD, "\x1b[20;2~", 0, 0),
    key(c.XK_F22, XK_NO_MOD, "\x1b[21;2~", 0, 0),
    key(c.XK_F23, XK_NO_MOD, "\x1b[23;2~", 0, 0),
    key(c.XK_F24, XK_NO_MOD, "\x1b[24;2~", 0, 0),
    key(c.XK_F25, XK_NO_MOD, "\x1b[1;5P", 0, 0),
    key(c.XK_F26, XK_NO_MOD, "\x1b[1;5Q", 0, 0),
    key(c.XK_F27, XK_NO_MOD, "\x1b[1;5R", 0, 0),
    key(c.XK_F28, XK_NO_MOD, "\x1b[1;5S", 0, 0),
    key(c.XK_F29, XK_NO_MOD, "\x1b[15;5~", 0, 0),
    key(c.XK_F30, XK_NO_MOD, "\x1b[17;5~", 0, 0),
    key(c.XK_F31, XK_NO_MOD, "\x1b[18;5~", 0, 0),
    key(c.XK_F32, XK_NO_MOD, "\x1b[19;5~", 0, 0),
    key(c.XK_F33, XK_NO_MOD, "\x1b[20;5~", 0, 0),
    key(c.XK_F34, XK_NO_MOD, "\x1b[21;5~", 0, 0),
    key(c.XK_F35, XK_NO_MOD, "\x1b[23;5~", 0, 0),
};

pub const selmasks = blk: {
    var t: [3]u32 = @splat(0);
    t[@intCast(flint.SEL_RECTANGULAR)] = c.Mod1Mask;
    break :blk t;
};

pub const ascii_printable =
    " !\"#$%&'()*+,-./0123456789:;<=>?" ++
    "@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_" ++
    "`abcdefghijklmnopqrstuvwxyz{|}~";
