//! Schemas built from plain structs and tagged unions.

const std = @import("std");
const schema = @import("schema.zig");
const SchemaConfig = schema.SchemaConfig;
const Number = @import("validators/number.zig").Number;
const String = @import("validators/string.zig").String;
const Boolean = @import("validators/boolean.zig").Boolean;
const Enum = @import("validators/enum.zig").Enum;
const Array = @import("validators/array.zig").Array;
const unions = @import("validators/union.zig");
const diagnostics = @import("diagnostics.zig");

pub fn DeriveConfig(comptime T: type) type {
    return if (@typeInfo(T) == .@"union") unions.UnionConfig else SchemaConfig;
}

/// A schema with the fields of the struct `T`, whose `Type` is `T` itself. Numbers, `bool`,
/// `[]const u8` (a string), enums, structs, tagged unions, slices of those and optionals are supported.
/// A tagged union gives a `Union` instead, whose `Type` is `T` too.
///
/// A missing field gets its default value. Without one it is an issue, except for optional
/// fields, which become null.
pub fn Derive(comptime T: type, comptime config: DeriveConfig(T)) type {
    @setEvalBranchQuota(100_000);
    if (@typeInfo(T) == .@"union") return DeriveUnion(T, config);
    const info = switch (@typeInfo(T)) {
        .@"struct" => |info| info,
        else => @compileError("Derive expects a struct or union(enum) type, got " ++ @typeName(T)),
    };
    if (info.is_tuple) @compileError("Derive expects a struct with named fields, got the tuple " ++ @typeName(T));
    checkRecursion(T, &.{});

    var validators: [info.field_names.len]type = undefined;
    for (info.field_names, info.field_types, info.field_attrs, 0..) |name, F, field_attrs, i| {
        const where = "field '" ++ name ++ "' of " ++ @typeName(T);
        if (field_attrs.@"comptime") @compileError(where ++ " is comptime, so it cannot be parsed");
        validators[i] = ValidatorOf(F, where);
    }
    return schema.Object(Definition(info.field_names, validators){}, config, T);
}

fn DeriveUnion(comptime T: type, comptime given: unions.UnionConfig) type {
    const info = @typeInfo(T).@"union";
    if (info.tag_type == null) @compileError("Derive expects a tagged union, declared with union(enum), got " ++ @typeName(T));
    checkRecursion(T, &.{});

    var config = given;
    if (config.tag == null and @hasDecl(T, "schema_tag")) config.tag = T.schema_tag;

    var validators: [info.field_names.len]type = undefined;
    for (info.field_names, info.field_types, 0..) |name, F, i| {
        const where = "variant '" ++ name ++ "' of " ++ @typeName(T);
        if (@typeInfo(F) == .optional) @compileError(where ++ " is optional; make the field that holds the union optional instead");
        if (F == void and config.tag == null) @compileError(where ++ " has no payload, so only a tag can select it; pass `tag` or declare `pub const schema_tag` in the union");
        validators[i] = if (F == void) Empty else ValidatorOf(F, where);
    }
    return unions.Variants(Definition(info.field_names, validators){}, config, T);
}

// A variant without a payload: an object with nothing but the tag.
const Empty = struct {
    pub const Type = void;
    pub const schema_fields = .{};

    pub fn fromValue(_: std.mem.Allocator, _: void, _: *const diagnostics.Path, _: *diagnostics.Diagnostics) diagnostics.Error!?void {
        return {};
    }

    pub fn fromJson(_: std.mem.Allocator, _: std.json.Value, _: *const diagnostics.Path, _: *diagnostics.Diagnostics) diagnostics.Error!?void {
        return {};
    }

    pub fn writeJsonFields(_: void, _: *std.json.Stringify) std.json.Stringify.Error!void {}
};

// A struct whose comptime fields hold the validators, like the literal passed to `Schema`.
fn Definition(comptime names: []const [:0]const u8, comptime validators: [names.len]type) type {
    var attrs: [names.len]std.builtin.Type.Struct.FieldAttributes = undefined;
    for (validators, &attrs) |V, *attr| attr.* = .{ .@"comptime" = true, .default_value_ptr = &V };
    return @Struct(.auto, null, names, &@splat(type), &attrs);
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
        .@"struct", .@"union" => Derive(X, .{ .required = required, .nullable = nullable }),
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
        "use numbers, bool, []const u8, enums, structs, tagged unions, []const slices of those or optionals, or write a Schema");
}

