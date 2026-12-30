# Riffle for Python

Python 3 implementation of **Riffle 0.1.0** (`LANGUAGE_SPEC.md`) and **Riffle schema version 0.1.0**
(`SCHEMA_SPEC.md`), using only the Python standard library. It is one of eight independent
implementations in this repository and implements the same contract and
[shared conformance corpus](../../conformance/README.md).

## Requirements

- Python 3.9 or newer (tested with Python 3.14).
- No runtime dependencies.
- `pytest` for the unit tests, `coverage` for the root gate's coverage floor, and `build` for
  wheel/sdist packaging (development only).

## Quick example

```python
import riffle

doc = riffle.parse_one(b"port = 8080\nowner ~\n")
riffle.as_int64(riffle.get(doc, "/port"))      # 8080
riffle.is_null(riffle.get(doc, "/owner"))   # True
riffle.write_one(doc)                          # b"port = 8080\nowner ~\n"

schema = riffle.load_schema(b"""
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
""")
assert schema.validate(doc) == []
filled = schema.apply_defaults(doc)
assert riffle.write_one(filled) == b"port = 8080\nowner ~\nlabel = service\n"
```

## Value model and API

Riffle has four value kinds: `Str`, `Null`, `Map`, and `Arr`. `Map` preserves insertion order and
refuses duplicate keys (`Map.from_pairs`); `Null` is an explicit value distinct from an absent key
and from the empty string. Every value carries optional source metadata (`line`, `column`, `path`),
which is ignored by `semantic_equal`.

Public exports include:

- Patterns: `compile_pattern(source)` returns a pattern with `fullmatch(subject)`.

- Parsing and writing: `parse(data, max_depth=None)` takes UTF-8 bytes or text and returns a non-empty list of root maps; `parse_one` requires exactly one; `write(documents)` returns bytes and `write_text(documents)` returns text for a non-empty sequence; `write_one`/`write_one_text` serialize one document. A standalone `---` starts a document at root depth. It is content inside heredocs and block comments and raises `UNEXPECTED_SEPARATOR` inside an open collection.
- Paths: `parse_path`, `render_path`, `resolve`, `get`, `find`, `exists`.
- Typed interpretations: `interpret_int32`, `interpret_int64`, `interpret_decimal`,
  `interpret_boolean`, `as_string`, `as_int32`, `as_int64`, `as_decimal`, `as_boolean`, `as_map`,
  `as_array`, `is_null`, `as_null`, and the normalized exact `RDecimal`.
- Schemas: `load_schema`, `load_schema_document`, `parse_with_schema`, `Schema`, `Problem`,
  `DocumentProblem`, `validate_documents`, `apply_defaults_documents`, and the embedded
  `META_SCHEMA_TEXT`. Stream helpers accept one schema, a positional schema list, or a
  `(index, document)` selector; problems carry the zero-based document index.
- Errors: `RiffleError`, `RiffleParseError`, `RiffleAccessError`, `RiffleDocumentCountError`,
  `RiffleConfigurationError`, `RiffleWriteError`, `RiffleSchemaError`, `RiffleValidationError`,
  `RiffleStreamValidationError`, `PatternError`.

Validation never inserts defaults and never mutates the input; `Schema.apply_defaults` validates
first, then returns a new tree with absent optional members filled in declaration order. A loaded
`Schema` is immutable and safe to share between threads.

## Documented limits

- `\p{…}` uses the generated Unicode 17.0.0 table in `riffle/unicode_categories.py` (spec §6), not the
  `unicodedata` module of the running Python.
- A range-quantifier count above 1000 is rejected as `INVALID_PATTERN`.
- Pattern groups nest at most 100 levels, and a pattern size (SCHEMA_SPEC §14) is at most 100,000.
- `parse`, `write`, `load_schema`, and `apply_defaults` apply the portable nesting limit
  `MAX_DEPTH` (256, spec §12). `max_depth=None` means that limit; an integer from 0 to 256 selects a
  lower one, and any other value raises `RiffleConfigurationError`. The limit counts every explicit
  map or array block, including empty
  blocks; the implicit root map is depth zero, and strings, nulls, heredocs, and comments do not
  count. In a stream the limit applies per document and resets at each `---` separator.

## Build, test and conformance

From this directory (`implementations/python`):

```shell
python3 -m pytest -q -p no:cacheprovider tests
python3 run_conformance.py --suite ../../conformance
python3 run_schema_conformance.py --suite ../../conformance/schema
```

The runners default to those shared suite paths; `--json OUT` writes a summary and `-v` prints
failure details. Exit status is 0 on success, 1 when a case fails, and 2 when the manifest is
rejected. From the repository root, `./build.sh --python-only` runs the unit tests, both suites,
a 94% combined statement and branch coverage check, and the package smoke test.
With `--offline` the package smoke test is skipped.

## Packaging

`pyproject.toml` builds a standard wheel and sdist with the `setuptools` backend, including the
embedded `meta-schema.riffle`, README, and MIT license. The package is intended to be published as
`riffle`, but it is not published from this repository; local builds are verified with an isolated
installation smoke test. `LICENSE` is a byte-identical copy of the repository license.

## Links

- [Repository README](../../README.md)
- [Language specification](../../LANGUAGE_SPEC.md)
- [Schema specification](../../SCHEMA_SPEC.md)
- [Conformance contract](../../conformance/README.md)
- [License](../../LICENSE)
