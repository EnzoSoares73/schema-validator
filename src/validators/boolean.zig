const std = @import("std");
const diagnostics = @import("../diagnostics.zig");
const validator = @import("../validator.zig");
const Result = @import("../result.zig").Result;
const LeakyResult = @import("../result.zig").LeakyResult;
const Diagnostics = diagnostics.Diagnostics;
const Path = diagnostics.Path;
const Error = diagnostics.Error;

pub const BooleanConfig = struct {
    required: bool = true,
    nullable: bool = false,
    equals: ?bool = null,
    @"test": ?*const fn (value: bool) ?[]const u8 = null,
};

pub fn Boolean(comptime config: BooleanConfig) type {
    const equals_message = if (config.equals) |e| (if (e) "must be true" else "must be false") else "";

    return struct {
        const Self = @This();
        pub const Type = bool;
        pub const required = config.required;
        pub const nullable = config.nullable;

        pub fn validate(allocator: std.mem.Allocator, input: anytype) Error!Result(Type) {
            return validator.validate(Self, allocator, input);
        }

        pub fn parseJson(allocator: std.mem.Allocator, input: []const u8) Error!Result(Type) {
            return validator.parseJson(Self, allocator, input);
        }

        pub fn validateLeaky(arena: std.mem.Allocator, input: anytype) Error!LeakyResult(Type) {
            return validator.validateLeaky(Self, arena, input);
        }

        pub fn parseJsonLeaky(arena: std.mem.Allocator, input: []const u8) Error!LeakyResult(Type) {
            return validator.parseJsonLeaky(Self, arena, input);
        }

        pub fn stringify(value: Type, options: std.json.Stringify.Options, writer: *std.Io.Writer) std.json.Stringify.Error!void {
            return validator.stringify(Self, value, options, writer);
        }

        pub fn stringifyAlloc(allocator: std.mem.Allocator, value: Type, options: std.json.Stringify.Options) error{OutOfMemory}![]u8 {
            return validator.stringifyAlloc(Self, allocator, value, options);
        }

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
                    try diag.add(path, diagnostics.boolean_message);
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
                try diag.add(path, diagnostics.boolean_message);
                return null;
            };
            try check(value, path, diag);
            return value;
        }

        fn check(value: bool, path: *const Path, diag: *Diagnostics) Error!void {
            if (config.equals) |e| if (value != e) try diag.add(path, equals_message);
            if (config.@"test") |t| if (t(value)) |message| try diag.add(path, message);
        }
    };
}

const testing = std.testing;

fn expectMessages(comptime V: type, value: ?bool, expected: []const []const u8) !void {
    var result = try V.validate(testing.allocator, value);
    defer result.deinit();
    try testing.expectEqual(expected.len, result.issues().len);
    for (expected, result.issues()) |message, issue| {
        try testing.expectEqualStrings("", issue.path);
        try testing.expectEqualStrings(message, issue.message);
    }
    if (expected.len == 0) try testing.expectEqual(value, result.value);
}

fn expectJson(comptime V: type, json: []const u8, expected: ?bool, messages: []const []const u8) !void {
    var result = try V.parseJson(testing.allocator, json);
    defer result.deinit();
    try testing.expectEqual(expected, result.value);
    try testing.expectEqual(messages.len, result.issues().len);
    for (messages, result.issues()) |message, issue| try testing.expectEqualStrings(message, issue.message);
}

fn alwaysFails(_: bool) ?[]const u8 {
    return "custom failure";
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
    try expectMessages(Boolean(.{ .equals = true }), false, &.{"must be true"});
    try expectMessages(Boolean(.{ .equals = false }), false, &.{});
    try expectMessages(Boolean(.{ .equals = false }), true, &.{"must be false"});
}

test "custom test runs regardless of other failures" {
    try expectMessages(Boolean(.{ .equals = true, .@"test" = alwaysFails }), false, &.{ "must be true", "custom failure" });
}

test "not nullable by default: null is reported" {
    try expectMessages(Boolean(.{}), null, &.{diagnostics.null_message});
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
    try testing.expectEqualStrings("user.terms", diag.issues()[0].path);
}

test "parseJson takes booleans" {
    try expectJson(Boolean(.{}), "true", true, &.{});
    try expectJson(Boolean(.{}), "false", false, &.{});
    try expectJson(Boolean(.{ .equals = true }), "false", null, &.{"must be true"});
}

test "parseJson reports non-booleans" {
    try expectJson(Boolean(.{}), "1", null, &.{diagnostics.boolean_message});
    try expectJson(Boolean(.{}), "0", null, &.{diagnostics.boolean_message});
    try expectJson(Boolean(.{}), "\"true\"", null, &.{diagnostics.boolean_message});
    try expectJson(Boolean(.{}), "[]", null, &.{diagnostics.boolean_message});
}

test "parseJson null depends on nullable" {
    try expectJson(Boolean(.{}), "null", null, &.{diagnostics.null_message});
    try expectJson(Boolean(.{ .nullable = true }), "null", null, &.{});
}

test "out of memory does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var result = try Boolean(.{ .equals = true, .@"test" = alwaysFails }).parseJson(allocator, "false");
            result.deinit();
        }
    }.run, .{});
}

fn expectText(comptime V: type, text: []const u8, expected: ?bool, messages: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    try testing.expectEqual(expected, try V.fromText(arena.allocator(), text, &Path.root, &diag));
    try testing.expectEqual(messages.len, diag.issues().len);
    for (messages, diag.issues()) |message, issue| try testing.expectEqualStrings(message, issue.message);
}

test "fromText takes true and false only" {
    try expectText(Boolean(.{}), "true", true, &.{});
    try expectText(Boolean(.{}), "false", false, &.{});
    try expectText(Boolean(.{ .equals = true }), "false", false, &.{"must be true"});
    for ([_][]const u8{ "", "1", "0", "TRUE", "yes", " true" }) |text|
        try expectText(Boolean(.{}), text, null, &.{diagnostics.boolean_message});
}
