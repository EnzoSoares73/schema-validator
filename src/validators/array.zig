const std = @import("std");
const fmt = std.fmt.comptimePrint;
const diagnostics = @import("../diagnostics.zig");
const validator = @import("../validator.zig");
const Result = @import("../result.zig").Result;
const LeakyResult = @import("../result.zig").LeakyResult;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;
const Path = diagnostics.Path;

pub fn ArrayConfig(comptime Item: type) type {
    return struct {
        required: bool = true,
        nullable: bool = false,
        min: ?usize = null,
        max: ?usize = null,
        @"test": ?*const fn (value: []const Item) ?[]const u8 = null,
    };
}

pub fn Array(comptime V: type, comptime config: ArrayConfig(validator.SlotType(V, "array item"))) type {
    if (!validator.isValidator(V))
        @compileError("Array expects a validator type (a type with `Type` and `fromValue` declarations), got " ++ @typeName(V));
    if (config.min != null and config.max != null and config.min.? > config.max.?)
        @compileError(fmt("min ({d}) is greater than max ({d})", .{ config.min.?, config.max.? }));

    const Item = validator.SlotType(V, "array item");
    const min_message = if (config.min) |m| fmt("must have at least {d} item{s}", .{ m, if (m == 1) "" else "s" }) else "";
    const max_message = if (config.max) |m| fmt("must have at most {d} item{s}", .{ m, if (m == 1) "" else "s" }) else "";

    return struct {
        const Self = @This();
        pub const Type = []const Item;
        pub const required = config.required;
        pub const nullable = config.nullable;
        pub const ItemValidator = V;

        pub fn writeJson(value: Type, jw: *std.json.Stringify) std.json.Stringify.Error!void {
            try jw.beginArray();
            for (value) |v| try validator.writeJsonSlot(V, "array item", v, jw);
            try jw.endArray();
        }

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
            const Input = @TypeOf(input);
            const info = @typeInfo(Input);
            if (info == .pointer and info.pointer.size == .one and @typeInfo(info.pointer.child) == .@"struct")
                return fromValue(arena, input.*, path, diag);

            try checkLength(input.len, path, diag);
            const items = try arena.alloc(Item, input.len);
            var complete = true;
            if (info == .@"struct") {
                inline for (0..input.len) |i| {
                    if (!try convertItem(arena, input[i], &items[i], path, i, diag)) complete = false;
                }
            } else {
                for (input, 0..) |item, i| {
                    if (!try convertItem(arena, item, &items[i], path, i, diag)) complete = false;
                }
            }
            if (!complete) return null;
            try checkTest(items, path, diag);
            return items;
        }

        fn convertItem(arena: std.mem.Allocator, input: anytype, out: *Item, path: *const Path, i: usize, diag: *Diagnostics) Error!bool {
            const item_path = path.index(i);
            out.* = try validator.fromValueSlot(V, "array item", arena, input, &item_path, diag) orelse return false;
            return true;
        }

        pub fn fromJson(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?[]const Item {
            const nodes = switch (node) {
                .array => |a| a.items,
                else => {
                    try diag.add(path, diagnostics.array_message);
                    return null;
                },
            };
            try checkLength(nodes.len, path, diag);
            const items = try arena.alloc(Item, nodes.len);
            var complete = true;
            for (nodes, items, 0..) |item_node, *item, i| {
                const item_path = path.index(i);
                if (try validator.fromJsonSlot(V, "array item", arena, item_node, &item_path, diag)) |v| item.* = v else complete = false;
            }
            if (!complete) return null;
            try checkTest(items, path, diag);
            return items;
        }

        pub fn fromTexts(arena: std.mem.Allocator, texts: []const []const u8, path: *const Path, diag: *Diagnostics) Error!?Type {
            try checkLength(texts.len, path, diag);
            const items = try arena.alloc(Item, texts.len);
            var complete = true;
            for (texts, items, 0..) |text, *item, i| {
                const item_path = path.index(i);
                if (try validator.fromTextSlot(V, "array item", arena, text, &item_path, diag)) |v| item.* = v else complete = false;
            }
            if (!complete) return null;
            try checkTest(items, path, diag);
            return items;
        }

        fn checkLength(len: usize, path: *const Path, diag: *Diagnostics) Error!void {
            if (config.min) |m| if (len < m) try diag.add(path, min_message);
            if (config.max) |m| if (len > m) try diag.add(path, max_message);
        }

        fn checkTest(value: []const Item, path: *const Path, diag: *Diagnostics) Error!void {
            if (config.@"test") |t| if (t(value)) |message| try diag.add(path, message);
        }
    };
}

