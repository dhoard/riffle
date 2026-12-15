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
	doc, err := riffle.Parse([]byte("port = 8080\nnullable =~\n"))
	if err != nil {
		panic(err)
	}
	port, _ := riffle.Get(doc, "/port")
	n, _ := port.AsInt64()
	nullable, _ := riffle.Get(doc, "/nullable")
	fmt.Println(n, riffle.IsNull(nullable))
	out, _ := riffle.Write(doc)
	fmt.Print(string(out))
}
```

## Value model and API

`Value` is an immutable handle to one of four kinds: `KindString`, `KindNull`, `KindMap` (ordered
pairs plus a lookup index), or `KindArray`. Constructors are `NewString`, `NewNull`, `NewMap`
(refuses duplicate keys), and `NewArray`. `Null` is distinct from the zero `Value` and from an
absent member; `Value.Lookup` reports presence separately.

Key API:

- `Parse`, `ParseString`, `Write`, `WriteText`, with optional `Options{MaxDepth: n}`.
- `ParsePath`, `RenderPath`, `Get`, `Find`, `Exists`, `Resolve`.
- `Value.Kind`, `AsString`, `AsInt32`, `AsInt64`, `AsDecimal`, `AsBoolean`, `AsNull`, `AsMap`,
  `AsArray`; `InterpretInt32`, `InterpretInt64`, `InterpretDecimal`, `InterpretBoolean`, and `Decimal`.
- `CompilePattern` / `Pattern.FullMatch` for the strict I-Regexp profile (non-backtracking Thompson NFA).
- `LoadSchema`, `LoadSchemaDocument`, `ParseWithSchema`, `Schema.Validate`, `Schema.ApplyDefaults`.
- Structured errors: `*ParseError`, `*AccessError`, `*WriteError`, `*SchemaError`, `*ValidationError`,
  plus `Problem` records with category, path, line, column, and reason. Reasons never echo data values.

`Schema` is immutable after loading and safe for concurrent validation; `ApplyDefaults` never
mutates its input and inserted values carry no source metadata. The §15 meta-schema is embedded with
`go:embed` (`MetaSchema()`, `MetaSchemaText`), so the package has no runtime dependency on the
repository checkout.

## Documented limits

- Range-quantifier counts above 1000, more than 100 nested pattern groups, or more than 100,000
  matcher states are rejected as `*PatternError`.
- No nesting limit is imposed unless `Options.MaxDepth` is selected. A nonzero limit counts every
  explicit map or array block, including empty blocks; the implicit root map is depth zero, and
  strings, nulls, heredocs, and comments do not count.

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
a standalone consumer smoke test. A temporary consumer module can use the package from a local
checkout with a `replace ../path/implementations/go => ...` directive.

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
