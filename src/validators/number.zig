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
        min: ?Limit = null,
        max: ?Limit = null,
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

        pub fn validate(allocator: std.mem.Allocator, value: T) Error!Diagnostics {
            var diag: Diagnostics = .init(allocator);
            errdefer diag.deinit();
            try Self.collect(value, "", &diag);
            return diag;
        }

        pub fn collect(value: T, comptime path: []const u8, diag: *Diagnostics) Error!void {
            if (min) |m| if (value < m) return diag.add(.{ .path = path, .message = min_message });
            if (max) |m| if (value > m) return diag.add(.{ .path = path, .message = max_message });
        }
    };
}
