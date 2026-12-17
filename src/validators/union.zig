const std = @import("std");
const diagnostics = @import("../diagnostics.zig");
const validator = @import("../validator.zig");
const Enum = @import("enum.zig").Enum;
const Diagnostics = diagnostics.Diagnostics;
const Path = diagnostics.Path;
const Error = diagnostics.Error;

pub const UnionConfig = struct {
    required: bool = true,
    nullable: bool = false,
    tag: ?[]const u8 = null,
};

pub fn Union(comptime variants: anytype, comptime config: UnionConfig) type {
    return Variants(variants, config, null);
}

// `Source` is the union it was derived from, which it parses into; null generates one from `variants`.
pub fn Variants(comptime variants: anytype, comptime config: UnionConfig, comptime Source: ?type) type {
    @setEvalBranchQuota(100_000);
    const Shape = @TypeOf(variants);
    if (@typeInfo(Shape) != .@"struct" or @typeInfo(Shape).@"struct".is_tuple)
        @compileError("Union expects a struct literal with named variants, got " ++ @typeName(Shape));

    const names = @typeInfo(Shape).@"struct".field_names;
    if (names.len == 0) @compileError("Union expects at least one variant");
    inline for (names) |name| {
        const V = @field(variants, name);
        const where = "variant '" ++ name ++ "'";
        if (@TypeOf(V) != type or !validator.isValidator(V))
            @compileError(where ++ " must be a validator type (a type with `Type` and `fromValue` declarations)");
        if (!validator.isRequired(V) or validator.isNullable(V))
            @compileError(where ++ " must be required and not nullable; set `required` and `nullable` on the Union");
        if (config.tag) |tag_key| {
            if (!@hasDecl(V, "schema_fields"))
                @compileError(where ++ " must be a Schema or a Derive of a struct, as the tag is one of the object's keys");
            if (@hasField(@TypeOf(V.schema_fields), tag_key))
                @compileError(where ++ " has a field named '" ++ tag_key ++ "', which is the Union's tag");
        }
    }

    return struct {
        pub const required = config.required;
        pub const nullable = config.nullable;

        pub const Tag = std.meta.Tag(Type);

        pub const Type = Source orelse blk: {
            @setEvalBranchQuota(100_000);
            var types: [names.len]type = undefined;
            for (names, &types) |name, *T| T.* = @field(variants, name).Type;
            break :blk @Union(.auto, std.meta.FieldEnum(Shape), names, &types, &@splat(.{}));
        };

        const TagValidator = Enum(std.meta.FieldEnum(Shape), .{});

        pub fn fromValue(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            const Input = @TypeOf(input);
            if (Input == Type) {
                switch (input) {
                    inline else => |payload, tag| return variantFromValue(@tagName(tag), arena, payload, path, diag),
                }
            }
            switch (@typeInfo(Input)) {
                .enum_literal => return fromValue(arena, @as(Type, input), path, diag),
                .pointer => |p| if (p.size == .one) return fromValue(arena, input.*, path, diag),
                .@"struct" => |s| if (s.field_names.len == 1 and @hasField(Type, s.field_names[0])) {
                    const name = s.field_names[0];
                    return variantFromValue(name, arena, @field(input, name), path, diag);
                },
                else => {},
            }
            @compileError("a Union takes its `Type` or a literal with exactly one variant, like .{ ." ++ names[0] ++
                " = ... }, got " ++ @typeName(Input));
        }

        fn variantFromValue(comptime name: []const u8, arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            const value = try validator.fromValueSlot(@field(variants, name), arena, input, path, diag) orelse return null;
            return @unionInit(Type, name, value);
        }

        pub fn fromJson(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?Type {
            if (config.tag) |tag_key| return taggedFromJson(tag_key, arena, node, path, diag);
            return firstMatch(arena, node, path, diag);
        }

        fn firstMatch(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?Type {
            @setEvalBranchQuota(100_000);
            var candidates: usize = 0;
            var closest: Diagnostics = undefined;
            inline for (names) |name| {
                var attempt: Diagnostics = .init(arena);
                const value = try validator.fromJsonSlot(@field(variants, name), arena, node, path, &attempt);
                if (attempt.isValid()) if (value) |v| return @unionInit(Type, name, v);
                if (!isWrongType(attempt.issues(), path)) {
                    candidates += 1;
                    closest = attempt;
                }
            }
            if (candidates == 1) {
                try diag.list.appendSlice(diag.arena, closest.issues());
            } else {
                try diag.add(path, .no_match);
            }
            return null;
        }

        // Every issue is at `path` or below it, so one with as many segments is about the value itself.
        fn isWrongType(issues: []const diagnostics.Issue, path: *const Path) bool {
            var depth: usize = 0;
            var node = path;
            while (node.parent) |parent| : (node = parent) {
                if (node.segment != null) depth += 1;
            }
            for (issues) |issue| {
                if (issue.segments.len == depth) switch (issue.code) {
                    .not_object, .not_array, .not_string, .not_number, .not_boolean => return true,
                    else => {},
                };
            }
            return false;
        }

        fn taggedFromJson(comptime tag_key: []const u8, arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?Type {
            const object = switch (node) {
                .object => |o| o,
                else => {
                    try diag.add(path, .not_object);
                    return null;
                },
            };
            const tag_path = path.field(tag_key);
            const selected = try validator.fromJsonSlot(TagValidator, arena, object.get(tag_key), &tag_path, diag) orelse return null;
            switch (selected) {
                inline else => |tag| {
                    const name = @tagName(tag);
                    const value = try @field(variants, name).fromJson(arena, node, path, diag) orelse return null;
                    return @unionInit(Type, name, value);
                },
            }
        }

        pub fn writeJson(value: Type, jw: *std.json.Stringify) std.json.Stringify.Error!void {
            const tag_key = config.tag orelse switch (value) {
                inline else => |payload, tag| return validator.writeJson(@field(variants, @tagName(tag)), payload, jw),
            };
            try jw.beginObject();
            try jw.objectField(tag_key);
            switch (value) {
                inline else => |payload, tag| {
                    try jw.write(@tagName(tag));
                    try @field(variants, @tagName(tag)).writeJsonFields(payload, jw);
                },
            }
            try jw.endObject();
        }
    };
}

const testing = std.testing;
const tst = @import("../testing.zig");
const Schema = @import("../schema.zig").Schema;
const Derive = @import("../derive.zig").Derive;
const String = @import("string.zig").String;
const Number = @import("number.zig").Number;
const Array = @import("array.zig").Array;
const Boolean = @import("boolean.zig").Boolean;
const Ref = @import("ref.zig").Ref;

const Card = Schema(.{
    .number = String(.{ .min = 4 }),
    .note = String(.{ .required = false }),
}, .{});
const Pix = struct { key: []const u8, retries: u8 = 3 };
const variants_of_payment = .{ .card = Card, .pix = Derive(Pix, .{}) };
const Payment = Union(variants_of_payment, .{ .tag = "type" });
const Order = Schema(.{ .payment = Payment }, .{});

fn expectJsonIssues(comptime V: type, json: []const u8, expected: []const tst.Expected) !void {
    const owned = try validator.parseJson(V, testing.allocator, json);
    defer owned.deinit();
    try testing.expect(owned.result == .invalid);
    try tst.expectIssues(owned.result.issues(), expected);
}

test "Type is a tagged union of the variants' types" {
    try testing.expect(@FieldType(Payment.Type, "card") == Card.Type);
    try testing.expect(@FieldType(Payment.Type, "pix") == Pix);
    try testing.expect(std.meta.Tag(Payment.Type) == Payment.Tag);
}

test "the tag selects the variant, wherever it is in the object" {
    const card = try validator.parseJson(Payment, testing.allocator, "{\"type\": \"card\", \"number\": \"4111\"}");
    defer card.deinit();
    try testing.expectEqualDeep(Payment.Type{ .card = .{ .number = "4111" } }, card.result.ok);

    const pix = try validator.parseJson(Payment, testing.allocator, "{\"key\": \"abc\", \"type\": \"pix\"}");
    defer pix.deinit();
    try testing.expectEqualDeep(Payment.Type{ .pix = .{ .key = "abc", .retries = 3 } }, pix.result.ok);
}

test "only the selected variant reports issues" {
    try expectJsonIssues(Order, "{\"payment\": {\"type\": \"card\", \"number\": \"1\", \"note\": 5}}", &.{
        .{ .path = "payment.number", .code = .{ .min_length = 4 } },
        .{ .path = "payment.note", .code = .not_string },
    });
    try expectJsonIssues(Order, "{\"payment\": {\"type\": \"pix\"}}", &.{.{ .path = "payment.key", .code = .required }});
}

test "a bad tag is reported at its own path" {
    try expectJsonIssues(Order, "{\"payment\": {\"number\": \"4111\"}}", &.{.{ .path = "payment.type", .code = .required }});
    try expectJsonIssues(Order, "{\"payment\": {\"type\": null}}", &.{.{ .path = "payment.type", .code = .null_value }});
    try expectJsonIssues(Order, "{\"payment\": {\"type\": 0}}", &.{.{ .path = "payment.type", .code = .not_string }});
    try expectJsonIssues(Order, "{\"payment\": {\"type\": \"cash\"}}", &.{
        .{ .path = "payment.type", .code = .{ .one_of = &.{ "card", "pix" } } },
    });
    try expectJsonIssues(Order, "{\"payment\": \"card\"}", &.{.{ .path = "payment", .code = .not_object }});
}

test "required and nullable" {
    try expectJsonIssues(Order, "{}", &.{.{ .path = "payment", .code = .required }});
    try expectJsonIssues(Order, "{\"payment\": null}", &.{.{ .path = "payment", .code = .null_value }});

    const Loose = Schema(.{
        .a = Union(variants_of_payment, .{ .tag = "type", .required = false }),
        .b = Union(variants_of_payment, .{ .tag = "type", .nullable = true }),
    }, .{});
    const owned = try Loose.parseJson(testing.allocator, "{\"b\": null}");
    defer owned.deinit();
    try testing.expect(owned.result.ok.a == null);
    try testing.expect(owned.result.ok.b == null);
}

test "validate takes a literal with one variant, the union itself or a pointer" {
    const value: Payment.Type = .{ .card = .{ .number = "4111" } };
    inline for (.{ .{ .card = .{ .number = "4111" } }, value, &value }) |input| {
        const owned = try validator.validate(Payment, testing.allocator, input);
        defer owned.deinit();
        try testing.expectEqualDeep(value, owned.result.ok);
    }

    const failed = try Order.validate(testing.allocator, .{ .payment = .{ .card = .{ .number = "1" } } });
    defer failed.deinit();
    try tst.expectIssues(failed.result.issues(), &.{.{ .path = "payment.number", .code = .{ .min_length = 4 } }});
}

test "stringify writes the tag first, and the result parses back" {
    const order: Order.Type = .{ .payment = .{ .card = .{ .number = "4111" } } };
    const json = try Order.stringifyAlloc(testing.allocator, order, .{});
    defer testing.allocator.free(json);
    try testing.expectEqualStrings("{\"payment\":{\"type\":\"card\",\"number\":\"4111\",\"note\":null}}", json);

    const short = try Order.stringifyAlloc(testing.allocator, order, .{ .emit_null_optional_fields = false });
    defer testing.allocator.free(short);
    try testing.expectEqualStrings("{\"payment\":{\"type\":\"card\",\"number\":\"4111\"}}", short);

    const again = try Order.parseJson(testing.allocator, short);
    defer again.deinit();
    try testing.expectEqualDeep(order, again.result.ok);
}

fn expression() type {
    return Expression;
}
const Expression = Union(.{
    .literal = Schema(.{ .value = Number(i32, .{ .min = 0 }) }, .{}),
    .negate = Schema(.{ .operand = Ref(expression, .{}) }, .{}),
    .sum = Schema(.{ .terms = Array(Ref(expression, .{}), .{ .min = 1 }) }, .{}),
}, .{ .tag = "op" });

test "recursive unions through Ref" {
    const json =
        \\{"op":"sum","terms":[{"op":"literal","value":1},{"op":"negate","operand":{"op":"literal","value":2}}]}
    ;
    const owned = try validator.parseJson(Expression, testing.allocator, json);
    defer owned.deinit();
    const terms = owned.result.ok.sum.terms;
    try testing.expectEqual(@as(i32, 2), terms[1].value.negate.operand.value.literal.value);

    const again = try validator.validate(Expression, testing.allocator, owned.result.ok);
    defer again.deinit();
    const written = try validator.stringifyAlloc(Expression, testing.allocator, again.result.ok, .{});
    defer testing.allocator.free(written);
    try testing.expectEqualStrings(json, written);

    try expectJsonIssues(Expression, "{\"op\": \"sum\", \"terms\": [{\"op\": \"negate\", \"operand\": {\"op\": \"literal\", \"value\": -1}}]}", &.{
        .{ .path = "terms[0].operand.value", .code = .{ .min = .{ .int = 0 } } },
    });
}

test "a union with one variant" {
    const One = Union(.{ .card = Card }, .{ .tag = "type" });
    const owned = try validator.parseJson(One, testing.allocator, "{\"type\": \"card\", \"number\": \"4111\"}");
    defer owned.deinit();
    try testing.expectEqualStrings("4111", owned.result.ok.card.number);
}

test "out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            const owned = try validator.parseJson(Array(Payment, .{}), allocator,
                \\[{"type": "card", "number": "1"}, {"type": "cash"}, {"type": "pix", "key": "abc"}]
            );
            owned.deinit();
        }
    }.run, .{});
}

