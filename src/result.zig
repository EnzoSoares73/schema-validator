const std = @import("std");
const diagnostics = @import("diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const Issue = diagnostics.Issue;

pub fn Result(comptime T: type) type {
    return struct {
        arena: *std.heap.ArenaAllocator,
        value: ?T,
        diagnostics: Diagnostics,

        pub fn deinit(self: *@This()) void {
            const allocator = self.arena.child_allocator;
            self.arena.deinit();
            allocator.destroy(self.arena);
        }

        pub fn isValid(self: *const @This()) bool {
            return self.diagnostics.isValid();
        }

        pub fn issues(self: *const @This()) []const Issue {
            return self.diagnostics.issues();
        }
    };
}

/// Everything lives in the caller's arena, so there is no `deinit`.
pub fn LeakyResult(comptime T: type) type {
    return struct {
        value: ?T,
        diagnostics: Diagnostics,

        pub fn isValid(self: *const @This()) bool {
            return self.diagnostics.isValid();
        }

        pub fn issues(self: *const @This()) []const Issue {
            return self.diagnostics.issues();
        }
    };
}
