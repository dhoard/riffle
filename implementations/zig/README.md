# Riffle for Zig

Zig implementation of **Riffle 0.1.0** (`LANGUAGE_SPEC.md`) and **Riffle schema version 0.1.0**
(`SCHEMA_SPEC.md`). It uses only the Zig standard library and is tested with Zig 0.17.1. It is one
of eight independent implementations in this repository; none is a port of another.

## Requirements

- Zig 0.17.1 or a compatible toolchain.
- No runtime dependencies, no build-time dependencies.
- Conformance runners read the shared JSON manifests at runtime and use only the standard library.

## Quick example

```zig
const std = @import("std");
const riffle = @import("riffle");

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = try riffle.parseOne(a, "port = 8080\nowner ~\n", .{});
    const doc = switch (parsed) {
        .success => |docs| docs[0],
        .failure => return error.InvalidDocument,
    };
    const out = try riffle.writeOne(a, &doc, .{});
    if (out != .success or !std.mem.eql(u8, out.success, "port = 8080\nowner ~\n")) {
        return error.InvalidOutput;
    }

    const loaded = try riffle.loadSchema(a, serviceSchema, .{});
    const schema = switch (loaded) {
        .success => |s| s,
        .parse_error, .schema_error => return error.InvalidSchema,
    };
    const problems = try riffle.validateSchema(a, &schema, &doc);
    if (problems.len != 0) return error.InvalidDocument;
    const filled = try riffle.applyDefaults(a, &schema, &doc, .{});
    if (filled != .success) return error.DefaultsFailed;
}

const serviceSchema =
    \\riffleSchema = 0.1.0
    \\root {
    \\    type = map
    \\    keys {
    \\        port {
    \\            type = integer
    \\            min = 1
    \\            max = 65535
    \\        }
    \\        owner {
    \\            type = null
    \\        }
    \\        label {
    \\            type = string
    \\            optional = true
    \\            default = service
    \\        }
    \\    }
    \\}
    \\
;
```

(Use `try` to propagate allocation failures. Parsing, writing, loading schemas and applying
defaults return tagged unions. `validateSchema` returns a slice of problems, empty on success.)

## Value model, ownership, and API

`Value.data` holds one of four kinds: `.string` (`[]const u8`), `.null_value`, `.map` (`Map` with insertion-ordered
`entries: std.ArrayList(Entry)`), or `.array` (`std.ArrayList(Value)`). Explicit null is a
real value distinct from an absent key. Maps preserve insertion order. The parser, `mapAppend` and the writer reject duplicate keys. Parsed values carry one-based `line` and
byte-based `column` metadata (`null` for values built in code).

All allocations use the allocator passed to each call. The intended lifetime model is an arena:
the caller owns an allocator/arena that outlives the returned values, schemas, problems, and
diagnostics. Temporary internal buffers are freed; returned trees and diagnostic strings remain
owned by the caller's allocator.

| Area | Exports | Notes |
| --- | --- | --- |
| Parsing | `riffle.parse`, `riffle.parseOne` | Return `ParseResult` (`.success: []Value` or `.failure: Diagnostic`). `parseOne` returns a one-element slice or a `DOCUMENT_COUNT` failure. A standalone `---` line separates documents at root depth. |
| Writing | `riffle.write`, `riffle.writeOne` | Return `WriteResult` (`.success: []u8` or `.failure: Diagnostic`). Canonical UTF-8, LF, four-space indentation; multi-document streams begin with `---`. |
| Paths | `riffle.parsePath`, `riffle.renderPath`, `riffle.resolve`, `riffle.resolveSegments`, `riffle.find`, `riffle.exists` | Absolute paths such as `/server/endpoints[0]/port`; `find` suppresses only `MISSING`. |
| Access | `riffle.asString`, `asInt32`, `asInt64`, `asDecimal`, `asBoolean`, `asMap`, `asArray`, `asNull`, `isNull`; `riffle.interpretInt32`, `interpretInt64`, `interpretDecimal`, `interpretBoolean`, `decimalCompare`, `formatDecimal` | Exact §13 grammars; decimals are normalized `Decimal { negative, coefficient, exponent }` values and never use floating point. |
| Patterns | `riffle.compilePattern`, `riffle.fullmatch` | Strict I-Regexp profile with a non-backtracking Thompson NFA. `compilePattern` returns `PatternResult`; `fullmatch(allocator, &pattern, subject) !bool`. |
| Schemas | `riffle.loadSchema`, `loadSchemaDocument`, `parseWithSchema`, `riffle.validateSchema`, `riffle.applyDefaults`, `riffle.validateDocuments`, `riffle.applyDefaultsDocuments`, `META_SCHEMA_TEXT` | Load results distinguish parse failures, schema problems, and success. Schema problems are `Problem { category, path, line, column, reason }`; stream problems wrap `DocumentProblem { document, problem }` with a zero-based document index. |
| Errors | `riffle.Diagnostic`, `Problem`, `DocumentProblem`, `Options` | Reasons never contain scalar values from a document. `Options{ .max_depth = n }` lowers the portable nesting limit. |

