const std = @import("std");
const fmt = std.fmt.comptimePrint;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

pub const StringConfig = struct {
    required: bool = true,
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
        pub const Value = []const u8;
        pub const required = config.required;

        pub fn validate(allocator: std.mem.Allocator, value: ?[]const u8) Error!Diagnostics {
            var diag: Diagnostics = .init(allocator);
            errdefer diag.deinit();
            try Self.collect(value, "", &diag);
            return diag;
        }

        pub fn collect(maybe_value: ?[]const u8, comptime path: []const u8, diag: *Diagnostics) Error!void {
            const value = maybe_value orelse {
                if (config.required) try diag.add(.{ .path = path, .message = diagnostics.required_message });
                return;
            };
            if (config.min != null or config.max != null) {
                if (std.unicode.utf8CountCodepoints(value)) |len| {
                    if (config.min) |m| if (len < m) try diag.add(.{ .path = path, .message = min_message });
                    if (config.max) |m| if (len > m) try diag.add(.{ .path = path, .message = max_message });
                } else |_| {
                    try diag.add(.{ .path = path, .message = invalid_utf8_message });
                }
            }
            if (config.@"test") |t| if (t(value)) |message| try diag.add(.{ .path = path, .message = message });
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

test "required by default: null is reported" {
    try expectMessages(String(.{}), null, &.{diagnostics.required_message});
    try expectMessages(String(.{ .min = 3, .@"test" = noSpaces }), null, &.{diagnostics.required_message});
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

test "collect uses the given path" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    try String(.{ .min = 5 }).collect("abc", "user.name", &diag);
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("user.name", diag.issues()[0].path);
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
