const std = @import("std");
const diagnostics = @import("diagnostics.zig");
const validator = @import("validator.zig");
const results = @import("result.zig");

const isValidator = validator.isValidator;
const isRequired = validator.isRequired;
const SlotType = validator.SlotType;
const Error = diagnostics.Error;
const Diagnostics = diagnostics.Diagnostics;
const Path = diagnostics.Path;
const Stringify = std.json.Stringify;

fn nullDefault(comptime T: type) *const anyopaque {
    return &struct {
        const value: ?T = null;
    }.value;
}

pub const SchemaConfig = struct {
    required: bool = true,
    nullable: bool = false,
};

pub fn Schema(comptime definition: anytype, comptime config: SchemaConfig) type {
    if (@TypeOf(definition) != type) return Object(definition, config, null);
    if (!@hasDecl(definition, "schema_fields"))
        @compileError("Schema expects a struct literal or another Schema, got " ++ @typeName(definition));
    return Object(definition.schema_fields, config, definition.derived_from);
}

/// The schema behind `Schema` and `Derive`. `Source` is the struct it was derived from, which it
/// parses into and takes default values from; null generates one from `fields`.
pub fn Object(comptime fields: anytype, comptime config: SchemaConfig, comptime Source: ?type) type {
    @setEvalBranchQuota(100_000);
    const Shape = @TypeOf(fields);
    if (@typeInfo(Shape) != .@"struct")
        @compileError("Schema expects a struct literal or another Schema, got " ++ @typeName(Shape));

    const names = @typeInfo(Shape).@"struct".field_names;
    inline for (names) |name| {
        const V = @field(fields, name);
        if (@TypeOf(V) != type or !isValidator(V))
            @compileError("field '" ++ name ++ "' must be a validator type (a type with `Type` and `fromValue` declarations)");
    }

    return struct {
        const Self = @This();
        pub const schema_fields = fields;
        pub const derived_from = Source;
        pub const required = config.required;
        pub const nullable = config.nullable;

        pub const Type = Source orelse blk: {
            @setEvalBranchQuota(100_000);
            var types: [names.len]type = undefined;
            var attrs: [names.len]std.builtin.Type.Struct.FieldAttributes = undefined;
            for (names, &types, &attrs) |name, *T, *attr| {
                const V = @field(fields, name);
                T.* = SlotType(V);
                attr.* = if (isRequired(V) or validator.isRecursive(V)) .{} else .{ .default_value_ptr = nullDefault(V.Type) };
            }
            break :blk @Struct(.auto, null, names, &types, &attrs);
        };

        const Owned = results.Owned(SlotType(Self));
        const Result = results.Result(SlotType(Self));

        pub fn validate(allocator: std.mem.Allocator, input: anytype) Error!Owned {
            return validator.validate(Self, allocator, input);
        }

        pub fn parseJson(allocator: std.mem.Allocator, input: []const u8) Error!Owned {
            return validator.parseJson(Self, allocator, input);
        }

        pub fn parseFields(allocator: std.mem.Allocator, input: anytype) Error!Owned {
            return validator.parseFields(Self, allocator, input);
        }

        pub fn validateLeaky(arena: std.mem.Allocator, input: anytype) Error!Result {
            return validator.validateLeaky(Self, arena, input);
        }

        pub fn parseJsonLeaky(arena: std.mem.Allocator, input: []const u8) Error!Result {
            return validator.parseJsonLeaky(Self, arena, input);
        }

        pub fn parseFieldsLeaky(arena: std.mem.Allocator, input: anytype) Error!Result {
            return validator.parseFieldsLeaky(Self, arena, input);
        }

        pub fn stringify(value: Type, options: Stringify.Options, writer: *std.Io.Writer) Stringify.Error!void {
            return validator.stringify(Self, value, options, writer);
        }

        pub fn stringifyAlloc(allocator: std.mem.Allocator, value: Type, options: Stringify.Options) error{OutOfMemory}![]u8 {
            return validator.stringifyAlloc(Self, allocator, value, options);
        }

        pub fn writeJson(value: Type, jw: *Stringify) Stringify.Error!void {
            try jw.beginObject();
            try writeJsonFields(value, jw);
            try jw.endObject();
        }

        pub fn writeJsonFields(value: Type, jw: *Stringify) Stringify.Error!void {
            @setEvalBranchQuota(100_000);
            inline for (names) |name| {
                const field_value = @field(value, name);
                const skip = if (comptime @typeInfo(@TypeOf(field_value)) == .optional)
                    field_value == null and !jw.options.emit_null_optional_fields
                else
                    false;
                if (!skip) {
                    try jw.objectField(name);
                    try validator.writeJsonSlot(@field(fields, name), field_value, jw);
                }
            }
        }

        pub fn fromValue(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            const Input = @TypeOf(input);
            if (@typeInfo(Input) == .pointer and @typeInfo(Input).pointer.size == .one)
                return fromValue(arena, input.*, path, diag);
            return collect(arena, input, path, diag, valueField, hasValue);
        }

        pub fn fromJson(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?Type {
            const object = switch (node) {
                .object => |o| o,
                else => {
                    try diag.add(path, .not_object);
                    return null;
                },
            };
            return collect(arena, object, path, diag, jsonField, hasKey);
        }

        pub fn fromFields(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            return collect(arena, input, path, diag, validator.fromFieldsSlot, hasNamed);
        }

        fn valueField(comptime V: type, arena: std.mem.Allocator, input: anytype, comptime name: []const u8, path: *const Path, diag: *Diagnostics) Error!?SlotType(V) {
            if (!@hasField(@TypeOf(input), name)) return validator.undefinedSlot(V, path, diag);
            return validator.fromValueSlot(V, arena, @field(input, name), path, diag);
        }

        fn jsonField(comptime V: type, arena: std.mem.Allocator, object: std.json.ObjectMap, name: []const u8, path: *const Path, diag: *Diagnostics) Error!?SlotType(V) {
            return validator.fromJsonSlot(V, arena, object.get(name), path, diag);
        }

        fn hasValue(input: anytype, comptime name: []const u8) bool {
            return @hasField(@TypeOf(input), name);
        }

        fn hasKey(object: std.json.ObjectMap, name: []const u8) bool {
            return object.contains(name);
        }

        fn hasNamed(input: anytype, name: []const u8) bool {
            for (input) |f| if (std.mem.eql(u8, f.name, name)) return true;
            return false;
        }

        /// The default value `Source`, whose fields are in the order of `names`, gives a field.
        fn defaultOf(comptime i: usize) ?@FieldType(Type, names[i]) {
            const info = @typeInfo(Source orelse return null).@"struct";
            return info.field_attrs[i].defaultValue(info.field_types[i]);
        }

        fn collect(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics, comptime slot: anytype, comptime has: anytype) Error!?Type {
            @setEvalBranchQuota(100_000);
            var out: Type = undefined;
            var complete = true;
            inline for (names, 0..) |name, i| {
                const field_path = path.field(name);
                const default = comptime defaultOf(i);
                if (default != null and !has(input, name)) {
                    @field(out, name) = default.?;
                } else if (try slot(@field(fields, name), arena, input, name, &field_path, diag)) |v| {
                    @field(out, name) = v;
                } else complete = false;
            }
            return if (complete) out else null;
        }
    };
}

const testing = std.testing;
const tst = @import("testing.zig");
const Number = @import("validators/number.zig").Number;
const String = @import("validators/string.zig").String;
const Array = @import("validators/array.zig").Array;
const Boolean = @import("validators/boolean.zig").Boolean;

const Address = Schema(.{
    .number = Number(u32, .{ .min = 1 }),
    .street = String(.{ .min = 1 }),
}, .{});

const User = Schema(.{
    .name = String(.{ .min = 2, .max = 20 }),
    .age = Number(u8, .{ .min = 18 }),
    .address = Address,
}, .{});

test "isValidator" {
    try testing.expect(isValidator(Number(u8, .{})));
    try testing.expect(isValidator(String(.{})));
    try testing.expect(isValidator(User));
    try testing.expect(!isValidator(u8));
    try testing.expect(!isValidator(struct {}));
    try testing.expect(!isValidator(struct {
        pub fn validate() void {}
    }));
}

test "validate returns a typed value" {
    const result_owned = try User.validate(testing.allocator, .{
        .name = "Ana",
        .age = 30,
        .address = .{ .number = 10, .street = "Main St" },
    });
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expect(result == .ok);
    const user: User.Type = result.ok;
    try testing.expectEqualStrings("Ana", user.name);
    try testing.expectEqual(@as(u8, 30), user.age);
    try testing.expectEqual(@as(u32, 10), user.address.number);
}

test "validate gives no value when there are issues" {
    const result_owned = try User.validate(testing.allocator, .{
        .name = "Ana",
        .age = 16,
        .address = .{ .number = 10, .street = "Main St" },
    });
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expect(result == .invalid);
}

test "validate and parseJson agree" {
    const from_value_owned = try User.validate(testing.allocator, .{ .name = "A", .age = 300, .address = .{ .street = "" } });
    defer from_value_owned.deinit();
    const from_value = from_value_owned.result;
    const from_json_owned = try User.parseJson(testing.allocator,
        \\{"name": "A", "age": 300, "address": {"street": ""}}
    );
    defer from_json_owned.deinit();
    const from_json = from_json_owned.result;
    try testing.expectEqual(@TypeOf(from_value), @TypeOf(from_json));
    try tst.expectIssues(from_json.issues(), &.{
        .{ .path = "name", .code = .{ .min_length = 2 } },
        .{ .path = "age", .code = .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } } },
        .{ .path = "address.number", .code = .required },
        .{ .path = "address.street", .code = .{ .min_length = 1 } },
    });
}

