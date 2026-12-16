//! Schemas built from plain structs.

const std = @import("std");
const schema = @import("schema.zig");
const SchemaConfig = schema.SchemaConfig;
const Number = @import("validators/number.zig").Number;
const String = @import("validators/string.zig").String;
const Boolean = @import("validators/boolean.zig").Boolean;
const Enum = @import("validators/enum.zig").Enum;
const Array = @import("validators/array.zig").Array;

/// A schema with the fields of the struct `T`, whose `Type` is `T` itself. Numbers, `bool`,
/// `[]const u8` (a string), enums, structs, slices of those and optionals are supported.
///
/// A missing field gets its default value. Without one it is an issue, except for optional
/// fields, which become null.
pub fn Derive(comptime T: type, comptime config: SchemaConfig) type {
    @setEvalBranchQuota(100_000);
    const info = switch (@typeInfo(T)) {
        .@"struct" => |info| info,
        else => @compileError("Derive expects a struct type, got " ++ @typeName(T)),
    };
    if (info.is_tuple) @compileError("Derive expects a struct with named fields, got the tuple " ++ @typeName(T));
    checkRecursion(T, &.{});

    var types: [info.field_names.len]type = undefined;
    var attrs: [info.field_names.len]std.builtin.Type.Struct.FieldAttributes = undefined;
    for (info.field_names, info.field_types, info.field_attrs, 0..) |name, F, field_attrs, i| {
        const where = "field '" ++ name ++ "' of " ++ @typeName(T);
        if (field_attrs.@"comptime") @compileError(where ++ " is comptime, so it cannot be parsed");
        const V = ValidatorOf(F, where);
        types[i] = type;
        attrs[i] = .{ .@"comptime" = true, .default_value_ptr = &V };
    }
    const Definition = @Struct(.auto, null, info.field_names, &types, &attrs);
    return schema.Object(Definition{}, config, T);
}

fn ValidatorOf(comptime F: type, comptime where: []const u8) type {
    const optional = @typeInfo(F) == .optional;
    const X = if (optional) @typeInfo(F).optional.child else F;
    const required = !optional;
    const nullable = optional;
    return switch (@typeInfo(X)) {
        .int, .float => Number(X, .{ .required = required, .nullable = nullable }),
        .bool => Boolean(.{ .required = required, .nullable = nullable }),
        .@"enum" => Enum(X, .{ .required = required, .nullable = nullable }),
        .@"struct" => Derive(X, .{ .required = required, .nullable = nullable }),
        .pointer => if (X == []const u8)
            String(.{ .required = required, .nullable = nullable })
        else if (SliceItem(X)) |Item|
            Array(ValidatorOf(Item, "an item of " ++ where), .{ .required = required, .nullable = nullable })
        else
            unsupported(F, where),
        else => unsupported(F, where),
    };
}

/// The `Item` of a `[]const Item`, or null.
fn SliceItem(comptime P: type) ?type {
    const child = @typeInfo(P).pointer.child;
    return if (P == []const child) child else null;
}

fn unsupported(comptime F: type, comptime where: []const u8) noreturn {
    @compileError(where ++ " has the type " ++ @typeName(F) ++ ", which Derive does not support; " ++
        "use numbers, bool, []const u8, enums, structs, []const slices of those or optionals, or write a Schema");
}

/// Reports a struct that contains itself, which would otherwise derive schemas without end.
fn checkRecursion(comptime T: type, comptime parents: []const type) void {
    switch (@typeInfo(T)) {
        .optional => |o| checkRecursion(o.child, parents),
        .pointer => |p| checkRecursion(p.child, parents),
        .@"struct" => |s| {
            for (parents) |P| {
                if (P == T) @compileError("Derive does not support structs that contain themselves, like " ++ @typeName(T) ++ "; write a Schema with Ref");
            }
            for (s.field_types) |F| checkRecursion(F, parents ++ &[_]type{T});
        },
        else => {},
    }
}