/// Reports a type that contains itself, which would otherwise derive schemas without end.
fn checkRecursion(comptime T: type, comptime parents: []const type) void {
    switch (@typeInfo(T)) {
        .optional => |o| checkRecursion(o.child, parents),
        .pointer => |p| checkRecursion(p.child, parents),
        inline .@"struct", .@"union" => |s| {
            for (parents) |P| {
                if (P == T) @compileError("Derive does not support types that contain themselves, like " ++ @typeName(T) ++ "; write a Schema with Ref");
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

const Pix = struct { key: []const u8, retries: u8 = 3 };
const Payment = union(enum) { cash, card: struct { number: []const u8 }, pix: Pix };
const PaymentUnion = Derive(Payment, .{ .tag = "type" });
const validator = @import("validator.zig");

test "a tagged union derives a Union that parses into it" {
    try testing.expect(PaymentUnion.Type == Payment);
    const owned = try validator.parseJson(Array(PaymentUnion, .{}), testing.allocator,
        \\[{"type": "cash"}, {"type": "card", "number": "4111"}, {"type": "pix", "key": "abc"}]
    );
    defer owned.deinit();
    const expected: []const Payment = &.{ .cash, .{ .card = .{ .number = "4111" } }, .{ .pix = .{ .key = "abc", .retries = 3 } } };
    try testing.expectEqualDeep(expected, owned.result.ok);

    const again = try validator.validate(Array(PaymentUnion, .{}), testing.allocator, expected);
    defer again.deinit();
    const json = try validator.stringifyAlloc(Array(PaymentUnion, .{}), testing.allocator, again.result.ok, .{});
    defer testing.allocator.free(json);
    try testing.expectEqualStrings(
        \\[{"type":"cash"},{"type":"card","number":"4111"},{"type":"pix","key":"abc","retries":3}]
    , json);
}

test "a derived Union reports issues like a written one" {
    const V = Schema(.{ .payment = PaymentUnion }, .{});
    const owned = try V.parseJson(testing.allocator, "{\"payment\": {\"type\": \"pix\", \"retries\": \"x\"}}");
    defer owned.deinit();
    try tst.expectIssues(owned.result.issues(), &.{
        .{ .path = "payment.key", .code = .required },
        .{ .path = "payment.retries", .code = .not_number },
    });

    const unknown = try V.parseJson(testing.allocator, "{\"payment\": {\"type\": \"check\"}}");
    defer unknown.deinit();
    try tst.expectIssues(unknown.result.issues(), &.{.{ .path = "payment.type", .code = .{ .one_of = &.{ "cash", "card", "pix" } } }});
}

test "validate takes an enum literal for a variant without a payload" {
    inline for (.{ .cash, .{ .cash = {} }, @as(Payment, .cash) }) |input| {
        const owned = try validator.validate(PaymentUnion, testing.allocator, input);
        defer owned.deinit();
        try testing.expectEqual(Payment.cash, owned.result.ok);
    }
}

test "union fields of a derived struct are untagged" {
    const Id = union(enum) { number: u32, text: []const u8 };
    const Item = struct { id: Id, parent: ?Id, aliases: []const Id = &.{}, owner: Id = .{ .number = 1 } };
    const S = Derive(Item, .{});

    const owned = try S.parseJson(testing.allocator, "{\"id\": 7, \"aliases\": [\"a\", 8]}");
    defer owned.deinit();
    const expected: Item = .{ .id = .{ .number = 7 }, .parent = null, .aliases = &.{ .{ .text = "a" }, .{ .number = 8 } } };
    try testing.expectEqualDeep(expected, owned.result.ok);

    const json = try S.stringifyAlloc(testing.allocator, owned.result.ok, .{});
    defer testing.allocator.free(json);
    try testing.expectEqualStrings("{\"id\":7,\"parent\":null,\"aliases\":[\"a\",8],\"owner\":1}", json);

    const failed = try S.parseJson(testing.allocator, "{\"id\": true, \"parent\": -1}");
    defer failed.deinit();
    try tst.expectIssues(failed.result.issues(), &.{
        .{ .path = "id", .code = .no_match },
        .{ .path = "parent", .code = .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = std.math.maxInt(u32) } } } },
    });
}

test "a derived Union keeps the union's own tag type" {
    const Kind = enum(u8) { b = 9, a = 4 };
    const U = union(Kind) { b: Pix, a: Address };
    const V = Derive(U, .{ .tag = "kind", .required = false });
    try testing.expect(V.Tag == Kind);
    const owned = try Schema(.{ .u = V }, .{}).parseJson(testing.allocator, "{\"u\": {\"kind\": \"a\", \"street\": \"Main\"}}");
    defer owned.deinit();
    try testing.expectEqualDeep(U{ .a = .{ .street = "Main" } }, owned.result.ok.u.?);
}

const Shape = union(enum) {
    empty,
    circle: struct { radius: u32 },

    pub const schema_tag = "kind";
};

test "schema_tag tags a union at any depth of a derived struct" {
    const Drawing = struct { main: Shape, extra: ?Shape, layers: []const struct { shapes: []const Shape } = &.{} };
    const S = Derive(Drawing, .{});
    const json =
        \\{"main":{"kind":"circle","radius":2},"extra":{"kind":"empty"},"layers":[{"shapes":[{"kind":"empty"}]}]}
    ;
    const owned = try S.parseJson(testing.allocator, json);
    defer owned.deinit();
    try testing.expectEqualDeep(Drawing{
        .main = .{ .circle = .{ .radius = 2 } },
        .extra = .empty,
        .layers = &.{.{ .shapes = &.{.empty} }},
    }, owned.result.ok);

    const written = try S.stringifyAlloc(testing.allocator, owned.result.ok, .{});
    defer testing.allocator.free(written);
    try testing.expectEqualStrings(json, written);

    const failed = try S.parseJson(testing.allocator, "{\"main\": {\"radius\": 2}, \"extra\": {\"kind\": \"square\"}}");
    defer failed.deinit();
    try tst.expectIssues(failed.result.issues(), &.{
        .{ .path = "main.kind", .code = .required },
        .{ .path = "extra.kind", .code = .{ .one_of = &.{ "empty", "circle" } } },
    });
}

test "an explicit tag wins over schema_tag" {
    inline for (.{ Derive(Shape, .{}), Derive(Shape, .{ .tag = "type" }) }, .{ "kind", "type" }) |V, key| {
        const json = try validator.stringifyAlloc(V, testing.allocator, .empty, .{});
        defer testing.allocator.free(json);
        try testing.expectEqualStrings("{\"" ++ key ++ "\":\"empty\"}", json);
    }
}