const Id = Union(.{ .number = Number(u8, .{ .max = 100 }), .text = String(.{ .min = 2 }) }, .{});

fn expectJson(comptime V: type, json: []const u8, expected: V.Type) !void {
    const owned = try validator.parseJson(V, testing.allocator, json);
    defer owned.deinit();
    try testing.expectEqualDeep(expected, owned.result.ok);
}

test "untagged: the JSON type selects the variant" {
    try expectJson(Id, "7", .{ .number = 7 });
    try expectJson(Id, "\"abc\"", .{ .text = "abc" });
}

test "untagged: the first variant that is valid wins" {
    const V = Union(.{ .small = Number(u8, .{}), .any = Number(i64, .{}), .never = Number(i64, .{}) }, .{});
    try expectJson(V, "7", .{ .small = 7 });
    try expectJson(V, "-7", .{ .any = -7 });
}

test "untagged: the only variant of the right type reports its issues" {
    const V = Schema(.{ .id = Id }, .{});
    try expectJsonIssues(V, "{\"id\": 101}", &.{.{ .path = "id", .code = .{ .max = .{ .int = 100 } } }});
    try expectJsonIssues(V, "{\"id\": 1.5}", &.{.{ .path = "id", .code = .not_integer }});
    try expectJsonIssues(V, "{\"id\": \"a\"}", &.{.{ .path = "id", .code = .{ .min_length = 2 } }});

    const Contact = Schema(.{ .to = Union(.{ .name = String(.{}), .card = Card, .ids = Array(Id, .{}) }, .{}) }, .{});
    try expectJsonIssues(Contact, "{\"to\": {\"number\": 5}}", &.{.{ .path = "to.number", .code = .not_string }});
    try expectJsonIssues(Contact, "{\"to\": [1, true, \"a\"]}", &.{
        .{ .path = "to[1]", .code = .no_match },
        .{ .path = "to[2]", .code = .{ .min_length = 2 } },
    });
}

