# Riffle

**Riffle 0.1.0** is a small, deterministic, line-oriented configuration language built on one principle: **values are literal text, and the language never guesses their kind.** This module is the Java 17 implementation of the language and schema specifications; see the [repository README](../../README.md) for the language overview and the other independent implementations.

[`LANGUAGE_SPEC.md`](../../LANGUAGE_SPEC.md) is the normative specification of the language for every implementation, and [`SCHEMA_SPEC.md`](../../SCHEMA_SPEC.md) is the normative specification of **schemas**: schema documents and schema-validated parsing. This file is the Java binding guide for both. Java type names in the specs appear only in non-normative appendices.

## Why Riffle

- **Values are text, with no escape processing.** After `= `, the text is the value after ASCII horizontal-space trimming and removing one pair of outer quotation marks: there is no type guessing, interpolation, or backslash decoding. `password = a#b"c\d` is exactly `a#b"c\d`.
- **The program decides what a value means.** `port = 8080` is a string until the program asks for an integer, and the spec defines exactly which text each accessor accepts.
- **The first character of a value chooses its form.** `=` single-line text, `~` explicit null, `{` a map, `[` an array, `<` a heredoc. Nothing after `= ` is ever structural.
- **Explicit null, maps, arrays, and strings are the four value kinds.** `nullable ~` is a present value of kind null, distinct from an absent key and from every string.
- **Block comments nest and occupy whole lines**, so you can disable a section that already contains comments.
- **Heredocs hold multiline text with no escaping at all**, including certificates, SQL and scripts.

```riffle
# Comments occupy whole lines
schemaVersion = 1
provider = chatgpt
endpoint = https://example.org/v1?region=eu#primary

capabilities {
    tools = true
    contextWindow = 272000
    temperature = 0.7

    reasoning [
        = low
        = medium
        = high
    ]
}

/#
Disabled for now. Block comments nest.
fallback {
    provider = other
}
#/

systemPrompt < EOF
    You are a careful assistant.
    Paths look like C:\temp\new and that is fine.
    EOF
```

> **A `#` after a value is data.** `name = prod # primary` is the string `prod # primary`. This is the deliberate cost of not requiring escapes: everything after `= ` belongs to the value. Put comments on their own line.

### How it compares

| | Riffle | JSON | YAML 1.2 | TOML 1.0 | StrictYAML |
| --- | --- | --- | --- | --- | --- |
| **Type inference** | None; the program picks an accessor | None; syntax marks each type | Plain scalars resolve through a schema | None; syntax marks each type | None; strings unless a schema says otherwise |
| **Quoting and escaping** | `= text` is single-line text; paired outer `"..."` preserve boundary whitespace or quotation marks; no escapes; heredocs are raw | Strings are always quoted, with backslash escapes | Plain, single-quoted and double-quoted styles | Strings are always quoted; literal strings skip escapes | A restricted subset of YAML's styles |
| **Comments** | Whole-line `#`, nested `/#` … `#/` blocks | None | `#` to end of line | `#` to end of line | `#` to end of line |
| **Multiline strings** | `< EOF` heredocs | `\n` escapes only | Literal and folded block scalars | triple-quoted strings | Literal and folded block scalars |
| **Null** | Explicit `~`, distinct from absence | `null` | `null`/`~` | No null | `null`/`~` |
| **Number precision** | Text is kept exactly; decimals read as exact base-10 | Left to the implementation; often IEEE 754 doubles | Left to the implementation | 64-bit integers; floats are IEEE 754 binary64 | Text is kept until a schema converts it |

Riffle is narrower than these formats. It has no inline collections of any cardinality, no trailing comments, no anchors, aliases or merge keys, and no tags. A Riffle schema is a separate document that says what the values in a configuration file must look like; it never retypes a value, and the text a value holds stays exactly as written.

## Language

### Lines and whitespace
- Files are UTF-8. A byte-order mark at the start is ignored; a BOM anywhere else is an error.
  No string or key can hold U+FEFF; the writer refuses a tree that contains one.
- Line endings are LF or CRLF. A lone carriage return is an error.
- Spaces and tabs separate tokens and indent lines. Outside heredoc content, leading and trailing
  horizontal whitespace on a line is ignored, so any indentation works and trailing spaces are
  never part of a key or value. A heredoc's closer indentation is significant, and trailing
  whitespace on its content lines is preserved.