const testing = std.testing;
const tst = @import("testing.zig");
const Schema = schema.Schema;

const Role = enum { admin, member };
const Address = struct { street: []const u8, number: u32 = 1 };
const User = struct {
    id: u32,
    name: []const u8,
    role: Role = .member,
    score: ?f64,
    nickname: ?[]const u8 = "none",
    tags: []const []const u8 = &.{},
    home: ?Address = null,
    addresses: []const Address = &.{},
    active: bool = true,
};
const UserSchema = Derive(User, .{});

test "a derived schema parses JSON into the struct itself" {
    try testing.expect(UserSchema.Type == User);
    const owned = try UserSchema.parseJson(testing.allocator,
        \\{"id": 7, "name": "Ana", "role": "admin", "score": 1.5, "nickname": "an", "tags": ["a", "b"],
        \\ "home": {"street": "Main", "number": 3}, "addresses": [{"street": "Side"}], "active": false}
    );
    defer owned.deinit();
    try testing.expectEqualDeep(User{
        .id = 7,
        .name = "Ana",
        .role = .admin,
        .score = 1.5,
        .nickname = "an",
        .tags = &.{ "a", "b" },
        .home = .{ .street = "Main", .number = 3 },
        .addresses = &.{.{ .street = "Side", .number = 1 }},
        .active = false,
    }, owned.result.ok);
}

test "missing fields get their defaults, and optional ones null" {
    const owned = try UserSchema.parseJson(testing.allocator, "{\"id\": 7, \"name\": \"Ana\"}");
    defer owned.deinit();
    try testing.expectEqualDeep(User{ .id = 7, .name = "Ana", .score = null }, owned.result.ok);
}

test "null is a value for optional fields only, whatever their default" {
    const ok = try UserSchema.parseJson(testing.allocator, "{\"id\": 7, \"name\": \"Ana\", \"nickname\": null}");
    defer ok.deinit();
    try testing.expectEqual(null, ok.result.ok.nickname);

    const failed = try UserSchema.parseJson(testing.allocator, "{\"id\": 7, \"name\": \"Ana\", \"active\": null}");
    defer failed.deinit();
    try tst.expectIssues(failed.result.issues(), &.{.{ .path = "active", .code = .null_value }});
}

test "every issue is reported at its path" {
    const owned = try UserSchema.parseJson(testing.allocator, "{\"id\": -1, \"role\": \"root\", \"addresses\": [{}]}");
    defer owned.deinit();
    try tst.expectIssues(owned.result.issues(), &.{
        .{ .path = "id", .code = .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = std.math.maxInt(u32) } } } },
        .{ .path = "name", .code = .required },
        .{ .path = "role", .code = .{ .one_of = &.{ "admin", "member" } } },
        .{ .path = "addresses[0].street", .code = .required },
    });
}

test "a derived schema parses fields" {
    const Search = struct { q: []const u8, page: u32 = 1, sort: enum { asc, desc } = .asc, limit: ?u8, tags: []const u16 = &.{} };
    const Field = struct { name: []const u8, value: []const u8 };
    const S = Derive(Search, .{});

    const owned = try S.parseFields(testing.allocator, &[_]Field{
        .{ .name = "q", .value = "zig" },
        .{ .name = "sort", .value = "desc" },
        .{ .name = "tags", .value = "1" },
        .{ .name = "tags", .value = "2" },
    });
    defer owned.deinit();
    try testing.expectEqualDeep(Search{ .q = "zig", .sort = .desc, .limit = null, .tags = &.{ 1, 2 } }, owned.result.ok);

    const failed = try S.parseFields(testing.allocator, &[_]Field{
        .{ .name = "page", .value = "1" },
        .{ .name = "page", .value = "2" },
    });
    defer failed.deinit();
    try tst.expectIssues(failed.result.issues(), &.{
        .{ .path = "q", .code = .required },
        .{ .path = "page", .code = .repeated },
    });
}

