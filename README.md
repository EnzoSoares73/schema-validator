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

    const parsed = try User.parseJson(allocator,
        \\{ "username": "Alice", "age": 10, "tags": ["bob", "charles"]}
    );
    defer parsed.deinit();

    switch (parsed.result) {
        .ok => |user| {
            std.debug.print("Username: {s}\n", .{user.username});
            std.debug.print("Age: {d}\n", .{user.age});
        },
        .invalid => |issues| for (issues) |issue| std.debug.print("{f}\n", .{issue}),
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

    const parsed = try User.validate(allocator, .{ .username = "Alice", .age = 18 });
    defer parsed.deinit();

    switch (parsed.result) {
        .ok => |user| {
            std.debug.print("Username: {s}\n", .{user.username});
            std.debug.print("Age: {d}\n", .{user.age});
        },
        .invalid => |issues| for (issues) |issue| std.debug.print("{f}\n", .{issue}),
    }
}

```

## Plain structs

`Derive` builds a schema from a struct you already have. Its `Type` is that struct:

```zig
const User = struct {
    name: []const u8,
    role: enum { admin, member } = .member,
    nickname: ?[]const u8,
    tags: []const []const u8 = &.{},
};

const parsed = try sv.Derive(User, .{}).parseJson(allocator, "{\"name\": \"Ana\"}");
defer parsed.deinit();
// parsed.result.ok is a User: role is .member, nickname is null and tags is empty
```

Given a `union(enum)`, `Derive` builds a [`Union`](#unions), and takes its `tag`:

```zig
const Payment = union(enum) {
    cash,
    card: struct { number: []const u8 },
};

const parsed = try sv.parseJson(sv.Derive(Payment, .{ .tag = "type" }), allocator, "{\"type\": \"cash\"}");
defer parsed.deinit();
// parsed.result.ok is Payment.cash
```

Variants without a payload need a `tag`. To tag a union inside a derived struct, declare
`schema_tag` in it. An explicit `tag` wins over it, and without either the union is untagged:

```zig
const Payment = union(enum) {
    cash,
    card: struct { number: []const u8 },

    pub const schema_tag = "type";
};

const Order = sv.Derive(struct { id: u32, payment: Payment }, .{});
// {"id": 1, "payment": {"type": "cash"}}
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
const parsed = try Search.parseFields(allocator, fields);
defer parsed.deinit();
```

Fields can only be `String`, `Number`, `Boolean`, `Enum`, an `Array` of those, or a custom validator
  with `fromText`. A nested `Schema`, `Union` or `Ref` field does not compile.

## Validating other values

A `Schema` has these functions as methods (`User.parseJson`). For any other validator, call the
free functions in `sv` with the validator as the first argument:

```zig
const parsed = try sv.parseJson(sv.Array(sv.Number(u8, .{}), .{ .max = 3 }), allocator, "[1, 2]");
defer parsed.deinit();
```

## Using your own arena

`validate`, `parseJson` and `parseFields` each create an arena that the returned `Owned` keeps.
Their `*Leaky` variants (`validateLeaky`, `parseJsonLeaky`, `parseFieldsLeaky`) allocate
everything in the arena you pass and return the `Result` directly. The value and issues live until
you free that arena:

```zig
var arena: std.heap.ArenaAllocator = .init(allocator);
defer arena.deinit();

