# schema-validator

Comptime schema validation for Zig. You can validate JSON, struct or single values

```zig
const std = @import("std");
const sv = @import("schema_validator");

const Schema = sv.Schema;
const Number = sv.Number;
const String = sv.String;
const Array = sv.Array;
const Boolean = sv.Boolean;
const Ref = sv.Ref;

const User = Schema(.{
    .username = String(.{ .min = 10, .max = 20 }),
    .age = Number(u8, .{ .min = 18 }),
    .tags = Array(String(.{ .max = 2 }), .{ .max = 1 }),
}, .{});

pub fn main() !void {
    var gpa: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var result = try User.parseJson(allocator,
        \\{ "username": "Alice", "age": 10, "tags": ["bob", "charles"]}
    );
    defer result.deinit();

    if (result.value) |user| {
        std.debug.print("Username: {s}\n", .{ user.username });
        std.debug.print("Age: {s}\n", .{ user.age });
    } else for (result.issues()) |issue| {
        std.debug.print("{f}\n", .{issue});
    }
}

```

```
username must be at least 10 characters
age must be at least 18
tags must have at most 1 item
tags[0] must be at most 2 characters
tags[1] must be at most 2 characters
```

For structs:

```zig
const std = @import("std");
const sv = @import("schema_validator");

const Schema = sv.Schema;
const Number = sv.Number;
const String = sv.String;
const Array = sv.Array;
const Boolean = sv.Boolean;
const Ref = sv.Ref;

const User = Schema(.{
    .username = String(.{ .min = 10, .max = 20 }),
    .age = Number(u8, .{ .min = 18 }),
    .tags = Array(String(.{ .max = 2 }), .{ .max = 1 }),
}, .{});

pub fn main() !void {
    var gpa: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var result = try User.validate(allocator, .{ .username = "Alice", .age = 18 });
    defer result.deinit();

    if (result.value) |user| {
        std.debug.print("Username: {s}\n", .{user.username});
        std.debug.print("Age: {s}\n", .{user.age});
    } else for (result.issues()) |issue| {
        std.debug.print("{f}\n", .{issue});
    }
}

```

## Strings: query and path parameters

`parseFields` validates name/value string pairs, such as query or path parameters. It takes a
slice of any struct with `name` and `value` fields and converts each value to the field's type:

```zig
const Search = Schema(.{
    .q = String(.{ .min = 1 }),
    .page = Number(u32, .{ .required = false, .min = 1 }),
    .exact = Boolean(.{ .required = false }),
    .tags = Array(String(.{}), .{ .required = false }),
}, .{});

// ?q=zig&page=2&tags=a&tags=b
var result = try Search.parseFields(allocator, fields);
defer result.deinit();
```

Fields can only be `String`, `Number`, `Boolean`, an `Array` of those, or a custom validator
  with `fromText`. A nested `Schema` or `Ref` field does not compile.

## Using your own arena

`validate`, `parseJson` and `parseFields` each create an arena that the `Result` owns. Their
`*Leaky` variants (`validateLeaky`, `parseJsonLeaky`, `parseFieldsLeaky`) allocate everything in
the arena you pass and return a `LeakyResult` with no `deinit`. The value and issues live until
you free that arena:

```zig
var arena: std.heap.ArenaAllocator = .init(allocator);
defer arena.deinit();

const result = try User.parseJsonLeaky(arena.allocator(), body);
if (result.value) |user| { ... } else for (result.issues()) |issue| { ... }
```

## Writing JSON

`stringify` writes a value back as JSON, following the schema rather than the Zig types. This
matters for `[]const u8`, which is a string for `String` but an array of numbers for
`Array(Number(u8, ...))`. `std.json.Stringify` alone would write both as strings:

```zig
const Packet = Schema(.{
    .name = String(.{}),
    .bytes = Array(Number(u8, .{}), .{}),
    .note = String(.{ .required = false }),
}, .{});

const json = try Packet.stringifyAlloc(allocator, .{ .name = "ping", .bytes = &.{ 1, 2 } }, .{});
defer allocator.free(json);
// {"name":"ping","bytes":[1,2],"note":null}
```

* Fields are written in declaration order, and null fields as `null`. Pass
  `.{ .emit_null_optional_fields = false }` to leave them out.
* `stringify(value, options, writer)` writes to a `*std.Io.Writer`; every validator has both.
* A custom validator can declare `writeJson(value: Type, jw: *std.json.Stringify)` to choose its
  JSON. Without one, its value is written as `std.json.Stringify` would write it.

## Installation

Requires Zig 0.17.1 or newer.

