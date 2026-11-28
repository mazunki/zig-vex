const std = @import("std");

pub const App = struct {
    name: []const u8,

    // caller frees
    pub fn dataPath(self: App, gpa: std.mem.Allocator, env: *const std.process.Environ.Map, segments: []const []const u8) ![]u8 {
        const home = try dataHome(gpa, env);
        defer gpa.free(home);
        return joinAll(gpa, home, &.{self.name}, segments);
    }

    // caller frees
    pub fn configPath(self: App, gpa: std.mem.Allocator, env: *const std.process.Environ.Map, segments: []const []const u8) ![]u8 {
        const home = try configHome(gpa, env);
        defer gpa.free(home);
        return joinAll(gpa, home, &.{self.name}, segments);
    }

    // caller frees; not under `name`, XDG_RUNTIME_DIR is per user already
    pub fn runtimePath(self: App, gpa: std.mem.Allocator, env: *const std.process.Environ.Map, segments: []const []const u8) ![]u8 {
        _ = self;
        return joinAll(gpa, try runtimeDir(env), &.{}, segments);
    }

    pub const Managed = struct {
        app: App,
        env: *const std.process.Environ.Map,
        arena: std.heap.ArenaAllocator,

        pub fn init(child_allocator: std.mem.Allocator, name: []const u8, env: *const std.process.Environ.Map) Managed {
            return .{ .app = .{ .name = name }, .env = env, .arena = .init(child_allocator) };
        }

        pub fn deinit(self: *Managed) void {
            self.arena.deinit();
        }

        pub fn dataPath(self: *Managed, segments: []const []const u8) ![]u8 {
            return self.app.dataPath(self.arena.allocator(), self.env, segments);
        }

        pub fn configPath(self: *Managed, segments: []const []const u8) ![]u8 {
            return self.app.configPath(self.arena.allocator(), self.env, segments);
        }

        pub fn runtimePath(self: *Managed, segments: []const []const u8) ![]u8 {
            return self.app.runtimePath(self.arena.allocator(), self.env, segments);
        }
    };
};

fn joinAll(gpa: std.mem.Allocator, base: []const u8, extra: []const []const u8, segments: []const []const u8) ![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(gpa);
    try parts.append(gpa, base);
    try parts.appendSlice(gpa, extra);
    try parts.appendSlice(gpa, segments);
    return std.fs.path.join(gpa, parts.items);
}

// caller frees
pub fn dataHome(gpa: std.mem.Allocator, env: *const std.process.Environ.Map) ![]u8 {
    if (env.get("XDG_DATA_HOME")) |v| return gpa.dupe(u8, v);
    const home = env.get("HOME") orelse return error.NoHome;
    return std.fs.path.join(gpa, &.{ home, ".local", "share" });
}

// caller frees
pub fn configHome(gpa: std.mem.Allocator, env: *const std.process.Environ.Map) ![]u8 {
    if (env.get("XDG_CONFIG_HOME")) |v| return gpa.dupe(u8, v);
    const home = env.get("HOME") orelse return error.NoHome;
    return std.fs.path.join(gpa, &.{ home, ".config" });
}

// borrowed from env; no fallback, a login session always sets it
pub fn runtimeDir(env: *const std.process.Environ.Map) ![]const u8 {
    return env.get("XDG_RUNTIME_DIR") orelse error.NoRuntimeDir;
}
