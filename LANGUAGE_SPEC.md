# Riffle Language Specification

**Version:** 0.1.0
**Status:** Normative language specification
**Applies to:** All Riffle 0.1.0 implementations, independent of host language
**Implementations:** Java, Python, Go, and Rust (independent implementations; see the repository [README](README.md))

## 1. Scope and terminology

Riffle is a small, deterministic, general-purpose structured document language for human and AI authoring. It is an EOL-terminated language, not a programming language or a network-interchange protocol.

Riffle follows one principle: **values are literal text, and the language never guesses their kind.** Bare text is preserved as written; the program reading a value decides how to interpret it, through accessors whose accepted syntax this specification defines exactly (§13).

The normative terms **MUST**, **MUST NOT**, **SHOULD**, and **MAY** have their usual requirements meanings. This document defines Riffle 0.1.0. An implementation MUST NOT invent additional syntax or silent coercion.

Normative sections describe observable input, semantic values, canonical output, errors, and limits. Host-language type names appear only in non-normative appendices and in the implementation guide, never as part of the language definition.

Schema validation is specified separately by [`SCHEMA_SPEC.md`](SCHEMA_SPEC.md), the Riffle Schema Specification. A conforming language implementation need not offer it; an implementation that does offer schema validation MUST conform to that specification as well.

Core properties:

- The document root is an **implicit, insertion-ordered map** of string keys to values.
- Every value starts with the assignment/value introducer `=`. A map entry is a key, a required space or tab, and a value. An array element is just a value, introduced by `=`, at the start of its line. Map entries and array elements share one value grammar.
- A map member occupies **one logical line**, except that a collection or heredoc value spans its own block of subsequent lines. An array holds one value per logical line, except that a collection or heredoc element spans its own block.
- `={` and `=[` open map and array blocks, closed on separate lines by `}` and `]`. Every collection, empty or nonempty, uses these block openers; there are no inline collection forms. Indentation and trailing horizontal whitespace have no syntactic significance outside heredocs (§4).
- No commas or semicolons delimit entries. A **newline**, not whitespace alone, terminates each entry.
- `#` starts a line comment as the first non-whitespace character of a line; `//` is ordinary text. A line holding `/#` and a line holding `#/` delimit a nestable block comment region. Comments occupy whole lines and are never part of a value (§8).
- The value model has four kinds: string, explicit null, map, and array. Ordinary scalar text is always a string; `=~` is the explicit null value. A heredoc is a spelling of string, not a separate kind.
- Keys are always strings. The format does not perform variable expansion, environment substitution, includes, computation, merging, or coercion.

## 2. Canonical example

```riffle
schemaVersion = 1
provider = chatgpt
model = gpt-6-sol
transport = chatgpt-oauth
capabilities ={
    tools = true
    streaming = true
    contextWindow = 272000
    maxOutputTokens = 128000
    reasoning =[
        = none
        = low
        = medium
        = high
        = xhigh
        = max
    ]
    defaultReasoning = high
    tokenizer = heuristic
    replayRequirements =[
        = chatgpt-oauth
    ]
}
options ={
    chatgpt-oauth ={
    }
}
```

Blank lines are allowed and ignored; the canonical rendering omits them.

## 3. Value model

The value model contains exactly these four kinds:

| Kind | Syntax | Portable semantics |
| --- | --- | --- |
| `string` | `= text`, `= "text"`, or a heredoc | A finite sequence of Unicode scalar values other than `U+0000` (§3.1) |
| `null` | `=~` | Explicit null: a present value of its own kind, with no payload |
| `map` | `={` … `}` | An ordered map from strings to values |
| `array` | `=[` … `]` | An ordered sequence of values |

There is **no type inference**. `123`, `true`, `null`, `false`, and `~` after `= ` are strings. A program that wants the number 123 or the boolean true asks for that interpretation (§13). An absent key is not a value at all; explicit null is a present value of kind `null` and is distinct from an absent key, from the empty string, and from every string or collection.

| State | Example | Member presence | Kind |
| --- | --- | --- | --- |
| Absent | key omitted | false | none |
| Null | `key =~` | true | null |
| Empty text | `key =` | true | string |
| Literal null word | `key = null` | true | string |
| Empty map | `key ={` then `}` | true | map |
| Empty array | `key =[` then `]` | true | array |

### 3.1 Strings and Unicode

A string is a sequence of Unicode scalar values: Unicode code points excluding the surrogate range `U+D800`–`U+DFFF`. `U+0000` MUST NOT occur in a string or key, so implementations can use NUL-terminated strings safely. Equality is exact code-point sequence equality: `1.0` and `1.00` are different strings, and compare equal only after a program interprets them as decimals. Implementations MUST NOT apply Unicode normalization, case folding, locale-specific transformations, or replacement of unrecognized characters when comparing strings.

Literal input MUST be UTF-8 (§4). Text containing an encoded surrogate code point or an unpaired surrogate in a host-language string is not a valid Riffle string and MUST be rejected with `INVALID_UTF8`.

`U+FEFF` is a Unicode scalar value and MAY occur inside a string. A literal `U+FEFF` is legal only as the first character of a document, where it is a byte-order mark (BOM) and is ignored. Anywhere else a literal `U+FEFF` is `INVALID_CHARACTER`; inside a string it MUST be written as the escape `\uFEFF`. A key can hold no `U+FEFF` in any spelling, because it is outside the key alphabet (§6.2). The canonical serializer always escapes `U+FEFF` inside values (§11.2).

### 3.2 Maps, arrays, and null

A map preserves insertion order for parsing, semantic iteration, and canonical writing. Two maps are equal when they contain the same keys mapped to equal values; map entry order does not affect equality. This means two maps with equal entries in different orders parse to unequal iteration sequences but equal values.

An array preserves element order for parsing, semantic iteration, canonical writing, and equality. Two arrays are equal only when they contain equal elements at the same indexes.

All explicit null values are equal to one another regardless of source metadata, and distinct from every string, map, and array. Explicit null is never treated as absence or as empty text.

Keys are compared as exact strings. Duplicate keys within one map MUST be rejected, even if their values are equal. The same key MAY occur in different nested maps.

Source locations, key paths, comments, and original quoting are diagnostic or authoring metadata. They are not part of semantic equality.

## 4. Character encoding, lines, and whitespace

1. Files MUST be valid UTF-8. A UTF-8 BOM at the start MAY be accepted and ignored; implementations in this repository accept and ignore it. A BOM elsewhere is invalid and MUST be reported as `INVALID_CHARACTER`.
2. Line endings MAY be LF (`\n`) or CRLF (`\r\n`). A lone CR (`\r`) is invalid. The final line MAY omit its line terminator.
3. Spaces (`U+0020`) and horizontal tabs (`U+0009`) are indentation and horizontal separators. Outside heredoc content, **leading and trailing horizontal whitespace on a line is never significant**: a parser reads a line as if that whitespace had been removed. Indentation may therefore be any number of spaces and tabs in any order, and any amount of trailing whitespace may follow a complete entry, element, opener, closer, or null. An interior space stays data; a horizontal tab is a control character, so a bare value cannot hold one and MUST be quoted or written as a heredoc (§5.1). Whitespace inside a quoted string is always data (§5.2). A heredoc has exactly two exceptions: the closer's leading whitespace is not ignored, because it defines the indentation removed from every content line, and trailing whitespace on a content line is preserved (§5.3).
4. Blank lines and comment-only lines are ignored, including inside collections. Inside a heredoc they are content.
5. An entry, element, or close delimiter MUST terminate at EOL, followed only by optional horizontal whitespace. No two map members or array elements may occur on the same line.
6. **Separators are explicit.** A named map key MUST be followed by at least one horizontal space or tab and then `=`. The ordinary string operator `=` MUST be followed by at least one horizontal space or tab when its string fragment is nonempty. `key =`, `=`, and a trailing-whitespace-only suffix are the explicit empty-assignment exception. The special operators `=~`, `=<`, `={`, and `=[` are contiguous and MUST NOT be separated by horizontal whitespace. A heredoc delimiter token follows `=<` after zero or more horizontal spaces or tabs; canonical output separates them with exactly one space. A collection opener is complete at `{` or `[`, so no non-horizontal-whitespace character may follow it on its line. An assignment with horizontal whitespace after `=` is always a string, even if the resulting text starts with `{`, `[`, `~`, `<`, `#`, `=`, or any other character. Trailing horizontal whitespace is permitted after any complete opener, closer, or null.
7. The collection openers `={` and `=[` MUST end their lines apart from trailing horizontal whitespace; their contents begin on following lines. Their closers `}` and `]` MUST be on their own lines, apart from indentation and trailing horizontal whitespace. An empty block (`={` then `}` on separate lines, likewise `=[` and `]`) uses exactly the same syntax as a nonempty block and is canonical in that form. Any non-horizontal-whitespace character after a collection opener on its line is `TRAILING_TOKENS`, reported on the opener line at its first offending character: this includes the former adjacent empty spellings `={}` and `=[]`, spaced empties `={ }` and `=[ ]`, inline content `={ x = y }` and `=[ = x ]`, a comment, or any other text. The root map is implicit: a root line starting with `=` has an empty key and is `INVALID_KEY`.
8. A string spans physical lines only through a heredoc (§5.3). There is no continuation character.
9. **Line terminators and whitespace are exactly these characters.** Only LF and CRLF end a line. `U+000B` (vertical tab), `U+000C` (form feed), `U+0085` (next line), `U+2028` (line separator), and `U+2029` (paragraph separator) do not end a line: they are characters on the line, subject to the character rules of the construct that holds them. Only `U+0020` and `U+0009` are horizontal whitespace. `U+00A0`, `U+3000`, and every other Unicode space character are ordinary characters, never trimmed and never a separator. Lines are numbered from 1, and a CRLF counts as one line terminator. Many host functions for splitting lines or trimming whitespace use broader definitions (Appendix B), so an implementation MUST NOT rely on them.
10. **Document-level character rules.** Three rules apply to every character of the document, including comment lines, block-comment regions, and heredoc content:
    - malformed UTF-8, an encoded surrogate code point, or an unpaired surrogate in host-language text is `INVALID_UTF8`;
    - a CR that is not immediately followed by LF is `INVALID_LINE_ENDING`;
    - a `U+FEFF` that is not the first character of the document is `INVALID_CHARACTER`.

    Every other character rule is a **token-level** rule. These are the control-character rules of §5, the key alphabet of §6.2, and the heredoc delimiter alphabet of §5.3. Token-level rules apply to keys, values, and heredoc content, and never to the text of a comment. A line comment or a block-comment region may therefore hold any character that the document-level rules allow, including `U+0000` and other control characters. A document that breaks one of these rules is rejected before any other rule is applied, so a document-level fault is reported even when another fault is on an earlier line (§9.2).

