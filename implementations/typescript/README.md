# Riffle for TypeScript

TypeScript implementation of **Riffle 0.1.0** (`LANGUAGE_SPEC.md`) and **Riffle schema version
0.1.0** (`SCHEMA_SPEC.md`), with no runtime dependencies. It is one of eight independent
implementations in this repository (Java, Python, Go, Rust, TypeScript, C#, Zig, Lua). All eight
implement the same contract and the same [shared conformance corpus](../../conformance/README.md); none is a port of
another.

## Requirements

- Node.js 18 or newer at runtime (verified with 18.20.8, 22.8.0, 26.7.0 and 26.15.1). The library
  core imports no Node.js modules; it uses only ECMAScript 2022 and `TextEncoder`/`TextDecoder`.
  Other JavaScript runtimes are not tested.
- Node.js 22.8 or newer with npm to build and test (the coverage floors need it).
- No runtime dependencies.
- Development: `typescript` and `@types/node`, pinned exactly in `package.json` and `package-lock.json`.

## Quick example

```ts
import { RiffleSchema, parseOne, writeOne } from "riffle";

const doc = parseOne("port = 8080\nowner ~\n");
doc.get("/port").asInt64();        // 8080n
doc.get("/owner").isNull();     // true
writeOne(doc);                     // "port = 8080\nowner ~\n"

const schema = RiffleSchema.load(`riffleSchema = 0.1.0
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
`);
schema.validate(doc);              // [] when valid
writeOne(schema.applyDefaults(doc)); // "port = 8080\nowner ~\nlabel = service\n"
```

## Value model and API

Riffle has four value kinds, which map to the classes `RiffleString`, `RiffleNull`, `RiffleMap` and `RiffleArray`, all subclasses of `RiffleValue`:

- **Strings.** `RiffleString.value` holds the text. Text remains a string until a program interprets it with an accessor.
- **Explicit null.** `RiffleNull` is a present value of its own kind. It is distinct from an absent key and from the empty string.
- **Maps.** `RiffleMap` is insertion-ordered (backed by a JavaScript `Map`, so integer-like keys keep their order) and refuses duplicate keys.
- **Immutability and metadata.** Values are immutable. Parsed values carry `location` (1-based line and code-point column) and `path`. Values built in code have neither. Metadata never affects `equals`.

Public exports:

| Area | Exports | Notes |
| --- | --- | --- |
| Parsing | `parse(input, options?)`, `parseOne` | `parse` returns a non-empty `RiffleMap[]`. `input` is a `string` or UTF-8 `Uint8Array`. A standalone `---` line separates documents at root depth. `parseOne` requires exactly one document. |
| Writing | `write(documents, options?)`, `writeOne`, `writeBytes`, `writeOneBytes` | Canonical output as text or UTF-8 bytes. |
| Paths | `RifflePath.parse`, `RifflePath.of`, `toString`, `value.get(path)`, `value.find(path)`, `value.exists(path)`, `map.require(key)` | `find` and `exists` suppress only `MISSING`. |
| Interpretations | `asString`, `asInt32` (number), `asInt64` (bigint), `asDecimal` (`RiffleDecimal`), `asBoolean`, `asMap`, `asArray`, `asNull`, `isNull` | Standalone forms: `interpretInt32`, `interpretInt64`, `interpretDecimal`, `interpretBoolean`. |
| Schemas | `RiffleSchema.load(input, options?)`, `RiffleSchema.fromDocument(doc, options?)`, `schema.validate(value)`, `schema.applyDefaults(doc)`, `parseWithSchema`, `Problem`, `META_SCHEMA_TEXT` | `validate` returns `Problem[]` (`category`, `path`, `location`, `reason`). |
| Streams | `validateDocuments(documents, selection)`, `applyDefaultsDocuments`, `DocumentProblem` | `selection` is one schema, a positional schema list, or an `(index, document) => schema` selector. |
| Patterns | `CompiledPattern.compile(source).matches(text)` | The I-Regexp engine used by schemas. |
| Errors | `RiffleError` | Every error extends it. See [Errors](#errors). |

### Errors

| Error | Thrown when | Carries |
| --- | --- | --- |
| `RiffleParseError` | A document or stream is invalid | `category`, `line`, `column` |
| `RiffleAccessError` | A read fails | `category`, `path`, `location` |
| `RiffleWriteError` | A tree cannot be written canonically | |
| `RiffleConfigurationError` | `maxDepth` is outside 0–256, or a schema list has the wrong length or misses a document | |
| `RiffleDocumentCountError` | A single-document operation is given a stream that does not hold exactly one document | `count` |
| `RiffleSchemaError` | A schema fails to load | the ordered `problems` |
| `RiffleValidationError` | `applyDefaults` or `parseWithSchema` meets problems | the ordered `problems` |
| `RiffleStreamValidationError` | Stream defaults meet problems | the ordered document `problems` |
| `RiffleLimitError` | Validation or defaults would pass the nesting limit | |
| `PatternError` | A pattern is outside the profile | |

Diagnostics never contain scalar values from a document; they may name keys, paths, categories and schema text.

Validation never inserts defaults and never changes its input. `applyDefaults` validates first, then returns a new tree. In that tree, absent optional members that declare a default are filled in after the existing entries, in declaration order. A loaded `RiffleSchema` is frozen and can be reused for any number of validations.

## Documented limits

- **Nesting.** Parsing, writing, schema loading, validation and defaults apply the portable nesting limit `MAX_DEPTH` (256, spec §12).
  - Pass `{ maxDepth: n }` with an integer from 0 to 256 for a lower limit. A schema retains the limit from `load` or `fromDocument`. An out-of-range or non-integer limit throws `RiffleConfigurationError`.
  - The limit counts every explicit map or array block, including empty blocks. The implicit root map is depth zero.
  - In a stream, the limit applies per document.
  - Trees built in code are traversed without recursion, so a tree deeper than the limit is refused with an ordinary error rather than a stack overflow.
- **Unicode categories.** `\p{…}` uses the generated Unicode 17.0.0 table in `src/unicode-categories.ts` (spec §6), never the host's Unicode data.
- **Pattern limits.** Exactly the three limits of schema spec §14 apply:
  - range-quantifier counts of at most 1000;
  - groups nested at most 100 levels deep;
  - a pattern size of at most 100,000.
- **Pattern matching.** Matching uses a Thompson NFA over code points: it never backtracks and runs in linear time. JavaScript `RegExp` is not used.
- **Integers and decimals.** 64-bit integers use `BigInt`. Decimals keep their coefficient digits and a `BigInt` exponent and never pass through binary floating point.
- **Columns.** Columns count Unicode code points.

## Build, test and conformance

From this directory (`implementations/typescript`):

```shell
npm ci                      # install the pinned dev tools
npm run build               # embed the meta-schema and compile with tsc (strict)
npm test                    # unit tests (node --test)
npm run coverage            # unit tests with 98% line, 96% branch and 98% function floors
node dist/test/run-conformance.js          # language suite (../../conformance)
node dist/test/run-schema-conformance.js   # schema suite (../../conformance/schema)
```

The runners accept `--suite DIR`, `--json OUT` (a summary), and `-v` (failure details). They exit
with 0 on success, 1 when a case fails, and 2 when the manifest is rejected; an undefined manifest
field or case field is never ignored. From the repository root, `./build.sh --typescript-only` runs
the coverage version of the unit tests and both suites, then packs the library with `npm pack` and installs the tarball into a
temporary consumer project as a smoke test.

`src/meta-schema.riffle` is the package's byte-identical copy of the schema spec §15 meta-schema;
`scripts/check-meta-schema.py` at the repository root verifies it. The build embeds it into the
generated module `src/generated/meta-schema-text.ts` (build output, not committed), and a unit test
checks that the embedded text equals the file. `src/unicode-categories.ts` is generated by
`scripts/generate-unicode-categories.py`; do not edit either generated file by hand.

## Packaging

`npm pack` produces a tarball holding `dist/src/` (JavaScript and type declarations),
`src/meta-schema.riffle` (also exported as `riffle/meta-schema.riffle`), this README and the MIT
license. The package is named `riffle` but is not published from this repository. `LICENSE` is a
byte-identical copy of the repository license.

## Links

- [Repository README](../../README.md)
- [Language specification](../../LANGUAGE_SPEC.md)
- [Schema specification](../../SCHEMA_SPEC.md)
- [Conformance contract](../../conformance/README.md)
- [License](../../LICENSE)
