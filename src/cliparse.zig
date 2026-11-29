const std = @import("std");

pub const Value = union(enum) {
    // a switch: present or not
    none,
    text,
    path,
    int,
    float,
    choice: []const []const u8,
};

// a choice of an enum's tag names
pub fn choicesOf(comptime E: type) Value {
    const names = comptime blk: {
        const fields = @typeInfo(E).@"enum".field_names;
        var out: [fields.len][]const u8 = undefined;
        for (fields, 0..) |f, i| out[i] = f;
        const final = out;
        break :blk &final;
    };
    return .{ .choice = names };
}

pub const Flag = struct {
    // without the dashes: "watch" for --watch
    name: []const u8,
    short: ?u8 = null,
    value: Value = .none,
    // shown as <hint>; derived from `value` when null
    hint: ?[]const u8 = null,
    summary: []const u8 = "",
    // other long names for it, "colour" for --colour
    aliases: []const []const u8 = &.{},
    // names that work but are never shown: easter eggs
    hidden_aliases: []const []const u8 = &.{},
    // help lists flags under their group's heading, in the order groups first appear; "" is plain `flags:`
    group: []const u8 = "",
    // a value flag given alone (--color) means this; its value then only comes attached (--color=never)
    bare: ?[]const u8 = null,
    // a value flag given as --no-name means this
    no: ?[]const u8 = null,

    pub fn takesValue(f: Flag) bool {
        return f.value != .none;
    }

    // whether the next argument is its value
    pub fn takesNext(f: Flag) bool {
        return f.takesValue() and f.bare == null;
    }

    // whether --no-name is a thing
    pub fn negatable(f: Flag) bool {
        return !f.takesValue() or f.no != null;
    }

    pub fn named(f: Flag, name: []const u8) bool {
        if (std.mem.eql(u8, f.name, name)) return true;
        for (f.aliases) |al| if (std.mem.eql(u8, al, name)) return true;
        for (f.hidden_aliases) |al| if (std.mem.eql(u8, al, name)) return true;
        return false;
    }

    pub fn hintText(f: Flag, buf: []u8) []const u8 {
        if (f.hint) |h| return h;
        return switch (f.value) {
            .none => "",
            .text => "value",
            .path => "path",
            .int => "n",
            .float => "x",
            .choice => |cs| blk: {
                var n: usize = 0;
                for (cs, 0..) |c, i| {
                    if (n + c.len + 1 > buf.len) break;
                    if (i > 0) {
                        buf[n] = '|';
                        n += 1;
                    }
                    @memcpy(buf[n .. n + c.len], c);
                    n += c.len;
                }
                break :blk buf[0..n];
            },
        };
    }
};

pub const Positional = struct {
    name: []const u8,
    required: bool = true,
    // takes the rest; must come last
    variadic: bool = false,
    // completes files
    path: bool = false,
};

pub const HandlerFn = *const fn (ctx: *anyopaque, parsed: *const ParsedArgs) anyerror!void;

pub const Command = struct {
    name: []const u8,
    summary: []const u8 = "",
    // before a subcommand's name: the flags of the levels above it
    flags: []const Flag = &.{},
    positionals: []const Positional = &.{},
    subcommands: []const Command = &.{},
    // null for a command that only groups subcommands
    handler: ?HandlerFn = null,
    // usage lines, each naming the flags it spells out (the arguments follow); none: one plain line
    usages: []const []const []const u8 = &.{},
    // root only
    version: ?[]const u8 = null,
    // root only: a built-in `completions bash|zsh`, like --help
    completions: bool = false,
    // root only: a built-in `manpage`, printing a man page of the whole tree
    manpage: bool = false,
};

pub const completions_command: Command = .{
    .name = "completions",
    .summary = "print a shell completion script (bash, zsh)",
    .positionals = &.{.{ .name = "shell" }},
};

pub const manpage_command: Command = .{
    .name = "manpage",
    .summary = "print a man page",
};

pub const ParsedFlag = struct {
    name: []const u8,
    value: ?[]const u8,
    // given as --no-name
    off: bool = false,
};