switch (try User.parseJsonLeaky(arena.allocator(), body)) {
    .ok => |user| { ... },
    .invalid => |issues| for (issues) |issue| { ... },
}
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
* `stringify(value, options, writer)` writes to a `*std.Io.Writer`. For a validator other than
  `Schema`, use `sv.stringify(V, ...)` and `sv.stringifyAlloc(V, ...)`.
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
| `Enum(E, config)` | `test`. A string naming one of the tags of `E`, which is the output type |
| `Array(Item, config)` | `min`, `max` (length), `test` (on the whole slice) |
| `Schema(fields, config)` | nested object. `fields` can be a struct literal or another schema |
| `Union(variants, config)` | `tag`. One of several variants, chosen by the key named in `tag`, or else the first that is valid. See [Unions](#unions) |
| `Derive(T, config)` | nested object with the fields of the struct `T`, or a `Union` if `T` is a `union(enum)`. See [Plain structs](#plain-structs) |
| `Ref(func, config)` | lazy reference for recursive schemas, `max_depth` (default 16) |

Fields that are not `required` become optionals in the output type. Unknown JSON keys are ignored.

### Custom checks

`test` takes a function that returns `null` when the value is valid, or the `Code` to report.
Use `.custom` for your own message, or any built-in code so translators handle it like the rest:

```zig
fn noSpaces(value: []const u8) ?sv.Code {
    return if (std.mem.indexOfScalar(u8, value, ' ') == null) null else .{ .custom = "must not contain spaces" };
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
const zipValidator = String(.{ .pattern = .{ .regex = "^[0-9]{5}$", .message = "must be a 5-digit zip" } }),
```

### Unions

`Union` accepts one of several variants, and its output type is a `union(enum)`. With a `tag`, every
variant is an object, and the key named in `tag` holds the name of the variant:

```zig
const Payment = Union(.{
    .card = Schema(.{ .number = String(.{ .min = 12 }) }, .{}),
    .pix = Schema(.{ .key = String(.{ .min = 1 }) }, .{}),
}, .{ .tag = "type" });

const parsed = try sv.parseJson(Payment, allocator,
    \\{ "type": "pix", "key": "abc" }
);
defer parsed.deinit();

switch (parsed.result) {
    .ok => |payment| switch (payment) {
        .card => |card| std.debug.print("card {s}\n", .{card.number}),
        .pix => |pix| std.debug.print("pix {s}\n", .{pix.key}),
    },
    .invalid => |issues| for (issues) |issue| std.debug.print("{f}\n", .{issue}),
}
```

Only the chosen variant is validated.

Without a `tag`, the variants can be any validators. They are tried in order, and the first one that
is valid wins:

```zig
const Id = Union(.{ .number = Number(u64, .{}), .text = String(.{}) }, .{});

// 7 is .{ .number = 7 }, and "abc" is .{ .text = "abc" }
```

Put the strictest variant first.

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
        const field = issue.path("o valor");
        switch (issue.code) {
            .required => try w.print("{f} é obrigatório", .{field}),
            .null_value => try w.print("{f} não pode ser nulo", .{field}),
            .min_length => |n| try w.print("{f} deve ter pelo menos {d} caractere(s)", .{ field, n }),
            .max_length => |n| try w.print("{f} deve ter no máximo {d} caractere(s)", .{ field, n }),
            .min => |b| try w.print("{f} deve ser no mínimo {f}", .{ field, b }),
            .max => |b| try w.print("{f} deve ser no máximo {f}", .{ field, b }),
            .custom => |message| try w.print("{f}: {s}", .{ field, message }),
            else => try sv.English.writeIssue(.{}, issue, w),
        }
    }
};

for (parsed.result.issues()) |issue| {
    std.debug.print("{f}\n", .{issue.formatWith(Portuguese{})});
}
```

The payload holds the limit that failed, such as the `3` in `.{ .min_length = 3 }`. A translator can
hold state, such as a loaded message catalog, and you can pass it by pointer
(`issue.formatWith(&catalog)`). `{f}` on a plain issue uses the [global messages](#global-messages),
which are `sv.English` unless you change them.

The `else` branch falls back to English for codes you have not translated. If you leave it out, the
compiler tells you when a new version of this library adds a code you have not handled.

`issue.path(root_label)` formats the whole path with `{f}`, such as `addresses[1].street`, and
prints `root_label` for the root value. To relabel fields or write the path your own way, use
`issue.segments`. Each one is a `sv.Path.Segment`, either `.{ .field = name }` or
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
| `Enum` | `not_string`, `one_of` |
| `Union` with a `tag` | `not_object`, and `required`, `null_value`, `not_string` or `one_of` on the tag |
| `Union` without a `tag` | `no_match` |
| `Array` | `not_array`, `min_items`, `max_items` |
| `Ref` | `too_deep` |

`custom` holds a message returned by a `test` function, and `pattern.message` holds the pattern
config's `message`. Both are written by you, so translate them where you write them.
`out_of_range` means the value does not fit in the number type; its payload has the type's `min`
and `max`. `Bound` is `.{ .int = ... }` or `.{ .float = ... }` and formats with `{f}`.

### Global messages

To change what `{f}` prints for every issue, declare `schema_validator_options` in your root
source file, the same way you declare `std_options`:

```zig
pub const schema_validator_options: sv.Options = .{ .writeIssue = writeIssue };

fn writeIssue(issue: sv.Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try Portuguese.writeIssue(.{}, issue, w);
}
```

`writeIssue` has no translator value to carry state, so keep the language in a variable it can
read. A `threadlocal` lets each thread, such as one per request, print in its own language:

```zig
threadlocal var language: enum { en, pt } = .en;

fn writeIssue(issue: sv.Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
    switch (language) {
        .en => try sv.English.writeIssue(.{}, issue, w),
        .pt => try Portuguese.writeIssue(.{}, issue, w),
    }
}

language = .pt;
std.debug.print("{f}\n", .{issue}); // age deve ser no mínimo 18
```

`issue.formatWith` still uses the translator you pass, and `sv.English` is always available as a
fallback. Under `zig test` the root file is the test runner, so these options are not applied there,
just like `std_options`.

### With localizig

[localizig](https://github.com/EnzoSoares73/localizig) generates typed translations from Zig
files, with placeholders and plural forms, so you can keep issue messages next to the rest of your
app's translations.

```sh
zig fetch --save git+https://github.com/EnzoSoares73/localizig
```

In `build.zig`, import the generated translations module:

```zig
const localizig = @import("localizig");