test "collects every issue in field order with nested paths" {
    const diag_owned = try User.validate(testing.allocator, .{
        .name = "A",
        .age = @as(u8, 16),
        .address = .{ .number = @as(u32, 0), .street = "" },
    });
    defer diag_owned.deinit();
    const diag = diag_owned.result;
    try testing.expect(diag == .invalid);

    const expected = [_]tst.Expected{
        .{ .path = "name", .code = .{ .min_length = 2 } },
        .{ .path = "age", .code = .{ .min = .{ .int = 18 } } },
        .{ .path = "address.number", .code = .{ .min = .{ .int = 1 } } },
        .{ .path = "address.street", .code = .{ .min_length = 1 } },
    };
    try testing.expectEqual(expected.len, diag.issues().len);
    for (expected, diag.issues()) |e, actual| {
        try tst.expectPath(e.path, actual);
        try testing.expectEqualDeep(e.code, actual.code);
    }
}

test "only failing fields are reported" {
    const diag_owned = try User.validate(testing.allocator, .{
        .name = "Ana",
        .age = @as(u8, 30),
        .address = .{ .number = @as(u32, 0), .street = "Main St" },
    });
    defer diag_owned.deinit();
    const diag = diag_owned.result;
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try tst.expectPath("address.number", diag.issues()[0]);
}