- Single-line text may hold interior spaces (`displayName = Jane Doe`) and horizontal tabs, but no
  other control character. A value holding CR, `U+FEFF`, or a control character other than tab
  cannot be represented in Riffle 0.1.0; the writer refuses such a tree.
- Blank lines and comment lines are ignored, including inside collections.
- Every entry and array element occupies its own line. A named entry is a key, a space or tab, and
  a value that starts with one of five introducers: `key = text` or paired `key = "text"`
  (single-line text), `key ~` (explicit null), `key < EOF` (heredoc), and `key {` or `key [`
  followed by lines and a matching closer, including when the collection is empty. A line with no
  introducer is `MISSING_ENTRY_DELIMITER`, and so is a key written directly against its introducer
  (`key=x`, `key{`).
- Every collection opener must be the last token on its line apart from horizontal whitespace, and
  its closer must be on its own line. Only a heredoc spans lines for a scalar value.

### Comments
- A comment occupies a whole line: a line whose first non-whitespace character is `#` is ignored.
- A `#` after a value is part of the value. `k = hello #world` has the value `hello #world`, and `url = https://example.org/a#fragment` keeps its fragment.
- A comment cannot follow null, an opener, or a heredoc delimiter: `k ~ # note`, `k { # note`, and `k < EOF # note` are rejected (`TRAILING_TOKENS`). After `= `, `#` is data: `k = v # note` is the string `v # note`, and `k = "v" # note` is the string `"v" # note` because the marks do not form a boundary pair. Put comments on their own line.
- A block comment also occupies whole lines: it opens on a line whose first non-whitespace characters are `/#`, closes one nesting level on a line containing only `#/`, and hides everything between, including invalid Riffle. `k = v /# note #/` is the string `v /# note #/`.
- `//` is never a comment marker: `path//segment` and `a // b` are literal text.

### Root and maps
- The document root is an implicit, insertion-ordered map.
- A named map is declared as `key {` … `}`; a named array uses `key [` and `]`. Empty and nonempty collections use the same block syntax.
- Every collection opener must end its line apart from horizontal whitespace, and its closer must be on its own line. Inline forms such as `{}`, `[]`, `{ }`, `[ ]`, and `{ a = b }` are rejected with `TRAILING_TOKENS`.
- The canonical writer writes every collection, including an empty one, in block form.

### Filling an empty collection
An empty collection is written with its opener and closer on separate lines, exactly like a populated one; a populated collection places its entries or elements between them. These are two separate documents:

Empty:

```riffle
options {
    chatgpt-oauth {
    }
}
```

Populated:

```riffle
options {
    chatgpt-oauth {
        key = Test value
    }
}
```

Arrays work the same way: `tools [` is followed by one element per line, then `]` on its own line. Writing `chatgpt-oauth { key = Test value }`, `tools []`, or `options {}` is rejected with `TRAILING_TOKENS`, because a collection opener must end its line. Text after `= ` is always literal, so `key = {` is the string `{` and `options = {}` is the string `{}`; an array element such as `= name = value` or `= server {` is a literal string, because an array element is not a named entry.

### Keys
- A key matches `[A-Za-z0-9_][A-Za-z0-9_.-]*`: letters, digits, `_`, `-` and `.`, starting with a letter, digit or `_`. Examples: `provider`, `chatgpt-oauth`, `1`, `schema.version`.
- Every key is followed by at least one horizontal space or tab and then its value introducer, which is the first of `= ~ { [ <` on the line. A key cannot be quoted: `"schema.version" = value` has the key span `"schema.version"`, which contains illegal characters, and is `INVALID_KEY`; a line with no introducer, such as `"key"`, is `MISSING_ENTRY_DELIMITER`.
- A dot in a key is a literal dot, not a path separator.
- Keys are always strings and are case-sensitive. Duplicate keys in one map are an error.

### Values
A value is one of four kinds.

| Kind | Syntax | Java 17 type |
| --- | --- | --- |
| string | single-line text `key = text` or `key = "text"`, or a heredoc `key < EOF` | `RiffleString` |
| explicit null | `key ~` | `RiffleNull` |
| map | `key {` … `}` | `RiffleObject` |
| array | `key [` … `]` | `RiffleArray` |

