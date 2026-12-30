# Riffle 0.1.0: guide for AI agents

Read this before writing or editing a `.riffle` file. It covers normal authoring.
`LANGUAGE_SPEC.md` and `SCHEMA_SPEC.md` are normative; consult them only for what this guide omits.

Riffle is not YAML, TOML, JSON or HCL. Do not carry over their syntax. Ignore older Riffle that
uses `key : value`, `=~`, `={`, `=[`, `=<`, key-prefixed `"text"` values, or unprefixed array
items; it is invalid now.

## The rule that matters most

**`=` always introduces single-line text.** Take the rest of the line, trim ASCII spaces and tabs
from both ends, and then remove one pair of surrounding quotation marks if at least two characters
remain and both ends are `"`. Everything else is the value verbatim: there is no escape
mechanism, and interior quotation marks, backslashes, `#`, braces, and brackets are all data.

```riffle
plain = text
quoted = "text"
padded = "  keep these spaces  "
withQuotes = ""text""
```

`plain` and `quoted` both hold `text`; the outer pair on `quoted` is only a delimiter. `padded`
holds two leading and two trailing spaces. `withQuotes` holds `"text"`, quotation marks included.

The first character of a value chooses its form. There are five value introducers:

| Value | Named entry | Array element |
| --- | --- | --- |
| Single-line text (possibly empty) | `key = text`, `key = "text"`, or `key =` | `= text`, `= "text"`, or `=` |
| Null | `key ~` | `~` |
| Map (including empty) | `key {` … `}` | `{` … `}` |
| Array (including empty) | `key [` … `]` | `[` … `]` |
| Multiline text | `key < EOF` … `EOF` | `< EOF` … `EOF` |

There is always a space or tab between a key and its value, and after `=` when text follows it.

## Complete example

```riffle
# Comments occupy a whole line
name = gateway
port = 8080
enabled = true
owner ~
url = https://example.org/a#fragment
path = C:\Users\developer\Documents
pattern = [a-z]+\.log
padded = "  keep these spaces  "
tabbed = first	second
labels {
}
tags [
    = primary
    = internal
]
servers [
    {
        host = a.example.org
        roles [
            = web
        ]
    }
    {
        host = b.example.org
        roles [
        ]
    }
]
prompt < EOF
    You are a reviewer.

    # This line is text, not a comment
    Use "quotes", {braces} and \backslashes freely.
    EOF
```

## Mistakes that parse without an error

These are valid Riffle, so the parser does not complain, but the value may not be what was meant.
Check each against the author's intent and the schema; any of them can be correct.

| Written | Actual value | If you meant | Write |
| --- | --- | --- | --- |
| `name = ""api""` | text `"api"` with quotes | the text `api` | `name = api` |
| `name = "api` | text `"api` with the unmatched quote | the text `api` | `name = api` |
| `port = 8080 # http` | text `8080 # http` | a comment | the comment on its own line above |
| `env = {}` | text `{}` | an empty map | `env {` then `}` on its own line |
| `tags = ["a", "b"]` | one string | an array | a block array with `= a` and `= b` |
| `x = null` or `x = ~` | text `null` or `~` | explicit null | `x ~` |
| `name = 'api'` or `name = api,` | text with the quotes or comma | the text `api` | `name = api` |
| `text = < EOF` | text `< EOF` | multiline text | `text < EOF` |

A schema is the reliable guard against text written where a collection, a number, or null was
meant: validate whenever a schema exists.

## Rules

1. One entry or array element per line. Commas and semicolons in text are data.
2. Maps and arrays, including empty ones, are always multiline. `{` or `[` ends the line; `}` and
   `]` go alone on their own line.
3. Every array element starts with one of the five introducers: `= text`, `= "text"`, `=`, `~`,
   `{`, `[`, or `< EOF`. Never `- text`, `"text"`, or a bare word.
4. The document root is already a map. Do not wrap it in braces.
5. The reading program interprets strings such as `8080` or `true`. Booleans are lowercase.
   In `owner ~`, the string key `owner` has an explicit null value.
6. Keys match `[A-Za-z0-9_][A-Za-z0-9_.-]*`. No spaces, slashes, quotes or `@`; a key cannot be
   quoted. For other names, use an array of maps with a `name` entry.
7. A dot in a key is literal: `a.b = x` does not create a nested map.
8. Keys are unique within a map. To change a value, edit the existing line; do not add a second one.
9. Use four-space indentation. It is cosmetic, except in multiline text.
10. A line starting with `/#` opens a block comment. A line containing only `#/` closes one
    nesting level. `//` is ordinary text.

## Quotation marks, whitespace, and limits

- There is no escape syntax and no standalone `"` introducer. `path = C:\temp` and `re = \w+` hold
  one backslash each.
- Bare single-line text loses leading and trailing spaces and tabs. Use paired outer quotation marks
  to keep them: `name = "  padded  "` holds the padded text.
- If the decoded text itself starts and ends with `"`, wrap it in one extra pair:
  `name = ""quoted""` holds `"quoted"` with its quotation marks. A single `"` is written
  `name = "`, and an unmatched boundary quote is literal.
- A horizontal tab is allowed in single-line text, both inside and at protected boundaries.
- Use a heredoc for LF. The writer rejects CR, `U+FEFF`, DEL, and ASCII control characters
  other than tab and LF.
