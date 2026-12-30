# Riffle schema conformance suite

This directory is a language-independent test contract for **Riffle schema version 0.1.0**. It is
derived from [`SCHEMA_SPEC.md`](../../SCHEMA_SPEC.md), not from any implementation. The Java, Python,
Go, Rust, TypeScript, C#, Zig, and Lua implementations all execute these fixtures directly, and any other
implementation can use them without reading implementation source.

Schema documents, data documents, defaults and the meta-schema use Riffle's value introducers
(`key = text`, paired `key = "text"`, `key ~`, heredocs `key < EOF`, and block collections `key {` /
`key [` closed on separate `}` / `]` lines, including for empty collections); there is no standalone
quotation-mark introducer or escape mechanism. Schema semantics include the `null` node type,
explicit null checks, and the `null` alternative of `kindUnion`. The byte-identical meta-schema copy
is the current §15 text.

## Layout

```text
conformance/schema/
  README.md                 this file
  manifest.json             case list and expectations
  meta-schema.riffle        the meta-schema of spec §15, byte-identical to the published copy
  schemas/valid/            schema documents that must load
  schemas/invalid/          schema documents that must be rejected
  documents/                data documents, each paired with one schema
  defaults/                 expected canonical bytes after the defaults operation
  unicode/                  the Unicode 17.0.0 general categories of spec §6, as merged ranges
```

`unicode/general-category-17.0.0.txt` is derived from `UnicodeData.txt` of the Unicode 17.0.0
Character Database: one `first;last;category` line per merged range of hexadecimal code points,
with every other scalar value `Cn` and surrogates omitted. An implementation may generate its
table from this file instead of from the Unicode data; the `pattern.valid.unicode-17-*` cases check
characters assigned in Unicode 14.0 through 17.0 and code points still unassigned in 17.0.

## Manifest schema

`manifest.json` has `schemaVersion: 1` and a `cases` array. A runner MUST reject a field or an
`expectation` that this file does not define: an undefined top-level field rejects the whole
manifest, and anything undefined inside a case fails that case. Every schema and data document in
the suite parses; a parse failure is a failure of the case, never an expected outcome. Every case has an `id`, which is unique and stable
(such as `document.service.port-zero`), and an `expectation`, which selects the remaining fields:

| `expectation` | Required fields | What it checks |
| --- | --- | --- |
| `schema-valid` | `schema` | The schema loads with no problem (spec §11) |
| `schema-invalid` | `schema`, `problems` | Loading reports exactly these problems (spec §11) |
| `document` | `schema`, `input`, `problems` | Validation reports exactly these problems (spec §12) |
| `defaults` | `schema`, `input`, and exactly one of `expectedCanonical` or `problems` | The defaults operation produces these canonical bytes, or reports these problems and inserts nothing (spec §13) |
| `pattern-valid` | `pattern`, `matches`, `nonMatches` | The pattern loads, matches every string of `matches`, and matches no string of `nonMatches` (spec §6) |
| `pattern-invalid` | `pattern` | The pattern is rejected with `INVALID_PATTERN` (spec §6) |
| `stream-document` | exactly one of `schema` or `schemas`, `input`, `problems` | Validating every document of a stream reports exactly these document-indexed problems (spec §12, Streams) |
| `stream-defaults` | exactly one of `schema` or `schemas`, `input`, and exactly one of `expectedCanonical` or `problems` | The stream defaults operation produces these canonical stream bytes, or reports these problems and inserts nothing in any document (spec §13, Streams) |
| `stream-misconfigured` | `schemas`, `input` | Stream validation refuses the configuration: the schema list does not hold one schema per document (spec §12, Streams) |

| Field | Meaning |
| --- | --- |
| `schema` | Schema document, relative to `conformance/schema/`, using `/` separators; for a stream case, the one schema every document is validated against |
| `schemas` | For a stream case, a JSON array of schema documents, one per document in stream order (positional selection) |
| `input` | Data document, relative to `conformance/schema/` |
| `problems` | Ordered list of the problems that MUST be reported, and the only ones |
| `expectedCanonical` | The exact canonical bytes (language spec §11) of the document after defaults are applied; for `stream-defaults`, of the whole stream |
| `pattern` | An I-Regexp as a JSON string; it is the decoded pattern text, not a Riffle spelling of it |
| `matches`, `nonMatches` | JSON strings to match against the pattern; they may hold any Unicode scalar value, including LF and CR |

A problem has exactly three fields:

| Field | Meaning |
| --- | --- |
| `category` | A category name of spec §10 |
| `path` | The path of the value, key, or missing member the problem is about, rendered with the absolute path syntax of the language spec §10.1; the root renders as `/` |
| `line` | The 1-based line of the text the problem is reported at, as spec §10 fixes it |

A problem of a `stream-document` or `stream-defaults` case has a fourth field, `document`: the
zero-based index of the document in the stream. Its `line` is stream-global: separators count as
lines (language spec §9.2).

Columns, source names, and the wording of a reason are implementation-specific and are not
compared. Categories, paths, lines, the order of the list, and the number of problems are
compared exactly, so a case fails when a run reports a problem that is missing, extra, out of
order, or at another path or line.

### The pattern harness

