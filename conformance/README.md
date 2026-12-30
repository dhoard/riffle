# Riffle 0.1.0 conformance suite

This directory is a language-independent test contract for Riffle 0.1.0. It is derived from
[`LANGUAGE_SPEC.md`](../LANGUAGE_SPEC.md), not from any implementation. The Java, Python, Go, Rust, TypeScript, C#, Zig, and Lua implementations all execute these fixtures directly,
and any other implementation can use them without reading implementation source.

The live fixtures use the five value introducers of LANGUAGE_SPEC.md §5 and §9.2: `key = text` or
`key = "text"` for single-line text with optional paired outer quotation marks, `key ~` for
explicit null, `key < EOF` for a heredoc, and `key {` / `key [` for block collections, whether
empty or nonempty, closed by `}` / `]` on standalone lines; an array element is the same value
without a key. There is no standalone quotation-mark introducer and no escape mechanism. Inline
collections such as `key {}`, `key []`, and `key { a = b }` produce `TRAILING_TOKENS`.
At the root, `{}` and `[]` produce `INVALID_KEY` because the key is missing.

Some fixtures deliberately exercise retired syntax and expect it to be rejected:
`invalid.legacy-null`, `invalid.legacy-map`, `invalid.legacy-heredoc` and the other
`invalid.legacy-*` cases hold the earlier contiguous operators (`=~`, `={`, `=[`, `=<`) and expect
`INVALID_VALUE`; the `invalid.legacy-colon-*` cases hold the older colon forms and expect
`INVALID_KEY` when the line holds a value introducer (`k : {`) and `MISSING_ENTRY_DELIMITER` when
it holds none. `valid.migrated-quoted-assignments` shows earlier quoted assignments rewritten with
the five-introducer syntax so that each keeps its meaning.
Heredoc fixtures retain some historical `raw-block` case IDs, but their syntax is the `< EOF`
heredoc of LANGUAGE_SPEC.md §5.2.

## Layout

```text
conformance/
  README.md                 this file
  manifest.json             case list and expectations
  valid/                    documents that must parse
  invalid/                  documents that must be rejected
  canonical/                expected canonical output
  schema/                   separate schema suite and manifest
```

## Manifest schema

`manifest.json` has `schemaVersion: 1` and a `cases` array, and three informative top-level fields:
`description` (free text), `defaultEncoding` (always `UTF-8`), and `defaultLineEndings` (always
`LF`). A runner ignores `description` and MAY check the other two. A runner MUST reject a manifest
field, case field, `expectation`, semantic `kind`, accessor `as`, or `options` key that this file
does not define, so the manifest stays one contract rather than a dialect: an undefined top-level
field rejects the whole manifest, and anything undefined inside a case fails that case. Every case
has an `id`, which is
unique and stable (such as `valid.raw-blocks`), and an `expectation`, which selects the remaining
fields:

| `expectation` | What it checks | Required fields | Optional fields |
| --- | --- | --- | --- |
| `valid` | A document parses, writes canonical bytes, and reads back | `input`, `expectedCanonical`, `semantics` | `accessors`, `options`, `encoding` |
| `invalid` | A document is rejected with one category at one line | `input`, `errorCategory`, `errorLine` | `options`, `encoding` |
| `write` | A value tree built in code serializes to exact bytes (spec §11) | `tree`, `expectedCanonical` | `options` |
| `write-invalid` | A value tree that no document can hold is refused (spec §11.2, §12) | `tree` | `options` |
| `path-valid` | A path parses to these segments and renders back to the same text (spec §10.1) | `path`, `segments` | |
| `path-invalid` | A path is refused with this access category (spec §10.1, §13.3) | `path`, `error` | |
| `stream-valid` | A stream parses to the listed documents, writes canonical bytes, and reads back | `input`, `expectedCanonical`, `documents` | `options`, `encoding` |
| `stream-invalid` | A stream is rejected with one category at one line | `input`, `errorCategory`, `errorLine` | `options`, `encoding` |
| `stream-write` | A list of document trees serializes to exact bytes | `trees`, `expectedCanonical` | `options` |
| `stream-write-invalid` | A document stream that cannot be serialized is refused | `trees` | `options` |