pub const ParsedArgs = struct {
    // every level's flags, root first
    flags: std.ArrayList(ParsedFlag) = .empty,
    positionals: std.ArrayList([]const u8) = .empty,
    // the commands walked, root first
    path: std.ArrayList(*const Command) = .empty,
    saw_double_dash: bool = false,

    // on unless the last word on it was --no-name
    pub fn hasFlag(self: *const ParsedArgs, name: []const u8) bool {
        return self.flagBool(name) orelse false;
    }

    // a switch as given: true, false (--no-name), or null when not given; the last one wins
    pub fn flagBool(self: *const ParsedArgs, name: []const u8) ?bool {
        var found: ?bool = null;
        for (self.flags.items) |f| {
            if (std.mem.eql(u8, f.name, name)) found = !f.off;
        }
        return found;
    }

    // the last one given
    pub fn flagValue(self: *const ParsedArgs, name: []const u8) ?[]const u8 {
        var found: ?[]const u8 = null;
        for (self.flags.items) |f| {
            if (std.mem.eql(u8, f.name, name)) found = f.value;
        }
        return found;
    }

    pub fn flagEnum(self: *const ParsedArgs, name: []const u8, comptime E: type) ?E {
        return std.meta.stringToEnum(E, self.flagValue(name) orelse return null);
    }

    pub fn flagInt(self: *const ParsedArgs, name: []const u8, comptime T: type) !?T {
        const v = self.flagValue(name) orelse return null;
        return std.fmt.parseInt(T, v, 10) catch |err| {
            complain("--{s}: {s} doesn't fit a {s}", .{ name, v, @typeName(T) });
            return err;
        };
    }

    pub fn flagFloat(self: *const ParsedArgs, name: []const u8, comptime T: type) !?T {
        const v = self.flagValue(name) orelse return null;
        return try std.fmt.parseFloat(T, v);
    }

    pub fn positional(self: *const ParsedArgs, index: usize) ?[]const u8 {
        if (index >= self.positionals.items.len) return null;
        return self.positionals.items[index];
    }

    pub fn deinit(self: *ParsedArgs, gpa: std.mem.Allocator) void {
        self.flags.deinit(gpa);
        self.positionals.deinit(gpa);
        self.path.deinit(gpa);
    }
};

pub const RunError = error{
    UnknownCommand,
    MissingCommand,
    UnknownFlag,
    MissingFlagValue,
    UnexpectedFlagValue,
    InvalidFlagValue,
    MissingPositional,
    TooManyPositionals,
    UnknownShell,
};

// the exit code for an error the user caused, or the reader did (a closed pipe); null for the rest
pub fn exitCode(err: anyerror) ?u8 {
    inline for (@typeInfo(RunError).error_set.error_names.?) |name| {
        if (err == @field(anyerror, name)) return 2;
    }
    if (err == error.WriteFailed or err == error.BrokenPipe) return 141;
    return null;
}

pub const Options = struct {
    // colour help and hints (the caller knows the terminal and NO_COLOR)
    color: bool = false,
};

pub fn run(gpa: std.mem.Allocator, root: *const Command, ctx: *anyopaque, args: []const []const u8) !void {
    return runWith(gpa, root, ctx, args, .{});
}

