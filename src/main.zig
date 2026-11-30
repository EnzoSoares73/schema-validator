const std = @import("std");
const schema = @import("schema.zig");

const User = schema.Schema(.{
    .age = schema.Number(u8, .{ .min = 18 }),
    .score = schema.Number(f32, .{ .min = 0, .max = 1 }),
});

pub fn main() !void {
    var gpa: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const user = .{ .age = @as(u8, 16), .score = @as(f32, 1.5) };
    var result = try User.validate(allocator, user);
    defer result.deinit();

    if (result.isValid()) {
        std.debug.print("valid\n", .{});
        return;
    }
    for (result.issues()) |issue| {
        std.debug.print("{s}: {s}\n", .{ issue.path, issue.message });
    }
}