exe.root_module.addImport("i18n", localizig.addTranslations(b, .{}));
```

Add one file per language in `localization/`, with a key for each code you want to translate.
`{field}` is the path, and the payload goes in `{count}` for lengths and item counts or `{limit}`
for numbers. A struct literal holds the plural forms, chosen from `count`:

```zig
// localization/pt-BR.zig
pub const issue = struct {
    pub const root = "o valor";
    pub const required = "{field} é obrigatório";
    pub const null_value = "{field} não pode ser nulo";
    pub const min_length = .{
        .one = "{field} deve ter pelo menos {count} caractere",
        .many = "{field} deve ter pelo menos {count} de caracteres",
        .other = "{field} deve ter pelo menos {count} caracteres",
    };
    pub const min = "{field} deve ser no mínimo {limit}";
};
```

Write a translator that passes each code's payload to its key. `fmt` needs the key at compile
time, so every code gets its own branch:

```zig
const i18n = @import("i18n");

const LocalizedIssues = struct {
    l: i18n.Translator,

    pub fn writeIssue(self: LocalizedIssues, issue: sv.Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const field = issue.path(self.l.get(.@"issue.root") orelse "value");
        switch (issue.code) {
            .required => try self.write(.@"issue.required", .{ .field = field }, issue, w),
            .null_value => try self.write(.@"issue.null_value", .{ .field = field }, issue, w),
            .min_length => |n| try self.write(.@"issue.min_length", .{ .field = field, .count = n }, issue, w),
            .min => |b| try self.write(.@"issue.min", .{ .field = field, .limit = b }, issue, w),
            else => try sv.English.writeIssue(.{}, issue, w),
        }
    }

    fn write(self: LocalizedIssues, comptime key: i18n.Key, args: anytype, issue: sv.Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (self.l.message(key) == null) return sv.English.writeIssue(.{}, issue, w);
        try self.l.fmt(key, args).format(w);
    }
};

for (parsed.result.issues()) |issue| {
    std.debug.print("{f}\n", .{issue.formatWith(LocalizedIssues{ .l = .{ .language = .@"pt-BR" } })});
}
```

A key left as `null` in a language falls back to `sv.English`, so `en.zig` does not need to repeat
the English messages. `zig build maketranslations` adds missing keys as `null`, and
`zig build maketranslations -- --check` catches them in CI.

The translator is just a language, so to use it for every issue, keep the language in a
`threadlocal` and forward to it from [`schema_validator_options`](#global-messages).
`parseLanguage` picks the language from a locale or an `Accept-Language` value:

```zig
threadlocal var language: i18n.Language = .en;

pub const schema_validator_options: sv.Options = .{ .writeIssue = writeIssue };

fn writeIssue(issue: sv.Issue, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try LocalizedIssues.writeIssue(.{ .l = .{ .language = language } }, issue, w);
}

language = i18n.Translator.parseLanguage("pt_BR.UTF-8") orelse .en;
std.debug.print("{f}\n", .{issue}); // username deve ter pelo menos 10 caracteres
```

## API

- `Schema.parseJson(allocator, json)` parses and validates a JSON string.
- `Schema.validate(allocator, value)` validates a Zig value such as an anonymous struct literal.
- `Schema.parseFields(allocator, fields)` validates name/value string pairs.
- `Schema.stringify(value, options, writer)` and `Schema.stringifyAlloc(allocator, value, options)`
  write a value as JSON (see [Writing JSON](#writing-json)).
- `sv.validate(V, ...)`, `sv.parseJson(V, ...)`, `sv.stringify(V, ...)` and the rest do the same
  for any validator `V`.
- `Schema.Type` is the output struct type.
- `schema_validator_options: sv.Options` in your root file sets the global `writeIssue` (see
  [Global messages](#global-messages)).
- `Array(...).ItemValidator` is the validator of the array's items.

`validate`, `parseJson` and `parseFields` return `Owned(T)`, with `deinit()` and a `result` field.
The `*Leaky` variants return the `Result(T)` alone. `Result(T)` is a union:

- `.ok` holds the value
- `.invalid` holds a `[]const Issue`. Each issue has `segments`, `path(root_label)` and a `code`.
  `code` is a `Code` union, such as `.required` or `.{ .min_length = 3 }`. Format an issue with
  `{f}` for the default English message, such as `age must be at least 18`
- `value()` returns the value or `null`, and `issues()` returns the issues or an empty slice

Malformed JSON is reported as an issue and does not return an error. The only error is `error.OutOfMemory`.

### Custom validators

A validator is any type with a `Type` declaration and a
`fromValue(arena, input, path: *const sv.extend.Path, diag: *sv.extend.Diagnostics) sv.extend.Error!?Type`
function. Add `fromJson`, `fromText` or `writeJson` to support JSON, query fields or custom JSON
output, and `required` or `nullable` declarations to change the defaults. Report problems with
`diag.add(path, code)`.

## Development

```sh
zig build test   # run the tests
zig build run    # run the example in src/main.zig
```

## License

[MIT](LICENSE)