test "value may have extra fields" {
    const diag_owned = try Schema(.{ .age = Number(u8, .{ .min = 18 }) }, .{}).validate(testing.allocator, .{
        .age = @as(u8, 10),
        .ignored = "not in the schema",
    });
    defer diag_owned.deinit();
    const diag = diag_owned.result;
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try tst.expectPath("age", diag.issues()[0]);
}

test "works with a named struct type" {
    const Point = struct { x: i32, y: i32 };
    const P = Schema(.{ .x = Number(i32, .{ .min = 0 }), .y = Number(i32, .{ .max = 0 }) }, .{});
    const diag_owned = try P.validate(testing.allocator, Point{ .x = -1, .y = 1 });
    defer diag_owned.deinit();
    const diag = diag_owned.result;
    try testing.expectEqual(@as(usize, 2), diag.issues().len);
    try tst.expectPath("x", diag.issues()[0]);
    try tst.expectPath("y", diag.issues()[1]);
}

test "empty schema accepts anything" {
    const diag_owned = try Schema(.{}, .{}).validate(testing.allocator, .{ .a = @as(u8, 1) });
    defer diag_owned.deinit();
    const diag = diag_owned.result;
    try testing.expect(diag == .ok);
}

test "fromValue prefixes nested paths" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    const user = Path.root.field("user");
    const home = user.field("home");
    _ = try Address.fromValue(arena.allocator(), .{ .number = @as(u32, 0), .street = "x" }, &home, &diag);
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try tst.expectPath("user.home.number", diag.issues()[0]);
}

test "optional fields accept a Zig null, required ones report it" {
    const Profile = Schema(.{
        .nickname = String(.{ .required = false, .min = 2 }),
        .age = Number(u8, .{}),
    }, .{});
    const diag_owned = try Profile.validate(testing.allocator, .{
        .nickname = @as(?[]const u8, null),
        .age = @as(?u8, null),
    });
    defer diag_owned.deinit();
    const diag = diag_owned.result;
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try tst.expectPath("age", diag.issues()[0]);
    try testing.expectEqualDeep(@as(diagnostics.Code, .null_value), diag.issues()[0].code);
}

test "isRequired" {
    try testing.expect(isRequired(Number(u8, .{})));
    try testing.expect(!isRequired(Number(u8, .{ .required = false })));
    try testing.expect(isRequired(String(.{})));
    try testing.expect(!isRequired(String(.{ .required = false })));
    try testing.expect(isRequired(User));
}

test "optional fields may be missing from the value" {
    const Profile = Schema(.{
        .nickname = String(.{ .required = false, .min = 2 }),
        .age = Number(u8, .{ .required = false, .min = 18 }),
        .score = Number(f32, .{ .max = 1 }),
    }, .{});
    const diag_owned = try Profile.validate(testing.allocator, .{ .score = @as(f32, 1.5) });
    defer diag_owned.deinit();
    const diag = diag_owned.result;
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try tst.expectPath("score", diag.issues()[0]);
}

test "missing required fields are reported as required" {
    const diag_owned = try User.validate(testing.allocator, .{
        .age = @as(u8, 30),
        .address = .{ .street = "Main St" },
    });
    defer diag_owned.deinit();
    const diag = diag_owned.result;

    const expected = [_]tst.Expected{
        .{ .path = "name", .code = .required },
        .{ .path = "address.number", .code = .required },
    };
    try testing.expectEqual(expected.len, diag.issues().len);
    for (expected, diag.issues()) |e, actual| {
        try tst.expectPath(e.path, actual);
        try testing.expectEqualDeep(e.code, actual.code);
    }
}

test "missing nested schema is reported as required" {
    const diag_owned = try User.validate(testing.allocator, .{ .name = "Ana", .age = @as(u8, 30) });
    defer diag_owned.deinit();
    const diag = diag_owned.result;
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try tst.expectPath("address", diag.issues()[0]);
    try testing.expectEqualDeep(@as(diagnostics.Code, .required), diag.issues()[0].code);
}

test "custom validator type can be used in a schema" {
    const Even = struct {
        pub const Type = u8;
        pub fn fromValue(_: std.mem.Allocator, value: u8, path: *const Path, diag: *Diagnostics) Error!?u8 {
            if (value % 2 != 0) try diag.add(path, .{ .custom = "must be even" });
            return value;
        }
    };
    const diag_owned = try Schema(.{ .n = Even }, .{}).validate(testing.allocator, .{ .n = @as(u8, 3) });
    defer diag_owned.deinit();
    const diag = diag_owned.result;
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualDeep(@as(diagnostics.Code, .{ .custom = "must be even" }), diag.issues()[0].code);
}

