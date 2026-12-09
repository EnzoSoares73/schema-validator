const std = @import("std");
const diagnostics = @import("../diagnostics.zig");
const validator = @import("../validator.zig");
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
            validator.assertValidator(V);
            return V;
        }

        pub fn fromValue(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            if (path.depth >= config.max_depth) {
                try diag.add(path, .too_deep);
                return null;
            }
            const inner = if (@TypeOf(input) == Type) input.value.* else input;
            const deeper = path.deeper();
            const value = try Target().fromValue(arena, inner, &deeper, diag) orelse return null;
            return try box(arena, value);
        }

        pub fn fromJson(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?Type {
            if (path.depth >= config.max_depth) {
                try diag.add(path, .too_deep);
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
const tst = @import("../testing.zig");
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

test "Type stays derived" {
    try testing.expectEqual([]const Ref(category, .{}).Type, @FieldType(Category.Type, "children"));
    try testing.expectEqual(*const Category.Type, @FieldType(Ref(category, .{}).Type, "value"));
    try testing.expectEqual(?Ref(linkedNode, .{ .required = false, .nullable = true }).Type, @FieldType(LinkedNode.Type, "next"));
}

test "parseJson builds a recursive value" {
    const result_owned = try validator.parseJson(Category, testing.allocator,
        \\{"name": "root", "children": [
        \\  {"name": "a", "children": [{"name": "a1", "children": []}]},
        \\  {"name": "b", "children": []}
        \\]}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    const root = result.ok;
    try testing.expectEqualStrings("root", root.name);
    try testing.expectEqual(@as(usize, 2), root.children.len);
    try testing.expectEqualStrings("a1", root.children[0].value.children[0].value.name);
    try testing.expectEqualStrings("b", root.children[1].value.name);
}

test "parseJson reports issues at every level" {
    const result_owned = try validator.parseJson(Category, testing.allocator,
        \\{"name": "root", "children": [
        \\  {"name": "", "children": [{"name": "", "children": 5}]},
        \\  "leaf"
        \\]}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expect(result == .invalid);
    try tst.expectIssues(result.issues(), &.{
        .{ .path = "children[0].name", .code = .{ .min_length = 1 } },
        .{ .path = "children[0].children[0].name", .code = .{ .min_length = 1 } },
        .{ .path = "children[0].children[0].children", .code = .not_array },
        .{ .path = "children[1]", .code = .not_object },
    });
}

test "validate takes plain nested literals" {
    const result_owned = try validator.validate(Category, testing.allocator, .{
        .name = "root",
        .children = .{
            .{ .name = "a", .children = .{.{ .name = "", .children = .{} }} },
        },
    });
    defer result_owned.deinit();
    const result = result_owned.result;
    try tst.expectIssues(result.issues(), &.{.{ .path = "children[0].children[0].name", .code = .{ .min_length = 1 } }});
}

test "a parsed value passes validate again" {
    const parsed_owned = try validator.parseJson(Category, testing.allocator,
        \\{"name": "root", "children": [{"name": "a", "children": [{"name": "a1", "children": []}]}]}
    );
    defer parsed_owned.deinit();
    const parsed = parsed_owned.result;
    const again_owned = try validator.validate(Category, testing.allocator, parsed.ok);
    defer again_owned.deinit();
    const again = again_owned.result;
    try testing.expect(again == .ok);
    try testing.expectEqualStrings("a1", again.ok.children[0].value.children[0].value.name);
}

test "direct recursion through an optional, nullable Ref" {
    const result_owned = try validator.parseJson(LinkedNode, testing.allocator,
        \\{"value": 1, "next": {"value": 2, "next": {"value": 3, "next": null}}}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    const head = result.ok;
    try testing.expectEqual(@as(u8, 2), head.next.?.value.value);
    try testing.expectEqual(@as(u8, 3), head.next.?.value.next.?.value.value);
    try testing.expect(head.next.?.value.next.?.value.next == null);

    const zig_owned = try validator.validate(LinkedNode, testing.allocator, .{ .value = 1, .next = .{ .value = 300 } });
    defer zig_owned.deinit();
    const zig = zig_owned.result;
    try tst.expectIssues(zig.issues(), &.{.{ .path = "next.value", .code = .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } } }});
}

test "Ref honours required and nullable" {
    const Strict = Schema(.{ .next = Ref(linkedNode, .{}) }, .{});
    const missing_owned = try validator.parseJson(Strict, testing.allocator, "{}");
    defer missing_owned.deinit();
    const missing = missing_owned.result;
    try tst.expectIssues(missing.issues(), &.{.{ .path = "next", .code = .required }});
    const nulled_owned = try validator.parseJson(Strict, testing.allocator,
        \\{"next": null}
    );
    defer nulled_owned.deinit();
    const nulled = nulled_owned.result;
    try tst.expectIssues(nulled.issues(), &.{.{ .path = "next", .code = .null_value }});
}

test "mutual recursion" {
    const result_owned = try validator.parseJson(Department, testing.allocator,
        \\{"title": "Eng", "staff": [
        \\  {"name": "Ana", "leads": {"title": "Platform", "staff": [{"name": ""}]}},
        \\  {"name": "Bob"}
        \\]}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    try tst.expectIssues(result.issues(), &.{.{ .path = "staff[0].leads.staff[0].name", .code = .{ .min_length = 1 } }});

    const ok_owned = try validator.parseJson(Department, testing.allocator,
        \\{"title": "Eng", "staff": [{"name": "Ana", "leads": {"title": "Platform", "staff": []}}]}
    );
    defer ok_owned.deinit();
    const ok = ok_owned.result;
    try testing.expectEqualStrings("Platform", ok.ok.staff[0].value.leads.?.value.title);
}

test "max_depth stops runaway nesting" {
    const ok_owned = try validator.parseJson(ShallowNode, testing.allocator,
        \\{"value": 1, "next": {"value": 2, "next": {"value": 3}}}
    );
    defer ok_owned.deinit();
    const ok = ok_owned.result;
    try testing.expect(ok == .ok);

    const too_deep_owned = try validator.parseJson(ShallowNode, testing.allocator,
        \\{"value": 1, "next": {"value": 2, "next": {"value": 3, "next": {"value": 4}}}}
    );
    defer too_deep_owned.deinit();
    const too_deep = too_deep_owned.result;
    try tst.expectIssues(too_deep.issues(), &.{.{ .path = "next.next.next", .code = .too_deep }});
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

    const result_owned = try validator.parseJson(LinkedNode, testing.allocator, json.items);
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expectEqual(@as(usize, 1), result.issues().len);
    try testing.expectEqualDeep(@as(diagnostics.Code, .too_deep), result.issues()[0].code);
    const allowed = (RefConfig{}).max_depth;
    try testing.expectEqual(allowed + 1, result.issues()[0].segments.len);
}

test "JSON output skips the wrapper" {
    const parsed_owned = try validator.parseJson(Category, testing.allocator,
        \\{"name": "root", "children": [{"name": "a", "children": []}]}
    );
    defer parsed_owned.deinit();
    const parsed = parsed_owned.result;
    const json = try std.json.Stringify.valueAlloc(testing.allocator, parsed.ok, .{});
    defer testing.allocator.free(json);
    try testing.expectEqualStrings(
        \\{"name":"root","children":[{"name":"a","children":[]}]}
    , json);
}

test "out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var result = try validator.parseJson(Category, allocator,
                \\{"name": "root", "children": [{"name": "", "children": [{"name": "x", "children": []}]}]}
            );
            result.deinit();
        }
    }.run, .{});
}

test "stringify writes recursive schemas through their refs" {
    const leaf: Category.Type = .{ .name = "leaf", .children = &.{} };
    const root: Category.Type = .{ .name = "root", .children = &.{.{ .value = &leaf }} };
    const json = try validator.stringifyAlloc(Category, testing.allocator, root, .{});
    defer testing.allocator.free(json);
    try testing.expectEqualStrings(
        \\{"name":"root","children":[{"name":"leaf","children":[]}]}
    , json);
}