## 5. Scalar values and heredocs

### 5.1 Bare strings

After the ordinary `=` introducer and at least one space or tab, an unquoted value is a string unless its first character is `"`. The number or kind of separator whitespace characters is not data; leading whitespace after the separator and trailing horizontal whitespace are trimmed, and interior whitespace is preserved. `key =` and array `=` (including trailing whitespace) denote the empty string.

Examples:

```riffle
home = ~/projects
url = https://example.org/a#fragment
password = abc=123
message = Hello: world
name = null
literalMap = {}
literalBrace = {
literalOperator = =< EOF
literalHash = # not a comment
blank =
```

> **A `#` after a value is data.** `name = prod # primary` is the string `prod # primary`. A comment occupies a whole line (§8.1).

No former structural prefix is reserved at the start of a nonempty bare string except `"`. A bare value after `= ` may begin with `@`, `{`, `[`, `}`, `]`, `#`, `/#`, `#/`, `/*`, `*/`, `~`, `<`, `=`, `:`, or any otherwise valid character. Interior quotation marks and backslashes are literal; there are no bare-string escapes. Quoting is needed to retain leading or trailing whitespace, to begin with `"`, for line feeds, or to use escaped control characters.

A bare string MUST NOT contain an unescaped ASCII control character (`U+0000`–`U+001F` or `U+007F`) or a literal `U+FEFF`. A horizontal tab is `U+0009` and therefore a control character for this rule: `k = a<TAB>b` is `INVALID_CHARACTER`; a value that holds a tab MUST be quoted (`k = "a\tb"`) or written as a heredoc. Heredoc content is the exception: a tab is legal there (§5.3).

An ordinary `=` without a following space or tab is not a valid string operator. `=foo`, `=+`, `==`, and `="text"` are `INVALID_VALUE`; the only contiguous operators after `=` are `=~`, `=<`, `={`, and `=[`. The former heredoc operator `=<<` is also `INVALID_VALUE`: after `=<`, a `<` is not a valid delimiter start, so `key =<< EOF` and an anonymous `=<< EOF` are rejected. A heredoc delimiter may follow `=<` immediately (`key =<EOF`) or after horizontal whitespace. `key = {`, `key = [`, `key = }`, `key = ]`, `key = =<< EOF`, `key = << EOF`, and `key = =[]` are literal strings. Closer lines are not values: a line whose first non-whitespace character is `}` or `]` closes a collection before entry parsing, and `k = }` has `=` first, so it is a string.

### 5.2 Quoted strings

A double-quoted string is allowed anywhere a string value is allowed. Its first character in the value fragment is `"`.

**Quoted values** (map values and array elements) are EOL-delimited. The opening delimiter is the first `"` of the nonempty value fragment after `= ` and the separating whitespace. The closing delimiter is the **last `"` on the physical line**, before optional trailing horizontal whitespace. Every `"` inside the two delimiters is literal data, whether written literally or as `\"`; both spellings decode to the same quote character. The closing delimiter is a delimiter even when the immediately preceding character is a backslash, so `x = "abc\"` has a closing quote but an unfinished interior escape and is `INVALID_ESCAPE`. To end a value with a literal quote, write `x = "abc\""` or `x = "abc""`. The one-character string `"` is written `x = """`; there is no triple-quote raw-block special case. A quoted value with no closing delimiter on its physical line is `UNTERMINATED_STRING`; escape validation applies only to the interior span. Anything after the closing delimiter other than horizontal whitespace is `TRAILING_TOKENS`, because a comment occupies a whole line (§8.1): `x = "a" # comment` is rejected rather than read as `a`. `x = ""` reads as the empty string and canonicalizes to `x =`.

Supported escapes are exactly `\"`, `\\`, `\n`, `\r`, `\t`, `\b`, `\f`, and `\uXXXX` (four ASCII hexadecimal digits, in either case: `0`–`9`, `a`–`f`, `A`–`F`). A `\uXXXX` escape denotes the code point with that value. An escape for a high surrogate MUST be immediately followed by an escape for a low surrogate; the pair denotes the corresponding supplementary code point. An isolated surrogate escape MUST be rejected with `INVALID_ESCAPE`, and so MUST `\u0000`. Invalid escape sequences and unclosed quotes MUST fail. Literal newlines, literal carriage returns, other unescaped control characters, and literal `U+FEFF` inside quoted strings are invalid; use `\uFEFF` for the last.

Examples:

```riffle
scopedPackage = "@scope/name"
literalBrace = "{"
literalComment = "# not a comment"
tripleQuote = """
schema.version = "Jane Doe"
```

### 5.3 Literal heredocs

A heredoc is a multiline string value. It has the same shape as collections and block comments: the opener ends a line and the closer is on its own line. Unlike legacy raw blocks, the delimiter is user-defined and case-sensitive; it carries no semantic meaning.

```riffle
certificate =< EOF
    -----BEGIN CERTIFICATE-----
    MIIBszCCAVmgAwIBAgIU...
    -----END CERTIFICATE-----
    EOF
content =< MARKDOWN
    # Introduction

    Arbitrary multiline text, including quotes, comments and code.
    MARKDOWN
adjacent =<EOF
    text
    EOF
spaced =<   END
    text
    END
literal-one = <html>
literal-two = << EOF
literal-three = =<< EOF
literal-four = =< EOF
```

In this example, `adjacent` and `spaced` are heredocs; the four `literal-...` lines are ordinary strings. A heredoc opener consumes exactly one `<` after `=`, so `=<<` leaves `<` as an invalid delimiter start.

1. **Opener and delimiter.** A named assignment or array element opens a heredoc with the contiguous operator `=<` followed by zero or more horizontal spaces or tabs and a single delimiter token matching `[A-Za-z_][A-Za-z0-9_]*`. The token is case-sensitive, uses ASCII letters, digits, and `_` only, and has no length cap beyond the implementation's resource policy. No quoting, hyphens, punctuation, shell redirection modes such as `<<-`, interpolation, escaping, or nested parser evaluation exist. A missing or invalid delimiter token, including a numeric initial character, quoted token, non-ASCII letter, or a contiguous invalid character (`A-B`, `A#`, `A.1`), is `INVALID_VALUE` on the opener line. A valid delimiter followed by horizontal whitespace and other non-horizontal-whitespace text is `TRAILING_TOKENS` on the opener line.
2. **Closer.** Scan forward to the first subsequent physical line that equals the delimiter exactly after trimming ASCII horizontal whitespace only. The closer is the token alone; no `=`, `<`, quotes, or comments. `EOF extra`, `EOF # note`, `eof`, and `EOF` surrounded by non-ASCII whitespace are data, not closers. A content line whose trimmed text matches the chosen delimiter cannot be included using that delimiter; choose a different one. Every finite sequence of representable content lines has a noncolliding identifier, so this is a user-controlled boundary rather than an escape limitation.
3. **Content is raw.** No escapes are processed. Backslashes, quotes, `#`, `//`, `/#`, `#/`, `{`, `[`, `@`, nested-looking heredoc operators, comment markers, and every other character are literal data. Lines inside a heredoc are never treated as comments, block-comment delimiters, entries, or closers of a collection. No nested heredoc recognition occurs while inside a heredoc.
4. **Indentation stripping.** Let `P` be the exact sequence of leading ASCII horizontal whitespace characters on the closer line. Each content line is processed as follows:
   - A line that is empty, or that holds only horizontal whitespace and is shorter than `P`, becomes the empty line.
   - Any other line MUST begin with exactly `P`, character for character, so tabs and spaces are not interchangeable. `P` is removed. A line that does not begin with `P` MUST be rejected with `INVALID_INDENTATION`, reported at that line.
5. **Trailing whitespace** on content lines is preserved, like every other character. A content line is therefore the one kind of line whose trailing whitespace is data (§4.3).
6. **Line joining.** Content lines are joined with LF, whatever the source line endings. There is no newline after the last content line. An opener immediately followed by a closer and a heredoc with one blank line both represent the empty string. A final empty content line represents a final LF: content `a` followed by an empty line yields `a\n`. `\n` written as two characters remains two characters. No delimiter metadata exists in semantic equality.
7. **Characters.** Horizontal tab (`U+0009`) is allowed literally in content. Other control characters (`U+0000`–`U+001F` except tab, and `U+007F`) and a literal `U+FEFF` are `INVALID_CHARACTER`. A lone CR is `INVALID_LINE_ENDING`.
8. **Unterminated.** End of document inside a heredoc is `UNTERMINATED_STRING`, reported at the opener. This outranks any content-level invalid-character or indentation fault.
9. **Nesting.** A heredoc does not count toward a host-configured nesting limit (§12).

Because the closer decides how content lines are read, a parser locates the closer first. An unterminated heredoc is therefore reported as `UNTERMINATED_STRING` even when its content has other faults, except a document-level fault (§4 item 10), which is reported before any line is read (§9.2). Content faults are then reported in line order, and within one line `INVALID_CHARACTER` takes precedence over `INVALID_INDENTATION`. This ordering governs faults inside the heredoc only: a fault in the entry that holds the opener is reported first, because the key is read before the value (§9). A duplicate key therefore precedes an unterminated heredoc written as its value (§10).

## 6. Map keys and assignments

### 6.1 Map form

A root document consists of zero or more map entries. A nested map is opened with `={` and closed with `}`. Every entry is a key followed by the required separating horizontal whitespace and a value starting with `=`:

```riffle
name = value
emptyMap ={
}
emptyList =[
]
server ={
    host = localhost
}
values =[
    = item
]
```

