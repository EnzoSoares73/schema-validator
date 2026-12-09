const std = @import("std");
const diagnostics = @import("diagnostics.zig");
const result = @import("result.zig");
const Result = result.Result;
const Owned = result.Owned;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;
const Path = diagnostics.Path;

pub fn isValidator(comptime V: type) bool {
    return switch (@typeInfo(V)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => @hasDecl(V, "Type") and @hasDecl(V, "fromValue"),
        else => false,
    };
}

pub fn assertValidator(comptime V: type) void {
    if (!isValidator(V))
        @compileError("expected a validator type (a type with `Type` and `fromValue` declarations), got " ++ @typeName(V));
}

pub fn isRequired(comptime V: type) bool {
    return !@hasDecl(V, "required") or V.required;
}

pub fn isNullable(comptime V: type) bool {
    return @hasDecl(V, "nullable") and V.nullable;
}

// A null default needs the field's type fully resolved, which a recursive edge can't
// provide while its own schema is still being built.
pub fn isRecursive(comptime V: type) bool {
    return @hasDecl(V, "recursive") and V.recursive;
}

pub fn SlotType(comptime V: type) type {
    return if (isRequired(V) and !isNullable(V)) V.Type else ?V.Type;
}

pub fn undefinedSlot(comptime V: type, path: *const Path, diag: *Diagnostics) Error!?SlotType(V) {
    if (comptime isRequired(V)) {
        try diag.add(path, .required);
        return null;
    }
    return @as(SlotType(V), null);
}

fn nullSlot(comptime V: type, comptime accept: bool, path: *const Path, diag: *Diagnostics) Error!?SlotType(V) {
    if (!accept) {
        try diag.add(path, .null_value);
        return null;
    }
    return @as(SlotType(V), null);
}

pub fn fromValueSlot(comptime V: type, arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?SlotType(V) {
    // Zig has no undefined, so undefined in JSON becomes null in zig
    const accept_null = comptime isNullable(V) or !isRequired(V);
    const present = switch (@typeInfo(@TypeOf(input))) {
        .null => return nullSlot(V, accept_null, path, diag),
        .optional => input orelse return nullSlot(V, accept_null, path, diag),
        else => input,
    };
    const value = try V.fromValue(arena, present, path, diag) orelse return null;
    return value;
}

pub fn fromJsonSlot(comptime V: type, arena: std.mem.Allocator, node: ?std.json.Value, path: *const Path, diag: *Diagnostics) Error!?SlotType(V) {
    if (!@hasDecl(V, "fromJson"))
        @compileError(@typeName(V) ++ " has no `fromJson` function, so it cannot be parsed from JSON");
    const present = node orelse return undefinedSlot(V, path, diag);
    if (present == .null) return nullSlot(V, comptime isNullable(V), path, diag);
    const value = try V.fromJson(arena, present, path, diag) orelse return null;
    return value;
}

pub fn fromTextSlot(comptime V: type, arena: std.mem.Allocator, text: ?[]const u8, path: *const Path, diag: *Diagnostics) Error!?SlotType(V) {
    if (!@hasDecl(V, "fromText"))
        @compileError(@typeName(V) ++ " has no `fromText` function, so it cannot be parsed from text");
    const present = text orelse return undefinedSlot(V, path, diag);
    const value = try V.fromText(arena, present, path, diag) orelse return null;
    return value;
}

pub fn fromFieldsSlot(comptime V: type, arena: std.mem.Allocator, fields: anytype, name: []const u8, path: *const Path, diag: *Diagnostics) Error!?SlotType(V) {
    if (comptime @hasDecl(V, "fromTexts")) {
        var count: usize = 0;
        for (fields) |f| count += @intFromBool(std.mem.eql(u8, f.name, name));
        if (count == 0) return undefinedSlot(V, path, diag);
        const texts = try arena.alloc([]const u8, count);
        var i: usize = 0;
        for (fields) |f| if (std.mem.eql(u8, f.name, name)) {
            texts[i] = f.value;
            i += 1;
        };
        const value = try V.fromTexts(arena, texts, path, diag) orelse return null;
        return value;
    }
    var found: ?[]const u8 = null;
    for (fields) |f| if (std.mem.eql(u8, f.name, name)) {
        if (found != null) {
            try diag.add(path, .repeated);
            return null;
        }
        found = f.value;
    };
    return fromTextSlot(V, arena, found, path, diag);
}

fn finish(comptime V: type, diag: Diagnostics, slot: ?SlotType(V)) Result(SlotType(V)) {
    if (diag.isValid()) if (slot) |s| return .{ .ok = s };
    return .{ .invalid = diag.issues() };
}

pub fn validateLeaky(comptime V: type, arena: std.mem.Allocator, input: anytype) Error!Result(SlotType(V)) {
    comptime assertValidator(V);
    var diag: Diagnostics = .init(arena);
    const slot = try fromValueSlot(V, arena, input, &Path.root, &diag);
    return finish(V, diag, slot);
}

pub fn parseJsonLeaky(comptime V: type, arena: std.mem.Allocator, input: []const u8) Error!Result(SlotType(V)) {
    comptime assertValidator(V);
    var diag: Diagnostics = .init(arena);
    const node = std.json.parseFromSliceLeaky(std.json.Value, arena, input, .{ .allocate = .alloc_always }) catch |err| {
        try diag.add(&Path.root, switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.DuplicateField => .duplicate_key,
            else => .invalid_json,
        });
        return finish(V, diag, null);
    };
    const slot = try fromJsonSlot(V, arena, node, &Path.root, &diag);
    return finish(V, diag, slot);
}

