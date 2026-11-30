const std = @import("std");

test {
    _ = @import("schema.zig");
    _ = @import("diagnostics.zig");
    _ = @import("validators/number.zig");
    _ = @import("validators/string.zig");

    std.testing.refAllDecls(@This());
}