```sh
zig fetch --save git+https://github.com/EnzoSoares73/schema-validator.git
```

In `build.zig`:

```zig
const sv = b.dependency("schema_validator", .{ .target = target, .optimize = optimize });

exe.root_module.addImport("schema_validator", sv.module("schema_validator"));
```

## Validators

Every validator accepts `required` (default `true`) and `nullable` (default `false`).

| Validator | Options |
| --- | --- |
| `String(config)` | `min`, `max` (length), `one_of`, `not_one_of`, `regex`, `test` |
| `Number(T, config)` | `min`, `max`, `test`. `T` is any integer or float type, and values must fit in it |
| `Boolean(config)` | `equals`, `test` |
| `Array(Item, config)` | `min`, `max` (length), `test` (on the whole slice) |
| `Schema(fields, config)` | nested object. `fields` can be a struct literal or another schema |
| `Ref(func, config)` | lazy reference for recursive schemas, `max_depth` (default 16) |

Fields that are not `required` become optionals in the output type. Unknown JSON keys are ignored.

### Custom checks

`test` takes a function that returns `null` when the value is valid, or an error message:

```zig
fn noSpaces(value: []const u8) ?[]const u8 {
    return if (std.mem.indexOfScalar(u8, value, ' ') == null) null else "must not contain spaces";
}

const usernameValidator = String(.{ .@"test" = noSpaces }),
```

### One of / not one of

`one_of` restricts a string to a fixed list of values, and `not_one_of` rejects the listed values:

```zig
const roleValidator = String(.{ .one_of = &.{ "admin", "user", "guest" } }),
const usernameValidator = String(.{ .not_one_of = &.{ "root", "admin" } }),
```

### Regex

