const std = @import("std");
const diagnostics = @import("../diagnostics.zig");
const validator = @import("../validator.zig");
const Diagnostics = diagnostics.Diagnostics;
const Path = diagnostics.Path;
const Error = diagnostics.Error;

pub const BooleanConfig = struct {
    required: bool = true,
    nullable: bool = false,
    equals: ?bool = null,
    @"test": ?*const fn (value: bool) ?diagnostics.Code = null,
};

pub fn Boolean(comptime config: BooleanConfig) type {
    return struct {
        pub const Type = bool;
        pub const required = config.required;
        pub const nullable = config.nullable;

        pub fn fromValue(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            _ = arena;
            const value: Type = input;
            try check(value, path, diag);
            return value;
        }

        pub fn fromJson(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?Type {
            _ = arena;
            const value = switch (node) {
                .bool => |b| b,
                else => {
                    try diag.add(path, .not_boolean);
                    return null;
                },
            };
            try check(value, path, diag);
            return value;
        }

        /// Takes "true" or "false".
        pub fn fromText(arena: std.mem.Allocator, text: []const u8, path: *const Path, diag: *Diagnostics) Error!?Type {
            _ = arena;
            const value = if (std.mem.eql(u8, text, "true")) true else if (std.mem.eql(u8, text, "false")) false else {
                try diag.add(path, .not_boolean);
                return null;
            };
            try check(value, path, diag);
            return value;
        }

        fn check(value: bool, path: *const Path, diag: *Diagnostics) Error!void {
            if (config.equals) |e| if (value != e) try diag.add(path, .{ .equals = e });
            if (config.@"test") |t| if (t(value)) |code| try diag.add(path, code);
        }
    };
}

const testing = std.testing;
const tst = @import("../testing.zig");

fn expectMessages(comptime V: type, value: ?bool, expected: []const diagnostics.Code) !void {
    const result_owned = try validator.validate(V, testing.allocator, value);
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expectEqual(expected.len, result.issues().len);
    for (expected, result.issues()) |message, issue| {
        try tst.expectPath("", issue);
        try testing.expectEqualDeep(message, issue.code);
    }
    if (expected.len == 0) try testing.expectEqual(value, tst.valueOf(result));
}

fn expectJson(comptime V: type, json: []const u8, expected: ?bool, messages: []const diagnostics.Code) !void {
    const result_owned = try validator.parseJson(V, testing.allocator, json);
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expectEqual(expected, tst.valueOf(result));
    try testing.expectEqual(messages.len, result.issues().len);
    for (messages, result.issues()) |message, issue| try testing.expectEqualDeep(message, issue.code);
}

fn alwaysFails(_: bool) ?diagnostics.Code {
    return .{ .custom = "custom failure" };
}

test "Type is bool" {
    try testing.expectEqual(bool, Boolean(.{}).Type);
}

test "no config accepts both values" {
    try expectMessages(Boolean(.{}), true, &.{});
    try expectMessages(Boolean(.{}), false, &.{});
}

test "equals" {
    try expectMessages(Boolean(.{ .equals = true }), true, &.{});
    try expectMessages(Boolean(.{ .equals = true }), false, &.{.{ .equals = true }});
    try expectMessages(Boolean(.{ .equals = false }), false, &.{});
    try expectMessages(Boolean(.{ .equals = false }), true, &.{.{ .equals = false }});
}

test "custom test runs regardless of other failures" {
    try expectMessages(Boolean(.{ .equals = true, .@"test" = alwaysFails }), false, &.{ .{ .equals = true }, .{ .custom = "custom failure" } });
}

test "not nullable by default: null is reported" {
    try expectMessages(Boolean(.{}), null, &.{.null_value});
}

test "optional or nullable: null is accepted and skips other checks" {
    try expectMessages(Boolean(.{ .required = false, .equals = true }), null, &.{});
    try expectMessages(Boolean(.{ .nullable = true, .equals = true }), null, &.{});
}

test "fromValue uses the given path" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    const user = Path.root.field("user");
    const terms = user.field("terms");
    try testing.expectEqual(@as(?bool, false), try Boolean(.{ .equals = true }).fromValue(arena.allocator(), false, &terms, &diag));
    try tst.expectPath("user.terms", diag.issues()[0]);
}

test "parseJson takes booleans" {
    try expectJson(Boolean(.{}), "true", true, &.{});
    try expectJson(Boolean(.{}), "false", false, &.{});
    try expectJson(Boolean(.{ .equals = true }), "false", null, &.{.{ .equals = true }});
}

test "parseJson reports non-booleans" {
    try expectJson(Boolean(.{}), "1", null, &.{.not_boolean});
    try expectJson(Boolean(.{}), "0", null, &.{.not_boolean});
    try expectJson(Boolean(.{}), "\"true\"", null, &.{.not_boolean});
    try expectJson(Boolean(.{}), "[]", null, &.{.not_boolean});
}

test "parseJson null depends on nullable" {
    try expectJson(Boolean(.{}), "null", null, &.{.null_value});
    try expectJson(Boolean(.{ .nullable = true }), "null", null, &.{});
}

test "out of memory does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var result = try validator.parseJson(Boolean(.{ .equals = true, .@"test" = alwaysFails }), allocator, "false");
            result.deinit();
        }
    }.run, .{});
}

fn expectText(comptime V: type, text: []const u8, expected: ?bool, messages: []const diagnostics.Code) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    try testing.expectEqual(expected, try V.fromText(arena.allocator(), text, &Path.root, &diag));
    try testing.expectEqual(messages.len, diag.issues().len);
    for (messages, diag.issues()) |message, issue| try testing.expectEqualDeep(message, issue.code);
}

test "fromText takes true and false only" {
    try expectText(Boolean(.{}), "true", true, &.{});
    try expectText(Boolean(.{}), "false", false, &.{});
    try expectText(Boolean(.{ .equals = true }), "false", false, &.{.{ .equals = true }});
    for ([_][]const u8{ "", "1", "0", "TRUE", "yes", " true" }) |text|
        try expectText(Boolean(.{}), text, null, &.{.not_boolean});
}
