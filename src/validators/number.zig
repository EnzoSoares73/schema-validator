const std = @import("std");
const fmt = std.fmt.comptimePrint;
const diagnostics = @import("../diagnostics.zig");
const validator = @import("../validator.zig");
const Result = @import("../result.zig").Result;
const LeakyResult = @import("../result.zig").LeakyResult;
const Diagnostics = diagnostics.Diagnostics;
const Path = diagnostics.Path;
const Error = diagnostics.Error;

pub fn NumberConfig(comptime T: type) type {
    const Limit = switch (@typeInfo(T)) {
        .int, .comptime_int => comptime_int,
        .float, .comptime_float => comptime_float,
        else => @compileError("Number expects a numeric type, got " ++ @typeName(T)),
    };
    return struct {
        required: bool = true,
        nullable: bool = false,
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

fn bound(comptime T: type, comptime x: anytype) diagnostics.Bound {
    return switch (@typeInfo(T)) {
        .int, .comptime_int => .{ .int = x },
        else => .{ .float = x },
    };
}

const ConvertError = error{ NotANumber, NotAnInteger, OutOfRange };

fn intFromFloat(comptime T: type, x: f128) ConvertError!T {
    if (!std.math.isFinite(x)) return error.OutOfRange;
    if (@trunc(x) != x) return error.NotAnInteger;
    const lo: f128 = std.math.minInt(T);
    const hi_exclusive: f128 = std.math.maxInt(T) + 1;
    if (x < lo or x >= hi_exclusive) return error.OutOfRange;
    return @intFromFloat(x);
}

fn floatFromFloat(comptime T: type, x: f128) ConvertError!T {
    if (!std.math.isFinite(x) or @abs(x) > std.math.floatMax(T)) return error.OutOfRange;
    return @floatCast(x);
}

fn fromFloat(comptime T: type, x: f128) ConvertError!T {
    return switch (@typeInfo(T)) {
        .int => intFromFloat(T, x),
        else => floatFromFloat(T, x),
    };
}

fn intFromJson(comptime T: type, node: std.json.Value) ConvertError!T {
    return switch (node) {
        .integer => |i| std.math.cast(T, i) orelse error.OutOfRange,
        .float => |x| intFromFloat(T, x),
        .number_string => |s| std.fmt.parseInt(T, s, 10) catch error.OutOfRange,
        else => error.NotANumber,
    };
}

fn floatFromJson(comptime T: type, node: std.json.Value) ConvertError!T {
    return switch (node) {
        .integer => |i| floatFromFloat(T, @floatFromInt(i)),
        .float => |x| floatFromFloat(T, x),
        .number_string => |s| floatFromFloat(T, std.fmt.parseFloat(f128, s) catch return error.NotANumber),
        else => error.NotANumber,
    };
}

/// `[+-]digits[.digits][(e|E)[+-]digits]`: stricter than `std.fmt`, which also takes
/// underscores, hex, "inf" and "nan".
fn isDecimal(text: []const u8) bool {
    var i: usize = 0;
    if (i < text.len and (text[i] == '+' or text[i] == '-')) i += 1;
    const int_start = i;
    while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
    if (i == int_start) return false;
    if (i < text.len and text[i] == '.') {
        i += 1;
        const frac_start = i;
        while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
        if (i == frac_start) return false;
    }
    if (i < text.len and (text[i] == 'e' or text[i] == 'E')) {
        i += 1;
        if (i < text.len and (text[i] == '+' or text[i] == '-')) i += 1;
        const exp_start = i;
        while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
        if (i == exp_start) return false;
    }
    return i == text.len;
}

fn numberFromText(comptime T: type, text: []const u8) ConvertError!T {
    if (!isDecimal(text)) return error.NotANumber;
    if (@typeInfo(T) == .int) {
        if (std.fmt.parseInt(T, text, 10)) |v| return v else |_| {}
    }
    return fromFloat(T, std.fmt.parseFloat(f128, text) catch return error.NotANumber);
}

fn fromNumber(comptime T: type, input: anytype) ConvertError!T {
    const I = @TypeOf(input);
    if (I == T) return input;
    return switch (@typeInfo(I)) {
        .comptime_int => if (@typeInfo(T) == .int)
            (if (comptime input >= std.math.minInt(T) and input <= std.math.maxInt(T)) @as(T, input) else error.OutOfRange)
        else
            floatFromFloat(T, input),
        .comptime_float => fromFloat(T, input),
        .int => if (@typeInfo(T) == .int)
            (std.math.cast(T, input) orelse error.OutOfRange)
        else
            floatFromFloat(T, @floatFromInt(input)),
        .float => fromFloat(T, input),
        else => @compileError("cannot convert " ++ @typeName(I) ++ " to " ++ @typeName(T)),
    };
}

pub fn Number(comptime T: type, comptime config: NumberConfig(T)) type {
    const F = switch (@typeInfo(T)) {
        .float, .comptime_float => f128,
        else => null,
    };
    const B = if (@typeInfo(T) == .float) T else F;

    if (@typeInfo(T) == .int and (@typeInfo(T).int.bits > 128 or (@typeInfo(T).int.bits == 128 and @typeInfo(T).int.signedness == .unsigned)))
        @compileError("Number supports integers that fit in i128, got " ++ @typeName(T));
    if (typeBounds(T)) |b| {
        if (config.min) |min| if (min < b.lo)
            @compileError(fmt("min ({s}) is below {s}'s minimum ({s})", .{ fmtNum(F, min), @typeName(T), fmtNum(B, b.lo) }));
        if (config.max) |max| if (max > b.hi)
            @compileError(fmt("max ({s}) is above {s}'s maximum ({s})", .{ fmtNum(F, max), @typeName(T), fmtNum(B, b.hi) }));
    }
    if (config.min != null and config.max != null and config.min.? > config.max.?)
        @compileError(fmt("min ({s}) is greater than max ({s})", .{ fmtNum(F, config.min.?), fmtNum(F, config.max.?) }));

    const range: diagnostics.Range = switch (@typeInfo(T)) {
        .int => .{ .min = .{ .int = std.math.minInt(T) }, .max = .{ .int = std.math.maxInt(T) } },
        .float => .{ .min = .{ .float = -std.math.floatMax(T) }, .max = .{ .float = std.math.floatMax(T) } },
        else => undefined,
    };

    const min: ?T = if (config.min) |m| m else null;
    const max: ?T = if (config.max) |m| m else null;

    return struct {
        const Self = @This();
        pub const Type = T;
        pub const required = config.required;
        pub const nullable = config.nullable;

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

        pub fn fromValue(arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?Type {
            _ = arena;
            return convertAndCheck(fromNumber(T, input), path, diag);
        }

        pub fn fromText(arena: std.mem.Allocator, text: []const u8, path: *const Path, diag: *Diagnostics) Error!?Type {
            _ = arena;
            return convertAndCheck(numberFromText(T, text), path, diag);
        }

        fn check(value: T, path: *const Path, diag: *Diagnostics) Error!void {
            if (min) |m| if (value < m) try diag.add(path, .{ .min = bound(T, config.min.?) });
            if (max) |m| if (value > m) try diag.add(path, .{ .max = bound(T, config.max.?) });
            if (config.@"test") |t| if (t(value)) |message| try diag.add(path, .{ .custom = message });
        }

        pub fn fromJson(arena: std.mem.Allocator, node: std.json.Value, path: *const Path, diag: *Diagnostics) Error!?T {
            _ = arena;
            return convertAndCheck(switch (@typeInfo(T)) {
                .int => intFromJson(T, node),
                .float => floatFromJson(T, node),
                else => @compileError("cannot parse JSON into " ++ @typeName(T)),
            }, path, diag);
        }

        fn convertAndCheck(converted: ConvertError!T, path: *const Path, diag: *Diagnostics) Error!?T {
            const value = converted catch |err| {
                try diag.add(path, switch (err) {
                    error.NotANumber => .not_number,
                    error.NotAnInteger => .not_integer,
                    error.OutOfRange => .{ .out_of_range = range },
                });
                return null;
            };
            try check(value, path, diag);
            return value;
        }
    };
}

const testing = std.testing;

fn expectMessages(comptime V: type, value: ?V.Type, expected: []const diagnostics.Code) !void {
    var diag = try V.validate(testing.allocator, value);
    defer diag.deinit();
    try testing.expectEqual(expected.len, diag.issues().len);
    for (expected, diag.issues()) |message, issue| {
        try testing.expectEqualStrings("", issue.path);
        try testing.expectEqualDeep(message, issue.code);
    }
}

fn floatRange(comptime T: type) diagnostics.Code {
    return .{ .out_of_range = .{ .min = .{ .float = -std.math.floatMax(T) }, .max = .{ .float = std.math.floatMax(T) } } };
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
    try expectMessages(N, -11, &.{.{ .min = .{ .int = -10 } }});
    try expectMessages(N, -10, &.{});
    try expectMessages(N, 0, &.{});
    try expectMessages(N, 10, &.{});
    try expectMessages(N, 11, &.{.{ .max = .{ .int = 10 } }});
}

test "min and max on floats" {
    const N = Number(f64, .{ .min = 0.5, .max = 2.5 });
    try expectMessages(N, 0.25, &.{.{ .min = .{ .float = 0.5 } }});
    try expectMessages(N, 0.5, &.{});
    try expectMessages(N, 2.5, &.{});
    try expectMessages(N, 3, &.{.{ .max = .{ .float = 2.5 } }});
}

test "limits at the edges of the type's range" {
    try expectMessages(Number(u8, .{ .min = 0, .max = 255 }), 0, &.{});
    try expectMessages(Number(i8, .{ .min = -128, .max = 127 }), -128, &.{});
    try expectMessages(Number(f16, .{ .min = -65504, .max = 65504 }), 65504, &.{});
}

test "min equal to max" {
    const N = Number(u8, .{ .min = 5, .max = 5 });
    try expectMessages(N, 5, &.{});
    try expectMessages(N, 4, &.{.{ .min = .{ .int = 5 } }});
}

test "custom test" {
    const N = Number(u8, .{ .@"test" = even });
    try expectMessages(N, 4, &.{});
    try expectMessages(N, 5, &.{.{ .custom = "must be even" }});
}

test "custom test runs regardless of other failures" {
    try expectMessages(Number(u8, .{ .min = 10, .@"test" = even }), 3, &.{ .{ .min = .{ .int = 10 } }, .{ .custom = "must be even" } });
    try expectMessages(Number(u8, .{ .max = 5, .@"test" = even }), 7, &.{ .{ .max = .{ .int = 5 } }, .{ .custom = "must be even" } });
    try expectMessages(Number(u8, .{ .min = 10, .@"test" = even }), 12, &.{});
}

test "not nullable by default: null is reported" {
    try expectMessages(Number(u8, .{}), null, &.{.null_value});
    try expectMessages(Number(u8, .{ .min = 10, .@"test" = even }), null, &.{.null_value});
}

test "optional: null is accepted and skips other checks" {
    const N = Number(u8, .{ .required = false, .min = 10, .@"test" = even });
    try expectMessages(N, null, &.{});
    try expectMessages(N, 3, &.{ .{ .min = .{ .int = 10 } }, .{ .custom = "must be even" } });
    try expectMessages(N, 12, &.{});
}

test "fromValue uses the given path" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    const user = Path.root.field("user");
    const age = user.field("age");
    try testing.expectEqual(@as(?u8, 1), try Number(u8, .{ .min = 5 }).fromValue(arena.allocator(), 1, &age, &diag));
    try testing.expectEqual(@as(usize, 1), diag.issues().len);
    try testing.expectEqualStrings("user.age", diag.issues()[0].path);
}

test "validate returns the value" {
    const N = Number(u8, .{ .min = 5 });
    var ok = try N.validate(testing.allocator, 7);
    defer ok.deinit();
    try testing.expectEqual(@as(?u8, 7), ok.value);
    var bad = try N.validate(testing.allocator, 3);
    defer bad.deinit();
    try testing.expectEqual(@as(?u8, null), bad.value);
}

test "validate accepts any input that coerces to the type" {
    var result = try Number(u16, .{}).validate(testing.allocator, @as(u8, 200));
    defer result.deinit();
    try testing.expectEqual(@as(?u16, 200), result.value);
}

fn expectFromValue(comptime T: type, input: anytype, expected: ?T, code: ?diagnostics.Code) !void {
    var result = try Number(T, .{}).validate(testing.allocator, input);
    defer result.deinit();
    try testing.expectEqual(expected, result.value);
    if (code) |m| {
        try testing.expectEqual(@as(usize, 1), result.issues().len);
        try testing.expectEqualDeep(m, result.issues()[0].code);
    } else try testing.expect(result.isValid());
}

test "validate converts numbers with the same rules as JSON" {
    try expectFromValue(u8, 255, 255, null);
    try expectFromValue(u8, 300, null, .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } });
    try expectFromValue(u8, -1, null, .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } });
    try expectFromValue(u8, @as(u32, 300), null, .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } });
    try expectFromValue(i8, @as(i64, -128), -128, null);
    try expectFromValue(u8, 2.0, 2, null);
    try expectFromValue(u8, 2.5, null, .not_integer);
    try expectFromValue(u8, @as(f64, 256), null, .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } });
    try expectFromValue(u8, std.math.nan(f32), null, .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } });
    try expectFromValue(f32, 1, 1, null);
    try expectFromValue(f32, @as(u64, 1 << 40), 1 << 40, null);
    try expectFromValue(f32, @as(f64, 1e39), null, floatRange(f32));
    try expectFromValue(f32, 1e39, null, floatRange(f32));
    try expectFromValue(f16, std.math.inf(f64), null, floatRange(f16));
    try expectFromValue(f64, @as(f16, 0.5), 0.5, null);
}

