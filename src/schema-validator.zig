const diagnostics = @import("diagnostics.zig");
const validator = @import("validator.zig");
const result = @import("result.zig");
const number = @import("validators/number.zig");
const string = @import("validators/string.zig");
const array = @import("validators/array.zig");
const boolean = @import("validators/boolean.zig");
const ref = @import("validators/ref.zig");
const schema = @import("schema.zig");
const enumeration = @import("validators/enum.zig");
const unions = @import("validators/union.zig");

pub const Schema = schema.Schema;
pub const SchemaConfig = schema.SchemaConfig;
pub const Derive = @import("derive.zig").Derive;
pub const DeriveConfig = @import("derive.zig").DeriveConfig;
pub const Number = number.Number;
pub const NumberConfig = number.NumberConfig;
pub const String = string.String;
pub const StringConfig = string.StringConfig;
pub const Boolean = boolean.Boolean;
pub const BooleanConfig = boolean.BooleanConfig;
pub const Enum = enumeration.Enum;
pub const EnumConfig = enumeration.EnumConfig;
pub const Array = array.Array;
pub const ArrayConfig = array.ArrayConfig;
pub const Ref = ref.Ref;
pub const RefConfig = ref.RefConfig;
pub const Union = unions.Union;
pub const UnionConfig = unions.UnionConfig;

pub const validate = validator.validate;
pub const parseJson = validator.parseJson;
pub const parseFields = validator.parseFields;
pub const validateLeaky = validator.validateLeaky;
pub const parseJsonLeaky = validator.parseJsonLeaky;
pub const parseFieldsLeaky = validator.parseFieldsLeaky;
pub const stringify = validator.stringify;
pub const stringifyAlloc = validator.stringifyAlloc;

pub const Result = result.Result;
pub const Owned = result.Owned;
pub const Issue = diagnostics.Issue;
pub const Code = diagnostics.Code;
pub const Bound = diagnostics.Bound;
pub const Range = diagnostics.Range;
pub const Pattern = diagnostics.Pattern;
pub const English = diagnostics.English;
pub const Options = diagnostics.Options;

pub const extend = struct {
    pub const Diagnostics = diagnostics.Diagnostics;
    pub const Path = diagnostics.Path;
    pub const Error = diagnostics.Error;
    pub const SlotType = validator.SlotType;
};

const std = @import("std");
const testing = std.testing;

test {
    testing.refAllDecls(@This());
}

test "free functions work on any validator" {
    const owned = try parseJson(Array(Number(u8, .{}), .{ .max = 1 }), testing.allocator, "[1, 2]");
    defer owned.deinit();
    try testing.expectEqualDeep(Code{ .max_items = 1 }, owned.result.issues()[0].code);

    const json = try stringifyAlloc(String(.{}), testing.allocator, "hi", .{});
    defer testing.allocator.free(json);
    try testing.expectEqualStrings("\"hi\"", json);
}

fn atMostTen(value: u32) ?Code {
    return if (value > 10) .{ .max = .{ .int = 10 } } else null;
}

test "a test hook can return any code" {
    const owned = try validate(Number(u32, .{ .@"test" = atMostTen }), testing.allocator, 11);
    defer owned.deinit();
    try testing.expectEqualDeep(Code{ .max = .{ .int = 10 } }, owned.result.issues()[0].code);
}
