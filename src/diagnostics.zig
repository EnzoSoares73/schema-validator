const std = @import("std");

pub const Error = std.mem.Allocator.Error;

pub const Path = struct {
    parent: ?*const Path = null,
    segment: ?Segment = null,
    depth: usize = 0,

    pub const Segment = union(enum) {
        field: []const u8,
        index: usize,
    };

    pub const root: Path = .{};

    pub fn field(self: *const Path, name: []const u8) Path {
        return .{ .parent = self, .segment = .{ .field = name }, .depth = self.depth };
    }

    pub fn index(self: *const Path, i: usize) Path {
        return .{ .parent = self, .segment = .{ .index = i }, .depth = self.depth };
    }

    pub fn deeper(self: *const Path) Path {
        var path = self.*;
        path.depth += 1;
        return path;
    }

    pub fn format(self: *const Path, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const parent = self.parent orelse return;
        try parent.format(w);
        const segment = self.segment orelse return;
        switch (segment) {
            .field => |name| {
                if (parent.segment != null) try w.writeByte('.');
                try w.writeAll(name);
            },
            .index => |i| try w.print("[{d}]", .{i}),
        }
    }
};

pub const Bound = union(enum) {
    int: i128,
    float: f128,

    pub fn format(self: Bound, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self) {
            .int => |i| try w.print("{d}", .{i}),
            .float => |x| {
                const a = @abs(x);
                if (a == 0 or (a >= 1e-4 and a < 1e9)) return w.print("{d}", .{x});
                inline for (.{ f16, f32, f64, f80 }) |F| {
                    if (a <= std.math.floatMax(F)) {
                        const narrow: F = @floatCast(x);
                        if (@as(f128, narrow) == x) return w.print("{e}", .{narrow});
                    }
                }
                try w.print("{e}", .{x});
            },
        }
    }
};

pub const Range = struct {
    min: Bound,
    max: Bound,
};

pub const Pattern = struct {
    pattern: []const u8,
    message: ?[]const u8 = null,
};

pub const Code = union(enum) {
    required,
    null_value,
    invalid_json,
    duplicate_key,
    not_object,
    not_string,
    not_number,
    not_integer,
    not_boolean,
    not_array,
    invalid_utf8,
    too_deep,
    repeated,
    out_of_range: Range,
    min: Bound,
    max: Bound,
    min_length: usize,
    max_length: usize,
    min_items: usize,
    max_items: usize,
    equals: bool,
    pattern: Pattern,
    one_of: []const []const u8,
    not_one_of: []const []const u8,
    custom: []const u8,

    pub fn format(self: Code, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (self) {
            .required => try w.writeAll("is required"),
            .null_value => try w.writeAll("must not be null"),
            .invalid_json => try w.writeAll("must be valid JSON"),
            .duplicate_key => try w.writeAll("must not have duplicate keys"),
            .not_object => try w.writeAll("must be an object"),
            .not_string => try w.writeAll("must be a string"),
            .not_number => try w.writeAll("must be a number"),
            .not_integer => try w.writeAll("must be an integer"),
            .not_boolean => try w.writeAll("must be a boolean"),
            .not_array => try w.writeAll("must be an array"),
            .invalid_utf8 => try w.writeAll("must be valid UTF-8"),
            .too_deep => try w.writeAll("is nested too deeply"),
            .repeated => try w.writeAll("must not be repeated"),
            .out_of_range => |r| try w.print("must be between {f} and {f}", .{ r.min, r.max }),
            .min => |b| try w.print("must be at least {f}", .{b}),
            .max => |b| try w.print("must be at most {f}", .{b}),
            .min_length => |n| try w.print("must be at least {d} character{s}", .{ n, plural(n) }),
            .max_length => |n| try w.print("must be at most {d} character{s}", .{ n, plural(n) }),
            .min_items => |n| try w.print("must have at least {d} item{s}", .{ n, plural(n) }),
            .max_items => |n| try w.print("must have at most {d} item{s}", .{ n, plural(n) }),
            .equals => |e| try w.writeAll(if (e) "must be true" else "must be false"),
            .pattern => |p| if (p.message) |m| try w.writeAll(m) else try w.print("must match the pattern {s}", .{p.pattern}),
            .one_of => |options| try writeList(w, "must be one of", options),
            .not_one_of => |options| try writeList(w, "must not be one of", options),
            .custom => |m| try w.writeAll(m),
        }
    }

    fn writeList(w: *std.Io.Writer, prefix: []const u8, options: []const []const u8) std.Io.Writer.Error!void {
        try w.writeAll(prefix);
        for (options, 0..) |option, i| try w.print("{s}\"{s}\"", .{ if (i == 0) " " else ", ", option });
    }

    fn plural(n: usize) []const u8 {
        return if (n == 1) "" else "s";
    }
};

