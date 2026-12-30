# Contributing to Riffle

Thanks for helping improve Riffle. Riffle is a specification-first project: the normative
behavior lives in [`LANGUAGE_SPEC.md`](LANGUAGE_SPEC.md) and [`SCHEMA_SPEC.md`](SCHEMA_SPEC.md),
and the Java, Python, Go, Rust, TypeScript, C#, Zig, and Lua implementations are independent libraries that consume the same
specifications and the same shared conformance corpus under [`conformance/`](conformance/README.md).

Contributions are welcome in any of these areas: the normative specifications, the shared
conformance corpus, the eight implementations, the shared examples, editor support, and the
documentation. Coding agents working in this repository should also read [`AGENTS.md`](AGENTS.md).

## Ground rules

- **Specifications are the source of truth.** Every implementation depends on the same contract;
  do not invent a dialect in one host language. If the specification text is ambiguous, report the
  ambiguity rather than silently changing fixtures to match one implementation.
- **No implementation is the reference.** None of the eight libraries is a port of another, and a
  change must not introduce cross-language FFI, subprocess calls, generated translation, or
  runtime services.
- **Preserve the observable contract.** Keep APIs idiomatic per language, preserve existing public
  APIs and package identities unless a change explicitly requires otherwise, and make deliberate
  contract changes explicit across all consumers.
- **Keep dependencies minimal.** The standard library is preferred; justify any focused,
  permissively licensed dependency and document its role.
- **Treat tests and safety checks as contracts.** Never delete, weaken, or bypass a test, a
  conformance case, or a build gate merely to make a change appear successful.
- **Do not commit generated noise.** Build output, caches, credentials, and generated artifacts do
  not belong in the repository.

## Repository layout

[`README.md`](README.md) contains the full repository map. The paths that matter most when
contributing are:

| Path | Purpose |
| --- | --- |
| [`LANGUAGE_SPEC.md`](LANGUAGE_SPEC.md) | Normative Riffle 0.1.0 language contract |
| [`SCHEMA_SPEC.md`](SCHEMA_SPEC.md) | Normative schema version 0.1.0 contract, including the §15 meta-schema |
| [`conformance/`](conformance/README.md) | Shared language fixtures and manifest |
| [`conformance/schema/`](conformance/schema/README.md) | Shared schema fixtures, manifest, and meta-schema copy |
| [`implementations/`](implementations/) | Independent Java, Python, Go, Rust, TypeScript, C#, Zig, and Lua libraries |
| [`examples/`](examples/README.md) | Shared documents, schema pair, and complete language and schema syntax references |
| [`editors/sublime/`](editors/sublime/README.md) | Sublime Text 4 syntax definition and syntax tests |
| [`scripts/check-meta-schema.py`](scripts/check-meta-schema.py) | Check/synchronize the live §15 meta-schema copies |
| [`build.sh`](build.sh) | Root build and test orchestrator |

## Toolchains

| Implementation | Requirements | Module | Guide |
| --- | --- | --- | --- |
| Java | JDK 17+ (the Maven wrapper pins Maven 3.9.9) | `implementations/java` | [Java guide](implementations/java/README.md) |
| Python | Python 3.9+; standard-library runtime; `pytest` and `coverage` for unit tests and the coverage floor, `build` for local wheel/sdist packaging | `implementations/python` | [Python guide](implementations/python/README.md) |
| Go | Go 1.23+; standard library only | `implementations/go` | [Go guide](implementations/go/README.md) |
| Rust | Rust 1.74+ (edition 2021) with `rustfmt`, `clippy`, and `cargo-llvm-cov` (with `llvm-tools-preview`) for the coverage floor | `implementations/rust` | [Rust guide](implementations/rust/README.md) |
| TypeScript | Node.js 18+ at runtime; the build uses Node.js 22.8+ (for coverage floors) with npm, and pinned `typescript`/`@types/node` dev dependencies; no runtime dependencies | `implementations/typescript` | [TypeScript guide](implementations/typescript/README.md) |
| C# | .NET 10 LTS runtime (`net10.0`) and SDK 10.0.116 (module-local `global.json`); standard library runtime; pinned xUnit, test SDK, and Coverlet test packages; no runtime dependencies | `implementations/csharp` | [C# guide](implementations/csharp/README.md) |
| Zig | Zig 0.17.1; standard library only; no runtime or build dependencies | `implementations/zig` | [Zig guide](implementations/zig/README.md) |
| Lua | Lua 5.4/5.5 with 64-bit integers; standard library only; no runtime dependencies | `implementations/lua` | [Lua guide](implementations/lua/README.md) |
| Shared checks | `PYTHON` (defaults to `python3`, standard library only) for `scripts/check-meta-schema.py` and `scripts/generate-unicode-categories.py` | repository root | — |