test "parseJson on a bare number" {
    const N = Number(u8, .{ .max = 10 });
    var ok = try N.parseJson(testing.allocator, "7");
    defer ok.deinit();
    try testing.expectEqual(@as(?u8, 7), ok.value);
    var bad = try N.parseJson(testing.allocator, "11");
    defer bad.deinit();
    try testing.expectEqual(@as(?u8, null), bad.value);
    try testing.expectEqualDeep(@as(diagnostics.Code, .{ .max = .{ .int = 10 } }), bad.issues()[0].code);
}

test "optional at the root: null is valid with no value" {
    var result = try Number(u8, .{ .required = false }).validate(testing.allocator, null);
    defer result.deinit();
    try testing.expect(result.isValid());
    try testing.expectEqual(@as(?u8, null), result.value);
}

test "Type is the number type" {
    try testing.expectEqual(u8, Number(u8, .{}).Type);
    try testing.expectEqual(f32, Number(f32, .{}).Type);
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

fn expectJson(comptime V: type, json: []const u8, expected: ?V.Type, messages: []const diagnostics.Code) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const node = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    var diag: Diagnostics = .init(a);
    try testing.expectEqual(expected, try V.fromJson(a, node, &Path.root, &diag));
    try testing.expectEqual(messages.len, diag.issues().len);
    for (messages, diag.issues()) |message, issue| try testing.expectEqualDeep(message, issue.code);
}

