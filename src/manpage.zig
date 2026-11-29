const std = @import("std");
const Allocator = std.mem.Allocator;
const cliparse = @import("cliparse.zig");
const Command = cliparse.Command;
const Flag = cliparse.Flag;

// text as roff reads it: dashes and backslashes escaped, no line starting a request
fn roff(a: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (s.len > 0 and (s[0] == '.' or s[0] == '\'')) try out.appendSlice(a, "\\&");
    for (s) |c| switch (c) {
        '-' => try out.appendSlice(a, "\\-"),
        '\\' => try out.appendSlice(a, "\\e"),
        else => try out.append(a, c),
    };
    return out.items;
}

fn flagUsage(a: Allocator, out: *std.ArrayList(u8), f: Flag) !void {
    var buf: [256]u8 = undefined;
    if (f.short) |s| try out.print(a, "\\fB\\-{c}\\fR, ", .{s});
    var long: [256]u8 = undefined;
    try out.print(a, "\\fB\\-\\-{s}\\fR", .{try roff(a, cliparse.longForm(f, &long))});
    if (f.bare != null) {
        try out.print(a, "[=\\fI{s}\\fR]", .{try roff(a, f.hintText(&buf))});
    } else if (f.takesValue()) try out.print(a, " \\fI{s}\\fR", .{try roff(a, f.hintText(&buf))});
    for (f.aliases) |al| try out.print(a, ", \\fB\\-\\-{s}\\fR", .{try roff(a, al)});
}

fn flags(a: Allocator, out: *std.ArrayList(u8), cmd: *const Command) !void {
    // ungrouped first, then a group at a time under its name
    for (cmd.flags) |f| if (f.group.len == 0) try flag(a, out, f);
    for (cmd.flags, 0..) |f, i| {
        if (f.group.len == 0) continue;
        const seen = for (cmd.flags[0..i]) |g| {
            if (std.mem.eql(u8, g.group, f.group)) break true;
        } else false;
        if (seen) continue;
        try out.print(a, ".PP\n\\fB{s}:\\fR\n.RS 4\n", .{try roff(a, f.group)});
        for (cmd.flags[i..]) |g| if (std.mem.eql(u8, g.group, f.group)) try flag(a, out, g);
        try out.appendSlice(a, ".RE\n");
    }
}

fn flag(a: Allocator, out: *std.ArrayList(u8), f: Flag) !void {
    try out.appendSlice(a, ".TP\n");
    try flagUsage(a, out, f);
    try out.appendSlice(a, "\n");
    try out.appendSlice(a, try roff(a, if (f.description.len > 0) f.description else f.summary));
    if (f.default) |d| try out.print(a, " (default: \\fB{s}\\fR)", .{try roff(a, d)});
    try out.appendSlice(a, "\n");
}

fn usages(cmd: *const Command) []const []const []const u8 {
    return if (cmd.usages.len > 0) cmd.usages else &.{&.{}};
}

fn synopsis(a: Allocator, out: *std.ArrayList(u8), path: []const u8, cmd: *const Command, root: *const Command) !void {
    for (usages(cmd), 0..) |shown, n| {
        if (n > 0) try out.appendSlice(a, ".br\n");
        try out.print(a, ".B {s}\n{s}\n", .{ try roff(a, path), try args(a, cmd, root, shown, "\\fI") });
    }
}

// what follows a command's name, set in roman with names in `it`; `shown`: flags the usage spells out
fn args(a: Allocator, cmd: *const Command, root: *const Command, shown: []const []const u8, it: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (cmd.flags.len > 0) try out.print(a, " \\fR[{s}flags\\fR]", .{it});
    for (shown) |word| {
        const u = cliparse.usageFlag(cmd, word);
        const f = u.flag;
        var buf: [256]u8 = undefined;
        try out.appendSlice(a, if (u.optional) " [" else " ");
        if (f.short) |s| try out.print(a, "\\fB\\-{c}\\fR", .{s}) else try out.print(a, "\\fB\\-\\-{s}\\fR", .{try roff(a, f.name)});
        if (f.takesNext()) try out.print(a, " {s}{s}\\fR", .{ it, try roff(a, cliparse.placeholder(f.*, &buf)) });
        if (u.optional) try out.appendSlice(a, "]");
    }
    if (cmd.subcommands.len > 0 or (cmd == root and cliparse.builtins(root).len > 0)) try out.print(a, " {s}command\\fR [{s}args\\fR]", .{ it, it });
    for (cmd.positionals) |p| {
        const dots = if (p.variadic) "..." else "";
        if (p.required) try out.print(a, " {s}{s}\\fR{s}", .{ it, try roff(a, p.name), dots }) else try out.print(a, " [{s}{s}\\fR{s}]", .{ it, try roff(a, p.name), dots });
    }
    return std.mem.trimStart(u8, out.items, " ");
}

