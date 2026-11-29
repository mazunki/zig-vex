const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const linux = std.os.linux;
const cliparse = @import("cliparse.zig");

pub const When = enum { auto, always, never };

// --color alone is always, --no-color never; a value only as --color=…
pub const color_flag: cliparse.Flag = .{
    .name = "color",
    .aliases = &.{"colour"},
    .value = cliparse.choicesOf(When),
    .bare = "always",
    .no = "never",
    .default = "auto",
    .summary = "colour the output; --color alone means always",
};

fn nonEmpty(env: *const std.process.Environ.Map, key: []const u8) bool {
    const v = env.get(key) orelse return false;
    return v.len > 0;
}

// auto follows NO_COLOR and CLICOLOR_FORCE, then whether `file` is a terminal
pub fn mode(io: Io, file: Io.File, when: When, env: *const std.process.Environ.Map) !Io.Terminal.Mode {
    return switch (when) {
        .always => .escape_codes,
        .never => .no_color,
        .auto => try .detect(io, file, nonEmpty(env, "NO_COLOR"), nonEmpty(env, "CLICOLOR_FORCE")),
    };
}

// stdout's columns, else $COLUMNS, else 80
pub fn width(env: *const std.process.Environ.Map) usize {
    var ws: std.posix.winsize = undefined;
    if (linux.errno(linux.ioctl(1, linux.T.IOCGWINSZ, @intFromPtr(&ws))) == .SUCCESS and ws.col > 0) return ws.col;
    if (env.get("COLUMNS")) |c| return std.fmt.parseInt(usize, c, 10) catch 80;
    return 80;
}

pub const Background = enum { light, dark };

// `override` names an environment variable to ask first (light or dark); then COLORFGBG,
// then the terminal itself (osc 11); dark if nobody says
pub fn background(env: *const std.process.Environ.Map, override: ?[]const u8) Background {
    if (override) |name| if (env.get(name)) |v| if (std.meta.stringToEnum(Background, v)) |b| return b;
    if (env.get("COLORFGBG")) |v| {
        const bg_ = v[(std.mem.lastIndexOfScalar(u8, v, ';') orelse return .dark) + 1 ..];
        return if (std.mem.eql(u8, bg_, "7") or std.mem.eql(u8, bg_, "15")) .light else .dark;
    }
    return query() orelse .dark;
}

fn ok(rc: usize) bool {
    return linux.errno(rc) == .SUCCESS;
}

fn query() ?Background {
    const rc = linux.open("/dev/tty", .{ .ACCMODE = .RDWR, .NOCTTY = true, .CLOEXEC = true }, 0);
    if (!ok(rc)) return null;
    const fd: linux.fd_t = @intCast(rc);
    defer _ = linux.close(fd);

    var saved: linux.termios = undefined;
    if (!ok(linux.tcgetattr(fd, &saved))) return null;
    var raw = saved;
    raw.lflag.ICANON = false;
    raw.lflag.ECHO = false;
    if (!ok(linux.tcsetattr(fd, .NOW, &raw))) return null;
    defer _ = linux.tcsetattr(fd, .NOW, &saved);

    const q = "\x1b]11;?\x1b\\";
    if (!ok(linux.write(fd, q, q.len))) return null;

    var buf: [64]u8 = undefined;
    var n: usize = 0;
    while (n < buf.len) {
        var pfd = [_]linux.pollfd{.{ .fd = fd, .events = linux.POLL.IN }};
        const pr = linux.poll(&pfd, 1, 100);
        if (!ok(pr) or pr == 0) break;
        const r = linux.read(fd, buf[n..].ptr, buf.len - n);
        if (!ok(r) or r == 0) break;
        n += r;
        const got = buf[0..n];
        if (std.mem.indexOfScalar(u8, got, 0x07) != null or std.mem.indexOf(u8, got, "\x1b\\") != null) break;
    }
    return parse(buf[0..n]);
}

fn parse(reply: []const u8) ?Background {
    const at = std.mem.indexOf(u8, reply, "rgb:") orelse return null;
    var it = std.mem.splitScalar(u8, reply[at + 4 ..], '/');
    var c: [3]u32 = undefined;
    for (&c) |*v| {
        const part = it.next() orelse return null;
        if (part.len < 2) return null;
        v.* = std.fmt.parseInt(u8, part[0..2], 16) catch return null;
    }
    const lum = (299 * c[0] + 587 * c[1] + 114 * c[2]) / 1000;
    return if (lum > 128) .light else .dark;
}

pub const reset = "\x1b[0m";
pub const strike = "\x1b[9m";
pub const strike_off = "\x1b[29m";
pub const default_bg = "\x1b[49m";
pub const default_fg = "\x1b[39m";

// truecolor; `c` is anything with r, g and b
pub fn fg(w: *Io.Writer, c: anytype) !void {
    try w.print("\x1b[38;2;{d};{d};{d}m", .{ c.r, c.g, c.b });
}

pub fn bg(w: *Io.Writer, c: anytype) !void {
    try w.print("\x1b[48;2;{d};{d};{d}m", .{ c.r, c.g, c.b });
}

// columns a string takes: one per codepoint
pub fn cols(s: []const u8) usize {
    var n: usize = 0;
    for (s) |ch| {
        if (ch & 0xc0 != 0x80) n += 1;
    }
    return n;
}

pub fn chomp(l: []const u8) []const u8 {
    return std.mem.trimEnd(u8, l, "\r\n");
}

// a line without its ending, tabs to the next multiple of `stop`
pub fn expandTabs(a: Allocator, raw: []const u8, stop: usize) ![]const u8 {
    const l = chomp(raw);
    if (std.mem.indexOfScalar(u8, l, '\t') == null) return l;
    var out: std.ArrayList(u8) = .empty;
    for (l) |ch| {
        if (ch == '\t') {
            try out.appendNTimes(a, ' ', stop - out.items.len % stop);
        } else try out.append(a, ch);
    }
    return out.items;
}

// `s` in at most `n` columns, tabs to multiples of 8, cut at a codepoint; the columns used
pub fn fit(w: *Io.Writer, s: []const u8, n: usize) !usize {
    var used: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '\t') {
            const stop = @min((used / 8 + 1) * 8, n);
            try w.splatByteAll(' ', stop - used);
            used = stop;
            if (used == n) return used;
            i += 1;
            continue;
        }
        if (used == n) return used;
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
        const end = @min(i + len, s.len);
        try w.writeAll(s[i..end]);
        used += 1;
        i = end;
    }
    return used;
}

// `s` in exactly `n` columns
pub fn cell(w: *Io.Writer, s: []const u8, n: usize) !void {
    try w.splatByteAll(' ', n - try fit(w, s, n));
}

test "osc 11 replies" {
    try std.testing.expectEqual(Background.light, parse("\x1b]11;rgb:eeee/f0f0/f4f4\x1b\\").?);
    try std.testing.expectEqual(Background.dark, parse("\x1b]11;rgb:1e1e/1e1e/2e2e\x07").?);
}

test "columns and fitting" {
    try std.testing.expectEqual(@as(usize, 4), cols("héé!"));
    var buf: [32]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try std.testing.expectEqual(@as(usize, 3), try fit(&w, "abcdef", 3));
    try std.testing.expectEqualStrings("abc", w.buffered());
}