- `key = value` is a **string assignment**. The `=` is mandatory before every string, including a heredoc (`key =< EOF`). A string assignment has bare, quoted, empty (`key =`), and heredoc forms.
- `key ={` opens a map block and `key =[` opens an array block; their matching closers remain on separate lines, including for an empty or comment-only block. Every collection uses this same block syntax; `key ={}` and `key =[]` are rejected as `TRAILING_TOKENS`.
- `key = {` and `key = [` are literal strings containing `{` or `[`, because horizontal whitespace after the ordinary `=` introduces text. They are never collections.
- There are no colon or colon-free separator forms. `key : value`, `key {`, `key [`, and `key:value` are old syntax and fail with `MISSING_ENTRY_DELIMITER` when no `=` is present; a line containing a later `=` may instead fail `INVALID_KEY` under the first-`=` scan.
- At least one horizontal space or tab is required between the key and its `=` introducer. `key= value` and `key=~` are `MISSING_ENTRY_DELIMITER` after key validation and the duplicate check; `key = value` and `key<TAB>=<TAB>value` are valid. The introducer is the **first** `=` of the line's content (§9.2.1).

### 6.2 Keys

A key MUST match `[A-Za-z0-9_][A-Za-z0-9_.-]*`: ASCII letters, ASCII digits, `_`, `-` and `.`, where the first character is a letter, a digit, or `_`. Examples: `provider`, `chatgpt-oauth`, `1`, `schema.version`, `_private`, `v2`. This is the only key syntax: a key cannot be quoted or escaped. A line whose content begins with `"` is scanned like any other entry; when an `=` introducer is present, the quotes remain part of the key span and fail the alphabet. A failing key is reported as `INVALID_KEY` at the start of the key; a literal `U+FEFF` is `INVALID_CHARACTER` (§3.1).

- A key is followed by required horizontal whitespace and `=`. It holds no `U+0000`, no `U+FEFF`, no whitespace, no punctuation other than `-` and `.`, and no non-ASCII character.
- Keys are always strings. Thus `1 = value` has string key `"1"`.
- A dot in a key is a literal dot, not a path separator. `a.b = x` and `a ={ b = x }` (written multiline) are structurally different.
- Duplicate keys within the same map MUST be rejected, before the value or collection syntax of the later entry is examined. The same key may occur in different nested maps.
- Key insertion order MUST be preserved in the semantic map model.

## 7. Collections

### 7.1 Maps

A named map value is declared as `key ={`, with the block closed by `}` on its own line; a nested map entry uses the same entry forms as a root entry. An anonymous map as an array element is `={` on its own line closed by `}`. Empty and nonempty maps use exactly the same block syntax.

```riffle
empty ={
}
server ={
    host = localhost
    port = 8080
}
```

Any non-horizontal-whitespace character after `={` on its opener line is `TRAILING_TOKENS` at the first offending character: `key ={}`, `key ={ }`, and `key ={ a = b }` are all rejected that way. A standalone map can appear as an array element with `={` on its own line.

### 7.2 Arrays

A named array value is declared as `key =[`, with the block closed by `]` on its own line; an anonymous array as an array element is `=[` on its own line closed by `]`. It holds one value per line, including zero values. Empty and nonempty arrays use exactly the same block syntax. Every element starts with `=` after indentation; an element may be a string, explicit null, heredoc, or nested collection.

```riffle
values =[
    = hello
    = 123
    = true
    =~
    ={
        name = example
    }
    =[
        = one
        = two
    ]
]
```

**Array elements are contextual values, not named entries.** In an array context the parser never scans for a key; after indentation the line MUST begin `=` or be a closing line. A bare old element such as `foo` or `name = value` is `INVALID_VALUE`. After `=`, the same value classifier as a map value is applied:

```riffle
values =[
    = name : value
    = server {
    = items []
    = "{}"
    ={
    }
    =[
        = nested
    ]
]
```

The first four elements are the literal strings `name : value`, `server {`, `items []`, and `{}`; the block map and block array are actual collections. This contextual distinction is intentional.

### 7.3 Collection boundaries

Every opener MUST have a matching closer of the same kind. The parser MUST reject mismatched, missing, unexpected, and extra closing delimiters. Nesting is bounded only by available memory unless a host supplies the optional limit in §12.

## 8. Comments

Two comment forms are supported, and both occupy whole lines: **line comments**, marked with `#`, and **block comments**, which delimit a region of whole lines with `/#` and `#/`. `#` is the only line-comment marker, `//` is ordinary text, and a comment never appears after a value. `/* */` and `//` are not comment syntax.

### 8.1 Line comments

- A line comment occupies a whole line: a line whose first non-whitespace character is `#` is a comment, and every character on it is ignored. Only the document-level rules of §4 item 10 apply to its text.
- A `#` that is not the first non-whitespace character of a line is ordinary text. `name = prod # primary` is the string `prod # primary`, `url = https://example.org/a#fragment` keeps its fragment, `k = #x` is the string `#x`, and `path//segment` and `a // b` are bare strings. Values need no escaping because of this rule, so a comment cannot share a line with a value.
- Because some text after `= ` is data, an array element whose value is `#x` is written `= #x`; the first non-whitespace character of the line is `=`, not `#`.
- Text after a complete non-bare value is `TRAILING_TOKENS`: `k = "v" # note`, `k ={ # note`, and `k =~ # note` are rejected rather than read as a value with a comment. After an ordinary `k = ` string, `#` is part of the bare text: `k = v # note` is the string `v # note`.
- A line comment ends at the line ending: it does not open or close a block comment, and a `#` on a comment line is not a marker.

### 8.2 Block comments

A block comment is a region of whole lines. Its delimiters are lines, not tokens inside a line, so a block comment never forms part of a key, value, opener, or closer.

- A block comment **opens** on a line whose first non-whitespace characters are `/#`. Everything after those characters on that line is comment text.
- It **closes one level** on a line whose first non-whitespace characters are `#/` and whose remaining characters are only spaces or tabs. A line whose `#/` is followed by any other character is comment text; it does not close the comment.
- Block comments **nest**. Every opening line inside an open block comment opens another level and every closing line closes one; the region ends when the nesting level returns to zero. Each level requires its own closing line.
- Inside a block comment every line is ignored, including lines that look like entries, collection delimiters, line comments, heredoc delimiters, or invalid Riffle. Keys, values, elements, delimiters, quotes, and comment markers are not recognized there. A document is never rejected for text inside a region, except under the document-level rules of §4 item 10, which apply to every line.
- Inside a heredoc, `/#` and `#/` lines are content and do not open or close a comment (§5.3).
- Document text outside a block comment keeps its usual meaning. A `/#` or `#/` that is not on a line of its own is ordinary text: in `k = value /# note #/` the whole fragment after `= ` is the bare string `value /# note #/`. Inline block comments do not exist, and a block comment cannot follow a value.
- A block comment that is still open at the end of the document MUST be rejected with `UNCLOSED_COMMENT`, reported at the location of the outermost open `/#`.
- A leading `#/` line with no open block comment is an ordinary line comment, because `#` starts a line comment as the first character of a line.
- `/# #/` on one line opens a region and does not close it on the same line; a separate closing line is required.
- A string that begins with `/#` is ordinary text after `= ` and is written bare there (§11.2).

```riffle
# configuration
/#
disabled until the port allocation lands
handler ={
#
nested regions need their own closer
/#
inner = 1
#/
#/
url = https://example.com/a#frag
pattern = path//segment
slashes = a // b
name = hello # this is the value, not a comment
port = 8080
servers =[
    /#
    second
    #/ text after the closer keeps the region open
    #/
    = third
]
```

Important: `name = hello #world` has the string value `hello #world`, because a `#` after the start of a value is data (§8.1).

## 9. Formal line-oriented grammar

This grammar describes the syntactic structure of the physical lines that remain after the scanner of §9.1 has consumed comments. It is intentionally line-oriented rather than pretending the language is whitespace-delimited. `EOL` is LF, CRLF, or end-of-file, as appropriate. `HWS1` is one or more spaces/tabs and `HWS0` is zero or more. `ASCII_LETTER` is an ASCII letter, `ASCII_DIGIT` an ASCII digit, and `TAB` the horizontal tab. Additional lexical and semantic constraints in §§3–8 are normative.

```ebnf
Document      = MapBody ;
MapEntry      = Key, HWS1, ValueStart, EOL, AssociatedBody ;
ArrayElement  = ValueStart, EOL, AssociatedBody ;
ValueStart    = StringStart | NullStart | HeredocStart | MapStart | ArrayStart ;
StringStart   = "=", [ HWS1, StringFragment ] ;
NullStart     = "=~" ;
HeredocStart  = "=<", HWS0, Delimiter ;
MapStart      = "={" ;
ArrayStart    = "=[" ;
Key           = KeyStart, { KeyChar } ;
KeyStart      = ASCII_LETTER | ASCII_DIGIT | "_" ;
KeyChar       = KeyStart | "." | "-" ;
Delimiter     = ( ASCII_LETTER | "_" ), { ASCII_LETTER | ASCII_DIGIT | "_" } ;
HWS1          = ( " " | TAB ), HWS0 ;
HWS0          = { " " | TAB } ;
```

`AssociatedBody` is present for every collection opener and every heredoc opener and consumes matching physical lines including its closer, even when a collection has zero children. Ordinary string and null assignments have no associated body. Blank/comment lines are handled in normal mode and comments are not tokens in value grammar. Trailing horizontal whitespace is permitted independently of these productions; an empty assignment with trailing whitespace is empty, not an invalid empty fragment. `StringFragment` is bare or quoted under the exact line and Unicode rules revised above; its first character decides between a quoted value and bare text. The document root is an implicit map, not an explicit root assignment. `Key` is the key alphabet of §6.2; a quoted spelling is not a key syntax, so the `"` characters in a would-be quoted key are ordinary key characters that fail the alphabet. The scanner, context, and heredoc body rules below are normative.

### 9.1 Parser algorithm (normative behavior)

A conforming parser can be implemented as a single line scanner plus a stack. The scanner has three modes:

- **Normal:** the usual rules of this specification.
- **Block comment:** tracks nesting depth (§8.2). Every other line, including a heredoc opener, means nothing.
- **Heredoc:** every line is content until a line equals the exact delimiter (§5.3). `/#` and `#/` lines mean nothing.

A heredoc opener inside a block comment is commented-out text, and a `/#` line inside a heredoc is content. Block comments therefore cannot be removed in a separate pass before parsing.

