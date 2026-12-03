const std = @import("std");
const diagnostics = @import("diagnostics.zig");
const validator = @import("validator.zig");

const isValidator = validator.isValidator;
const isRequired = validator.isRequired;
const Error = diagnostics.Error;
const Issue = diagnostics.Issue;
const Diagnostics = diagnostics.Diagnostics;
const Path = diagnostics.Path;
const Result = @import("result.zig").Result;
const LeakyResult = @import("result.zig").LeakyResult;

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
    const fields = if (@TypeOf(definition) == type) blk: {
        if (!@hasDecl(definition, "schema_fields"))
            @compileError("Schema expects a struct literal or another Schema, got " ++ @typeName(definition));
        break :blk definition.schema_fields;
    } else definition;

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
        pub const required = config.required;
        pub const nullable = config.nullable;

        pub const Type = blk: {
            var types: [names.len]type = undefined;
            var attrs: [names.len]std.builtin.Type.Struct.FieldAttributes = undefined;
            for (names, &types, &attrs) |name, *T, *attr| {
                const V = @field(fields, name);
                T.* = validator.SlotType(V, "field '" ++ name ++ "'");
                attr.* = if (isRequired(V) or validator.isRecursive(V)) .{} else .{ .default_value_ptr = nullDefault(V.Type) };
            }
            break :blk @Struct(.auto, null, names, &types, &attrs);
        };

        pub fn writeJson(value: Type, jw: *std.json.Stringify) std.json.Stringify.Error!void {
            try jw.beginObject();
            inline for (names) |name| {
                const field_value = @field(value, name);
                const skip = if (comptime @typeInfo(@TypeOf(field_value)) == .optional)
                    field_value == null and !jw.options.emit_null_optional_fields
                else
                    false;
                if (!skip) {
                    try jw.objectField(name);
                    try validator.writeJsonSlot(@field(fields, name), "field '" ++ name ++ "'", field_value, jw);
                }
            }
            try jw.endObject();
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

        /// Validates name/value string pairs, such as query or path parameters.
        pub fn parseFields(allocator: std.mem.Allocator, input: anytype) Error!Result(Type) {
            return validator.parseFields(Self, allocator, input);
        }

        pub fn parseFieldsLeaky(arena: std.mem.Allocator, input: anytype) Error!LeakyResult(Type) {
            return validator.parseFieldsLeaky(Self, arena, input);
        }

        pub fn fromFields(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            var out: Type = undefined;
            var complete = true;
            inline for (names) |name| {
                const field_path = path.field(name);
                const field_value = try validator.fromFieldsSlot(@field(fields, name), "field '" ++ name ++ "'", arena, input, name, &field_path, diag);
                if (field_value) |v| @field(out, name) = v else complete = false;
            }
            return if (complete) out else null;
        }

        pub fn fromValue(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            const Input = @TypeOf(input);
            if (@typeInfo(Input) == .pointer and @typeInfo(Input).pointer.size == .one)
                return fromValue(arena, input.*, path, diag);

            var out: Type = undefined;
            var complete = true;
            inline for (names) |name| {
                const field_path = path.field(name);
                const V = @field(fields, name);
                const what = "field '" ++ name ++ "'";
                const field_value = if (@hasField(Input, name))
                    try validator.fromValueSlot(V, what, arena, @field(input, name), &field_path, diag)
                else
                    try validator.undefinedSlot(V, what, &field_path, diag);
                if (field_value) |v| @field(out, name) = v else complete = false;
            }
            return if (complete) out else null;
        }

        pub fn fromJson(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?Type {
            const object = switch (node) {
                .object => |o| o,
                else => {
                    try diag.add(path, diagnostics.object_message);
                    return null;
                },
            };
            var result: Type = undefined;
            var complete = true;
            inline for (names) |name| {
                const field_path = path.field(name);
                const field_value = try validator.fromJsonSlot(@field(fields, name), "field '" ++ name ++ "'", arena, object.get(name), &field_path, diag);
                if (field_value) |v| @field(result, name) = v else complete = false;
            }
            return if (complete) result else null;
        }
    };
}

