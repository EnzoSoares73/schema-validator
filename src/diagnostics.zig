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
};

pub const PathFormat = struct {
    segments: []const Path.Segment,
    root: []const u8,

    pub fn format(self: PathFormat, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.segments.len == 0) return w.writeAll(self.root);
        for (self.segments, 0..) |segment, i| switch (segment) {
            .field => |name| {
                if (i > 0) try w.writeByte('.');
                try w.writeAll(name);
            },
            .index => |n| try w.print("[{d}]", .{n}),
        };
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
    regex: []const u8,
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
    no_match,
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
};

pub const Issue = struct {
    segments: []const Path.Segment = &.{},
    code: Code,

    pub fn path(self: Issue, root_label: []const u8) PathFormat {
        return .{ .segments = self.segments, .root = root_label };
    }

    pub fn format(self: Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try options.writeIssue(self, w);
    }

    pub fn formatWith(self: Issue, translator: anytype) Translated(@TypeOf(translator)) {
        return .{ .issue = self, .translator = translator };
    }
};

pub const English = struct {
    pub fn writeIssue(_: English, issue: Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{f} ", .{issue.path("value")});
        try writeCode(issue.code, w);
    }

    pub fn writeCode(code: Code, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (code) {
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
            .no_match => try w.writeAll("must match one of the accepted forms"),
            .out_of_range => |r| try w.print("must be between {f} and {f}", .{ r.min, r.max }),
            .min => |b| try w.print("must be at least {f}", .{b}),
            .max => |b| try w.print("must be at most {f}", .{b}),
            .min_length => |n| try w.print("must be at least {d} character{s}", .{ n, plural(n) }),
            .max_length => |n| try w.print("must be at most {d} character{s}", .{ n, plural(n) }),
            .min_items => |n| try w.print("must have at least {d} item{s}", .{ n, plural(n) }),
            .max_items => |n| try w.print("must have at most {d} item{s}", .{ n, plural(n) }),
            .equals => |e| try w.writeAll(if (e) "must be true" else "must be false"),
            .pattern => |p| if (p.message) |m| try w.writeAll(m) else try w.print("must match the pattern {s}", .{p.regex}),
            .one_of => |values| try writeList(w, "must be one of", values),
            .not_one_of => |values| try writeList(w, "must not be one of", values),
            .custom => |m| try w.writeAll(m),
        }
    }

    fn writeList(w: *std.Io.Writer, prefix: []const u8, values: []const []const u8) std.Io.Writer.Error!void {
        try w.writeAll(prefix);
        for (values, 0..) |value, i| try w.print("{s}\"{s}\"", .{ if (i == 0) " " else ", ", value });
    }

    fn plural(n: usize) []const u8 {
        return if (n == 1) "" else "s";
    }
};

pub const Options = struct {
    writeIssue: fn (issue: Issue, w: *std.Io.Writer) std.Io.Writer.Error!void = writeEnglish,
};

fn writeEnglish(issue: Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try English.writeIssue(.{}, issue, w);
}

const root = @import("root");

const options: Options = if (@hasDecl(root, "schema_validator_options")) root.schema_validator_options else .{};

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
    arena: std.mem.Allocator,
    list: std.ArrayList(Issue) = .empty,

    pub fn init(arena: std.mem.Allocator) Diagnostics {
        return .{ .arena = arena };
    }

    pub fn isValid(self: *const Diagnostics) bool {
        return self.list.items.len == 0;
    }

    pub fn issues(self: *const Diagnostics) []const Issue {
        return self.list.items;
    }

    pub fn add(self: *Diagnostics, path: *const Path, code: Code) Error!void {
        var count: usize = 0;
        var node = path;
        while (node.parent) |parent| : (node = parent) {
            if (node.segment != null) count += 1;
        }
        const segments = try self.arena.alloc(Path.Segment, count);
        node = path;
        var i = count;
        while (node.parent) |parent| : (node = parent) {
            const segment = node.segment orelse continue;
            i -= 1;
            segments[i] = switch (segment) {
                .field => |name| .{ .field = try self.arena.dupe(u8, name) },
                .index => segment,
            };
        }
        try self.list.append(self.arena, .{ .segments = segments, .code = code });
    }
};

const testing = std.testing;

fn testArena() std.heap.ArenaAllocator {
    return .init(testing.allocator);
}

fn expectPrint(expected: []const u8, value: anytype) !void {
    const actual = try std.fmt.allocPrint(testing.allocator, "{f}", .{value});
    defer testing.allocator.free(actual);
    try testing.expectEqualStrings(expected, actual);
}

test "new diagnostics is valid and empty" {
    var arena = testArena();
    defer arena.deinit();
    const diag: Diagnostics = .init(arena.allocator());
    try testing.expect(diag.isValid());
    try testing.expectEqual(@as(usize, 0), diag.issues().len);
}

test "add keeps issues in order" {
    var arena = testArena();
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    const a = Path.root.field("a");
    const b = Path.root.field("b");
    const c = b.field("c");
    try diag.add(&a, .required);
    try diag.add(&c, .{ .min_length = 2 });
    try testing.expect(!diag.isValid());
    try testing.expectEqual(@as(usize, 2), diag.issues().len);
    try expectPrint("a", diag.issues()[0].path(""));
    try testing.expectEqualDeep(Code.required, diag.issues()[0].code);
    try expectPrint("b.c", diag.issues()[1].path(""));
    try testing.expectEqualDeep(Code{ .min_length = 2 }, diag.issues()[1].code);
}