Each implementation guide documents its idiomatic API, error model, paths, schemas, limits, and
exact build and test commands. `./build.sh --help` lists the root orchestrator options; `JAVA_HOME`
selects the JDK, `PYTHON` selects the Python interpreter, `NODE` selects the Node.js executable,
`ZIG` selects the Zig compiler, and `LUA` selects the Lua interpreter, while Go and Rust honor
their standard toolchain environment conventions. The root script also uses `PYTHON` for shared
checks and Java, Python and C# package inspection.

## Workflow

1. **Check the specifications first.** If a behavior is defined there, do not invent a dialect in
   one host language. If the text is ambiguous, report the ambiguity rather than silently changing
   fixtures to match one implementation.
2. **Update the contract.** When behavior changes, update the normative prose and/or the shared
   manifest entry derived from it. Never generate expected canonical bytes or problem lists by
   blindly recording one implementation's output; review them against the specification. Keep
   fixture bytes untouched by formatters, editors, or broad text replacement — the corpus contains
   intentional CRLF, BOM, lone CR, control bytes, invalid UTF-8, and trailing whitespace.
3. **Update all eight implementations.** Behavior defined by the shared contract must pass every
   applicable conformance case independently in Java, Python, Go, Rust, TypeScript, C#, Zig, and Lua. Keep APIs idiomatic per
   language while preserving the observable contract. Do not add cross-language FFI, subprocess
   calls, generated translation, or runtime services.
4. **Add focused tests beyond fixtures** where required by the specifications: error precedence,
   exact canonical bytes, deep-stack safety, numeric/decimal edges, Unicode behavior, pattern
   limits, schema graph cycles, concurrency, diagnostics secrecy, and runner negative cases.
5. **Update documentation** affected by the change, including module guides and the root README.
6. **Run the gates** and report actual results, including any checks that could not run.

## Verification

### Root gate

Run the complete gate from the repository root:

```shell
./build.sh
```

`./build.sh` is location-independent, invokes each module in its own working directory, continues
through failing steps, prints a separate outcome for every step, and exits nonzero if any selected
check fails.

Individual implementations and options:

```shell
./build.sh --java-only
./build.sh --python-only
./build.sh --go-only
./build.sh --rust-only
./build.sh --typescript-only
./build.sh --csharp-only
./build.sh --zig-only
./build.sh --lua-only
./build.sh --offline     # use only locally cached tools and dependencies
./build.sh --help
```

The full run executes each module’s verification, applicable package-consumer smoke tests, and the shared
checks: meta-schema copy verification and self-test, Unicode category table verification, and
package `LICENSE` copy verification.

With `--offline`, Maven, Cargo and npm use offline mode, Go module downloads are disabled, and
NuGet uses a local feed. It skips the Python package smoke test. Other package
checks still run, including local consumer tests. Provision toolchains and dependencies first.

### Module-local commands

Run these when iterating on one implementation; run the root gate before submitting.

**Java** (from `implementations/java`):

```shell
./mvnw clean verify
./mvnw test -Dtest=ConformanceTest
./mvnw test -Dtest=SchemaConformanceTest
./mvnw spotless:apply
```

`verify` builds the JAR, runs unit tests and both conformance suites, enforces Spotless formatting
(Palantir Java Format), builds Javadoc with full doclint, and enforces JaCoCo coverage floors. Main
sources have no runtime dependencies; tests use JUnit 6 and AssertJ.

**Python** (from `implementations/python`):

```shell
python3 -m pytest -q -p no:cacheprovider tests
python3 run_conformance.py --suite ../../conformance
python3 run_schema_conformance.py --suite ../../conformance/schema
```

The runners default to those suite paths; `--json OUT` writes a summary and `-v` prints failure
details. Exit status is 0 on success, 1 when a case fails, and 2 when the manifest is rejected.
Local wheel and sdist builds use `python3 -m build`; `pytest`, `coverage`, and `build` are
development dependencies, not runtime dependencies. The root gate measures coverage over the unit
tests and both runners together and fails below its floor (`python_coverage_floor` in `build.sh`).
On a system Python that refuses `pip install` (PEP 668), use a virtual environment and point
`PYTHON` at it.