test "Type mirrors the schema's fields and types" {
    const Profile = Schema(.{
        .name = String(.{}),
        .age = Number(u8, .{ .required = false }),
        .score = Number(f32, .{}),
    }, .{});
    const info = @typeInfo(Profile.Type).@"struct";
    try testing.expectEqual(@as(usize, 3), info.field_names.len);
    try testing.expectEqualStrings("name", info.field_names[0]);
    try testing.expectEqual([]const u8, info.field_types[0]);
    try testing.expectEqualStrings("age", info.field_names[1]);
    try testing.expectEqual(?u8, info.field_types[1]);
    try testing.expectEqualStrings("score", info.field_names[2]);
    try testing.expectEqual(f32, info.field_types[2]);
}

test "Type defaults optional fields to null" {
    const Profile = Schema(.{
        .name = String(.{}),
        .nickname = String(.{ .required = false }),
    }, .{});
    const p: Profile.Type = .{ .name = "Ana" };
    try testing.expectEqual(@as(?[]const u8, null), p.nickname);
}

test "Type nests schema values" {
    try testing.expectEqual(Address.Type, @FieldType(User.Type, "address"));
    const u: User.Type = .{
        .name = "Ana",
        .age = 30,
        .address = .{ .number = 10, .street = "Main St" },
    };
    try testing.expectEqual(@as(u32, 10), u.address.number);
}

test "optional nested schema becomes an optional struct" {
    const Optional = Schema(Address, .{ .required = false });
    try testing.expectEqual(?Address.Type, @FieldType(Schema(.{ .home = Optional }, .{}).Type, "home"));
}

test "a Type can be validated by its own schema" {
    const u: User.Type = .{
        .name = "A",
        .age = 30,
        .address = .{ .number = 10, .street = "Main St" },
    };
    const diag_owned = try User.validate(testing.allocator, u);
    defer diag_owned.deinit();
    const diag = diag_owned.result;
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try tst.expectPath("name", diag.issues()[0]);
}

test "empty schema has an empty Type" {
    try testing.expectEqual(@as(usize, 0), @typeInfo(Schema(.{}, .{}).Type).@"struct".field_names.len);
}

test "parseJson returns a typed value" {
    const result_owned = try User.parseJson(testing.allocator,
        \\{"name": "Ana", "age": 30, "address": {"number": 10, "street": "Main St"}}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expect(result == .ok);
    const user: User.Type = result.ok;
    try testing.expectEqualStrings("Ana", user.name);
    try testing.expectEqual(@as(u8, 30), user.age);
    try testing.expectEqual(@as(u32, 10), user.address.number);
    try testing.expectEqualStrings("Main St", user.address.street);
}

test "parseJson collects conversion and validation issues together" {
    const result_owned = try User.parseJson(testing.allocator,
        \\{"name": "A", "age": 300, "address": {"number": "ten", "street": ""}}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expect(result == .invalid);
    try tst.expectIssues(result.issues(), &.{
        .{ .path = "name", .code = .{ .min_length = 2 } },
        .{ .path = "age", .code = .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } } },
        .{ .path = "address.number", .code = .not_number },
        .{ .path = "address.street", .code = .{ .min_length = 1 } },
    });
}