const testing = std.testing;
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
    var result = try User.validate(testing.allocator, .{
        .name = "Ana",
        .age = 30,
        .address = .{ .number = 10, .street = "Main St" },
    });
    defer result.deinit();
    try testing.expect(result.isValid());
    const user: User.Type = result.value.?;
    try testing.expectEqualStrings("Ana", user.name);
    try testing.expectEqual(@as(u8, 30), user.age);
    try testing.expectEqual(@as(u32, 10), user.address.number);
}

test "validate gives no value when there are issues" {
    var result = try User.validate(testing.allocator, .{
        .name = "Ana",
        .age = 16,
        .address = .{ .number = 10, .street = "Main St" },
    });
    defer result.deinit();
    try testing.expect(result.value == null);
}

test "validate and parseJson agree" {
    var from_value = try User.validate(testing.allocator, .{ .name = "A", .age = 300, .address = .{ .street = "" } });
    defer from_value.deinit();
    var from_json = try User.parseJson(testing.allocator,
        \\{"name": "A", "age": 300, "address": {"street": ""}}
    );
    defer from_json.deinit();
    try testing.expectEqual(@TypeOf(from_value), @TypeOf(from_json));
    try expectIssues(&from_json, &.{
        .{ .path = "name", .message = "must be at least 2 characters" },
        .{ .path = "age", .message = "must be between 0 and 255" },
        .{ .path = "address.number", .message = diagnostics.required_message },
        .{ .path = "address.street", .message = "must be at least 1 character" },
    });
}

test "collects every issue in field order with nested paths" {
    var diag = try User.validate(testing.allocator, .{
        .name = "A",
        .age = @as(u8, 16),
        .address = .{ .number = @as(u32, 0), .street = "" },
    });
    defer diag.deinit();
    try testing.expect(!diag.isValid());

    const expected = [_]Issue{
        .{ .path = "name", .message = "must be at least 2 characters" },
        .{ .path = "age", .message = "must be at least 18" },
        .{ .path = "address.number", .message = "must be at least 1" },
        .{ .path = "address.street", .message = "must be at least 1 character" },
    };
    try testing.expectEqual(expected.len, diag.issues().len);
    for (expected, diag.issues()) |e, actual| {
        try testing.expectEqualStrings(e.path, actual.path);
        try testing.expectEqualStrings(e.message, actual.message);
    }
}

test "only failing fields are reported" {
    var diag = try User.validate(testing.allocator, .{
        .name = "Ana",
        .age = @as(u8, 30),
        .address = .{ .number = @as(u32, 0), .street = "Main St" },
    });
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("address.number", diag.issues()[0].path);
}

test "value may have extra fields" {
    var diag = try Schema(.{ .age = Number(u8, .{ .min = 18 }) }, .{}).validate(testing.allocator, .{
        .age = @as(u8, 10),
        .ignored = "not in the schema",
    });
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("age", diag.issues()[0].path);
}

test "works with a named struct type" {
    const Point = struct { x: i32, y: i32 };
    const P = Schema(.{ .x = Number(i32, .{ .min = 0 }), .y = Number(i32, .{ .max = 0 }) }, .{});
    var diag = try P.validate(testing.allocator, Point{ .x = -1, .y = 1 });
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 2), diag.issues().len);
    try testing.expectEqualStrings("x", diag.issues()[0].path);
    try testing.expectEqualStrings("y", diag.issues()[1].path);
}

test "empty schema accepts anything" {
    var diag = try Schema(.{}, .{}).validate(testing.allocator, .{ .a = @as(u8, 1) });
    defer diag.deinit();
    try testing.expect(diag.isValid());
}

test "fromValue prefixes nested paths" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    const user = Path.root.field("user");
    const home = user.field("home");
    _ = try Address.fromValue(arena.allocator(), .{ .number = @as(u32, 0), .street = "x" }, &home, &diag);
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("user.home.number", diag.issues()[0].path);
}

test "optional fields accept a Zig null, required ones report it" {
    const Profile = Schema(.{
        .nickname = String(.{ .required = false, .min = 2 }),
        .age = Number(u8, .{}),
    }, .{});
    var diag = try Profile.validate(testing.allocator, .{
        .nickname = @as(?[]const u8, null),
        .age = @as(?u8, null),
    });
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("age", diag.issues()[0].path);
    try testing.expectEqualStrings(diagnostics.null_message, diag.issues()[0].message);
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
    var diag = try Profile.validate(testing.allocator, .{ .score = @as(f32, 1.5) });
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("score", diag.issues()[0].path);
}

