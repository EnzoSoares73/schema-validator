const std = @import("std");
const diagnostics = @import("../diagnostics.zig");
const validator = @import("../validator.zig");
const Result = @import("../result.zig").Result;
const LeakyResult = @import("../result.zig").LeakyResult;
const Diagnostics = diagnostics.Diagnostics;
const Path = diagnostics.Path;
const Error = diagnostics.Error;

pub const RefConfig = struct {
    required: bool = true,
    nullable: bool = false,
    max_depth: usize = 16,
};

pub fn Ref(comptime get: fn () type, comptime config: RefConfig) type {
    return struct {
        const Self = @This();
        pub const required = config.required;
        pub const nullable = config.nullable;
        pub const recursive = true;

        // Lazy declaration
        pub const Type = struct {
            value: *const Target().Type,

            pub fn jsonStringify(self: @This(), jw: anytype) !void {
                try jw.write(self.value.*);
            }
        };

        pub fn writeJson(value: Type, jw: *std.json.Stringify) std.json.Stringify.Error!void {
            return validator.writeJson(Target(), value.value.*, jw);
        }

        fn Target() type {
            const V = get();
            if (!validator.isValidator(V))
                @compileError("Ref target must be a validator type (a type with `Type` and `fromValue` declarations), got " ++ @typeName(V));
            return V;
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
            if (path.depth >= config.max_depth) {
                try diag.add(path, diagnostics.depth_message);
                return null;
            }
            const inner = if (@TypeOf(input) == Type) input.value.* else input;
            const deeper = path.deeper();
            const value = try Target().fromValue(arena, inner, &deeper, diag) orelse return null;
            return try box(arena, value);
        }

        pub fn fromJson(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?Type {
            if (path.depth >= config.max_depth) {
                try diag.add(path, diagnostics.depth_message);
                return null;
            }
            const deeper = path.deeper();
            const value = try Target().fromJson(arena, node, &deeper, diag) orelse return null;
            return try box(arena, value);
        }

        fn box(arena: std.mem.Allocator, value: Target().Type) Error!Type {
            const ptr = try arena.create(Target().Type);
            ptr.* = value;
            return .{ .value = ptr };
        }
    };
}

const testing = std.testing;
const Schema = @import("../schema.zig").Schema;
const String = @import("string.zig").String;
const Number = @import("number.zig").Number;
const Array = @import("array.zig").Array;

fn category() type {
    return Category;
}
const Category = Schema(.{
    .name = String(.{ .min = 1 }),
    .children = Array(Ref(category, .{}), .{}),
}, .{});

fn linkedNode() type {
    return LinkedNode;
}
const LinkedNode = Schema(.{
    .value = Number(u8, .{}),
    .next = Ref(linkedNode, .{ .required = false, .nullable = true }),
}, .{});

fn employee() type {
    return Employee;
}
fn department() type {
    return Department;
}
const Department = Schema(.{
    .title = String(.{ .min = 1 }),
    .staff = Array(Ref(employee, .{}), .{}),
}, .{});
const Employee = Schema(.{
    .name = String(.{ .min = 1 }),
    .leads = Ref(department, .{ .required = false }),
}, .{});

fn expectIssues(result: anytype, expected: []const diagnostics.Issue) !void {
    try testing.expectEqual(expected.len, result.issues().len);
    for (expected, result.issues()) |e, actual| {
        try testing.expectEqualStrings(e.path, actual.path);
        try testing.expectEqualStrings(e.message, actual.message);
    }
}

test "Type stays derived" {
    try testing.expectEqual([]const Ref(category, .{}).Type, @FieldType(Category.Type, "children"));
    try testing.expectEqual(*const Category.Type, @FieldType(Ref(category, .{}).Type, "value"));
    try testing.expectEqual(?Ref(linkedNode, .{ .required = false, .nullable = true }).Type, @FieldType(LinkedNode.Type, "next"));
}

test "parseJson builds a recursive value" {
    var result = try Category.parseJson(testing.allocator,
        \\{"name": "root", "children": [
        \\  {"name": "a", "children": [{"name": "a1", "children": []}]},
        \\  {"name": "b", "children": []}
        \\]}
    );
    defer result.deinit();
    const root = result.value.?;
    try testing.expectEqualStrings("root", root.name);
    try testing.expectEqual(@as(usize, 2), root.children.len);
    try testing.expectEqualStrings("a1", root.children[0].value.children[0].value.name);
    try testing.expectEqualStrings("b", root.children[1].value.name);
}

test "parseJson reports issues at every level" {
    var result = try Category.parseJson(testing.allocator,
        \\{"name": "root", "children": [
        \\  {"name": "", "children": [{"name": "", "children": 5}]},
        \\  "leaf"
        \\]}
    );
    defer result.deinit();
    try testing.expect(result.value == null);
    try expectIssues(&result, &.{
        .{ .path = "children[0].name", .message = "must be at least 1 character" },
        .{ .path = "children[0].children[0].name", .message = "must be at least 1 character" },
        .{ .path = "children[0].children[0].children", .message = diagnostics.array_message },
        .{ .path = "children[1]", .message = diagnostics.object_message },
    });
}

test "validate takes plain nested literals" {
    var result = try Category.validate(testing.allocator, .{
        .name = "root",
        .children = .{
            .{ .name = "a", .children = .{.{ .name = "", .children = .{} }} },
        },
    });
    defer result.deinit();
    try expectIssues(&result, &.{.{ .path = "children[0].children[0].name", .message = "must be at least 1 character" }});
}

test "a parsed value passes validate again" {
    var parsed = try Category.parseJson(testing.allocator,
        \\{"name": "root", "children": [{"name": "a", "children": [{"name": "a1", "children": []}]}]}
    );
    defer parsed.deinit();
    var again = try Category.validate(testing.allocator, parsed.value.?);
    defer again.deinit();
    try testing.expect(again.isValid());
    try testing.expectEqualStrings("a1", again.value.?.children[0].value.children[0].value.name);
}

test "direct recursion through an optional, nullable Ref" {
    var result = try LinkedNode.parseJson(testing.allocator,
        \\{"value": 1, "next": {"value": 2, "next": {"value": 3, "next": null}}}
    );
    defer result.deinit();
    const head = result.value.?;
    try testing.expectEqual(@as(u8, 2), head.next.?.value.value);
    try testing.expectEqual(@as(u8, 3), head.next.?.value.next.?.value.value);
    try testing.expect(head.next.?.value.next.?.value.next == null);

    var zig = try LinkedNode.validate(testing.allocator, .{ .value = 1, .next = .{ .value = 300 } });
    defer zig.deinit();
    try expectIssues(&zig, &.{.{ .path = "next.value", .message = "must be between 0 and 255" }});
}

test "Ref honours required and nullable" {
    const Strict = Schema(.{ .next = Ref(linkedNode, .{}) }, .{});
    var missing = try Strict.parseJson(testing.allocator, "{}");
    defer missing.deinit();
    try expectIssues(&missing, &.{.{ .path = "next", .message = diagnostics.required_message }});
    var nulled = try Strict.parseJson(testing.allocator,
        \\{"next": null}
    );
    defer nulled.deinit();
    try expectIssues(&nulled, &.{.{ .path = "next", .message = diagnostics.null_message }});
}

test "mutual recursion" {
    var result = try Department.parseJson(testing.allocator,
        \\{"title": "Eng", "staff": [
        \\  {"name": "Ana", "leads": {"title": "Platform", "staff": [{"name": ""}]}},
        \\  {"name": "Bob"}
        \\]}
    );
    defer result.deinit();
    try expectIssues(&result, &.{.{ .path = "staff[0].leads.staff[0].name", .message = "must be at least 1 character" }});

    var ok = try Department.parseJson(testing.allocator,
        \\{"title": "Eng", "staff": [{"name": "Ana", "leads": {"title": "Platform", "staff": []}}]}
    );
    defer ok.deinit();
    try testing.expectEqualStrings("Platform", ok.value.?.staff[0].value.leads.?.value.title);
}

test "max_depth stops runaway nesting" {
    var ok = try ShallowNode.parseJson(testing.allocator,
        \\{"value": 1, "next": {"value": 2, "next": {"value": 3}}}
    );
    defer ok.deinit();
    try testing.expect(ok.isValid());

    var too_deep = try ShallowNode.parseJson(testing.allocator,
        \\{"value": 1, "next": {"value": 2, "next": {"value": 3, "next": {"value": 4}}}}
    );
    defer too_deep.deinit();
    try expectIssues(&too_deep, &.{.{ .path = "next.next.next", .message = diagnostics.depth_message }});
}

fn shallow() type {
    return ShallowNode;
}
const ShallowNode = Schema(.{
    .value = Number(u8, .{}),
    .next = Ref(shallow, .{ .required = false, .max_depth = 2 }),
}, .{});

test "default max_depth turns deep JSON into an issue, not a crash" {
    const levels = 1000;
    var json: std.ArrayList(u8) = .empty;
    defer json.deinit(testing.allocator);
    for (0..levels) |_| try json.appendSlice(testing.allocator, "{\"value\": 1, \"next\": ");
    try json.appendSlice(testing.allocator, "null");
    for (0..levels) |_| try json.append(testing.allocator, '}');

    var result = try LinkedNode.parseJson(testing.allocator, json.items);
    defer result.deinit();
    try testing.expectEqual(@as(usize, 1), result.issues().len);
    try testing.expectEqualStrings(diagnostics.depth_message, result.issues()[0].message);
    const allowed = (RefConfig{}).max_depth;
    try testing.expectEqual((allowed + 1) * "next.".len - 1, result.issues()[0].path.len);
}

test "JSON output skips the wrapper" {
    var parsed = try Category.parseJson(testing.allocator,
        \\{"name": "root", "children": [{"name": "a", "children": []}]}
    );
    defer parsed.deinit();
    const json = try std.json.Stringify.valueAlloc(testing.allocator, parsed.value.?, .{});
    defer testing.allocator.free(json);
    try testing.expectEqualStrings(
        \\{"name":"root","children":[{"name":"a","children":[]}]}
    , json);
}

test "out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var result = try Category.parseJson(allocator,
                \\{"name": "root", "children": [{"name": "", "children": [{"name": "x", "children": []}]}]}
            );
            result.deinit();
        }
    }.run, .{});
}

test "stringify writes recursive schemas through their refs" {
    const leaf: Category.Type = .{ .name = "leaf", .children = &.{} };
    const root: Category.Type = .{ .name = "root", .children = &.{.{ .value = &leaf }} };
    const json = try Category.stringifyAlloc(testing.allocator, root, .{});
    defer testing.allocator.free(json);
    try testing.expectEqualStrings(
        \\{"name":"root","children":[{"name":"leaf","children":[]}]}
    , json);
}
