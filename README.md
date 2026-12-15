# Riffle

**Riffle 0.1.0** is a small, deterministic, line-oriented configuration language built on one principle: **the text you write is exactly the text the program receives.** Java 17 is the reference implementation in this repository, but the language is defined independently of Java.

[`LANGUAGE_SPEC.md`](LANGUAGE_SPEC.md) is the normative specification of the language for every implementation, and [`SCHEMA_SPEC.md`](SCHEMA_SPEC.md) is the normative specification of **schemas**: schema documents and schema-validated parsing. This file is the Java binding guide for both. Java type names in the specs appear only in non-normative appendices.

## Why Riffle

- **Values are literal text to the end of the line.** After `= `, the text is exactly the value: there is no type guessing and no string interpolation. `password = a#b"c\d` is exactly `a#b"c\d`.
- **The program decides what a value means.** `port = 8080` is a string until the program asks for an integer, and the spec defines exactly which text each accessor accepts.
- **Explicit null, maps, arrays, and strings are the four value kinds.** `nullable =~` is a present value of kind null, distinct from an absent key and from every string.
- **Block comments nest and occupy whole lines**, so you can disable a section that already contains comments.
- **Heredocs hold multiline text with no escaping at all**, including certificates, SQL and scripts.

```riffle
# Comments occupy whole lines
schemaVersion = 1
provider = chatgpt
endpoint = https://example.org/v1?region=eu#primary

capabilities ={
    tools = true
    contextWindow = 272000
    temperature = 0.7

    reasoning =[
        = low
        = medium
        = high
    ]
}

/#
Disabled for now. Block comments nest.
fallback ={
    provider = other
}
#/

systemPrompt =<< EOF
    You are a careful assistant.
    Paths look like C:\temp\new and that is fine.
    EOF
```

> **A `#` after a value is data.** `name = prod # primary` is the string `prod # primary`. This is the deliberate cost of not requiring escapes: everything after `= ` belongs to the value. Put comments on their own line.

### How it compares

| | Riffle | JSON | YAML 1.2 | TOML 1.0 | StrictYAML |
| --- | --- | --- | --- | --- | --- |
| **Type inference** | None; the program picks an accessor | None; syntax marks each type | Plain scalars resolve through a schema | None; syntax marks each type | None; strings unless a schema says otherwise |
| **Quoting and escaping** | Values are bare and literal; quotes only for edge cases; heredocs are raw | Strings are always quoted, with backslash escapes | Plain, single-quoted and double-quoted styles | Strings are always quoted; literal strings skip escapes | A restricted subset of YAML's styles |
| **Comments** | Whole-line `#`, nested `/#` … `#/` blocks | None | `#` to end of line | `#` to end of line | `#` to end of line |
| **Multiline strings** | `=<< EOF` heredocs | `\n` escapes only | Literal and folded block scalars | triple-quoted strings | Literal and folded block scalars |
| **Null** | Explicit `=~`, distinct from absence | `null` | `null`/`~` | No null | `null`/`~` |
| **Number precision** | Text is kept exactly; decimals read as exact base-10 | Left to the implementation; often IEEE 754 doubles | Left to the implementation | 64-bit integers; floats are IEEE 754 binary64 | Text is kept until a schema converts it |

Riffle is narrower than these formats. It has no inline nonempty collections, no trailing comments, no anchors, aliases or merge keys, and no tags. A Riffle schema is a separate document that says what the values in a configuration file must look like; it never retypes a value, and the text a value holds stays exactly as written.

## Language

### Lines and whitespace
- Files are UTF-8. A byte-order mark at the start is ignored; a BOM anywhere else is an error.
  The writer escapes U+FEFF inside values, so such a value still round-trips; a key cannot hold it.
- Line endings are LF or CRLF. A lone carriage return is an error.
- Spaces and tabs separate tokens and indent lines. Outside heredoc content, leading and trailing
  horizontal whitespace on a line is ignored, so any indentation works and trailing spaces are
  never part of a key or value. A heredoc's closer indentation is significant, and trailing
  whitespace on its content lines is preserved.
- A bare value may hold interior spaces (`displayName = Jane Doe`) but not a tab: a tab is a control
  character, so a value that holds one is quoted (`"a\tb"`) or written as a heredoc, and a bare
  one is `INVALID_CHARACTER`.