1. Decode UTF-8 and check the whole document against the document-level rules of §4 item 10 (§9.2). Then split physical lines, removing the CR of CRLF, and track original line/column positions.
2. Start in normal mode with a root map context.
3. For each line in normal mode, skip blank and line-comment lines; a comment line is one whose first non-whitespace character is `#` (§8.1). On a line whose first non-whitespace characters are `/#`, enter block-comment mode until the nesting depth returns to zero; a document that ends first fails with `UNCLOSED_COMMENT`.
4. In a map context, locate the first `=` after the key, validate the key and check for a duplicate, and then require the separating horizontal whitespace. In an array context, do not scan for a key: the line must begin `=` or be a collection closer. Then invoke the same value classifier on the suffix beginning at `=`.
5. If the value is a heredoc opener, validate the delimiter, scan for the closer, read the body, and complete the entry or element. A document that ends first fails with `UNTERMINATED_STRING`.
6. If the value starts a collection block (`={` or `=[`), validate that its opener ends the line, insert its collection node at that position, and push its map/array context, whether the block is empty or will hold entries. Do not complete the parent entry a second time when closing the block.
7. On a standalone matching closer, pop the current context. Reject mismatched and root-level closers.
8. At EOF, require the stack to contain only the root map context.
9. Every character of a line must be consumed by its entry, element, closer, or comment. A key alphabet fault fails before its value is parsed, because step 4 reads the key first.

These steps describe the shape of a parser. §9.2 states the exact procedure that decides which fault a parser reports.

### 9.2 Line processing and fault order (normative)

A document can hold several faults at once. A parser MUST report the fault that the procedure below meets first, with the category it names and the line that §10 gives for that category. An implementation MAY use any internal design, such as decoding or splitting the whole document first, as long as it reports the same category and line as this procedure.

**Terms.**

- A **line** is the text of one physical line without its terminator (§4 items 2 and 9).
- The **content** of a line is the line with its leading and trailing horizontal whitespace removed.

**Document check.** Before any line is read, the whole document is checked against the document-level rules of §4 item 10 in three passes. Each pass looks for one kind of fault in the whole document, and the first pass that finds one reports the first such fault in the document:

1. `INVALID_UTF8`: a malformed UTF-8 sequence, an encoded surrogate code point, or an unpaired surrogate in host-language text.
2. `INVALID_LINE_ENDING`: a CR that is not immediately followed by LF.
3. `INVALID_CHARACTER`: a `U+FEFF` that is not the first character of the document.

A document-level fault is therefore reported before every other fault, wherever each one is: a document whose line 1 is `}` and whose line 2 holds malformed UTF-8 is `INVALID_UTF8` at line 2. Among document-level faults the pass decides, not the position: a stray `U+FEFF` on line 1 and malformed UTF-8 on line 3 is `INVALID_UTF8` at line 3. The passes match what a strict decoder, a line splitter, and a character search do when run in that order. The rest of this procedure never meets a document-level fault.

**Document start.** A `U+FEFF` that is the first character of the document is removed before line 1 is read. It changes no line number.

**Normal mode.** Each line is processed in order:

1. An empty content is a blank line and is skipped.
2. A content that starts with `#` is a line comment, including one that starts with `#/`. It is skipped.
3. A content that starts with `/#` opens a block comment. Enter block-comment mode at depth 1. This line is the outermost opener.
4. A content that starts with `}` or `]` is a **closer line**, in a map, an array, or at the root alike. A line whose content starts with one of these characters is never an entry or an element. In order:
   1. With no open collection, report `UNEXPECTED_CLOSER`.
   2. If the delimiter does not close the innermost open collection, report `MISMATCHED_CLOSER`.
   3. If the content holds anything after the delimiter, report `TRAILING_TOKENS`.
   4. Otherwise close the innermost collection. It becomes the value of the entry or element that opened it.
5. Any other content is an entry in a map context (the root or a nested map) and an element in an array context. An entry is a key and its `=` introducer (§9.2.1), with the value classifier applied to the suffix beginning at `=`. An element is the whole content, which must begin at its first character with `=`, classified by the same procedure (§9.2.2).

When the document ends in normal mode with a collection still open, report `UNCLOSED_COLLECTION`.

**Block-comment mode.** Each line is processed in order. If its content starts with `/#`, the depth increases by one. Otherwise, if its content is exactly `#/`, the depth decreases by one. When the depth reaches zero, normal mode resumes on the next line. When the document ends in this mode, report `UNCLOSED_COMMENT`.

#### 9.2.1 Keys and entry delimiters

In a **map context only**, an entry is scanned for its key and the first `=` introducer:

1. **Key and introducer.** The content is scanned to the **first** occurrence of `=`. If none exists, report `MISSING_ENTRY_DELIMITER`. The key span is everything before that `=`; the key is that span with trailing horizontal whitespace removed, and the separator is present when the span ends with horizontal whitespace. The first `=` wins; a line holding a later `=` after other text may fail `INVALID_KEY` under this scan. Keys are never quoted: a line beginning with `"` is scanned the same way, and the quotes remain part of the key span, which fails the alphabet.

After the `=` introducer has been located:

1. If the key text does not match the alphabet of §6.2, report `INVALID_KEY`. An empty key span fails this check, so `=`, `= text`, `={}`, and `=[]` at the root are `INVALID_KEY`.
2. If the current map already holds the key, report `DUPLICATE_KEY`. This check precedes the separator check and the value or collection syntax on that line, so a duplicate key followed by malformed syntax or an unterminated heredoc reports `DUPLICATE_KEY`.
3. If no horizontal space or tab separated the key from `=`, report `MISSING_ENTRY_DELIMITER`. This check follows key validation and the duplicate check, so `k= x` and `k=~` report `MISSING_ENTRY_DELIMITER`, while `a b= x` reports `INVALID_KEY`.

An absent `=` precedes key-alphabet and duplicate checks. Once found, `INVALID_KEY`, `DUPLICATE_KEY`, then the missing separator precede every fault in the value suffix.

In an **array context** the key scan is never used: after indentation the line must begin `=` or be a closing line. A bare old element such as `foo` or `name = value` is `INVALID_VALUE`.

These steps give the following results (each line considered individually at the root):

| Line | Result | Reason |
| --- | --- | --- |
| `k` | `MISSING_ENTRY_DELIMITER` | No `=` introducer |
| `k : value` or `k {` | `MISSING_ENTRY_DELIMITER` | Old syntax has no `=` |
| `k : value = x` | `INVALID_KEY` | First `=` scan gives key span `k : value` |
| `k value` | `MISSING_ENTRY_DELIMITER` | No `=` introducer |
| `k """` | `MISSING_ENTRY_DELIMITER` | No `=` introducer |
| `"k" text {` | `MISSING_ENTRY_DELIMITER` | No `=` introducer |
| `k= value` | `MISSING_ENTRY_DELIMITER` | Required separator before `=` is absent |
| `k=~` | `MISSING_ENTRY_DELIMITER` | Required separator before `=` is absent |
| `"k"= value` or `"k" = value` | `INVALID_KEY` | Quotes are not key syntax; the key span fails the alphabet |
| `a b = c` | `INVALID_KEY` | Key span is `a b` |
| `a b ={` | `INVALID_KEY` | Key span is `a b` |
| `"a b" =[]` | `INVALID_KEY` | Quotes are not key syntax; the key span fails the alphabet |
| `=` or `= text` or `={}` at root | `INVALID_KEY` | Empty key before `=` |
| `"" = x` | `INVALID_KEY` | Quotes are not key syntax; the key span fails the alphabet |
| `k =` or array `=` | valid | Empty string |
| `k = text` or array `= text` | valid | Bare string |
| `k = {` or `k = [a-z]+` | valid | String starting with brace or bracket after `= ` |
| `k =}` or `k =@x` | `INVALID_VALUE` | Nonempty suffix without separator after ordinary `=` |
| `k =~` or array `=~` | valid | Explicit null |
| `k =~ extra` or `k =~x` | `TRAILING_TOKENS` | Text after complete null |
| `k ={}` or `k =[]` | `TRAILING_TOKENS` | The opener is complete at `{`/`[`; the former inline closer is trailing on the opener line |
| `k ={ }` or `k =[ ]` | `TRAILING_TOKENS` | Whitespace then the former inline closer is trailing on the opener line |
| `k ={ x = y }` or `k =[ = x ]` | `TRAILING_TOKENS` | Inline content is trailing text on the opener line |
| `k ={} extra` or `k =[]x` | `TRAILING_TOKENS` | Text after the collection opener |
| `k = ` followed by EOF | valid | Empty string |
| `k ={` followed by EOF | `UNCLOSED_COLLECTION` | A closer is expected |

A key holding a tab or another control character is `INVALID_KEY`; a key holding `U+FEFF` is `INVALID_CHARACTER` under the document check.

#### 9.2.2 Shared value classification

After a map key or at the beginning of an array element, the parser invokes one classifier on the original suffix starting at `=`. Its branches are recognized by immediate characters, before trimming as data:

1. **Empty string.** `=` followed only by horizontal whitespace or end of line is the empty string. The value's location is immediately after the `=`.
2. **Ordinary string.** `=` followed by at least one horizontal space or tab and nonempty text is a string. Leading separator whitespace and trailing horizontal whitespace are stripped. If the first non-whitespace character is `"`, apply the quoted-value rule. Otherwise the remaining text is a bare string; control characters in it are `INVALID_CHARACTER`. Its location is the first character of the value fragment, including an opening quote.
3. **Null.** `=~` is explicit null, with no further non-whitespace characters on the line. Anything after `~` other than horizontal whitespace is `TRAILING_TOKENS`. Its location is the `=`.
4. **Heredoc.** `=<` is a heredoc opener, with a delimiter token per §5.3. Missing or invalid delimiter token characters are `INVALID_VALUE`; a valid token followed by horizontal whitespace and other text is `TRAILING_TOKENS`. Its location is the `=`.
5. **Collections.** `={` or `=[` opens a collection block whose contents follow on subsequent lines and whose matching `}` or `]` closer is on its own line. The opener is complete at the brace or bracket itself. Any character other than horizontal whitespace after it on the same line is `TRAILING_TOKENS` at the first such character. This covers the former inline spellings `={}`, `=[]`, `={ }`, `=[ ]`, `={ x = y }`, `=[ = x ]`, a comment, and any other text; there is no separate inline-collection category. The value's collection node has its location at the brace or bracket.
6. **Anything else.** Any other suffix, including `=foo`, `=+`, `==`, `="text"`, `=}`, `=]`, or `=~`-like malformed prefixes, is `INVALID_VALUE`. The former heredoc operator `=<<` is also rejected here: after `=<`, the next character `<` is not a valid delimiter start, so `=<<EOF` and an anonymous `=<< EOF` are `INVALID_VALUE`. Do not try another branch if the selected branch is malformed. In an array context a line that does not begin with `=` is `INVALID_VALUE` at the start of the content.

