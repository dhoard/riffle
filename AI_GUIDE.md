# Riffle 0.1.0: guide for AI agents

Read this before writing or editing a `.riffle` file. It covers normal authoring.
`LANGUAGE_SPEC.md` and `SCHEMA_SPEC.md` are normative; consult them only for what this guide omits.

Riffle is not YAML, TOML, JSON or HCL. Do not carry over their syntax.
Ignore older Riffle that uses `key : value`, `@int` or unprefixed array items; it is invalid now.

## The rule that matters most

**A space after `=` makes the value literal text.** Structure is written with no space after `=`.

| Meaning | Write | Not |
| --- | --- | --- |
| String | `key = text` | `key=text`, `key: text` |
| Empty string | `key =` | |
| Null | `key =~` | `key = null`, `key = ~` |
| Map (including empty) | `key ={` … `}` on separate lines | `key = {`, `key ={}` |
| Array (including empty) | `key =[` … `]` on separate lines | `key = [`, `key =[]` |
| Multiline text | `key =< EOF` | `key = << EOF`, `"""` |

There is always a space **before** `=`.

## Complete example

```riffle
# Comments occupy a whole line
name = gateway
port = 8080
enabled = true
owner =~
url = https://example.org/a#fragment
pattern = [a-z]+\.log
padded = "  keep these spaces  "
labels ={
}
tags =[
    = primary
    = internal
]
servers =[
    ={
        host = a.example.org
        roles =[
            = web
        ]
    }
    ={
        host = b.example.org
        roles =[
        ]
    }
]
prompt =< EOF
    You are a reviewer.

    # This line is text, not a comment
    Use "quotes", {braces} and \backslashes freely.
    EOF
```

## Mistakes that parse without an error

The parser accepts these, but the result is not what was meant:

| Wrong | Actual value | Right |
| --- | --- | --- |
| `port = 8080 # http` | text `8080 # http` | put the comment on its own line above |
| `env = {}` | text `{}` | `env ={` then `}` on its own line |
| `tags = ["a", "b"]` | one string | a block array |
| `x = null` | text `null` | `x =~` |
| `name = 'api'` | text including the quotes | `name = api` |
| `name = api,` | text including the comma | `name = api` |

## Rules

1. One entry or array element per line. No commas or semicolons.
2. Maps and arrays, including empty ones, are always multiline. `={`/`=[` ends the line; `}` and `]` go alone on their own line.
3. Every array element starts with `=`: `= text`, `=~`, `={`, `=[` or `=< EOF`. Never `- text`.
4. The document root is already a map. Do not wrap it in braces.
5. Every scalar is a string. The reading program interprets `8080` or `true`; booleans are lowercase.
6. Keys match `[A-Za-z0-9_][A-Za-z0-9_.-]*`. No spaces, slashes or `@`; a key cannot be quoted.
   For other names, use an array of maps with a `name` entry.
7. A dot in a key is literal: `a.b = x` does not create a nested map.
8. Keys are unique within a map. To change a value, edit the existing line; do not add a second one.
9. Use four-space indentation. It is cosmetic, except in multiline text.
10. `/#` and `#/`, each on its own line, delimit a block comment. `//` is not a comment.

## Quoting

Leave values unquoted by default. Quote only to keep leading or trailing spaces, to start a value
with `"`, or to write a tab or other control character with an escape.

- Unquoted: backslashes are literal. `path = C:\temp` and `re = \w+` are correct.
- Quoted: escapes are processed. Only `\" \\ \n \r \t \b \f \uXXXX` are allowed, so `"\w+"` is an error.

## Multiline text

- The closing word's indentation is removed from every line, so indent every nonblank content line
  at least as far as the closing word. Do not mix tabs and spaces.
- Nothing inside is escaped or treated as a comment.
- If a content line is exactly `EOF`, choose another word, such as `END_PROMPT`.
- There is no final newline unless the content ends with a blank line.

## Schemas

A schema is a Riffle document:

```riffle-schema
riffleSchema = 0.1.0
root ={
    type = map
    keys ={
        name ={
            type = string
            notBlank = true
        }
        port ={
            type = integer
            min = 1
            max = 65535
            optional = true
            default = 8080
        }
        mode ={
            type = string
            values =[
                = dev
                = prod
            ]
        }
        code ={
            type = string
            pattern = [A-Z]{2}-[0-9]+
            optional = true
        }
        tags ={
            type = array
            optional = true
            items ={
                type = string
            }
        }
        env ={
            type = map
            optional = true
            otherKeys ={
                type = string
            }
        }
    }
}
```

- Types: `string`, `integer`, `decimal`, `boolean`, `map`, `array`, `null`, `any`, `ref`,
  `taggedUnion`, `kindUnion`. See `SCHEMA_SPEC.md` for the last three and for `rules`.
- Keys are required unless they have `optional = true`. Never write `optional = false`.
- `default` needs `optional = true`. Validation does not insert defaults.
- Maps reject undeclared keys unless they have `otherKeys`. Arrays must have `items`.
- Unknown schema keywords are errors. Do not use JSON Schema names such as `required`,
  `properties`, `enum` or `additionalProperties`.
- Patterns match the whole value. `\d`, `\w` and `\s` are not supported; use `[0-9]` and so on.

## Before you finish

1. Change only the lines you need. Do not round-trip a file through the writer: it drops comments.
2. Search your changes for `= {`, `= [`, `= null`, `= ~` and ` # ` after a value. Each is probably a mistake.
3. Parse the file, and validate it if it has a schema. Parsing alone misses the silent mistakes above.

With the Python library installed, or with `PYTHONPATH=implementations/python` from the repository root:

```python
import pathlib, riffle

doc = riffle.parse(pathlib.Path("config.riffle").read_bytes())
schema = riffle.load_schema(pathlib.Path("config.schema.riffle").read_bytes())
for problem in schema.validate(doc):
    print(problem)
```

Parse errors include a code and a line. Common ones:

| Error | Likely cause |
| --- | --- |
| `MISSING_ENTRY_DELIMITER` | No space before `=`, or `key: value` |
| `UNEXPECTED_CLOSER` | The opener was written `= {` or `= [` |
| `INVALID_KEY` | Illegal character in a key, or an array opened with `= [` |
| `INVALID_VALUE` | Array element without `=`, no space after `=` in a string, `=<` missing/invalid delimiter, or the obsolete `=<<` operator |
| `TRAILING_TOKENS` | Comment or comma after a quoted value, text after a collection opener such as `={}` or `=[]`, or `=~` |
| `INVALID_ESCAPE` | Unsupported backslash in quotes; remove the quotes |
| `INVALID_INDENTATION` | Multiline text indented less than its closing word |
