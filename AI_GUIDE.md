# Riffle 0.1.0: guide for AI agents

Read this before writing or editing a `.riffle` file. It covers normal authoring.
`LANGUAGE_SPEC.md` and `SCHEMA_SPEC.md` are normative; consult them only for what this guide omits.

Riffle is not YAML, TOML, JSON or HCL. Do not carry over their syntax. Ignore older Riffle that
uses `key : value`, `=~`, `={`, `=[`, `=<` or unprefixed array items; it is invalid now.

## The rule that matters most

**`=` always introduces literal text.** Everything after `= ` up to the end of the line is the value,
exactly as written: quotation marks, backslashes, `#`, braces and brackets are all data.

```riffle
literal = "text"
escaped "text"
```

`literal` is the six characters `"text"`, quotation marks included. `escaped` is the four
characters `text`: a value that **starts** with `"` (no `=`) is an escaped string, and its quotes
are delimiters.

The first character of a value chooses its form. There are six:

| Value | Named entry | Array element |
| --- | --- | --- |
| Literal text (possibly empty) | `key = text` or `key =` | `= text` or `=` |
| Escaped string | `key "text"` | `"text"` |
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
padded "  keep these spaces  "
tabbed "first\tsecond"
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
| `name = "api"` | text `"api"` with quotes | the text `api` | `name = api` |
| `port = 8080 # http` | text `8080 # http` | a comment | the comment on its own line above |
| `env = {}` | text `{}` | an empty map | `env {` then `}` on its own line |
| `tags = ["a", "b"]` | one string | an array | a block array with `= a` and `= b` |
| `x = null` or `x = ~` | text `null` or `~` | explicit null | `x ~` |
| `name = 'api'` or `name = api,` | text with the quotes or comma | the text `api` | `name = api` |
| `text = < EOF` | text `< EOF` | multiline text | `text < EOF` |

A schema is the reliable guard against text written where a collection, a number, or null was
meant: validate whenever a schema exists.

## Rules

1. One entry or array element per line. No commas or semicolons.
2. Maps and arrays, including empty ones, are always multiline. `{` or `[` ends the line; `}` and
   `]` go alone on their own line.
3. Every array element starts with one of the six forms: `= text`, `=`, `"text"`, `~`, `{`, `[`,
   or `< EOF`. Never `- text` or a bare word.
4. The document root is already a map. Do not wrap it in braces.
5. Every scalar is a string. The reading program interprets `8080` or `true`; booleans are lowercase.
6. Keys match `[A-Za-z0-9_][A-Za-z0-9_.-]*`. No spaces, slashes, quotes or `@`; a key cannot be
   quoted. For other names, use an array of maps with a `name` entry.
7. A dot in a key is literal: `a.b = x` does not create a nested map.
8. Keys are unique within a map. To change a value, edit the existing line; do not add a second one.
9. Use four-space indentation. It is cosmetic, except in multiline text.
10. `/#` and `#/`, each on its own line, delimit a block comment. `//` is not a comment.

## Escaped strings

Use literal text by default. Use an escaped string only when literal text cannot hold the value:
leading or trailing spaces, a tab or other control character, or `U+FEFF`.

- Literal text: no escapes. `path = C:\temp` and `re = \w+` are correct and hold one backslash each.
- Escaped string: `"` starts it and the first unescaped `"` ends it. Write an interior quote as `\"`
  and a backslash as `\\`. Only `\" \\ \n \r \t \b \f \uXXXX` are allowed, so `"\w+"` is an error.
- Nothing but spaces may follow the closing quote: `key "a" # note` is an error.

## Multiline text

- Write `key < EOF` (a space after `<` is required), the content lines, then `EOF` alone on a line.
  The word can be any identifier, such as `END_PROMPT`; it is case-sensitive.
- The closing word's indentation is removed from every line, so indent every nonblank content line
  at least as far as the closing word. Do not mix tabs and spaces.
- Nothing inside is escaped or treated as a comment.
- If a content line is exactly the closing word, choose another word.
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
- A pattern is literal text: write `pattern = ^[a-z]+$`, not `pattern = "^[a-z]+$"`, which would
  require the quotation marks to be part of the value. Patterns match the whole value. `\d`, `\w`
  and `\s` are not supported; use `[0-9]` and so on.
- Schema values compare decoded strings: `values` entry `= dev` matches both `mode = dev` and
  `mode "dev"`, but not `mode = "dev"`.

## Before you finish

1. Change only the lines you need. Do not round-trip a file through the writer: it drops comments.
2. Review every `= "`, `= {`, `= [`, `= null`, `= ~` and ` # ` after `= ` in your changes. Each is
   valid literal text; keep it only if that is what the author meant.
3. Check that every value's first character is one of `=`, `"`, `~`, `{`, `[`, `<`, with a space
   before it, and that every heredoc has a space after `<`.
4. Parse the file, and validate it if it has a schema. Parsing alone misses the silent mistakes above.
5. Remember that `riffle.parse` returns a list of documents. A file with `---` lines holds several documents; use `parse_one` only when exactly one is expected. A `---` line is content inside a heredoc or block comment.

With the Python library installed, or with `PYTHONPATH=implementations/python` from the repository root:

```python
import pathlib, riffle

documents = riffle.parse(pathlib.Path("config.riffle").read_bytes())
schema = riffle.load_schema(pathlib.Path("config.schema.riffle").read_bytes())
for document in documents:
    for problem in schema.validate(document):
        print(problem)
```

Parse errors include a code and a line. Common ones:

| Error | Likely cause |
| --- | --- |
| `MISSING_ENTRY_DELIMITER` | No value form on the line (`key: value`), or no space between the key and its value (`key=x`, `key{`) |
| `UNEXPECTED_CLOSER` | A `}` or `]` with nothing open, often after writing `key = {` for a map |
| `UNEXPECTED_SEPARATOR` | A standalone `---` line inside an open map or array |
| `INVALID_KEY` | Illegal character in a key, a quoted key, or a value with no key at the root |
| `INVALID_VALUE` | Old `=~`, `={`, `=[` or `=<`; no space after `=` or `<`; an array element without a value form |
| `TRAILING_TOKENS` | Text after `~`, an escaped string, a heredoc word, or a collection opener such as `{}` or `[]` |
| `UNTERMINATED_STRING` | An escaped string without its closing quote, or a heredoc without its closing word |
| `INVALID_ESCAPE` | Unsupported backslash in an escaped string; use literal text instead |
| `INVALID_INDENTATION` | Multiline text indented less than its closing word |
