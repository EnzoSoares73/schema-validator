const std = @import("std");
const fmt = std.fmt.comptimePrint;
const diagnostics = @import("../diagnostics.zig");
const validator = @import("../validator.zig");
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;
const Path = diagnostics.Path;

pub fn ArrayConfig(comptime Item: type) type {
    return struct {
        required: bool = true,
        nullable: bool = false,
        min: ?usize = null,
        max: ?usize = null,
        @"test": ?*const fn (value: []const Item) ?diagnostics.Code = null,
    };
}

pub fn Array(comptime V: type, comptime config: ArrayConfig(validator.SlotType(V))) type {
    validator.assertValidator(V);
    if (config.min != null and config.max != null and config.min.? > config.max.?)
        @compileError(fmt("min ({d}) is greater than max ({d})", .{ config.min.?, config.max.? }));

    const Item = validator.SlotType(V);

    return struct {
        pub const Type = []const Item;
        pub const required = config.required;
        pub const nullable = config.nullable;
        pub const ItemValidator = V;

        pub fn writeJson(value: Type, jw: *std.json.Stringify) std.json.Stringify.Error!void {
            try jw.beginArray();
            for (value) |v| try validator.writeJsonSlot(V, v, jw);
            try jw.endArray();
        }

        pub fn fromValue(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            const info = @typeInfo(@TypeOf(input));
            if (info == .pointer and info.pointer.size == .one and @typeInfo(info.pointer.child) == .@"struct")
                return fromValue(arena, input.*, path, diag);
            return collect(arena, input, path, diag, validator.fromValueSlot);
        }

        pub fn fromJson(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?Type {
            const nodes = switch (node) {
                .array => |a| a.items,
                else => {
                    try diag.add(path, .not_array);
                    return null;
                },
            };
            return collect(arena, nodes, path, diag, validator.fromJsonSlot);
        }

        pub fn fromTexts(arena: std.mem.Allocator, texts: []const []const u8, path: *const Path, diag: *Diagnostics) Error!?Type {
            return collect(arena, texts, path, diag, validator.fromTextSlot);
        }

        fn collect(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics, comptime slot: anytype) Error!?Type {
            if (config.min) |m| if (input.len < m) try diag.add(path, .{ .min_items = m });
            if (config.max) |m| if (input.len > m) try diag.add(path, .{ .max_items = m });
            const items = try arena.alloc(Item, input.len);
            var complete = true;
            // A tuple's items can have different types, so it needs an inline loop.
            if (@typeInfo(@TypeOf(input)) == .@"struct") {
                inline for (0..input.len) |i| {
                    if (!try collectItem(arena, input[i], &items[i], path, i, diag, slot)) complete = false;
                }
            } else {
                for (input, items, 0..) |item, *out, i| {
                    if (!try collectItem(arena, item, out, path, i, diag, slot)) complete = false;
                }
            }
            if (!complete) return null;
            if (config.@"test") |t| if (t(items)) |code| try diag.add(path, code);
            return items;
        }

        fn collectItem(arena: std.mem.Allocator, input: anytype, out: *Item, path: *const Path, i: usize, diag: *Diagnostics, comptime slot: anytype) Error!bool {
            const item_path = path.index(i);
            out.* = try slot(V, arena, input, &item_path, diag) orelse return false;
            return true;
        }
    };
}

const testing = std.testing;
const tst = @import("../testing.zig");
const Number = @import("number.zig").Number;
const String = @import("string.zig").String;

fn expectMessages(comptime V: type, value: ?V.Type, expected: []const tst.Expected) !void {
    const diag_owned = try validator.validate(V, testing.allocator, value);
    defer diag_owned.deinit();
    const diag = diag_owned.result;
    try tst.expectIssues(diag.issues(), expected);
}

fn expectJson(comptime V: type, json: []const u8, expected: ?V.Type, issues: []const tst.Expected) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const node = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    var diag: Diagnostics = .init(a);
    const actual = try V.fromJson(a, node, &Path.root, &diag);
    if (expected) |e| try testing.expectEqualDeep(e, actual.?) else try testing.expect(actual == null);
    try tst.expectIssues(diag.issues(), issues);
}

fn sorted(value: []const u8) ?diagnostics.Code {
    return if (std.sort.isSorted(u8, value, {}, std.sort.asc(u8))) null else .{ .custom = "must be sorted" };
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
    try expectMessages(A, &.{}, &.{.{ .path = "", .code = .{ .min_items = 1 } }});
    try expectMessages(A, &.{1}, &.{});
    try expectMessages(A, &.{ 1, 2 }, &.{});
    try expectMessages(A, &.{ 1, 2, 3 }, &.{.{ .path = "", .code = .{ .max_items = 2 } }});
}

test "items are validated with their index in the path" {
    const A = Array(Number(u8, .{ .min = 10 }), .{});
    try expectMessages(A, &.{ 10, 5, 20, 1 }, &.{
        .{ .path = "[1]", .code = .{ .min = .{ .int = 10 } } },
        .{ .path = "[3]", .code = .{ .min = .{ .int = 10 } } },
    });
}

test "length, then items, then the custom test" {
    const A = Array(Number(u8, .{ .max = 5 }), .{ .min = 4, .@"test" = sorted });
    try expectMessages(A, &.{ 3, 9, 1 }, &.{
        .{ .path = "", .code = .{ .min_items = 4 } },
        .{ .path = "[1]", .code = .{ .max = .{ .int = 5 } } },
        .{ .path = "", .code = .{ .custom = "must be sorted" } },
    });
}