Pattern cases test the I-Regexp profile of spec §6 directly, without a fixture file per pattern. A
runner loads this schema, with the case's `pattern` as the value of `pattern`. The pattern is
the decoded string of the schema's `pattern` value. A runner may build the schema as a value tree,
or write it in any spelling whose decoded text is the pattern (bare single-line text,
paired-quoted single-line text, or a heredoc):

```riffle
riffleSchema = 0.1.0
root {
    type = map
    keys {
        value {
            type = string
            pattern = <pattern>
        }
    }
}
```

- For `pattern-invalid`, loading MUST report exactly one problem: `INVALID_PATTERN` at
  `/root/keys/value/pattern`. Its category, path, and count are compared; its line is not, because
  the spelling of the pattern, and so its line, is up to the runner.
- For `pattern-valid`, loading MUST succeed. Validating a map whose `value` member holds the exact test string MUST
  report no problem for each text of `matches`. For each text of `nonMatches`, it MUST report
  exactly one problem, `PATTERN_MISMATCH` at `/value`.
- A text may hold characters that no Riffle 0.1.0 string spelling can represent (for example CR,
  `U+FEFF`, DEL or another ASCII control character except tab and LF). Build the document in code. A representable
  multiline text can use a heredoc, and boundary whitespace or tabs can use paired outer quotation
  marks. Either way the string the validator sees is exactly the JSON string.

No pattern case uses an empty or blank pattern, because the meta-schema rejects those as `BLANK`
before any pattern check (`schema.invalid.empty-pattern`).

## Required implementation behavior

For every `schema-valid` case, load the schema and report no problem.

For every `schema-invalid` case, load the schema and report exactly the listed problems in the
listed order (spec §11).

For every `document` case, load the schema, then validate the data document against it and report
exactly the listed problems in the listed order (spec §12). An empty `problems` list means the
document is valid and no problem may be reported.

For every `defaults` case, load the schema, parse the data document, and apply defaults (spec §13).
With `expectedCanonical`, write the result canonically and compare **bytes exactly**. The order of
the bytes is the order of insertion that §13 requires. With `problems`, the operation MUST report
exactly those problems and insert nothing.

For every pattern case, follow the pattern harness above.

For every `stream-document` case, load the schema (or each schema of `schemas`), parse the input as
a stream, validate every document against its schema, and report exactly the listed problems with
their document indexes, in the listed order (spec §12, Streams). For every `stream-defaults` case,
apply the stream defaults operation: with `expectedCanonical`, write the resulting stream
canonically and compare bytes exactly; with `problems`, the operation MUST report exactly those
problems and return no document. For every `stream-misconfigured` case, stream validation MUST
refuse the configuration rather than report problems; how the refusal is reported is host-specific.

`meta-schema.riffle` is published so that an implementation can check the two obligations of spec
§15 without a Java resource: it MUST load as a schema, and the case `document.meta-schema-self`,
which validates it as a data document against itself, MUST report no problems.

Implementations should also demonstrate, with their own tests rather than with these fixtures:

- That the keyword vocabulary is closed and that no extension mechanism exists (spec §4).
- That no data value appears in a category, a path beyond the keys it names, or a reason (spec §10).
- That a pattern is matched by an engine that cannot backtrack, including a pathological pattern
  such as `(a+)+b` against 100000 `a` characters (spec §6, §14). The pattern cases fix which
  patterns are accepted and what they match, but they do not measure time.
- That repeated and concurrent validation with one schema give identical results (spec §12).
- That defaults are inserted only by an explicit defaults operation, and never by loading or
  validation (spec §13).
- Explicit null schema behavior: only `null`, `any`, and a `kindUnion` `null` alternative accept
  explicit null; scalar, map, array, and tagged-union nodes reject it as `WRONG_KIND`; a present
  null counts for presence rules and keeps its value instead of receiving a default; null defaults
  are inserted metadata-free; all nulls are duplicates for `unique`; a present null member
  participates in `uniqueKey`; and `memberOf` still requires the four scalar node types.

## Adding a case

1. Add any new schema under `schemas/valid/` or `schemas/invalid/`. Document and stream cases
   use data under `documents/`. Successful defaults cases also need expected bytes under
   `defaults/`. Pattern cases need no files.
2. Add a manifest entry with a stable `id` and the fields required for its expectation. When
   the case specifies `problems`, preserve their order. Derive the list from `SCHEMA_SPEC.md` §10 to §12; do not generate it from one
   implementation and accept whatever that implementation happens to report.
3. Run the suite in every implementation: from the repository root use `./build.sh` (or a
   language selector such as `./build.sh --rust-only`). The Java runner is
   `cd implementations/java && ./mvnw test -Dtest=SchemaConformanceTest`; the Python runner is
   `cd implementations/python && python3 run_schema_conformance.py`; Go runs
   `cd implementations/go && go test -run '^TestSchemaConformance$' ./...`; Rust runs
   `cd implementations/rust && cargo test --test schema_conformance`; TypeScript runs
   `cd implementations/typescript && npm run build && node dist/test/run-schema-conformance.js`.
   For C#, Zig and Lua, use the [module commands](../../CONTRIBUTING.md#verification).

Every runner reads the manifest at runtime. Adding a manifest entry and its files is sufficient; no
per-language fixture list needs to be edited.