pub fn runWith(gpa: std.mem.Allocator, root: *const Command, ctx: *anyopaque, args: []const []const u8, opts: Options) !void {
    paint = opts.color;
    defer paint = false;
    var parsed: ParsedArgs = .{};
    defer parsed.deinit(gpa);
    try parsed.path.append(gpa, root);

    var cmd = root;
    var i: usize = 0;
    while (true) {
        const outcome = consumeFlags(gpa, &parsed, cmd, args, &i, cmd == root) catch |err| {
            printHint(parsed.path.items);
            return err;
        };
        switch (outcome) {
            .help => {
                try helpTopic(gpa, &parsed, args[i..]);
                return printHelp(parsed.path.items);
            },
            .version => {
                std.debug.print("{s} {s}\n", .{ root.name, root.version orelse "unknown" });
                return;
            },
            .done => {},
        }
        if (cmd.subcommands.len == 0 and !(cmd == root and (root.completions or root.manpage))) break;
        if (parsed.saw_double_dash) break;

        if (i >= args.len) {
            if (cmd.handler != null) break;
            printHelp(parsed.path.items);
            return error.MissingCommand;
        }
        const word = args[i];
        if (cmd == root and root.completions and std.mem.eql(u8, word, completions_command.name)) {
            return printCompletions(gpa, root, args[i + 1 ..]);
        }
        if (cmd == root and root.manpage and std.mem.eql(u8, word, manpage_command.name)) {
            return printManpage(gpa, root);
        }
        if (findSubcommand(cmd, word)) |sub| {
            cmd = sub;
            try parsed.path.append(gpa, sub);
            i += 1;
            continue;
        }
        if (cmd.handler != null) break;
        complain("unknown command '{s}'", .{word});
        printHelp(parsed.path.items);
        return error.UnknownCommand;
    }

    while (i < args.len) : (i += 1) try parsed.positionals.append(gpa, args[i]);
    checkPositionals(cmd, parsed.positionals.items.len) catch |err| {
        printHint(parsed.path.items);
        return err;
    };
    const handler = cmd.handler orelse {
        printHelp(parsed.path.items);
        return error.MissingCommand;
    };
    try handler(ctx, &parsed);
}

// `help a b` or `--help=a` (`--help='a b'` deeper): the commands named after it join the path
fn helpTopic(gpa: std.mem.Allocator, parsed: *ParsedArgs, rest: []const []const u8) !void {
    if (rest.len == 0) return;
    const tok = rest[0];
    var words: std.ArrayList([]const u8) = .empty;
    defer words.deinit(gpa);
    if (std.mem.startsWith(u8, tok, "--help=")) {
        var it = std.mem.tokenizeScalar(u8, tok["--help=".len..], ' ');
        while (it.next()) |w| try words.append(gpa, w);
    } else if (std.mem.eql(u8, tok, "help")) {
        for (rest[1..]) |w| {
            if (std.mem.startsWith(u8, w, "-")) break;
            try words.append(gpa, w);
        }
    }
    for (words.items) |w| {
        const cmd = parsed.path.items[parsed.path.items.len - 1];
        const next = findSubcommand(cmd, w) orelse if (parsed.path.items.len == 1) for (builtins(cmd)) |b| {
            if (std.mem.eql(u8, b.name, w)) break b;
        } else null else null;
        try parsed.path.append(gpa, next orelse {
            complain("unknown command '{s}'", .{w});
            return error.UnknownCommand;
        });
    }
}

fn checkPositionals(cmd: *const Command, n: usize) !void {
    var required: usize = 0;
    for (cmd.positionals) |p| {
        if (p.required) required += 1;
    }
    if (n < required) {
        complain("'{s}' requires {d} argument(s), got {d}", .{ cmd.name, required, n });
        return error.MissingPositional;
    }
    const variadic = cmd.positionals.len > 0 and cmd.positionals[cmd.positionals.len - 1].variadic;
    if (!variadic and n > cmd.positionals.len) {
        complain("'{s}' takes at most {d} argument(s), got {d}", .{ cmd.name, cmd.positionals.len, n });
        return error.TooManyPositionals;
    }
}

fn stdout(text: []const u8) !void {
    const io = std.Io.Threaded.global_single_threaded.io();
    var out: std.Io.File.Writer = .init(.stdout(), io, &.{});
    try out.interface.writeAll(text);
}

fn printCompletions(gpa: std.mem.Allocator, root: *const Command, args: []const []const u8) !void {
    const path = [_]*const Command{ root, &completions_command };
    if (args.len > 0 and isHelpToken(args[0])) return printHelp(&path);
    try checkPositionals(&completions_command, args.len);
    const gen = @import("completions.zig");
    const script = if (std.mem.eql(u8, args[0], "bash"))
        try gen.generateBash(gpa, root.name, root)
    else if (std.mem.eql(u8, args[0], "zsh"))
        try gen.generateZsh(gpa, root.name, root)
    else {
        complain("unknown shell '{s}' (bash, zsh)", .{args[0]});
        return error.UnknownShell;
    };
    defer gpa.free(script);
    try stdout(script);
}