Explicit null is a present value of its own kind: it is distinct from an absent key, from the empty string, and from the string `null`. An absent key is not a value at all.

### Single-line text
- `key = text` trims ASCII space and tab at both ends and preserves interior characters. `key =` (or `key =` followed by only horizontal whitespace) is the empty string.
- After `= `, every character is data. Text may begin or end with `"` and may begin with `@`, `{`, `[`, `}`, `]`, `~`, `<`, `#`, `/`, or `=`: `key = {}` is the string `{}`, and `key = ~` is the string `~`.
- Trim space and tab from both ends. If at least two characters remain and both ends are `"`, remove exactly one character from each end. Do not trim again, and never scan for an interior quote or decode a backslash.
- `=` directly followed by anything but a space or tab is `INVALID_VALUE`: `key =text`, `key ==`, `key ={}`, and the retired operators `key =~`, `key ={`, `key =[`, and `key =< EOF`.
- There is no standalone `"` value introducer and no escape mechanism. `key "text"` is `MISSING_ENTRY_DELIMITER`, and an array element `"text"` is `INVALID_VALUE`.
- `#`, `//` and backslashes are ordinary data.
- A horizontal tab is allowed in single-line text, including at protected boundaries. Other control characters are `INVALID_CHARACTER`.

```riffle
scopedPackage = @scope/name
literalComment = # not a comment
display_name = Jane Doe
padded = "  keeps spaces  "
quoted = "hello"
withQuotes = ""hello""
oneQuote = "
backslashes = \n \t \u0041 \\
tabs = a	b
```

`quoted` holds `hello` because the outer pair is delimited; `withQuotes` holds `"hello"` with its quotation marks; `padded` holds the two boundary spaces on each side; `oneQuote` holds one quotation mark; and `backslashes` holds the backslash sequences literally. The writer emits bare `= text` unless the value has leading or trailing space/tab or at least two characters and both ends are `"`, in which case it adds one outer pair. It never escapes or quotes a key.

### Multiline heredocs
A heredoc starts with `<`, at least one space or tab, and a delimiter token matching `[A-Za-z_][A-Za-z0-9_]*` (`key < EOF`; `key <EOF` is `INVALID_VALUE`). The delimiter closes the value on the first subsequent line that equals it after trimming ASCII horizontal whitespace only.

```riffle
certificate < EOF
    -----BEGIN CERTIFICATE-----
    MIIBszCCAVmgAwIBAgIU...
    -----END CERTIFICATE-----
    EOF
query < EOF
    SELECT * FROM users
    WHERE name LIKE '%\_admin'
    EOF
```

- Content is raw. Backslashes, quotes, `#`, `/#`, `{`, `[`, `@`, nested-looking heredoc operators and every other character are literal, and no line inside is a comment or an entry.
- Only ASCII space and tab may surround the closer. A delimiter line with any other character, such as a non-breaking space or a different case, is content; a block whose only delimiter-like line is one of those is `UNTERMINATED_STRING`.
- The closer's indentation is removed from every content line. A line that does not start with exactly that indentation is an `INVALID_INDENTATION` error, and tabs and spaces are not interchangeable. Whitespace-only lines shorter than the indentation become empty.
- Trailing whitespace is preserved, and lines join with LF whatever the file's line endings.
- There is no newline after the last line. To end the value with one, leave an empty last line.
- A content line that is exactly the chosen delimiter cannot occur inside that heredoc; choose another delimiter such as `EOF1`. The canonical writer selects the first of `EOF`, `EOF1`, `EOF2`, … that does not collide with any content line.
- An opener immediately followed by its closer represents the empty string. A heredoc is a string spelling, not a separate kind; there is no delimiter metadata.

### Arrays
An array holds one value per line, each starting with one of the five introducers. Inside an array, an element such as `= name = value` or `= server {` is a single-line string element, not a named entry:

```riffle
values [
    = hello
    = 123
    = "  padded  "
    ~
    {
        name = example
    }
    [
        = one
        = two
    ]
]
```

### Rejected forms