test "parseJson gives no value when only validation fails" {
    const result_owned = try User.parseJson(testing.allocator,
        \\{"name": "Ana", "age": 16, "address": {"number": 10, "street": "Main St"}}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expect(result == .invalid);
    try tst.expectIssues(result.issues(), &.{.{ .path = "age", .code = .{ .min = .{ .int = 18 } } }});
}

test "parseJson reports missing and null required fields" {
    const result_owned = try User.parseJson(testing.allocator,
        \\{"name": null, "address": {"street": "Main St"}}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    try tst.expectIssues(result.issues(), &.{
        .{ .path = "name", .code = .null_value },
        .{ .path = "age", .code = .required },
        .{ .path = "address.number", .code = .required },
    });
}

test "parseJson converts undefined and null to null" {
    const Profile = Schema(.{
        .name = String(.{}),
        .nickname = String(.{ .required = false, .nullable = true, .min = 2 }),
        .age = Number(u8, .{ .required = false }),
    }, .{});
    const result_owned = try Profile.parseJson(testing.allocator,
        \\{"name": "Ana", "nickname": null}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    const p = result.ok;
    try testing.expectEqual(@as(?[]const u8, null), p.nickname);
    try testing.expectEqual(@as(?u8, null), p.age);
}

test "required and nullable are independent in JSON" {
    const P = Schema(.{
        .plain = Number(u8, .{}),
        .optional = Number(u8, .{ .required = false }),
        .nullable = Number(u8, .{ .nullable = true }),
        .both = Number(u8, .{ .required = false, .nullable = true }),
    }, .{});
    try testing.expectEqual(u8, @FieldType(P.Type, "plain"));
    try testing.expectEqual(?u8, @FieldType(P.Type, "optional"));
    try testing.expectEqual(?u8, @FieldType(P.Type, "nullable"));
    try testing.expectEqual(?u8, @FieldType(P.Type, "both"));

    const missing_owned = try P.parseJson(testing.allocator, "{}");
    defer missing_owned.deinit();
    const missing = missing_owned.result;
    try tst.expectIssues(missing.issues(), &.{
        .{ .path = "plain", .code = .required },
        .{ .path = "nullable", .code = .required },
    });

    const nulls_owned = try P.parseJson(testing.allocator,
        \\{"plain": null, "optional": null, "nullable": null, "both": null}
    );
    defer nulls_owned.deinit();
    const nulls = nulls_owned.result;
    try tst.expectIssues(nulls.issues(), &.{
        .{ .path = "plain", .code = .null_value },
        .{ .path = "optional", .code = .null_value },
    });

    const ok_owned = try P.parseJson(testing.allocator,
        \\{"plain": 1, "nullable": null}
    );
    defer ok_owned.deinit();
    const ok = ok_owned.result;
    const v = ok.ok;
    try testing.expectEqual(@as(?u8, null), v.optional);
    try testing.expectEqual(@as(?u8, null), v.nullable);
    try testing.expectEqual(@as(?u8, null), v.both);
}

test "required and nullable in Zig input: a null counts as either" {
    const P = Schema(.{
        .plain = Number(u8, .{}),
        .optional = Number(u8, .{ .required = false }),
        .nullable = Number(u8, .{ .nullable = true }),
    }, .{});
    const missing_owned = try P.validate(testing.allocator, .{});
    defer missing_owned.deinit();
    const missing = missing_owned.result;
    try tst.expectIssues(missing.issues(), &.{
        .{ .path = "plain", .code = .required },
        .{ .path = "nullable", .code = .required },
    });
    const nulls_owned = try P.validate(testing.allocator, .{ .plain = null, .optional = null, .nullable = null });
    defer nulls_owned.deinit();
    const nulls = nulls_owned.result;
    try tst.expectIssues(nulls.issues(), &.{.{ .path = "plain", .code = .null_value }});
}

test "a Type value always passes its own schema" {
    const P = Schema(.{
        .optional = Number(u8, .{ .required = false }),
        .nullable = Number(u8, .{ .nullable = true }),
    }, .{});
    const result_owned = try P.validate(testing.allocator, P.Type{ .nullable = null });
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expect(result == .ok);
}

test "Type defaults only optional fields to null" {
    const P = Schema(.{
        .optional = Number(u8, .{ .required = false }),
        .nullable = Number(u8, .{ .nullable = true }),
    }, .{});
    const info = @typeInfo(P.Type).@"struct";
    try testing.expect(info.field_attrs[0].default_value_ptr != null);
    try testing.expect(info.field_attrs[1].default_value_ptr == null);
}

test "nullable and optional nested schemas" {
    const P = Schema(.{
        .home = Schema(Address, .{ .nullable = true }),
        .work = Schema(Address, .{ .required = false }),
    }, .{});
    try testing.expectEqual(?Address.Type, @FieldType(P.Type, "home"));
    try testing.expectEqual(?Address.Type, @FieldType(P.Type, "work"));

    const ok_owned = try P.parseJson(testing.allocator,
        \\{"home": null}
    );
    defer ok_owned.deinit();
    const ok = ok_owned.result;
    try testing.expect(ok.ok.home == null);
    try testing.expect(ok.ok.work == null);

    const bad_owned = try P.parseJson(testing.allocator,
        \\{"work": null}
    );
    defer bad_owned.deinit();
    const bad = bad_owned.result;
    try tst.expectIssues(bad.issues(), &.{
        .{ .path = "home", .code = .required },
        .{ .path = "work", .code = .null_value },
    });

    const nested_owned = try P.parseJson(testing.allocator,
        \\{"home": {"number": 0, "street": "x"}}
    );
    defer nested_owned.deinit();
    const nested = nested_owned.result;
    try tst.expectIssues(nested.issues(), &.{.{ .path = "home.number", .code = .{ .min = .{ .int = 1 } } }});
}

test "Schema accepts another Schema like Array does" {
    const NullableAddress = Schema(Address, .{ .nullable = true });
    try testing.expectEqual(Address.Type, NullableAddress.Type);
    try testing.expectEqual(?Address.Type, @FieldType(Schema(.{ .a = NullableAddress }, .{}).Type, "a"));
    try testing.expectEqual(Address.Type, Schema(NullableAddress, .{}).Type);
    try testing.expect(!isRequired(Schema(Address, .{ .required = false })));
}

test "booleans in a schema" {
    const Settings = Schema(.{
        .terms = Boolean(.{ .equals = true }),
        .newsletter = Boolean(.{ .required = false }),
        .flags = Array(Boolean(.{}), .{}),
    }, .{});
    try testing.expectEqual(bool, @FieldType(Settings.Type, "terms"));
    try testing.expectEqual(?bool, @FieldType(Settings.Type, "newsletter"));
    try testing.expectEqual([]const bool, @FieldType(Settings.Type, "flags"));

    const ok_owned = try Settings.parseJson(testing.allocator,
        \\{"terms": true, "flags": [true, false]}
    );
    defer ok_owned.deinit();
    const ok = ok_owned.result;
    try testing.expectEqual(@as(?bool, null), ok.ok.newsletter);
    try testing.expectEqualSlices(bool, &.{ true, false }, ok.ok.flags);

    const bad_owned = try Settings.parseJson(testing.allocator,
        \\{"terms": false, "newsletter": "yes", "flags": [1]}
    );
    defer bad_owned.deinit();
    const bad = bad_owned.result;
    try tst.expectIssues(bad.issues(), &.{
        .{ .path = "terms", .code = .{ .equals = true } },
        .{ .path = "newsletter", .code = .not_boolean },
        .{ .path = "flags[0]", .code = .not_boolean },
    });

    const zig_owned = try Settings.validate(testing.allocator, .{ .terms = false, .flags = .{true} });
    defer zig_owned.deinit();
    const zig = zig_owned.result;
    try tst.expectIssues(zig.issues(), &.{.{ .path = "terms", .code = .{ .equals = true } }});
}

test "nullable schema at the root" {
    const rejected_owned = try Address.parseJson(testing.allocator, "null");
    defer rejected_owned.deinit();
    const rejected = rejected_owned.result;
    try tst.expectIssues(rejected.issues(), &.{.{ .path = "", .code = .null_value }});
    const accepted_owned = try Schema(Address, .{ .nullable = true }).parseJson(testing.allocator, "null");
    defer accepted_owned.deinit();
    const accepted = accepted_owned.result;
    try testing.expect(accepted.ok == null);
}

test "parseJson validates present optional fields" {
    const Profile = Schema(.{ .nickname = String(.{ .required = false, .min = 2 }) }, .{});
    const result_owned = try Profile.parseJson(testing.allocator,
        \\{"nickname": "A"}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    try tst.expectIssues(result.issues(), &.{.{ .path = "nickname", .code = .{ .min_length = 2 } }});
}

test "parseJson ignores unknown keys" {
    const result_owned = try Address.parseJson(testing.allocator,
        \\{"number": 1, "street": "Main St", "zip": "12345"}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expect(tst.valueOf(result) != null);
}

test "parseJson reports non-objects" {
    const top_owned = try User.parseJson(testing.allocator, "[1, 2]");
    defer top_owned.deinit();
    const top = top_owned.result;
    try tst.expectIssues(top.issues(), &.{.{ .path = "", .code = .not_object }});

    const nested_owned = try User.parseJson(testing.allocator,
        \\{"name": "Ana", "age": 30, "address": "Main St"}
    );
    defer nested_owned.deinit();
    const nested = nested_owned.result;
    try tst.expectIssues(nested.issues(), &.{.{ .path = "address", .code = .not_object }});
}

test "parseJson reports invalid JSON" {
    const cases = [_][]const u8{ "", "{", "{\"name\": }", "{} extra", "{'a': 1}" };
    for (cases) |input| {
        const result_owned = try User.parseJson(testing.allocator, input);
        defer result_owned.deinit();
        const result = result_owned.result;
        try testing.expect(result == .invalid);
        try tst.expectIssues(result.issues(), &.{.{ .path = "", .code = .invalid_json }});
    }
}

test "parseJson reports duplicate keys" {
    const result_owned = try Address.parseJson(testing.allocator,
        \\{"number": 1, "number": 2, "street": "x"}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    try tst.expectIssues(result.issues(), &.{.{ .path = "", .code = .duplicate_key }});
}

test "parseJson result does not borrow from the input" {
    const input = try testing.allocator.dupe(u8,
        \\{"number": 1, "street": "Main St"}
    );
    const result_owned = try Address.parseJson(testing.allocator, input);
    defer result_owned.deinit();
    const result = result_owned.result;
    @memset(input, 'x');
    testing.allocator.free(input);
    try testing.expectEqualStrings("Main St", result.ok.street);
}

const Field = struct { name: []const u8, value: []const u8 };

const Query = Schema(.{
    .q = String(.{ .min = 1 }),
    .page = Number(u32, .{ .required = false, .min = 1 }),
    .exact = Boolean(.{ .required = false }),
    .tags = Array(String(.{}), .{ .required = false, .max = 2 }),
    .ids = Array(Number(u8, .{}), .{ .required = false }),
}, .{});

test "parseFields converts strings to the schema's types" {
    const result_owned = try Query.parseFields(testing.allocator, &[_]Field{
        .{ .name = "q", .value = "zig" },
        .{ .name = "tags", .value = "a" },
        .{ .name = "page", .value = "3" },
        .{ .name = "unknown", .value = "ignored" },
        .{ .name = "tags", .value = "b" },
        .{ .name = "exact", .value = "true" },
    });
    defer result_owned.deinit();
    const result = result_owned.result;
    const q = result.ok;
    try testing.expectEqualStrings("zig", q.q);
    try testing.expectEqual(@as(?u32, 3), q.page);
    try testing.expectEqual(@as(?bool, true), q.exact);
    try testing.expectEqual(@as(usize, 2), q.tags.?.len);
    try testing.expectEqualStrings("b", q.tags.?[1]);
    try testing.expectEqual(@as(?[]const u8, null), q.ids);
}

test "parseFields reports missing, repeated and invalid values" {
    const result_owned = try Query.parseFields(testing.allocator, &[_]Field{
        .{ .name = "page", .value = "0" },
        .{ .name = "exact", .value = "yes" },
        .{ .name = "exact", .value = "no" },
        .{ .name = "tags", .value = "a" },
        .{ .name = "tags", .value = "b" },
        .{ .name = "tags", .value = "c" },
        .{ .name = "ids", .value = "1" },
        .{ .name = "ids", .value = "x" },
    });
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expect(result == .invalid);
    try tst.expectIssues(result.issues(), &.{
        .{ .path = "q", .code = .required },
        .{ .path = "page", .code = .{ .min = .{ .int = 1 } } },
        .{ .path = "exact", .code = .repeated },
        .{ .path = "tags", .code = .{ .max_items = 2 } },
        .{ .path = "ids[1]", .code = .not_number },
    });
}

test "parseFields accepts an empty list" {
    const result_owned = try Schema(.{ .page = Number(u32, .{ .required = false }) }, .{}).parseFields(testing.allocator, &[_]Field{});
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expectEqual(@as(?u32, null), result.ok.page);
}

test "parseFields out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            const owned = try Query.parseFields(allocator, &[_]Field{
                .{ .name = "page", .value = "x" },
                .{ .name = "ids", .value = "1" },
                .{ .name = "ids", .value = "300" },
            });
            owned.deinit();
        }
    }.run, .{});
}

