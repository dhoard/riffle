# Riffle for Rust

Rust implementation of **Riffle 0.1.0** (`LANGUAGE_SPEC.md`) and **Riffle schema version 0.1.0**
(`SCHEMA_SPEC.md`). The library crate is named `riffle` and has no runtime dependencies.

## Requirements

- Rust 1.74 or newer, edition 2021 (tested with Rust 1.98).
- `cargo fmt` and `cargo clippy` for the development gates, and `cargo llvm-cov` (with the
  `llvm-tools-preview` component) for the root gate's line-coverage floor.

## Quick example

```rust
use riffle::{parse_one, write_one, Schema, parse_with_schema, Kind};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let doc = parse_one(b"port = 8080\nowner ~\n")?;
    let port = doc.get("/port")?.as_i64()?;
    let owner = doc.get("/owner")?;
    assert_eq!(owner.kind(), Kind::Null);
    let out = write_one(&doc)?;
    assert_eq!(out, b"port = 8080\nowner ~\n");

    let schema = Schema::load(br#"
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
"#)?;
    let validated = parse_with_schema(b"port = 8080\nowner ~\n", &schema)?;
    let filled = schema.apply_defaults(&validated)?;
    assert_eq!(filled.get_member("label").unwrap().as_str()?, "service");
    let _ = port;
    Ok(())
}
```

## Value model, ownership and safety

`Value` is a lightweight, cheaply cloned handle into an immutable arena (`Arc<Doc>`). The four
kinds are `Kind::String`, `Kind::Null`, `Kind::Map` (ordered entries), and `Kind::Array`. Explicit
null is a real value distinct from `Option::None`; `Value::get_member` returns `Some` for a present
null. Constructors `Value::string`, `Value::null`, `Value::array`, and `Value::map` build independent
documents and copy child values into the new document; `Value::map` refuses duplicate keys.

The flat arena design means parsing, semantic equality, writing, validation, defaults, copying, and
dropping deeply nested trees are iterative and do not recurse on the host stack.

Key API:

- `parse`, `parse_str`, `parse_with_options` return a non-empty `Vec<Value>` of documents; `parse_one`, `parse_one_str`, `parse_one_with_options` require exactly one. `write`, `write_text`, `write_with_options`, `write_text_with_options` take a non-empty document slice; `write_one`, `write_one_text`, `write_one_with_options` serialize one document. A standalone `---` starts a document at root depth. It is content inside heredocs and block comments and raises `UNEXPECTED_SEPARATOR` inside an open collection.
- `Path::parse`, `Path::render`, `Value::get`, `get_path`, `find`, `exists`.
- `Value::kind`, `as_str`, `as_i32`, `as_i64`, `as_decimal`, `as_bool`, `as_null`, `as_map`,
  `as_array`; exact `Decimal` type and `interpret_*` functions.
- `compile_pattern` / `Pattern::full_match` for the strict I-Regexp profile (non-backtracking NFA).
- `Schema::load`, `load_str`, `load_document`, `parse_with_schema`, `Schema::validate`,
  `Schema::apply_defaults`, `Schema::apply_defaults_with_limit`.
- Stream schema helpers: `validate_documents` (positional schemas), `validate_documents_with_schema`
  (uniform), `validate_documents_with` (selector closure), and the matching
  `apply_defaults_documents*` functions; `DocumentProblem` carries the zero-based document index,
  and `StreamValidationError` reports document-indexed failures.
- Typed errors: `ParseError`, `AccessError`, `DocumentCountError`, `WriteError`, `SchemaError`,
  `ValidationError`, `StreamValidationError`, `DocumentProblem`, `Problem`, and the umbrella
  `RiffleError`. Reasons never include data values.

`Schema` is immutable and `Send + Sync`; concurrent validation and defaults across threads are safe.
The §15 meta-schema is embedded with `include_str!` (`META_SCHEMA_TEXT` / `meta_schema_text()`).

## Documented limits

- `\p{…}` uses the generated Unicode 17.0.0 table in `src/unicode_categories.rs` (spec §6).
- Range-quantifier counts above 1000, group nesting above 100 levels, or a pattern size
  (SCHEMA_SPEC §14) above 100,000 are rejected with `PatternError`.
- Parsing, writing, and defaults apply the portable nesting limit `MAX_DEPTH` (256, spec §12).
  `None` means that limit and `Some(n)` with `n <= 256` selects a lower one; a larger value is
  refused (`RiffleError::Configuration` from `parse_with_options` and `apply_defaults_with_limit`,
  a `WriteError` with category `INVALID_CONFIGURATION` from the writers). The limit counts every
  explicit map or array block, including empty blocks; the implicit root map is depth zero, and strings, nulls, heredocs,
  and comments do not count. In a stream the limit applies per document and resets at each `---`
  separator.

## Build, test and conformance

From this directory (`implementations/rust`):

```shell
cargo fmt --all -- --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
cargo test --locked --test language_conformance -- --nocapture
cargo test --locked --test schema_conformance -- --nocapture
cargo test --locked --test implementation
cargo build --locked
RUSTDOCFLAGS='-D warnings' cargo doc --locked --no-deps
```

Repository conformance tests read the shared manifests under `../../conformance/`; a missing manifest
is a test failure. From the repository root, `./build.sh --rust-only` runs these gates plus a
`cargo package` inspection and a temporary standalone consumer crate smoke test.

## Packaging

`Cargo.toml` names the crate `riffle` version `0.1.0` with MIT license metadata and a package-local
byte-identical `LICENSE`. Repository-only conformance tests are excluded from the packaged crate so
`cargo package --locked` can verify the packaged build without the shared corpus. Run `cargo test --locked` in the checkout to execute tests.
Nothing is published from this repository; registry availability is unverified.

## Links

- [Repository README](../../README.md)
- [Language specification](../../LANGUAGE_SPEC.md)
- [Schema specification](../../SCHEMA_SPEC.md)
- [Conformance contract](../../conformance/README.md)
- [License](../../LICENSE)
