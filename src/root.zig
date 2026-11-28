pub const cliparse = @import("cliparse.zig");
pub const completions = @import("completions.zig");
pub const xdg = @import("xdg.zig");
pub const manpage = @import("manpage.zig");
pub const term = @import("term.zig");

test {
    _ = cliparse;
    _ = completions;
    _ = xdg;
    _ = manpage;
    _ = term;
}
