# Riffle

Riffle is a small, deterministic, general-purpose structured document language designed for
human and AI authoring. Its main idea is that ordinary text is written directly: after `= `, a
value is single-line text with no escape sequences, and paired outer quotation marks act only as
delimiters when the trimmed text has both. Structure is requested explicitly by the first character
of a value, so one example is enough to read any document. The language and schema specifications define a single contract
shared by independent Java, Python, Go, Rust, TypeScript, C#, Zig, and Lua implementations.

**Language version:** 0.1.0 · **Schema version:** 0.1.0 · **Manifest format:** 1 · **License:** MIT

```riffle
# Riffle: literal by default, structured when explicitly requested.
name = gateway
port = 8080
owner ~
empty =
url = https://example.org/a#fragment
regex = ^"([^"]+)"$
json = {"name": "gateway", "port": 8080}
padded = "  keep these spaces  "

/#
 Block comments nest and occupy whole lines.
    /#
     Nested region.
    #/
#/

servers [
    {
        host = localhost
        tags [
            = primary
            = internal
        ]
    }
    ~
]

# A user-defined heredoc keeps every line literal
message < EOF
    Use "quotes", [brackets], {braces}, and \backslashes freely.
    EOF
```

In one sentence: **`=` introduces single-line text, `{` opens a map, `[` opens an array, `<` opens
a literal heredoc, and `~` represents null.**