test "missing required fields are reported as required" {
    var diag = try User.validate(testing.allocator, .{
        .age = @as(u8, 30),
        .address = .{ .street = "Main St" },
    });
    defer diag.deinit();

    const expected = [_]Issue{
        .{ .path = "name", .message = "is required" },
        .{ .path = "address.number", .message = "is required" },
    };
    try testing.expectEqual(expected.len, diag.issues().len);
    for (expected, diag.issues()) |e, actual| {
        try testing.expectEqualStrings(e.path, actual.path);
        try testing.expectEqualStrings(e.message, actual.message);
    }
}

test "missing nested schema is reported as required" {
    var diag = try User.validate(testing.allocator, .{ .name = "Ana", .age = @as(u8, 30) });
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("address", diag.issues()[0].path);
    try testing.expectEqualStrings("is required", diag.issues()[0].message);
}

test "custom validator type can be used in a schema" {
    const Even = struct {
        pub const Type = u8;
        pub fn fromValue(_: std.mem.Allocator, value: u8, path: *const Path, diag: *Diagnostics) Error!?u8 {
            if (value % 2 != 0) try diag.add(path, "must be even");
            return value;
        }
    };
    var diag = try Schema(.{ .n = Even }, .{}).validate(testing.allocator, .{ .n = @as(u8, 3) });
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("must be even", diag.issues()[0].message);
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
    var diag = try User.validate(testing.allocator, u);
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("name", diag.issues()[0].path);
}

test "empty schema has an empty Type" {
    try testing.expectEqual(@as(usize, 0), @typeInfo(Schema(.{}, .{}).Type).@"struct".field_names.len);
}

fn expectIssues(result: anytype, expected: []const Issue) !void {
    try testing.expectEqual(expected.len, result.issues().len);
    for (expected, result.issues()) |e, actual| {
        try testing.expectEqualStrings(e.path, actual.path);
        try testing.expectEqualStrings(e.message, actual.message);
    }
}

test "parseJson returns a typed value" {
    var result = try User.parseJson(testing.allocator,
        \\{"name": "Ana", "age": 30, "address": {"number": 10, "street": "Main St"}}
    );
    defer result.deinit();
    try testing.expect(result.isValid());
    const user: User.Type = result.value.?;
    try testing.expectEqualStrings("Ana", user.name);
    try testing.expectEqual(@as(u8, 30), user.age);
    try testing.expectEqual(@as(u32, 10), user.address.number);
    try testing.expectEqualStrings("Main St", user.address.street);
}

test "parseJson collects conversion and validation issues together" {
    var result = try User.parseJson(testing.allocator,
        \\{"name": "A", "age": 300, "address": {"number": "ten", "street": ""}}
    );
    defer result.deinit();
    try testing.expect(result.value == null);
    try expectIssues(&result, &.{
        .{ .path = "name", .message = "must be at least 2 characters" },
        .{ .path = "age", .message = "must be between 0 and 255" },
        .{ .path = "address.number", .message = diagnostics.number_message },
        .{ .path = "address.street", .message = "must be at least 1 character" },
    });
}

test "parseJson gives no value when only validation fails" {
    var result = try User.parseJson(testing.allocator,
        \\{"name": "Ana", "age": 16, "address": {"number": 10, "street": "Main St"}}
    );
    defer result.deinit();
    try testing.expect(result.value == null);
    try expectIssues(&result, &.{.{ .path = "age", .message = "must be at least 18" }});
}

test "parseJson reports missing and null required fields" {
    var result = try User.parseJson(testing.allocator,
        \\{"name": null, "address": {"street": "Main St"}}
    );
    defer result.deinit();
    try expectIssues(&result, &.{
        .{ .path = "name", .message = diagnostics.null_message },
        .{ .path = "age", .message = diagnostics.required_message },
        .{ .path = "address.number", .message = diagnostics.required_message },
    });
}

