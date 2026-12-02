const std = @import("std");
const mvzr = @import("mvzr");
const fmt = std.fmt.comptimePrint;
const diagnostics = @import("../diagnostics.zig");
const validator = @import("../validator.zig");
const Result = @import("../result.zig").Result;
const LeakyResult = @import("../result.zig").LeakyResult;
const Diagnostics = diagnostics.Diagnostics;
const Path = diagnostics.Path;
const Error = diagnostics.Error;

pub const RegexConfig = struct {
    pattern: []const u8,
    message: ?[]const u8 = null,
};

pub const StringConfig = struct {
    required: bool = true,
    nullable: bool = false,
    min: ?usize = null,
    max: ?usize = null,
    regex: ?RegexConfig = null,
    one_of: ?[]const []const u8 = null,
    not_one_of: ?[]const []const u8 = null,
    @"test": ?*const fn (value: []const u8) ?[]const u8 = null,
};

const invalid_utf8_message = "must be valid UTF-8";

pub fn String(comptime config: StringConfig) type {
    if (config.min != null and config.max != null and config.min.? > config.max.?)
        @compileError(fmt("min ({d}) is greater than max ({d})", .{ config.min.?, config.max.? }));

    const min_message = if (config.min) |m| fmt("must be at least {d} character{s}", .{ m, if (m == 1) "" else "s" }) else "";
    const max_message = if (config.max) |m| fmt("must be at most {d} character{s}", .{ m, if (m == 1) "" else "s" }) else "";
    const regex_message = if (config.regex) |r| r.message orelse fmt("must match the pattern {s}", .{r.pattern}) else "";
    const regex = if (config.regex) |r| compilePattern(r.pattern) else {};
    const one_of_message = if (config.one_of) |options| listMessage("one_of", "must be one of", options) else "";
    const not_one_of_message = if (config.not_one_of) |options| listMessage("not_one_of", "must not be one of", options) else "";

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

        pub fn validateLeaky(arena: std.mem.Allocator, input: anytype) Error!LeakyResult(Type) {
            return validator.validateLeaky(Self, arena, input);
        }

        pub fn parseJsonLeaky(arena: std.mem.Allocator, input: []const u8) Error!LeakyResult(Type) {
            return validator.parseJsonLeaky(Self, arena, input);
        }

        pub fn fromValue(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            _ = arena;
            const value: Type = input;
            try check(value, path, diag);
            return value;
        }

        pub fn fromText(arena: std.mem.Allocator, text: []const u8, path: *const Path, diag: *Diagnostics) Error!?Type {
            return fromValue(arena, text, path, diag);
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
            if (config.one_of) |options| if (!isOneOf(options, value)) try diag.add(path, one_of_message);
            if (config.not_one_of) |options| if (isOneOf(options, value)) try diag.add(path, not_one_of_message);
            if (config.regex != null and !regex.isMatch(value)) try diag.add(path, regex_message);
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

fn listMessage(comptime option_name: []const u8, comptime prefix: []const u8, comptime options: []const []const u8) []const u8 {
    if (options.len == 0) @compileError(option_name ++ " must have at least one option");
    comptime var message: []const u8 = prefix;
    inline for (options, 0..) |option, i| message = message ++ (if (i == 0) " " else ", ") ++ fmt("\"{s}\"", .{option});
    return message;
}

fn isOneOf(comptime options: []const []const u8, value: []const u8) bool {
    inline for (options) |option| if (std.mem.eql(u8, option, value)) return true;
    return false;
}

fn compilePattern(comptime pattern: []const u8) CompiledPattern(pattern) {
    return CompiledPattern(pattern).compile(pattern) orelse
        @compileError("invalid string pattern: " ++ pattern);
}

fn CompiledPattern(comptime pattern: []const u8) type {
    @setEvalBranchQuota(1_000_000);
    const ops, const sets = mvzr.resourcesNeeded(pattern);
    if (ops == 0) @compileError("invalid string pattern: " ++ pattern);
    return mvzr.SizedRegex(ops, sets);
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

test "pattern matches anywhere unless anchored" {
    const S = String(.{ .regex = .{ .pattern = "[0-9]+" } });
    try expectMessages(S, "abc123", &.{});
    try expectMessages(S, "abc", &.{"must match the pattern [0-9]+"});

    const Anchored = String(.{ .regex = .{ .pattern = "^[a-z]+$" } });
    try expectMessages(Anchored, "hello", &.{});
    try expectMessages(Anchored, "hello1", &.{"must match the pattern ^[a-z]+$"});
    try expectMessages(Anchored, "", &.{"must match the pattern ^[a-z]+$"});
}

test "pattern supports classes, groups and alternation" {
    const Email = String(.{ .regex = .{ .pattern = "^[a-z0-9._]+@[a-z0-9]+\\.(com|org)$" } });
    try expectMessages(Email, "ana.silva@example.com", &.{});
    try expectMessages(Email, "ana@example.net", &.{"must match the pattern ^[a-z0-9._]+@[a-z0-9]+\\.(com|org)$"});
    try expectMessages(Email, "ana@examplexcom", &.{"must match the pattern ^[a-z0-9._]+@[a-z0-9]+\\.(com|org)$"});
}

test "pattern anchors work on empty input" {
    const S = String(.{ .regex = .{ .pattern = "^$" } });
    try expectMessages(S, "", &.{});
    try expectMessages(S, "a", &.{"must match the pattern ^$"});
}

test "pattern $ also matches before a single trailing newline" {
    const S = String(.{ .regex = .{ .pattern = "^[a-z]+$" } });
    try expectMessages(S, "hello\n", &.{});
    try expectMessages(S, "hello\n\n", &.{"must match the pattern ^[a-z]+$"});
}

test "regex message replaces the default message" {
    const S = String(.{ .regex = .{ .pattern = "^[A-Z]{2}$", .message = "must be a two-letter country code" } });
    try expectMessages(S, "BR", &.{});
    try expectMessages(S, "Brazil", &.{"must be a two-letter country code"});
}

test "pattern runs alongside the other checks, in order" {
    const S = String(.{ .min = 5, .regex = .{ .pattern = "^[a-z]+$" }, .@"test" = noSpaces });
    try expectMessages(S, "a b", &.{ "must be at least 5 characters", "must match the pattern ^[a-z]+$", "must not contain spaces" });
    try expectMessages(S, "hello", &.{});
}

test "one_of accepts only the listed values" {
    const S = String(.{ .one_of = &.{ "admin", "user", "guest" } });
    try expectMessages(S, "admin", &.{});
    try expectMessages(S, "guest", &.{});
    try expectMessages(S, "Admin", &.{"must be one of \"admin\", \"user\", \"guest\""});
    try expectMessages(S, "", &.{"must be one of \"admin\", \"user\", \"guest\""});
}

test "one_of with a single option" {
    const S = String(.{ .one_of = &.{"yes"} });
    try expectMessages(S, "yes", &.{});
    try expectMessages(S, "no", &.{"must be one of \"yes\""});
}

test "one_of runs alongside the other checks, in order" {
    const S = String(.{ .max = 3, .one_of = &.{ "a", "b" }, .regex = .{ .pattern = "^[a-z]+$" }, .@"test" = noSpaces });
    try expectMessages(S, "x y Z", &.{ "must be at most 3 characters", "must be one of \"a\", \"b\"", "must match the pattern ^[a-z]+$", "must not contain spaces" });
    try expectMessages(S, "b", &.{});
}

test "optional: null skips one_of" {
    try expectMessages(String(.{ .required = false, .one_of = &.{"x"} }), null, &.{});
}

test "fromJson checks one_of against the decoded string" {
    const S = String(.{ .one_of = &.{ "caf\xc3\xa9", "tea" } });
    try expectJson(S, "\"caf\\u00e9\"", "café", &.{});
    try expectJson(S, "\"coffee\"", "coffee", &.{"must be one of \"caf\xc3\xa9\", \"tea\""});
}

test "not_one_of rejects the listed values" {
    const S = String(.{ .not_one_of = &.{ "root", "admin" } });
    try expectMessages(S, "ana", &.{});
    try expectMessages(S, "Root", &.{});
    try expectMessages(S, "", &.{});
    try expectMessages(S, "root", &.{"must not be one of \"root\", \"admin\""});
    try expectMessages(S, "admin", &.{"must not be one of \"root\", \"admin\""});
}

test "not_one_of runs after one_of and before the pattern" {
    const S = String(.{ .one_of = &.{ "a", "b" }, .not_one_of = &.{"c"}, .regex = .{ .pattern = "^[ab]$" } });
    try expectMessages(S, "c", &.{ "must be one of \"a\", \"b\"", "must not be one of \"c\"", "must match the pattern ^[ab]$" });
    try expectMessages(S, "a", &.{});
}

test "optional: null skips not_one_of" {
    try expectMessages(String(.{ .required = false, .not_one_of = &.{"x"} }), null, &.{});
}

test "fromJson checks not_one_of against the decoded string" {
    const S = String(.{ .not_one_of = &.{"caf\xc3\xa9"} });
    try expectJson(S, "\"caf\\u00e9\"", "café", &.{"must not be one of \"caf\xc3\xa9\""});
    try expectJson(S, "\"tea\"", "tea", &.{});
}

test "optional: null skips the pattern" {
    try expectMessages(String(.{ .required = false, .regex = .{ .pattern = "^x$" } }), null, &.{});
    try expectMessages(String(.{ .regex = .{ .pattern = "^x$" } }), null, &.{diagnostics.null_message});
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

test "fromJson checks the pattern against the decoded string" {
    const S = String(.{ .regex = .{ .pattern = "^caf\xc3\xa9$" } });
    try expectJson(S, "\"caf\\u00e9\"", "café", &.{});
    try expectJson(S, "\"cafe\"", "cafe", &.{"must match the pattern ^caf\xc3\xa9$"});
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

test "fromText takes the text as is" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    try testing.expectEqualStrings("a b", (try String(.{ .min = 4 }).fromText(arena.allocator(), "a b", &Path.root, &diag)).?);
    try testing.expectEqualStrings("must be at least 4 characters", diag.issues()[0].message);
}