test "fromJson converts integers" {
    try expectJson(Number(u8, .{}), "0", 0, &.{});
    try expectJson(Number(u8, .{}), "255", 255, &.{});
    try expectJson(Number(i8, .{}), "-128", -128, &.{});
    try expectJson(Number(u64, .{}), "18446744073709551615", std.math.maxInt(u64), &.{});
    try expectJson(Number(i64, .{}), "-9223372036854775808", std.math.minInt(i64), &.{});
}

test "fromJson reports integers outside the type's range" {
    try expectJson(Number(u8, .{}), "256", null, &.{.{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } }});
    try expectJson(Number(u32, .{}), "-1", null, &.{.{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 4294967295 } } }});
    try expectJson(Number(i8, .{}), "-129", null, &.{.{ .out_of_range = .{ .min = .{ .int = -128 }, .max = .{ .int = 127 } } }});
    try expectJson(Number(u64, .{}), "18446744073709551616", null, &.{.{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 18446744073709551615 } } }});
    try expectJson(Number(u8, .{}), "1e400", null, &.{.{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } }});
}

test "fromJson accepts whole floats for integers" {
    try expectJson(Number(u8, .{}), "2.0", 2, &.{});
    try expectJson(Number(i8, .{}), "-1e2", -100, &.{});
    try expectJson(Number(u8, .{}), "2.5", null, &.{.not_integer});
    try expectJson(Number(u8, .{}), "256.0", null, &.{.{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } }});
    try expectJson(Number(u8, .{}), "-0.0", 0, &.{});
    try expectJson(Number(u64, .{}), "1.8446744073709552e19", null, &.{.{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 18446744073709551615 } } }});
}