// a command's heading is its first usage, the others right below it; mandoc bolds a heading
// whole, so every line's names are bold italic to match
fn heading(a: Allocator, out: *std.ArrayList(u8), path: []const u8, cmd: *const Command, root: *const Command) !void {
    for (usages(cmd), 0..) |shown, n| {
        const rest = try args(a, cmd, root, shown, "\\f(BI");
        const sep = if (rest.len > 0) " " else "";
        if (n == 0) {
            try out.print(a, ".SS \"{s}{s}{s}\"\n", .{ try roff(a, path), sep, rest });
        } else {
            // in line with the heading, not the text below it
            try out.print(a, ".br\n.ti -2\n\\fB{s}\\fR{s}{s}\n", .{ try roff(a, path), sep, rest });
        }
    }
}

fn commands(a: Allocator, out: *std.ArrayList(u8), path: []const u8, cmd: *const Command, root: *const Command) !void {
    for (cmd.subcommands) |*sub| {
        const sub_path = try std.fmt.allocPrint(a, "{s} {s}", .{ path, sub.name });
        try heading(a, out, sub_path, sub, root);
        if (sub.summary.len > 0) try out.print(a, ".PP\n{s}\n", .{try roff(a, sub.summary)});
        try flags(a, out, sub);
        try commands(a, out, sub_path, sub, root);
    }
}

pub fn generate(gpa: Allocator, root: *const Command) ![]u8 {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(u8) = .empty;

    const upper = try std.ascii.allocUpperString(a, root.name);
    try out.print(a, ".TH {s} 1 \"\" \"{s} {s}\"\n", .{ try roff(a, upper), try roff(a, root.name), try roff(a, root.version orelse "") });
    try out.print(a, ".SH NAME\n{s} \\- {s}\n", .{ try roff(a, root.name), try roff(a, root.summary) });
    try out.appendSlice(a, ".SH SYNOPSIS\n");
    try synopsis(a, &out, root.name, root, root);
    if (root.flags.len > 0 or root.version != null) {
        try out.appendSlice(a, ".SH FLAGS\n");
        if (root.version != null) try out.appendSlice(a, ".TP\n\\fB\\-V\\fR, \\fB\\-\\-version\\fR\nPrint the version.\n");
        try flags(a, &out, root);
    }
    if (root.subcommands.len > 0 or cliparse.builtins(root).len > 0) {
        try out.appendSlice(a, ".SH COMMANDS\n");
        try commands(a, &out, root.name, root, root);
        for (cliparse.builtins(root)) |b| {
            const b_path = try std.fmt.allocPrint(a, "{s} {s}", .{ root.name, b.name });
            try heading(a, &out, b_path, b, root);
            try out.print(a, ".PP\n{s}\n", .{try roff(a, b.summary)});
        }
    }
    return gpa.dupe(u8, out.items);
}

const testing = std.testing;

fn noop(_: *anyopaque, _: *const cliparse.ParsedArgs) anyerror!void {}

test "a page for the whole tree" {
    const root: Command = .{
        .name = "app",
        .version = "1.0",
        .summary = "does things",
        .manpage = true,
        .subcommands = &.{
            .{ .name = "go", .summary = "go-ing", .flags = &.{
                .{ .name = "color", .short = 'c', .summary = "when to colour", .description = "when to colour, in full", .default = "auto", .value = .{ .choice = &.{ "auto", "never" } } },
            }, .usages = &.{ &.{}, &.{"color"}, &.{"[color]"} }, .positionals = &.{.{ .name = "path" }}, .handler = noop },
            .{ .name = "config", .subcommands = &.{.{ .name = "get", .summary = "one key", .handler = noop }} },
        },
    };
    const page = try generate(testing.allocator, &root);
    defer testing.allocator.free(page);
    for ([_][]const u8{
        ".TH APP 1 \"\" \"app 1.0\"",
        "app \\- does things",
        ".SS \"app go \\fR[\\f(BIflags\\fR] \\f(BIpath\\fR\"",
        "\\fB\\-c\\fR, \\fB\\-\\-color\\fR \\fIauto|never\\fR",
        ".br\n.ti -2\n\\fBapp go\\fR \\fR[\\f(BIflags\\fR] \\fB\\-c\\fR \\f(BIauto|never\\fR \\f(BIpath\\fR",
        "\\fBapp go\\fR \\fR[\\f(BIflags\\fR] [\\fB\\-c\\fR \\f(BIauto|never\\fR] \\f(BIpath\\fR",
        "\\fIauto|never\\fR\nwhen to colour, in full (default: \\fBauto\\fR)\n",
        ".SS \"app config get\"",
        ".SS \"app manpage\"",
    }) |needle| {
        if (std.mem.indexOf(u8, page, needle) == null) {
            std.debug.print("missing: {s}\n", .{needle});
            return error.Missing;
        }
    }
}
