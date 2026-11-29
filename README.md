# vex

vex is a declarative command line parser, plus the helpers you'll end up rewriting in your cli apps anyway. write your commands/subcommands as a tree, and help, shell completions and a man page come out of it.

## example

```zig
const std = @import("std");
const vex = @import("vex");

const Color = enum { auto, always, never };

fn greet(_: *anyopaque, args: *const vex.cliparse.ParsedArgs) !void {
    const name = args.positional(0) orelse "world";
    const loud = args.hasFlag("loud");
    std.debug.print("{s}, {s}{s}\n", .{ if (loud) "HELLO" else "hello", name, if (loud) "!" else "" });
}

const root: vex.cliparse.Command = .{
    .name = "hi",
    .version = "1.0.0",
    .summary = "says hi",
    .completions = true,
    .manpage = true,
    .subcommands = &.{.{
        .name = "greet",
        .summary = "greet someone",
        .flags = &.{
            .{ .name = "loud", .short = 'l', .summary = "shout it" },
            .{ .name = "color", .value = vex.cliparse.choicesOf(Color), .summary = "colour the output" },
            .{ .name = "times", .short = 'n', .value = .int, .summary = "how often" },
        },
        .positionals = &.{.{ .name = "name", .required = false }},
        .handler = greet,
    }},
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var nothing: u8 = 0;
    vex.cliparse.run(init.gpa, &root, &nothing, args[1..]) catch |err| {
        if (vex.cliparse.exitCode(err)) |code| std.process.exit(code);
        return err;
    };
}
```

```sh
hi greet -ln 3 --color=never you
hi greet --help
hi completions zsh > ~/.zsh/completions/_hi
hi manpage > hi.1
```

## built in

- `--help`, `-h` or `help` at any level, `--version`/`-V` on the root
- `completions bash|zsh` with `.completions = true`: subcommands at any depth, a flag's choices right after it, files for path values
- `manpage` with `.manpage = true`: a roff page for the whole tree
- every switch also has a `--no-` form; the last one given wins, `flagBool` tells you which (or `null` when it wasn't given at all, so a config file can decide)
- `-abc` bundles, `-ovalue` and `-o value`, `--flag=value` and `--flag value`
- `.aliases` for other long names (`--colour` for `--color`)
- optional values: with `.bare`, `--flag` alone means that value and a value only comes as `--flag=value`, so `--flag word` never eats the next argument; `.no` gives a value flag a `--no-` form
- flag values are checked while parsing: `.int`, `.float`, `.path`, `.text`, or a `.choice` (`choicesOf` turns an enum into one); read them back with `flagEnum`, `flagInt`, `flagFloat`
- `exitCode(err)`: 2 for a usage mistake, 141 for a closed pipe (`| head`), `null` for errors that are your own

flags come before the arguments, on purpose: the first word that isn't a flag (or a `--`) ends them

## also in here

- `vex.term`: `--[no-]color[=auto|always|never]` (or `--colour`; alone it's `always`) that respects `NO_COLOR` and `CLICOLOR_FORCE`, the terminal's width, whether its background is light or dark, truecolor escapes, and fitting text into columns
- `vex.xdg`: where your app's data, config and runtime files go