test "fromJson converts floats" {
    try expectJson(Number(f64, .{}), "1.5", 1.5, &.{});
    try expectJson(Number(f32, .{}), "3", 3, &.{});
    try expectJson(Number(f32, .{}), "-2.25e2", -225, &.{});
    try expectJson(Number(f32, .{}), "100000000000000000000", 1e20, &.{});
}

test "fromJson reports floats outside the type's range" {
    try expectJson(Number(f32, .{}), "1e39", null, &.{floatRange(f32)});
    try expectJson(Number(f16, .{}), "-70000", null, &.{floatRange(f16)});
    try expectJson(Number(f64, .{}), "1e400", null, &.{floatRange(f64)});
}

test "fromJson reports non-numbers" {
    try expectJson(Number(u8, .{}), "\"5\"", null, &.{.not_number});
    try expectJson(Number(f32, .{}), "true", null, &.{.not_number});
    try expectJson(Number(u8, .{}), "[1]", null, &.{.not_number});
    try expectJson(Number(u8, .{}), "{}", null, &.{.not_number});
}

test "nullable" {
    try expectMessages(Number(u8, .{ .nullable = true, .min = 10 }), null, &.{});
    try expectMessages(Number(u8, .{ .nullable = true, .min = 10 }), 3, &.{.{ .min = .{ .int = 10 } }});
    try testing.expectEqual(?u8, @import("../validator.zig").SlotType(Number(u8, .{ .nullable = true }), "x"));
    try testing.expectEqual(u8, @import("../validator.zig").SlotType(Number(u8, .{}), "x"));
}