test "add reports out of memory" {
    var diag: Diagnostics = .init(testing.failing_allocator);
    const a = Path.root.field("a");
    try testing.expectError(error.OutOfMemory, diag.add(&a, .required));
    try testing.expect(diag.isValid());
}

fn expectPath(expected: []const u8, path: *const Path) !void {
    var arena = testArena();
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
    try diag.add(path, .required);
    try expectPrint(expected, diag.issues()[0].path(""));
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

test "the root path prints its label" {
    const issue: Issue = .{ .code = .required };
    try expectPrint("value", issue.path("value"));
    try expectPrint("", issue.path(""));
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

fn expectMessage(expected: []const u8, code: Code) !void {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try English.writeCode(code, &out.writer);
    try testing.expectEqualStrings(expected, out.written());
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
    try expectMessage("must match one of the accepted forms", .no_match);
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
    try expectMessage("must match the pattern ^[a-z]+$", .{ .pattern = .{ .regex = "^[a-z]+$" } });
    try expectMessage("must be a zip", .{ .pattern = .{ .regex = "^[0-9]{5}$", .message = "must be a zip" } });
    try expectMessage("must be one of \"a\", \"b\"", .{ .one_of = &.{ "a", "b" } });
    try expectMessage("must not be one of \"root\"", .{ .not_one_of = &.{"root"} });
    try expectMessage("must be even", .{ .custom = "must be even" });
}

test "float bounds print with the shortest digits" {
    try expectPrint("0", Bound{ .float = 0 });
    try expectPrint("0.5", Bound{ .float = 0.5 });
    try expectPrint("0.1", Bound{ .float = 0.1 });
    try expectPrint("65504", Bound{ .float = 65504 });
    try expectPrint("1e40", Bound{ .float = 1e40 });
    try expectPrint("1e-5", Bound{ .float = 1e-5 });
    try expectPrint("3.4028235e38", Bound{ .float = std.math.floatMax(f32) });
    try expectPrint("-1.7976931348623157e308", Bound{ .float = -std.math.floatMax(f64) });
}

const name_issue: Issue = .{ .segments = &.{.{ .field = "name" }}, .code = .required };

test "issue format puts the path before the message" {
    try expectPrint("name is required", name_issue);
    try expectPrint("addresses[1].street must be at least 1 character", Issue{
        .segments = &.{ .{ .field = "addresses" }, .{ .index = 1 }, .{ .field = "street" } },
        .code = .{ .min_length = 1 },
    });
    try expectPrint("[0] must be a number", Issue{ .segments = &.{.{ .index = 0 }}, .code = .not_number });
    try expectPrint("tags must not contain spaces", Issue{ .segments = &.{.{ .field = "tags" }}, .code = .{ .custom = "must not contain spaces" } });
}

test "issue format calls the root value" {
    try expectPrint("value must be valid JSON", Issue{ .code = .invalid_json });
}

const Portuguese = struct {
    root_name: []const u8 = "o valor",

    pub fn writeIssue(self: Portuguese, issue: Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const field = issue.path(self.root_name);
        switch (issue.code) {
            .required => try w.print("{f} é obrigatório", .{field}),
            .min_length => |n| try w.print("{f} deve ter pelo menos {d} caractere{s}", .{ field, n, if (n == 1) "" else "s" }),
            else => try English.writeIssue(.{}, issue, w),
        }
    }
};

test "formatWith uses the translator" {
    try expectPrint("nome é obrigatório", (Issue{ .segments = &.{.{ .field = "nome" }}, .code = .required }).formatWith(Portuguese{}));
    try expectPrint("o valor é obrigatório", (Issue{ .code = .required }).formatWith(Portuguese{}));
    try expectPrint("tags deve ter pelo menos 1 caractere", (Issue{ .segments = &.{.{ .field = "tags" }}, .code = .{ .min_length = 1 } }).formatWith(Portuguese{}));
    try expectPrint("age must be a number", (Issue{ .segments = &.{.{ .field = "age" }}, .code = .not_number }).formatWith(Portuguese{}));
}

test "formatWith accepts a pointer to a translator" {
    const pt: Portuguese = .{ .root_name = "a entrada" };
    try expectPrint("a entrada é obrigatório", (Issue{ .code = .required }).formatWith(&pt));
}

test "formatWith with English matches the default format" {
    try expectPrint("name is required", name_issue.formatWith(English{}));
}

test "issues expose their path segments" {
    var arena = testArena();
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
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
    var arena = testArena();
    defer arena.deinit();
    var diag: Diagnostics = .init(arena.allocator());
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
    const issue: Issue = .{
        .segments = &.{ .{ .field = "addresses" }, .{ .index = 1 }, .{ .field = "street" } },
        .code = .required,
    };
    try expectPrint("Endereços › #2 › Rua: obrigatório", issue.formatWith(Labels{}));
}