A quoted value's closing delimiter is the last `"` on the physical line, provided it is not the opening quote. If there is no closing delimiter, report `UNTERMINATED_STRING`. Otherwise decode the interior span from left to right, reporting the first `INVALID_ESCAPE` or `INVALID_CHARACTER`, then report `TRAILING_TOKENS` if anything but horizontal whitespace follows the closing quote.

A collection opener is evaluated only after all key checks of §9.2.1, and it begins at the brace or bracket itself. Opener-line syntax is validated before the depth check, so a malformed inline form never pushes a frame or consumes following lines. If a host-configured depth limit is set and the new collection block exceeds it, report `RESOURCE_LIMIT_EXCEEDED` at that opener.

#### 9.2.3 Heredocs

After a valid opener line, scan forward for the first subsequent physical line whose content, after trimming horizontal whitespace only, equals the chosen delimiter. The lines in between are not examined while the closer is found. If no such line exists, report `UNTERMINATED_STRING` at the opener, which outranks any content fault. Otherwise each content line is processed in order, and the first fault found is reported:

1. Report `INVALID_CHARACTER` for any control character other than a tab (§5.3 item 7).
2. Report `INVALID_INDENTATION` if the line does not start with the closer's indentation (§5.3 item 4).

Normal mode then resumes on the line after the closer.

## 10. Error contract

A parser MUST fail the whole document on invalid syntax. It MUST NOT silently ignore malformed lines, normalize invalid values into strings, or accept only a prefix of a line.

Every parse error MUST report a stable category from the table below, and a 1-based line and column. The **category** and the **line** are normative: for a given document, every conforming parser reports the same category (§9.2) and the same line (the table below). When a key or element is involved, the diagnostic SHOULD include its path. Column values MUST be deterministic for a given implementation and input, and SHOULD point at the first character of the offending token or the expected position. The column counting unit, the exact message wording, and the source-name format are implementation-specific. Diagnostic messages MUST NOT contain scalar values, because configuration files can hold secrets. They MAY name keys, paths, categories, expected forms, and locations.

The following categories, triggering conditions, and reported lines are normative:

| Category | Trigger | Reported line |
| --- | --- | --- |
| `INVALID_UTF8` | Malformed UTF-8, an encoded surrogate code point, or an unpaired surrogate in decoded text | The line holding the offending bytes or code unit |
| `INVALID_LINE_ENDING` | A carriage return not followed by a line feed | The line holding the CR |
| `INVALID_CHARACTER` | A control character where §5 forbids one, or a literal `U+FEFF` outside the document start | The line holding the character |
| `INVALID_ESCAPE` | An unsupported quoted-string escape, malformed `\uXXXX`, isolated surrogate escape, `\u0000`, or a `\` with nothing to escape | The line of the quoted string |
| `UNTERMINATED_STRING` | A quoted string has no closing quote on its line, or a heredoc has no closer | The line of the opening quote; for a heredoc, the line of its opener |
| `INVALID_INDENTATION` | A heredoc content line does not begin with the closer's indentation | The content line |
| `INVALID_KEY` | A map key is empty or holds a character outside the key alphabet of §6.2 | The entry line |
| `MISSING_ENTRY_DELIMITER` | A map entry lacks its `=` introducer, or there is no required space or tab between the key and the introducer | The entry line |
| `TRAILING_TOKENS` | Characters remain after a complete null, quoted value, collection opener, heredoc delimiter, or closer, other than horizontal whitespace | The line holding them |
| `INVALID_VALUE` | A value does not start with a valid introducer, a recognized operator is malformed (including the obsolete `=<<` form and a `=<` opener with no valid delimiter), an array line lacks `=`, or a nonempty string suffix lacks separator whitespace | The line of the value |
| `DUPLICATE_KEY` | The same key appears twice in one map | The line of the later key |
| `UNEXPECTED_CLOSER` | A closing delimiter has no open collection | The closer line |
| `MISMATCHED_CLOSER` | A closing delimiter does not match the open collection | The closer line |
| `UNCLOSED_COLLECTION` | The document ended inside a collection | The line of the opener of the **innermost** open collection |
| `UNCLOSED_COMMENT` | The document ended inside a block comment | The line of the **outermost** open `/#` |
| `RESOURCE_LIMIT_EXCEEDED` | A host-configured nesting limit in §12 was exceeded | The line of the opener of the first collection that exceeds the limit |

**Fault precedence.** §9.2 decides which fault is reported. These consequences of it are stated here because they are easy to get wrong:

1. **Document-level faults first.** The document check of §9.2 runs before any line is read, so a document-level fault (§4 item 10) anywhere in the document is reported before every other fault, even one on an earlier line: `a b = x<U+FEFF>` is `INVALID_CHARACTER`, not `INVALID_KEY`, and an unterminated heredoc whose content holds malformed UTF-8 is `INVALID_UTF8`. Among document-level faults, malformed UTF-8 precedes a lone CR, which precedes a stray `U+FEFF`, wherever each one is.
2. **Scan order, not reported line.** Every other fault is met in the order in which §9.2 processes lines. An unclosed collection, an unclosed block comment, and an unterminated heredoc are met only when the end of the document is reached, so any fault met earlier is reported instead, even if it is on a later line than the opener.
3. **Delimiter and key before value.** Within one entry the key and its `=` introducer are located first, then the key is validated, then a duplicate is checked, then the required key separator is checked, all before value or collection syntax. An absent `=` is `MISSING_ENTRY_DELIMITER` before key validation; once `=` is found, `INVALID_KEY`, `DUPLICATE_KEY`, and the missing-separator check precede any fault in that entry's value or collection, including a malformed operator or a heredoc with no closer.
4. **Quoted interior before trailing text.** Within one quoted value the interior span is validated before what follows the closing delimiter, so `INVALID_ESCAPE` or `INVALID_CHARACTER` is reported before `TRAILING_TOKENS`.
5. **Closer kind before trailing text.** On a closer line, `UNEXPECTED_CLOSER` and `MISMATCHED_CLOSER` precede `TRAILING_TOKENS`, so `} x` at the root is `UNEXPECTED_CLOSER`, and `} x` inside an array is `MISMATCHED_CLOSER`.
6. **Heredoc content.** An unterminated heredoc is reported before any token-level fault on its content lines. Within one content line, `INVALID_CHARACTER` precedes `INVALID_INDENTATION` (§5.3).

These rules fix only which category is reported. A parser still fails the whole document whenever any of them applies.

### 10.1 Path syntax

When a diagnostic names the value it is about, it uses an **absolute path**: a slash-delimited sequence of map-key segments and bracket-delimited array-index segments that addresses one value relative to a root. The syntax is normative, because conformance manifests and schema problems address values with it, and an implementation that reads values by path MUST accept exactly this syntax.

```ebnf
path     = "/" [ member { "/" member } ] ;
member   = key { index } ;
key      = keyStart { keyChar } ;
keyStart = ASCII-letter | digit | "_" ;
keyChar  = keyStart | "." | "-" ;
index    = "[" ( "0" | nonzero { digit } ) "]" ;
digit    = "0" | nonzero ;
nonzero  = "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" ;
```

| Path | Meaning |
| --- | --- |
| `/` | Root |
| `/server/host` | Nested map member |
| `/servers` | Array itself |
| `/servers[0]` | First element |
| `/servers[0]/host` | Member of the first element |
| `/matrix[0][1]` | Element of a nested array |
| `/schema.version` | Literal dotted key |
| `/settings/0` | Literal map key `0` |
| `/settings[0]` | Array index zero |
| `/a..b` | Literal key `a..b` |

- The root is `/`, in documents, diagnostics, and conformance fixtures alike. The empty string is not a path. Apart from `/`, a path MUST NOT end with `/` and MUST NOT contain `//`.
- A slash segment always selects a map key, and brackets always select a zero-based array element. The segment kind MUST NOT be inferred from the runtime value: `/servers/0` names the key `0` of the map `servers` and fails with `WRONG_KIND` when `servers` is an array, while `/servers[0]` names the first element of an array.
- Indexes may follow one another and may follow a key directly: `/matrix[0][1]` is one member with two indexes. An index is `[n]` in ASCII decimal with no sign, no leading zeros, and no whitespace; `[-1]`, `[+1]`, `[01]`, `[1.0]`, and `[ 0 ]` are not indexes.
- A dot is an ordinary key character, not a separator. `/schema.version` is the single key `schema.version`, and `/a..b` is the single key `a..b`.
- A key MUST match the key alphabet of §6.2 exactly: `[A-Za-z0-9_][A-Za-z0-9_.-]*`. A path therefore cannot express an empty key, a leading `.` or `-`, a slash, a bracket, a quote, whitespace, a percent sign, or a non-ASCII character. Standalone `.` and `..` are not keys.
- There is no trimming, case-folding, normalization, percent-decoding, URI or URL interpretation, query string, fragment, JSON Pointer escape, wildcard, or filter. `/server%20host`, `/server/host?x=1`, `/server/host#top`, and `/servers/*` are not paths.
- Address indexes are supported from `0` through `2147483647` inclusive. An index whose decimal value is larger MUST be reported as `OUT_OF_RANGE` (§13.3), without overflow or truncation, and not as `MISSING`. A representable index outside the actual array is `MISSING`.
- An implementation MUST validate the whole textual path, including every index range, before it reads any value. A malformed suffix is therefore reported even when an earlier segment is absent. When a path holds more than one fault, the leftmost fault decides the category: `/a[2147483648]/b[01]` is `OUT_OF_RANGE`, and `/a[01]/b[2147483648]` is `INVALID_PATH`. Within one index, the syntax is checked before the range: only an index that matches the index syntax can be `OUT_OF_RANGE`, so `/a[0999999999999]` (a leading zero) and `/a[99999999999` (no closing bracket) are `INVALID_PATH`.
- A path is relative to the value it is resolved against: `/` names that value, which need not be the root of the document it was parsed from.
- For an addressable path, parsing and rendering round-trip: the text of a path of §10.1 parses to the same segments, and rendering those segments produces the same text. Rendering is canonical: exactly one `/` before the first member and between members, and an index immediately after the member it indexes with no padding.