fn printManpage(gpa: std.mem.Allocator, root: *const Command) !void {
    const page = try @import("manpage.zig").generate(gpa, root);
    defer gpa.free(page);
    try stdout(page);
}

const FlagOutcome = enum { done, help, version };

// this level's flags, from args[i.*] on: --long, --long=value, -s, -abc, -ovalue, -o value
fn consumeFlags(gpa: std.mem.Allocator, parsed: *ParsedArgs, cmd: *const Command, args: []const []const u8, i: *usize, allow_version: bool) !FlagOutcome {
    while (i.* < args.len) : (i.* += 1) {
        const tok = args[i.*];
        if (std.mem.eql(u8, tok, "--")) {
            parsed.saw_double_dash = true;
            i.* += 1;
            return .done;
        }
        // a bare `help` only where a command word could stand; elsewhere it's an argument
        if (isHelpFlag(tok) or (cmd.subcommands.len > 0 and std.mem.eql(u8, tok, "help"))) return .help;
        if (allow_version and isVersionToken(tok)) return .version;

        if (std.mem.startsWith(u8, tok, "--")) {
            const body = tok[2..];
            const eq = std.mem.indexOfScalar(u8, body, '=');
            const name = body[0 .. eq orelse body.len];
            if (findFlag(cmd, name) == null and std.mem.startsWith(u8, name, "no-")) {
                if (findFlag(cmd, name[3..])) |flag| if (flag.negatable()) {
                    if (eq != null) {
                        complain("--{s} takes no value", .{name});
                        return error.UnexpectedFlagValue;
                    }
                    if (flag.no) |v| try add(gpa, parsed, flag, v) else try parsed.flags.append(gpa, .{ .name = flag.name, .value = null, .off = true });
                    continue;
                };
            }
            const flag = findFlag(cmd, name) orelse {
                complain("unknown flag --{s} for '{s}'", .{ name, cmd.name });
                return error.UnknownFlag;
            };
            if (eq) |e| {
                if (!flag.takesValue()) {
                    complain("--{s} takes no value", .{name});
                    return error.UnexpectedFlagValue;
                }
                try add(gpa, parsed, flag, body[e + 1 ..]);
            } else if (flag.bare) |v| {
                try add(gpa, parsed, flag, v);
            } else if (flag.takesValue()) {
                i.* += 1;
                if (i.* >= args.len) {
                    complain("--{s} requires a value", .{name});
                    return error.MissingFlagValue;
                }
                try add(gpa, parsed, flag, args[i.*]);
            } else try add(gpa, parsed, flag, null);
            continue;
        }
        if (tok.len >= 2 and tok[0] == '-') {
            // a bundle of shorts; a value flag takes the rest, or the next argument
            var k: usize = 1;
            while (k < tok.len) : (k += 1) {
                const flag = findFlagShort(cmd, tok[k]) orelse {
                    // -h and -V keep their meaning inside a bundle (-help, -vh)
                    if (tok[k] == 'h') return .help;
                    if (allow_version and tok[k] == 'V') return .version;
                    complain("unknown flag -{c} for '{s}'", .{ tok[k], cmd.name });
                    return error.UnknownFlag;
                };
                if (!flag.takesValue()) {
                    try add(gpa, parsed, flag, null);
                    continue;
                }
                if (k + 1 < tok.len) {
                    try add(gpa, parsed, flag, tok[k + 1 ..]);
                } else if (flag.bare) |v| {
                    try add(gpa, parsed, flag, v);
                } else {
                    i.* += 1;
                    if (i.* >= args.len) {
                        complain("-{c} requires a value", .{tok[k]});
                        return error.MissingFlagValue;
                    }
                    try add(gpa, parsed, flag, args[i.*]);
                }
                break;
            }
            continue;
        }
        return .done;
    }
    return .done;
}

fn add(gpa: std.mem.Allocator, parsed: *ParsedArgs, flag: *const Flag, value: ?[]const u8) !void {
    if (value) |v| try check(flag, v);
    try parsed.flags.append(gpa, .{ .name = flag.name, .value = value });
}