test "parseJson converts undefined and null to null" {
    const Profile = Schema(.{
        .name = String(.{}),
        .nickname = String(.{ .required = false, .nullable = true, .min = 2 }),
        .age = Number(u8, .{ .required = false }),
    }, .{});
    var result = try Profile.parseJson(testing.allocator,
        \\{"name": "Ana", "nickname": null}
    );
    defer result.deinit();
    const p = result.value.?;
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

    var missing = try P.parseJson(testing.allocator, "{}");
    defer missing.deinit();
    try expectIssues(&missing, &.{
        .{ .path = "plain", .message = diagnostics.required_message },
        .{ .path = "nullable", .message = diagnostics.required_message },
    });

    var nulls = try P.parseJson(testing.allocator,
        \\{"plain": null, "optional": null, "nullable": null, "both": null}
    );
    defer nulls.deinit();
    try expectIssues(&nulls, &.{
        .{ .path = "plain", .message = diagnostics.null_message },
        .{ .path = "optional", .message = diagnostics.null_message },
    });

    var ok = try P.parseJson(testing.allocator,
        \\{"plain": 1, "nullable": null}
    );
    defer ok.deinit();
    const v = ok.value.?;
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
    var missing = try P.validate(testing.allocator, .{});
    defer missing.deinit();
    try expectIssues(&missing, &.{
        .{ .path = "plain", .message = diagnostics.required_message },
        .{ .path = "nullable", .message = diagnostics.required_message },
    });
    var nulls = try P.validate(testing.allocator, .{ .plain = null, .optional = null, .nullable = null });
    defer nulls.deinit();
    try expectIssues(&nulls, &.{.{ .path = "plain", .message = diagnostics.null_message }});
}

test "a Type value always passes its own schema" {
    const P = Schema(.{
        .optional = Number(u8, .{ .required = false }),
        .nullable = Number(u8, .{ .nullable = true }),
    }, .{});
    var result = try P.validate(testing.allocator, P.Type{ .nullable = null });
    defer result.deinit();
    try testing.expect(result.isValid());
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

    var ok = try P.parseJson(testing.allocator,
        \\{"home": null}
    );
    defer ok.deinit();
    try testing.expect(ok.value.?.home == null);
    try testing.expect(ok.value.?.work == null);

    var bad = try P.parseJson(testing.allocator,
        \\{"work": null}
    );
    defer bad.deinit();
    try expectIssues(&bad, &.{
        .{ .path = "home", .message = diagnostics.required_message },
        .{ .path = "work", .message = diagnostics.null_message },
    });

    var nested = try P.parseJson(testing.allocator,
        \\{"home": {"number": 0, "street": "x"}}
    );
    defer nested.deinit();
    try expectIssues(&nested, &.{.{ .path = "home.number", .message = "must be at least 1" }});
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

    var ok = try Settings.parseJson(testing.allocator,
        \\{"terms": true, "flags": [true, false]}
    );
    defer ok.deinit();
    try testing.expectEqual(@as(?bool, null), ok.value.?.newsletter);
    try testing.expectEqualSlices(bool, &.{ true, false }, ok.value.?.flags);

    var bad = try Settings.parseJson(testing.allocator,
        \\{"terms": false, "newsletter": "yes", "flags": [1]}
    );
    defer bad.deinit();
    try expectIssues(&bad, &.{
        .{ .path = "terms", .message = "must be true" },
        .{ .path = "newsletter", .message = diagnostics.boolean_message },
        .{ .path = "flags[0]", .message = diagnostics.boolean_message },
    });

    var zig = try Settings.validate(testing.allocator, .{ .terms = false, .flags = .{true} });
    defer zig.deinit();
    try expectIssues(&zig, &.{.{ .path = "terms", .message = "must be true" }});
}

test "nullable schema at the root" {
    var rejected = try Address.parseJson(testing.allocator, "null");
    defer rejected.deinit();
    try expectIssues(&rejected, &.{.{ .path = "", .message = diagnostics.null_message }});
    var accepted = try Schema(Address, .{ .nullable = true }).parseJson(testing.allocator, "null");
    defer accepted.deinit();
    try testing.expect(accepted.isValid());
    try testing.expect(accepted.value == null);
}

test "parseJson validates present optional fields" {
    const Profile = Schema(.{ .nickname = String(.{ .required = false, .min = 2 }) }, .{});
    var result = try Profile.parseJson(testing.allocator,
        \\{"nickname": "A"}
    );
    defer result.deinit();
    try expectIssues(&result, &.{.{ .path = "nickname", .message = "must be at least 2 characters" }});
}

