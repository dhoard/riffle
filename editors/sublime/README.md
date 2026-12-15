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

- Every value starts with one of six introducers, and one shared value context
  handles map entries and array elements alike: `=` literal text, `"` an
  explicit escaped string, `~` explicit null, `{` and `[` block collections,
  and `<` a literal heredoc.
- Text after `= ` is literal to the end of the line. Quotation marks, braces,
  `#`, `~`, `<`, and backslashes there are `string.unquoted.riffle`, never
  structure, escapes, or comments: `key = "hello"`, `key = {}`, and
  `url = https://example.org/a#fragment` are all literal text.
- An escaped string ends at its first unescaped `"`. Supported escapes
  (`\" \\ \n \r \t \b \f` and `\uXXXX`, with surrogate pairs) are highlighted
  individually; other escapes and isolated surrogate escapes are invalid, and
  any text after the closing quote is `invalid.illegal.trailing-tokens.riffle`.
- Comments occupy whole lines. `#` is a comment only as the first
  non-whitespace character of a line; `//` is never a comment marker. A line
  holding `/#` opens a block comment region and a line holding only `#/`
  closes one nesting level; everything between is `comment.block.riffle`.
- A heredoc opener `< DELIMITER` embeds raw content as
  `string.unquoted.heredoc.riffle`, with no comment, escape, or entry scopes.
  The embed's escape pattern refers back to the opener's delimiter, so only a
  line equal to that exact delimiter ends the heredoc, and the delimiter-shaped
  content lines of another heredoc do not.
- Collections are block-only: `{` or `[` must end its line, and `}` or `]`
  must be alone on its line. Inline text after an opener (`{}`, `[ = x ]`) is
  `invalid.illegal.trailing-tokens.riffle`.
- Retired and malformed spellings are marked invalid: the contiguous
  operators `=~`, `={`, `=[`, and `=<`, and any `=` without a following space
  (`invalid.illegal.missing-separator.riffle`); a key written against its
  introducer (`key{`); a heredoc opener without a space or a valid delimiter
  (`<EOF`, `<< EOF`); a line that starts with an introducer and so has no key,
  including a quoted key (`invalid.illegal.missing-key.riffle`); old colon
  entries (`invalid.illegal.legacy-colon.riffle`); an array element without an
  introducer (`invalid.illegal.invalid-value.riffle`); and a map line with no
  introducer (`invalid.illegal.missing-entry-delimiter.riffle`).

## Scopes

The root scope is `source.riffle`. Theme authors can rely on:

| Text | Scope |
| --- | --- |
| key | `entity.name.tag.riffle` |
| `=` | `keyword.operator.assignment.riffle` |
| literal text after `= ` | `string.unquoted.riffle` |
| escaped string | `string.quoted.double.riffle` |
| escaped-string quotes | `punctuation.definition.string.begin` / `.end.riffle` |
| string escape | `constant.character.escape.riffle` |
| `~` explicit null | `constant.language.null.riffle` |
| `{` `}` | `punctuation.section.mapping.begin` / `.end.riffle` |
| `[` `]` | `punctuation.section.array.begin` / `.end.riffle` |
| `<` heredoc introducer | `keyword.operator.heredoc.riffle` |
| heredoc delimiter tokens | `punctuation.definition.string.begin` / `.end.riffle` |
| heredoc content | `string.unquoted.heredoc.riffle` |
| line comment | `comment.line.number-sign.riffle` |
| block comment region, including its delimiters | `comment.block.riffle` |
| invalid input | `invalid.illegal.*.riffle` |

## Limits

Highlighting is a lexical pass, not a parser. These are deliberately not
reported, because they are semantic or runtime errors:

- duplicate keys, host-configured nesting limits, and heredoc indentation errors;
- malformed UTF-8, a lone carriage return, and a BOM inside the document (the
  editor normalizes line endings and strips the BOM before highlighting);
- an unterminated escaped string: the string simply ends with its line,
  matching how other Sublime syntaxes report unterminated strings;
- an unterminated heredoc: its content continues to the end of the file;
- the exact key of an invalid entry line: a line whose key holds a space, for
  example, is marked as a whole rather than at the offending character.

## Run the syntax tests

Open `syntax_test_riffle.riffle` in Sublime and use
*Build With: Syntax Tests* (or run the `syntax_test` build target). The build
system is part of Sublime; no extra package is required.

No headless syntax-test runner was available where the introducer update was
made, so its assertions were checked with a scratch interpreter of the
sublime-syntax features this definition uses (rules, captures, push/set/pop,
`meta_scope`, and `embed` with a backreferencing `escape`), not with Sublime
itself. Run the build above in Sublime to confirm them.