fn check(flag: *const Flag, v: []const u8) !void {
    const ok = switch (flag.value) {
        .none, .text, .path => true,
        .int => if (std.fmt.parseInt(i128, v, 10)) |_| true else |_| false,
        .float => if (std.fmt.parseFloat(f64, v)) |_| true else |_| false,
        .choice => |cs| for (cs) |c| {
            if (std.mem.eql(u8, c, v)) break true;
        } else false,
    };
    if (ok) return;
    var buf: [256]u8 = undefined;
    complain("--{s} takes {s}, not '{s}'", .{ flag.name, switch (flag.value) {
        .int => "a whole number",
        .float => "a number",
        else => flag.hintText(&buf),
    }, v });
    return error.InvalidFlagValue;
}

// a message for the person at the terminal, not a log entry
fn complain(comptime fmt: []const u8, args: anytype) void {
    std.debug.print("error: " ++ fmt ++ "\n", args);
}

fn isHelpToken(tok: []const u8) bool {
    return isHelpFlag(tok) or std.mem.eql(u8, tok, "help");
}

fn isHelpFlag(tok: []const u8) bool {
    return std.mem.eql(u8, tok, "--help") or std.mem.eql(u8, tok, "-h") or std.mem.startsWith(u8, tok, "--help=");
}

fn isVersionToken(tok: []const u8) bool {
    return std.mem.eql(u8, tok, "--version") or std.mem.eql(u8, tok, "-V");
}

pub fn findSubcommand(cmd: *const Command, name: []const u8) ?*const Command {
    for (cmd.subcommands) |*sub| {
        if (std.mem.eql(u8, sub.name, name)) return sub;
    }
    return null;
}

fn findFlag(cmd: *const Command, name: []const u8) ?*const Flag {
    for (cmd.flags) |*f| {
        if (f.named(name)) return f;
    }
    return null;
}

fn findFlagShort(cmd: *const Command, short: u8) ?*const Flag {
    for (cmd.flags) |*f| {
        if (f.short == short) return f;
    }
    return null;
}

// root's subcommands plus the built-ins it asked for
pub fn builtins(root: *const Command) []const *const Command {
    const both = [_]*const Command{ &completions_command, &manpage_command };
    if (root.completions and root.manpage) return &both;
    if (root.completions) return both[0..1];
    if (root.manpage) return both[1..2];
    return &.{};
}

// `[no-]name` when --no-name works, `name` otherwise
// what stands for a flag's value in a usage line: its hint, else its name for paths and text
pub fn placeholder(f: Flag, buf: []u8) []const u8 {
    if (f.hint == null and (f.value == .path or f.value == .text)) return f.name;
    return f.hintText(buf);
}

// a usage line's flags, checked against the command's own
pub fn usageFlag(cmd: *const Command, name: []const u8) *const Flag {
    return findFlag(cmd, name) orelse std.debug.panic("usage of '{s}' names no flag '{s}'", .{ cmd.name, name });
}

pub fn longForm(f: Flag, buf: []u8) []const u8 {
    if (!f.negatable()) return f.name;
    return std.fmt.bufPrint(buf, "[no-]{s}", .{f.name}) catch f.name;
}

// help in colour; set by runWith for one run
var paint = false;

fn sgr(code: []const u8) void {
    if (paint) std.debug.print("\x1b[{s}m", .{code});
}

const bold = "1";
const name_colour = "36";
const dim = "2";
const reset = "0";

fn printFlag(f: Flag) void {
    var buf: [256]u8 = undefined;
    var long: [256]u8 = undefined;
    const name = longForm(f, &long);
    sgr(name_colour);
    if (f.short) |s| {
        std.debug.print("  -{c}, --{s: <23}", .{ s, name });
    } else {
        std.debug.print("      --{s: <23}", .{name});
    }
    sgr(reset);
    std.debug.print(" {s}\n", .{f.summary});
    if (f.value == .choice and f.hint == null) {
        std.debug.print("        {s: <23} ", .{""});
        sgr(dim);
        std.debug.print("{s}", .{f.hintText(&buf)});
        sgr(reset);
        std.debug.print("\n", .{});
    }
    for (f.aliases) |al| {
        std.debug.print("        {s: <23} ", .{""});
        sgr(dim);
        std.debug.print("also --{s}", .{al});
        sgr(reset);
        std.debug.print("\n", .{});
    }
}

