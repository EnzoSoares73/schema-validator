const std = @import("std");

pub const Error = std.mem.Allocator.Error;

pub const required_message = "is required";
pub const null_message = "must not be null";
pub const invalid_json_message = "must be valid JSON";
pub const duplicate_key_message = "must not have duplicate keys";
pub const object_message = "must be an object";
pub const string_message = "must be a string";
pub const number_message = "must be a number";
pub const boolean_message = "must be a boolean";
pub const integer_message = "must be an integer";
pub const array_message = "must be an array";
pub const depth_message = "is nested too deeply";
pub const repeated_message = "must not be repeated";

pub const Path = struct {
    parent: ?*const Path = null,
    segment: Segment = .root,
    depth: usize = 0,

    pub const Segment = union(enum) {
        root,
        field: []const u8,
        index: usize,
    };

    pub const root: Path = .{};

    pub fn field(self: *const Path, name: []const u8) Path {
        return .{ .parent = self, .segment = .{ .field = name }, .depth = self.depth };
    }

    pub fn index(self: *const Path, i: usize) Path {
        return .{ .parent = self, .segment = .{ .index = i }, .depth = self.depth };
    }

    pub fn deeper(self: *const Path) Path {
        var path = self.*;
        path.depth += 1;
        return path;
    }

    pub fn format(self: *const Path, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const parent = self.parent orelse return;
        try parent.format(w);
        switch (self.segment) {
            .root => {},
            .field => |name| {
                if (parent.segment != .root) try w.writeByte('.');
                try w.writeAll(name);
            },
            .index => |i| try w.print("[{d}]", .{i}),
        }
    }
};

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
        for (self.list.items) |issue| self.allocator.free(issue.path);
        self.list.deinit(self.allocator);
    }

    pub fn isValid(self: *const Diagnostics) bool {
        return self.list.items.len == 0;
    }

    pub fn issues(self: *const Diagnostics) []const Issue {
        return self.list.items;
    }

    pub fn add(self: *Diagnostics, path: *const Path, message: []const u8) Error!void {
        try self.list.ensureUnusedCapacity(self.allocator, 1);
        const path_string = try std.fmt.allocPrint(self.allocator, "{f}", .{path});
        self.list.appendAssumeCapacity(.{ .path = path_string, .message = message });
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
    const a = Path.root.field("a");
    const b = Path.root.field("b");
    const c = b.field("c");
    try diag.add(&a, "first");
    try diag.add(&c, "second");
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
    const a = Path.root.field("a");
    try testing.expectError(error.OutOfMemory, diag.add(&a, "x"));
    try testing.expect(diag.isValid());
}

test "deinit on an empty diagnostics is fine" {
    var diag: Diagnostics = .init(testing.allocator);
    diag.deinit();
}

fn expectPath(expected: []const u8, path: *const Path) !void {
    const actual = try std.fmt.allocPrint(testing.allocator, "{f}", .{path});
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(expected, actual);
}

test "path formatting" {
    try expectPath("", &Path.root);
    const user = Path.root.field("user");
    try expectPath("user", &user);
    const tags = user.field("tags");
    try expectPath("user.tags", &tags);
    const third = tags.index(3);
    try expectPath("user.tags[3]", &third);
    const name = third.field("name");
    try expectPath("user.tags[3].name", &name);
    const top = Path.root.index(0);
    try expectPath("[0]", &top);
    const top_field = top.field("id");
    try expectPath("[0].id", &top_field);
    const nested = top.index(1);
    try expectPath("[0][1]", &nested);
}

test "deeper keeps the path and counts depth" {
    const user = Path.root.field("user");
    const tags = user.field("tags");
    const deeper = tags.deeper();
    try expectPath("user.tags", &deeper);
    try testing.expectEqual(@as(usize, 1), deeper.depth);
    const item = deeper.index(0);
    try testing.expectEqual(@as(usize, 1), item.depth);
    try expectPath("user.tags[0]", &item);
}

test "issues own their path strings" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    {
        const tags = Path.root.field("tags");
        const item = tags.index(7);
        try diag.add(&item, "bad");
    }
    try testing.expectEqualStrings("tags[7]", diag.issues()[0].path);
}

test "add out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var diag: Diagnostics = .init(allocator);
            defer diag.deinit();
            const a = Path.root.field("a");
            const b = a.index(1);
            try diag.add(&a, "x");
            try diag.add(&b, "y");
        }
    }.run, .{});
}
