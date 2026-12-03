const std = @import("std");
const diagnostics = @import("diagnostics.zig");
const Result = @import("result.zig").Result;
const LeakyResult = @import("result.zig").LeakyResult;
const Diagnostics = diagnostics.Diagnostics;
const Error = diagnostics.Error;
const Path = diagnostics.Path;

pub fn isValidator(comptime V: type) bool {
    return switch (@typeInfo(V)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => @hasDecl(V, "Type") and @hasDecl(V, "fromValue"),
        else => false,
    };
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

pub fn SlotType(comptime V: type, comptime what: []const u8) type {
    if (!@hasDecl(V, "Type"))
        @compileError(what ++ " has no `Type` declaration, so its type cannot be derived");
    return if (isRequired(V) and !isNullable(V)) V.Type else ?V.Type;
}

pub fn undefinedSlot(comptime V: type, comptime what: []const u8, path: *const Path, diag: *Diagnostics) Error!?SlotType(V, what) {
    if (comptime isRequired(V)) {
        try diag.add(path, diagnostics.required_message);
        return null;
    }
    return @as(SlotType(V, what), null);
}

fn nullSlot(comptime V: type, comptime what: []const u8, comptime accept: bool, path: *const Path, diag: *Diagnostics) Error!?SlotType(V, what) {
    if (!accept) {
        try diag.add(path, diagnostics.null_message);
        return null;
    }
    return @as(SlotType(V, what), null);
}

pub fn fromValueSlot(comptime V: type, comptime what: []const u8, arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?SlotType(V, what) {
    // Zig has no undefined, so undefined in JSON becomes null in zig
    const accept_null = comptime isNullable(V) or !isRequired(V);
    switch (@typeInfo(@TypeOf(input))) {
        .null => return nullSlot(V, what, accept_null, path, diag),
        .optional => {
            const present = input orelse return nullSlot(V, what, accept_null, path, diag);
            const value = try V.fromValue(arena, present, path, diag) orelse return null;
            return value;
        },
        else => {
            const value = try V.fromValue(arena, input, path, diag) orelse return null;
            return value;
        },
    }
}

pub fn fromJsonSlot(comptime V: type, comptime what: []const u8, arena: std.mem.Allocator, node: ?std.json.Value, path: *const Path, diag: *Diagnostics) Error!?SlotType(V, what) {
    if (!@hasDecl(V, "fromJson"))
        @compileError(what ++ " has no `fromJson` function, so it cannot be parsed from JSON");
    const present = node orelse return undefinedSlot(V, what, path, diag);
    if (present == .null) return nullSlot(V, what, comptime isNullable(V), path, diag);
    const value = try V.fromJson(arena, present, path, diag) orelse return null;
    return value;
}

pub fn fromTextSlot(comptime V: type, comptime what: []const u8, arena: std.mem.Allocator, text: ?[]const u8, path: *const Path, diag: *Diagnostics) Error!?SlotType(V, what) {
    if (!@hasDecl(V, "fromText"))
        @compileError(what ++ " has no `fromText` function, so it cannot be parsed from text");
    const present = text orelse return undefinedSlot(V, what, path, diag);
    const value = try V.fromText(arena, present, path, diag) orelse return null;
    return value;
}

pub fn fromFieldsSlot(comptime V: type, comptime what: []const u8, arena: std.mem.Allocator, fields: anytype, name: []const u8, path: *const Path, diag: *Diagnostics) Error!?SlotType(V, what) {
    if (comptime @hasDecl(V, "fromTexts")) {
        var count: usize = 0;
        for (fields) |f| count += @intFromBool(std.mem.eql(u8, f.name, name));
        if (count == 0) return undefinedSlot(V, what, path, diag);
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
            try diag.add(path, diagnostics.repeated_message);
            return null;
        }
        found = f.value;
    };
    return fromTextSlot(V, what, arena, found, path, diag);
}

fn finish(comptime V: type, diag: Diagnostics, slot: ?SlotType(V, "value")) LeakyResult(V.Type) {
    const value: ?V.Type = if (!diag.isValid()) null else if (slot) |s| s else null;
    return .{ .value = value, .diagnostics = diag };
}

pub fn validateLeaky(comptime V: type, arena: std.mem.Allocator, input: anytype) Error!LeakyResult(V.Type) {
    var diag: Diagnostics = .init(arena);
    const slot = try fromValueSlot(V, "value", arena, input, &Path.root, &diag);
    return finish(V, diag, slot);
}

pub fn parseJsonLeaky(comptime V: type, arena: std.mem.Allocator, input: []const u8) Error!LeakyResult(V.Type) {
    var diag: Diagnostics = .init(arena);
    const node = std.json.parseFromSliceLeaky(std.json.Value, arena, input, .{ .allocate = .alloc_always }) catch |err| {
        try diag.add(&Path.root, switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.DuplicateField => diagnostics.duplicate_key_message,
            else => diagnostics.invalid_json_message,
        });
        return finish(V, diag, null);
    };
    const slot = try fromJsonSlot(V, "value", arena, node, &Path.root, &diag);
    return finish(V, diag, slot);
}

pub fn parseFieldsLeaky(comptime V: type, arena: std.mem.Allocator, fields: anytype) Error!LeakyResult(V.Type) {
    var diag: Diagnostics = .init(arena);
    const value = try V.fromFields(arena, fields, &Path.root, &diag);
    return finish(V, diag, value);
}

/// Runs a `*Leaky` function in an arena the returned `Result` owns.
fn owned(comptime V: type, allocator: std.mem.Allocator, comptime leaky: anytype, input: anytype) Error!Result(V.Type) {
    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = .init(allocator);
    errdefer {
        arena.deinit();
        allocator.destroy(arena);
    }
    const r = try leaky(V, arena.allocator(), input);
    return .{ .arena = arena, .value = r.value, .diagnostics = r.diagnostics };
}

pub fn validate(comptime V: type, allocator: std.mem.Allocator, input: anytype) Error!Result(V.Type) {
    return owned(V, allocator, validateLeaky, input);
}

pub fn parseJson(comptime V: type, allocator: std.mem.Allocator, input: []const u8) Error!Result(V.Type) {
    return owned(V, allocator, parseJsonLeaky, input);
}

pub fn parseFields(comptime V: type, allocator: std.mem.Allocator, fields: anytype) Error!Result(V.Type) {
    return owned(V, allocator, parseFieldsLeaky, fields);
}

const Stringify = std.json.Stringify;

/// The validator decides the JSON type: `[]const u8` is a string for `String`, an array for `Array(Number(u8, ...))`.
pub fn writeJson(comptime V: type, value: V.Type, jw: *Stringify) Stringify.Error!void {
    if (comptime @hasDecl(V, "writeJson")) return V.writeJson(value, jw);
    return jw.write(value);
}

pub fn writeJsonSlot(comptime V: type, comptime what: []const u8, value: SlotType(V, what), jw: *Stringify) Stringify.Error!void {
    if (comptime @typeInfo(SlotType(V, what)) == .optional and SlotType(V, what) != V.Type) {
        const present = value orelse return jw.write(null);
        return writeJson(V, present, jw);
    }
    return writeJson(V, value, jw);
}

pub fn stringify(comptime V: type, value: V.Type, options: Stringify.Options, writer: *std.Io.Writer) Stringify.Error!void {
    var jw: Stringify = .{ .writer = writer, .options = options };
    try writeJson(V, value, &jw);
}

pub fn stringifyAlloc(comptime V: type, allocator: std.mem.Allocator, value: V.Type, options: Stringify.Options) error{OutOfMemory}![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    stringify(V, value, options, &out.writer) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}
