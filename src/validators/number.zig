const std = @import("std");
const fmt = std.fmt.comptimePrint;
const diagnostics = @import("../diagnostics.zig");
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;

pub fn NumberConfig(comptime T: type) type {
    const Limit = switch (@typeInfo(T)) {
        .int, .comptime_int => comptime_int,
        .float, .comptime_float => comptime_float,
        else => @compileError("Number expects a numeric type, got " ++ @typeName(T)),
    };
    return struct {
        required: bool = true,
        min: ?Limit = null,
        max: ?Limit = null,
        @"test": ?*const fn (value: T) ?[]const u8 = null,
    };
}

fn typeBounds(comptime T: type) ?struct { lo: comptime_float, hi: comptime_float } {
    return switch (@typeInfo(T)) {
        .int => .{ .lo = std.math.minInt(T), .hi = std.math.maxInt(T) },
        .float => .{ .lo = -std.math.floatMax(T), .hi = std.math.floatMax(T) },
        else => null,
    };
}

fn fmtNum(comptime F: ?type, comptime x: anytype) []const u8 {
    @setEvalBranchQuota(100_000);
    const Float = F orelse return std.fmt.comptimePrint("{d}", .{x});
    const a = @abs(@as(f128, x));
    if (a != 0 and (a < 1e-4 or a >= 1e9))
        return std.fmt.comptimePrint("{e}", .{@as(Float, x)});
    return std.fmt.comptimePrint("{d}", .{@as(f128, x)});
}

pub fn Number(comptime T: type, comptime config: NumberConfig(T)) type {
    const F = switch (@typeInfo(T)) {
        .float, .comptime_float => f128,
        else => null,
    };
    const B = if (@typeInfo(T) == .float) T else F;

    const min_message = if (config.min) |m| fmt("must be at least {s}", .{fmtNum(F, m)}) else "";
    const max_message = if (config.max) |m| fmt("must be at most {s}", .{fmtNum(F, m)}) else "";

    if (typeBounds(T)) |b| {
        if (config.min) |min| if (min < b.lo)
            @compileError(fmt("min ({s}) is below {s}'s minimum ({s})", .{ fmtNum(F, min), @typeName(T), fmtNum(B, b.lo) }));
        if (config.max) |max| if (max > b.hi)
            @compileError(fmt("max ({s}) is above {s}'s maximum ({s})", .{ fmtNum(F, max), @typeName(T), fmtNum(B, b.hi) }));
    }
    if (config.min != null and config.max != null and config.min.? > config.max.?)
        @compileError(fmt("min ({s}) is greater than max ({s})", .{ fmtNum(F, config.min.?), fmtNum(F, config.max.?) }));

    const min: ?T = if (config.min) |m| m else null;
    const max: ?T = if (config.max) |m| m else null;

    return struct {
        const Self = @This();
        pub const Value = T;
        pub const required = config.required;

        pub fn validate(allocator: std.mem.Allocator, value: ?T) Error!Diagnostics {
            var diag: Diagnostics = .init(allocator);
            errdefer diag.deinit();
            try Self.collect(value, "", &diag);
            return diag;
        }

        pub fn collect(maybe_value: ?T, comptime path: []const u8, diag: *Diagnostics) Error!void {
            const value = maybe_value orelse {
                if (config.required) try diag.add(.{ .path = path, .message = diagnostics.required_message });
                return;
            };
            if (min) |m| if (value < m) try diag.add(.{ .path = path, .message = min_message });
            if (max) |m| if (value > m) try diag.add(.{ .path = path, .message = max_message });
            if (config.@"test") |t| if (t(value)) |message| try diag.add(.{ .path = path, .message = message });
        }
    };
}

const testing = std.testing;

fn expectMessages(comptime V: type, value: ?V.Value, expected: []const []const u8) !void {
    var diag = try V.validate(testing.allocator, value);
    defer diag.deinit();
    try testing.expectEqual(expected.len, diag.issues().len);
    for (expected, diag.issues()) |message, issue| {
        try testing.expectEqualStrings("", issue.path);
        try testing.expectEqualStrings(message, issue.message);
    }
}

fn even(value: u8) ?[]const u8 {
    return if (value % 2 == 0) null else "must be even";
}

test "no config accepts anything" {
    try expectMessages(Number(u8, .{}), 0, &.{});
    try expectMessages(Number(u8, .{}), 255, &.{});
    try expectMessages(Number(f32, .{}), std.math.inf(f32), &.{});
}