A key of a conforming document is always valid in a path, so a valid document address never needs quoting.

#### Diagnostic-only paths

The value model can also name a key that no conforming document could hold, because the direct object accessors of an implementation accept an arbitrary key. Such a segment is rendered **quoted** after the slash, using the escapes of §5.2, so a diagnostic can show what was asked for: `/"display name"`, `/"a/b"`, and `/"a[b]"`. Quoting is display syntax only; a quoted key segment is not an accepted path. An implementation MAY also hold a structured path that begins with an index, which has no textual address; rendering it as `/[0]` is likewise diagnostic-only and does not parse. These diagnostic forms preserve the existing direct-getter contract and do not widen the document key syntax of §6.2.

Errors raised while reading a value use the access categories and path rules of §13.3.

## 11. Canonical serialization

A canonical serializer MUST produce deterministic output satisfying this section. Implementations MAY offer other formatters that preserve comments or whitespace; those formatters are not canonical serializers.

### 11.1 Output bytes

Canonical output bytes MUST be:

- UTF-8 without a BOM.
- LF (`U+000A`) line endings, never CRLF or a lone CR.
- Indented with exactly four spaces (`U+0020`) per collection nesting level.
- A final LF after the last nonempty line; an empty document serializes to zero bytes.
- Free of comments, and of blank lines other than those inside a heredoc; neither is part of the value.

### 11.2 Value rendering

- A map entry emits the key plus exactly one ASCII space, then the value emitter. An array element emits only its indentation before the same value emitter. All value emitters write their own `=` introducer.
- An array emits one element per line in element order. A collection at nesting level `n` writes its entries or elements with `4n` spaces of indentation. The root map is level 0. Every map or array, including one with zero children, is written in block form: `={` or `=[` on the entry line (or alone as an array element), followed by its children (zero or more) one level deeper, and then a closer line with the indentation of the line that opened it. `={}` and `=[]` are never emitted.
- Every key is emitted as its exact text. The key alphabet of §6.2 is the only key syntax, so no key is quoted and a canonical document holds no quoted key.
- Every value kind has exactly one introducer spelling:

  | Value kind | Named entry | Array element |
  | --- | --- | --- |
  | Null | `key =~` | `=~` |
  | Empty string | `key =` | `=` |
  | Bare string | `key = text` | `= text` |
  | Quoted string | `key = "text"` | `= "text"` |
  | Heredoc | `key =< EOF` | `=< EOF` |
  | Map (including empty) | `key ={` | `={` |
  | Array (including empty) | `key =[` | `=[` |

- A string value is emitted in the first of these forms that applies:
  1. **Empty**, as `=` with no trailing separator space.
  2. **Bare**, as `= ` plus the exact string, when the string does not start with `"`, neither begins nor ends with a space or tab, holds no control character (`U+0000`–`U+001F` or `U+007F`) and no `U+FEFF`, and satisfies the Unicode rules of §3.1. No other prefix is reserved: strings beginning with `#`, `/#`, `@`, `{`, `[`, `}`, `]`, `~`, or `<` are emitted bare after `= ` in both map and array contexts.
  3. **Heredoc**, when the string contains at least one LF and meets the heredoc content eligibility of §5.3 (no CR, no `U+FEFF`, no control character other than tab and LF). The serializer selects the first noncolliding delimiter from `EOF`, `EOF1`, `EOF2`, ... in ascending integer order, comparing exact case-sensitive content lines trimmed only of ASCII horizontal whitespace. Delimiter collision is not a ground for falling back to quoted form. The serializer builds the conflicting-line set in one scan and selects without repeated full-text rescans or overflow. Output is `=< ` plus the identifier and LF, then content lines split on LF preserving trailing empty segments, then the delimiter. Each genuinely empty content line is emitted with no indentation; every other content line, including whitespace-only lines, is prefixed with the closer's indentation, which is four spaces deeper than the value opener. The delimiter line uses that same indentation. The serializer does not preserve authored delimiter spellings.
  4. **Single-line quoted**, as `= ` plus `"` + the escaped text + `"`. The escape table is:

     | Character | Written as |
     | --- | --- |
     | `\` | `\\` |
     | LF, CR, tab, `U+0008`, `U+000C` | `\n`, `\r`, `\t`, `\b`, `\f` |
     | Any other character in `U+0000`–`U+001F`, `U+007F`, or `U+FEFF` | `\u` followed by four **uppercase** hexadecimal digits |
     | `"` and every other character | Itself, unescaped |

     Interior `"` is emitted literally, because the closing delimiter is the last quote on the line. The one-character string `"` is emitted as `"""` after the separator (three consecutive quote characters), with no special escape. Non-ASCII characters, including `U+0085`, `U+2028`, and characters outside the Basic Multilingual Plane, are emitted literally. A multiline string containing CR or another character disallowed in heredoc content uses this escaped quoted form without data loss.
- Every literal `U+FEFF` in a string is emitted as `\uFEFF`; a key cannot hold one (§6.2).
- A serializer MUST reject a value tree that no conforming document can hold. This includes a key outside the alphabet of §6.2, and a string or key that holds `U+0000` or an unpaired surrogate. An implementation MAY instead make such a tree impossible to construct. Either way, it MUST NOT emit output for that tree.
- Canonical output MUST reparse to an equal semantic value tree, MUST be byte-idempotent, and MUST be identical in every conforming implementation. Serialization MUST NOT change kind, order, or text.
- The root is a map; a serializer MUST reject an array root rather than emit a document that cannot be reparsed.
- A serializer MUST accept any value tree that fits available memory. When a caller supplies a nesting limit, the serializer MUST reject a tree deeper than that limit, counting every explicit map or array block including empty blocks (§12).

## 12. Resource limits

Riffle 0.1.0 has no portable nesting limit. A parser and a canonical serializer MUST accept collections nested as deeply as available memory permits, and MUST traverse them without recursion that can exhaust the host stack.

A host MAY supply an optional maximum nesting depth. The limit counts **every explicit map or array block** between the implicit root map and a value, including empty blocks and blocks whose bodies hold only comments or blank lines. The implicit root map itself is depth zero; a string, null, heredoc, comment, or blank line does not increment collection depth. A document that exceeds a configured limit MUST be rejected with `RESOURCE_LIMIT_EXCEEDED`, and a serializer given the same limit MUST reject a deeper value tree. The same counting rule applies in depth helpers, native conversions, and schema/default-materialization paths wherever the configured depth contract applies. The way a host supplies and enforces that limit is outside the portable syntax contract.

A parser checks the limit at each collection opener (`={` or `=[` that ends its line), including an empty or comment-only block, and validates opener-line syntax before the depth check. A serializer counts and rejects the same blocks, including an in-memory empty collection, so parser and writer agree. With a limit of 1, a top-level empty map or array is allowed, while `a ={` + `b ={` + `}` + `}` and the same block with a comment-only body are rejected at line 2; a nested scalar or null at that depth is still valid. With a limit of 2, the nested empty block is valid. The error is reported at the opener of the first collection whose depth exceeds the limit (§10).

Implementations MAY impose additional documented limits on total input size, line length, string length, or output size. Such limits MUST NOT reject any fixture in the conformance suite or otherwise change the meaning of a conforming document. There is no mandatory document-size limit.

## 13. Value interpretation

A document holds strings, explicit null, maps, and arrays. A program reads a string as a number or boolean through an accessor. Every implementation that offers an interpretation below MUST accept exactly the listed forms and nothing else. Implementations MUST NOT delegate the decision to host-language number or boolean parsers, which commonly accept forms such as `1_000`, `+5`, `yes`, or `True`. Explicit null is not a string: string, numeric, and boolean interpretations and map/array conversions reject it with `WRONG_KIND`, not `INVALID_FORMAT`.

### 13.1 Accepted forms

| Interpretation | Accepted string | Range and semantics |
| --- | --- | --- |
| integer (64-bit) | `-?(0\|[1-9][0-9]*)` | Signed 64-bit: `[-9223372036854775808, 9223372036854775807]` |
| integer (32-bit) | `-?(0\|[1-9][0-9]*)` | Signed 32-bit: `[-2147483648, 2147483647]`; a narrowing of the 64-bit interpretation |
| decimal | `-?(0\|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?` | Exact base-10 (§13.2) |
| boolean | `true` or `false` | Lowercase only |

- The match is against the **whole** decoded string. There is no trimming, no leading `+`, no underscores, no hexadecimal, no leading zeros other than `0`, no `NaN` or `Infinity`, and no `.5` or `1.`.
- `-0` is accepted and denotes zero.
- A decimal accessor accepts integer-looking strings: `12` is a valid decimal. An integer accessor rejects decimal-looking strings: `12.0` is not an integer.
- These rules apply to every string, whether it was written bare, quoted, or as a heredoc. `port = 8080`, `port = "8080"`, and a one-line heredoc containing `8080` all read as the integer 8080. `port =~` is explicit null and reads as none of these interpretations.

### 13.2 Decimals

A decimal denotes a finite mathematical value

```
(-1)^sign * coefficient * 10^exponent
```

where `sign` is `0` or `1`, `coefficient` is a nonnegative base-10 integer, and `exponent` is a base-10 integer. A decimal is **not** a binary floating-point number; implementations MUST NOT convert through a binary floating-point type at any point.

Lexical scale is not part of the interpreted value: `1`, `1.0`, and `1.00` read as the same decimal. Decimal equality is mathematical equality, and zero has no sign.

The value is normalized as follows, using arbitrary-precision integer arithmetic for exponents:

1. Let `D` be the concatenation of the integer and fractional digits, `F` the number of fractional digits, and `X` the value of the optional exponent (zero when absent).
2. If every digit of `D` is zero, the value is zero: coefficient `0`, exponent `0`, positive sign, regardless of the written sign or exponent. Zero is always in range.
3. Otherwise remove leading and trailing zeros from `D` to form the coefficient. Let `t` be the number of trailing zeros removed. The normalized exponent is `E = X - F + t`.

The normalized exponent MUST lie in `[-2147483647, 2147483648]`. A string whose normalized exponent is outside that interval is `OUT_OF_RANGE`.

### 13.3 Access errors

Access errors use these stable categories. The categories are portable; how a host language reports them is an implementation detail.

