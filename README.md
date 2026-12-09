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
        std.debug.print("{s}: {f}\n", .{ issue.path, issue.code });
    }
}

```

```
username: must be at least 10 characters
age: must be at least 18
tags: must have at most 1 item
tags[0]: must be at most 2 characters
tags[1]: must be at most 2 characters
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
        std.debug.print("{s}: {f}\n", .{ issue.path, issue.code });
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
| `String(config)` | `min`, `max` (length), `regex`, `test` |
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
- `issues()` returns a `[]const Issue`, where each issue has a `path` and a `code`. `code` is a
  `Code` union, such as `.required` or `.{ .min_length = 3 }`; format it with `{f}` for the
  default English message
- `deinit()` frees everything, including `value`

Malformed JSON is reported as an issue and does not return an error. The only error is `error.OutOfMemory`.

## Development

```sh
zig build test   # run the tests
zig build run    # run the example in src/main.zig
```

## License

[MIT](LICENSE)