pub const Issue = struct {
    path: []const u8,
    segments: []const Path.Segment = &.{},
    code: Code,

    pub fn format(self: Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try English.writeIssue(.{}, self, w);
    }

    pub fn formatWith(self: Issue, translator: anytype) Translated(@TypeOf(translator)) {
        return .{ .issue = self, .translator = translator };
    }
};

pub const English = struct {
    pub fn writeIssue(_: English, issue: Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{s} {f}", .{ if (issue.path.len == 0) "value" else issue.path, issue.code });
    }
};

pub fn Translated(comptime T: type) type {
    const Base = switch (@typeInfo(T)) {
        .pointer => |p| p.child,
        else => T,
    };
    if (!@hasDecl(Base, "writeIssue")) {
        @compileError(@typeName(T) ++ " must declare fn writeIssue(self, issue: Issue, w: *std.Io.Writer) std.Io.Writer.Error!void");
    }
    return struct {
        issue: Issue,
        translator: T,

        pub fn format(self: @This(), w: *std.Io.Writer) std.Io.Writer.Error!void {
            try self.translator.writeIssue(self.issue, w);
        }
    };
}

pub const Diagnostics = struct {
    allocator: std.mem.Allocator,
    list: std.ArrayList(Issue) = .empty,

    pub fn init(allocator: std.mem.Allocator) Diagnostics {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Diagnostics) void {
        for (self.list.items) |issue| {
            self.allocator.free(issue.path);
            self.allocator.free(issue.segments);
        }
        self.list.deinit(self.allocator);
    }

    pub fn isValid(self: *const Diagnostics) bool {
        return self.list.items.len == 0;
    }

    pub fn issues(self: *const Diagnostics) []const Issue {
        return self.list.items;
    }

    pub fn add(self: *Diagnostics, path: *const Path, code: Code) Error!void {
        try self.list.ensureUnusedCapacity(self.allocator, 1);
        const path_string = try std.fmt.allocPrint(self.allocator, "{f}", .{path});
        errdefer self.allocator.free(path_string);
        const segments = try self.allocator.alloc(Path.Segment, segmentCount(path));
        var pos: usize = 0;
        var i: usize = 0;
        fillSegments(path, path_string, segments, &pos, &i);
        std.debug.assert(pos == path_string.len and i == segments.len);
        self.list.appendAssumeCapacity(.{ .path = path_string, .segments = segments, .code = code });
    }

    fn segmentCount(path: *const Path) usize {
        var count: usize = 0;
        var node = path;
        while (node.parent) |parent| : (node = parent) {
            if (node.segment != null) count += 1;
        }
        return count;
    }

    fn fillSegments(path: *const Path, text: []const u8, segments: []Path.Segment, pos: *usize, i: *usize) void {
        const parent = path.parent orelse return;
        fillSegments(parent, text, segments, pos, i);
        const segment = path.segment orelse return;
        switch (segment) {
            .field => |name| {
                if (parent.segment != null) pos.* += 1;
                segments[i.*] = .{ .field = text[pos.*..][0..name.len] };
                pos.* += name.len;
            },
            .index => |n| {
                segments[i.*] = .{ .index = n };
                pos.* += std.fmt.count("[{d}]", .{n});
            },
        }
        i.* += 1;
    }
};

const testing = std.testing;

test "new diagnostics is valid and empty" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    try testing.expect(diag.isValid());
    try testing.expectEqual(@as(usize, 0), diag.issues().len);
}

test "add keeps issues in order" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    const a = Path.root.field("a");
    const b = Path.root.field("b");
    const c = b.field("c");
    try diag.add(&a, .required);
    try diag.add(&c, .{ .min_length = 2 });
    try testing.expect(!diag.isValid());
    try testing.expectEqual(@as(usize, 2), diag.issues().len);
    try testing.expectEqualStrings("a", diag.issues()[0].path);
    try testing.expectEqualDeep(Code.required, diag.issues()[0].code);
    try testing.expectEqualStrings("b.c", diag.issues()[1].path);
    try testing.expectEqualDeep(Code{ .min_length = 2 }, diag.issues()[1].code);
}

test "add reports out of memory" {
    var diag: Diagnostics = .init(testing.failing_allocator);
    defer diag.deinit();
    const a = Path.root.field("a");
    try testing.expectError(error.OutOfMemory, diag.add(&a, .required));
    try testing.expect(diag.isValid());
}

test "deinit on an empty diagnostics is fine" {
    var diag: Diagnostics = .init(testing.allocator);
    diag.deinit();
}

fn expectPath(expected: []const u8, path: *const Path) !void {
    const actual = try std.fmt.allocPrint(testing.allocator, "{f}", .{path});
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(expected, actual);
}