| Category | Meaning |
| --- | --- |
| `MISSING` | A required key or index is absent |
| `WRONG_KIND` | A value of another kind was requested: for example a string was requested but the value is null, a map, or an array, or the reverse |
| `INVALID_FORMAT` | The string does not match the requested interpretation's grammar |
| `OUT_OF_RANGE` | The string matches the grammar but is outside the requested range, or a path index exceeds the supported address range |
| `INVALID_VALUE` | An application-defined conversion failed |
| `INVALID_PATH` | A path is not an addressable absolute path of §10.1 |

Reading a value by path applies each segment to the value before it. A key segment requires a map and an index segment requires an array; applying the wrong kind of segment is `WRONG_KIND`, not `MISSING`. Explicit null is present: reading it succeeds, an optional read returns a present null value rather than empty, an existence test is true, and traversing through null with a further key or index is `WRONG_KIND` at the obstructing path. A representable index outside the array is `MISSING`. A path index above `2147483647` is `OUT_OF_RANGE`, and a malformed path, a key outside the path alphabet, or a negative or otherwise unaddressable structured segment is `INVALID_PATH`. An implementation that offers an optional read or an existence test MUST suppress only `MISSING`; every other category is still reported. An implementation MUST offer a typed way to obtain explicit null and report `WRONG_KIND` for any other kind, alongside its string, map, and array accessors.

Access errors report the path of the value in the syntax of §10.1 and, when the value was parsed, its location; a value built in code rather than parsed has neither, and an implementation omits what it does not have. A missing member is reported at the path it would have had. When a value is read through a subtree, the reported path is the value's path in the parsed document, not the path supplied to that read; an implementation that has no such metadata reports the path relative to the value it read. Access diagnostics MUST NOT contain scalar values.

## 14. JSON interoperability boundaries

Riffle's value model maps to JSON objects, arrays, strings, and null. Riffle explicit null maps to JSON `null` and JSON `null` maps to explicit Riffle null; absence remains distinct from explicit null. JSON numbers and booleans have no distinct Riffle kind: an importer writes them as text that the matching interpretation (§13) accepts, and an exporter decides from application knowledge whether a string becomes a JSON number or boolean. Riffle implementations MUST document their mapping strategy if they provide JSON import or export. JSON object order can be retained when an ordered JSON representation is used, but JSON semantics do not require meaningful object-key order.

## 15. Conformance examples

### 15.1 Valid cases and expected meaning

```riffle
# blank string and literal strings
empty =
stringTrue = true
stringNull = null
stringTilde = ~
port = 8080
quotedPort = "8080"
literalAt = "@scope/name"

# key punctuation
# A quoted key is not valid: "dotted.key" = a=b is INVALID_KEY.
dotted.key = a=b
url = https://example.org/a#fragment
note = prod # primary

# explicit null and literal collections
nullable =~
emptyMap ={
}
emptyArray =[
]

# nested values and mixed array
complex ={
    items =[
        = text
        = 9000000000
        = 1.25
        =~
        ={
            enabled = false
        }
        =[
            = nested
        ]
    ]
}

# multiline heredoc
query =< EOF
    SELECT *
      FROM users
    EOF

# block comment region: whole lines are ignored until the matching `#/`
/#
disabled = 1
#/
```

Expected notable distinctions: `stringTrue` is the string `true`, which a boolean accessor reads as true; `stringNull` is the string `null`; `nullable` is explicit null, present and of kind null, distinct from `stringNull` and from an absent key; `empty` is `""`; `port` and `quotedPort` are equal strings; `dotted.key` is `a=b`; `note` is `prod # primary`; `query` is `SELECT *`, LF, `  FROM users`; `complex` has six array elements, the fourth of them explicit null; `disabled` is absent, because a block-comment region removes whole lines (§8.2).

### 15.2 Invalid cases (each snippet is a separate document)

In the inputs, `\n` separates lines. Each row gives the required category and the line it is reported at (§10).

| Input | Category | Line | Note |
| --- | --- | --- | --- |
| `x = 1 y : 2` | — | — | Valid: one entry whose value is the string `1 y : 2` |
| `x = prefix { x = y }` | — | — | Valid literal string; everything after `= ` is bare text unless it starts with `"` |
| `x = "{}"` | — | — | Valid quoted string |
| `x ={} y = 2` | `TRAILING_TOKENS` | 1 | The inline closer is trailing on the collection opener line |
| `x ={} # comment` | `TRAILING_TOKENS` | 1 | Inline text after the collection opener (§8.1) |
| `x = "a" # comment` | `TRAILING_TOKENS` | 1 | A comment cannot follow a complete quoted value |
| `x =~ # note` or `x =~x` | `TRAILING_TOKENS` | 1 | Text after complete null |
| `x =foo`, `x =+`, `x ==`, `x ="text"` | `INVALID_VALUE` | 1 | Missing separator after ordinary `=` |
| `x =}` or `x =]` | `INVALID_VALUE` | 1 | Missing separator space after ordinary `=` |
| `x ={ a = b }`, `x =[ = a ]` | `TRAILING_TOKENS` | 1 | Inline content is trailing text after the collection opener |
| `x ={ }` or `x =[ ]` | `TRAILING_TOKENS` | 1 | The inline closer after horizontal whitespace is trailing on the opener line |
| `x ={} extra` or `x =[]x` | `TRAILING_TOKENS` | 1 | Text after the collection opener |
| `x ={` then `}` | — | — | Valid empty map block |
| `x =[` then `]` | — | — | Valid empty array block |
| `x =[\n    ={}\n]` | `TRAILING_TOKENS` | 2 | Anonymous inline map element is rejected on its opener line |
| `x = =<< EOF`, `x = "=<< EOF"`, `x = << EOF` | — | — | Valid literal strings; old-operator text is ordinary data after `= ` and inside quotes |
| `x =< EOF\n    =<< EOF\n    EOF` | — | — | Valid heredoc; raw content keeps old-operator text literally |
| `x =<\n`, `x =< 1EOF`, `x =< "EOF"`, `x =< A-B`, `x =<-EOF` | `INVALID_VALUE` | 1 | Missing or invalid heredoc delimiter token |
| `x =<< EOF\n    body\n    EOF` | `INVALID_VALUE` | 1 | The former `=<<` operator is rejected; `<` is not a valid delimiter start after `=<`; write `=< EOF` |
| `x =[\n    =<< EOF\n]` | `INVALID_VALUE` | 2 | The former `=<<` operator is rejected in an array element too |
| `x =< EOF extra` or `x =< EOF # note` | `TRAILING_TOKENS` | 1 | Text after a valid delimiter token |
| `x =< EOF\n  text` | `UNTERMINATED_STRING` | 1 | Reported at the opener |
| `x =< EOF\ntext\n  EOF` | `INVALID_INDENTATION` | 2 | The content line lacks the closer's indentation |
| `x =< EOF\n  a\n  EOF<NBSP>` | `UNTERMINATED_STRING` | 1 | Only ASCII space and tab may surround a delimiter line |
| `x : {`, `x : [`, `x : {}`, `x : []`, `x {`, `x [` | `MISSING_ENTRY_DELIMITER` | 1 | Old syntax has no `=` introducer |
| `x : value = y` | `INVALID_KEY` | 1 | First `=` scan gives key span `x : value` |
| `x [\n  = 1\n}` | `MISMATCHED_CLOSER` | 3 | |
| `}` | `UNEXPECTED_CLOSER` | 1 | |
| `} x` | `UNEXPECTED_CLOSER` | 1 | The closer kind is checked before trailing text (§10) |
| `x =[\n  } x\n]` | `MISMATCHED_CLOSER` | 2 | A line that starts with `}` is a closer line, even in an array |
| `x ={\n  y =[\n` | `UNCLOSED_COLLECTION` | 2 | Reported at the innermost opener |
| `x ={` followed by EOF | `UNCLOSED_COLLECTION` | 1 | Reported at the opener |
| `x = a\nx = b` | `DUPLICATE_KEY` | 2 | |
| `x = first\nx ={` | `DUPLICATE_KEY` | 2 | Duplicate precedes the value or collection syntax |
| `@int 1 = a` | `INVALID_KEY` | 1 | |
| `foo bar` | `MISSING_ENTRY_DELIMITER` | 1 | The line has no `=` (§9.2.1) |
| `k`, `k value`, `k """` | `MISSING_ENTRY_DELIMITER` | 1 | No `=` introducer |
| `key= value`, `key=~` | `MISSING_ENTRY_DELIMITER` | 1 | Required separator before `=` is absent |
| `"key"= value` | `INVALID_KEY` | 1 | Quotes are not key syntax |
| `"k" text = c` | `INVALID_KEY` | 1 | The key span includes quotes and text |
| `a b = c`, `a b ={` | `INVALID_KEY` | 1 | The key span is `a b` (§9.2.1) |
| `"a b" =[]` | `INVALID_KEY` | 1 | Quotes are not key syntax; the key span fails the alphabet |
| `= text`, `={}` at the root | `INVALID_KEY` | 1 | Empty key before `=` |
| `=[]` at the root | `INVALID_KEY` | 1 | Empty key before `=` |
| `"display name" = a` | `INVALID_KEY` | 1 | Quotes are not key syntax; the key span fails the alphabet (§6.2) |
| `"" = a` | `INVALID_KEY` | 1 | Quotes are not key syntax; the key span fails the alphabet |
| `".hidden" = a` | `INVALID_KEY` | 1 | Quotes are not key syntax; the key span fails the alphabet |
| `a.b = x\n"a.b" = y` | `INVALID_KEY` | 2 | A quoted spelling is not a key; the key span includes quotes |
| `x = "abc` | `UNTERMINATED_STRING` | 1 | |
| `x = "bad\q"` | `INVALID_ESCAPE` | 1 | |
| `x = "\u0000"` | `INVALID_ESCAPE` | 1 | `U+0000` is banned from strings |
| `x ={\n y = z` | `UNCLOSED_COLLECTION` | 1 | |
| `/#\n x = y` | `UNCLOSED_COMMENT` | 1 | Text inside the region is never parsed |
| `/#\n/#\n#/` | `UNCLOSED_COMMENT` | 1 | Reported at the outermost opener |
| `x = a<TAB>b` | `INVALID_CHARACTER` | 1 | A tab is a control character; write `x = "a\tb"` (§5.1) |
| `x = "a\q" junk` | `INVALID_ESCAPE` | 1 | The interior span is validated before trailing text (§10) |
| `x = a\nx =@bad` | `DUPLICATE_KEY` | 2 | The key is read before the value (§10) |
| `# a<U+FEFF>b` | `INVALID_CHARACTER` | 1 | Document-level rules apply inside comments (§4 item 10) |
| `}\n<malformed UTF-8>` | `INVALID_UTF8` | 2 | Document-level faults precede every other fault (§9.2) |
| `a = x<U+FEFF>\nb = <malformed UTF-8>` | `INVALID_UTF8` | 2 | Malformed UTF-8 precedes a stray `U+FEFF`, wherever each is (§9.2) |
| `// comment` or `/* comment */` | `MISSING_ENTRY_DELIMITER` | 1 | `//` and `/* */` are not comment syntax |