| Rejected | Write instead |
| --- | --- |
| `key : value` / `key : {` / `key : {}` | `key = value` / `key {` then `}` / `key {` then `}` |
| `key {}` / `key []` | `key {` then `}` / `key [` then `]` on separate lines |
| `key value` / `key` | `key = value` or `key =` |
| `key= value` / `key{` / `key~` / `"key" = value` | a space or tab between an unquoted key and its value |
| `x =foo`, `x =+`, `x ="text"` | `x = foo`, `x = +`, `x = "text"` |
| `x "text"` / array `"text"` | `x = text` or `x = "text"` / `= text` or `= "text"` |
| `x =~` / `x ={` / `x =[` / `x =< EOF` | `x ~` / `x {` / `x [` / `x < EOF` |
| `x { a = b }` / `x [ = a ]` | the entries or elements on following lines |
| `x { }` / `x [ ]` | `x {` then `}` / `x [` then `]` on separate lines |
| `{` / `[]` at the root | the implicit root map with named entries |
| `x <EOF` / `x << EOF` / `x < "EOF"` / `x < A-B` | `x < EOF` with a valid delimiter token |
| `x < EOF extra` | the opener alone on its line |
| `port = @int 8080` | `port = 8080` |
| `x {} y = 2` | one entry per line |
| a value holding CR, `U+FEFF`, or a control character other than tab | no Riffle 0.1.0 spelling exists; the writer refuses the tree |
| a lone CR | LF or CRLF |
| a trailing comment after a value | the comment on its own line |

### Limits
- Java parsing (including schema loading), writing, validation, defaults, and Java conversion use
  `RiffleOptions.DEFAULT`, the portable nesting limit of **256** (spec §12). Pass
  `RiffleOptions.maxDepth(n)` with `0 <= n <= 256` for a lower limit; a larger value throws
  `IllegalArgumentException`. Traversal is iterative; exceeding the limit gives
  `RESOURCE_LIMIT_EXCEEDED` when parsing and `IllegalArgumentException` elsewhere.
- Parsing and writing keep time and memory proportional to the document; there is no mandatory
  document-size limit. Bound untrusted input yourself, with a size check before `parse(Path)` or
  a bounded `Reader`.
- A schema pattern has a pattern size of at most 100,000 (SCHEMA_SPEC.md §14). A pattern beyond it,
  such as nested `{100}` quantifiers, is an `INVALID_PATTERN` load problem; the 1000-repeat cap below
  applies to each individual quantifier. Groups may nest at most 100 levels.
- A heredoc, explicit null, comments, and strings are leaf values: they do not add a nesting level.
  The implicit root map is depth zero, and every explicit map or array block below it, including an
  empty or comment-only block, adds one nesting level.

## Java API

```java
import io.github.dhoard.riffle.*;
import java.math.BigDecimal;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;

RiffleObject profile = Riffle.parseOne(Path.of("profile.riffle"));

String provider = profile.getString("provider");
RiffleObject capabilities = profile.getObject("capabilities");
int contextWindow = capabilities.getInt("contextWindow");
boolean tools = capabilities.getBoolean("tools");
BigDecimal temperature = capabilities.getDecimal("temperature");
List<String> reasoning = capabilities.getArray("reasoning").values().stream()
        .map(RiffleValue::asString)
        .toList();

int retries = profile.find("retries").map(RiffleValue::asInt).orElse(3);

String canonical = Riffle.writeOne(profile);
```

### Values
- `RiffleValue` is sealed: `RiffleObject`, `RiffleArray` (together `RiffleContainer`), `RiffleString`, and `RiffleNull`.
- Values are immutable and thread-safe. Maps keep insertion order; arrays keep element order.
- Equality includes the kind and ignores source locations; map order does not affect equality, array order does. All `RiffleNull` values are equal to one another and distinct from every string, map, array, and absent member. String equality is exact, so `1.0` and `1.00` are different strings. They compare equal only after `asDecimal()`.

### Parsing and writing
- `Riffle.parse` accepts a `String`, a `Reader` (which it does not close), or a UTF-8 `Path`, and returns a non-empty `List<RiffleObject>` of documents; `Riffle.parseOne` requires exactly one. A standalone `---` line separates documents at root depth; it is content inside heredocs and block comments.
- `Riffle.write` takes a non-empty `List<? extends RiffleContainer>` and returns canonical stream text; `Riffle.writeOne` serializes one root map. Parsing the output yields equal documents. An array cannot be a root, and an empty document list is refused, both with `IllegalArgumentException`.
- Canonical output is UTF-8 without a BOM, uses LF and four-space indentation, and drops comments and blank lines. It is byte-exact; see the [conformance suite](../../conformance/README.md).
- The writer picks the first form that fits each string: empty string as `=`; heredoc for representable multiline text (choosing the first noncolliding delimiter from `EOF`, `EOF1`, `EOF2`, …); otherwise single-line text as bare `= text`, or paired `= "text"` when the value begins or ends with space or tab or has at least two characters and begins and ends with `"`. There is no escaping. A value holding CR, `U+FEFF`, or a control character other than tab makes the writer throw `IllegalArgumentException` with the message `a string holds a character that cannot be represented in Riffle 0.1.0`. Explicit null is written `~`, maps and arrays `{` and `[`.