**Go** (from `implementations/go`):

```shell
go test ./...
go test -run '^TestLanguageConformance$' ./...
go test -run '^TestSchemaConformance$' ./...
go vet ./...
gofmt -l .
go test -race ./...
go test -coverprofile=coverage.out ./...
```

`gofmt -l .` must produce no output. The module uses the standard library only.

**Rust** (from `implementations/rust`):

```shell
cargo fmt --all -- --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
cargo llvm-cov --locked --summary-only --fail-under-lines 90
cargo test --locked --test language_conformance -- --nocapture
cargo test --locked --test schema_conformance -- --nocapture
cargo build --locked
RUSTDOCFLAGS='-D warnings' cargo doc --locked --no-deps
```

Formatting, clippy with warnings denied, doctests, and rustdoc with warnings denied are all part
of the Rust gate.

**TypeScript** (from `implementations/typescript`):

```shell
npm ci
npm run build
npm run coverage
node dist/test/run-conformance.js
node dist/test/run-schema-conformance.js
```

`npm run build` type-checks in strict mode; `npm run coverage` runs the unit tests with line,
branch, and function coverage floors. The root gate also packs the library with `npm pack` and
installs the tarball into an isolated consumer project.

**C#** (from `implementations/csharp`):

```shell
dotnet restore Riffle.sln --locked-mode
dotnet build Riffle.sln -c Release --no-restore -warnaserror
dotnet format Riffle.sln --verify-no-changes --no-restore
dotnet test tests/Riffle.Tests/Riffle.Tests.csproj -c Release --no-build --no-restore \
    -p:CollectCoverage=true -p:Threshold=90 -p:ThresholdType=line \
    '-p:Include=[Riffle]*' '-p:ExcludeByFile=**/Generated/UnicodeCategories.g.cs'
dotnet run --project tests/Riffle.Conformance -c Release --no-build --no-restore -- language ../../conformance
dotnet run --project tests/Riffle.Conformance -c Release --no-build --no-restore -- schema ../../conformance/schema
dotnet run --project tests/Riffle.Conformance -c Release --no-build --no-restore -- selftest
dotnet pack src/Riffle/Riffle.csproj -c Release --no-build --no-restore -o artifacts/packages
```

The conformance executable exits 0 on complete success, 1 on case failures, and 2 on a rejected
manifest or bad invocation. The root gate measures line coverage over the handwritten `Riffle`
library (the generated Unicode table is excluded by file) and also packs the package and restores
an isolated consumer from a local feed. With `--offline`, C# restore uses a local-only NuGet
configuration sourced from `NUGET_OFFLINE_FEED` (default `$HOME/.nuget/packages`) with audit
metadata fetching disabled; the other C# commands use `--no-restore`.

**Zig** (from `implementations/zig`):

```shell
zig fmt --check src build.zig
zig build test
zig build run-conformance
zig build run-schema-conformance
zig build
```

**Lua** (from `implementations/lua`):

```shell
lua tests/run_tests.lua
lua run_conformance.lua
lua run_schema_conformance.lua
```


### Shared checks

The meta-schema fence in `SCHEMA_SPEC.md` §15 and its nine live copies (the shared corpus copy in
`conformance/schema/meta-schema.riffle` and one package-local copy in each of the eight
implementations) must be byte-identical:

```shell
python3 scripts/check-meta-schema.py            # verify copies (default)
python3 scripts/check-meta-schema.py --self-test # exercise mismatch detection
python3 scripts/check-meta-schema.py --sync      # update live copies from the normative fence
```

After editing the §15 meta-schema, run `--sync`, review the resulting diff, and run the check and
the full gate. Package resources must not depend on the repository checkout at runtime.

The `\p{…}` general-category tables of every implementation are generated from
`conformance/schema/unicode/general-category-17.0.0.txt`:

```shell
python3 scripts/generate-unicode-categories.py         # verify the generated tables (default)
python3 scripts/generate-unicode-categories.py --sync  # regenerate them after changing the data file
```

### Editor syntax tests

If you change the Sublime Text syntax definition under
[`editors/sublime/`](editors/sublime/README.md), follow that guide to run
`syntax_test_riffle.riffle` with Sublime's *Build With: Syntax Tests* target. Report honestly if
Sublime Text was not available to run the assertions interactively.

## Changing the conformance corpus

