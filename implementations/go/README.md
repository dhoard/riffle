# Riffle for Go

Go implementation of **Riffle 0.1.0** (`LANGUAGE_SPEC.md`) and **Riffle schema version 0.1.0**
(`SCHEMA_SPEC.md`). The module path is `github.com/dhoard/riffle/implementations/go`; the package
name is `riffle`. It uses only the Go standard library (the conformance harness uses
`encoding/json` only to read the fixture manifests).

## Requirements

- Go 1.23 or newer (tested with Go 1.27).
- No runtime dependencies.

## Quick example

```go
package main

import (
	"fmt"

	riffle "github.com/dhoard/riffle/implementations/go"
)

func main() {
	doc, err := riffle.ParseOne([]byte("port = 8080\nowner ~\n"))
	if err != nil {
		panic(err)
	}
	port, _ := riffle.Get(doc, "/port")
	n, _ := port.AsInt64()
	owner, _ := riffle.Get(doc, "/owner")
	fmt.Println(n, riffle.IsNull(owner))
	out, _ := riffle.WriteOne(doc)
	fmt.Print(string(out))
}
```

## Value model and API

`Value` is an immutable handle to one of four kinds: `KindString`, `KindNull`, `KindMap` (ordered
pairs plus a lookup index), or `KindArray`. Constructors are `NewString`, `NewNull`, `NewMap`
(refuses duplicate keys), and `NewArray`. `KindNull` is distinct from the zero `Value` and from an
absent member; `Value.Lookup` reports presence separately.

Key API:

- `Parse`, `ParseString` return a non-empty `[]Value` of documents; `ParseOne`, `ParseOneString` require exactly one document. `Write`, `WriteText` take a non-empty `[]Value`; `WriteOne`, `WriteOneText` serialize one document. All accept optional `Options{MaxDepth: n}`, applied per document. A standalone `---` starts a document at root depth. It is content inside heredocs and block comments and raises `UNEXPECTED_SEPARATOR` inside an open collection.
- `ParsePath`, `RenderPath`, `Get`, `Find`, `Exists`, `Resolve`.
- `Value.Kind`, `AsString`, `AsInt32`, `AsInt64`, `AsDecimal`, `AsBoolean`, `AsNull`, `AsMap`,
  `AsArray`; `InterpretInt32`, `InterpretInt64`, `InterpretDecimal`, `InterpretBoolean`, and `Decimal`.
- `CompilePattern` / `Pattern.FullMatch` for the strict I-Regexp profile (non-backtracking Thompson NFA).
- `LoadSchema`, `LoadSchemaDocument`, `ParseWithSchema`, `Schema.Validate`, `Schema.ApplyDefaults`.
- Stream validation: `ValidateDocuments` (positional `[]*Schema`), `ValidateDocumentsWithSchema` (uniform), `ValidateDocumentsWithSelector` (`func(index int, document Value) *Schema`), and the matching `ApplyDefaultsDocuments*` functions; `DocumentProblem` carries the zero-based document index, and `StreamValidationError` reports document-indexed failures.
- Structured errors: `*ParseError`, `*AccessError`, `*DocumentCountError`, `*ConfigurationError`,
  `*WriteError`, `*SchemaError`, `*ValidationError`, `*StreamValidationError`, plus `Problem` records with category, path, line, column, and reason. Reasons never echo data values.

`Schema` is immutable after loading and safe for concurrent validation; `ApplyDefaults` never
mutates its input and inserted values carry no source metadata. The §15 meta-schema is embedded with
`go:embed` (`MetaSchema()`, `MetaSchemaText`), so the package has no runtime dependency on the
repository checkout.

## Documented limits

- `\p{…}` uses the generated Unicode 17.0.0 table in `unicode_categories.go` (spec §6), not the
  `unicode` package of the running Go toolchain; `UnicodeVersion` names it.
- Range-quantifier counts above 1000, more than 100 nested pattern groups, or a pattern size
  (SCHEMA_SPEC §14) above 100,000 are rejected as `*PatternError`.
- Parsing, writing, and defaults apply the portable nesting limit `MaxDepthLimit` (256, spec §12).
  The last supplied `Options` wins. `MaxDepth` 0 selects 256, 1–256 sets the limit, and other values return
  `*ConfigurationError`. The limit counts every explicit map or array block, including empty blocks; the implicit root map is depth zero, and
  strings, nulls, heredocs, and comments do not count. In a stream the limit applies per document
  and resets at each `---` separator.

## Build, test and conformance

From this directory (`implementations/go`):

```shell
go test ./...
go test -run '^TestLanguageConformance$' ./...
go test -run '^TestSchemaConformance$' ./...
go vet ./...
gofmt -l .
go test -race ./...
go test -coverprofile=coverage.out ./...
```

`TestLanguageConformance` and `TestSchemaConformance` discover every case in
`../../conformance/manifest.json` and `../../conformance/schema/manifest.json` at run time; missing
manifests fail the tests. From the repository root, `./build.sh --go-only` runs the full gate plus
a standalone consumer smoke test. To use a local checkout from a consumer module, add these entries to its `go.mod` and adjust
the relative path to the checkout.

```go
require github.com/dhoard/riffle/implementations/go v0.0.0
replace github.com/dhoard/riffle/implementations/go => ../riffle/implementations/go
```

## Packaging

The module is self-contained with its embedded meta-schema and a byte-identical `LICENSE`. It can
be consumed as a nested Go module via its `github.com/dhoard/riffle/implementations/go` path; release
tags, if created, must follow Go submodule tag rules (`implementations/go/v0.1.0`). Nothing is
published from this repository.

## Links

- [Repository README](../../README.md)
- [Language specification](../../LANGUAGE_SPEC.md)
- [Schema specification](../../SCHEMA_SPEC.md)
- [Conformance contract](../../conformance/README.md)
- [License](../../LICENSE)