test "min and max on integers" {
    const N = Number(i16, .{ .min = -10, .max = 10 });
    try expectMessages(N, -11, &.{"must be at least -10"});
    try expectMessages(N, -10, &.{});
    try expectMessages(N, 0, &.{});
    try expectMessages(N, 10, &.{});
    try expectMessages(N, 11, &.{"must be at most 10"});
}

test "min and max on floats" {
    const N = Number(f64, .{ .min = 0.5, .max = 2.5 });
    try expectMessages(N, 0.25, &.{"must be at least 0.5"});
    try expectMessages(N, 0.5, &.{});
    try expectMessages(N, 2.5, &.{});
    try expectMessages(N, 3, &.{"must be at most 2.5"});
}

test "limits at the edges of the type's range" {
    try expectMessages(Number(u8, .{ .min = 0, .max = 255 }), 0, &.{});
    try expectMessages(Number(i8, .{ .min = -128, .max = 127 }), -128, &.{});
    try expectMessages(Number(f16, .{ .min = -65504, .max = 65504 }), 65504, &.{});
}

test "min equal to max" {
    const N = Number(u8, .{ .min = 5, .max = 5 });
    try expectMessages(N, 5, &.{});
    try expectMessages(N, 4, &.{"must be at least 5"});
}

test "custom test" {
    const N = Number(u8, .{ .@"test" = even });
    try expectMessages(N, 4, &.{});
    try expectMessages(N, 5, &.{"must be even"});
}

test "custom test runs regardless of other failures" {
    try expectMessages(Number(u8, .{ .min = 10, .@"test" = even }), 3, &.{ "must be at least 10", "must be even" });
    try expectMessages(Number(u8, .{ .max = 5, .@"test" = even }), 7, &.{ "must be at most 5", "must be even" });
    try expectMessages(Number(u8, .{ .min = 10, .@"test" = even }), 12, &.{});
}

test "required by default: null is reported" {
    try expectMessages(Number(u8, .{}), null, &.{diagnostics.required_message});
    try expectMessages(Number(u8, .{ .min = 10, .@"test" = even }), null, &.{diagnostics.required_message});
}

test "optional: null is accepted and skips other checks" {
    const N = Number(u8, .{ .required = false, .min = 10, .@"test" = even });
    try expectMessages(N, null, &.{});
    try expectMessages(N, 3, &.{ "must be at least 10", "must be even" });
    try expectMessages(N, 12, &.{});
}

test "collect uses the given path" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    try Number(u8, .{ .min = 5 }).collect(1, "user.age", &diag);
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("user.age", diag.issues()[0].path);
}

test "Value is the number type" {
    try testing.expectEqual(u8, Number(u8, .{}).Value);
    try testing.expectEqual(f32, Number(f32, .{}).Value);
}

test "typeBounds" {
    const u = typeBounds(u8).?;
    try testing.expectEqual(@as(comptime_float, 0), u.lo);
    try testing.expectEqual(@as(comptime_float, 255), u.hi);
    const i = typeBounds(i8).?;
    try testing.expectEqual(@as(comptime_float, -128), i.lo);
    try testing.expectEqual(@as(comptime_float, 127), i.hi);
    const f = typeBounds(f32).?;
    try testing.expectEqual(@as(comptime_float, std.math.floatMax(f32)), f.hi);
    try testing.expectEqual(@as(comptime_float, -std.math.floatMax(f32)), f.lo);
    try testing.expect(typeBounds(comptime_int) == null);
}

test "fmtNum" {
    try testing.expectEqualStrings("-128", comptime fmtNum(null, -128));
    try testing.expectEqualStrings("0", comptime fmtNum(f128, 0.0));
    try testing.expectEqualStrings("0.5", comptime fmtNum(f128, 0.5));
    try testing.expectEqualStrings("65504", comptime fmtNum(f16, 65504.0));
    try testing.expectEqualStrings("1e40", comptime fmtNum(f128, 1e40));
    try testing.expectEqualStrings("1e-5", comptime fmtNum(f128, 1e-5));
    try testing.expectEqualStrings("3.4028235e38", comptime fmtNum(f32, std.math.floatMax(f32)));
}

test "out of memory does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var diag = try Number(u8, .{ .min = 10, .@"test" = even }).validate(allocator, 3);
            diag.deinit();
        }
    }.run, .{});
}