test "untagged: no_match when no variant or several have the right type" {
    try expectJsonIssues(Schema(.{ .id = Id }, .{}), "{\"id\": true}", &.{.{ .path = "id", .code = .no_match }});
    const V = Union(.{ .card = Card, .pix = Derive(Pix, .{}) }, .{});
    try expectJsonIssues(V, "{}", &.{.{ .path = "", .code = .no_match }});
    try expectJson(V, "{\"key\": \"abc\"}", .{ .pix = .{ .key = "abc" } });
}

test "untagged: a variant that failed leaves no issues behind" {
    const owned = try validator.parseJson(Array(Id, .{}), testing.allocator, "[1, \"ab\", 2]");
    defer owned.deinit();
    try testing.expectEqualDeep(@as([]const Id.Type, &.{ .{ .number = 1 }, .{ .text = "ab" }, .{ .number = 2 } }), owned.result.ok);
}

test "untagged: required and nullable" {
    try expectJsonIssues(Id, "null", &.{.{ .path = "", .code = .null_value }});
    const V = Schema(.{
        .a = Union(.{ .flag = Boolean(.{}) }, .{ .required = false }),
        .b = Union(.{ .flag = Boolean(.{}) }, .{ .nullable = true }),
    }, .{});
    try expectJson(V, "{\"b\": null}", .{ .a = null, .b = null });
}