test "parseJson on a bare null" {
    var rejected = try Number(u8, .{}).parseJson(testing.allocator, "null");
    defer rejected.deinit();
    try testing.expectEqualDeep(@as(diagnostics.Code, .null_value), rejected.issues()[0].code);
    var accepted = try Number(u8, .{ .nullable = true }).parseJson(testing.allocator, "null");
    defer accepted.deinit();
    try testing.expect(accepted.isValid());
    try testing.expectEqual(@as(?u8, null), accepted.value);
}

test "fromJson validates the converted value" {
    const N = Number(u8, .{ .min = 18, .@"test" = even });
    try expectJson(N, "20", 20, &.{});
    try expectJson(N, "17", 17, &.{ .{ .min = .{ .int = 18 } }, .{ .custom = "must be even" } });
    try expectJson(N, "300", null, &.{.{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } }});
}

test "out of memory does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var diag = try Number(u8, .{ .min = 10, .@"test" = even }).validate(allocator, 3);
            diag.deinit();
        }
    }.run, .{});
}

fn expectText(comptime V: type, text: []const u8, expected: ?V.Type, messages: []const diagnostics.Code) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    try testing.expectEqual(expected, try V.fromText(arena.allocator(), text, &Path.root, &diag));
    try testing.expectEqual(messages.len, diag.issues().len);
    for (messages, diag.issues()) |message, issue| try testing.expectEqualDeep(message, issue.code);
}

test "fromText converts decimal strings" {
    try expectText(Number(u8, .{}), "0", 0, &.{});
    try expectText(Number(u8, .{}), "+255", 255, &.{});
    try expectText(Number(i8, .{}), "-128", -128, &.{});
    try expectText(Number(u8, .{}), "2.0", 2, &.{});
    try expectText(Number(u16, .{}), "1e3", 1000, &.{});
    try expectText(Number(u64, .{}), "18446744073709551615", std.math.maxInt(u64), &.{});
    try expectText(Number(f64, .{}), "-2.25E2", -225, &.{});
    try expectText(Number(f32, .{}), "0.5", 0.5, &.{});
}

test "fromText reports values outside the type" {
    try expectText(Number(u8, .{}), "256", null, &.{.{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } }});
    try expectText(Number(u8, .{}), "-1", null, &.{.{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } }});
    try expectText(Number(u64, .{}), "18446744073709551616", null, &.{.{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 18446744073709551615 } } }});
    try expectText(Number(u8, .{}), "2.5", null, &.{.not_integer});
    try expectText(Number(f16, .{}), "1e400", null, &.{floatRange(f16)});
    try expectText(Number(u8, .{ .min = 10 }), "3", 3, &.{.{ .min = .{ .int = 10 } }});
}

test "fromText rejects anything that is not a plain decimal" {
    for ([_][]const u8{ "", " 1", "1 ", "1_000", "0x10", "inf", "nan", "-", "1.", ".5", "1e", "1e+", "abc", "++1" }) |text| {
        try expectText(Number(u32, .{}), text, null, &.{.not_number});
        try expectText(Number(f64, .{}), text, null, &.{.not_number});
    }
}