- Blank lines and comment lines are ignored, including inside collections.
- Every entry and array element occupies its own line. A named entry is always `key = value`: a
  string uses the ordinary `=` with a required space (`key = value`), explicit null uses `=~`, a
  heredoc opens with `=<<`, an empty collection uses `={}` or `=[]`, and a block collection uses
  `={` or `=[` followed by lines and a matching closer. A colon or missing `=` is
  `MISSING_ENTRY_DELIMITER`; a bare key and its `=` must be separated by horizontal whitespace.
- A nonempty collection's opener must be the last token on its line and its closer must be on its
  own line; an empty collection may also be written as an empty block. Only a heredoc spans lines.

### Comments
- A comment occupies a whole line: a line whose first non-whitespace character is `#` is ignored.
- A `#` after a value is part of the value. `k = hello #world` has the value `hello #world`, and `url = https://example.org/a#fragment` keeps its fragment.
- Because a comment cannot follow a value, `k = "v" # note` and `k ={} # note` are rejected (`TRAILING_TOKENS`). Put the comment on its own line.
- A block comment also occupies whole lines: it opens on a line whose first non-whitespace characters are `/#`, closes one nesting level on a line containing only `#/`, and hides everything between, including invalid Riffle. `k = v /# note #/` is the string `v /# note #/`.
- `//` is never a comment marker: `path//segment` and `a // b` are bare strings.

### Root and maps
- The document root is an implicit, insertion-ordered map.
- A named map is declared as `key ={}` (inline empty), `key ={` … `}`, or an empty block; a named array uses the same forms with `=[` and `]`. Every entry uses the `=` introducer.
- An empty map may be written `={}` or as `={` and `}` on separate lines; a nonempty map is written in block form.
- Nonempty collections are never written inline, and the canonical writer writes empty ones as `={}` or `=[]`.

### Filling an empty collection
An empty collection may be written inline or as an empty block; a populated one is written in block form. The writer normalizes an empty block to the inline form. Turning an empty collection into a populated one moves the content onto its own lines. These are two separate documents:

Empty:

```riffle
options ={
    chatgpt-oauth ={}
}
```

Populated:

```riffle
options ={
    chatgpt-oauth ={
        key = Test value
    }
}
```

Arrays work the same way: `tools =[]` becomes `tools =[`, one element per line prefixed with `=`, then `]`. Writing `chatgpt-oauth ={ key = Test value }` is rejected, because a nonempty collection cannot be inline. A literal string after `= ` is always bare text when it starts with `{` or `[`, because the collection opener must be contiguous with `=` (`key = {` is the string `{`); an array element such as `= name = value` or `= server ={` is a literal string, because an array element is not a named entry.

### Keys
- A key matches `[A-Za-z0-9_][A-Za-z0-9_.-]*`: letters, digits, `_`, `-` and `.`, starting with a letter, digit or `_`. Examples: `provider`, `chatgpt-oauth`, `1`, `schema.version`.
- A key may be written **quoted**, but quoting changes only the spelling: the decoded text must match the same pattern, so `"schema.version" = value` names the key `schema.version`, `"items" =[]` names `items`, while `"display name" = value` and `"" = value` are errors.
- Every key is followed by at least one horizontal space or tab and then `=`. The introducer is the first `=` of a bare key's content.
- Canonical output never quotes a key: `"schema.version" = value` is written `schema.version = value`, and `"items" =[]` is written `items =[]`.
- A dot in a key is a literal dot, not a path separator.
- Keys are always strings and are case-sensitive. Duplicate keys in one map are an error, and a bare spelling collides with the quoted spelling of the same text.

### Values
A value is one of four kinds.

| Kind | Syntax | Java 17 type |
| --- | --- | --- |
| string | `key = text`, `key = "text"`, or a heredoc `key =<< EOF` | `RiffleString` |
| explicit null | `key =~` | `RiffleNull` |
| map | `key ={}` or `key ={` … `}` | `RiffleObject` |
| array | `key =[]` or `key =[` … `]` | `RiffleArray` |

Explicit null is a present value of its own kind: it is distinct from an absent key, from the empty string, and from the string `null`. An absent key is not a value at all.

### Bare strings
- `key = text` trims horizontal whitespace at both ends and preserves interior whitespace. `key =` (or `key =` followed by only horizontal whitespace) is the empty string.
- After `= `, a value whose first character is not `"` is a bare string; no other prefix is reserved in that position. Strings beginning with `@`, `{`, `[`, `}`, `]`, `~`, `<`, `#`, `/`, or `=` are emitted bare by the canonical writer and parse back identically. A collection or null operator is recognized only when contiguous with `=` immediately after the key, as in `key ={`, `key =[`, `key =~`, or `key =<<`.
- A missing separator space after the ordinary `=` (`key =text`, `key ={` only when meant as a collection) is rejected: `key = text` needs the space for a string, while `key ={` is the map opener.
- `#`, `//` and backslashes are ordinary data.
- Control characters are invalid in a bare string; quote and escape them.