test "untagged: validate runs only the named variant" {
    inline for (.{ .{ .text = "a" }, Id.Type{ .text = "a" } }) |input| {
        const owned = try validator.validate(Id, testing.allocator, input);
        defer owned.deinit();
        try tst.expectCodes(owned.result.issues(), &.{.{ .min_length = 2 }});
    }
    const ok = try validator.validate(Id, testing.allocator, .{ .number = 7 });
    defer ok.deinit();
    try testing.expectEqualDeep(Id.Type{ .number = 7 }, ok.result.ok);
}

test "untagged: stringify writes the value alone, following its variant" {
    const V = Array(Union(.{ .id = Id, .bytes = Array(Number(u8, .{}), .{}), .card = Card }, .{}), .{});
    const value: V.Type = &.{ .{ .id = .{ .number = 7 } }, .{ .id = .{ .text = "ab" } }, .{ .bytes = &.{ 1, 2 } }, .{ .card = .{ .number = "4111" } } };
    const json = try validator.stringifyAlloc(V, testing.allocator, value, .{ .emit_null_optional_fields = false });
    defer testing.allocator.free(json);
    try testing.expectEqualStrings("[7,\"ab\",[1,2],{\"number\":\"4111\"}]", json);
    try expectJson(V, json, value);
}

fn tree() type {
    return Tree;
}
const Tree = Union(.{
    .leaf = Number(i32, .{ .min = 0 }),
    .branches = Array(Ref(tree, .{}), .{}),
}, .{});

test "untagged: recursive unions through Ref" {
    const owned = try validator.parseJson(Tree, testing.allocator, "[1,[2,[]]]");
    defer owned.deinit();
    try testing.expectEqual(@as(i32, 2), owned.result.ok.branches[1].value.branches[0].value.leaf);
    const json = try validator.stringifyAlloc(Tree, testing.allocator, owned.result.ok, .{});
    defer testing.allocator.free(json);
    try testing.expectEqualStrings("[1,[2,[]]]", json);

    try expectJsonIssues(Tree, "[1, [-2]]", &.{.{ .path = "[1][0]", .code = .{ .min = .{ .int = 0 } } }});
}

test "untagged: out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            const owned = try validator.parseJson(Array(Id, .{}), allocator, "[1, \"a\", true, 200]");
            owned.deinit();
        }
    }.run, .{});
}
