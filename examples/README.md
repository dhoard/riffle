# Riffle examples

These files are shared, human-readable examples for Riffle 0.1.0. The normative contracts are
[`LANGUAGE_SPEC.md`](../LANGUAGE_SPEC.md) and [`SCHEMA_SPEC.md`](../SCHEMA_SPEC.md); the
[`conformance/`](../conformance/README.md) corpus is the executable test contract.

| File | Purpose |
| --- | --- |
| [`service.riffle`](service.riffle) / [`service.schema.riffle`](service.schema.riffle) | The canonical schema/data pair of `SCHEMA_SPEC.md` §2; `service.riffle` intentionally demonstrates the six validation problems listed there |
| [`language-syntax.riffle`](language-syntax.riffle) | Complete language syntax reference: comments, single-line text and paired quotation marks, keys, maps, arrays, null, collections, heredocs, and multi-document streams |
| [`schema-syntax.schema.riffle`](schema-syntax.schema.riffle) | Complete schema syntax reference: every top-level key, node type, constraint keyword, rule, union, reference, and member keyword |
| [`schema-syntax.riffle`](schema-syntax.riffle) | Valid data document for `schema-syntax.schema.riffle`; exercises each `kindUnion` alternative, the tagged union, recursive references, rules, and unique constraints |
| [`multi-document.riffle`](multi-document.riffle) | A stream of two independent documents separated by `---` |

## What the syntax references cover

`language-syntax.riffle` includes:

- all five value introducers (`=`, `~`, `{`, `[`, `<`) as named entries and as array elements
- line comments, nested block comments, and blank lines
- single-line text that begins with or holds quotation marks, backslashes, braces, brackets, `#`,
  `~`, `<`, retired operator spellings, JSON, regular expressions, and shell commands
- paired outer quotation marks, quote runs of one to three marks, unmatched boundary quotes,
  preserved boundary spaces, and literal tabs
- all key alphabet forms and space or tab separators of any width
- empty, nested, commented, and freely indented maps and arrays
- heredocs with spaced, custom, case-sensitive, and digit-containing delimiters, indentation
  stripping, tabs, blank lines, final newlines, and raw content that looks like syntax
- multi-document streams using standalone `---` separators, including indentation, heredoc content,
  block-comment content, and independent document roots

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

service = riffle.load_schema((root / "service.schema.riffle").read_bytes())
invalid = riffle.parse_one((root / "service.riffle").read_bytes())
assert [(p.category, riffle.render_path(p.path), p.line) for p in service.validate(invalid)] == [
    ("OUT_OF_RANGE", "/port", 1),
    ("PATTERN_MISMATCH", "/env/region", 5),
    ("PATTERN_MISMATCH", "/env/lower_key", 6),
    ("UNKNOWN_KEY", "/extra", 8),
    ("MISSING", "/name", 1),
    ("RULE_VIOLATION", "/", 1),
]
assert len(riffle.parse((root / "multi-document.riffle").read_bytes())) == 2

schema = riffle.load_schema((root / "schema-syntax.schema.riffle").read_bytes())
document = riffle.parse_one((root / "schema-syntax.riffle").read_bytes())
assert schema.validate(document) == []
filled = schema.apply_defaults(document)
assert schema.validate(filled) == []
print("examples parse, load, validate, and apply defaults")
PY
```