### Quoted strings
- A quoted **value** is EOL-delimited: its opening and closing `"` are the first and last quotes on the line, after trimming trailing whitespace. Interior `"` characters are literal data; `\"` is still accepted and means the same thing. A closing quote is required on the line, and nothing but whitespace may follow it.
- A one-character double-quote string is written as three consecutive `"` characters after `= `, with no triple-quote special case: the first and last are delimiters and the middle one is data.
- Escapes are exactly `\"`, `\\`, `\n`, `\r`, `\t`, `\b`, `\f` and `\uXXXX` with surrogate pairs handled correctly.
- Invalid escapes, isolated surrogates, `\u0000`, unclosed quotes and literal control characters are errors.
- Quoted **keys** close at their first unescaped `"`, followed by required horizontal whitespace and `=`. An interior quote in a key must be written `\"`, and a key written that way is always an error: a quote is outside the key pattern above.

```riffle
scopedPackage = "@scope/name"
literalComment = "# not a comment"
display_name = Jane Doe
padded = "  keeps spaces  "
a = "He said "hello""
b = "He said \"hello\""
```

Both `a` and `b` above decode to `He said "hello"`. The writer removes quotes that are not needed, so `Jane Doe` is written bare, and it never quotes a key.

### Multiline heredocs
A heredoc starts with the contiguous operator `=<<`, optional horizontal whitespace, and a delimiter token matching `[A-Za-z_][A-Za-z0-9_]*`. The delimiter closes the value on the first subsequent line that equals it after trimming ASCII horizontal whitespace only.

