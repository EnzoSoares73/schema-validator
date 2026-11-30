const std = @import("std");
const fmt = std.fmt.comptimePrint;
const diagnostics = @import("../diagnostics.zig");
const validator = @import("../validator.zig");
const Result = @import("../result.zig").Result;
const Diagnostics = diagnostics.Diagnostics;
const Path = diagnostics.Path;
const Error = diagnostics.Error;

pub const StringConfig = struct {
    required: bool = true,
    nullable: bool = false,
    min: ?usize = null,
    max: ?usize = null,
    @"test": ?*const fn (value: []const u8) ?[]const u8 = null,
};

const invalid_utf8_message = "must be valid UTF-8";

pub fn String(comptime config: StringConfig) type {
    if (config.min != null and config.max != null and config.min.? > config.max.?)
        @compileError(fmt("min ({d}) is greater than max ({d})", .{ config.min.?, config.max.? }));

    const min_message = if (config.min) |m| fmt("must be at least {d} character{s}", .{ m, if (m == 1) "" else "s" }) else "";
    const max_message = if (config.max) |m| fmt("must be at most {d} character{s}", .{ m, if (m == 1) "" else "s" }) else "";

    return struct {
        const Self = @This();
        pub const Type = []const u8;
        pub const required = config.required;
        pub const nullable = config.nullable;

        pub fn validate(allocator: std.mem.Allocator, input: anytype) Error!Result(Type) {
            return validator.validate(Self, allocator, input);
        }

        pub fn parseJson(allocator: std.mem.Allocator, input: []const u8) Error!Result(Type) {
            return validator.parseJson(Self, allocator, input);
        }

        pub fn fromValue(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            _ = arena;
            const value: Type = input;
            try check(value, path, diag);
            return value;
        }

        fn check(value: []const u8, path: *const Path, diag: *Diagnostics) Error!void {
            if (config.min != null or config.max != null) {
                if (std.unicode.utf8CountCodepoints(value)) |len| {
                    if (config.min) |m| if (len < m) try diag.add(path, min_message);
                    if (config.max) |m| if (len > m) try diag.add(path, max_message);
                } else |_| {
                    try diag.add(path, invalid_utf8_message);
                }
            }
            if (config.@"test") |t| if (t(value)) |message| try diag.add(path, message);
        }

        pub fn fromJson(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?[]const u8 {
            _ = arena;
            const value = switch (node) {
                .string => |s| s,
                else => {
                    try diag.add(path, diagnostics.string_message);
                    return null;
                },
            };
            try check(value, path, diag);
            return value;
        }
    };
}

const testing = std.testing;

fn expectMessages(comptime V: type, value: ?[]const u8, expected: []const []const u8) !void {
    var diag = try V.validate(testing.allocator, value);
    defer diag.deinit();
    try testing.expectEqual(expected.len, diag.issues().len);
    for (expected, diag.issues()) |message, issue| {
        try testing.expectEqualStrings("", issue.path);
        try testing.expectEqualStrings(message, issue.message);
    }
}

fn noSpaces(value: []const u8) ?[]const u8 {
    return if (std.mem.indexOfScalar(u8, value, ' ') == null) null else "must not contain spaces";
}

test "no config accepts anything" {
    try expectMessages(String(.{}), "", &.{});
    try expectMessages(String(.{}), "anything at all", &.{});
    try expectMessages(String(.{}), "\xff", &.{});
}

test "min" {
    const S = String(.{ .min = 3 });
    try expectMessages(S, "ab", &.{"must be at least 3 characters"});
    try expectMessages(S, "", &.{"must be at least 3 characters"});
    try expectMessages(S, "abc", &.{});
    try expectMessages(S, "abcd", &.{});
}

test "max" {
    const S = String(.{ .max = 3 });
    try expectMessages(S, "abcd", &.{"must be at most 3 characters"});
    try expectMessages(S, "abc", &.{});
    try expectMessages(S, "", &.{});
}

test "min and max can be equal" {
    const S = String(.{ .min = 2, .max = 2 });
    try expectMessages(S, "ab", &.{});
    try expectMessages(S, "a", &.{"must be at least 2 characters"});
    try expectMessages(S, "abc", &.{"must be at most 2 characters"});
}

test "singular message for a limit of 1" {
    try expectMessages(String(.{ .min = 1 }), "", &.{"must be at least 1 character"});
    try expectMessages(String(.{ .max = 1 }), "ab", &.{"must be at most 1 character"});
}

test "length counts characters, not bytes" {
    const S = String(.{ .max = 4 });
    try expectMessages(S, "café", &.{});
    try expectMessages(S, "日本語!", &.{});
    try expectMessages(S, "cafés", &.{"must be at most 4 characters"});
}

test "invalid UTF-8 is reported when a length limit is set" {
    try expectMessages(String(.{ .min = 1 }), "\xff", &.{invalid_utf8_message});
    try expectMessages(String(.{ .max = 10 }), "ab\xc3", &.{invalid_utf8_message});
}

test "custom test" {
    const S = String(.{ .@"test" = noSpaces });
    try expectMessages(S, "hello", &.{});
    try expectMessages(S, "hello world", &.{"must not contain spaces"});
}

test "custom test runs regardless of other failures" {
    const S = String(.{ .min = 20, .@"test" = noSpaces });
    try expectMessages(S, "a b", &.{ "must be at least 20 characters", "must not contain spaces" });
    try expectMessages(String(.{ .min = 1, .@"test" = noSpaces }), "\xff ", &.{ invalid_utf8_message, "must not contain spaces" });
}

test "not nullable by default: null is reported" {
    try expectMessages(String(.{}), null, &.{diagnostics.null_message});
    try expectMessages(String(.{ .min = 3, .@"test" = noSpaces }), null, &.{diagnostics.null_message});
}

test "required does not reject an empty string" {
    try expectMessages(String(.{}), "", &.{});
}

test "optional: null is accepted and skips other checks" {
    const S = String(.{ .required = false, .min = 3, .@"test" = noSpaces });
    try expectMessages(S, null, &.{});
    try expectMessages(S, "a ", &.{ "must be at least 3 characters", "must not contain spaces" });
    try expectMessages(S, "abc", &.{});
}

test "fromValue uses the given path" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    const user = Path.root.field("user");
    const name = user.field("name");
    _ = try String(.{ .min = 5 }).fromValue(arena.allocator(), "abc", &name, &diag);
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("user.name", diag.issues()[0].path);
}

