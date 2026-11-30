const std = @import("std");

pub const Error = std.mem.Allocator.Error;

pub const Issue = struct {
    path: []const u8,
    message: []const u8,
};

pub const Diagnostics = struct {
    allocator: std.mem.Allocator,
    list: std.ArrayList(Issue) = .empty,

    pub fn init(allocator: std.mem.Allocator) Diagnostics {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Diagnostics) void {
        self.list.deinit(self.allocator);
    }

    pub fn isValid(self: *const Diagnostics) bool {
        return self.list.items.len == 0;
    }

    pub fn issues(self: *const Diagnostics) []const Issue {
        return self.list.items;
    }

    pub fn add(self: *Diagnostics, issue: Issue) Error!void {
        try self.list.append(self.allocator, issue);
    }
};