The two conformance suites are language-independent contracts derived from the specifications, not
from any implementation. Follow [`conformance/README.md`](conformance/README.md) for language cases
and [`conformance/schema/README.md`](conformance/schema/README.md) for schema cases in full. The
rules that apply to every new case:

- Use a stable, unique `id` that names the behavior being pinned, and keep each fixture small.
- Derive `errorCategory`/`errorLine` or the ordered `problems` list from the specification sections,
  never by recording one implementation's output and accepting it.
- Add one manifest entry plus the required files. The runners discover cases at runtime, so no
  per-language fixture list should need editing.
- Keep fixture bytes untouched by formatters, editors, or broad text replacement; use `.bin` for
  deliberately invalid UTF-8, and preserve intentional CRLF, BOMs, lone CRs, control bytes, and
  trailing whitespace.
- Every implementation must reject unknown manifest fields, missing resources, duplicate IDs, and
  malformed metadata, and must pass every applicable case independently.
- Never get a failing implementation to pass by weakening an expectation or deleting a case.

After adding a case, run the applicable conformance command in all eight modules (above), then the
root gate.

## Code and documentation conventions

- Follow the established conventions of the language and module you are editing; do not impose a
  new stack or unrelated refactoring in a focused change.
- Keep diagnostics strict and stable: conformance compares error categories, lines, paths, and
  problem order, while wording and column units are implementation-defined. Diagnostics must never
  leak scalar values (spec §10).
- Document new or changed behavior in the authoritative document for that subject: the specs for
  normative behavior, module guides for APIs and commands, the root README for the overview, and
  the conformance READMEs for corpus rules. Prefer linking to authoritative text over duplicating
  it, and keep examples valid and executable.
- Use focused commits with the prefix style already used in the history (`fix:`, `feat:`,
  `refactor:`, `chore:`, `docs:`). Keep a pull request scoped to its purpose and describe the
  behavior change, affected implementations and fixtures, documentation updates, and the exact
  checks run with their results.
- Do not publish packages, push branches, create release tags, or reconfigure external services
  without explicit authorization.

> **External CI configuration note:** `.centralia/build.riffle` is a Riffle document read by the
> external Centralia CI, with three Java jobs and one job for each of the seven other implementations. Each calls its
> matching `./build.sh` selector. Update the relevant jobs when changing toolchains.

## Reporting issues and asking questions

Open issues and pull requests through the GitHub repository at
<https://github.com/dhoard/riffle>. A useful report includes:

- What you expected and what actually happened, with a minimal Riffle document, path, schema, or
  command that reproduces it.
- The specification section or conformance case ID involved, when the issue is about behavior.
- The affected implementations and versions/toolchains.
- For behavior disagreements, quote the normative text; if the text is ambiguous, describe the
  competing readings instead of proposing a silent divergence.

If you believe you found a security vulnerability, report it privately to the maintainer (or via
GitHub's private vulnerability reporting for the repository) rather than opening a public issue
with exploit details. Never include real credentials or secrets in issues, fixtures, examples, or
logs.

## Adding a new implementation

A conforming implementation must:

1. Read the normative specifications and implement the shared language/schema contract
   independently — not by wrapping, invoking, or translating another implementation.
2. Run every case of both shared manifests at test time, discovering cases dynamically and
   rejecting unknown manifest fields, missing resources, duplicate IDs, and malformed metadata.
3. Embed a byte-identical package-local copy of the §15 meta-schema and show that it loads and
   validates itself. Package resources must not depend on the repository checkout at runtime.
4. Provide unit/runner self-tests, strict diagnostics that never leak scalar values, and the
   documented pattern/depth limits.
5. Build and test from its own directory without its sibling modules, and expose a selector from
   the root `build.sh` with truthful summary reporting.

## Pull request checklist

- [ ] The normative specifications are updated, or the change does not alter defined behavior.
- [ ] Shared conformance cases were added or updated where needed, with bytes and expectations
      reviewed against the specification.
- [ ] All eight implementations pass every applicable case, plus focused tests for the new behavior.
- [ ] Affected documentation (module guides, READMEs, conformance docs) is updated.
- [ ] The §15 meta-schema copies are synchronized if the meta-schema changed.
- [ ] The applicable gates were run and their actual results are reported, including any check that
      could not be run.
- [ ] No build output, caches, credentials, unrelated edits, or `.centralia` dialect changes are
      included.

## License

Riffle is licensed under the MIT license; see [`LICENSE`](LICENSE). Contributions are submitted
under the same license.

---

Copyright (c) 2026-present Douglas Hoard