- Everything after `= ` is data, so a comment cannot follow a value on the same line: `key = a # x`
  holds `a # x`. `key ~`, `key {`, `key [`, and `key < EOF` take no trailing text either.

## Multiline text

- Write `key < EOF` (a space after `<` is required), the content lines, then `EOF` alone on a line.
  The word is case-sensitive and must match `[A-Za-z_][A-Za-z0-9_]*`, such as `END_PROMPT`.
- Start each nonblank line with the exact spaces and tabs before the closing word. The parser
  strips that prefix. Empty lines and shorter whitespace-only lines become empty.
- Nothing inside is escaped or treated as a comment.
- Choose another word if any content line matches it after trimming ASCII spaces and tabs.
- There is no final newline unless the content ends with a blank line.

## Schemas

A schema is a Riffle document:

```riffle-schema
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
            optional = true
            default = 8080
        }
        mode {
            type = string
            values [
                = dev
                = prod
            ]
        }
        code {
            type = string
            pattern = [A-Z]{2}-[0-9]+
            optional = true
        }
        tags {
            type = array
            optional = true
            items {
                type = string
            }
        }
        note {
            type = kindUnion
            optional = true
            string {
                type = string
            }
            null {
                type = null
            }
        }
        env {
            type = map
            optional = true
            otherKeys {
                type = string
            }
        }
    }
}
```

A matching document:

```riffle
name = gateway
port = 8080
mode = prod
tags [
    = primary
    = internal
]
note ~
```

- Types: `string`, `integer`, `decimal`, `boolean`, `map`, `array`, `null`, `any`, `ref`,
  `taggedUnion`, `kindUnion`. See `SCHEMA_SPEC.md` for the last three and for `rules`.
- Keys are required unless they have `optional = true`. Never write `optional = false`.
- `default` needs `optional = true`. Validation does not insert defaults.
- Maps reject undeclared keys unless they have `otherKeys`. Arrays must have `items`.
- Unknown schema keywords are errors. Do not use JSON Schema names such as `required`,
  `properties`, `enum` or `additionalProperties`.
- For single-line patterns, `pattern = ^[a-z]+$` and `pattern = "^[a-z]+$"` both hold
  `^[a-z]+$`, because the paired outer quotation marks are delimiters. To include literal boundary
  quotation marks in the pattern, write `pattern = ""[a-z]+""`; to keep boundary whitespace, write
  `pattern = " a "`. Patterns match the whole value. `\d`, `\w` and `\s` are not supported; use
  `[0-9]` and so on.
- Schema values compare decoded strings: a `values` entry `= dev` matches `mode = dev`,
  `mode = "dev"`, and a heredoc holding `dev`, but not `mode = ""dev""`.

## Before you finish

1. Change only the lines you need. Do not round-trip a file through the writer: it drops comments.
2. Review every `= "`, `= {`, `= [`, `= null`, `= ~` and ` # ` after `= ` in your changes. Most are
   valid single-line text; paired outer quotation marks are removed as delimiters, so write an extra
   pair (`= ""api""`) to keep literal boundary quotation marks.
3. Check that every value's first character is one of `=`, `~`, `{`, `[`, `<`, with a space before
   it, and that every heredoc has a space after `<`.
4. Parse the file, and validate it if it has a schema. Parsing alone misses the silent mistakes above.
5. Remember that `riffle.parse` returns a list of documents. Use `parse_one` for exactly one document.
   A standalone `---` at root depth starts a document. A leading separator skips an empty preamble.
   A trailing separator starts an empty final document. Inside a heredoc or block comment, `---`
   is content. Inside an open collection it raises `UNEXPECTED_SEPARATOR`.

With the Python library installed, or with `PYTHONPATH=implementations/python` from the repository root:

```python
import pathlib, riffle

documents = riffle.parse(pathlib.Path("config.riffle").read_bytes())
schema = riffle.load_schema(pathlib.Path("config.schema.riffle").read_bytes())
for document in documents:
    for problem in schema.validate(document):
        print(problem)
```

Python parse errors expose `category`, `line` and `column`. Common ones:

| Error | Likely cause |
| --- | --- |
| `MISSING_ENTRY_DELIMITER` | No value introducer (`key: value`, `key "text"`), or no space or tab between the key and its introducer (`key=x`, `key{`) |
| `UNEXPECTED_CLOSER` | A `}` or `]` with nothing open, often after writing `key = {` for a map |
| `UNEXPECTED_SEPARATOR` | A standalone `---` line inside an open map or array |
| `INVALID_KEY` | Illegal character in a key, a quoted key such as `"k" = v`, or a value with no key at the root. In `x "{}"` the first introducer is `{`, so the preceding quote makes the key invalid |
| `INVALID_VALUE` | Old `=~`, `={`, `=[`, `=<`, or `="`; `==`; no space after `=` or `<`; an array element without a value introducer |
| `TRAILING_TOKENS` | Text after `~`, a heredoc word, or a collection opener such as `{}` or `[]` |
| `UNTERMINATED_STRING` | A heredoc without its closing word |
| `INVALID_INDENTATION` | A content line lacks the exact indentation prefix of the closer |