fn heading(text: []const u8) void {
    std.debug.print("\n", .{});
    sgr(bold);
    std.debug.print("{s}:", .{text});
    sgr(reset);
    std.debug.print("\n", .{});
}

fn builtinFlag(short: u8, long: []const u8, summary: []const u8) void {
    sgr(name_colour);
    std.debug.print("  -{c}, --{s: <23}", .{ short, long });
    sgr(reset);
    std.debug.print(" {s}\n", .{summary});
}

// ungrouped flags (and -V, -h) under `flags:`, then each group under its own heading
fn printFlags(cmd: *const Command, version: bool) void {
    heading("flags");
    for (cmd.flags) |f| if (f.group.len == 0) printFlag(f);
    if (version) builtinFlag('V', "version", "print the version");
    builtinFlag('h', "help", "show this help");
    for (cmd.flags, 0..) |f, i| {
        if (f.group.len == 0) continue;
        const seen = for (cmd.flags[0..i]) |g| {
            if (std.mem.eql(u8, g.group, f.group)) break true;
        } else false;
        if (seen) continue;
        heading(f.group);
        for (cmd.flags[i..]) |g| if (std.mem.eql(u8, g.group, f.group)) printFlag(g);
    }
}

fn hasSubs(path: []const *const Command) bool {
    const cmd = path[path.len - 1];
    return cmd.subcommands.len > 0 or (path.len == 1 and builtins(cmd).len > 0);
}

fn printUsage(path: []const *const Command) void {
    const cmd = path[path.len - 1];
    const lines: []const []const []const u8 = if (cmd.usages.len > 0) cmd.usages else &.{&.{}};
    for (lines, 0..) |shown, n| {
        sgr(bold);
        std.debug.print("{s}", .{if (n == 0) "usage:" else "      "});
        sgr(reset);
        for (path) |c| std.debug.print(" {s}", .{c.name});
        // the flags are listed below; spelling each one out here buries the arguments
        if (cmd.flags.len > 0) std.debug.print(" [flags]", .{});
        for (shown) |name| {
            const f = usageFlag(cmd, name);
            var buf: [256]u8 = undefined;
            if (f.short) |s| std.debug.print(" -{c}", .{s}) else std.debug.print(" --{s}", .{f.name});
            if (f.takesNext()) std.debug.print(" <{s}>", .{placeholder(f.*, &buf)});
        }
        if (hasSubs(path)) std.debug.print(" <command> [args]", .{});
        if (cmd.positionals.len > 0) std.debug.print(" [--]", .{});
        for (cmd.positionals) |p| {
            const suffix = if (p.variadic) "..." else "";
            if (p.required) std.debug.print(" <{s}{s}>", .{ p.name, suffix }) else std.debug.print(" [{s}{s}]", .{ p.name, suffix });
        }
        std.debug.print("\n", .{});
    }
}

// after a usage mistake: how it's called, and where the rest is
fn printHint(path: []const *const Command) void {
    printUsage(path);
    sgr(dim);
    std.debug.print("run `", .{});
    for (path, 0..) |c, i| std.debug.print("{s}{s}", .{ if (i > 0) " " else "", c.name });
    std.debug.print(" --help` for more", .{});
    sgr(reset);
    std.debug.print("\n", .{});
}

fn printHelp(path: []const *const Command) void {
    const cmd = path[path.len - 1];
    printUsage(path);
    if (cmd.summary.len > 0) std.debug.print("\n{s}\n", .{cmd.summary});
    printFlags(cmd, path.len == 1 and cmd.version != null);
    if (hasSubs(path)) {
        heading("commands");
        for (cmd.subcommands) |sub| printCommand(sub);
        if (path.len == 1) for (builtins(cmd)) |b| printCommand(b.*);
        sgr(dim);
        std.debug.print("\nrun `", .{});
        for (path) |c| std.debug.print("{s} ", .{c.name});
        std.debug.print("<command> --help` for a command's own flags and arguments", .{});
        sgr(reset);
        std.debug.print("\n", .{});
    }
}