pub fn parseFieldsLeaky(comptime V: type, arena: std.mem.Allocator, fields: anytype) Error!Result(SlotType(V)) {
    comptime assertValidator(V);
    if (!@hasDecl(V, "fromFields"))
        @compileError(@typeName(V) ++ " has no `fromFields` function; only a Schema can parse fields");
    var diag: Diagnostics = .init(arena);
    const value = try V.fromFields(arena, fields, &Path.root, &diag);
    return finish(V, diag, value);
}

fn owned(comptime V: type, allocator: std.mem.Allocator, comptime leaky: anytype, input: anytype) Error!Owned(SlotType(V)) {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    errdefer arena.deinit();
    const r = try leaky(V, arena.allocator(), input);
    return .{ .arena = arena, .result = r };
}

pub fn validate(comptime V: type, allocator: std.mem.Allocator, input: anytype) Error!Owned(SlotType(V)) {
    return owned(V, allocator, validateLeaky, input);
}

pub fn parseJson(comptime V: type, allocator: std.mem.Allocator, input: []const u8) Error!Owned(SlotType(V)) {
    return owned(V, allocator, parseJsonLeaky, input);
}

pub fn parseFields(comptime V: type, allocator: std.mem.Allocator, fields: anytype) Error!Owned(SlotType(V)) {
    return owned(V, allocator, parseFieldsLeaky, fields);
}

const Stringify = std.json.Stringify;

// The validator decides the JSON type: `[]const u8` is a string for `String`, an array for `Array(Number(u8, ...))`.
pub fn writeJson(comptime V: type, value: V.Type, jw: *Stringify) Stringify.Error!void {
    if (comptime @hasDecl(V, "writeJson")) return V.writeJson(value, jw);
    return jw.write(value);
}

pub fn writeJsonSlot(comptime V: type, value: SlotType(V), jw: *Stringify) Stringify.Error!void {
    if (comptime SlotType(V) != V.Type) {
        const present = value orelse return jw.write(null);
        return writeJson(V, present, jw);
    }
    return writeJson(V, value, jw);
}

pub fn stringify(comptime V: type, value: V.Type, options: Stringify.Options, writer: *std.Io.Writer) Stringify.Error!void {
    comptime assertValidator(V);
    var jw: Stringify = .{ .writer = writer, .options = options };
    try writeJson(V, value, &jw);
}

pub fn stringifyAlloc(comptime V: type, allocator: std.mem.Allocator, value: V.Type, options: Stringify.Options) error{OutOfMemory}![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    stringify(V, value, options, &out.writer) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}
