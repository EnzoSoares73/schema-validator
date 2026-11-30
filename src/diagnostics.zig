const std = @import("std");

pub const Error = std.mem.Allocator.Error;

pub const required_message = "is required";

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

const testing = std.testing;

test "new diagnostics is valid and empty" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    try testing.expect(diag.isValid());
    try testing.expectEqual(@as(usize, 0), diag.issues().len);
}

test "add keeps issues in order" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    try diag.add(.{ .path = "a", .message = "first" });
    try diag.add(.{ .path = "b.c", .message = "second" });
    try testing.expect(!diag.isValid());
    try testing.expectEqual(@as(usize, 2), diag.issues().len);
    try testing.expectEqualStrings("a", diag.issues()[0].path);
    try testing.expectEqualStrings("first", diag.issues()[0].message);
    try testing.expectEqualStrings("b.c", diag.issues()[1].path);
    try testing.expectEqualStrings("second", diag.issues()[1].message);
}

test "add reports out of memory" {
    var diag: Diagnostics = .init(testing.failing_allocator);
    defer diag.deinit();
    try testing.expectError(error.OutOfMemory, diag.add(.{ .path = "a", .message = "x" }));
    try testing.expect(diag.isValid());
}

test "deinit on an empty diagnostics is fine" {
    var diag: Diagnostics = .init(testing.allocator);
    diag.deinit();
}