### Access
- `get(key)` for a required key, `find(key)` for an optional one, `entries()` for the map.
- `get(index)`, `size()` and `values()` for arrays.
- `RiffleObject` and `RiffleArray` also provide typed getters: `getString`, `getInt`, `getLong`, `getDecimal`, `getBoolean`, `getObject`, `getArray`, and `getNull`. They are shorthand for `get(key).asX()` or `get(index).asX()` and have the same errors, paths, and source locations.
- Explicit null is present. `find(key)` returns a present `RiffleValue` whose `isNull()` is true, `exists(key)` is true, and `getNull(key)`/`asNull()` succeed. Reading a key or index through an explicit null value reports `WRONG_KIND`.

```java
RiffleArray ports = root.getArray("ports");
int firstPort = ports.getInt(0);
String name = root.getString("name");
RiffleObject nested = root.getObject("nested");
```

- `RiffleAccessor` reads one object by absolute path. `/` is the accessor's root, a slash segment is always a map key, and brackets always select a zero-based array element: `/settings/0` is the key `0`, while `/settings[0]` is an index. Dots are ordinary key characters, so `/schema.version` is one key. This is the same syntax diagnostics and conformance fixtures use (spec §10.1).

```java
RiffleAccessor accessor = new RiffleAccessor(root);
String host = accessor.getString("/servers[0]/host");
int port = accessor.getInt("/servers[1]/port");
int value = accessor.getInt("/matrix[0][1]");
String version = accessor.getString("/schema.version");

RifflePath path = RifflePath.root().key("servers").index(0).key("host");
assert host.equals(accessor.getString(path));
```

- Every `RiffleAccessor` method has a `String` overload and a `RifflePath` overload. `get` and the typed getters report an absent member, a wrong kind, an invalid path, or an out-of-range index as a `RiffleAccessException`. `find` and `exists` treat only an absent member as empty or false; every other error is still reported. A path is validated in full before the value tree is touched, so `/absent[]` is an invalid path rather than a missing member. Indexes run from `0` through `2147483647`.
- A parsed value carries its document path and location, so an error from a subtree accessor names the value where it sits in the original document. A value tree built in code has no such metadata; its errors name the path relative to the accessor.

> **Breaking diagnostic change:** path text is now absolute slash-and-bracket notation. `servers[0].host` is now `/servers[0]/host`, the root is `/` instead of `(root)`, and a key that holds a dot is now written literally, so `"schema.version"` is now `/schema.version`. Accessors that read values are unaffected; only the rendered path text changed.

### Conversions
Every conversion is strict and follows spec §13. The match is against the whole string, however the value was written, so `port = 8080`, `port = "8080"`, and a heredoc containing `8080` all read as 8080. Explicit null is not a string: every string, number, boolean, map, and array conversion rejects it as `WRONG_KIND`, not `INVALID_FORMAT`.

| Conversion | Accepts | Range |
| --- | --- | --- |
| `asString()` | any string | |
| `asLong()` | `-?(0\|[1-9][0-9]*)` | signed 64-bit |
| `asInt()` | `-?(0\|[1-9][0-9]*)` | signed 32-bit |
| `asDecimal()` | `-?(0\|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?` | normalized exponent in `[-2147483647, 2147483648]` |
| `asBoolean()` | `true` or `false` | |
| `asObject()`, `asArray()` | a map or an array | |
| `asNull()` | explicit null | |

- Rejected for numbers: `+5`, `05`, `1_000`, `0x10`, `" 5"`, `.5`, `1.`, `NaN` and `Infinity`.
- `asDecimal()` accepts `12`, while `asInt()` and `asLong()` reject `12.0`.
- `asDecimal()` returns an exact `BigDecimal` normalized with `stripTrailingZeros()`, and never passes through binary floating point.
- Rejected for booleans: `True`, `yes` and `1`.