fn printCommand(c: Command) void {
    sgr(bold);
    std.debug.print("  {s: <12}", .{c.name});
    sgr(reset);
    std.debug.print(" {s}\n", .{c.summary});
}

const testing = std.testing;

const Seen = struct {
    var parsed: ?struct { flags: [8]ParsedFlag, n: usize, pos: [4][]const u8, np: usize, last: []const u8 } = null;

    fn handler(_: *anyopaque, p: *const ParsedArgs) anyerror!void {
        var s: @TypeOf(parsed.?) = undefined;
        s.n = p.flags.items.len;
        for (p.flags.items, 0..) |f, i| s.flags[i] = f;
        s.np = p.positionals.items.len;
        for (p.positionals.items, 0..) |x, i| s.pos[i] = x;
        s.last = p.path.items[p.path.items.len - 1].name;
        parsed = s;
    }
};

const Color = enum { auto, always, never };

const test_root: Command = .{
    .name = "app",
    .flags = &.{.{ .name = "quiet", .short = 'q' }},
    .subcommands = &.{
        .{
            .name = "go",
            .flags = &.{
                .{ .name = "verbose", .short = 'v', .hidden_aliases = &.{"chatty"} },
                .{ .name = "out", .short = 'o', .value = .path },
                .{ .name = "color", .value = choicesOf(Color) },
                .{ .name = "count", .short = 'n', .value = .int },
                .{ .name = "paint", .short = 'p', .aliases = &.{"colour"}, .value = choicesOf(Color), .bare = "always", .no = "never" },
            },
            .positionals = &.{.{ .name = "thing", .required = false, .variadic = true }},
            .handler = Seen.handler,
        },
        .{
            .name = "config",
            .subcommands = &.{.{ .name = "get", .positionals = &.{.{ .name = "key" }}, .handler = Seen.handler }},
        },
    },
};

fn runArgs(args: []const []const u8) !void {
    Seen.parsed = null;
    var dummy: u8 = 0;
    try run(testing.allocator, &test_root, &dummy, args);
}

test "bundled shorts, a value taking the next argument" {
    try runArgs(&.{ "go", "-vo", "meow/", "x" });
    const p = Seen.parsed.?;
    try testing.expectEqual(@as(usize, 2), p.n);
    try testing.expectEqualStrings("verbose", p.flags[0].name);
    try testing.expectEqualStrings("meow/", p.flags[1].value.?);
    try testing.expectEqualStrings("x", p.pos[0]);
}

test "a value glued to its short, and --flag=value" {
    try runArgs(&.{ "-q", "go", "-vomeow/", "--color=never", "--count", "3" });
    const p = Seen.parsed.?;
    try testing.expectEqualStrings("quiet", p.flags[0].name);
    try testing.expectEqualStrings("meow/", p.flags[2].value.?);
    try testing.expectEqualStrings("never", p.flags[3].value.?);
    try testing.expectEqualStrings("3", p.flags[4].value.?);
}

test "typed values are checked" {
    try testing.expectError(error.InvalidFlagValue, runArgs(&.{ "go", "--color=sometimes" }));
    try testing.expectError(error.InvalidFlagValue, runArgs(&.{ "go", "-n", "three" }));
    try testing.expectError(error.UnexpectedFlagValue, runArgs(&.{ "go", "--verbose=yes" }));
    try testing.expectError(error.MissingFlagValue, runArgs(&.{ "go", "-o" }));
}

test "nested commands" {
    try runArgs(&.{ "config", "get", "colour" });
    const p = Seen.parsed.?;
    try testing.expectEqualStrings("get", p.last);
    try testing.expectEqualStrings("colour", p.pos[0]);
    try testing.expectError(error.MissingPositional, runArgs(&.{ "config", "get" }));
    try testing.expectError(error.UnknownCommand, runArgs(&.{ "config", "set" }));
}

