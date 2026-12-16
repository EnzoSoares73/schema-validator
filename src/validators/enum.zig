const std = @import("std");
const diagnostics = @import("../diagnostics.zig");
const validator = @import("../validator.zig");
const Diagnostics = diagnostics.Diagnostics;
const Path = diagnostics.Path;
const Error = diagnostics.Error;

pub fn EnumConfig(comptime E: type) type {
    return struct {
        required: bool = true,
        nullable: bool = false,
        @"test": ?*const fn (value: E) ?diagnostics.Code = null,
    };
}

/// A string naming one of the tags of `E`.
pub fn Enum(comptime E: type, comptime config: EnumConfig(E)) type {
    const info = switch (@typeInfo(E)) {
        .@"enum" => |info| info,
        else => @compileError("Enum expects an enum type, got " ++ @typeName(E)),
    };
    if (info.mode != .exhaustive) @compileError("Enum expects an exhaustive enum, as other values have no name, got " ++ @typeName(E));

    return struct {
        pub const Type = E;
        pub const required = config.required;
        pub const nullable = config.nullable;

        const names: []const []const u8 = blk: {
            var out: [info.field_names.len][]const u8 = undefined;
            for (info.field_names, &out) |name, *o| o.* = name;
            const final = out;
            break :blk &final;
        };

        pub fn fromValue(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            _ = arena;
            const value: Type = input;
            if (config.@"test") |t| if (t(value)) |code| try diag.add(path, code);
            return value;
        }

        pub fn fromText(arena: std.mem.Allocator, text: []const u8, path: *const Path, diag: *Diagnostics) Error!?Type {
            const value = std.meta.stringToEnum(E, text) orelse {
                try diag.add(path, .{ .one_of = names });
                return null;
            };
            return fromValue(arena, value, path, diag);
        }

        pub fn fromJson(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?Type {
            switch (node) {
                .string => |s| return fromText(arena, s, path, diag),
                else => {
                    try diag.add(path, .not_string);
                    return null;
                },
            }
        }

        pub fn writeJson(value: Type, jw: *std.json.Stringify) std.json.Stringify.Error!void {
            try jw.write(@tagName(value));
        }
    };
}

const testing = std.testing;
const tst = @import("../testing.zig");

const Role = enum { admin, member };

fn notAdmin(role: Role) ?diagnostics.Code {
    return if (role == .admin) .{ .custom = "must not be admin" } else null;
}

fn expectJson(comptime V: type, json: []const u8, expected: ?Role, codes: []const diagnostics.Code) !void {
    const owned = try validator.parseJson(V, testing.allocator, json);
    defer owned.deinit();
    try testing.expectEqual(expected, tst.valueOf(owned.result));
    try tst.expectCodes(owned.result.issues(), codes);
}

test "enums are read from their tag names" {
    const V = Enum(Role, .{});
    try expectJson(V, "\"admin\"", .admin, &.{});
    try expectJson(V, "\"Admin\"", null, &.{.{ .one_of = &.{ "admin", "member" } }});
    try expectJson(V, "0", null, &.{.not_string});
    try expectJson(V, "null", null, &.{.null_value});
    try expectJson(Enum(Role, .{ .nullable = true }), "null", null, &.{});
}

test "enums take enum values and literals, and run test" {
    const V = Enum(Role, .{ .@"test" = notAdmin });
    const ok = try validator.validate(V, testing.allocator, .member);
    defer ok.deinit();
    try testing.expectEqual(Role.member, ok.result.ok);

    const failed = try validator.validate(V, testing.allocator, Role.admin);
    defer failed.deinit();
    try tst.expectCodes(failed.result.issues(), &.{.{ .custom = "must not be admin" }});
}

test "enums are written as their tag names" {
    const json = try validator.stringifyAlloc(Enum(Role, .{}), testing.allocator, .member, .{});
    defer testing.allocator.free(json);
    try testing.expectEqualStrings("\"member\"", json);
}