Each conversion has a predicate that never throws and is true exactly when the conversion succeeds: `isString()`, `isInt()`, `isLong()`, `isDecimal()`, `isBoolean()`, `isObject()`, `isArray()`, `isNull()`.

### Opt-in native Java conversion
`RiffleJavaValues` is an explicit bridge to ordinary Java collections and scalars.

```java
Map<String, Object> nativeProfile = RiffleJavaValues.toJava(profile);
String nativeProvider = (String) nativeProfile.get("provider");
List<?> nativeReasoning = (List<?>) RiffleJavaValues.toJava(capabilities.getArray("reasoning"));

RiffleObject restored = RiffleJavaValues.fromJava(nativeProfile);
RiffleValue port = RiffleJavaValues.fromJava((Object) 8080);
```

| Riffle | `toJava` result |
| --- | --- |
| string | `String` |
| explicit null | Java `null` |
| map | unmodifiable, insertion-ordered `Map<String, Object>` |
| array | unmodifiable `List<Object>` |

`toJava` maps explicit null to Java `null` at the value boundary and retains it inside maps and lists. `fromJava` accepts `null` as explicit Riffle null, along with `String`, `Integer`, `Long`, `BigDecimal`, `Boolean`, `Map` with `String` keys, and `List`. Numbers and booleans become canonical text that the matching accessor accepts. Map entries and list positions holding null are retained in both directions; the `toJava(RiffleObject)` overload still returns a non-null Java map for a root map. `fromJava` rejects unsupported types and cycles with `IllegalArgumentException`; an optional `RiffleOptions` cap can also bound nesting. Source locations and paths are lost in a round trip.

### Errors
- `RiffleParseException` reports invalid documents. It carries a stable `RiffleError` category, a location, and a message of the form `location: reason`.
- `RiffleAccessException` reports a value that is missing or cannot be read as requested, with the key path and source location. `category()` returns a stable `RiffleAccessError`:

| Category | Meaning |
| --- | --- |
| `MISSING` | a required key or index is absent |
| `WRONG_KIND` | the wrong value kind was requested: a string was requested from a map, array, or explicit null (or the reverse), or a key/index was read through explicit null |
| `INVALID_FORMAT` | the string does not match the requested grammar |
| `OUT_OF_RANGE` | the string matches the grammar but is outside the range |
| `INVALID_VALUE` | an application-defined conversion failed |
| `INVALID_PATH` | a path is not an addressable absolute path |

- Parse and access messages never include scalar values. Schema problems may quote schema
  constraints, but never values from the data document, so configuration secrets do not reach logs.