The complete normative contracts are [`LANGUAGE_SPEC.md`](LANGUAGE_SPEC.md) and
[`SCHEMA_SPEC.md`](SCHEMA_SPEC.md). The shared test contract is the
[conformance corpus](conformance/README.md). AI agents authoring `.riffle` documents should start
with the task-focused [`AI_GUIDE.md`](AI_GUIDE.md). For earlier drafts, see the
[legacy syntax examples](conformance/README.md) and the
[invalid forms](LANGUAGE_SPEC.md#152-parse-cases-each-snippet-is-a-separate-stream).

## Design principles

- **Text without escapes.** After `= `, every character is data: quotation marks, backslashes,
  `#`, braces, brackets, and anything else. One pair of surrounding quotation marks is removed as a
  delimiter when the trimmed text has both: `key = "hello"` holds `hello`, and `key = ""hello""`
  holds `"hello"` with its quotation marks.
- **Explicit structure.** The first character of a value alone selects its form from the five
  introducers; a character after `= ` never does, and whitespace never selects a value kind.
- **Predictable EOL grammar.** Every entry and array element occupies one logical line unless it
  opens a block collection or heredoc; newlines, not whitespace, terminate entries.
- **No implicit type inference.** Text stays a string until a program interprets it with an explicit
  accessor.
- **Explicit null vs absence.** `~` is a present value of its own kind, distinct from an absent key,
  the empty string, and the text `null`. Keys are always strings. In `owner ~`, `owner` is the key
  and `~` is the value.
- **Deterministic canonical bytes.** The writer emits UTF-8, LF, four-space indentation, and no
  comments or extra blank lines; parsing and writing are idempotent.
- **Whitespace-independent collection hierarchy.** Indentation is stylistic outside heredoc
  content; collections are delimited by their own openers and closers.
- **Optional schemas.** A schema validates documents and never changes them; defaults are a
  separate explicit operation. A schema is the guard against text written where a collection was
  meant.
- **Generic structure.** The language adds no content-specific semantics. It is aimed at
  configuration and structured documents.

## Quick language guide

Every value starts with one of five introducers. A map entry is a key, a space or tab, and a value;
an array element is the same value without a key.

| Introducer | Named entry | Array element | Meaning |
| --- | --- | --- | --- |
| `=` | `key = text`, `key = "text"`, or `key =` | `= text`, `= "text"`, or `=` | Single-line text to the end of the line, possibly empty; paired outer quotation marks delimit boundary whitespace or quotation marks |
| `~` | `key ~` | `~` | Explicit null |
| `{` | `key {` | `{` | Map block, closed by a standalone `}` |
| `[` | `key [` | `[` | Array block, closed by a standalone `]` |
| `<` | `key < EOF` | `< EOF` | Literal heredoc; content lines are raw until a line equal to `EOF` |

- Maps preserve insertion order and reject duplicate keys within the same map. A repeated key
  reports `DUPLICATE_KEY` even when both values are null. Arrays preserve element order.
- Keys match `[A-Za-z0-9_][A-Za-z0-9_.-]*`; a key cannot be quoted.
- Comments are whole-line only: `#` starts a line comment. A line starting with `/#` opens a
  nestable block comment. A line containing only `#/` closes one level. `//` and `/* */` are
  ordinary text. `#` after `= ` is data.
- Collections are always block form, even when empty: `{`/`[` ends the line and a standalone
  `}`/`]` closes the block. Inline forms such as `key {}`, `key []` and `key { a = b }` produce
  `TRAILING_TOKENS`. At the root, `{}` and `[]` lack a key and produce `INVALID_KEY`.
  `key = {}` and `key = ~` are literal strings.
- There is no escape mechanism and no standalone `"` introducer. After trimming ASCII space and
  tab, if a single-line value has at least two characters and begins and ends with `"`, one pair
  is removed as delimiters: `key = "  padded  "` holds the padded text, and `key = ""quoted""`
  holds `"quoted"`. Use paired outer quotation marks to preserve leading or trailing spaces or
  tabs; backslashes and interior quotation marks are always data. A horizontal tab is allowed in
  single-line text. Heredocs also allow LF. The writer rejects CR, `U+FEFF`, DEL and other ASCII
  control characters.
- A heredoc ends at the first line matching its delimiter after trimming ASCII spaces and tabs.
  The closer's exact indentation is stripped from each content line. Empty lines and shorter
  whitespace-only lines become empty. The remaining lines join with LF.
- A standalone `---` starts a document at root depth. Inside an open map or array it raises
  `UNEXPECTED_SEPARATOR`. Heredocs and block comments treat it as content. A leading separator
  skips a blank or comment-only preamble. Consecutive separators preserve empty documents, and a
  trailing separator starts an empty final document. With no separator, even empty input is one
  document. The writer prefixes **each** document in a multi-document stream with `---` and LF.
- See the [language specification](LANGUAGE_SPEC.md) for the normative grammar, error precedence,
  canonical output, paths, typed interpretations, and limits, and the shared
  [examples](examples/README.md), including the complete
  [language syntax reference](examples/language-syntax.riffle).

## Schemas

A Riffle schema is itself a Riffle document validated against the §15 meta-schema. The schema
vocabulary is closed: unknown keywords are rejected. Validation reports every problem in a
deterministic order; inserting defaults is an explicit, separate operation.

```riffle
riffleSchema = 0.1.0
root {
    type = map
    keys {
        name {
            type = string
            notBlank = true
        }
        port {
            type = integer
            min = 1
            max = 65535
        }
        label {
            type = string
            optional = true
            default = service
        }
        note {
            type = kindUnion
            string {
                type = string
            }
            null {
                type = null
            }
        }
    }
}
```

This document satisfies the schema. The key `note` is present with a null value. The optional
`label` is absent, so applying defaults appends `label = service`.

```riffle
name = gateway
port = 8080
note ~
```

The [examples](examples/README.md) include a service document with six validation problems, a
[language syntax reference](examples/language-syntax.riffle) and
[schema syntax reference](examples/schema-syntax.schema.riffle) with a matching
[data document](examples/schema-syntax.riffle). See
[`SCHEMA_SPEC.md`](SCHEMA_SPEC.md) for all node types, constraints, rules, unions, references,
pattern profile, diagnostics, defaults, and limits.

## Implementations

All eight implementations are independent, first-class libraries. They read the same
specifications and the same conformance manifests, and none is the reference or a port of another.

| Implementation | Version | Requirements | Language & schema support | Guide |
| --- | --- | --- | --- | --- |
| Java | 0.1.0 (`io.github.dhoard:riffle`) | JDK 17+, Maven 3.9+ (wrapper included) | Full language + schema 0.1.0 | [Java guide](implementations/java/README.md) |
| Python | 0.1.0 (`riffle` package) | Python 3.9+; standard library runtime | Full language + schema 0.1.0 | [Python guide](implementations/python/README.md) |
| Go | 0.1.0 (`github.com/dhoard/riffle/implementations/go`) | Go 1.23+; standard library runtime | Full language + schema 0.1.0 | [Go guide](implementations/go/README.md) |
| Rust | 0.1.0 (`riffle` crate) | Rust 1.74+ (edition 2021) | Full language + schema 0.1.0 | [Rust guide](implementations/rust/README.md) |
| TypeScript | 0.1.0 (`riffle` npm package) | Node.js 18+ (ES2022); no runtime dependencies | Full language + schema 0.1.0 | [TypeScript guide](implementations/typescript/README.md) |
| C# | 0.1.0 (`Dhoard.Riffle` NuGet package) | .NET 10 LTS (`net10.0`); SDK 10.0.116; no runtime dependencies | Full language + schema 0.1.0 | [C# guide](implementations/csharp/README.md) |
| Zig | 0.1.0 (Zig module) | Zig 0.17.1; standard library runtime | Full language + schema 0.1.0 | [Zig guide](implementations/zig/README.md) |
| Lua | 0.1.0 (Lua modules) | Lua 5.4/5.5 with 64-bit integers; standard library runtime | Full language + schema 0.1.0 | [Lua guide](implementations/lua/README.md) |

Each guide contains idiomatic usage examples, the value model, errors, paths, schema validation and
defaults, documented limits, and exact build/test commands. No implementation is published from
this repository; all local builds and tests run from a checkout.

## Specifications and conformance

- [`LANGUAGE_SPEC.md`](LANGUAGE_SPEC.md) — Riffle 0.1.0 language contract.
- [`SCHEMA_SPEC.md`](SCHEMA_SPEC.md) — Riffle schema version 0.1.0 contract, including the normative
  §15 meta-schema and the strict I-Regexp profile.
- [`conformance/manifest.json`](conformance/manifest.json) — 440 language cases: valid documents with
  exact canonical bytes and assertions, invalid documents with exact error categories/lines, write
  and write-invalid trees, path cases, and multi-document stream cases.
- [`conformance/schema/manifest.json`](conformance/schema/manifest.json) — 379 schema cases:
  schema loading, document validation with ordered problems, defaults, pattern cases, and stream
  validation and defaults.
- The meta-schema fence in `SCHEMA_SPEC.md` §15 and its nine live copies (the shared corpus copy and
  one package-local copy per implementation) must be byte-identical; each library embeds its local
  copy and self-validates it.

All eight implementations read and write the same canonical language: every canonical document
produced by one library is valid input to the others, and valid inputs serialize to byte-identical
canonical output. Invalid grammar reports the same stable error category and line in every
implementation (columns and diagnostic wording are implementation-defined).

Tests are evidence of conformance to the shared contracts, not a proof of correctness. A new
manifest entry is discovered at runtime by every implementation without code changes; every
implementation rejects malformed or unknown manifest fields.

## Repository map

```text
riffle/
  README.md               language-first overview (this file)
  LANGUAGE_SPEC.md        normative language specification
  SCHEMA_SPEC.md          normative schema specification
  AI_GUIDE.md             authoring guide for AI agents
  CONTRIBUTING.md         contribution and verification workflow
  LICENSE                 MIT license
  build.sh                root build and test orchestrator
  conformance/            shared language and schema fixtures and manifests
  examples/               shared documents, schema pair, and syntax references
  editors/sublime/        syntax highlighting for Sublime Text 4
  implementations/
    java/                 Java library, Maven build, JUnit tests
    python/               Python library, pytest tests, runners, pyproject.toml
    go/                   Go module, tests, embedded meta-schema
    rust/                 Rust crate, tests, embedded meta-schema
    typescript/           TypeScript package, node:test tests, runners, embedded meta-schema
    csharp/               C# library, xUnit tests, conformance runners, embedded meta-schema
    zig/                  Zig module, unit tests, conformance runners, embedded meta-schema
    lua/                  Lua modules, unit tests, conformance runners, package-local meta-schema
  scripts/                repository checks (meta-schema copies, Unicode category tables)
```

## Build and test

The root `build.sh` is location-independent and invokes each module in its own working directory.
It continues through failing steps, prints separate outcomes, and exits nonzero if any selected
check fails.

```shell
./build.sh                 # all eight implementations plus shared checks
./build.sh --java-only     # one implementation at a time
./build.sh --python-only
./build.sh --go-only
./build.sh --rust-only
./build.sh --typescript-only
./build.sh --csharp-only
./build.sh --zig-only
./build.sh --lua-only
./build.sh --offline       # use only locally cached tools/dependencies
./build.sh --help
```

Environment overrides: `JAVA_HOME` selects the JDK, `PYTHON` the Python interpreter, `NODE` the
Node.js executable, `DOTNET` the .NET SDK executable, `ZIG` the Zig compiler, `LUA` the Lua
interpreter, and `NUGET_OFFLINE_FEED` the local NuGet feed for `--offline` C# restore; standard Go
and Rust toolchain environment conventions are honored. The Java, Python, Go, Rust, TypeScript,
and C# gates enforce coverage floors; the Zig and Lua gates run their unit/contract suites and
both conformance suites without a coverage-floor tool. The root script uses `PYTHON` for shared
checks and package inspection. Offline mode skips the Python packaging smoke test.

| Implementation | Gate |
| --- | --- |
| Java | Maven `clean verify`: unit tests, both conformance suites, Spotless, Javadoc, JaCoCo coverage floors |
| Python | pytest, both conformance runners, a 94% combined statement and branch coverage floor for `riffle` across tests and runners, and an isolated package smoke test. The selected `PYTHON` needs `pytest`, `coverage`, and `build`. |
| Go | Formatting, vet, build, unit and conformance suites, race tests, a 90% statement-coverage floor, and a standalone module consumer check |
| Rust | `cargo fmt --check`, clippy with warnings denied, unit/integration/conformance tests, a 90% line-coverage floor through `cargo llvm-cov` (install it with `rustup component add llvm-tools-preview` and `cargo install cargo-llvm-cov --locked`), docs with warnings denied, `cargo package` inspection, and a standalone consumer crate check |
| TypeScript | `npm ci` with pinned dev tools, a strict `tsc` build, unit tests with 98% line, 96% branch and 98% function coverage floors, both conformance runners, and an `npm pack` tarball inspection with an isolated consumer smoke test |
| C# | Locked restore, a Release build with warnings denied, `dotnet format --verify-no-changes`, unit tests with a 90% line-coverage floor for the handwritten library, both conformance runners, runner self-tests, and a NuGet package inspection with an isolated local-feed consumer smoke test |
| Zig | `zig fmt --check`, unit and contract tests via `zig build test`, both conformance runners, and runner installation via `zig build` |
| Lua | Syntax check with the Lua interpreter, unit and contract tests, and both conformance runners |

The all-build also runs
`scripts/check-meta-schema.py` (and its `--self-test`), `scripts/generate-unicode-categories.py --check`, and compares seven package license files with `LICENSE`. The Java package check verifies the license inside the JAR.

> **External CI configuration note:** `.centralia/build.riffle` is a Riffle document consumed by an
> external Centralia installation, which defines ten jobs. Its Java jobs (JDK 17,
> 21, and 25) call `./build.sh --java-only`; the Python, Go, Rust, TypeScript, C#, Zig, and Lua
> jobs call the corresponding selectors after provisioning those toolchains on the Centralia VMs.
> Each job installs pinned archives with `curl` into `/tools`, verified with `sha256sum` or
> `sha512sum`: Amazon Corretto 17/21/25, the actions/python-versions 3.12.16 Ubuntu 24.04 archive,
> the actions/go-versions 1.23.12 archive, rustup-init for Rust 1.100.1, Node.js 26.15.1, .NET SDK 10.0.116, Zig
> 0.17.1 and Lua 5.5.0. External CI execution is not verified from this checkout.

## Contributing

Read [`CONTRIBUTING.md`](CONTRIBUTING.md). Changes are specification-first: update normative prose
when behavior changes, add a regression fixture to the shared manifest when the contract needs a
case, and run the applicable implementation and full `./build.sh` gates. Do not rewrite historical
evidence or edit fixtures with broad text formatters.

## Editor support

[`editors/sublime/`](editors/sublime/README.md) provides a Sublime Text 4 syntax definition for
`.riffle` files and a syntax test file. It follows the language specification independently of any
library.

## License

This project is licensed under the MIT license. See [`LICENSE`](LICENSE).

---

Copyright (c) 2026-present Douglas Hoard
