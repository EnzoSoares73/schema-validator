const std = @import("std");
const diagnostics = @import("diagnostics.zig");
const Code = diagnostics.Code;
const Issue = diagnostics.Issue;
const testing = std.testing;

pub const Expected = struct {
    path: []const u8 = "",
    code: Code,
};

pub fn expectPath(expected: []const u8, issue: Issue) !void {
    var buf: [256]u8 = undefined;
    const actual = try std.fmt.bufPrint(&buf, "{f}", .{issue.path("")});
    try testing.expectEqualStrings(expected, actual);
}

pub fn expectIssues(actual: []const Issue, expected: []const Expected) !void {
    try testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |e, a| {
        try expectPath(e.path, a);
        try testing.expectEqualDeep(e.code, a.code);
    }
}

pub fn expectCodes(actual: []const Issue, expected: []const Code) !void {
    try testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |e, a| {
        try expectPath("", a);
        try testing.expectEqualDeep(e, a.code);
    }
}

fn Flat(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .optional => |o| o.child,
        else => T,
    };
}

pub fn valueOf(result: anytype) ?Flat(@FieldType(@TypeOf(result), "ok")) {
    return switch (result) {
        .ok => |v| v,
        .invalid => null,
    };
}