- A schema adds two more failure types, `RiffleSchemaException` for a broken schema and
  `RiffleValidationException` for invalid configuration, each carrying an ordered list of `RiffleProblem`
  values; see [Schemas](#schemas).
- Construction errors are `IllegalArgumentException`s; I/O failures are `IOException`s. Malformed UTF-8 in a file is a parse error with category `INVALID_UTF8`.

### Constructing values
`RiffleObject.of(Map)`, `RiffleArray.of(List)`, `RiffleString.of(String)`, and `RiffleNull.of()` (or `RiffleNull` values produced by parsing/defaults). Text containing U+0000 or an unpaired surrogate is rejected, as is a key outside the key pattern above, so a value built in code can always be written as a document that parses again. Explicit null is a present value; omitted map entries are not.

### Application-specific types
Conversions for durations, URIs, colors or enums belong in the application as functions over `asString()`. Throw `new RiffleAccessException(value, reason)` to report them in the same form as Riffle's own errors; the category is `INVALID_VALUE`.

## Schemas

A **schema** is a Riffle document that says what a configuration document must look like: which keys it may
hold, what each value may be, which members are optional, and which combinations are allowed. Validating
against a schema never changes a value and never stops at the first mistake: it reports every problem in one
deterministic order, and each problem names a category, a path, and a line.

[`examples/service.schema.riffle`](../../examples/service.schema.riffle) is the schema SCHEMA_SPEC.md §2 works
through; three members of it:

```riffle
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
env {
    type = map
    optional = true
    keyPattern = [A-Z_][A-Z0-9_]*
    otherKeys {
        type = string
    }
}
```

A node says which kind it is with `type` - `string`, `integer`, `decimal`, `boolean`, `null`, `map`, `array`,
`ref`, `taggedUnion`, `kindUnion`, or `any` - and constrains it with the keywords that belong to that type:
`minLength`, `pattern`, `values`, `notBlank` for a string; `min`, `max`, `minExclusive` for a number; `keys`,
`otherKeys`, `keyPattern`, `minKeys`, `rules` for a map; `items`, `minItems`, `unique`, `uniqueKey` for an
array; `null` has no keywords and accepts only explicit null. `any` accepts all four value kinds, including
explicit null. A `kindUnion` may declare `string`, `map`, `array`, and `null` alternatives, selecting the
one matching the value's kind; a scalar, map, array, or tagged-union node rejects explicit null as
`WRONG_KIND`, and a `null` node rejects every non-null kind. A member node may add `optional = true` and a
`default` (the default may be explicit null, written `default ~`); an entry present with explicit null is present
and keeps its value. `definitions` holds reusable nodes addressed by `type = ref`, and `rules` say what one
member cannot say alone, such as `atMostOne`, `requires`, or `memberOf`. A `keyPattern` or `pattern` is
matched by the I-Regexp engine of SCHEMA_SPEC.md §6, whole-string, and never by `java.util.regex`; `\p{…}`
uses the generated Unicode 17.0.0 table (`UnicodeCategories`), never `Character.getType` of the running JDK. The whole
vocabulary is in [`SCHEMA_SPEC.md`](../../SCHEMA_SPEC.md).

```java
import io.github.dhoard.riffle.*;
import java.nio.file.Path;
import java.util.List;

RiffleSchema schema = RiffleSchema.parse(Path.of("examples/service.schema.riffle"));

// choose a nesting limit lower than the portable 256
RiffleOptions options = RiffleOptions.maxDepth(128);
RiffleObject bounded = Riffle.parseOne(text, schema, options);

// parse and validate in one step; an invalid document throws
RiffleObject service = Riffle.parseOne(Path.of("service.riffle"), schema);

// or validate a document you already hold and read every problem
List<RiffleProblem> problems = schema.validate(Riffle.parseOne(Path.of("examples/service.riffle")));
for (RiffleProblem problem : problems) {
    System.err.println(problem);
}

// defaults are a separate operation, because validation never inserts anything
RiffleObject filled = schema.applyDefaults(Riffle.parseOne("name = gateway\nurl = https://example.org/x\n"));
```

`examples/service.riffle` is invalid against that schema, and the loop above prints:

```
examples/service.riffle:1:8: /port: expected at least 1
examples/service.riffle:5:5: /env/region: the key does not match the pattern `[A-Z_][A-Z0-9_]*`
examples/service.riffle:6:5: /env/lower_key: the key does not match the pattern `[A-Z_][A-Z0-9_]*`
examples/service.riffle:8:1: /extra: is not a declared key
examples/service.riffle:1:1: /name: is required
examples/service.riffle:1:1: /: at most one of `command`, `url` may be present
```

- The categories are the stable ones listed in SCHEMA_SPEC.md §10. The category, path, line, and the number of
  problems are normative; the column and the wording of a reason are not. Paths render in the syntax of
  LANGUAGE_SPEC.md §10.1, and the root is `/`.
- `RiffleSchema` is immutable and thread-safe, so one schema can validate every document a program reads. The
  three forms load one schema - a `String`, a `Reader` (which it does not close), or a UTF-8 `Path` - and the
  same three forms parse a document. A broken schema is a `RiffleSchemaException`; invalid configuration is a
  `RiffleValidationException`; both carry the same ordered problem list.
- Loading a schema is three phases - the version, then structure against the meta-schema, then semantics - and
  a failing phase stops the later ones. A problem in a schema document names a path **in the schema**, such as
  `/root/keys/port/default`, not a path in any configuration file.
- `applyDefaults` inserts an absent optional member's `default` after the entries the document already had, in
  the order the schema declares them, and recurses into the values it inserted. An entry present with explicit
  null is not absent and is never replaced by a default; an inserted null default has no location or children.
  It inserts nothing into a document that has any problem, and it never reorders, removes, or coerces an
  entry that was present.
- A reason may quote schema text - a bound, an allowed value, a case name - but no category, path beyond the
  keys it names, or reason ever holds a value from a configuration document: `port: expected at least 1`,
  never `port: 0 is less than 1`.
- Three portable limits belong to schema patterns (SCHEMA_SPEC.md §14). A range quantifier whose maximum count exceeds 1000, such as
  `a{0,1001}`, is rejected (`INVALID_PATTERN`), because patterns are matched by a Thompson engine that never
  backtracks; a pattern whose pattern size exceeds 100,000 is rejected for the same
  category, so nested quantifiers cannot exhaust the loader; and groups nested more than 100 levels are rejected
  so parser recursion cannot exhaust the stack. These pattern limits are separate from Java
  tree nesting, which is limited to the portable 256 levels; pass `RiffleOptions.maxDepth(n)` for a
  lower limit.

## Conformance

The shared language and schema fixtures live in [`conformance/`](../../conformance/README.md). The Java
runners discover every manifest case at runtime and reject any manifest field they do not know.

```shell
./mvnw test -Dtest=ConformanceTest
./mvnw test -Dtest=SchemaConformanceTest
```

The schema suite also pins the meta-schema of SCHEMA_SPEC.md §15: the shipped resource, the fixture copy,
and the specification text are byte-identical, and that meta-schema validates itself.

## Editor support

The Sublime Text package is maintained in [`editors/sublime/`](../../editors/sublime/README.md); it is
repository tooling, not part of the Java module.

## Portability

Host-language mappings for Go, Rust, Python, JavaScript, C and C++ are in
[Appendix B of the specification](../../LANGUAGE_SPEC.md#appendix-b-informative-host-language-mappings-non-normative).

## Build

Requires JDK 17+ and Maven 3.9+ (the Maven wrapper pins Maven 3.9.9).

```shell
./mvnw clean verify
```

From the repository root, `./build.sh --java-only` runs the same Maven verification and reports the
unit tests and both conformance suites separately. `JAVA_HOME` selects the JDK.

Formatting is enforced during `verify` by Spotless using Palantir Java Format; run
`./mvnw spotless:apply` after editing Java sources. The `release` profile adds signing and publishing.
Main sources have no runtime dependencies. Tests use JUnit 6 and AssertJ.

`verify` also builds Javadoc with full doclint and enforces JaCoCo coverage floors: 98% of
instructions and lines, 95% of branches, 99% of methods, and 100% of classes.

> **External configuration dependency:** `../../.centralia/build.riffle` is CI configuration consumed by
> an external Centralia installation, not a repository-owned Riffle document read by this parser or
> by `./build.sh`. It intentionally remains in the older colon-prefixed collection syntax because
> the installed consumer has not been verified to accept the current value-introducer grammar; migrating
> it blindly would break external CI. It must not be treated as a live compatibility requirement of
> this repository's parser. Migrate it only after the external Centralia consumer is verified to
> accept the new grammar.

## Scope and limitations
- Human-authored application configuration only; not a data interchange or protocol format.
- No type inference in the language itself: a schema constrains values from outside the language and never
  retypes them.
- No variable expansion, include, merge, substitution or computation.
- Comments, blank lines and original quoting are not preserved by the canonical writer.
- Native conversions drop source metadata and do not provide POJO/record binding, reflection mapping, or
  application object construction.
- `Riffle.write(Path, …)` / `writeOne(Path, …)` truncate the file and then write it, so an interrupted write can
  leave a partial document; write a temporary file and move it if that matters.
- For a stream with different schemas per document, use `Riffle.validateDocuments` and
  `Riffle.applyDefaultsDocuments` with a positional `List<RiffleSchema>`, a single schema for all
  documents, or a `RiffleSchemaSelector` choosing from `(documentIndex, document)`. Problems are
  `RiffleDocumentProblem` values carrying the zero-based document index;
  `RiffleStreamValidationException` reports all document-indexed failures atomically.
- A schema constrains the four value kinds: strings, explicit null, maps, and arrays. It has no dates,
  durations, or enum kind, it cannot reach across documents, and it never coerces a value into another kind.
  Schema version 0.1.0 has no extension mechanism, and an unknown keyword is a problem rather than a thing to
  ignore.
- Version 0.1.0 is unreleased; the language, the schemas, and the API may still change.

## License

MIT, see [LICENSE](../../LICENSE).