test "flags stop at the first other word" {
    try testing.expectError(error.UnknownCommand, runArgs(&.{ "go-not", "-v" }));
    try runArgs(&.{ "go", "x", "-v" });
    const p = Seen.parsed.?;
    try testing.expectEqual(@as(usize, 0), p.n);
    try testing.expectEqual(@as(usize, 2), p.np);
}

test "--no- turns a switch off, the last word wins" {
    try runArgs(&.{ "go", "-v", "--no-verbose" });
    var p = Seen.parsed.?;
    try testing.expectEqual(@as(usize, 2), p.n);
    try testing.expect(p.flags[1].off);
    try runArgs(&.{ "go", "--no-verbose", "-v" });
    p = Seen.parsed.?;
    try testing.expect(!p.flags[1].off);
    try testing.expectError(error.UnknownFlag, runArgs(&.{ "go", "--no-color" }));
    try testing.expectError(error.UnexpectedFlagValue, runArgs(&.{ "go", "--no-verbose=1" }));
}

test "an optional value: alone, attached, --no-, and by another name" {
    try runArgs(&.{ "go", "--paint", "x" });
    var p = Seen.parsed.?;
    try testing.expectEqualStrings("always", p.flags[0].value.?);
    try testing.expectEqualStrings("x", p.pos[0]);
    try runArgs(&.{ "go", "--colour=auto", "--no-paint", "-p" });
    p = Seen.parsed.?;
    try testing.expectEqualStrings("paint", p.flags[0].name);
    try testing.expectEqualStrings("auto", p.flags[0].value.?);
    try testing.expectEqualStrings("never", p.flags[1].value.?);
    try testing.expectEqualStrings("always", p.flags[2].value.?);
    try runArgs(&.{ "go", "--no-colour", "-pauto" });
    p = Seen.parsed.?;
    try testing.expectEqualStrings("never", p.flags[0].value.?);
    try testing.expectEqualStrings("auto", p.flags[1].value.?);
    try testing.expectError(error.InvalidFlagValue, runArgs(&.{ "go", "--paint=x" }));
    try testing.expectError(error.UnexpectedFlagValue, runArgs(&.{ "go", "--no-paint=auto" }));
}

test "a hidden alias works, --no- too" {
    try runArgs(&.{ "go", "--chatty", "--no-chatty" });
    const p = Seen.parsed.?;
    try testing.expectEqualStrings("verbose", p.flags[0].name);
    try testing.expect(p.flags[1].off);
}

test "a bare help is an argument where no command word goes" {
    try runArgs(&.{ "go", "help" });
    const p = Seen.parsed.?;
    try testing.expectEqualStrings("help", p.pos[0]);
}

test "help on a subcommand: help word, --help=, unknown" {
    try runArgs(&.{ "help", "config", "get" });
    try runArgs(&.{"--help=config get"});
    try runArgs(&.{"--help=go"});
    try testing.expectError(error.UnknownCommand, runArgs(&.{"--help=nope"}));
    try testing.expectError(error.UnknownCommand, runArgs(&.{ "help", "nope" }));
}

test "-h in a bundle is help" {
    try runArgs(&.{ "go", "-help" });
    try testing.expect(Seen.parsed == null);
    try runArgs(&.{ "go", "-vh" });
    try testing.expect(Seen.parsed == null);
}

test "flagBool" {
    var a: ParsedArgs = .{};
    defer a.deinit(testing.allocator);
    try testing.expectEqual(@as(?bool, null), a.flagBool("x"));
    try a.flags.append(testing.allocator, .{ .name = "x", .value = null });
    try a.flags.append(testing.allocator, .{ .name = "x", .value = null, .off = true });
    try testing.expectEqual(@as(?bool, false), a.flagBool("x"));
    try testing.expect(!a.hasFlag("x"));
}

test "exit codes" {
    try testing.expectEqual(@as(?u8, 2), exitCode(error.UnknownFlag));
    try testing.expectEqual(@as(?u8, 141), exitCode(error.WriteFailed));
    try testing.expectEqual(@as(?u8, null), exitCode(error.OutOfMemory));
}