fn expectJson(comptime V: type, json: []const u8, expected: ?[]const u8, messages: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const node = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    var diag: Diagnostics = .init(a);
    const actual = try V.fromJson(a, node, &Path.root, &diag);
    if (expected) |e| try testing.expectEqualStrings(e, actual.?) else try testing.expect(actual == null);
    try testing.expectEqual(messages.len, diag.issues().len);
    for (messages, diag.issues()) |message, issue| try testing.expectEqualStrings(message, issue.message);
}

test "fromJson takes strings, decoding escapes" {
    try expectJson(String(.{}), "\"hello\"", "hello", &.{});
    try expectJson(String(.{}), "\"\"", "", &.{});
    try expectJson(String(.{}), "\"caf\\u00e9\\n\"", "café\n", &.{});
}

test "fromJson reports non-strings" {
    try expectJson(String(.{}), "5", null, &.{diagnostics.string_message});
    try expectJson(String(.{}), "false", null, &.{diagnostics.string_message});
    try expectJson(String(.{}), "[\"a\"]", null, &.{diagnostics.string_message});
    try expectJson(String(.{}), "{}", null, &.{diagnostics.string_message});
}

test "fromJson validates the string" {
    const S = String(.{ .min = 3, .@"test" = noSpaces });
    try expectJson(S, "\"abc\"", "abc", &.{});
    try expectJson(S, "\"a \"", "a ", &.{ "must be at least 3 characters", "must not contain spaces" });
}

test "validate returns the value" {
    var result = try String(.{ .min = 2 }).validate(testing.allocator, "Ana");
    defer result.deinit();
    try testing.expectEqualStrings("Ana", result.value.?);
}

test "out of memory does not leak" {
    const S = String(.{ .min = 20, .@"test" = noSpaces });
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var diag = try S.validate(allocator, "a b");
            diag.deinit();
        }
    }.run, .{});
}
