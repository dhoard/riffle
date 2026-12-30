# Riffle for C#

C# implementation of **Riffle 0.1.0** (`LANGUAGE_SPEC.md`) and **Riffle schema version 0.1.0**
(`SCHEMA_SPEC.md`), targeting `net10.0` with no runtime dependencies. It is one of eight independent
implementations in this repository (Java, Python, Go, Rust, TypeScript, C#, Zig, Lua). All eight
implement the same contract and the same [shared conformance corpus](../../conformance/README.md); none is a port
of another.

## Requirements

- .NET 10 LTS runtime (`net10.0`) to use the library. The library uses only the .NET base class
  library and requires no third-party packages, network access, sibling implementations, or checkout.
- .NET SDK 10.0.116 to build and test. `global.json` pins the selected serviced SDK with
  `rollForward: latestPatch`. Set `DOTNET` to select another executable path.
- Test-only packages are pinned in `tests/Riffle.Tests/Riffle.Tests.csproj` and locked in
  `packages.lock.json` (`Microsoft.NET.Test.Sdk` 17.14.2, `xunit` 2.7.1,
  `xunit.runner.visualstudio` 4.0.2, `coverlet.msbuild` 6.0.4). The library itself has no
  `PackageReference`.

## Quick example

```csharp
using Riffle;

RiffleMap document = RiffleCodec.ParseOne("port = 8080\nowner ~\n");
document.Get("/port").AsInt64();          // 8080
document.Get("/owner").IsNull();       // true
RiffleCodec.WriteOne(document);           // "port = 8080\nowner ~\n"

RiffleSchema schema = RiffleSchema.Load("""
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
    """);
int problemCount = schema.Validate(document).Count;    // 0 when valid
RiffleCodec.WriteOne(schema.ApplyDefaults(document));  // adds "label = service\n"
RiffleSchema meta = RiffleSchema.Load(RiffleSchema.MetaSchemaText);
int metaProblems = meta.Validate(RiffleCodec.ParseOne(RiffleSchema.MetaSchemaText)).Count; // 0
```

The assembly and namespace are `Riffle`; the package ID is `Dhoard.Riffle` version `0.1.0`.

## Public API

| Area | Members | Notes |
| --- | --- | --- |
| Parse and write | `RiffleCodec.Parse`, `ParseOne`, `Write`, `WriteOne`, `WriteUtf8`, `WriteOneUtf8` | `Parse` accepts `string` or `ReadOnlySpan<byte>` and returns a non-empty `IReadOnlyList<RiffleMap>`. `ParseOne` requires exactly one document. `WriteUtf8`/`WriteOneUtf8` return canonical UTF-8 bytes without BOM. `RiffleOptions.MaxDepth` applies to parsing and writing. A loaded schema retains its configured limit for validation and defaults. |
| Value model | `RiffleValue`, `RiffleString`, `RiffleNull`, `RiffleMap`, `RiffleArray`, `ValueKind`, `SourceLocation`, `RiffleValue.ValuesEqual` | Values are immutable and defensively copy caller-owned collections. Maps preserve insertion order and refuse duplicate keys; `Keys`, `Values`, `Entries`, `EntryAt`, `Member`, `Require`, `ContainsKey`, and indexers provide ordered access. Arrays expose `Count`, `Items`, and a zero-based indexer. CLR `null` is never a stored value. |
| Values and paths | `RiffleValue.Get`, `TryGet`, `Exists`, `IsNull`, `AsString`, `AsInt32`, `AsInt64`, `AsDecimal`, `AsBoolean`, `AsMap`, `AsArray`, `AsNull`; `RifflePath.Parse`, `Of`, `Child`, `Index`, `Concat`, `ToString`, `RifflePathSegment` | `Get` accepts an absolute path string or a `RifflePath`. `TryGet` and `Exists` suppress only `MISSING`; a present explicit null is returned successfully. Parsed subtrees retain their document path and location. Invalid direct-access keys render quoted for diagnostic display. |
| Interpretations | `RiffleInterpreter.InterpretInt32`, `InterpretInt64`, `InterpretBoolean`, `InterpretDecimal`; `RiffleDecimal.Parse`, `Compare`, `CompareTo`, `ToString` | Every grammar is matched by hand; no host number or boolean parser decides what is accepted. `RiffleDecimal` stores sign, normalized coefficient digits, and a signed 64-bit exponent. |
| Schemas | `RiffleSchema.Load`, `FromDocument`, `MetaSchemaText`, `Document`, `Validate`, `ApplyDefaults`, `ValidateDocuments`, `ApplyDefaultsDocuments` | `Load` accepts text or UTF-8 bytes and requires one schema document. `FromDocument` accepts an already parsed or code-built root map. `Validate` returns ordered `Problem` values (`Category`, `Path`, `Location`, `Reason`). `ApplyDefaults` returns a new tree without changing the input. Stream overloads accept one shared schema or a positional `IReadOnlyList<RiffleSchema>`; results carry zero-based `DocumentProblem.Document`. |
| Errors | `RiffleException`, `RiffleParseException`, `RiffleAccessException`, `RiffleWriteException`, `RiffleConfigurationException`, `RiffleDocumentCountException`, `RiffleLimitException`, `RiffleSchemaException`, `RiffleValidationException`, `RiffleStreamValidationException` | Categories use the exact specification names (`ParseErrorCategory`, `AccessErrorCategory`, `ProblemCategory`). |

### Error mapping

| Failure | Exception | Data carried |
| --- | --- | --- |
| Invalid document or stream | `RiffleParseException` | `Category`, 1-based `Line` and `Column`, optional `Path` |
| Failed path lookup or interpretation | `RiffleAccessException` | `Category`, optional `Path` and `Location` |
| Unrepresentable tree or write-depth failure | `RiffleWriteException` | Safe message |
| `RiffleOptions.MaxDepth` outside 0–256 | `ArgumentOutOfRangeException` | `ParamName` and message |
| CLR null argument | `ArgumentNullException` | Parameter name |
| Schema list length or entry mismatch | `RiffleConfigurationException` (derives `ArgumentException`) | Safe message naming the counts or document index |
| Single-document operation on a stream | `RiffleDocumentCountException` | `Count` |
| Depth failure in an in-memory operation | `RiffleLimitException` | `DocumentIndex` for a stream operation, when known |
| Schema failed to load | `RiffleSchemaException` | Ordered `Problems` |
| Validation failed during defaults | `RiffleValidationException` | Ordered `Problems` |
| Stream defaults validation failed | `RiffleStreamValidationException` | Ordered document-indexed `Problems`; no document is returned |
| Internal I-Regexp compilation | `PatternException` | Safe message; normally converted to an `INVALID_PATTERN` problem |

### Diagnostics guarantees

Diagnostics never contain scalar values from a data document. Messages, reasons, problem `ToString`
output, and exception messages may contain categories, paths, source positions, declared keys where
the specification permits them, and schema text such as pattern sources or bounds. They omit raw
source lines, scalar data, unknown discriminator text, and inner exception messages that could hold
input. Problems keep `Category`, `Path`, nullable `Location`, and `Reason` separate so callers can
format their own diagnostics.

## Documented limits

- **Nesting.** Parsing, writing, schema loading, validation, and defaults apply the portable limit
  `RiffleOptions.MaxDepthLimit` (256) by default, configurable from 0 through 256. Every explicit map
  or array block counts, including empty blocks; the implicit document root and scalar values add no
  nesting. Very deep code-built trees are rejected with `RiffleWriteException` or `RiffleLimitException`
  without stack exhaustion; comparison, hashing, writing, and depth inspection are iterative.
- **Patterns.** I-Regexp uses the profile of `SCHEMA_SPEC.md` §6 and Appendix C with a Thompson NFA:
  matching never backtracks and is linear in the input length for a fixed pattern. The limits of §14
  are enforced: range-quantifier count at most 1,000, group nesting at most 100, and exact pattern
  size at most 100,000. Matching uses the generated Unicode 17.0.0 general-category table, never the
  host runtime's database; `Cn` is the fallback and one-letter groups are supported.
- **Decimals and integers.** Signed 64-bit integers and exact decimals never pass through binary
  floating point. Decimals normalize to sign, coefficient digits, and an exponent in
  `[-2147483647, 2147483648]`; arbitrarily long exponent spellings of a valid zero yield `0E0`.
- **Unicode and columns.** Byte input is checked as strict UTF-8 without replacement; host text is
  checked for unpaired UTF-16 surrogates. Document-wide faults are reported in the order malformed
  Unicode, lone CR, misplaced U+FEFF. Columns count Unicode scalar values.

## Build, test, and conformance

From this directory (`implementations/csharp`):

```shell
dotnet --version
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

The conformance executable prints `language conformance: N/M passed` and
`schema conformance: N/M passed`; it exits 0 for complete success, 1 for case failures, and 2 for a
rejected manifest or bad invocation. `selftest` exercises all three outcomes with owned temporary
fixtures. The unit test project runs both live suites in-process so the coverage calculation includes
the full corpus; the generated `src/Riffle/Generated/UnicodeCategories.g.cs` is excluded from the
line floor (90%) by file and checked by the generator.

From the repository root:

```shell
./build.sh --csharp-only
./build.sh --offline --csharp-only
./build.sh --help
python3 scripts/check-meta-schema.py --check
python3 scripts/generate-unicode-categories.py --check
```

The C# block of `build.sh` runs from this module directory so SDK resolution sees `global.json`. It
also packs the NuGet package, inspects its contents, and restores a temporary consumer project from a
local feed containing only the produced package with a fresh package cache. With `--offline`, restore
uses an explicit local-only NuGet configuration whose only source is `NUGET_OFFLINE_FEED` (default
`$HOME/.nuget/packages`), disables audit metadata fetching, and later commands use `--no-restore`. An
unprepared or incomplete local feed fails restore with a clear error. Normal online restore keeps
NuGet auditing enabled.

## Package contents

The produced `Dhoard.Riffle.0.1.0.nupkg` contains the `lib/net10.0/Riffle.dll` assembly, its
`Riffle.xml` API documentation, `README.md`, the MIT `LICENSE`, and the published
`meta-schema.riffle` of `SCHEMA_SPEC.md` §15. The same meta-schema is embedded in the assembly under
the stable resource name `Riffle.Resources.meta-schema.riffle` and exposed through
`RiffleSchema.MetaSchemaText`. The package has no runtime dependencies and excludes tests, fixtures,
intermediate build artifacts, and repository-only runners.
