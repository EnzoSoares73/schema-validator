const std = @import("std");
const Issue = @import("diagnostics.zig").Issue;

pub fn Result(comptime T: type) type {
    return union(enum) {
        ok: T,
        invalid: []const Issue,

        pub fn value(self: @This()) ?T {
            return switch (self) {
                .ok => |v| v,
                .invalid => null,
            };
        }

        pub fn issues(self: @This()) []const Issue {
            return switch (self) {
                .ok => &.{},
                .invalid => |i| i,
            };
        }
    };
}

pub fn Owned(comptime T: type) type {
    return struct {
        arena: std.heap.ArenaAllocator,
        result: Result(T),

        pub fn deinit(self: @This()) void {
            self.arena.deinit();
        }
    };
}
