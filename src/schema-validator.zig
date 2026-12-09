const diagnostics = @import("diagnostics.zig");
const number = @import("validators/number.zig");
const string = @import("validators/string.zig");
const array = @import("validators/array.zig");
const boolean = @import("validators/boolean.zig");
const ref = @import("validators/ref.zig");

pub const Schema = @import("schema.zig").Schema;

pub const Number = number.Number;
pub const NumberConfig = number.NumberConfig;
pub const String = string.String;
pub const StringConfig = string.StringConfig;
pub const RegexConfig = string.RegexConfig;
pub const Boolean = boolean.Boolean;
pub const BooleanConfig = boolean.BooleanConfig;
pub const Ref = ref.Ref;
pub const RefConfig = ref.RefConfig;
pub const Array = array.Array;
pub const ArrayConfig = array.ArrayConfig;

pub const Result = @import("result.zig").Result;
pub const LeakyResult = @import("result.zig").LeakyResult;
pub const Diagnostics = diagnostics.Diagnostics;
pub const Issue = diagnostics.Issue;
pub const Code = diagnostics.Code;
pub const Bound = diagnostics.Bound;
pub const Range = diagnostics.Range;
pub const Pattern = diagnostics.Pattern;
pub const English = diagnostics.English;
pub const Translated = diagnostics.Translated;
pub const Path = diagnostics.Path;
pub const Error = diagnostics.Error;

test {
    @import("std").testing.refAllDecls(@This());
}