test "not nullable by default; optional or nullable accepts a Zig null" {
    try expectMessages(Array(Number(u8, .{}), .{}), null, &.{.{ .path = "", .code = .null_value }});
    try expectMessages(Array(Number(u8, .{}), .{ .nullable = true, .min = 1 }), null, &.{});
    try expectMessages(Array(Number(u8, .{}), .{ .required = false, .min = 1 }), null, &.{});
}

test "optional items may be null, required items may not" {
    try expectMessages(Array(Number(u8, .{ .required = false, .min = 5 }), .{}), &.{ null, 7, 1 }, &.{
        .{ .path = "[2]", .code = .{ .min = .{ .int = 5 } } },
    });
}

test "nested arrays get nested indices" {
    const Grid = Array(Array(Number(u8, .{ .max = 1 }), .{}), .{});
    try expectMessages(Grid, &.{ &.{ 0, 1 }, &.{ 1, 2 } }, &.{.{ .path = "[1][1]", .code = .{ .max = .{ .int = 1 } } }});
}

test "fromValue uses the given path" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    const user = Path.root.field("user");
    const tags = user.field("tags");
    _ = try Array(String(.{ .min = 1 }), .{}).fromValue(arena.allocator(), &.{ "a", "" }, &tags, &diag);
    try tst.expectIssues(diag.issues(), &.{.{ .path = "user.tags[1]", .code = .{ .min_length = 1 } }});
}

test "fromJson converts every item" {
    try expectJson(Array(Number(u8, .{}), .{}), "[]", &.{}, &.{});
    try expectJson(Array(Number(u8, .{}), .{}), "[1, 2, 3]", &.{ 1, 2, 3 }, &.{});
    try expectJson(Array(String(.{}), .{}), "[\"a\", \"b\"]", &.{ "a", "b" }, &.{});
    try expectJson(Array(Array(Number(u8, .{}), .{}), .{}), "[[1], [], [2, 3]]", &.{ &.{1}, &.{}, &.{ 2, 3 } }, &.{});
}

test "fromJson reports non-arrays" {
    const A = Array(Number(u8, .{}), .{});
    try expectJson(A, "1", null, &.{.{ .path = "", .code = .not_array }});
    try expectJson(A, "\"[1]\"", null, &.{.{ .path = "", .code = .not_array }});
    try expectJson(A, "{}", null, &.{.{ .path = "", .code = .not_array }});
}

test "fromJson reports every bad item" {
    try expectJson(Array(Number(u8, .{ .min = 2 }), .{ .max = 3 }), "[1, \"x\", 300, null]", null, &.{
        .{ .path = "", .code = .{ .max_items = 3 } },
        .{ .path = "[0]", .code = .{ .min = .{ .int = 2 } } },
        .{ .path = "[1]", .code = .not_number },
        .{ .path = "[2]", .code = .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } } },
        .{ .path = "[3]", .code = .null_value },
    });
}

test "fromJson allows null only for nullable items" {
    try expectJson(Array(Number(u8, .{ .nullable = true }), .{}), "[1, null, 3]", &.{ 1, null, 3 }, &.{});
    try expectJson(Array(Number(u8, .{ .required = false }), .{}), "[1, null]", null, &.{.{ .path = "[1]", .code = .null_value }});
}

test "fromJson runs the custom test only when every item converted" {
    const A = Array(Number(u8, .{}), .{ .@"test" = sorted });
    try expectJson(A, "[1, 2]", &.{ 1, 2 }, &.{});
    try expectJson(A, "[2, 1]", &.{ 2, 1 }, &.{.{ .path = "", .code = .{ .custom = "must be sorted" } }});
    try expectJson(A, "[2, \"x\"]", null, &.{.{ .path = "[1]", .code = .not_number }});
}

test "validate returns a copy of the items" {
    var source = [_]u8{ 1, 2, 3 };
    const result_owned = try validator.validate(Array(Number(u8, .{}), .{}), testing.allocator, &source);
    defer result_owned.deinit();
    const result = result_owned.result;
    source[0] = 99;
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, result.ok);
}

test "validate accepts arrays, slices and tuples" {
    const A = Array(Number(u16, .{}), .{});
    const array: [2]u16 = .{ 1, 2 };
    const slice: []const u16 = &array;
    inline for (.{ array, &array, slice, .{ 1, 2 }, &.{ 1, 2 } }) |input| {
        const result_owned = try validator.validate(A, testing.allocator, input);
        defer result_owned.deinit();
        const result = result_owned.result;
        try testing.expectEqualSlices(u16, &.{ 1, 2 }, result.ok);
    }
}

test "validate converts items of a different type" {
    const result_owned = try validator.validate(Array(Number(u16, .{}), .{}), testing.allocator, [_]u8{ 1, 2 });
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expectEqualSlices(u16, &.{ 1, 2 }, result.ok);
}

test "parseJson on a bare array" {
    const result_owned = try validator.parseJson(Array(Number(u8, .{}), .{ .min = 1 }), testing.allocator, "[1, 2]");
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expectEqualSlices(u8, &.{ 1, 2 }, result.ok);
}

test "out of memory does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var diag = try validator.validate(Array(Number(u8, .{ .min = 10 }), .{ .min = 5 }), allocator, &.{ 1, 20, 3 });
            diag.deinit();
        }
    }.run, .{});
}