Patterns are compiled at comptime with [mvzr](https://github.com/mnemnion/mvzr):

```zig
const zipValidator = String(.{ .regex = .{ .pattern = "^[0-9]{5}$", .message = "must be a 5-digit zip" } }),
```

### Recursive schemas

Due to how Zig's compilation work, you must create a helper function to be able have recursive schemas

```zig
fn category() type {
    return Category;
}

const Category = Schema(.{
    .name = String(.{ .min = 1 }),
    .children = Array(Ref(category, .{ .max_depth = 8 }), .{}),
}, .{});
```

A `Ref` field holds a pointer, so you read it as `child.value.*`.

## Localization

Issues carry a `Code` instead of a message, so you can write messages in any language. A
translator is any value with a `writeIssue` method. Pass it to `issue.formatWith` and print the
result with `{f}`:

```zig
const Portuguese = struct {
    pub fn writeIssue(_: Portuguese, issue: sv.Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const field = if (issue.path.len == 0) "o valor" else issue.path;
        switch (issue.code) {
            .required => try w.print("{s} é obrigatório", .{field}),
            .null_value => try w.print("{s} não pode ser nulo", .{field}),
            .min_length => |n| try w.print("{s} deve ter pelo menos {d} caractere(s)", .{ field, n }),
            .max_length => |n| try w.print("{s} deve ter no máximo {d} caractere(s)", .{ field, n }),
            .min => |b| try w.print("{s} deve ser no mínimo {f}", .{ field, b }),
            .max => |b| try w.print("{s} deve ser no máximo {f}", .{ field, b }),
            .custom => |message| try w.print("{s}: {s}", .{ field, message }),
            else => try sv.English.writeIssue(.{}, issue, w),
        }
    }
};

for (result.issues()) |issue| {
    std.debug.print("{f}\n", .{issue.formatWith(Portuguese{})});
}
```

The payload holds the limit that failed, such as the `3` in `.{ .min_length = 3 }`. A translator can
hold state, such as a loaded message catalog, and you can pass it by pointer
(`issue.formatWith(&catalog)`). `{f}` on a plain issue uses `sv.English`.

The `else` branch falls back to English for codes you have not translated. If you leave it out, the
compiler tells you when a new version of this library adds a code you have not handled.

`issue.path` is the whole path as text, such as `addresses[1].street`. To relabel fields or write
the path your own way, use `issue.segments`. Each one is a `sv.Path.Segment`, either `.{ .field = name }` or
`.{ .index = i }`:

```zig
for (issue.segments, 0..) |segment, i| {
    if (i > 0) try w.writeAll(" › ");
    switch (segment) {
        .field => |name| try w.writeAll(labels.get(name) orelse name),
        .index => |n| try w.print("#{d}", .{n + 1}),
    }
}
```

The root value has no segments.

Each validator reports these codes:

| Validator | Codes |
| --- | --- |
| Any | `required`, `null_value`, `custom` |
| Parsing | `invalid_json`, `duplicate_key`, `repeated` (a query parameter given twice) |
| `Schema` | `not_object` |
| `String` | `not_string`, `min_length`, `max_length`, `invalid_utf8`, `one_of`, `not_one_of`, `pattern` |
| `Number` | `not_number`, `not_integer`, `out_of_range`, `min`, `max` |
| `Boolean` | `not_boolean`, `equals` |
| `Array` | `not_array`, `min_items`, `max_items` |
| `Ref` | `too_deep` |

`custom` holds the message returned by a `test` function, and `pattern.message` holds the regex
config's `message`. Both are written by you, so translate them where you write them.
`out_of_range` means the value does not fit in the number type; its payload has the type's `min`
and `max`. `Bound` is `.{ .int = ... }` or `.{ .float = ... }` and formats with `{f}`.

### With localizig

[localizig](https://github.com/EnzoSoares73/localizig) generates typed translation tables from
Zig files, so you can keep issue messages next to the rest of your app's translations.

```sh
zig fetch --save git+https://github.com/EnzoSoares73/localizig
```

In `build.zig`, import the module and register the `maketranslations` step:

```zig
const localizig = @import("localizig");

const localizig_dep = b.dependency("localizig", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("localizig", localizig_dep.module("localizig"));

_ = localizig.addMakeTranslations(b, .{});
```

Add one file per language in `localization/`, with a key for each code you want to translate:

```zig
// localization/pt-BR.zig
pub const issue = struct {
    pub const root = "o valor";
    pub const required = "é obrigatório";
    pub const null_value = "não pode ser nulo";
    pub const min_length = "deve ter pelo menos {d} caractere(s)";
    pub const max_length = "deve ter no máximo {d} caractere(s)";
};
```

Run `zig build maketranslations` to generate `src/translations.zig`. localizig does not fill in
placeholders, so write a translator that looks up the message and replaces `{d}` with the payload:

```zig
const translations = @import("translations.zig");

const LocalizedIssues = struct {
    l: *const translations.Translator,
    language: translations.Language,

    pub fn writeIssue(self: LocalizedIssues, issue: sv.Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const key: translations.Key, const n: ?usize = switch (issue.code) {
            .required => .{ .@"issue.required", null },
            .null_value => .{ .@"issue.null_value", null },
            .min_length => |n| .{ .@"issue.min_length", n },
            .max_length => |n| .{ .@"issue.max_length", n },
            else => return sv.English.writeIssue(.{}, issue, w),
        };
        const message = self.l.t(key, .{ .language = self.language });

        const field = if (issue.path.len == 0) self.l.t(.@"issue.root", .{ .language = self.language }) else issue.path;
        try w.print("{s} ", .{field});
        if (n) |value| if (std.mem.indexOf(u8, message, "{d}")) |i| {
            return w.print("{s}{d}{s}", .{ message[0..i], value, message[i + 3 ..] });
        };
        try w.writeAll(message);
    }
};

var l = translations.Translator.initStatic(allocator, .en, &translations.table);
defer l.deinit();

for (result.issues()) |issue| {
    std.debug.print("{f}\n", .{issue.formatWith(LocalizedIssues{ .l = &l, .language = .@"pt-BR" })});
}
```

A key left as `null` in a language prints the key name, such as `issue.min_length`. Run
`zig build maketranslations -- --check` in CI to catch missing translations.

## API

- `Schema.parseJson(allocator, json)` parses and validates a JSON string.
- `Schema.validate(allocator, value)` validates a Zig value such as an anonymous struct literal.
- `Schema.stringify(value, options, writer)` and `Schema.stringifyAlloc(allocator, value, options)`
  write a value as JSON (see [Writing JSON](#writing-json)).
- `Schema.Type` is the output struct type.
- `Array(...).ItemValidator` is the validator of the array's items.

Both functions return `Result(S.Type)`:

- `value: ?S.Type` is set only when validation succeeds
- `isValid()`
- `issues()` returns a `[]const Issue`, where each issue has a `path`, its `segments` and a `code`. `code` is a
  `Code` union, such as `.required` or `.{ .min_length = 3 }`. Format an issue with `{f}` for the
  default English message, such as `age must be at least 18`
- `deinit()` frees everything, including `value`

Malformed JSON is reported as an issue and does not return an error. The only error is `error.OutOfMemory`.

## Development

```sh
zig build test   # run the tests
zig build run    # run the example in src/main.zig
```

## License

[MIT](LICENSE)
