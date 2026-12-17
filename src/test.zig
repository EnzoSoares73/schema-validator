const std = @import("std");

test {
    _ = @import("schema-validator.zig");
    _ = @import("schema.zig");
    _ = @import("diagnostics.zig");
    _ = @import("result.zig");
    _ = @import("validators/number.zig");
    _ = @import("validators/string.zig");
    _ = @import("validators/array.zig");
    _ = @import("validators/boolean.zig");
    _ = @import("validators/enum.zig");
    _ = @import("validators/ref.zig");
    _ = @import("validators/union.zig");
    _ = @import("derive.zig");
    _ = @import("validator.zig");
    _ = @import("testing.zig");

    std.testing.refAllDecls(@This());
}