test "a derived schema validates and writes values of the struct" {
    const user: User = .{ .id = 7, .name = "Ana", .score = null, .home = .{ .street = "Main" } };
    const owned = try UserSchema.validate(testing.allocator, user);
    defer owned.deinit();
    try testing.expectEqualDeep(user, owned.result.ok);

    const json = try UserSchema.stringifyAlloc(testing.allocator, user, .{ .emit_null_optional_fields = false });
    defer testing.allocator.free(json);
    try testing.expectEqualStrings(
        \\{"id":7,"name":"Ana","role":"member","nickname":"none","tags":[],"home":{"street":"Main","number":1},"addresses":[],"active":true}
    , json);
}

test "validating a literal fills in the defaults" {
    const owned = try Derive(Address, .{}).validate(testing.allocator, .{ .street = "Main" });
    defer owned.deinit();
    try testing.expectEqualDeep(Address{ .street = "Main", .number = 1 }, owned.result.ok);
}

test "derived and written schemas mix, and Schema reconfigures a derived one" {
    const Order = Schema(.{
        .quantity = Number(u8, .{ .min = 1 }),
        .to = Derive(Address, .{}),
        .from = Schema(Derive(Address, .{}), .{ .required = false }),
    }, .{});
    try testing.expect(@FieldType(Order.Type, "to") == Address);
    try testing.expect(@FieldType(Order.Type, "from") == ?Address);

    const owned = try Order.parseJson(testing.allocator, "{\"quantity\": 2, \"to\": {\"street\": \"Main\"}}");
    defer owned.deinit();
    try testing.expectEqualDeep(Order.Type{ .quantity = 2, .to = .{ .street = "Main" } }, owned.result.ok);
}

test "slices of optionals take null items" {
    const owned = try Derive(struct { xs: []const ?u8 }, .{}).parseJson(testing.allocator, "{\"xs\": [1, null]}");
    defer owned.deinit();
    try testing.expectEqualSlices(?u8, &.{ 1, null }, owned.result.ok.xs);
}

fn WideStruct(comptime field_count: usize) type {
    @setEvalBranchQuota(100_000);
    var names: [field_count][:0]const u8 = undefined;
    for (&names, 0..) |*name, i| name.* = std.fmt.comptimePrint("a_field_{d}", .{i});
    const attrs: std.builtin.Type.Struct.FieldAttributes = .{ .default_value_ptr = &@as(u32, 5) };
    return @Struct(.auto, null, &names, &@splat(u32), &@splat(attrs));
}

test "structs with many fields can be derived" {
    const Wide = Derive(WideStruct(200), .{});
    const owned = try Wide.parseJson(testing.allocator, "{\"a_field_199\": 7}");
    defer owned.deinit();
    try testing.expectEqual(@as(u32, 5), owned.result.ok.a_field_0);
    try testing.expectEqual(@as(u32, 7), owned.result.ok.a_field_199);

    const fields = try Wide.parseFields(testing.allocator, &[_]struct { name: []const u8, value: []const u8 }{.{ .name = "a_field_1", .value = "8" }});
    defer fields.deinit();
    try testing.expectEqual(@as(u32, 8), fields.result.ok.a_field_1);

    const validated = try Wide.validate(testing.allocator, owned.result.ok);
    defer validated.deinit();
    const json = try Wide.stringifyAlloc(testing.allocator, validated.result.ok, .{});
    defer testing.allocator.free(json);
    try testing.expect(std.mem.endsWith(u8, json, "\"a_field_199\":7}"));

    // A schema written out, whose `Type` is generated.
    const Written = Schema(Wide.schema_fields, .{});
    const written = try Written.parseJson(testing.allocator, json);
    defer written.deinit();
    try testing.expectEqual(@as(u32, 7), written.result.ok.a_field_199);
}
