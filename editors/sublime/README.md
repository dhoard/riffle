# Riffle for Sublime Text

Syntax highlighting for the [Riffle 0.1.0 configuration language](../../LANGUAGE_SPEC.md).
Requires Sublime Text 4: the definition uses `version: 2` syntax support
[introduced in Sublime Text 4](https://www.sublimetext.com/blog/articles/sublime-text-4).

| File | Purpose |
| --- | --- |
| `Riffle.sublime-syntax` | the syntax definition, applied to files with the `.riffle` extension |
| `syntax_test_riffle.riffle` | assertions in Sublime's [syntax test format](https://www.sublimetext.com/docs/syntax_tests.html) |

## Install

Sublime discovers packages by directory, and the syntax test refers to the
syntax as `Packages/Riffle/Riffle.sublime-syntax`, so install this directory
under the name `Riffle`:

```shell
# Linux
ln -s "$PWD/editors/sublime" ~/.config/sublime-text/Packages/Riffle

# macOS
ln -s "$PWD/editors/sublime" "$HOME/Library/Application Support/Sublime Text/Packages/Riffle"

# Windows (PowerShell)
New-Item -ItemType Junction -Path "$env:APPDATA\Sublime Text\Packages\Riffle" -Target "$PWD\editors\sublime"
```

Alternatively, copy the directory there. No build step or dependency is
involved; a change takes effect when the file is saved in Sublime, so the
definition can be edited in place.

## What is highlighted

The definition follows the specification rather than a generic
key/value grammar, so these cases behave as the language defines them:

- Comments occupy whole lines. `#` is a comment only as the first
  non-whitespace character of a line, so `url : https://example.org/a#fragment`,
  `pattern : path//segment` and `hashed : hello#world # data` are all bare
  strings. `//` is never a comment marker.
- A line holding `/#` opens a block comment region and a line holding only
  `#/` closes one nesting level; everything between, including entries and
  invalid Riffle, is `comment.block.riffle`.
- A quoted value is closed by the last quote on its line, so
  `"He said "hello""` contains quotes, and a value cannot be followed by a
  comment: `"a # b"` is the value `a # b`, while `"a" # trailing` is invalid.
- A quoted key ends at the first unescaped quote, because a key ends at its
  entry delimiter (`:` for a string assignment, `{` or `[` for a collection
  declaration). Its decoded text must match the same alphabet as a bare key, so
  quoting is spelling only: `"schema.version"` names a key, `"display name"`
  does not.
- Named collections are declared directly after the key with no colon:
  `key {}`, `key []`, `key {`, and `key [`, with optional horizontal
  whitespace and a bare or quoted key. A colon introduces a string assignment
  only, so the old colon-prefixed forms `key : {}`, `key : []`, `key : {`, and
  `key : [` are marked `invalid.illegal.legacy-collection.riffle` and never
  open a collection body.
- Inside an array, every line is a generic element: `name : value`,
  `server {`, and `items []` are bare strings, while `"{}"` is a quoted string
  and an unquoted `{}` is an empty map element.
- Nonempty collections are only accepted in block form, an opener must end its
  line, and a closer must be alone on its line. The inline forms `{ }`
  and `[ one ]` are marked invalid, and a map line with no entry delimiter is
  marked `invalid.illegal.missing-entry-delimiter.riffle`.
- `"""` as the whole value after a string assignment's colon, or as a whole
  array element, opens a raw block. Its content is a string with no comment or
  escape scopes, so a `/#` line inside it stays content. A `"""` line inside a
  block comment stays comment text.
- A bare value that starts with `@` is marked invalid, because `@` is reserved.
- Quoted-value escapes are highlighted individually: `\" \\ \n \r \t \b \f` and `\uXXXX`,
  with surrogate pairs as two consecutive escapes. Unsupported escapes and
  isolated surrogate escapes are marked invalid.

## Scopes

The root scope is `source.riffle`. Theme authors can rely on:

| Text | Scope |
| --- | --- |
| bare key | `entity.name.tag.riffle` |
| quoted key, quoted value | `string.quoted.double.riffle` |
| quote delimiters | `punctuation.definition.string.begin` / `.end.riffle` |
| bare value | `string.unquoted.riffle` |
| string escape | `constant.character.escape.riffle` |
| `:` | `keyword.operator.assignment.riffle` |
| collection opener after a key or as an element | `punctuation.section.mapping.begin` / `.array.begin.riffle` |
| old colon-prefixed collection | `invalid.illegal.legacy-collection.riffle` |
| missing entry delimiter | `invalid.illegal.missing-entry-delimiter.riffle` |
| raw block content | `string.quoted.triple.riffle` |
| `"""` delimiters | `punctuation.definition.string.begin` / `.end.riffle` |
| `{` `}` | `punctuation.section.mapping.begin` / `.end.riffle` |
| `[` `]` | `punctuation.section.array.begin` / `.end.riffle` |
| line comment | `comment.line.number-sign.riffle` |
| block comment region, including its delimiters | `comment.block.riffle` |
| invalid input | `invalid.illegal.*.riffle` |

## Limits

Highlighting is a lexical pass, not a parser. These are deliberately not
reported, because they are semantic or runtime errors:

- duplicate keys, host-configured nesting limits, and raw-block indentation errors;
- escapes inside quoted keys, and a quoted key whose decoded text falls outside the key alphabet
  (`[A-Za-z0-9_][A-Za-z0-9_.-]*`, LANGUAGE_SPEC.md §6.2): `"display name"` is
  scoped as a quoted key but is rejected by the parser, and a lexical rule
  cannot tell `"\u0041"` from `"\u4e2d"` without decoding escapes;
- malformed UTF-8, a lone carriage return, and a BOM inside the document (the
  editor normalizes line endings and strips the BOM before highlighting);
- an unterminated quoted value: the quote is simply never closed, matching how
  other Sublime syntaxes report unterminated strings.

## Run the syntax tests

Open `syntax_test_riffle.riffle` in Sublime and use
*Build With: Syntax Tests* (or run the `syntax_test` build target). The build
system is part of Sublime; no extra package is required.