Validation never inserts defaults and never mutates its input. `applyDefaults` validates first,
then returns a new tree with absent optional defaulted members appended in declaration order;
inserted values carry no source metadata. Stream schema policies are `riffle.schema.Policy`
(`uniform`, `list`, or `selector` with a context and callback).

### Value-tree construction

Use `riffle.Value.str(text, null, null)`, `nullValue(null, null)`, `emptyMap(null, null)` or
`emptyArray(null, null)` for values without source positions. Append entries with
`riffle.model.mapAppend(allocator, &doc.data.map, key, value)`. A repeated key returns
`error.DuplicateKey` and leaves the map unchanged. The writer also rejects duplicate entries
added directly to a map with `INVALID_TREE`.

## Documented limits

- `\p{…}` and `\P{…}` use the generated Unicode 17.0.0 table in `src/unicode_categories.zig`
  (SCHEMA_SPEC §6), independent of host Unicode data.
- Range-quantifier counts above 1000, groups nested more than 100 levels, and pattern size
  (SCHEMA_SPEC §14) above 100,000 are rejected with an `INVALID_PATTERN` result. Size arithmetic
  saturates so oversized nested quantifiers fail promptly.
- Parsing, writing, and defaults apply the portable nesting limit `riffle.model.MAX_DEPTH` (256, spec §12).
  `Options.max_depth = null` means 256; 0 to 256 selects a lower limit; larger values produce an
  `INVALID_CONFIGURATION` failure. The limit counts every explicit map or array block, including
  empty blocks; the implicit root map is depth zero. In a stream it applies per document.
- `minLength`, `maxLength`, and pattern matching count Unicode scalar values (code points).
- Columns count UTF-8 bytes; the specification leaves the column unit implementation-defined.

## Build, test and conformance

From this directory (`implementations/zig`):

```shell
zig fmt --check src build.zig
zig build test
zig build run-conformance
zig build run-schema-conformance
zig build                      # installs zig-out/bin/run-conformance and run-schema-conformance
./zig-out/bin/run-conformance --suite ../../conformance --json out.json -v
./zig-out/bin/run-schema-conformance --suite ../../conformance/schema -v
```

`zig build test` runs the unit and contract suite (parse/write, streams, paths, accessors, patterns,
schemas/defaults, deep trees, secrecy, runner manifest checks). The runner executables discover
cases from the shared JSON manifests at runtime, reject undefined fields, support `--suite`,
`--json OUT`, and `--verbose`/`-v`, and exit 0 on success, 1 on a case failure, and 2 when the
manifest is rejected. From the repository root, `./build.sh --zig-only` runs formatting, unit
tests, both conformance suites and `zig build` to install the runners. The shared checks run
with `./build.sh` without a selector.

## Packaging

The library is the `src/` Zig module rooted at `src/riffle.zig`, plus this `README.md` and the MIT
`LICENSE` (byte-identical to the root license). `src/meta-schema.riffle` is a byte-identical copy
of the §15 meta-schema embedded with `@embedFile`; `src/unicode_categories.zig` is generated by
`scripts/generate-unicode-categories.py`. No artifacts are published from this repository.

## Links

- [Repository README](../../README.md)
- [Language specification](../../LANGUAGE_SPEC.md)
- [Schema specification](../../SCHEMA_SPEC.md)
- [Conformance contract](../../conformance/README.md)
- [License](../../LICENSE)