| Field | Meaning |
| --- | --- |
| `input` | Path relative to `conformance/`, using `/` separators |
| `expectedCanonical` | Path to the exact expected canonical bytes |
| `errorCategory` | The stable parse error category of spec §10 |
| `errorLine` | The 1-based line spec §10 requires for that category, as a JSON number |
| `encoding` | Source encoding when it is not the default `UTF-8`: `UTF-8 with BOM` or `invalid UTF-8` |
| `options` | Host options; the only key is `maxDepth`, a lower nesting limit of spec §12, as a JSON number from 0 to 256. Without `options` the portable limit of 256 applies. |
| `semantics` | Leaf assertions on the parsed tree; `[]` means no assertions beyond canonical bytes |
| `accessors` | Value-interpretation and path-resolution assertions (spec §10.1, §13) |
| `tree` | A value tree in the notation below |
| `trees` | A JSON array of value trees, one per document; an empty array is an unrepresentable stream |
| `documents` | For `stream-valid`, a non-empty array of objects with optional `semantics` and `accessors` arrays, one per document in order |
| `segments` | The segments of a parsed path, in order: `{"key": "<text>"}` or `{"index": "<decimal>"}` |
| `error` | For `path-invalid`, `INVALID_PATH` or `OUT_OF_RANGE` |

The category and the line of an `invalid` case are both compared; the column, the message, and the
source name are not. Spec §9.2 decides which of several faults is reported, and spec §10 gives the
line for each category, so the pair is the same for every conforming parser.

### Semantic assertions

A semantic assertion has `path`, `kind`, and (for `string` only) a string-valued `value`:

- `kind` is one of `string`, `null`, `map`, `array`, or `missing`.
- `null` asserts that a value is present and of kind explicit null; it is distinct from both a
  string and `missing`.
- `missing` asserts that no key or element exists at the path: reading the path reports the access
  category `MISSING` (spec §13.3). Any other outcome, including `WRONG_KIND`, fails the assertion.
- Paths use the normative absolute path syntax of spec §10.1: a leading `/`, slash-separated key
  segments, and `[n]` array indexes, for example `/server/endpoints[0]/port` and
  `/schema.version`. A dot is an ordinary key character. A slash segment is always a map key and a
  bracket is always an array index; the two are never inferred from the value. The root is `/`.

### Accessor assertions

An accessor assertion reads the value at `path` as the interpretation named by `as`, and has
either an expected `value` or an expected `error`:

```json
{ "path": "/port", "as": "integer64", "value": "8080" }
{ "path": "/big", "as": "integer32", "error": "OUT_OF_RANGE" }
{ "path": "/servers/0", "as": "string", "error": "WRONG_KIND" }
```

| `as` | Interpretation | Form of `value` |
| --- | --- | --- |
| `string` | the string itself | the exact text |
| `integer32` | signed 32-bit integer | base-10 text, with `-` for negatives and no `-0` |
| `integer64` | signed 64-bit integer | base-10 text, with `-` for negatives and no `-0` |
| `decimal` | exact decimal | normalized `<coefficient>E<exponent>`, described below |
| `boolean` | boolean | `true` or `false` |
| `map`, `array`, `null` | the collection or explicit null itself | no `value`; without an `error`, the read must succeed |

- Expected values are always JSON strings, never JSON numbers, so no JSON parser can round them.
- A decimal `value` is the normalized form of spec §13.2: an optional `-`, the coefficient digits
  with no leading or trailing zeros, `E`, and the normalized exponent in base 10 with no `+`. For
  example `1.50` is `15E-1`, `8080` is `808E1`, `1e3` is `1E3`, and zero is `0E0`.
- `error` is an access category from spec §13.3: `MISSING`, `WRONG_KIND`, `INVALID_FORMAT`,
  `OUT_OF_RANGE`, or `INVALID_VALUE`. The path is resolved first (spec §13.3), so a path that
  applies a key segment to an array, or an index to a map or a string, is `WRONG_KIND`, and a
  representable index past the end of an array is `MISSING`. An accessor path is always an
  addressable path; malformed and out-of-range paths are `path-invalid` cases.

### Value trees

A `tree` describes a value built in code rather than parsed, so that a serializer can be tested
with values no document spells directly, and with values no document can hold:

| Notation | Value |
| --- | --- |
| a JSON string | a Riffle string with exactly that text |
| `{"null": true}` | explicit Riffle null |
| `{"map": [["key", value], ...]}` | a map with those entries in that order |
| `{"array": [value, ...]}` | an array with those elements in that order |

Map entries are pairs rather than JSON object members, because JSON object order is not reliable in
every JSON library. The keys of one map's pairs are distinct; a manifest that repeats one is
malformed rather than a `write-invalid` case. A `write` case requires a map at the root and compares the serialized bytes with
`expectedCanonical`; a runner also parses those bytes back and compares the result with the tree. A
`write-invalid` case passes when the implementation refuses the tree, either when the tree is built
or when it is written, and produces no output.

The manifest holds no unpaired surrogate in any JSON string, because several JSON libraries reject
one or replace it with `U+FFFD`. Strings that hold an unpaired surrogate exist only in some host
languages (language spec Appendix B), so an implementation in such a language tests that refusal
with its own tests.

## Source encodings

