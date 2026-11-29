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
        try out.print(a, ".PP\n\\fI{s}\\fR\n", .{try roff(a, f.group)});
        for (cmd.flags[i..]) |g| if (std.mem.eql(u8, g.group, f.group)) try flag(a, out, g);
    }
}

fn flag(a: Allocator, out: *std.ArrayList(u8), f: Flag) !void {
    try out.appendSlice(a, ".TP\n");
    try flagUsage(a, out, f);
    try out.appendSlice(a, "\n");
    try out.print(a, "{s}\n", .{try roff(a, f.summary)});
    if (f.value == .choice) {
        try out.appendSlice(a, "One of:");
        for (f.value.choice, 0..) |c, i| try out.print(a, "{s} \\fB{s}\\fR", .{ if (i > 0) "," else "", try roff(a, c) });
        try out.appendSlice(a, ".\n");
    }
}

fn synopsis(a: Allocator, out: *std.ArrayList(u8), path: []const u8, cmd: *const Command, root: *const Command) !void {
    try out.print(a, ".B {s}\n", .{try roff(a, path)});
    if (cmd.flags.len > 0) try out.appendSlice(a, "[\\fIflags\\fR]\n");
    if (cmd.subcommands.len > 0 or (cmd == root and cliparse.builtins(root).len > 0)) try out.appendSlice(a, "\\fIcommand\\fR [\\fIargs\\fR]\n");
    for (cmd.positionals) |p| {
        const dots = if (p.variadic) "..." else "";
        if (p.required) try out.print(a, "\\fI{s}\\fR{s}\n", .{ try roff(a, p.name), dots }) else try out.print(a, "[\\fI{s}\\fR{s}]\n", .{ try roff(a, p.name), dots });
    }
}

fn commands(a: Allocator, out: *std.ArrayList(u8), path: []const u8, cmd: *const Command, root: *const Command) !void {
    for (cmd.subcommands) |*sub| {
        const sub_path = try std.fmt.allocPrint(a, "{s} {s}", .{ path, sub.name });
        try out.print(a, ".SS {s}\n", .{try roff(a, sub_path)});
        try synopsis(a, out, sub_path, sub, root);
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
            try out.print(a, ".SS {s}\n", .{try roff(a, b_path)});
            try synopsis(a, &out, b_path, b, root);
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
            }, .positionals = &.{.{ .name = "path" }}, .handler = noop },
            .{ .name = "config", .subcommands = &.{.{ .name = "get", .summary = "one key", .handler = noop }} },
        },
    };
    const page = try generate(testing.allocator, &root);
    defer testing.allocator.free(page);
    for ([_][]const u8{
        ".TH APP 1 \"\" \"app 1.0\"",
        "app \\- does things",
        ".SS app go\n.B app go\n[\\fIflags\\fR]\n\\fIpath\\fR\n.PP\ngo\\-ing",
        "\\fB\\-c\\fR, \\fB\\-\\-color\\fR \\fIauto|never\\fR",
        "One of: \\fBauto\\fR, \\fBnever\\fR.",
        ".SS app config get",
        ".SS app manpage",
    }) |needle| {
        if (std.mem.indexOf(u8, page, needle) == null) {
            std.debug.print("missing: {s}\n", .{needle});
            return error.Missing;
        }
    }
}
