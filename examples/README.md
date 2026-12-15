# Riffle examples

These files are shared, human-readable examples for Riffle 0.1.0. The normative contracts are
[`LANGUAGE_SPEC.md`](../LANGUAGE_SPEC.md) and [`SCHEMA_SPEC.md`](../SCHEMA_SPEC.md); the
[`conformance/`](../conformance/README.md) corpus is the executable test contract.

| File | Purpose |
| --- | --- |
| [`service.riffle`](service.riffle) / [`service.schema.riffle`](service.schema.riffle) | The canonical schema/data pair of `SCHEMA_SPEC.md` §2; `service.riffle` intentionally demonstrates the six validation problems listed there |
| [`language-syntax.riffle`](language-syntax.riffle) | Complete language syntax reference: comments, every string form and escape, keys, maps, arrays, null, collections, and heredocs |
| [`schema-syntax.schema.riffle`](schema-syntax.schema.riffle) | Complete schema syntax reference: every top-level key, node type, constraint keyword, rule, union, reference, and member keyword |
| [`schema-syntax.riffle`](schema-syntax.riffle) | Valid data document for `schema-syntax.schema.riffle`; exercises each `kindUnion` alternative, the tagged union, recursive references, rules, and unique constraints |

## What the syntax references cover

`language-syntax.riffle` includes:

- line comments, nested block comments, and blank lines
- empty, bare, quoted, and escaped strings, including every supported escape and `\uXXXX`
- all key alphabet forms and tab separators
- empty, nested, and commented maps and arrays
- every array element form: string, empty string, null, collection, and heredoc
- literal lookalikes such as `= {}`, `= []`, `= ~`, `= null`, `= =< EOF`, and `= #text`
- heredocs with adjacent, spaced, custom, case-sensitive, and digit-containing delimiters,
  indentation stripping, tabs, blank lines, and final newlines

`schema-syntax.schema.riffle` includes:

- the top-level `riffleSchema`, `description`, `definitions`, and `root` keys
- all node types: `string`, `integer`, `decimal`, `boolean`, `map`, `array`, `null`, `any`, `ref`,
  `taggedUnion`, and `kindUnion`
- all constraint keywords: string bounds, `notBlank`, `pattern`, `values`, integer and decimal
  bounds, `minExclusive`, `maxExclusive`, map `keys`, `otherKeys`, `keyPattern`, `minKeys`,
  `maxKeys`, array `items`, `minItems`, `maxItems`, `unique`, and `uniqueKey`
- all five rules: `exactlyOne`, `atMostOne`, `allOrNone`, `requires`, and `memberOf`
- member `optional`, `default`, and `description`, with scalar, null, map, array, and heredoc
  defaults
- reusable and recursive definitions through `ref`, plus every `kindUnion` alternative

## Verification

From the repository root, parse every example, load every schema example, and validate the
matching data document with the Python implementation:

```shell
PYTHONPATH=implementations/python python3 - <<'PY'
from pathlib import Path
import riffle

root = Path("examples")
for path in sorted(root.glob("*.riffle")):
    data = path.read_bytes()
    if path.name.endswith(".schema.riffle"):
        riffle.load_schema(data)
    else:
        riffle.parse(data)

schema = riffle.load_schema((root / "schema-syntax.schema.riffle").read_bytes())
document = riffle.parse((root / "schema-syntax.riffle").read_bytes())
assert schema.validate(document) == []
filled = schema.apply_defaults(document)
assert schema.validate(filled) == []
print("examples parse, load, validate, and apply defaults")
PY
```
