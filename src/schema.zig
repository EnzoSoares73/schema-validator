const std = @import("std");
const diagnostics = @import("diagnostics.zig");
const number = @import("validators/number.zig");
const string = @import("validators/string.zig");

pub const Error = diagnostics.Error;
pub const Issue = diagnostics.Issue;
pub const Diagnostics = diagnostics.Diagnostics;

pub const Number = number.Number;
pub const NumberConfig = number.NumberConfig;
pub const String = string.String;
pub const StringConfig = string.StringConfig;

fn joinPath(comptime prefix: []const u8, comptime name: []const u8) []const u8 {
    return if (prefix.len == 0) name else prefix ++ "." ++ name;
}

fn isValidator(comptime V: type) bool {
    return switch (@typeInfo(V)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => @hasDecl(V, "collect"),
        else => false,
    };
}

/// A validator is optional only if it declares `required = false`;
/// validators without the declaration (nested schemas, custom ones) are required.
fn isRequired(comptime V: type) bool {
    return !@hasDecl(V, "required") or V.required;
}

pub fn Schema(comptime shape: anytype) type {
    const Shape = @TypeOf(shape);
    if (@typeInfo(Shape) != .@"struct")
        @compileError("Schema expects a struct literal, got " ++ @typeName(Shape));

    const names = @typeInfo(Shape).@"struct".field_names;
    inline for (names) |name| {
        const V = @field(shape, name);
        if (@TypeOf(V) != type or !isValidator(V))
            @compileError("field '" ++ name ++ "' must be a validator type (a type with a `collect` function)");
    }

    return struct {
        const Self = @This();

        pub fn validate(allocator: std.mem.Allocator, value: anytype) Error!Diagnostics {
            var diag: Diagnostics = .init(allocator);
            errdefer diag.deinit();
            try Self.collect(value, "", &diag);
            return diag;
        }

        pub fn collect(value: anytype, comptime path: []const u8, diag: *Diagnostics) Error!void {
            const Value = @TypeOf(value);
            inline for (names) |name| {
                const V = @field(shape, name);
                if (@hasField(Value, name)) {
                    try V.collect(@field(value, name), comptime joinPath(path, name), diag);
                } else if (comptime isRequired(V)) {
                    try diag.add(.{ .path = comptime joinPath(path, name), .message = diagnostics.required_message });
                }
            }
        }
    };
}

test {
    _ = diagnostics;
    _ = number;
    _ = string;
}

const testing = std.testing;

const Address = Schema(.{
    .number = Number(u32, .{ .min = 1 }),
    .street = String(.{ .min = 1 }),
});

const User = Schema(.{
    .name = String(.{ .min = 2, .max = 20 }),
    .age = Number(u8, .{ .min = 18 }),
    .address = Address,
});

test "joinPath" {
    try testing.expectEqualStrings("a", comptime joinPath("", "a"));
    try testing.expectEqualStrings("a.b", comptime joinPath("a", "b"));
    try testing.expectEqualStrings("a.b.c", comptime joinPath("a.b", "c"));
}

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

test "valid value has no issues and allocates nothing" {
    var diag = try User.validate(testing.failing_allocator, .{
        .name = "Ana",
        .age = @as(u8, 30),
        .address = .{ .number = @as(u32, 10), .street = "Main St" },
    });
    defer diag.deinit();
    try testing.expect(diag.isValid());
    try testing.expectEqual(@as(usize, 0), diag.issues().len);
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
    var diag = try Schema(.{ .age = Number(u8, .{ .min = 18 }) }).validate(testing.allocator, .{
        .age = @as(u8, 10),
        .ignored = "not in the schema",
    });
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("age", diag.issues()[0].path);
}

test "works with a named struct type" {
    const Point = struct { x: i32, y: i32 };
    const P = Schema(.{ .x = Number(i32, .{ .min = 0 }), .y = Number(i32, .{ .max = 0 }) });
    var diag = try P.validate(testing.allocator, Point{ .x = -1, .y = 1 });
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 2), diag.issues().len);
    try testing.expectEqualStrings("x", diag.issues()[0].path);
    try testing.expectEqualStrings("y", diag.issues()[1].path);
}

test "empty schema accepts anything" {
    var diag = try Schema(.{}).validate(testing.allocator, .{ .a = @as(u8, 1) });
    defer diag.deinit();
    try testing.expect(diag.isValid());
}

test "collect prefixes nested paths" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    try Address.collect(.{ .number = @as(u32, 0), .street = "x" }, "user.home", &diag);
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("user.home.number", diag.issues()[0].path);
}

test "optional fields accept null, required fields report it" {
    const Profile = Schema(.{
        .nickname = String(.{ .required = false, .min = 2 }),
        .age = Number(u8, .{}),
    });
    var diag = try Profile.validate(testing.allocator, .{
        .nickname = @as(?[]const u8, null),
        .age = @as(?u8, null),
    });
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("age", diag.issues()[0].path);
    try testing.expectEqualStrings("is required", diag.issues()[0].message);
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
    });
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
        pub fn collect(value: u8, comptime path: []const u8, diag: *Diagnostics) Error!void {
            if (value % 2 != 0) try diag.add(.{ .path = path, .message = "must be even" });
        }
    };
    var diag = try Schema(.{ .n = Even }).validate(testing.allocator, .{ .n = @as(u8, 3) });
    defer diag.deinit();
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("must be even", diag.issues()[0].message);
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
