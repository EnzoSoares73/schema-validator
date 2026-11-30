const std = @import("std");
const diagnostics = @import("diagnostics.zig");
const number = @import("validators/number.zig");

pub const Error = diagnostics.Error;
pub const Issue = diagnostics.Issue;
pub const Diagnostics = diagnostics.Diagnostics;

pub const Number = number.Number;
pub const NumberConfig = number.NumberConfig;

fn joinPath(comptime prefix: []const u8, comptime name: []const u8) []const u8 {
    return if (prefix.len == 0) name else prefix ++ "." ++ name;
}

fn isValidator(comptime V: type) bool {
    return switch (@typeInfo(V)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => @hasDecl(V, "collect"),
        else => false,
    };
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
                if (!@hasField(Value, name))
                    @compileError("value of type " ++ @typeName(Value) ++ " is missing field '" ++ name ++ "'");
                try @field(shape, name).collect(@field(value, name), comptime joinPath(path, name), diag);
            }
        }
    };
}