test "parseJson ignores unknown keys" {
    var result = try Address.parseJson(testing.allocator,
        \\{"number": 1, "street": "Main St", "zip": "12345"}
    );
    defer result.deinit();
    try testing.expect(result.value != null);
}

test "parseJson reports non-objects" {
    var top = try User.parseJson(testing.allocator, "[1, 2]");
    defer top.deinit();
    try expectIssues(&top, &.{.{ .path = "", .message = diagnostics.object_message }});

    var nested = try User.parseJson(testing.allocator,
        \\{"name": "Ana", "age": 30, "address": "Main St"}
    );
    defer nested.deinit();
    try expectIssues(&nested, &.{.{ .path = "address", .message = diagnostics.object_message }});
}

test "parseJson reports invalid JSON" {
    const cases = [_][]const u8{ "", "{", "{\"name\": }", "{} extra", "{'a': 1}" };
    for (cases) |input| {
        var result = try User.parseJson(testing.allocator, input);
        defer result.deinit();
        try testing.expect(result.value == null);
        try expectIssues(&result, &.{.{ .path = "", .message = diagnostics.invalid_json_message }});
    }
}

test "parseJson reports duplicate keys" {
    var result = try Address.parseJson(testing.allocator,
        \\{"number": 1, "number": 2, "street": "x"}
    );
    defer result.deinit();
    try expectIssues(&result, &.{.{ .path = "", .message = diagnostics.duplicate_key_message }});
}

test "parseJson result does not borrow from the input" {
    const input = try testing.allocator.dupe(u8,
        \\{"number": 1, "street": "Main St"}
    );
    var result = try Address.parseJson(testing.allocator, input);
    defer result.deinit();
    @memset(input, 'x');
    testing.allocator.free(input);
    try testing.expectEqualStrings("Main St", result.value.?.street);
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
    var result = try Query.parseFields(testing.allocator, &[_]Field{
        .{ .name = "q", .value = "zig" },
        .{ .name = "tags", .value = "a" },
        .{ .name = "page", .value = "3" },
        .{ .name = "unknown", .value = "ignored" },
        .{ .name = "tags", .value = "b" },
        .{ .name = "exact", .value = "true" },
    });
    defer result.deinit();
    const q = result.value.?;
    try testing.expectEqualStrings("zig", q.q);
    try testing.expectEqual(@as(?u32, 3), q.page);
    try testing.expectEqual(@as(?bool, true), q.exact);
    try testing.expectEqual(@as(usize, 2), q.tags.?.len);
    try testing.expectEqualStrings("b", q.tags.?[1]);
    try testing.expectEqual(@as(?[]const u8, null), q.ids);
}

test "parseFields reports missing, repeated and invalid values" {
    var result = try Query.parseFields(testing.allocator, &[_]Field{
        .{ .name = "page", .value = "0" },
        .{ .name = "exact", .value = "yes" },
        .{ .name = "exact", .value = "no" },
        .{ .name = "tags", .value = "a" },
        .{ .name = "tags", .value = "b" },
        .{ .name = "tags", .value = "c" },
        .{ .name = "ids", .value = "1" },
        .{ .name = "ids", .value = "x" },
    });
    defer result.deinit();
    try testing.expect(result.value == null);
    try expectIssues(&result, &.{
        .{ .path = "q", .message = diagnostics.required_message },
        .{ .path = "page", .message = "must be at least 1" },
        .{ .path = "exact", .message = diagnostics.repeated_message },
        .{ .path = "tags", .message = "must have at most 2 items" },
        .{ .path = "ids[1]", .message = diagnostics.number_message },
    });
}

test "parseFields accepts an empty list" {
    var result = try Schema(.{ .page = Number(u32, .{ .required = false }) }, .{}).parseFields(testing.allocator, &[_]Field{});
    defer result.deinit();
    try testing.expectEqual(@as(?u32, null), result.value.?.page);
}