test "Leaky variants allocate in the caller's arena" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const from_json = try User.parseJsonLeaky(a,
        \\{"name": "Ana", "age": 30, "address": {"number": 10, "street": "Main St"}}
    );
    try testing.expectEqualStrings("Main St", from_json.ok.address.street);

    const from_value = try User.validateLeaky(a, .{ .name = "A", .age = 30, .address = .{ .number = 1, .street = "x" } });
    try testing.expect(from_value == .invalid);
    try tst.expectIssues(from_value.issues(), &.{.{ .path = "name", .code = .{ .min_length = 2 } }});

    const from_fields = try Query.parseFieldsLeaky(a, &[_]Field{ .{ .name = "q", .value = "zig" }, .{ .name = "ids", .value = "7" } });
    try testing.expectEqual(@as(u8, 7), from_fields.ok.ids.?[0]);

    const invalid = try User.parseJsonLeaky(a, "{");
    try tst.expectIssues(invalid.issues(), &.{.{ .path = "", .code = .invalid_json }});
}

test "Leaky variants out of memory return the error" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var arena: std.heap.ArenaAllocator = .init(allocator);
            defer arena.deinit();
            _ = try User.parseJsonLeaky(arena.allocator(),
                \\{"name": "A", "age": 300, "address": {"number": "ten"}}
            );
            _ = try Query.parseFieldsLeaky(arena.allocator(), &[_]Field{.{ .name = "ids", .value = "x" }});
        }
    }.run, .{});
}