const testing = std.testing;
const Number = @import("number.zig").Number;
const String = @import("string.zig").String;

fn expectIssues(diag: anytype, expected: []const diagnostics.Issue) !void {
    try testing.expectEqual(expected.len, diag.issues().len);
    for (expected, diag.issues()) |e, actual| {
        try testing.expectEqualStrings(e.path, actual.path);
        try testing.expectEqualStrings(e.message, actual.message);
    }
}

fn expectMessages(comptime V: type, value: ?V.Type, expected: []const diagnostics.Issue) !void {
    var diag = try V.validate(testing.allocator, value);
    defer diag.deinit();
    try expectIssues(&diag, expected);
}

fn expectJson(comptime V: type, json: []const u8, expected: ?V.Type, issues: []const diagnostics.Issue) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const node = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    var diag: Diagnostics = .init(a);
    const actual = try V.fromJson(a, node, &Path.root, &diag);
    if (expected) |e| try testing.expectEqualDeep(e, actual.?) else try testing.expect(actual == null);
    try expectIssues(&diag, issues);
}

fn sorted(value: []const u8) ?[]const u8 {
    return if (std.sort.isSorted(u8, value, {}, std.sort.asc(u8))) null else "must be sorted";
}

test "Type is a slice of the item's Type" {
    try testing.expectEqual([]const u8, Array(Number(u8, .{}), .{}).Type);
    try testing.expectEqual([]const []const u8, Array(String(.{}), .{}).Type);
    try testing.expectEqual([]const ?u8, Array(Number(u8, .{ .required = false }), .{}).Type);
    try testing.expectEqual([]const []const u8, Array(Array(Number(u8, .{}), .{}), .{}).Type);
}

test "no config accepts any length" {
    try expectMessages(Array(Number(u8, .{}), .{}), &.{}, &.{});
    try expectMessages(Array(Number(u8, .{}), .{}), &.{ 1, 2, 3 }, &.{});
}

test "min and max" {
    const A = Array(Number(u8, .{}), .{ .min = 1, .max = 2 });
    try expectMessages(A, &.{}, &.{.{ .path = "", .message = "must have at least 1 item" }});
    try expectMessages(A, &.{1}, &.{});
    try expectMessages(A, &.{ 1, 2 }, &.{});
    try expectMessages(A, &.{ 1, 2, 3 }, &.{.{ .path = "", .message = "must have at most 2 items" }});
}

test "items are validated with their index in the path" {
    const A = Array(Number(u8, .{ .min = 10 }), .{});
    try expectMessages(A, &.{ 10, 5, 20, 1 }, &.{
        .{ .path = "[1]", .message = "must be at least 10" },
        .{ .path = "[3]", .message = "must be at least 10" },
    });
}

test "length, then items, then the custom test" {
    const A = Array(Number(u8, .{ .max = 5 }), .{ .min = 4, .@"test" = sorted });
    try expectMessages(A, &.{ 3, 9, 1 }, &.{
        .{ .path = "", .message = "must have at least 4 items" },
        .{ .path = "[1]", .message = "must be at most 5" },
        .{ .path = "", .message = "must be sorted" },
    });
}

test "not nullable by default; optional or nullable accepts a Zig null" {
    try expectMessages(Array(Number(u8, .{}), .{}), null, &.{.{ .path = "", .message = diagnostics.null_message }});
    try expectMessages(Array(Number(u8, .{}), .{ .nullable = true, .min = 1 }), null, &.{});
    try expectMessages(Array(Number(u8, .{}), .{ .required = false, .min = 1 }), null, &.{});
}

test "optional items may be null, required items may not" {
    try expectMessages(Array(Number(u8, .{ .required = false, .min = 5 }), .{}), &.{ null, 7, 1 }, &.{
        .{ .path = "[2]", .message = "must be at least 5" },
    });
}

test "nested arrays get nested indices" {
    const Grid = Array(Array(Number(u8, .{ .max = 1 }), .{}), .{});
    try expectMessages(Grid, &.{ &.{ 0, 1 }, &.{ 1, 2 } }, &.{.{ .path = "[1][1]", .message = "must be at most 1" }});
}