### 15.3 Required test categories

Implementations SHOULD include table-driven tests covering UTF-8 and Unicode escapes; LF/CRLF/EOF; line and block comments and URL fragments; every value form: bare strings with every former reserved prefix, empty strings, quoted strings, explicit null, heredocs with user-defined delimiters and delimiter-collision selection, maps, and arrays; key/operator boundary rules including required separators and missing spaces after `=`; collection openers, empty and comment-only blocks, and rejection of every inline collection spelling; array elements that look like named entries remaining literal strings after `=`; key alphabet and unquoted key syntax; duplicate and delimiter precedence; all document preflight fault precedence; value locations; canonical bytes; semantic round trips and byte idempotence; explicit null presence, equality, access, and schema behavior; and resource-limit failures.

## 16. Non-goals for 0.1.0

The following are deliberately excluded:

- Map keys of kinds other than string.
- Implicit scalar inference, type markers, and conversion of explicit null into text.
- Multi-entry lines, comma-delimited arrays, semicolon terminators, and inline collections of any cardinality, including `={}` and `=[]`.
- Multiline strings other than heredocs, line continuations, heredoc interpolation or escaping, shell redirection modes, and nested heredoc recognition.
- Inline block comments: a block-comment region occupies whole lines and never appears inside a logical line (§8.2).
- Alternate line-comment markers such as `//` or C-style `/* */`, which are ordinary text, not comment syntax (§8.1).
- Inline or trailing comments of any kind: a comment occupies a whole line, so `k = v # note` gives the string `v # note` and `k = "v" # note` is rejected (§8.1).
- Dot-path assignment semantics, duplicate-key merging, substitution, includes, environment expansion, expressions, and conditionals.
- Interpretations beyond §13, such as dates, durations, or application-specific scalars. Applications define their own over strings.

These may be considered in future versions only through explicit changes to this specification.

## 17. Implementation acceptance criteria

A 0.1.0 implementation is conformant when it:

1. Correctly parses every valid example and rejects every invalid example above, with the listed category and line.
2. Uses one EOL-terminated map entry or array element per line, with the shared `=` value grammar and block collection closers on separate lines.
3. Preserves exact string text, explicit null kind and presence, map insertion order, and array order.
4. Accepts exactly the forms of §13 for every interpretation it offers, and reports the categories of §13.3.
5. Reports, for every invalid document, the category that §9.2 selects and the line that §10 gives for it; produces deterministic columns; and never includes scalar values in a diagnostic.
6. Implements literal heredocs exactly as specified in §5.3, and the three scanner modes and the line processing of §9.1 and §9.2.
7. Passes every case of the conformance suite in `conformance/`, which is part of this contract.
8. Can serialize any supported semantic value tree into the exact bytes of §11, rejects a tree that no document can hold, and parses its output into an equal tree.
9. Honors host-configured resource limits as described in §12.
10. Does not introduce undocumented extensions that change the meaning of conforming 0.1.0 input.

## Appendix A: Java mapping (non-normative)

This appendix describes one Java mapping of the language. It is informative and does not define Riffle.

| Riffle kind or interpretation | Java 17 type |
| --- | --- |
| `string` | `String` |
| `null` | `RiffleNull` (distinct from absent; converts to Java `null` only at the explicit native boundary) |
| `map` | immutable insertion-ordered `Map<String, RiffleValue>` |
| `array` | immutable ordered `List<RiffleValue>` |
| integer (32-bit) | `int`, through `asInt()` |
| integer (64-bit) | `long`, through `asLong()` |
| decimal | `BigDecimal`, through `asDecimal()`, normalized with `stripTrailingZeros()` |
| boolean | `boolean`, through `asBoolean()` |

Java columns count UTF-16 code units; other host languages may count Unicode code points or bytes. Parsing a `Path` uses a strict UTF-8 decoder and reports malformed input as `INVALID_UTF8`. Parsing a Java `String` rejects unpaired surrogates with the same category. Access errors are `RiffleAccessException`, whose `category()` returns a `RiffleAccessError` with the categories of §13.3. A path of §10.1 is a `RifflePath`: `RiffleValue.path()` and `RiffleAccessException.path()` return an `Optional<RifflePath>`, `RifflePath.parse(String)` reads an absolute path, and `RifflePath.toString()` renders it. `RiffleAccessor` reads a `RiffleObject` by either the text or the structured form of a path, with `get`, `find`, `exists`, and the same typed getters as the direct accessors. The schema types are documented in `SCHEMA_SPEC.md`, not here.

Java parse, write, validation, defaults, and Java-conversion overloads without options use
`RiffleOptions.DEFAULT`, which caps nesting at 100. Pass `RiffleOptions.maxDepth(n)` to change the
cap or `RiffleOptions.UNBOUNDED` to remove it. This is Java implementation policy, not a portable
language limit (§12).

The optional `RiffleJavaValues` adapter maps strings, explicit null, maps, and arrays to `String`, Java `null`, `Map<String, Object>`, and `List<Object>`. Map entries and list positions holding explicit null are retained. In the other direction it accepts `null` as explicit Riffle null, and also accepts `Integer`, `Long`, `BigDecimal`, and `Boolean`, which become text that the matching accessor accepts. A `BigDecimal` is rendered in plain notation up to 256 characters and in scientific notation beyond that. Scalar conversion of an explicit null may return Java `null`; the map-root overload still requires a non-null Java map. A Java map key must still be a non-null Riffle key.

## Appendix B: Informative host-language mappings (non-normative)

These mappings are examples for future implementations, not requirements of the language.

| Riffle kind or interpretation | Java | Go | Rust | Python | JavaScript / TypeScript | C++ |
| --- | --- | --- | --- | --- | --- | --- |
| `string` | `String` | `string` | `String` | `str` | `string` | `std::string` |
| `null` | `RiffleNull`/`null` | `nil` with presence flag | `Option<()>` | `Null` (not `None` as missing) | `null` | explicit null wrapper |
| `map` | ordered map | ordered slice of pairs | `IndexMap` or vec of pairs | `dict` preserving insertion order | `Map` | vector of pairs |
| `array` | ordered list | `[]T` | `Vec<T>` | `list` | `Array` | `std::vector<T>` |
| integer (32-bit) | `int` | `int32` | `i32` | `int` with range check | `number` | `std::int32_t` |
| integer (64-bit) | `long` | `int64` | `i64` | `int` with range check | `BigInt` | `std::int64_t` |
| decimal | `BigDecimal` | digit string plus exponent, or `math/big` | `bigdecimal` crate | `decimal.Decimal` | digit string plus exponent, or a decimal library | digit string plus exponent, or a decimal library |
| boolean | `boolean` | `bool` | `bool` | `bool` | `boolean` | `bool` |

Host-language notes:

- **Decimals:** a parser never does decimal arithmetic. A digit string plus an exponent is a sufficient internal representation, so a bignum library is optional.
- **Rust:** use an arbitrary-precision type such as `bigdecimal`. Fixed-precision crates such as `rust_decimal` (about 28 digits) cannot represent every valid decimal.
- **JavaScript and TypeScript:** 64-bit integers require `BigInt`, because `Number` loses precision above 2^53. A plain object reorders integer-like keys, so use `Map` for Riffle maps.
- **Go and C++:** built-in maps do not preserve insertion order. `std::map` sorts its keys, and `std::unordered_map` and Go's `map` have no defined order, so use an ordered slice or vector of pairs.
- **C:** `U+0000` is banned from strings and keys, so NUL-terminated UTF-8 strings are safe.
- **Python and JavaScript:** their strings can contain lone surrogates, so writers MUST reject them.
- **Line splitting and trimming:** §4 items 3 and 9 define lines and whitespace narrowly, and general-purpose host functions do not match them:
  - Python `str.splitlines()` also splits at a lone CR, `\v`, `\f`, `\x1c`–`\x1e`, `\x85`, `U+2028`, and `U+2029`. `str.strip()` with no argument, `str.split()`, and `str.isspace()` treat every Unicode space as whitespace.
  - JavaScript `String.prototype.trim()` and the regular-expression class `\s` include `U+00A0`, `U+FEFF`, `U+2028`, and the other Unicode spaces. A pattern `.` excludes `U+2028` and `U+2029` unless the `s` flag is used, and `^` and `$` match at those characters under the `m` flag.
  - Java `String.strip()` and `Character.isWhitespace()` use Unicode whitespace. `String.trim()` removes every character up to `U+0020`, including control characters, which would hide an `INVALID_CHARACTER`. `String.lines()` and `BufferedReader.readLine()` treat a lone CR as a line end, which would hide an `INVALID_LINE_ENDING`.
  - Go `strings.TrimSpace()`, `strings.Fields()`, and `unicode.IsSpace()` use Unicode whitespace, and `bufio.Scanner` with `ScanLines` drops a CR before LF but keeps a lone CR inside a line.
  - Rust `str::trim()` uses Unicode whitespace. `str::lines()` splits at LF and CRLF but keeps a lone CR inside a line, which must still be reported.

  Split only at LF, remove one CR that immediately precedes the LF, report any other CR, and trim only `U+0020` and `U+0009`.
- **Decoding:** a lenient decoder replaces malformed UTF-8 with `U+FFFD`, which would turn `INVALID_UTF8` into an ordinary character. Use a strict decoder that reports where the first malformed sequence is, so the document check of §9.2 can report its line.

> **Guidance for an AI implementer:** Implement a three-mode line scanner, the string, explicit null, map, and array value model, literal heredocs, a parser, a serializer, the interpretations of §13, and focused tests from this specification. Do not delegate §13 to host-language parsers, and do not improvise extra syntax. When a corner case is not specified, prefer a clear parse error and a regression test over permissive guessing.