test "parseJson out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var ok = try User.parseJson(allocator,
                \\{"name": "Ana", "age": 30, "address": {"number": 10, "street": "Main St"}}
            );
            ok.deinit();
            var bad = try User.parseJson(allocator,
                \\{"name": "A", "age": 300, "address": {"number": "ten"}}
            );
            bad.deinit();
            var invalid = try User.parseJson(allocator, "{");
            invalid.deinit();
        }
    }.run, .{});
}

const Customer = Schema(.{
    .name = String(.{ .min = 1 }),
    .tags = Array(String(.{ .min = 1 }), .{ .max = 3 }),
    .addresses = Array(Address, .{ .min = 1 }),
    .nicknames = Array(String(.{}), .{ .required = false }),
}, .{});

test "arrays in a schema: Type" {
    try testing.expectEqual([]const []const u8, @FieldType(Customer.Type, "tags"));
    try testing.expectEqual([]const Address.Type, @FieldType(Customer.Type, "addresses"));
    try testing.expectEqual(?[]const []const u8, @FieldType(Customer.Type, "nicknames"));
}

test "arrays in a schema: validate reports indexed paths" {
    const addresses = [_]Address.Type{
        .{ .number = 1, .street = "Main St" },
        .{ .number = 0, .street = "" },
    };
    const owned = try Customer.validate(testing.allocator, Customer.Type{
        .name = "Ana",
        .tags = &.{ "vip", "" },
        .addresses = &addresses,
    });
    defer owned.deinit();
    try tst.expectIssues(owned.result.issues(), &.{
        .{ .path = "tags[1]", .code = .{ .min_length = 1 } },
        .{ .path = "addresses[1].number", .code = .{ .min = .{ .int = 1 } } },
        .{ .path = "addresses[1].street", .code = .{ .min_length = 1 } },
    });
}

test "arrays in a schema: validate with anonymous literals" {
    const result_owned = try Customer.validate(testing.allocator, .{
        .name = "Ana",
        .tags = .{"vip"},
        .addresses = .{.{ .number = 1, .street = "Main St" }},
        .nicknames = .{ "Aninha", "Nana" },
    });
    defer result_owned.deinit();
    const result = result_owned.result;
    const c = result.ok;
    try testing.expectEqualStrings("Main St", c.addresses[0].street);
    try testing.expectEqualStrings("Nana", c.nicknames.?[1]);
}

