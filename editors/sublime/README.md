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
  non-whitespace character of a line, so `url = https://example.org/a#fragment`,
  `pattern = path//segment` and `hashed = hello#world # data` are all bare
  strings. `//` is never a comment marker.
- A line holding `/#` opens a block comment region and a line holding only
  `#/` closes one nesting level; everything between, including entries and
  invalid Riffle, is `comment.block.riffle`.
- A quoted value is closed by the last quote on its line, so
  `"He said "hello""` contains quotes, and a value cannot be followed by a
  comment: `"a # b"` is the value `a # b`, while `"a" # trailing` is invalid.
- A quoted key ends at the first unescaped quote and is followed by horizontal
  whitespace and `=`. Its decoded text must match the same alphabet as a bare
  key, so quoting is spelling only: `"schema.version"` names a key,
  `"display name"` does not.
- Every entry uses the unified `=` introducer: `key = value` for a string,
  `key =~` for explicit null, `key =<< EOF` for a heredoc, `key ={` / `key =[`
  for block collections, and `key ={}` / `key =[]` for empty collections.
  Collection and null operators must be contiguous with `=`; `key = {` is a
  bare string. Old colon forms are marked
  `invalid.illegal.legacy-colon.riffle` and never open a collection body.
- Inside an array, every element begins with `=`: `= name = value`,
  `= server ={`, and `= items =[]` are bare strings, while `= "{}"` is a quoted
  string, `=~` is explicit null, and `={}` is an empty map element.
- Nonempty collections are only accepted in block form, an opener must end its
  line, and a closer must be alone on its line. Inline nonempty collections
  such as `={ a = b }` are marked invalid, a string value missing the separator
  space (`x =foo`) is marked `invalid.illegal.missing-separator.riffle`, and a
  map line with no `=` introducer is marked
  `invalid.illegal.missing-entry-delimiter.riffle`.
- A heredoc opener `=<< DELIMITER` starts raw multiline content. Its content is
  a string with no comment or escape scopes, so `#`, `/#` and backslashes inside
  stay content. A single multiline match captures the opener delimiter and uses
  an Oniguruma backreference for the closer, so a delimiter-shaped content line
  only ends the string when it equals the exact opener delimiter. Both adjacent
  (`=<<EOF`) and spaced/tab-separated delimiter spellings are recognized.
- A bare value may start with any character after `= ` except `"`; `@`, `{`,
  `[`, `}`, `]`, `~`, `<`, `#`, and `=` are all ordinary bare-string data.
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
| `=` and `=<<` | `keyword.operator.assignment.riffle` |
| `=~` explicit null | `constant.language.null.riffle` |
| collection opener after a key or as an element | `punctuation.section.mapping.begin` / `.array.begin.riffle` |
| old colon entry forms | `invalid.illegal.legacy-colon.riffle` |
| missing separator after `=` | `invalid.illegal.missing-separator.riffle` |
| missing entry delimiter | `invalid.illegal.missing-entry-delimiter.riffle` |
| heredoc content | `string.quoted.heredoc.riffle` |
| heredoc delimiter tokens | `punctuation.definition.string.begin` / `.end.riffle` |
| `{` `}` | `punctuation.section.mapping.begin` / `.end.riffle` |
| `[` `]` | `punctuation.section.array.begin` / `.end.riffle` |
| line comment | `comment.line.number-sign.riffle` |
| block comment region, including its delimiters | `comment.block.riffle` |
| invalid input | `invalid.illegal.*.riffle` |

## Limits

Highlighting is a lexical pass, not a parser. These are deliberately not
reported, because they are semantic or runtime errors:

- duplicate keys, host-configured nesting limits, and heredoc indentation errors;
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

In an environment without Sublime Text, the definition can be checked
statically as YAML and its heredoc/backreference regular expressions can be
exercised with a small regex harness. The unified-assignment update in this
repository was checked that way because Sublime Text was unavailable; the
Sublime syntax-test build itself has not been run here. Run the command above
in Sublime to verify the assertions interactively.