test "path formatting" {
    try expectPath("", &Path.root);
    const user = Path.root.field("user");
    try expectPath("user", &user);
    const tags = user.field("tags");
    try expectPath("user.tags", &tags);
    const third = tags.index(3);
    try expectPath("user.tags[3]", &third);
    const name = third.field("name");
    try expectPath("user.tags[3].name", &name);
    const top = Path.root.index(0);
    try expectPath("[0]", &top);
    const top_field = top.field("id");
    try expectPath("[0].id", &top_field);
    const nested = top.index(1);
    try expectPath("[0][1]", &nested);
}

test "deeper keeps the path and counts depth" {
    const user = Path.root.field("user");
    const tags = user.field("tags");
    const deeper = tags.deeper();
    try expectPath("user.tags", &deeper);
    try testing.expectEqual(@as(usize, 1), deeper.depth);
    const item = deeper.index(0);
    try testing.expectEqual(@as(usize, 1), item.depth);
    try expectPath("user.tags[0]", &item);
}

test "issues own their path strings" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    {
        const tags = Path.root.field("tags");
        const item = tags.index(7);
        try diag.add(&item, .not_number);
    }
    try testing.expectEqualStrings("tags[7]", diag.issues()[0].path);
}

test "add out of memory at any point does not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            var diag: Diagnostics = .init(allocator);
            defer diag.deinit();
            const a = Path.root.field("a");
            const b = a.index(1);
            try diag.add(&a, .required);
            try diag.add(&b, .not_number);
        }
    }.run, .{});
}

fn expectMessage(expected: []const u8, code: Code) !void {
    const actual = try std.fmt.allocPrint(testing.allocator, "{f}", .{code});
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(expected, actual);
}

test "default messages" {
    try expectMessage("is required", .required);
    try expectMessage("must not be null", .null_value);
    try expectMessage("must be valid JSON", .invalid_json);
    try expectMessage("must not have duplicate keys", .duplicate_key);
    try expectMessage("must be an object", .not_object);
    try expectMessage("must be a string", .not_string);
    try expectMessage("must be a number", .not_number);
    try expectMessage("must be an integer", .not_integer);
    try expectMessage("must be a boolean", .not_boolean);
    try expectMessage("must be an array", .not_array);
    try expectMessage("must be valid UTF-8", .invalid_utf8);
    try expectMessage("is nested too deeply", .too_deep);
    try expectMessage("must not be repeated", .repeated);
    try expectMessage("must be between 0 and 255", .{ .out_of_range = .{ .min = .{ .int = 0 }, .max = .{ .int = 255 } } });
    try expectMessage("must be at least -10", .{ .min = .{ .int = -10 } });
    try expectMessage("must be at most 2.5", .{ .max = .{ .float = 2.5 } });
    try expectMessage("must be at least 3 characters", .{ .min_length = 3 });
    try expectMessage("must be at least 1 character", .{ .min_length = 1 });
    try expectMessage("must be at most 0 characters", .{ .max_length = 0 });
    try expectMessage("must have at least 1 item", .{ .min_items = 1 });
    try expectMessage("must have at most 2 items", .{ .max_items = 2 });
    try expectMessage("must be true", .{ .equals = true });
    try expectMessage("must be false", .{ .equals = false });
    try expectMessage("must match the pattern ^[a-z]+$", .{ .pattern = .{ .pattern = "^[a-z]+$" } });
    try expectMessage("must be a zip", .{ .pattern = .{ .pattern = "^[0-9]{5}$", .message = "must be a zip" } });
    try expectMessage("must be one of \"a\", \"b\"", .{ .one_of = &.{ "a", "b" } });
    try expectMessage("must not be one of \"root\"", .{ .not_one_of = &.{"root"} });
    try expectMessage("must be even", .{ .custom = "must be even" });
}

test "float bounds print with the shortest digits" {
    try expectMessage("must be at least 0", .{ .min = .{ .float = 0 } });
    try expectMessage("must be at least 0.5", .{ .min = .{ .float = 0.5 } });
    try expectMessage("must be at least 0.1", .{ .min = .{ .float = 0.1 } });
    try expectMessage("must be at least 65504", .{ .min = .{ .float = 65504 } });
    try expectMessage("must be at least 1e40", .{ .min = .{ .float = 1e40 } });
    try expectMessage("must be at least 1e-5", .{ .min = .{ .float = 1e-5 } });
    try expectMessage("must be at least 3.4028235e38", .{ .min = .{ .float = std.math.floatMax(f32) } });
    try expectMessage("must be at least -1.7976931348623157e308", .{ .min = .{ .float = -std.math.floatMax(f64) } });
}