test "arrays in a schema: parseJson" {
    const result_owned = try Customer.parseJson(testing.allocator,
        \\{"name": "Ana", "tags": ["vip", "early"],
        \\ "addresses": [{"number": 1, "street": "Main St"}, {"number": 2, "street": "Side St"}]}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    const c = result.ok;
    try testing.expectEqual(@as(usize, 2), c.tags.len);
    try testing.expectEqualStrings("early", c.tags[1]);
    try testing.expectEqualStrings("Side St", c.addresses[1].street);
    try testing.expectEqual(@as(?[]const []const u8, null), c.nicknames);
}

test "arrays in a schema: parseJson reports indexed paths" {
    const result_owned = try Customer.parseJson(testing.allocator,
        \\{"name": "Ana", "tags": ["a", "b", "", 4],
        \\ "addresses": [{"number": 1, "street": "Main St"}, {"street": 5}, "home"]}
    );
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expect(result == .invalid);
    try tst.expectIssues(result.issues(), &.{
        .{ .path = "tags", .code = .{ .max_items = 3 } },
        .{ .path = "tags[2]", .code = .{ .min_length = 1 } },
        .{ .path = "tags[3]", .code = .not_string },
        .{ .path = "addresses[1].number", .code = .required },
        .{ .path = "addresses[1].street", .code = .not_string },
        .{ .path = "addresses[2]", .code = .not_object },
    });
}

test "top-level array paths start with an index" {
    const Addresses = Array(Address, .{});
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const node = try std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(),
        \\[{"number": 0, "street": "x"}]
    , .{});
    var diag: Diagnostics = .init(arena.allocator());
    try testing.expect(try Addresses.fromJson(arena.allocator(), node, &Path.root, &diag) != null);
    try tst.expectIssues(diag.issues(), &.{.{ .path = "[0].number", .code = .{ .min = .{ .int = 1 } } }});
}

test "optional nested schema value is unwrapped before validation" {
    const Optional = Schema(Address, .{ .required = false });
    const S = Schema(.{ .home = Optional }, .{});
    const empty_owned = try S.validate(testing.allocator, S.Type{});
    defer empty_owned.deinit();
    const empty = empty_owned.result;
    try testing.expect(empty == .ok);
    const bad_owned = try S.validate(testing.allocator, S.Type{ .home = .{ .number = 0, .street = "x" } });
    defer bad_owned.deinit();
    const bad = bad_owned.result;
    try tst.expectIssues(bad.issues(), &.{.{ .path = "home.number", .code = .{ .min = .{ .int = 1 } } }});
}

test "parseJson with arrays out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            const owned = try Customer.parseJson(allocator,
                \\{"name": "Ana", "tags": ["a", "", 4], "addresses": [{"number": 0, "street": "x"}]}
            );
            owned.deinit();
        }
    }.run, .{});
}

test "out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var diag = try User.validate(allocator, .{
                .name = "A",
                .age = @as(u8, 16),
                .address = .{ .number = @as(u32, 0), .street = "" },
            });
            diag.deinit();
        }
    }.run, .{});
}

fn expectJson(comptime V: type, value: V.Type, options: std.json.Stringify.Options, expected: []const u8) !void {
    const json = try V.stringifyAlloc(testing.allocator, value, options);
    defer testing.allocator.free(json);
    try testing.expectEqualStrings(expected, json);
}

test "stringify follows the validators, not the Zig types" {
    const Bytes = Schema(.{
        .text = String(.{}),
        .bytes = Array(Number(u8, .{}), .{}),
        .lines = Array(String(.{}), .{}),
        .matrix = Array(Array(Number(u8, .{}), .{}), .{}),
    }, .{});
    try expectJson(Bytes, .{
        .text = "hi",
        .bytes = &.{ 1, 2 },
        .lines = &.{ "a", "b" },
        .matrix = &.{ &.{1}, &.{ 2, 3 } },
    }, .{},
        \\{"text":"hi","bytes":[1,2],"lines":["a","b"],"matrix":[[1],[2,3]]}
    );
}

test "stringify writes nested schemas and nulls" {
    const Profile = Schema(.{
        .user = User,
        .nickname = String(.{ .required = false }),
        .manager = Number(u32, .{ .nullable = true }),
        .active = Boolean(.{}),
        .scores = Array(Number(u8, .{ .nullable = true }), .{}),
    }, .{});
    const value: Profile.Type = .{
        .user = .{ .name = "Ana", .age = 30, .address = .{ .number = 1, .street = "Main" } },
        .manager = null,
        .active = true,
        .scores = &.{ 7, null },
    };
    try expectJson(Profile, value, .{},
        \\{"user":{"name":"Ana","age":30,"address":{"number":1,"street":"Main"}},"nickname":null,"manager":null,"active":true,"scores":[7,null]}
    );
    try expectJson(Profile, value, .{ .emit_null_optional_fields = false },
        \\{"user":{"name":"Ana","age":30,"address":{"number":1,"street":"Main"}},"active":true,"scores":[7,null]}
    );
}

test "stringify output parses back to the same value" {
    const value: User.Type = .{ .name = "Bo", .age = 20, .address = .{ .number = 5, .street = "Elm" } };
    const json = try User.stringifyAlloc(testing.allocator, value, .{});
    defer testing.allocator.free(json);
    const result_owned = try User.parseJson(testing.allocator, json);
    defer result_owned.deinit();
    const result = result_owned.result;
    try testing.expectEqualStrings("Bo", result.ok.name);
    try testing.expectEqual(@as(u32, 5), result.ok.address.number);
}

test "a validator's own writeJson is used" {
    const Hex = struct {
        pub const Type = u8;
        pub fn fromValue(_: std.mem.Allocator, value: u8, _: *const Path, _: *Diagnostics) Error!?u8 {
            return value;
        }
        pub fn writeJson(value: u8, jw: *std.json.Stringify) std.json.Stringify.Error!void {
            try jw.print("\"0x{x:0>2}\"", .{value});
        }
    };
    try expectJson(Schema(.{ .color = Hex }, .{}), .{ .color = 255 }, .{},
        \\{"color":"0xff"}
    );
}