test "fromValue uses the given path" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    const user = Path.root.field("user");
    const tags = user.field("tags");
    _ = try Array(String(.{ .min = 1 }), .{}).fromValue(arena.allocator(), &.{ "a", "" }, &tags, &diag);
    try expectIssues(&diag, &.{.{ .path = "user.tags[1]", .message = "must be at least 1 character" }});
}

test "fromJson converts every item" {
    try expectJson(Array(Number(u8, .{}), .{}), "[]", &.{}, &.{});
    try expectJson(Array(Number(u8, .{}), .{}), "[1, 2, 3]", &.{ 1, 2, 3 }, &.{});
    try expectJson(Array(String(.{}), .{}), "[\"a\", \"b\"]", &.{ "a", "b" }, &.{});
    try expectJson(Array(Array(Number(u8, .{}), .{}), .{}), "[[1], [], [2, 3]]", &.{ &.{1}, &.{}, &.{ 2, 3 } }, &.{});
}

test "fromJson reports non-arrays" {
    const A = Array(Number(u8, .{}), .{});
    try expectJson(A, "1", null, &.{.{ .path = "", .message = diagnostics.array_message }});
    try expectJson(A, "\"[1]\"", null, &.{.{ .path = "", .message = diagnostics.array_message }});
    try expectJson(A, "{}", null, &.{.{ .path = "", .message = diagnostics.array_message }});
}

test "fromJson reports every bad item" {
    try expectJson(Array(Number(u8, .{ .min = 2 }), .{ .max = 3 }), "[1, \"x\", 300, null]", null, &.{
        .{ .path = "", .message = "must have at most 3 items" },
        .{ .path = "[0]", .message = "must be at least 2" },
        .{ .path = "[1]", .message = diagnostics.number_message },
        .{ .path = "[2]", .message = "must be between 0 and 255" },
        .{ .path = "[3]", .message = diagnostics.null_message },
    });
}

test "fromJson allows null only for nullable items" {
    try expectJson(Array(Number(u8, .{ .nullable = true }), .{}), "[1, null, 3]", &.{ 1, null, 3 }, &.{});
    try expectJson(Array(Number(u8, .{ .required = false }), .{}), "[1, null]", null, &.{.{ .path = "[1]", .message = diagnostics.null_message }});
}

test "fromJson runs the custom test only when every item converted" {
    const A = Array(Number(u8, .{}), .{ .@"test" = sorted });
    try expectJson(A, "[1, 2]", &.{ 1, 2 }, &.{});
    try expectJson(A, "[2, 1]", &.{ 2, 1 }, &.{.{ .path = "", .message = "must be sorted" }});
    try expectJson(A, "[2, \"x\"]", null, &.{.{ .path = "[1]", .message = diagnostics.number_message }});
}

test "validate returns a copy of the items" {
    var source = [_]u8{ 1, 2, 3 };
    var result = try Array(Number(u8, .{}), .{}).validate(testing.allocator, &source);
    defer result.deinit();
    source[0] = 99;
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, result.value.?);
}

test "validate accepts arrays, slices and tuples" {
    const A = Array(Number(u16, .{}), .{});
    const array: [2]u16 = .{ 1, 2 };
    const slice: []const u16 = &array;
    inline for (.{ array, &array, slice, .{ 1, 2 }, &.{ 1, 2 } }) |input| {
        var result = try A.validate(testing.allocator, input);
        defer result.deinit();
        try testing.expectEqualSlices(u16, &.{ 1, 2 }, result.value.?);
    }
}

test "validate converts items of a different type" {
    var result = try Array(Number(u16, .{}), .{}).validate(testing.allocator, [_]u8{ 1, 2 });
    defer result.deinit();
    try testing.expectEqualSlices(u16, &.{ 1, 2 }, result.value.?);
}

test "parseJson on a bare array" {
    var result = try Array(Number(u8, .{}), .{ .min = 1 }).parseJson(testing.allocator, "[1, 2]");
    defer result.deinit();
    try testing.expectEqualSlices(u8, &.{ 1, 2 }, result.value.?);
}

test "out of memory does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var diag = try Array(Number(u8, .{ .min = 10 }), .{ .min = 5 }).validate(allocator, &.{ 1, 20, 3 });
            diag.deinit();
        }
    }.run, .{});
}