fn expectIssue(expected: []const u8, issue: Issue) !void {
    const actual = try std.fmt.allocPrint(testing.allocator, "{f}", .{issue});
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(expected, actual);
}

test "issue format puts the path before the message" {
    try expectIssue("name is required", .{ .path = "name", .code = .required });
    try expectIssue("addresses[1].street must be at least 1 character", .{ .path = "addresses[1].street", .code = .{ .min_length = 1 } });
    try expectIssue("[0] must be a number", .{ .path = "[0]", .code = .not_number });
    try expectIssue("tags must not contain spaces", .{ .path = "tags", .code = .{ .custom = "must not contain spaces" } });
}

test "issue format calls the root value" {
    try expectIssue("value must be valid JSON", .{ .path = "", .code = .invalid_json });
}

const Portuguese = struct {
    root_name: []const u8 = "o valor",

    pub fn writeIssue(self: Portuguese, issue: Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const field = if (issue.path.len == 0) self.root_name else issue.path;
        switch (issue.code) {
            .required => try w.print("{s} é obrigatório", .{field}),
            .min_length => |n| try w.print("{s} deve ter pelo menos {d} caractere{s}", .{ field, n, if (n == 1) "" else "s" }),
            else => try English.writeIssue(.{}, issue, w),
        }
    }
};

fn expectTranslated(expected: []const u8, issue: Issue, translator: anytype) !void {
    const actual = try std.fmt.allocPrint(testing.allocator, "{f}", .{issue.formatWith(translator)});
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(expected, actual);
}

test "formatWith uses the translator" {
    try expectTranslated("nome é obrigatório", .{ .path = "nome", .code = .required }, Portuguese{});
    try expectTranslated("o valor é obrigatório", .{ .path = "", .code = .required }, Portuguese{});
    try expectTranslated("tags deve ter pelo menos 1 caractere", .{ .path = "tags", .code = .{ .min_length = 1 } }, Portuguese{});
    try expectTranslated("age must be a number", .{ .path = "age", .code = .not_number }, Portuguese{});
}

test "formatWith accepts a pointer to a translator" {
    const pt: Portuguese = .{ .root_name = "a entrada" };
    try expectTranslated("a entrada é obrigatório", .{ .path = "", .code = .required }, &pt);
}

test "formatWith with English matches the default format" {
    try expectTranslated("name is required", .{ .path = "name", .code = .required }, English{});
}

test "issues expose their path segments" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    const addresses = Path.root.field("addresses");
    const second = addresses.index(12);
    const street = second.field("street");
    const top = Path.root.index(0);
    const nested = top.index(3);
    try diag.add(&street, .required);
    try diag.add(&nested, .not_number);
    try diag.add(&Path.root, .invalid_json);

    const a = diag.issues()[0].segments;
    try testing.expectEqual(@as(usize, 3), a.len);
    try testing.expectEqualStrings("addresses", a[0].field);
    try testing.expectEqual(@as(usize, 12), a[1].index);
    try testing.expectEqualStrings("street", a[2].field);

    const b = diag.issues()[1].segments;
    try testing.expectEqual(@as(usize, 2), b.len);
    try testing.expectEqual(@as(usize, 0), b[0].index);
    try testing.expectEqual(@as(usize, 3), b[1].index);

    try testing.expectEqual(@as(usize, 0), diag.issues()[2].segments.len);
}

test "segments stay valid after deeper and outlive the path" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    {
        var name_buf = "user".*;
        const user = Path.root.field(&name_buf);
        const deeper = user.deeper();
        const tags = deeper.field("tags");
        try diag.add(&tags, .not_array);
        name_buf = "xxxx".*;
    }
    const segments = diag.issues()[0].segments;
    try testing.expectEqual(@as(usize, 2), segments.len);
    try testing.expectEqualStrings("user", segments[0].field);
    try testing.expectEqualStrings("tags", segments[1].field);
}

const Labels = struct {
    pub fn writeIssue(_: Labels, issue: Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        for (issue.segments, 0..) |segment, i| {
            if (i > 0) try w.writeAll(" › ");
            switch (segment) {
                .field => |name| try w.writeAll(if (std.mem.eql(u8, name, "street")) "Rua" else if (std.mem.eql(u8, name, "addresses")) "Endereços" else name),
                .index => |n| try w.print("#{d}", .{n + 1}),
            }
        }
        try w.writeAll(": obrigatório");
    }
};

test "a translator can relabel path segments" {
    var diag: Diagnostics = .init(testing.allocator);
    defer diag.deinit();
    const addresses = Path.root.field("addresses");
    const second = addresses.index(1);
    const street = second.field("street");
    try diag.add(&street, .required);
    try expectTranslated("Endereços › #2 › Rua: obrigatório", diag.issues()[0], Labels{});
}