```riffle
certificate =<< EOF
    -----BEGIN CERTIFICATE-----
    MIIBszCCAVmgAwIBAgIU...
    -----END CERTIFICATE-----
    EOF
query =<< EOF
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
An array holds one value per line, each prefixed with `=`. Inside an array, an element such as `= name = value` or `= server ={` is a literal string element, not a named entry:

```riffle
values =[
    = hello
    = 123
    ={
        name = example
    }
    =[
        = one
        = two
    ]
]
```

### Rejected forms

| Rejected | Write instead |
| --- | --- |
| `key : value` / `key : {` / `key : {}` | `key = value` / `key ={` / `key ={}` |
| `key {}` / `key []` / `key {` / `key [` | `key ={}` / `key =[]` / `key ={` / `key =[` |
| `key value` / `key` / a triple-quote raw opener | `key = value`, `key =`, or a heredoc `key =<< EOF` |
| `key= value` / `key=~` / `"key"= value` | a space or tab before `=` |
| `x =foo`, `x =+`, `x ="text"` | `x = foo`, `x = +`, `x = "text"` |
| `x ={ a = b }` | the map entries on following lines |
| `x =[ = a ]` | the array elements on following lines |
| `x ={ }` / `x =[ ]` | `x ={}` / `x =[]` or a block with no interior spaces |
| `{` / `[]` at the root | the implicit root map with named entries |
| `x { a : b }` | the map on following lines |
| `x =<<-EOF` / `x =<< "EOF"` / `x =<< A-B` | `x =<< EOF` with a valid delimiter token |
| `x =<< EOF extra` | the opener alone on its line |
| `port = @int 8080` | `port = 8080` |
| `pkg = @scope/name` | `pkg = "@scope/name"` is also valid, but `@` needs no quoting after `= ` |
| `x ={} y = 2` | one entry per line |
| triple-quote raw blocks | a heredoc (`=<< EOF`) or quoted `\n` escapes |
| a lone CR | LF or CRLF |
| a trailing comment after a value | the comment on its own line |

### Limits
- Java parsing (including schema loading), writing, validation, defaults, and Java conversion use
  `RiffleOptions.DEFAULT`, a nesting cap of **100**. Pass `RiffleOptions.maxDepth(n)` to choose
  another cap, or `RiffleOptions.UNBOUNDED` to remove it. Traversal is iterative; exceeding a cap gives
  `RESOURCE_LIMIT_EXCEEDED` when parsing and `IllegalArgumentException` elsewhere.
- Parsing and writing keep time and memory proportional to the document; there is no mandatory
  document-size limit. Bound untrusted input yourself, with a size check before `parse(Path)` or
  a bounded `Reader`.
- A schema pattern compiles to at most 10,000 matcher states. A pattern that expands past that bound,
  such as nested `{100}` quantifiers, is an `INVALID_PATTERN` load problem; the 1000-repeat cap below
  applies to each individual quantifier. Groups may nest at most 100 levels.
- A heredoc and explicit null are leaf values: neither adds a nesting level. The root map itself and
  empty inline collections also do not add one.

## Java API

```java
import io.github.dhoard.riffle.*;
import java.math.BigDecimal;
import java.nio.file.Path;
import java.util.List;
import java.util.Map;

RiffleObject profile = Riffle.parse(Path.of("profile.riffle"));

String provider = profile.getString("provider");
RiffleObject capabilities = profile.getObject("capabilities");
int contextWindow = capabilities.getInt("contextWindow");
boolean tools = capabilities.getBoolean("tools");
BigDecimal temperature = capabilities.getDecimal("temperature");
List<String> reasoning = capabilities.getArray("reasoning").values().stream()
        .map(RiffleValue::asString)
        .toList();

int retries = profile.find("retries").map(RiffleValue::asInt).orElse(3);

String canonical = Riffle.write(profile);
```

### Values
- `RiffleValue` is sealed: `RiffleObject`, `RiffleArray` (together `RiffleContainer`), `RiffleString`, and `RiffleNull`.
- Values are immutable and thread-safe. Maps keep insertion order; arrays keep element order.
- Equality includes the kind and ignores source locations; map order does not affect equality, array order does. All `RiffleNull` values are equal to one another and distinct from every string, map, array, and absent member. String equality is exact, so `1.0` and `1.00` are different strings. They compare equal only after `asDecimal()`.

### Parsing and writing
- `Riffle.parse` accepts a `String`, a `Reader` (which it does not close), or a UTF-8 `Path`, and returns the root map.
- `Riffle.write` returns the canonical document; parsing it yields an equal value. An array cannot be a root, so writing one is an `IllegalArgumentException`.
- Canonical output is UTF-8 without a BOM, uses LF and four-space indentation, and drops comments and blank lines. It is byte-exact; see the [conformance suite](conformance/README.md).
- The writer picks the first form that fits each string: bare, then a heredoc for representable multiline text (choosing the first noncolliding delimiter from `EOF`, `EOF1`, `EOF2`, …), then a single-line quoted string. Explicit null is written `=~`, and empty strings are written with `=` alone.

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

[`examples/service.schema.riffle`](examples/service.schema.riffle) is the schema SCHEMA_SPEC.md §2 works
through; three members of it:

```riffle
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
env ={
    type = map
    optional = true
    keyPattern = "[A-Z_][A-Z0-9_]*"
    otherKeys ={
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
`default` (the default may be explicit null, written `=~`); an entry present with explicit null is present
and keeps its value. `definitions` holds reusable nodes addressed by `type = ref`, and `rules` say what one
member cannot say alone, such as `atMostOne`, `requires`, or `memberOf`. A `keyPattern` or `pattern` is
matched by the I-Regexp engine of SCHEMA_SPEC.md §6, whole-string, and never by `java.util.regex`. The whole
vocabulary is in [`SCHEMA_SPEC.md`](SCHEMA_SPEC.md).

```java
import io.github.dhoard.riffle.*;
import java.nio.file.Path;
import java.util.List;

RiffleSchema schema = RiffleSchema.parse(Path.of("examples/service.schema.riffle"));

// override the default Java nesting cap of 100
RiffleOptions options = RiffleOptions.maxDepth(128);
RiffleObject bounded = Riffle.parse(text, schema, options);

// parse and validate in one step; an invalid document throws
RiffleObject service = Riffle.parse(Path.of("service.riffle"), schema);

// or validate a document you already hold and read every problem
List<RiffleProblem> problems = schema.validate(Riffle.parse(Path.of("examples/service.riffle")));
for (RiffleProblem problem : problems) {
    System.err.println(problem);
}

// defaults are a separate operation, because validation never inserts anything
RiffleObject filled = schema.applyDefaults(Riffle.parse("name = gateway\nurl = https://example.org/x\n"));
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
- Three documented limits belong to schema patterns. A range quantifier whose maximum count exceeds 1000, such as
  `a{0,1001}`, is rejected (`INVALID_PATTERN`), because patterns are matched by a Thompson engine that never
  backtracks; a pattern whose expanded form needs more than 10,000 matcher states is rejected for the same
  category, so nested quantifiers cannot exhaust the loader; and groups nested more than 100 levels are rejected
  so parser recursion cannot exhaust the stack. These pattern limits are separate from Java
  tree nesting, which defaults to 100 levels; pass `RiffleOptions.maxDepth(n)` to change it or
  `RiffleOptions.UNBOUNDED` to remove it.

## Conformance

[`conformance/`](conformance/README.md) contains language-neutral fixtures and JSON manifests, and Java runners
that discover the cases at runtime and reject any manifest field they do not know.

- `conformance/manifest.json` holds the language suite:
  - valid documents, with their exact canonical bytes and semantic and accessor expectations;
  - invalid documents, each with the error category and the line it must be reported at;
  - value trees built in code, with the exact bytes the writer must produce, or the refusal it must give;
  - path cases for the path syntax of LANGUAGE_SPEC.md §10.1.
- `conformance/schema/` holds the schema suite:
  - valid and invalid schema documents;
  - documents validated against them, with the ordered category, path, and line each one must report;
  - defaults cases with their exact output bytes;
  - I-Regexp pattern cases that fix which patterns load and what they match.

The schema suite also pins the meta-schema of SCHEMA_SPEC.md §15: the shipped resource, the fixture copy, and
the specification text are byte-identical, and that meta-schema validates itself. These suites are part of the
contract for every implementation, in any language, together with the two specifications.

```shell
./mvnw test -Dtest=ConformanceTest
./mvnw test -Dtest=SchemaConformanceTest
```

[`ports/python/`](ports/python/README.md) is a second implementation of both specifications in Python, written
from the specifications and the suites alone, without the Java source. It passes both suites and is kept to test
the specifications: a behavior where it and Java disagree is a gap to close. It is not part of the Maven build.

```shell
cd ports/python
python3 run_conformance.py
python3 run_schema_conformance.py
```

## Editor support

[`editors/sublime/`](editors/sublime/README.md) is a Sublime Text package: a
`sublime-syntax` definition for `.riffle` files that follows this specification, together
with a syntax test file. It is tooling, not part of the language definition.

## Portability

Host-language mappings for Go, Rust, Python, JavaScript, C and C++ are in
[Appendix B of the specification](LANGUAGE_SPEC.md#appendix-b-informative-host-language-mappings-non-normative).

## Build

Requires JDK 17+ and Maven 3.9+.

```shell
./mvnw clean verify
```

`./build.sh` builds and tests every implementation in the repository: the Java reference and the
[Python port](ports/python/README.md). For each one it runs the unit tests and both conformance suites,
then prints one result line per group and exits non-zero if any group failed. The Python port needs
Python 3 with pytest. `./build.sh --help` lists the options: `--offline` for Maven, and
`--java-only` / `--python-only`. `JAVA_HOME` selects the JDK and `PYTHON` the interpreter.

```shell
./build.sh
```

Formatting is enforced during `verify` by Spotless using Palantir Java Format; run
`./mvnw spotless:apply` after editing Java sources. The `release` profile adds signing and
publishing. Main sources have no runtime dependencies. Tests use JUnit 6 and AssertJ.

> **External configuration dependency:** `.centralia/build.riffle` is CI configuration consumed by
> an external Centralia installation, not a repository-owned Riffle document read by this parser or
> by `./build.sh`. It intentionally remains in the older colon-prefixed collection syntax because
> the installed consumer has not been verified to accept the unified assignment grammar; migrating
> it blindly would break external CI. It must not be treated as a live compatibility requirement of
> this repository's parser. Migrate it only after the external Centralia consumer is verified to
> accept the new grammar.

`verify` also builds Javadoc with full doclint and enforces JaCoCo coverage floors: 98% of
instructions and lines, 95% of branches, 99% of methods, and 100% of classes. The Maven wrapper
uses Maven 3.9.9.

## Scope and limitations
- Human-authored application configuration only; not a data interchange or protocol format.
- No type inference in the language itself: a schema constrains values from outside the language and never
  retypes them.
- No variable expansion, include, merge, substitution or computation.
- Comments, blank lines and original quoting are not preserved by the canonical writer.
- Native conversions drop source metadata and do not provide POJO/record binding, reflection mapping, or
  application object construction.
- `Riffle.write(Path, …)` truncates the file and then writes it, so an interrupted write can
  leave a partial document; write a temporary file and move it if that matters.
- A schema constrains the four value kinds: strings, explicit null, maps, and arrays. It has no dates,
  durations, or enum kind, it cannot reach across documents, and it never coerces a value into another kind.
  Schema version 1 has no extension mechanism, and an unknown keyword is a problem rather than a thing to
  ignore.
- Version 0.1.0 is unreleased; the language, the schemas, and the API may still change.

## License

MIT, see [LICENSE](LICENSE).
