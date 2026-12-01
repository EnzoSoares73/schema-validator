const std = @import("std");
const sv = @import("schema_validator");

const Schema = sv.Schema;
const Number = sv.Number;
const String = sv.String;
const Array = sv.Array;
const Boolean = sv.Boolean;
const Ref = sv.Ref;

fn noSpaces(value: []const u8) ?[]const u8 {
    return if (std.mem.indexOfScalar(u8, value, ' ') == null) null else "must not contain spaces";
}

fn unique(tags: []const []const u8) ?[]const u8 {
    for (tags, 0..) |a, i| {
        for (tags[i + 1 ..]) |b| if (std.mem.eql(u8, a, b)) return "must not contain duplicates";
    }
    return null;
}

const Address = Schema(.{
    .street = String(.{ .min = 1 }),
    .number = Number(u32, .{ .min = 1 }),
    .zip = String(.{ .min = 5, .max = 9, .required = false }),
}, .{});

const User = Schema(.{
    .username = String(.{ .min = 3, .max = 20, .@"test" = noSpaces }),
    .age = Number(u8, .{ .min = 18 }),
    .score = Number(f32, .{ .min = 0, .max = 1 }),
    .nickname = String(.{ .required = false, .nullable = true, .min = 2 }),
    .manager_id = Number(u32, .{ .nullable = true }),
    .accepted_terms = Boolean(.{ .equals = true }),
    .newsletter = Boolean(.{ .required = false }),
    .tags = Array(String(.{ .min = 1 }), .{ .max = 5, .@"test" = unique }),
    .addresses = Array(Address, .{ .min = 1 }),
    .billing = Schema(Address, .{ .required = false, .nullable = true }),
}, .{});

fn category() type {
    return Category;
}

const Category = Schema(.{
    .name = String(.{ .min = 1 }),
    .children = Array(Ref(category, .{ .max_depth = 8 }), .{}),
}, .{});

const valid_json =
    \\{
    \\  "username": "ana_silva",
    \\  "age": 30,
    \\  "score": 0.85,
    \\  "nickname": null,
    \\  "manager_id": null,
    \\  "accepted_terms": true,
    \\  "newsletter": false,
    \\  "tags": ["admin", "early-adopter"],
    \\  "addresses": [
    \\    {"street": "Main St", "number": 10, "zip": "12345"},
    \\    {"street": "Side St", "number": 2}
    \\  ]
    \\}
;

const invalid_json =
    \\{
    \\  "username": "a b",
    \\  "age": 300,
    \\  "score": "high",
    \\  "nickname": "A",
    \\  "accepted_terms": false,
    \\  "newsletter": "yes",
    \\  "tags": ["admin", "", "admin"],
    \\  "addresses": [
    \\    {"street": "Main St", "number": 0, "zip": null},
    \\    {"number": 2.5, "zip": "1"},
    \\    "home"
    \\  ],
    \\  "billing": {"street": "Bill St"},
    \\  "unknown": "ignored"
    \\}
;

pub fn main() !void {
    var gpa: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    std.debug.print("== 1. parseJson with valid input ==\n", .{});
    {
        var result = try User.parseJson(allocator, valid_json);
        defer result.deinit();
        try report(allocator, &result);
    }

    std.debug.print("\n== 2. parseJson with invalid input ==\n", .{});
    {
        var result = try User.parseJson(allocator, invalid_json);
        defer result.deinit();
        try report(allocator, &result);
    }

    std.debug.print("\n== 3. parseJson with malformed JSON ==\n", .{});
    {
        var result = try User.parseJson(allocator, "{\"username\": ");
        defer result.deinit();
        try report(allocator, &result);
    }

    std.debug.print("\n== 4. validate a Zig value ==\n", .{});
    {
        var result = try User.validate(allocator, .{
            .username = "carla",
            .age = 42,
            .manager_id = 7,
            .accepted_terms = true,
            .score = 0.5,
            .tags = .{"staff"},
            .addresses = .{.{ .street = "Main St", .number = 10 }},
            .billing = .{ .street = "Bill St", .number = 1 },
        });
        defer result.deinit();
        try report(allocator, &result);
    }

    std.debug.print("\n== 5. validate an invalid Zig value ==\n", .{});
    {
        var result = try User.validate(allocator, .{
            .username = "bob",
            .age = 300,
            .manager_id = null,
            .accepted_terms = false,
            .score = 0.5,
            .tags = .{ "x", "x" },
            .addresses = .{
                .{ .street = "Main St", .number = 10 },
                .{ .street = "", .number = 1.5, .zip = "123" },
            },
        });
        defer result.deinit();
        try report(allocator, &result);
    }

    std.debug.print("\n== 6. recursive schema ==\n", .{});
    {
        var result = try Category.parseJson(allocator,
            \\{"name": "root", "children": [
            \\  {"name": "books", "children": [{"name": "fiction", "children": []}]},
            \\  {"name": "music", "children": []}
            \\]}
        );
        defer result.deinit();
        printCategory(result.value.?, 0);
    }
    {
        var result = try Category.parseJson(allocator,
            \\{"name": "root", "children": [{"name": "", "children": [{"name": "x", "children": "none"}]}]}
        );
        defer result.deinit();
        for (result.issues()) |issue| std.debug.print("  {s}: {s}\n", .{ issue.path, issue.message });
    }
}

fn printCategory(category_value: Category.Type, depth: usize) void {
    for (0..depth) |_| std.debug.print("  ", .{});
    std.debug.print("- {s}\n", .{category_value.name});
    for (category_value.children) |child| printCategory(child.value.*, depth + 1);
}

fn report(allocator: std.mem.Allocator, result: *const sv.Result(User.Type)) !void {
    const user = result.value orelse {
        std.debug.print("{d} issue(s):\n", .{result.issues().len});
        for (result.issues()) |issue| {
            const path = if (issue.path.len == 0) "(root)" else issue.path;
            std.debug.print("  {s}: {s}\n", .{ path, issue.message });
        }
        return;
    };

    std.debug.print("valid: {s}, {d} years old, score {d}\n", .{ user.username, user.age, user.score });
    std.debug.print("nickname: {s}\n", .{user.nickname orelse "(none)"});
    std.debug.print("newsletter: {s}\n", .{if (user.newsletter) |n| (if (n) "yes" else "no") else "(not answered)"});
    if (user.manager_id) |id| std.debug.print("manager: #{d}\n", .{id}) else std.debug.print("manager: (none)\n", .{});
    if (user.billing) |b| std.debug.print("billing: {s} {d}\n", .{ b.street, b.number }) else std.debug.print("billing: (none)\n", .{});
    for (user.tags) |tag| std.debug.print("tag: {s}\n", .{tag});
    for (user.addresses, 0..) |address, i| {
        std.debug.print("address[{d}]: {s} {d}, zip {s}\n", .{ i, address.street, address.number, address.zip orelse "(none)" });
    }

    const json = try std.json.Stringify.valueAlloc(allocator, user, .{ .emit_null_optional_fields = false });
    defer allocator.free(json);
    std.debug.print("as JSON: {s}\n", .{json});
}