All `.riffle` files are UTF-8. A case whose input begins with a UTF-8 BOM says so with
`"encoding": "UTF-8 with BOM"`. `valid/line-endings-crlf.riffle` and `valid/raw-block-crlf.riffle`
use CRLF; all other text fixtures use LF, and several `invalid/` fixtures contain a lone carriage
return on purpose. Every `.bin` file under `invalid/` is deliberately not valid UTF-8, is marked
`"encoding": "invalid UTF-8"`, and is stored as raw bytes rather than as a JSON string.

Fixtures hold control characters, `U+FEFF`, `U+0085`, `U+2028`, `U+00A0`, and other characters that
editors and tools tend to change. Read and write them as bytes, and never let a tool normalize line
endings, strip a BOM, or trim whitespace in this directory.

The Java runner passes fixture paths to `Riffle.parse(Path, options)`, which performs strict UTF-8
decoding. Implementations that parse from strings or readers must also reject unpaired
surrogates as specified in §3.1. Spec §9.2 checks the whole stream for malformed UTF-8, a lone
CR, and a misplaced BOM, in that order, before any line is read, so any of these faults wins
over every other fault in the stream.

## Required implementation behavior

For every `valid` case:

1. Parse the input into the four-kind value model: string, explicit null, map, and array.
2. Produce the canonical output described in spec §11 and compare **bytes exactly** with
   `expectedCanonical`: UTF-8, LF, four-space indentation, final LF (or zero bytes for an empty
   document), no BOM, no comments.
3. Reparse that canonical output and assert semantic equality.
4. Write the reparsed value again and assert byte-identical output.
5. Satisfy every semantic assertion and every accessor assertion.

For every `invalid` case, reject the whole document and report the exact `errorCategory` at the
exact `errorLine`. Diagnostic messages, source-name formats, and column-counting units are
implementation-specific and are not asserted here.

For every `write` case, serialize the tree with the case's options and compare **bytes exactly**
with `expectedCanonical`, then parse the output and compare it with the tree. For every
`write-invalid` case, refuse the tree.

For every `path-valid` case, parse the path, compare its segments, and render it back to the same
text. For every `path-invalid` case, refuse the path with the exact `error` category.

For every `stream-valid` case, parse the input into a non-empty list of root maps, require the
document count to equal the `documents` array length, write the list with the stream serializer,
compare bytes exactly with `expectedCanonical`, reparse and compare each document semantically,
write the reparsed list again for byte idempotence, and check each document's `semantics` and
`accessors`. For every `stream-invalid` case, the whole stream is rejected with the exact
`errorCategory` at the stream-global `errorLine`. For every `stream-write` case, build the `trees`,
serialize the list, compare bytes exactly, and reparse to compare each document. For every
`stream-write-invalid` case, refuse the list; an empty `trees` array is the canonical example.

A single-document `valid` or `write` case is still exactly one document. The stream expectations
use `---` document separators as specified in LANGUAGE_SPEC.md §9.2 and §11.1. Line numbers in
stream cases are stream-global: the separators count as physical lines, and a `U+FEFF` is a BOM
only at the first character of the stream, not of each document.

Every implementation should also demonstrate:

- No type inference: text remains a string until a program interprets it.
- The same interpretation for a value written as bare single-line text, as paired-quoted single-line text, or in a heredoc.
- Exactly the forms of spec §13, without delegating to host-language number or boolean parsers.
- Explicit null presence, equality, access, and round-trip behavior.
- Heredoc content that is never read as comments, block comments that never read heredoc
  delimiters, and deterministic canonical delimiter collision selection (`EOF`, `EOF1`, ...).
- Preservation of map insertion order and array order.

## Adding a case

1. Add the input file under `valid/` or `invalid/` (use a `.bin` extension for non-UTF-8 bytes).
   `write` and `path` cases have no input file.
2. For a valid case, generate the expected bytes with a conforming serializer and add them under
   `canonical/`. Review the bytes; do not blindly accept generated output for a behavior change.
3. Add one manifest entry with a stable `id` and the fields its `expectation` requires. Derive
   `errorCategory` and `errorLine` from spec §9.2 and §10, not from one implementation's output.
4. Run the suite in every implementation: from the repository root use `./build.sh` (or a
   language selector such as `./build.sh --go-only`). The Java runner is
   `cd implementations/java && ./mvnw test -Dtest=ConformanceTest`; the Python runner is
   `cd implementations/python && python3 run_conformance.py`; Go runs
   `cd implementations/go && go test -run '^TestLanguageConformance$' ./...`; Rust runs
   `cd implementations/rust && cargo test --test language_conformance`; TypeScript runs
   `cd implementations/typescript && npm run build && node dist/test/run-conformance.js`.
   For C#, Zig and Lua, use the [module commands](../CONTRIBUTING.md#verification).

Every runner reads the manifest at runtime. Adding a manifest entry and its files is sufficient;
no per-language fixture list needs to be edited.
