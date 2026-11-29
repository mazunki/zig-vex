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
    try out.print(a, "{s}\n", .{try roff(a, f.summary)});
}

fn usages(cmd: *const Command) []const []const []const u8 {
    return if (cmd.usages.len > 0) cmd.usages else &.{&.{}};
}

fn synopsis(a: Allocator, out: *std.ArrayList(u8), path: []const u8, cmd: *const Command, root: *const Command) !void {
    for (usages(cmd), 0..) |shown, n| {
        if (n > 0) try out.appendSlice(a, ".br\n");
        try out.print(a, ".B {s}\n{s}\n", .{ try roff(a, path), try args(a, cmd, root, shown) });
    }
}

// what follows a command's name, set in roman with italic names; `shown`: flags the usage spells out
fn args(a: Allocator, cmd: *const Command, root: *const Command, shown: []const []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    if (cmd.flags.len > 0) try out.appendSlice(a, " \\fR[\\fIflags\\fR]");
    for (shown) |name| {
        const f = cliparse.usageFlag(cmd, name);
        var buf: [256]u8 = undefined;
        if (f.short) |s| try out.print(a, " \\fB\\-{c}\\fR", .{s}) else try out.print(a, " \\fB\\-\\-{s}\\fR", .{try roff(a, f.name)});
        if (f.takesNext()) try out.print(a, " \\fI{s}\\fR", .{try roff(a, cliparse.placeholder(f.*, &buf))});
    }
    if (cmd.subcommands.len > 0 or (cmd == root and cliparse.builtins(root).len > 0)) try out.appendSlice(a, " \\fIcommand\\fR [\\fIargs\\fR]");
    for (cmd.positionals) |p| {
        const dots = if (p.variadic) "..." else "";
        if (p.required) try out.print(a, " \\fI{s}\\fR{s}", .{ try roff(a, p.name), dots }) else try out.print(a, " [\\fI{s}\\fR{s}]", .{ try roff(a, p.name), dots });
    }
    return std.mem.trimStart(u8, out.items, " ");
}

// a command's heading is its first usage, the others right below it
fn heading(a: Allocator, out: *std.ArrayList(u8), path: []const u8, cmd: *const Command, root: *const Command) !void {
    for (usages(cmd), 0..) |shown, n| {
        const rest = try args(a, cmd, root, shown);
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
                .{ .name = "color", .short = 'c', .summary = "when to colour", .value = .{ .choice = &.{ "auto", "never" } } },
            }, .usages = &.{ &.{}, &.{"color"} }, .positionals = &.{.{ .name = "path" }}, .handler = noop },
            .{ .name = "config", .subcommands = &.{.{ .name = "get", .summary = "one key", .handler = noop }} },
        },
    };
    const page = try generate(testing.allocator, &root);
    defer testing.allocator.free(page);
    for ([_][]const u8{
        ".TH APP 1 \"\" \"app 1.0\"",
        "app \\- does things",
        ".SS \"app go \\fR[\\fIflags\\fR] \\fIpath\\fR\"",
        "\\fB\\-c\\fR, \\fB\\-\\-color\\fR \\fIauto|never\\fR",
        ".br\n.ti -2\n\\fBapp go\\fR \\fR[\\fIflags\\fR] \\fB\\-c\\fR \\fIauto|never\\fR \\fIpath\\fR",
        ".SS \"app config get\"",
        ".SS \"app manpage\"",
    }) |needle| {
        if (std.mem.indexOf(u8, page, needle) == null) {
            std.debug.print("missing: {s}\n", .{needle});
            return error.Missing;
        }
    }
}
