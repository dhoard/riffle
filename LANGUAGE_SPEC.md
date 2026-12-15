# Riffle Language Specification

**Version:** 0.1.0
**Status:** Normative language specification
**Applies to:** All Riffle 0.1.0 implementations, independent of host language
**Reference implementation:** Java 17 (see the non-normative [Appendix A](#appendix-a-reference-java-mapping-non-normative))

## 1. Scope and terminology

Riffle is a small, deterministic, **end-of-line (EOL)-terminated** configuration language. It is a configuration format, not a programming language or a data interchange protocol.

Riffle follows one principle: **the text the author writes is exactly the text the program receives.** Riffle does not guess types and does not require type markers. The program reading a value decides how to interpret it, through accessors whose accepted syntax this specification defines exactly (§13).

The normative terms **MUST**, **MUST NOT**, **SHOULD**, and **MAY** have their usual requirements meanings. This document defines Riffle 0.1.0. An implementation MUST NOT invent additional syntax or silent coercion.

Normative sections describe observable input, semantic values, canonical output, errors, and limits. Host-language type names appear only in non-normative appendices and in the implementation guide, never as part of the language definition.

Schema validation is specified separately by [`SCHEMA_SPEC.md`](SCHEMA_SPEC.md), the Riffle Schema Specification. A conforming language implementation need not offer it; an implementation that does offer schema validation MUST conform to that specification as well.

Core properties:

- The document root is an **implicit, insertion-ordered map** of string keys to values.
- A map member is either a named string assignment `key : value` or a named collection declaration `key {`, `key [`, `key {}`, or `key []`; each member occupies **one logical line**, except that a collection or raw block value spans its own block of subsequent lines.
- An array contains one element per logical line, except that a collection or raw block element spans its own block. An array element is a value, not a named entry.
- `{` and `}` delimit maps; `[` and `]` delimit arrays; indentation and trailing horizontal whitespace have no syntactic significance outside raw blocks (§4).
- No commas or semicolons delimit entries. A **newline**, not whitespace alone, terminates each entry.
- `#` starts a line comment as the first non-whitespace character of a line; `//` is ordinary text. A line holding `/#` and a line holding `#/` delimit a nestable block comment region. Comments occupy whole lines and are never part of a value (§8).
- Every scalar is a **string**. A bare value runs to the end of its line with no escaping. `"""` opens a multiline raw block (§5.3).
- Keys are always strings.
- The format does not perform variable expansion, environment substitution, includes, computation, merging, or coercion.

## 2. Canonical example

```riffle
schemaVersion : 1
provider : chatgpt
model : gpt-6-sol
transport : chatgpt-oauth
capabilities {
    tools : true
    streaming : true
    contextWindow : 272000
    maxOutputTokens : 128000
    reasoning [
        none
        low
        medium
        high
        xhigh
        max
    ]
    defaultReasoning : high
    tokenizer : heuristic
    replayRequirements [
        chatgpt-oauth
    ]
}
options {
    chatgpt-oauth {}
}
```

Blank lines are allowed and ignored; the canonical rendering omits them.

## 3. Value model

The value model contains exactly these three kinds:

| Kind | Syntax | Portable semantics |
| --- | --- | --- |
| `string` | `text`, `"text"`, or a raw block | A finite sequence of Unicode scalar values other than `U+0000` (§3.1) |
| `map` | `{ ... }`, declared as `key { ... }`, `key {}`, `{}`, or an anonymous `{ ... }` element | An ordered map from strings to values |
| `array` | `[ ... ]`, declared as `key [ ... ]`, `key []`, `[]`, or an anonymous `[ ... ]` element | An ordered sequence of values |

There is **no type inference**. `123`, `true`, `null`, and `~` are strings. A program that wants the number 123 or the boolean true asks for that interpretation (§13). An absent key is the only way to express "no value".

### 3.1 Strings and Unicode

A string is a sequence of Unicode scalar values: Unicode code points excluding the surrogate range `U+D800`–`U+DFFF`. `U+0000` MUST NOT occur in a string or key, so implementations can use NUL-terminated strings safely. Equality is exact code-point sequence equality: `1.0` and `1.00` are different strings, and compare equal only after a program interprets them as decimals. Implementations MUST NOT apply Unicode normalization, case folding, locale-specific transformations, or replacement of unrecognized characters when comparing strings.

Literal input MUST be UTF-8 (§4). Text containing an encoded surrogate code point or an unpaired surrogate in a host-language string is not a valid Riffle string and MUST be rejected with `INVALID_UTF8`.

`U+FEFF` is a Unicode scalar value and MAY occur inside a string. A literal `U+FEFF` is legal only as the first character of a document, where it is a byte-order mark (BOM) and is ignored. Anywhere else a literal `U+FEFF` is `INVALID_CHARACTER`; inside a string it MUST be written as the escape `\uFEFF`. A key can hold no `U+FEFF` in any spelling, because it is outside the key alphabet (§6.2). The canonical serializer always escapes `U+FEFF` inside values (§11.2).

### 3.2 Maps and arrays

A map preserves insertion order for parsing, semantic iteration, and canonical writing. Two maps are equal when they contain the same keys mapped to equal values; map entry order does not affect equality. This means two maps with equal entries in different orders parse to unequal iteration sequences but equal values.

An array preserves element order for parsing, semantic iteration, canonical writing, and equality. Two arrays are equal only when they contain equal elements at the same indexes.

Keys are compared as exact strings. Duplicate keys within one map MUST be rejected, even if their values are equal. The same key MAY occur in different nested maps.

Source locations, key paths, comments, and original quoting are diagnostic or authoring metadata. They are not part of semantic equality.

## 4. Character encoding, lines, and whitespace

1. Files MUST be valid UTF-8. A UTF-8 BOM at the start MAY be accepted and ignored; the reference implementation accepts and ignores it. A BOM elsewhere is invalid and MUST be reported as `INVALID_CHARACTER`.
2. Line endings MAY be LF (`\n`) or CRLF (`\r\n`). A lone CR (`\r`) is invalid. The final line MAY omit its line terminator.
3. Spaces (`U+0020`) and horizontal tabs (`U+0009`) are indentation and horizontal separators. Outside a raw block, **leading and trailing horizontal whitespace on a line is never significant**: a parser reads a line as if that whitespace had been removed. Indentation may therefore be any number of spaces and tabs in any order, and any amount of trailing whitespace may follow a complete entry, element, opener, closer, or comment delimiter. Whitespace between a key and its entry delimiter (`:`, `{`, or `[`) is a separator and is likewise insignificant (§6.1, §9). An interior space stays data; a horizontal tab is a control character, so a bare value cannot hold one and MUST be quoted or written as a raw block (§5.1). Whitespace inside a quoted string is always data (§5.2). A raw block has exactly two exceptions: the closer's leading whitespace is not ignored, because it defines the indentation removed from every content line, and trailing whitespace on a content line is preserved (§5.3).
4. Blank lines and comment-only lines are ignored, including inside collections. Inside a raw block they are content.
5. An entry, element, or close delimiter MUST terminate at EOL, followed only by optional horizontal whitespace. No two map members or array elements may occur on the same line.
6. A `{` or `[` opening block MUST be the last syntactic token on its line. Its contents begin on following lines. In a map, a named collection is declared directly after its key, without a colon: `key {`, `key [`, `key {}`, or `key []`. An array element is an anonymous collection value, never a named entry. An empty collection MAY be written inline as `{}` or `[]`, or as an empty block (`{` then `}` on separate lines, likewise `[` and `]`); the canonical serializer writes the inline form (§11). Interior whitespace inside an inline empty collection (`{ }`, `[ ]`) is invalid.
7. A nonempty block's `}` or `]` MUST be on its own line, apart from indentation and trailing whitespace. An implementation SHOULD report a collection declaration or array element that starts with `{` or `[` and is neither an opener nor an empty collection with a diagnostic that first suggests quoting the value, then names the block form. An empty collection written with interior whitespace is likewise invalid; the diagnostic SHOULD name `{}` or `[]` rather than describe the collection as nonempty. A colon before a collection (`key : {`, `key : [`, `key : {}`, `key : []`) is `INVALID_VALUE`: the declaration omits the colon, and a literal string starting with a brace or bracket must be quoted (§9.2.1).
8. A string spans physical lines only through a raw block (§5.3). There is no continuation character.
9. **Line terminators and whitespace are exactly these characters.** Only LF and CRLF end a line. `U+000B` (vertical tab), `U+000C` (form feed), `U+0085` (next line), `U+2028` (line separator), and `U+2029` (paragraph separator) do not end a line: they are characters on the line, subject to the character rules of the construct that holds them. Only `U+0020` and `U+0009` are horizontal whitespace. `U+00A0`, `U+3000`, and every other Unicode space character are ordinary characters, never trimmed and never a separator. Lines are numbered from 1, and a CRLF counts as one line terminator. Many host functions for splitting lines or trimming whitespace use broader definitions (Appendix B), so an implementation MUST NOT rely on them.
10. **Document-level character rules.** Three rules apply to every character of the document, including comment lines, block-comment regions, and raw-block content:
    - malformed UTF-8, an encoded surrogate code point, or an unpaired surrogate in host-language text is `INVALID_UTF8`;
    - a CR that is not immediately followed by LF is `INVALID_LINE_ENDING`;
    - a `U+FEFF` that is not the first character of the document is `INVALID_CHARACTER`.

    Every other character rule is a **token-level** rule. These are the control-character rules of §5, the key alphabet of §6.2, and the reserved first characters of §5.1. Token-level rules apply to keys, values, and raw-block content, and never to the text of a comment. A line comment or a block-comment region may therefore hold any character that the document-level rules allow, including `U+0000` and other control characters. A document that breaks one of these rules is rejected before any other rule is applied, so a document-level fault is reported even when another fault is on an earlier line (§9.2).

## 5. Scalar values

### 5.1 Bare strings

Unless the value begins with a reserved character, an unquoted value is a string. Leading and trailing horizontal whitespace are trimmed; interior whitespace is preserved. `key :` (including trailing spaces) denotes the empty string.

Examples:

```riffle
home : ~/projects
url : https://example.org/a#fragment
password : abc=123
message : Hello: world
name : null
blank :
```

> **A `#` after a value is data.** `name : prod # primary` is the string `prod # primary`. This is the deliberate cost of values that need no escaping: everything after the colon, to the end of the line, belongs to the value. Put a comment on its own line.

The first non-whitespace character of a **bare value or array element** MUST NOT be `@`, `{`, `[`, `}`, `]`, or `"` (these characters are syntactically reserved at that position). Quote strings that begin with them: `pkg : "@scope/name"`. These characters MAY appear later within a bare string. `@` is reserved for possible future markers; a bare value that starts with it MUST be rejected with `INVALID_VALUE`, and the diagnostic SHOULD tell the author to quote the value. A `#` after the first character is data: comments occupy whole lines (§8.1). A bare value consisting of `}` or `]` is always a closing delimiter when it appears alone on a collection line.

A bare string MUST NOT contain an unescaped ASCII control character (`U+0000`–`U+001F` or `U+007F`) or a literal `U+FEFF`. Backslashes in bare strings are ordinary literal characters; there are no bare-string escapes. Quoting is the escape hatch.

A horizontal tab is `U+0009` and therefore a control character for this rule: `k : a<TAB>b` is `INVALID_CHARACTER`, and a value that holds a tab MUST be quoted (`k : "a\tb"`) or written as a raw block. A space (`U+0020`) is not a control character, so interior spaces stay data in a bare value (§4.3). Raw-block content is the exception: a tab is legal there (§5.3). A named collection is declared without a colon (`k {`), so a string assignment whose fragment starts with `{` or `[` is `INVALID_VALUE` rather than a collection or a bare string (§9.2.1).

### 5.2 Quoted strings

A double-quoted string is allowed anywhere a string value or key is allowed. Its first and last non-whitespace syntactic characters are `"`. It MUST have no trailing characters other than whitespace.

A value fragment that is exactly `"""` after trimming horizontal whitespace is always a raw-block opener (§5.3). Any other fragment starting with `"` follows the rules of this section, so `x : """abc"""` is the single-line quoted value `""abc""`.

**Quoted values** (map values and array elements) are EOL-delimited. The opening delimiter is the first `"` of the value fragment. The closing delimiter is the **last `"` of that fragment**, before optional trailing horizontal whitespace. Every `"` inside the two delimiters is literal data, whether written literally or as `\"`; both spellings decode to the same quote character. The closing delimiter is a delimiter even when the immediately preceding character is a backslash, so `x : "abc\"` has a closing quote but an unfinished interior escape and is `INVALID_ESCAPE`. To end a value with a literal quote, write `x : "abc\""` or `x : "abc""`. A quoted value with no closing delimiter on its physical line is `UNTERMINATED_STRING`; escape validation applies only to the interior span. Anything after the closing delimiter other than horizontal whitespace is `TRAILING_TOKENS`, because a comment occupies a whole line (§8.1): `x : "a" # comment` is rejected rather than read as `a`.

**Quoted keys are different in their delimiter.** A key terminates at its entry delimiter (`:`, `{`, or `[`) rather than EOL, so its closing delimiter is the first unescaped `"`; interior literal quotes in a key MUST be written `\"`. Quoting is spelling, not permission: the decoded text MUST still satisfy the key alphabet of §6.2, so a key written with `\"` inside it always names an invalid key.

Supported escapes are exactly `\"`, `\\`, `\n`, `\r`, `\t`, `\b`, `\f`, and `\uXXXX` (four ASCII hexadecimal digits, in either case: `0`–`9`, `a`–`f`, `A`–`F`). A `\uXXXX` escape denotes the code point with that value. An escape for a high surrogate MUST be immediately followed by an escape for a low surrogate; the pair denotes the corresponding supplementary code point. An isolated surrogate escape MUST be rejected with `INVALID_ESCAPE`, and so MUST `\u0000`. Invalid escape sequences and unclosed quotes MUST fail. Literal newlines, literal carriage returns, other unescaped control characters, and literal `U+FEFF` inside quoted strings are invalid; use `\uFEFF` for the last.

Examples:

```riffle
scopedPackage : "@scope/name"
literalBrace : "{"
literalComment : "# not a comment"
"schema.version" : "Jane Doe"
```

### 5.3 Multiline raw blocks

A raw block is a multiline string value. It has the same shape as collections and block comments: the opener ends a line and the closer is on its own line.

```riffle
certificate : """
    -----BEGIN CERTIFICATE-----
    MIIBszCCAVmgAwIBAgIU...
    -----END CERTIFICATE-----
    """
query : """
    SELECT * FROM users
    WHERE name LIKE '%\_admin'
    """
```

1. **Opener.** A named string assignment (`key : """`) or an array element whose entire value fragment, after trimming horizontal whitespace, is exactly `"""`. Raw blocks are allowed only for string values and array elements, never for keys or collection declarations.
2. **Closer.** The first subsequent physical line whose content, after trimming leading and trailing horizontal whitespace, is exactly `"""`. The content cannot contain such a line, and there is no escape for it. Only space and tab are horizontal whitespace (§4.3), so a delimiter surrounded by any other character is content, not a closer: a `"""` followed or preceded by another Unicode space such as `U+00A0`, `U+2028`, or `U+3000`, or by a control character such as `U+000B`, does not close the block. A document whose only delimiter-like line is such a line is `UNTERMINATED_STRING`.
3. **Content is raw.** No escapes are processed. Backslashes, quotes, `#`, `//`, `/#`, `#/`, `{`, `[`, `@`, and every other character are literal data. Lines inside a raw block are never treated as comments, block-comment delimiters, entries, or closers of a collection.
4. **Indentation stripping.** Let `P` be the exact sequence of leading horizontal whitespace characters on the closer line. Each content line is processed as follows:
   - A line that is empty, or that holds only horizontal whitespace and is shorter than `P`, becomes the empty line.
   - Any other line MUST begin with exactly `P`, character for character, so tabs and spaces are not interchangeable. `P` is removed. A line that does not begin with `P` MUST be rejected with `INVALID_INDENTATION`, reported at that line.
5. **Trailing whitespace** on content lines is preserved, like every other character. A content line is therefore the one kind of line whose trailing whitespace is data (§4.3).
6. **Line joining.** Content lines are joined with LF, whatever the source line endings. There is no newline after the last content line. An opener immediately followed by a closer is the empty string. To end the value with a newline, leave an empty last content line.
7. **Characters.** Horizontal tab (`U+0009`) is allowed literally in content. Other control characters (`U+0000`–`U+001F` except tab, and `U+007F`) and a literal `U+FEFF` are `INVALID_CHARACTER`. A lone CR is `INVALID_LINE_ENDING`.
8. **Unterminated.** End of document inside a raw block is `UNTERMINATED_STRING`, reported at the opener.
9. **Nesting.** A raw block does not count toward a host-configured nesting limit (§12).

Because the closer decides how content lines are read, a parser locates the closer first. An unterminated block is therefore reported as `UNTERMINATED_STRING` even when its content has other faults, except a document-level fault (§4 item 10), which is reported before any line is read (§9.2). Content faults are then reported in line order, and within one line `INVALID_CHARACTER` takes precedence over `INVALID_INDENTATION`. This ordering governs faults inside the block only: a fault in the entry that holds the opener is reported first, because the key is read before the value (§9). A duplicate key therefore precedes an unterminated block written as its value (§10).

## 6. Map keys and assignments

### 6.1 Map form

A root document consists of zero or more map entries. A nested map is opened with `{` and closed with `}`. Every entry is exactly one of these named forms:

```riffle
name : value
emptyMap {}
emptyList []
server {
    host : localhost
}
values [
    item
]
```

- `key : value` is exclusively a **string assignment**. The colon is mandatory before every named string, including a raw block (`key : """`). A string assignment has its existing bare, quoted, empty (`key :`), and raw multiline forms, and its value runs to end of line (or the raw block body).
- `key {` opens a map block and `key [` opens an array block; their matching closers remain on separate lines. `key {}` and `key []` are inline empty collections. Empty block forms (`key {` then `}` on separate lines, likewise `[` and `]`) remain valid and normalize to the inline empty forms.
- A colon is **prohibited** before a collection. `key : {`, `key : [`, `key : {}`, `key : []`, and any other value whose first non-whitespace character after the colon is `{` or `[` are `INVALID_VALUE`. They are never silently treated as strings.
- There is no colon-free string form: `key value`, `key "value"`, and `key """` are `MISSING_ENTRY_DELIMITER`.
- Whitespace between the key and its entry delimiter is optional. `key:value`, `key : value`, and `key: value` are equivalent; `server{`, `server {`, and `server<TAB>{` are equivalent; `items[]` and `"items" []` are valid. `=` has no separator meaning.
- The entry delimiter is the **first** `:`, `{`, or `[` of a bare key's content (§9.2.1), so a delimiter followed by more text is parsed from that delimiter; additional `:` characters in an unquoted string value after the colon are ordinary string characters.

### 6.2 Keys

A key MUST match `[A-Za-z0-9_][A-Za-z0-9_.-]*`: ASCII letters, ASCII digits, `_`, `-` and `.`, where the first character is a letter, a digit, or `_`. Examples: `provider`, `chatgpt-oauth`, `1`, `schema.version`, `_private`, `v2`. This is the only key alphabet: a string that fails it is not a key in any spelling. A failing key is reported as `INVALID_KEY` at the start of the key, unless an earlier rule rejects the line first: a literal `U+FEFF` is `INVALID_CHARACTER` (§3.1), and a malformed or forbidden escape is `INVALID_ESCAPE` (§5.2).

- **Bare key:** a key written without quotes, as above.
- **Quoted key:** a double-quoted string using the escape rules in §5.2, followed by optional horizontal whitespace and then one of `:`, `{`, or `[`. A quoted key is checked after its escapes are decoded, so quoting changes how a key is written and never what it may be. `"schema.version" : value` names the same key as `schema.version : value`, `"items" []` names the same key as `items []`, and the canonical serializer writes every key bare (§11.2). `"" : value`, `"display name" : value`, `".hidden" : value`, and `"-x" : value` are all `INVALID_KEY`.
- An escape does not widen the alphabet: `"\u0041" : value` is the key `A`, and `"\u4E2D" : value` is `INVALID_KEY`. A key therefore holds no `U+0000`, no `U+FEFF`, no whitespace, no punctuation other than `-` and `.`, and no non-ASCII character.
- Keys are always strings. Thus `1 : value` has string key `"1"`.
- A dot in a key is a literal dot, not a path separator. `a.b : x` and `a { b : x }` are structurally different.
- A bare spelling and a quoted spelling that decode to the same text are one key, and the entry delimiter does not belong to the key, so `a.b : x` and `"a.b" : y`, or `k : x` and `k {}` in one map, are duplicate keys.
- Duplicate keys within the same map MUST be rejected, before the value or collection syntax of the later entry is examined. The same key may occur in different nested maps.
- Key insertion order MUST be preserved in the semantic map model.

## 7. Collections

### 7.1 Maps

A named map value is declared as `key {}` (inline empty) or `key {`, with the block closed by `}`; a nested map entry uses the same entry forms as a root entry. An anonymous map as an array element is `{}` or `{` on its own line closed by `}`.

```riffle
empty {}
server {
    host : localhost
    port : 8080
}
```

`key : {` and `key : {}` are invalid: a named collection is declared without a colon (§6.1). `{ a : 1 }` is invalid: nonempty collections are multiline. A standalone map can appear as an array element with `{` on its own line.

### 7.2 Arrays

A named array value is declared as `key []` (inline empty) or `key [`, with the block closed by `]`; an anonymous array as an array element is `[]` or `[` on its own line closed by `]`. It holds one value per line. Elements MAY be strings, raw blocks, or nested collections. A map entry's `:` is not used for array elements.

```riffle
values [
    hello
    123
    true
    {
        name : example
    }
    [
        one
        two
    ]
]
```

**Array elements are contextual values, not named entries.** An array element is an entire line fragment, so map-entry delimiter detection is never applied inside an array. These elements are literal strings, not a declaration and a collection:

```riffle
values [
    name : value
    server {
    items []
    https://example.org/x
    {
        key : nested
    }
    [
        nested
    ]
    "{}"
    {}
]
```

The first three elements are the literal strings `name : value`, `server {`, and `items []`; `"{}"` is the string `{}`; the unquoted `{}` and the two block elements are actual collections. This contextual distinction is intentional.

### 7.3 Collection boundaries

Every opener MUST have a matching closer of the same kind. The parser MUST reject mismatched, missing, unexpected, and extra closing delimiters. Nesting is bounded only by available memory unless a host supplies the optional limit in §12.

## 8. Comments

Two comment forms are supported, and both occupy whole lines: **line comments**, marked with `#`, and **block comments**, which delimit a region of whole lines with `/#` and `#/`. `#` is the only line-comment marker, `//` is ordinary text, and a comment never appears after a value.

### 8.1 Line comments

- A line comment occupies a whole line: a line whose first non-whitespace character is `#` is a comment, and every character on it is ignored. Only the document-level rules of §4 item 10 apply to its text.
- A `#` that is not the first non-whitespace character of a line is ordinary text. `name : prod # primary` is the string `prod # primary`, `url : https://example.org/a#fragment` keeps its fragment, and `path//segment` and `a // b` are bare strings. Values need no escaping because of this rule, so a comment cannot share a line with a value.
- Because `#` starts a comment at the beginning of a line, an array element that begins with `#` must be quoted.
- Text after a complete non-bare value is `TRAILING_TOKENS`: `k : "v" # note` and `k {} # note` are rejected rather than read as a value with a comment.
- A line comment ends at the line ending: it does not open or close a block comment, and a `#` on a comment line is not a marker.

### 8.2 Block comments

A block comment is a region of whole lines. Its delimiters are lines, not tokens inside a line, so a block comment never forms part of a key, value, opener, or closer.

- A block comment **opens** on a line whose first non-whitespace characters are `/#`. Everything after those characters on that line is comment text.
- It **closes one level** on a line whose first non-whitespace characters are `#/` and whose remaining characters are only spaces or tabs. A line whose `#/` is followed by any other character is comment text; it does not close the comment.
- Block comments **nest**. Every opening line inside an open block comment opens another level and every closing line closes one; the region ends when the nesting level returns to zero. Each level requires its own closing line.
- Inside a block comment every line is ignored, including lines that look like entries, collection delimiters, line comments, raw-block delimiters, or invalid Riffle. Keys, values, elements, delimiters, quotes, and comment markers are not recognized there. A document is never rejected for text inside a region, except under the document-level rules of §4 item 10, which apply to every line.
- Inside a raw block, `/#` and `#/` lines are content and do not open or close a comment (§5.3).
- Document text outside a block comment keeps its usual meaning. A `/#` or `#/` that is not on a line of its own is ordinary text: in `k : value /# note #/` the whole fragment after the colon is the bare string `value /# note #/`. Inline block comments do not exist, and a block comment cannot follow a value.
- A block comment that is still open at the end of the document MUST be rejected with `UNCLOSED_COMMENT`, reported at the location of the outermost open `/#`.
- A leading `#/` line with no open block comment is an ordinary line comment, because `#` starts a line comment as the first character of a line.
- Because a bare string that begins with `/#` cannot be written at the start of a line, the canonical serializer quotes it (§11.2).

```riffle
# configuration
/#
disabled until the port allocation lands
handler {
#
nested regions need their own closer
/#
inner : 1
#/
#/
url : https://example.com/a#frag
pattern : path//segment
slashes : a // b
name : hello # this is the value, not a comment
port : 8080
servers [
    /#
    second
    #/ text after the closer keeps the region open
    #/
    third
]
```

Important: `name : hello #world` has the string value `hello #world`, because a `#` after the start of a value is data (§8.1).

## 9. Formal line-oriented grammar

This grammar describes the syntactic structure of the physical lines that remain after the scanner of §9.1 has consumed comments. It is intentionally line-oriented rather than pretending the language is whitespace-delimited. `EOL` is LF, CRLF, or end-of-file, as appropriate. `S` is zero or more spaces/tabs. Additional lexical and semantic constraints in §§3–8 are normative.

```ebnf
Document          = { BlankOrComment | MapEntryLine } ;
MapEntryLine      = S, Key, S, ( StringAssignment | CollectionStart ), S, EOL, [ Body ] ;
StringAssignment  = ":", S, StringStart ;
StringStart       = Scalar | RawBlockOpen ;
CollectionStart   = EmptyMap | EmptyArray | MapOpen | ArrayOpen ;
ValueStart        = StringStart | CollectionStart ;
ArrayElementLine  = S, ValueStart, S, EOL, [ Body ] ;
Key               = BareKey | QuotedString ;
BareKey           = ( ASCII_LETTER | DIGIT | "_" ),
                    { ASCII_LETTER | DIGIT | "_" | "." | "-" } ;

Scalar            = BareString | QuotedString ;

EmptyMap          = "{}" ;
EmptyArray        = "[]" ;
MapOpen           = "{" ;
ArrayOpen         = "[" ;
RawBlockOpen      = '"""' ;

Body              = MapBody | ArrayBody | RawBlockBody ;
MapBody           = { BlankOrComment | MapEntryLine }, MapCloseLine ;
ArrayBody         = { BlankOrComment | ArrayElementLine }, ArrayCloseLine ;
RawBlockBody      = { RawContentLine }, RawBlockCloseLine ;
MapCloseLine      = S, "}", S, EOL ;
ArrayCloseLine    = S, "]", S, EOL ;
RawBlockCloseLine = S, '"""', S, EOL ;

S                 = { " " | TAB } ;
```

Every `S` is optional and may be empty (§4.3). The leading `S` of a `RawBlockCloseLine` is also the indentation `P` that §5.3 removes from content lines: it does not affect that the line is a closer, but it is significant once the closer is recognized.

`QuotedString` has two distinct delimiter rules: quoted values use the EOL/last-quote rule of §5.2, while quoted keys retain the first-unescaped-quote rule of §5.2. `Key` is a lexical category only: the string a key denotes, after the escapes of §5.2 are decoded, MUST match `BareKey` (§6.2), so a quoted key can never name a key a bare key could not. `BlankOrComment`, `BareString`, `RawContentLine`, `Body` association, and the scanner behavior for comments are defined by §§3–8 and are not independent token-level productions. A `RawContentLine` is any physical line that is not a `RawBlockCloseLine`. A `Body` is present **only** when its matching opener takes a body: `MapOpen` (`{`) takes a `MapBody`, `ArrayOpen` (`[`) takes an `ArrayBody`, and `RawBlockOpen` (`"""`) takes a `RawBlockBody`. A `Scalar`, `EmptyMap`, or `EmptyArray` has no `Body`, and a `Body` must match the opener on the same line. A bare scalar is recognized only when the entire non-comment value fragment is consumed, subject to the reserved-prefix rules. This specification favors unambiguous implementation behavior over a compact standalone EBNF: in a map context `MapEntryLine` is recognized by the delimiter scan of §9.2.1, while in an array context `ArrayElementLine` uses the generic value-fragment parser of §9.2.2 and never named-entry detection.

### 9.1 Parser algorithm (normative behavior)

A conforming parser can be implemented as a single line scanner plus a stack. The scanner has three modes:

- **Normal:** the usual rules of this specification.
- **Block comment:** tracks nesting depth (§8.2). Every other line, including a `"""` line, means nothing.
- **Raw block:** every line is content until the closer (§5.3). `/#` and `#/` lines mean nothing.

A raw-block opener inside a block comment is commented-out text, and a `/#` line inside a raw block is content. Block comments therefore cannot be removed in a separate pass before parsing.

1. Decode UTF-8 and check the whole document against the document-level rules of §4 item 10 (§9.2). Then normalize CRLF to LF for line scanning, and track original line/column positions.
2. Start in normal mode with a root map context.
3. For each line in normal mode, skip blank and line-comment lines; a comment line is one whose first non-whitespace character is `#` (§8.1). On a line whose first non-whitespace characters are `/#`, enter block-comment mode until the nesting depth returns to zero; a document that ends first fails with `UNCLOSED_COMMENT`.
4. In a map context, parse one key and then its entry delimiter (`:`, `{`, or `[`), which selects a string assignment or a collection declaration; in an array context, parse one element value start without named-entry detection. The key is validated and checked for a repeat with one already present in the current map at that point, before its value or collection syntax is read; a repeat fails with `DUPLICATE_KEY`.
5. If the value is a raw-block opener, enter raw-block mode, read the block, and complete the entry or element. A document that ends first fails with `UNTERMINATED_STRING`.
6. If the value starts a nonempty block, insert its collection node at that position and push its map/array context. Do not complete the parent entry a second time when closing the block.
7. On a standalone matching closer, pop the current context. Reject mismatched and root-level closers.
8. At EOF, require the stack to contain only the root map context.
9. Validate the key alphabet of §6.2, reserved first characters, and that no noncomment source characters remain unconsumed on any line. A key alphabet fault fails before its value is parsed, because step 4 reads the key first.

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
5. Any other content is an entry in a map context (the root or a nested map) and an element in an array context. An entry is a key and entry delimiter (§9.2.1), then either a string fragment after `:` or a collection fragment beginning at `{`/`[` (§9.2.2). An element is a value fragment made of the whole content, with no named-entry scan.

When the document ends in normal mode with a collection still open, report `UNCLOSED_COLLECTION`.

**Block-comment mode.** Each line is processed in order. If its content starts with `/#`, the depth increases by one. Otherwise, if its content is exactly `#/`, the depth decreases by one. When the depth reaches zero, normal mode resumes on the next line. When the document ends in this mode, report `UNCLOSED_COMMENT`.

#### 9.2.1 Keys and entry delimiters

In a **map context only**, an entry is scanned for a key and one of the three entry delimiters `:`, `{`, or `[` in this order:

1. **Quoted key.** If the content starts with `"`:
   1. Find the closing delimiter by scanning the content from the character after the opening quote. The scan ends at the end of the content, so trailing whitespace never takes part in it. A `\` consumes itself and the character after it, and the first `"` that is not consumed this way is the closing delimiter.
   2. If the scan reaches a `\` that is the last character of the content, report `INVALID_ESCAPE`. A quoted key `"a\` is therefore `INVALID_ESCAPE` whether or not spaces or tabs follow it. A `\` that an earlier `\` consumed does not count: `"a\\` (escaped backslash, no closing quote) is `UNTERMINATED_STRING`.
   3. If the content ends with no closing delimiter, report `UNTERMINATED_STRING`.
   4. Decode the interior span between the delimiters from left to right and report the first fault found: `INVALID_ESCAPE` for an escape that §5.2 does not allow, or `INVALID_CHARACTER` for a literal control character.
   5. Skip horizontal whitespace after the closing delimiter. The next character MUST be `:`, `{`, or `[`; otherwise report `MISSING_ENTRY_DELIMITER`.
2. **Bare key.** Any other content is scanned to the **first** occurrence of any of `:`, `{`, or `[`. If none exists, report `MISSING_ENTRY_DELIMITER`. The key span is everything before that delimiter, with trailing horizontal whitespace removed. The first delimiter wins even when a later `:` occurs inside malformed inline collection text, so `a b { x : y }` has key span `a b` and fails as `INVALID_KEY` rather than accepting a key prefix from a later colon.

After the delimiter has been located, for both spellings:

1. If the key text (decoded, for a quoted key) does not match the alphabet of §6.2, report `INVALID_KEY`. An empty key span fails this check, so `{`, `[]`, and `: value` at the root are `INVALID_KEY`.
2. If the current map already holds the key, report `DUPLICATE_KEY`. This check precedes the value or collection syntax on that line, so a duplicate key followed by a colon-prefixed collection, a malformed inline collection, or an unterminated raw block reports `DUPLICATE_KEY`.

An absent delimiter precedes the key-alphabet and duplicate checks. The delimiter then selects what follows:

- **`:` (string assignment).** Skip horizontal whitespace after the colon. If nothing remains, the value is the empty string. Otherwise parse the remaining fragment as a **string only**; before generic value parsing, a fragment whose first character is `{` or `[` is rejected with `INVALID_VALUE`. This includes both legal-looking and malformed collection syntax (`key : {`, `key : [`, `key : {}`, `key : []`, `key : [a-z]+`, `key : { a : b }`). The diagnostic MUST say that a map/array declaration omits the colon and that a literal string starting with a brace or bracket must be quoted, and MUST NOT echo the fragment. All other string handling is unchanged (§9.2.2).
- **`{` or `[` (collection declaration).** Use the fragment beginning **at that delimiter**, not after it, and apply the collection logic of §9.2.2: an adjacent matching closer is an empty collection, trailing tokens after a complete empty collection are `TRAILING_TOKENS`, a lone opener starts a block, and any other inline content is `UNSUPPORTED_INLINE_COLLECTION`. Do not scan for a later colon. The collection node's source location is the opening brace or bracket.

In an **array context** the key scan is never used: an element line is a value fragment made of the whole content (§9.2.2), so `name : value`, `server {`, and `items []` are literal strings when they appear as array elements.

These steps give the following results (each line considered individually at the root):

| Line | Result | Reason |
| --- | --- | --- |
| `k` | `MISSING_ENTRY_DELIMITER` | No `:`, `{`, or `[` |
| `k = value` | `MISSING_ENTRY_DELIMITER` | No entry delimiter |
| `k value` | `MISSING_ENTRY_DELIMITER` | No entry delimiter |
| `k """` | `MISSING_ENTRY_DELIMITER` | No entry delimiter |
| `"k" text {` | `MISSING_ENTRY_DELIMITER` | Quoted key is not followed by a delimiter |
| `""" : x` | `MISSING_ENTRY_DELIMITER` | The quoted key `""` is followed by `"` |
| `"a" "b" : c` | `MISSING_ENTRY_DELIMITER` | Quoted key is followed by another quote |
| `a b : c` | `INVALID_KEY` | The key span is `a b` |
| `a b {` | `INVALID_KEY` | The key span is `a b` |
| `"a b" []` | `INVALID_KEY` | Decoded key is outside the alphabet |
| `{` or `[]` | `INVALID_KEY` | Empty bare key before the delimiter |
| `: value` | `INVALID_KEY` | Empty bare key before the colon |
| `"" : x` | `INVALID_KEY` | The empty key fails the alphabet |
| `k : {`, `k : [`, `k : {}`, `k : []` | `INVALID_VALUE` | A colon is prohibited before a collection |
| `k { x : y }` | `UNSUPPORTED_INLINE_COLLECTION` | Nonempty inline map |
| `k [ one ]` | `UNSUPPORTED_INLINE_COLLECTION` | Nonempty inline array |
| `k { }` or `k [ ]` | `UNSUPPORTED_INLINE_COLLECTION` | Whitespace inside an empty collection |
| `k {} # comment` or `k []x` | `TRAILING_TOKENS` | Text after a complete empty collection |
| `k : }` or `k : ]` | `INVALID_VALUE` | Reserved first character of a string value |
| `k : "{}"` | valid string | Quoted value starting with `{` |
| `k : prefix { x : y }` | valid string | The string starts with `p`, so `{` is ordinary data |
| `k {` followed by EOF | `UNCLOSED_COLLECTION` | A closer is expected |
| a bare key holding a tab or another control character | `INVALID_KEY` | Token-level rule |
| a bare key holding `U+FEFF` | `INVALID_CHARACTER` | Document check, before any line is read |
| a quoted key holding a literal control character | `INVALID_CHARACTER` | §5.2 |

#### 9.2.2 Value fragments and collection starts

A **string fragment** is the text after an entry's `:`, with leading and trailing horizontal whitespace removed. An **array element fragment** is the whole content of an element line, with leading and trailing horizontal whitespace removed. A **collection start** is the fragment beginning at an entry's `{` or `[` delimiter, or the whole content of an array element line that begins with `{` or `[`, with trailing horizontal whitespace removed.

For a string assignment (map context after `:`), the fragment is parsed as a string only:

1. A fragment starting with `{` or `[` is `INVALID_VALUE` before any collection or generic value logic (§9.2.1); this covers both well-formed and malformed collection-looking text.
2. An empty fragment is the empty string. Only an entry can have one, because an empty element line is a blank line.
3. A fragment that is exactly `"""` opens a raw block (§9.2.3).
4. Any other fragment that starts with `"` is a **quoted value**. Its closing delimiter is the last `"` of the fragment, provided that this is not the opening quote.
   - If there is no closing delimiter, report `UNTERMINATED_STRING`.
   - Otherwise decode the interior span from left to right. Report the first `INVALID_ESCAPE` or `INVALID_CHARACTER` found.
   - Then, if the text after the closing delimiter holds anything other than horizontal whitespace, report `TRAILING_TOKENS`.
5. Any other fragment is read by its first character:
   - `@`, `}`, or `]` is `INVALID_VALUE`.
   - `{` or `[` was already rejected in step 1.
   - Anything else is a bare string, and its first control character (§5.1) is `INVALID_CHARACTER`.

For a collection declaration's collection start (map context at `{` or `[`), an array element fragment, or an array element's collection start, generic value-fragment parsing applies without the string-only restriction or named-key scan:

1. An empty array-element fragment cannot occur (the line is blank).
2. A fragment that is exactly `"""` opens a raw block (§9.2.3).
3. Any other fragment that starts with `"` is a **quoted value**, parsed by the quoted-value rules above.
4. Any other fragment is read by its first character:
   - `@`, `}`, or `]` is `INVALID_VALUE`.
   - `{` or `[` followed directly by its matching closer is an empty collection, and any character after it is `TRAILING_TOKENS`. Otherwise, any character after the opener is `UNSUPPORTED_INLINE_COLLECTION`. Otherwise the opener starts a block. If a host-configured depth limit is set and the new collection exceeds it, report `RESOURCE_LIMIT_EXCEEDED` (§12).
   - Anything else is a bare string, and its first control character (§5.1) is `INVALID_CHARACTER`.

A map entry's collection start is evaluated only after the key and duplicate checks of §9.2.1, and it begins at the delimiter character itself, never at a later colon.

#### 9.2.3 Raw blocks

After an opener line, the closer is the first later line whose content is exactly `"""`. The lines in between are not examined while the closer is found. If no such line exists, report `UNTERMINATED_STRING`. Otherwise each content line is processed in order, and the first fault found is reported:

1. Report `INVALID_CHARACTER` for any control character other than a tab (§5.3 item 7).
2. Report `INVALID_INDENTATION` if the line does not start with the closer's indentation (§5.3 item 4).

Normal mode then resumes on the line after the closer.

## 10. Error contract

A parser MUST fail the whole document on invalid syntax. It MUST NOT silently ignore malformed lines, normalize invalid values into strings, or accept only a prefix of a line.

Every parse error MUST report a stable category from the table below, and a 1-based line and column. The **category** and the **line** are normative: for a given document, every conforming parser reports the same category (§9.2) and the same line (the table below). When a key or element is involved, the diagnostic SHOULD include its path. Column values MUST be deterministic for a given implementation and input, and SHOULD point at the first character of the offending token. The column counting unit, the exact message wording, and the source-name format are implementation-specific. Diagnostic messages MUST NOT contain scalar values, because configuration files can hold secrets. They MAY name keys, paths, categories, expected forms, and locations.

The following categories, triggering conditions, and reported lines are normative:

| Category | Trigger | Reported line |
| --- | --- | --- |
| `INVALID_UTF8` | Malformed UTF-8, an encoded surrogate code point, or an unpaired surrogate in decoded text | The line holding the offending bytes or code unit |
| `INVALID_LINE_ENDING` | A carriage return not followed by a line feed | The line holding the CR |
| `INVALID_CHARACTER` | A control character where §5 forbids one, or a literal `U+FEFF` outside the document start | The line holding the character |
| `INVALID_ESCAPE` | An unsupported quoted-string escape, malformed `\uXXXX`, isolated surrogate escape, `\u0000`, or a `\` with nothing to escape | The line of the quoted string |
| `UNTERMINATED_STRING` | A quoted string has no closing quote on its line, or a raw block has no closer | The line of the opening quote; for a raw block, the line of its opener |
| `INVALID_INDENTATION` | A raw-block content line does not begin with the closer's indentation | The content line |
| `INVALID_KEY` | A map key is empty or holds a character outside the key alphabet of §6.2 | The entry line |
| `MISSING_ENTRY_DELIMITER` | A map entry lacks one of the required delimiters (`:`, `{`, or `[`), or a quoted key is not followed by one of them | The entry line |
| `TRAILING_TOKENS` | Characters remain after a complete value or closer, other than horizontal whitespace | The line holding them |
| `INVALID_VALUE` | A bare value starts with a reserved character, or a string assignment's value starts with `{` or `[` because a collection declaration omits the colon | The line of the value |
| `DUPLICATE_KEY` | The same key appears twice in one map | The line of the later key |
| `UNEXPECTED_CLOSER` | A closing delimiter has no open collection | The closer line |
| `MISMATCHED_CLOSER` | A closing delimiter does not match the open collection | The closer line |
| `UNCLOSED_COLLECTION` | The document ended inside a collection | The line of the opener of the **innermost** open collection |
| `UNCLOSED_COMMENT` | The document ended inside a block comment | The line of the **outermost** open `/#` |
| `UNSUPPORTED_INLINE_COLLECTION` | A collection declaration or array element starting with `{` or `[` is neither an opener nor an empty collection, or an empty collection had interior whitespace | The line of the collection start |
| `RESOURCE_LIMIT_EXCEEDED` | A host-configured nesting limit in §12 was exceeded | The line of the opener of the first collection that exceeds the limit |

**Fault precedence.** §9.2 decides which fault is reported. These consequences of it are stated here because they are easy to get wrong:

1. **Document-level faults first.** The document check of §9.2 runs before any line is read, so a document-level fault (§4 item 10) anywhere in the document is reported before every other fault, even one on an earlier line: `a b : x<U+FEFF>` is `INVALID_CHARACTER`, not `INVALID_KEY`, and an unterminated raw block whose content holds malformed UTF-8 is `INVALID_UTF8`. Among document-level faults, malformed UTF-8 precedes a lone CR, which precedes a stray `U+FEFF`, wherever each one is.
2. **Scan order, not reported line.** Every other fault is met in the order in which §9.2 processes lines. An unclosed collection, an unclosed block comment, and an unterminated raw block are met only when the end of the document is reached, so any fault met earlier is reported instead, even if it is on a later line than the opener.
3. **Delimiter and key before value.** Within one entry the key and its delimiter are scanned first, then the key is validated, then a duplicate is checked, all before value or collection syntax. An absent delimiter is `MISSING_ENTRY_DELIMITER` before key validation; once a delimiter is found, `INVALID_KEY` and `DUPLICATE_KEY` precede any fault in that entry's value or collection, including a colon-prefixed collection, a malformed inline collection, or a raw block with no closer. A quoted key's escape/control validation precedes its delimiter check (§9.2.1).
4. **Quoted interior before trailing text.** Within one quoted value the interior span is validated before what follows the closing delimiter, so `INVALID_ESCAPE` or `INVALID_CHARACTER` is reported before `TRAILING_TOKENS`.
5. **Closer kind before trailing text.** On a closer line, `UNEXPECTED_CLOSER` and `MISMATCHED_CLOSER` precede `TRAILING_TOKENS`, so `} x` at the root is `UNEXPECTED_CLOSER`, and `} x` inside an array is `MISMATCHED_CLOSER`.
6. **Raw-block content.** An unterminated block is reported before any token-level fault on its content lines. Within one content line, `INVALID_CHARACTER` precedes `INVALID_INDENTATION` (§5.3).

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
- Free of comments, and of blank lines other than those inside a raw block; neither is part of the value.

### 11.2 Value rendering

- A map root emits one entry per line in insertion order. A named entry's spelling depends on its value kind:

  | Value kind | Named entry | Array element |
  | --- | --- | --- |
  | Bare string | `key : text` | `text` |
  | Empty string | `key : ""` | `""` |
  | Quoted string | `key : "text"` | `"text"` |
  | Raw block | `key : """` | `"""` |
  | Empty map | `key {}` | `{}` |
  | Empty array | `key []` | `[]` |
  | Map block | `key {` | `{` |
  | Array block | `key [` | `[` |

  A string assignment has exactly one space before and one space after the colon. A named collection has exactly one ASCII space between the key and its collection opener and no colon.
- An array emits one element per line in element order, with each element rendered by the same value form as its row above and no key prefix.
- A collection at nesting level `n` writes its entries or elements with `4n` spaces of indentation. The root map is level 0. A nonempty collection value is written as `key {` or `key [` (or a bare `{` or `[` as an array element), followed by its contents one level deeper, and then a closer line with the indentation of the line that opened it.
- `{}` and `[]` are emitted for empty collections; nonempty collections use multiline block syntax. There is no writer option for the old colon-prefixed collection syntax.
- Every key is emitted bare. The key alphabet of §6.2 is exactly the bare-key form, so a key never needs quoting and a canonical document holds no quoted key; a key that was written quoted is emitted in its bare form.
- A string value is emitted in the first of these forms that applies:
  1. **Bare**, when the string satisfies all of the following:
     - it is not empty;
     - it does not begin with `@`, `{`, `[`, `}`, `]`, `"`, `#`, or `/#`;
     - it neither begins nor ends with a space or a tab;
     - it holds no control character (`U+0000`–`U+001F` or `U+007F`) and no `U+FEFF`.

     Such a string parses back to itself in both a map value and an array element. The empty string is never bare: `key :` would parse back to it, but an empty array element cannot be written. A string that begins with `#` or `/#` is not bare, because an array element is written at the start of its line, where those characters would form a comment line or a block comment (§8).
  2. **Raw block**, when the string contains at least one LF, contains no CR, no control character other than tab and LF, and no `U+FEFF`, and has no line that, after removing leading and trailing horizontal whitespace, is exactly `"""`. The opener `"""` takes the place of the value. The content lines and the closer are indented one level (four spaces) deeper than the entry or element. The string is split at every LF, so a string that ends with LF has an empty last content line. Empty lines are written with no indentation. Every other line, including a whitespace-only line, is prefixed with that indentation.
  3. **Single-line quoted**, as `"` + the escaped text + `"`, where each character is escaped as follows:

     | Character | Written as |
     | --- | --- |
     | `\` | `\\` |
     | LF, CR, tab, `U+0008`, `U+000C` | `\n`, `\r`, `\t`, `\b`, `\f` |
     | Any other character in `U+0000`–`U+001F`, `U+007F`, or `U+FEFF` | `\u` followed by four **uppercase** hexadecimal digits, such as `\u0001`, `\u007F`, `\uFEFF` |
     | `"` and every other character | Itself, unescaped, except in the one-character string `"` (below) |

     Interior `"` is emitted literally, because the closing delimiter is the last quote on the line. The one-character string `"` is emitted as `"\""`, never as `"""`. Non-ASCII characters, including `U+0085`, `U+2028`, and characters outside the Basic Multilingual Plane, are emitted literally.
- Every literal `U+FEFF` in a string is emitted as `\uFEFF`; a key cannot hold one (§6.2).
- A serializer MUST reject a value tree that no conforming document can hold. This includes a key outside the alphabet of §6.2, and a string or key that holds `U+0000` or an unpaired surrogate. An implementation MAY instead make such a tree impossible to construct. Either way, it MUST NOT emit output for that tree.
- Canonical output MUST reparse to an equal semantic value tree. Serialization MUST NOT change kind, order, or text.
- The root is a map; a serializer MUST reject an array root rather than emit a document that cannot be reparsed.
- A serializer MUST accept any value tree that fits available memory. When a caller supplies a nesting limit, the serializer MUST reject a tree deeper than that limit.

## 12. Resource limits

Riffle 0.1.0 has no portable nesting limit. A parser and a canonical serializer MUST accept collections nested as deeply as available memory permits, and MUST traverse them without recursion that can exhaust the host stack.

A host MAY supply an optional maximum nesting depth. The limit counts nonempty collections between the root map and a value; the root map itself, an inline empty collection, and a raw block do not count. A document that exceeds a configured limit MUST be rejected with `RESOURCE_LIMIT_EXCEEDED`, and a serializer given the same limit MUST reject a deeper value tree. The way a host supplies and enforces that limit is outside the portable syntax contract.

A parser checks the limit at each block opener (`{` or `[` that ends its line), because it cannot know whether the block will hold anything. A collection written in block form therefore counts even when its closer follows on the next line. With a limit of 1, `a {` + `b {` + `}` + `}` is rejected at line 2, while `a {` + `b {}` + `}` is accepted. A serializer writes every empty collection inline, so an empty collection never counts against a serializer's limit. The error is reported at the opener of the first collection whose depth exceeds the limit (§10).

Implementations MAY impose additional documented limits on total input size, line length, string length, or output size. Such limits MUST NOT reject any fixture in the conformance suite or otherwise change the meaning of a conforming document. There is no mandatory document-size limit.

## 13. Value interpretation

A document holds strings. A program reads a string as a number or boolean through an accessor. Every implementation that offers an interpretation below MUST accept exactly the listed forms and nothing else. Implementations MUST NOT delegate the decision to host-language number or boolean parsers, which commonly accept forms such as `1_000`, `+5`, `yes`, or `True`.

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
- These rules apply to every string, whether it was written bare, quoted, or as a raw block. `port : 8080`, `port : "8080"`, and a one-line raw block containing `8080` all read as the integer 8080.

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
| `WRONG_KIND` | A string was requested but the value is a map or array, or the reverse |
| `INVALID_FORMAT` | The string does not match the requested interpretation's grammar |
| `OUT_OF_RANGE` | The string matches the grammar but is outside the requested range, or a path index exceeds the supported address range |
| `INVALID_VALUE` | An application-defined conversion failed |
| `INVALID_PATH` | A path is not an addressable absolute path of §10.1 |

Reading a value by path applies each segment to the value before it. A key segment requires a map and an index segment requires an array; applying the wrong kind of segment is `WRONG_KIND`, not `MISSING`. A representable index outside the array is `MISSING`. A path index above `2147483647` is `OUT_OF_RANGE`, and a malformed path, a key outside the path alphabet, or a negative or otherwise unaddressable structured segment is `INVALID_PATH`. An implementation that offers an optional read or an existence test MUST suppress only `MISSING`; every other category is still reported.

Access errors report the path of the value in the syntax of §10.1 and, when the value was parsed, its location; a value built in code rather than parsed has neither, and an implementation omits what it does not have. A missing member is reported at the path it would have had. When a value is read through a subtree, the reported path is the value's path in the parsed document, not the path supplied to that read; an implementation that has no such metadata reports the path relative to the value it read. Access diagnostics MUST NOT contain scalar values.

## 14. JSON interoperability boundaries

Riffle's value model maps to JSON objects, arrays, and strings. JSON numbers and booleans have no distinct Riffle kind: an importer writes them as text that the matching interpretation (§13) accepts, and an exporter decides from application knowledge whether a string becomes a JSON number or boolean. JSON `null` has no Riffle representation; an importer MUST either reject it or omit the member, and MUST document which. Riffle implementations MUST document their mapping strategy if they provide JSON import or export. JSON object order can be retained when an ordered JSON representation is used, but JSON semantics do not require meaningful object-key order.

## 15. Conformance examples

### 15.1 Valid cases and expected meaning

```riffle
# blank string and literal strings
empty :
stringTrue : true
stringNull : null
stringTilde : ~
port : 8080
quotedPort : "8080"
literalAt : "@scope/name"

# quoted key spelling and punctuation
"dotted.key" : a=b
url : https://example.org/a#fragment
note : prod # primary

# empty collections
emptyMap {}
emptyArray []

# nested values and mixed array
complex {
    items [
        text
        9000000000
        1.25
        {
            enabled : false
        }
        [
            nested
        ]
    ]
}

# multiline raw block
query : """
    SELECT *
      FROM users
    """

# block comment region: whole lines are ignored until the matching `#/`
/#
disabled : 1
#/
```

Expected notable distinctions: `stringTrue` is the string `true`, which a boolean accessor reads as true; `stringNull` is the string `null`; `empty` is `""`; `port` and `quotedPort` are equal strings; `dotted.key` is `a=b`; `note` is `prod # primary`; `query` is `SELECT *`, LF, `  FROM users`; `disabled` is absent, because a block-comment region removes whole lines (§8.2).

### 15.2 Invalid cases (each snippet is a separate document)

In the inputs, `\n` separates lines. Each row gives the required category and the line it is reported at (§10).

| Input | Category | Line | Note |
| --- | --- | --- | --- |
| `x : 1 y : 2` | — | — | Valid: this is one entry whose value is the string `1 y : 2`, not two entries |
| `x : prefix { x : y }` | — | — | Valid literal string: only a fragment starting with `{` or `[` is rejected after `:` |
| `x : "{}"` | — | — | Valid quoted string |
| `x {} y : 2` | `TRAILING_TOKENS` | 1 | Two entries cannot share a line |
| `x : {} y : 2` | `INVALID_VALUE` | 1 | A colon is prohibited before a collection |
| `x : {`, `x : [`, `x : {}`, `x : []` | `INVALID_VALUE` | 1 | A named collection omits the colon; quote a literal string starting with a brace or bracket |
| `x : [a-z]+` | `INVALID_VALUE` | 1 | Colon-prefixed collection-looking fragment |
| `x : @int 1` | `INVALID_VALUE` | 1 | `@` is a reserved first character; write `x : 1` |
| `x : @scope/name` | `INVALID_VALUE` | 1 | Quote the value |
| `x { a : b }` | `UNSUPPORTED_INLINE_COLLECTION` | 1 | A nonempty inline map is forbidden |
| `x [ one ]` | `UNSUPPORTED_INLINE_COLLECTION` | 1 | A nonempty inline array is forbidden |
| `x [a-z]+` | `UNSUPPORTED_INLINE_COLLECTION` | 1 | Quote the value |
| `x { }` or `x [ ]` | `UNSUPPORTED_INLINE_COLLECTION` | 1 | An empty collection has no interior whitespace; write `{}` or `[]`, or a block |
| `x {}}` or `x []x` | `TRAILING_TOKENS` | 1 | `{}` or `[]` is complete, so text after it is trailing (§9.2.2) |
| `x {} # comment` | `TRAILING_TOKENS` | 1 | A comment cannot follow a value (§8.1) |
| `x : }` or `x : ]` | `INVALID_VALUE` | 1 | Reserved first character |
| `x [\n  1\n}` | `MISMATCHED_CLOSER` | 3 | |
| `}` | `UNEXPECTED_CLOSER` | 1 | |
| `} x` | `UNEXPECTED_CLOSER` | 1 | The closer kind is checked before trailing text (§10) |
| `x [\n  } x\n]` | `MISMATCHED_CLOSER` | 2 | A line that starts with `}` is a closer line, even in an array |
| `x {\n  y [\n` | `UNCLOSED_COLLECTION` | 2 | Reported at the innermost opener |
| `x {` (followed by EOF) | `UNCLOSED_COLLECTION` | 1 | Reported at the opener |
| `x : a\nx : b` | `DUPLICATE_KEY` | 2 | |
| `x : first\nx : {}` | `DUPLICATE_KEY` | 2 | Duplicate precedes the illegal colon-prefixed collection |
| `@int 1 : a` | `INVALID_KEY` | 1 | |
| `foo bar` | `MISSING_ENTRY_DELIMITER` | 1 | The line has no `:`, `{`, or `[` (§9.2.1) |
| `k`, `k = value`, `k value`, `k """` | `MISSING_ENTRY_DELIMITER` | 1 | No entry delimiter |
| `"k" text {` | `MISSING_ENTRY_DELIMITER` | 1 | Quoted key is not followed by `:`, `{`, or `[` |
| `""" : x` | `MISSING_ENTRY_DELIMITER` | 1 | The quoted key `""` is followed by `"` |
| `a b : c`, `a b {` | `INVALID_KEY` | 1 | The key span is `a b` (§9.2.1) |
| `"a b" []` | `INVALID_KEY` | 1 | Decoded key is outside the alphabet |
| `{` or `[]` at the root | `INVALID_KEY` | 1 | Empty bare key before the delimiter |
| `: value` | `INVALID_KEY` | 1 | Empty bare key |
| `"display name" : a` | `INVALID_KEY` | 1 | A key cannot hold a space (§6.2) |
| `"" : a` | `INVALID_KEY` | 1 | A key cannot be empty |
| `".hidden" : a` | `INVALID_KEY` | 1 | A key cannot begin with a dot |
| `a.b : x\n"a.b" : y` | `DUPLICATE_KEY` | 2 | The two spellings name one key |
| `x : "abc` | `UNTERMINATED_STRING` | 1 | |
| `x : "bad\q"` | `INVALID_ESCAPE` | 1 | |
| `x : "\u0000"` | `INVALID_ESCAPE` | 1 | `U+0000` is banned from strings |
| `x {\n y : z` | `UNCLOSED_COLLECTION` | 1 | |
| `/#\n x : y` | `UNCLOSED_COMMENT` | 1 | Text inside the region is never parsed |
| `/#\n/#\n#/` | `UNCLOSED_COMMENT` | 1 | Reported at the outermost opener |
| `x : """\n  text` | `UNTERMINATED_STRING` | 1 | Reported at the opener |
| `x : """\ntext\n  """` | `INVALID_INDENTATION` | 2 | The content line lacks the closer's indentation |
| `x : a<TAB>b` | `INVALID_CHARACTER` | 1 | A tab is a control character; write `x : "a\tb"` (§5.1) |
| `x : """\n  a\n  """<NBSP>` | `UNTERMINATED_STRING` | 1 | Only space and tab may surround a delimiter line, so this line is content (§5.3) |
| `x : "a\q" junk` | `INVALID_ESCAPE` | 1 | The interior span is validated before trailing text (§10) |
| `x : 1\nx : @bad` | `DUPLICATE_KEY` | 2 | The key is read before the value (§10) |
| `x : "a" # comment` | `TRAILING_TOKENS` | 1 | A comment cannot follow a value (§8.1) |
| `x {} # comment` | `TRAILING_TOKENS` | 1 | A comment cannot follow a value (§8.1) |
| `# a<U+FEFF>b` | `INVALID_CHARACTER` | 1 | Document-level rules apply inside comments (§4 item 10) |
| `}\n<malformed UTF-8>` | `INVALID_UTF8` | 2 | Document-level faults precede every other fault (§9.2) |
| `a : x<U+FEFF>\nb : <malformed UTF-8>` | `INVALID_UTF8` | 2 | Malformed UTF-8 precedes a stray `U+FEFF`, wherever each is (§9.2) |

### 15.3 Required test categories

Implementations SHOULD include table-driven tests covering UTF-8 and Unicode escapes; LF/CRLF/EOF; line and block comments and URL fragments; bare versus quoted strings; raw blocks and their interaction with block comments; every accepted form, boundary, and rejection of §13; named map and array declarations (blocks and inline empty forms) at root and nested in maps and arrays, anonymous collections inside arrays, and mixed arrays; array elements that look like named entries remaining literal strings; the key alphabet of §6.2 in both bare and quoted spelling; optional horizontal whitespace between a key and any of its three delimiters; explicit rejection of every old colon-prefixed collection form, missing delimiters, invalid keys, inline nonempty collections, malformed empty forms, trailing tokens, and mismatched closer forms with the required category and line; duplicate keys across string/map/array kinds and duplicate-before-value precedence; order preservation; accurate line/column errors and source locations; canonical bytes for both named and array forms; serializer/parser semantic round trips; and resource-limit failures.

## 16. Non-goals for 0.1.0

The following are deliberately excluded:

- Map keys of kinds other than string.
- Implicit scalar inference, type markers, and a null kind.
- Multi-entry lines, comma-delimited arrays, semicolon terminators, and nonempty inline collections.
- Multiline strings other than raw blocks, heredocs with custom delimiters, and line continuations.
- Inline block comments: a block-comment region occupies whole lines and never appears inside a logical line (§8.2).
- Alternate line-comment markers such as `//`, which is ordinary text (§8.1).
- Inline or trailing comments of any kind: a comment occupies a whole line, so `k : v # note` gives the string `v # note` and `k : "v" # note` is rejected (§8.1).
- Dot-path assignment semantics, duplicate-key merging, substitution, includes, environment expansion, expressions, and conditionals.
- Interpretations beyond §13, such as dates, durations, or application-specific scalars. Applications define their own over strings.

These may be considered in future versions only through explicit changes to this specification.

## 17. Implementation acceptance criteria

A 0.1.0 implementation is conformant when it:

1. Correctly parses every valid example and rejects every invalid example above, with the listed category and line.
2. Uses one EOL-terminated map entry or array element per line, with block collection closers on separate lines.
3. Preserves exact string text, map insertion order, and array order.
4. Accepts exactly the forms of §13 for every interpretation it offers, and reports the categories of §13.3.
5. Reports, for every invalid document, the category that §9.2 selects and the line that §10 gives for it; produces deterministic columns; and never includes scalar values in a diagnostic.
6. Implements raw blocks exactly as specified in §5.3, and the three scanner modes and the line processing of §9.1 and §9.2.
7. Passes every case of the conformance suite in `conformance/`, which is part of this contract.
8. Can serialize any supported semantic value tree into the exact bytes of §11, rejects a tree that no document can hold, and parses its output into an equal tree.
9. Honors host-configured resource limits as described in §12.
10. Does not introduce undocumented extensions that change the meaning of conforming 0.1.0 input.

## Appendix A: Reference Java mapping (non-normative)

This appendix describes the Java reference implementation only. It is informative and does not define Riffle.

| Riffle kind or interpretation | Java 17 type |
| --- | --- |
| `string` | `String` |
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

The optional `RiffleJavaValues` adapter maps strings, maps, and arrays to `String`, `Map<String, Object>`, and `List<Object>`. In the other direction it also accepts `Integer`, `Long`, `BigDecimal`, and `Boolean`, which become text that the matching accessor accepts. A `BigDecimal` is rendered in plain notation up to 256 characters and in scientific notation beyond that. The adapter rejects `null`.

## Appendix B: Informative host-language mappings (non-normative)

These mappings are examples for future implementations, not requirements of the language.

| Riffle kind or interpretation | Java | Go | Rust | Python | JavaScript / TypeScript | C++ |
| --- | --- | --- | --- | --- | --- | --- |
| `string` | `String` | `string` | `String` | `str` | `string` | `std::string` |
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

> **Guidance for an AI implementer:** Implement a three-mode line scanner, the string, map, and array value model, a parser, a serializer, the interpretations of §13, and focused tests from this specification. Do not delegate §13 to host-language parsers, and do not improvise extra syntax. When a corner case is not specified, prefer a clear parse error and a regression test over permissive guessing.
