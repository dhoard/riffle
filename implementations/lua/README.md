# Riffle for Lua

Lua implementation of **Riffle 0.1.0** (`LANGUAGE_SPEC.md`) and **Riffle schema version 0.1.0**
(`SCHEMA_SPEC.md`). It uses only the Lua standard library and runs on Lua 5.4/5.5 (tested with
Lua 5.5.0). It is one of eight independent implementations in this repository; none is a port of
another.

## Requirements

- Lua 5.4 or newer (tested with Lua 5.5.0); 64-bit integer arithmetic is required.
- No runtime dependencies.
- No build step: the modules load directly with `require`.

## Quick example

```lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local riffle = require("riffle")

local doc = riffle.parse_one("port = 8080\nowner ~\n")
assert(riffle.as_int64(riffle.get(doc, "/port")) == 8080)
assert(riffle.is_null(riffle.get(doc, "/owner")))
assert(riffle.write_one(doc) == "port = 8080\nowner ~\n")

local schema = riffle.load_schema([[
riffleSchema = 0.1.0
root {
    type = map
    keys {
        port {
            type = integer
            min = 1
            max = 65535
        }
        owner {
            type = null
        }
        label {
            type = string
            optional = true
            default = service
        }
    }
}
]])
assert(#schema:validate(doc) == 0)
local filled = schema:apply_defaults(doc)
assert(riffle.write_one(filled) == "port = 8080\nowner ~\nlabel = service\n")
```

## Value model and API

The module `riffle` re-exports the public API. Values are tables with a `kind` field:
`"string"`, `"null"`, `"map"`, or `"array"`. Explicit null is a present value and is distinct from
an absent key (`nil`) and from the empty string. Maps preserve insertion order through an ordered
`entries` array plus an `index` lookup table, and refuse duplicate keys. The writer also rejects repeated keys in modified entry lists. Parsed values carry
one-based `line` and byte-based `column` metadata; values built in code have `nil` metadata.

| Area | Functions | Notes |
| --- | --- | --- |
| Constructors | `Str(text)`, `Null()`, `Map(pairs)`, `Arr(items)` | `Map` takes an array of `{key, value}` pairs and refuses duplicate or invalid keys. |
| Parsing | `parse(bytes, max_depth?)`, `parse_one(bytes, max_depth?)` | Returns a non-empty array of document root maps, or requires exactly one. `bytes` is a Lua string holding strict UTF-8. |
| Writing | `write(docs, max_depth?)`, `write_text`, `write_one(value, max_depth?)`, `write_one_text` | Canonical UTF-8 text with LF and four-space indentation. Streams with several documents begin with `---`. |
| Paths | `parse_path`, `render_path`, `resolve`, `get`, `find`, `exists` | Absolute paths such as `/server/endpoints[0]/port`. `find` suppresses only `MISSING`. |
| Access | `as_string`, `as_int32`, `as_int64`, `as_decimal`, `as_boolean`, `as_map`, `as_array`, `as_null`, `is_null`; `interpret_*`, `decimal_compare` | Interpretations accept only the exact forms of spec §13; numbers and decimals never use floating point. |
| Patterns | `compile_pattern(source)` returning a pattern used as `pattern:fullmatch(subject)` | Strict I-Regexp profile with a non-backtracking Thompson NFA. |
| Schemas | `load_schema`, `load_schema_document`, `parse_with_schema`, `schema:validate(doc)`, `schema:apply_defaults(doc, max_depth?)`, `validate_documents`, `apply_defaults_documents`, `META_SCHEMA_TEXT` | Problems carry `category`, `path`, `line`, `column`, and a reason that never contains document scalar values. |
| Errors | Tables with `kind` (`parse`, `access`, `write`, `configuration`, `document_count`, `schema`, `validation`, `stream_validation`, `pattern`) and the normative fields | Lua functions raise error tables; catch them with `pcall` and inspect `riffle.errors.is_error` or the `kind`/`category` fields. |

Validation never inserts defaults and never mutates its input. `apply_defaults` validates first,
then returns a new tree with absent defaulted optional members appended in declaration order;
inserted values carry no source metadata. `validate_documents` and `apply_defaults_documents`
accept one schema, an array of schemas, or a selector `function(index, document)` where `index` is
zero-based. `DocumentProblem` values carry `.document` (zero-based) and `.problem`.

## Documented limits

- `\p{…}` and `\P{…}` use the generated Unicode 17.0.0 table in `riffle/unicode_categories.lua`
  (SCHEMA_SPEC §6), independent of the host's Unicode data.
- Range-quantifier counts above 1000, groups nested more than 100 levels, and a pattern size
  (SCHEMA_SPEC §14) above 100,000 are rejected with a pattern error (`INVALID_PATTERN` when loaded
  through a schema). Size arithmetic saturates, so oversized nested quantifiers fail promptly.
- Parsing, writing, and defaults apply the portable nesting limit `MAX_DEPTH` (256, spec §12).
  `max_depth = nil` means 256, and an integer from 0 to 256 selects a lower limit; any other value
  raises a configuration error. The limit counts every explicit map or array block, including
  empty blocks; the implicit root map is depth zero. In a stream it applies per document.
- `minLength`, `maxLength`, and pattern matching count Unicode scalar values (code points).
- Columns count UTF-8 bytes; the specification leaves the column unit implementation-defined.
- Strings and schemas are Lua byte strings; strict UTF-8 validation is performed on document
  input and on programmatic strings passed to the writer.

## Build, test and conformance

From this directory (`implementations/lua`):

```shell
lua tests/run_tests.lua
lua run_conformance.lua --suite ../../conformance
lua run_schema_conformance.lua --suite ../../conformance/schema
```

The runners discover cases from the shared JSON manifests at runtime and reject undefined
manifest or case fields. `--json OUT` writes a summary, `-v` prints full failure details, exit
status is 0 when every case passes, 1 when a case fails, and 2 when the manifest is rejected.
From the repository root, `./build.sh --lua-only` runs syntax checks, unit tests, both conformance
suites. Run `./build.sh` without a selector to include the shared checks.

## Packaging

The library is the `riffle/` directory plus this `README.md` and the MIT `LICENSE` (byte-identical
to the root license). `riffle/meta-schema.riffle` is a byte-identical copy of the §15 meta-schema
and is loaded relative to the module; `riffle/unicode_categories.lua` is generated by
`scripts/generate-unicode-categories.py`. Nothing is published from this repository.

## Links

- [Repository README](../../README.md)
- [Language specification](../../LANGUAGE_SPEC.md)
- [Schema specification](../../SCHEMA_SPEC.md)
- [Conformance contract](../../conformance/README.md)
- [License](../../LICENSE)
