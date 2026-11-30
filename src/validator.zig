const std = @import("std");
const diagnostics = @import("diagnostics.zig");
const Result = @import("result.zig").Result;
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

pub fn SlotType(comptime V: type, comptime what: []const u8) type {
    if (!@hasDecl(V, "Type"))
        @compileError(what ++ " has no `Type` declaration, so its Type type cannot be derived");
    return if (isRequired(V)) V.Type else ?V.Type;
}

fn missing(comptime V: type, comptime what: []const u8, path: *const Path, diag: *Diagnostics) Error!?SlotType(V, what) {
    if (comptime isRequired(V)) {
        try diag.add(path, diagnostics.required_message);
        return null;
    }
    return @as(SlotType(V, what), null);
}

pub fn fromValueSlot(comptime V: type, comptime what: []const u8, arena: std.mem.Allocator, input: anytype, path: *const Path, diag: *Diagnostics) Error!?SlotType(V, what) {
    switch (@typeInfo(@TypeOf(input))) {
        .null => return missing(V, what, path, diag),
        .optional => {
            const present = input orelse return missing(V, what, path, diag);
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
    const present = node orelse std.json.Value.null;
    if (present == .null) return missing(V, what, path, diag);
    const value = try V.fromJson(arena, present, path, diag) orelse return null;
    return value;
}

fn createArena(allocator: std.mem.Allocator) Error!*std.heap.ArenaAllocator {
    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = .init(allocator);
    return arena;
}

fn destroyArena(arena: *std.heap.ArenaAllocator) void {
    const allocator = arena.child_allocator;
    arena.deinit();
    allocator.destroy(arena);
}

fn finish(comptime V: type, arena: *std.heap.ArenaAllocator, diag: Diagnostics, slot: ?SlotType(V, "value")) Result(V.Type) {
    const value: ?V.Type = if (!diag.isValid()) null else if (slot) |s| s else null;
    return .{ .arena = arena, .value = value, .diagnostics = diag };
}

pub fn validate(comptime V: type, allocator: std.mem.Allocator, input: anytype) Error!Result(V.Type) {
    const arena = try createArena(allocator);
    errdefer destroyArena(arena);
    const a = arena.allocator();
    var diag: Diagnostics = .init(a);
    const slot = try fromValueSlot(V, "value", a, input, &Path.root, &diag);
    return finish(V, arena, diag, slot);
}

pub fn parseJson(comptime V: type, allocator: std.mem.Allocator, input: []const u8) Error!Result(V.Type) {
    const arena = try createArena(allocator);
    errdefer destroyArena(arena);
    const a = arena.allocator();
    var diag: Diagnostics = .init(a);
    const node = std.json.parseFromSliceLeaky(std.json.Value, a, input, .{ .allocate = .alloc_always }) catch |err| {
        try diag.add(&Path.root, switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.DuplicateField => diagnostics.duplicate_key_message,
            else => diagnostics.invalid_json_message,
        });
        return finish(V, arena, diag, null);
    };
    const slot = try fromJsonSlot(V, "value", a, node, &Path.root, &diag);
    return finish(V, arena, diag, slot);
}