test "parseFields out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var result = try Query.parseFields(allocator, &[_]Field{
                .{ .name = "page", .value = "x" },
                .{ .name = "ids", .value = "1" },
                .{ .name = "ids", .value = "300" },
            });
            result.deinit();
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
    try testing.expectEqualStrings("Main St", from_json.value.?.address.street);

    const from_value = try User.validateLeaky(a, .{ .name = "A", .age = 30, .address = .{ .number = 1, .street = "x" } });
    try testing.expect(from_value.value == null);
    try expectIssues(&from_value, &.{.{ .path = "name", .message = "must be at least 2 characters" }});

    const from_fields = try Query.parseFieldsLeaky(a, &[_]Field{.{ .name = "q", .value = "zig" }, .{ .name = "ids", .value = "7" }});
    try testing.expectEqual(@as(u8, 7), from_fields.value.?.ids.?[0]);

    const invalid = try User.parseJsonLeaky(a, "{");
    try expectIssues(&invalid, &.{.{ .path = "", .message = diagnostics.invalid_json_message }});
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
    var diag = try Customer.validate(testing.allocator, Customer.Type{
        .name = "Ana",
        .tags = &.{ "vip", "" },
        .addresses = &addresses,
    });
    defer diag.deinit();
    try expectIssues(&diag, &.{
        .{ .path = "tags[1]", .message = "must be at least 1 character" },
        .{ .path = "addresses[1].number", .message = "must be at least 1" },
        .{ .path = "addresses[1].street", .message = "must be at least 1 character" },
    });
}

test "arrays in a schema: validate with anonymous literals" {
    var result = try Customer.validate(testing.allocator, .{
        .name = "Ana",
        .tags = .{"vip"},
        .addresses = .{.{ .number = 1, .street = "Main St" }},
        .nicknames = .{ "Aninha", "Nana" },
    });
    defer result.deinit();
    const c = result.value.?;
    try testing.expectEqualStrings("Main St", c.addresses[0].street);
    try testing.expectEqualStrings("Nana", c.nicknames.?[1]);
}

test "arrays in a schema: parseJson" {
    var result = try Customer.parseJson(testing.allocator,
        \\{"name": "Ana", "tags": ["vip", "early"],
        \\ "addresses": [{"number": 1, "street": "Main St"}, {"number": 2, "street": "Side St"}]}
    );
    defer result.deinit();
    const c = result.value.?;
    try testing.expectEqual(@as(usize, 2), c.tags.len);
    try testing.expectEqualStrings("early", c.tags[1]);
    try testing.expectEqualStrings("Side St", c.addresses[1].street);
    try testing.expectEqual(@as(?[]const []const u8, null), c.nicknames);
}

test "arrays in a schema: parseJson reports indexed paths" {
    var result = try Customer.parseJson(testing.allocator,
        \\{"name": "Ana", "tags": ["a", "b", "", 4],
        \\ "addresses": [{"number": 1, "street": "Main St"}, {"street": 5}, "home"]}
    );
    defer result.deinit();
    try testing.expect(result.value == null);
    try expectIssues(&result, &.{
        .{ .path = "tags", .message = "must have at most 3 items" },
        .{ .path = "tags[2]", .message = "must be at least 1 character" },
        .{ .path = "tags[3]", .message = diagnostics.string_message },
        .{ .path = "addresses[1].number", .message = diagnostics.required_message },
        .{ .path = "addresses[1].street", .message = diagnostics.string_message },
        .{ .path = "addresses[2]", .message = diagnostics.object_message },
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
    try expectIssues(&diag, &.{.{ .path = "[0].number", .message = "must be at least 1" }});
}

test "optional nested schema value is unwrapped before validation" {
    const Optional = Schema(Address, .{ .required = false });
    const S = Schema(.{ .home = Optional }, .{});
    var empty = try S.validate(testing.allocator, S.Type{});
    defer empty.deinit();
    try testing.expect(empty.isValid());
    var bad = try S.validate(testing.allocator, S.Type{ .home = .{ .number = 0, .street = "x" } });
    defer bad.deinit();
    try expectIssues(&bad, &.{.{ .path = "home.number", .message = "must be at least 1" }});
}

test "parseJson with arrays out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var result = try Customer.parseJson(allocator,
                \\{"name": "Ana", "tags": ["a", "", 4], "addresses": [{"number": 0, "street": "x"}]}
            );
            result.deinit();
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
    var result = try User.parseJson(testing.allocator, json);
    defer result.deinit();
    try testing.expectEqualStrings("Bo", result.value.?.name);
    try testing.expectEqual(@as(u32, 5), result.value.?.address.number);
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
