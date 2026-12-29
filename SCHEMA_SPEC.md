# Riffle Schema Specification

**Version:** 0.1.0
**Status:** Normative schema specification
**Applies to:** Riffle implementations that offer schema validation, independent of host language
**Requires:** Riffle Language Specification 0.1.0
**Implementations:** Java, Python, Go, Rust, TypeScript, C#, Zig, and Lua (independent implementations; see the repository [README](README.md))

## 1. Scope and terminology

A Riffle schema is a **contract for a document**: it states which keys a document may hold, what
kind each value must have, and which constraints each value must satisfy. A schema is itself an
ordinary Riffle document, written in the format defined here and specified by this document.

Riffle schemas follow one principle: **a schema checks a document and never changes it.** A schema
never alters how a document parses, never rewrites a value, and never inserts a value unless a
program asks for defaults explicitly (§13). Validation preserves every value the document holds.

The normative terms **MUST**, **MUST NOT**, **SHOULD**, and **MAY** have their usual requirements
meanings. This document defines schema version 0.1.0, identified by the value `0.1.0` in the
`riffleSchema` key of a schema document. An implementation MUST NOT invent additional keywords or
silent coercion.

Normative sections describe observable input, observable results, and limits: schema text, data
text, problems, and limits. Host-language type names and host-language APIs appear only in the
non-normative appendices, as required by [LANGUAGE_SPEC.md](LANGUAGE_SPEC.md) §1.

Terminology:

| Term | Meaning |
| --- | --- |
| schema document | A Riffle document that follows §3 to §9; it is the only way to obtain a schema |
| data document, data | An ordinary Riffle document checked against a schema |
| node | A value in a schema document that describes part of a data document (§4) |
| member | A key of a `map` node's `keys`, together with the node that describes its value |
| problem | One violation reported by loading a schema (§11) or by validating data (§12) |
| path | The unambiguous absolute address of a value, as defined by [LANGUAGE_SPEC.md](LANGUAGE_SPEC.md) §10.1 |
| category | A stable name for the kind of a problem (§10) |

Schema support is optional: a conforming **language** implementation is not required to offer
schemas. An implementation that does offer them MUST behave as specified here (§18). The value
model, key alphabet, portable nesting limit, scalar interpretations, and paths are defined by
`LANGUAGE_SPEC.md` and are cited, not restated, by this document.

Core properties:

- The keyword set is **closed**: an unknown or misplaced keyword is a problem, never an ignored
  extra (§4).
- Every node declares exactly **one** `type`, and only the keywords that type allows (§4).
- The value model has four kinds — string, explicit null, map, and array. The four scalar node types describe strings; a `null` node accepts only explicit null; `any` accepts every kind (§4, §5).
- A member is **required** unless it declares `optional = true`; `false` is not a value of any flag
  in this format (§4).
- Validation **never inserts** anything. Defaults are applied only by an explicit operation (§13).
- Problems are **ordered**, complete, and deterministic (§10, §12).
- A problem names constraints, never data: no data value appears in a problem (§10).
- Validation time is **linear** in the size of the data document for a fixed schema, and a pattern
  never backtracks (§6, §14).
- A data document holds **no schema syntax**: a legal key such as `riffleSchema` is ordinary
  data there, and a name outside the key alphabet cannot occur in a Riffle document at all (§3).

## 2. Canonical example

The schema:

```riffle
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
        command {
            type = string
            optional = true
        }
        url {
            type = string
            pattern = https?://.+
            optional = true
        }
        env {
            type = map
            optional = true
            keyPattern = [A-Z_][A-Z0-9_]*
            otherKeys {
                type = string
            }
        }
    }
    rules [
        {
            rule = atMostOne
            keys [
                = command
                = url
            ]
        }
    ]
}
```

A data document that satisfies it:

```riffle
name = gateway
port = 8443
url = https://example.org/gateway
env {
    STAGE = prod
}
```

A data document that does not:

```riffle
port = 0
url = https://example.org
command = run
env {
    region = eu
    lower_key = x
}
extra = 1
```

It MUST produce exactly the ordered problem list below, where each row is a category, a path, and
the line of the text the problem is reported at (columns are implementation-specific, §10):

| # | Category | Path | Line |
| --- | --- | --- | --- |
| 1 | `OUT_OF_RANGE` | `/port` | 1 |
| 2 | `PATTERN_MISMATCH` | `/env/region` | 5 |
| 3 | `PATTERN_MISMATCH` | `/env/lower_key` | 6 |
| 4 | `UNKNOWN_KEY` | `/extra` | 8 |
| 5 | `MISSING` | `/name` | 1 |
| 6 | `RULE_VIOLATION` | `/` | 1 |

Problems 2 and 3 are reported at the keys of `env`, because `env` constrains its keys with
`keyPattern` and has no declared `keys`. Problem 5 is reported at the line of the map that should
have held `name`, which is the first line of the document, and problem 6 at the document root, in
the order §12 requires.

The schema in the first block of this section is also `examples/service.schema.riffle` in the
repository, and the last document is `examples/service.riffle`.

## 3. Schema documents

A schema document is an ordinary Riffle 0.1.0 document (§3 of `LANGUAGE_SPEC.md`). It is parsed by
the ordinary parser: a syntax error in a schema document is a parse failure, not a schema problem,
and no validation of anything runs on a partially parsed schema. Loading reads exactly one
document: input that parses to a stream of more than one document (§9.2 of `LANGUAGE_SPEC.md`) is
refused before any schema check, and how it is refused is host-specific.

A schema is read with the ordinary line rules of §4 of `LANGUAGE_SPEC.md`: leading and trailing
horizontal whitespace on a schema line is never part of a key or a value, so indentation and
trailing whitespace never change what a schema declares. Schema text that must itself begin or end
with horizontal whitespace — a `pattern`, a `keyPattern`, a `values` entry, a `default`, or a
`description` — is therefore written with paired outer quotation marks (§5.1 of `LANGUAGE_SPEC.md`),
such as `pattern = "a "`; bare single-line text after `= ` loses those characters before the
schema sees them.

A schema document may hold only these top-level keys:

| Key | Required | Meaning |
| --- | --- | --- |
| `riffleSchema` | yes | The schema-format version; the string `0.1.0` and nothing else (§11) |
| `description` | no | Free text for the reader of the schema; it never affects validation and never appears in a problem |
| `root` | yes | The node that describes the data document (§4) |
| `definitions` | no | A map from a name to a node, for reuse through `ref` (§9) |

Every key in a schema document, including every `keys` member name and every `definitions` name,
is an ordinary Riffle key and MUST satisfy §6.2 of `LANGUAGE_SPEC.md`. A schema document that holds
a key outside that alphabet is a parse failure, not a schema problem, exactly like any other syntax
error. A name that a schema writes as a **value** — a `uniqueKey` name, a `definition` name, and the
members a rule names (§8) — is ordinary text and is not checked against that alphabet. Such a name
simply never matches a declared member or definition: a rule or a `ref` that names nothing is
reported by its own check (§11), and a `uniqueKey` that no map can hold makes no element take part
(§7).

Any other top-level key is a problem (§11). A key named `riffleSchema`, `version`, `root`, or any
other legal name is ordinary data in a **data** document: only a schema document gives these keys
meaning, and a data document never names the schema that describes it. A name outside the key
alphabet, such as the `$schema` of other formats, cannot occur in a Riffle document at all.

`definitions` maps a name to a node; the names are not constrained beyond the Riffle key alphabet.
A definition that is not reachable from `root` is a problem (§9).

## 4. Nodes

A node is a map with exactly one `type` key plus the keywords that type allows, plus
`description`, plus — only at a member position — `optional` and `default`. A node that is not a
map, a node with no `type`, a node with an unknown `type`, and a node holding a keyword that its
type does not allow are all problems (§11).

| `type` | Allowed keywords |
| --- | --- |
| `string` | `minLength`, `maxLength`, `notBlank`, `pattern`, `values` |
| `integer` | `min`, `max`, `values` |
| `decimal` | `min`, `max`, `minExclusive`, `maxExclusive`, `values` |
| `boolean` | none |
| `map` | `keys`, `otherKeys`, `keyPattern`, `minKeys`, `maxKeys`, `rules` |
| `array` | `items` (required), `minItems`, `maxItems`, `unique`, `uniqueKey` |
| `null` | none |
| `any` | none |
| `ref` | `definition` (required) |
| `taggedUnion` | `discriminator`, `cases` (both required) |
| `kindUnion` | at least two of `string`, `map`, `array`, `null` |

`description` is allowed on every node and is documentation only.

A node's `type` names either one of the four data kinds or a schema combinator. The scalar node types (`string`, `integer`, `decimal`, `boolean`) all require a string; a `null` node requires explicit null; a `map` node requires a map; an `array` node requires an array; `any` places no kind requirement and accepts all four kinds, including explicit null. `ref`, `taggedUnion`, and `kindUnion` select another node as §9 describes. Explicit null is a present value of its own kind, never absence and never an empty string: only a `null` node, an `any` node, or a union that selects a `null` node accepts it among value nodes (§5).

A **member node** is a node that is the value of an entry of a `keys` map. Only a member node may
carry:

| Keyword | Meaning |
| --- | --- |
| `optional` | `true`, meaning the key may be absent; its absence is not a problem, while a key present with explicit null is present |
| `default` | Any Riffle value, including explicit null, inserted by the defaults operation (§13) when the key is absent |

A `default` requires `optional = true` on the same node and MUST itself satisfy the node it
belongs to (§11). A member is required unless it declares `optional = true`. Being a member node is
a matter of position: a definition is never a member node, even when a member refers to it through
`ref`, so `optional` and `default` belong on the `ref` node in `keys`, never in the definition.

The **flags** are exactly `optional`, `notBlank`, `unique`, `minExclusive`, and `maxExclusive`. A
flag accepts only the string `true`: `optional = false` is a problem, because omitting the keyword
already says false. A flag's absence means false. A key that is present with explicit null is
present for `optional` and for every presence rule (§8, §12).

`values` lists the only accepted values of its node. It MUST NOT appear together with any other
constraint keyword of the same node — `minLength`, `maxLength`, `notBlank`, `pattern`, `min`, `max`,
`minExclusive`, or `maxExclusive` — while `description`, `optional`, and `default` are not
constraints and may accompany it. It MUST NOT be empty, and MUST NOT hold two entries that are
equal for the node's type (§5, §11).

## 5. Scalar types

Riffle has one value model with four kinds (§3 of `LANGUAGE_SPEC.md`): string, explicit null, map,
and array. The four **scalar** node types `string`, `integer`, `decimal`, and `boolean` all describe
a string value and differ only in the interpretation they require of it. A `null` node describes
explicit null and has no interpretation or constraints.

| Node | Data requirement |
| --- | --- |
| `string` | Any string |
| `integer` | Text accepted by the 64-bit integer interpretation (§13.1 of `LANGUAGE_SPEC.md`) |
| `decimal` | Text accepted by the decimal interpretation (§13.1, §13.2) |
| `boolean` | The text `true` or `false` |
| `null` | Explicit null (`~`), and no other value |

Text that does not match the interpretation is a problem, and a number outside the portable range
of that interpretation is a problem (§10). Explicit null never reaches an interpretation: a scalar
node, a `map` node, an `array` node, and a `taggedUnion` reject explicit null as `WRONG_KIND`, not
`INVALID_FORMAT`. A `null` node rejects every string, map, and array as `WRONG_KIND`; `any` accepts
everything, including explicit null. References and unions are schema nodes, not additional value
kinds; a `kindUnion` selects its `null` alternative for an explicit null value and its other
alternatives for their kinds (§9, §12).

### Constraints

- `minLength`, `maxLength`: the number of **Unicode scalar values** (code points) in the string,
  not the number of encoding units of any host language.
- `notBlank = true`: the string MUST contain at least one character that is not `U+0009`, `U+000A`,
  `U+000D`, or `U+0020`. Only those four characters count as blank.
- `pattern`: an I-Regexp that MUST match the whole string (§6).
- `min`, `max` for `integer`: bounds written as 64-bit integer text; both bounds are inclusive.
- `min`, `max` for `decimal`: bounds written as decimal text; inclusive unless `minExclusive` or
  `maxExclusive` is `true`, which makes the corresponding bound exclusive. An exclusive flag
  requires its bound.
- `values`: the accepted values, written as text of the node's type.

The constraints apply to the string a value holds, which is exactly the text the parser produced
(§5.1 and §5.2 of `LANGUAGE_SPEC.md`). Bare single-line text has already lost the horizontal
whitespace at either end of its line, while a paired-quoted single-line value keeps every character
between its outer pair, and a heredoc keeps its reduced content. A validator never trims anything
itself: `name =   abc  ` holds `abc`, `name = ` holds the empty string, and
`name = "  abc  "` holds two spaces, `abc`, and two spaces. `minLength`, `notBlank`, `pattern`, and
`values` therefore judge `abc` in the first document, and a value that must keep leading or
trailing whitespace is written with paired outer quotation marks. The spelling of a value never
matters to a constraint: `name = abc`, `name = "abc"`, and a heredoc holding `abc` are the same
string, while `name = ""abc""` is the five-character string `"abc"`, quotation marks included.

### Comparison

Two values are **equal for a type** as follows, and every comparison in this specification that
says "per type" means exactly this:

| Type | Equality |
| --- | --- |
| `string` | Exact code-point sequence equality (§3.1 of `LANGUAGE_SPEC.md`) |
| `integer` | Equality of the interpreted integer |
| `decimal` | Mathematical equality of the interpreted decimal (§13.2 of `LANGUAGE_SPEC.md`) |

An integer allowed-value list containing `0` accepts the data `-0`, and a decimal list containing
`1` accepts `1.0`, because those pairs are equal for their types. A string list containing `1`
does not accept `1.0`, because `1` and `1.0` are different strings.

Precisely, each value has a **comparison key** for a type, and two values are equal for that type
exactly when their keys are equal:

| Type | Comparison key |
| --- | --- |
| `integer` | The interpreted integer when the 64-bit interpretation accepts the text and the value is in range; otherwise the text itself |
| `decimal` | The interpreted decimal when the decimal interpretation accepts the text and the exponent is in range; otherwise the text itself |
| `string`, `boolean` | The text |
| `null` | Explicit null itself; every explicit null has the same comparison key |
| any other node, or a map, array, or null value | The value itself, compared by the semantic equality of the value model (§3.2 of `LANGUAGE_SPEC.md`) |

A number is never equal to a text, and an integer key never equals a decimal key, even when the two numbers are equal: integer `1` and decimal `1.0` differ. That can matter only where one comparison meets members described by different types (§7). Two decimal keys compare mathematically, so `1.0` equals `1.00`. So two values that both fail the interpretation compare as text:
`x` equals `x`, and `01` differs from `1`. A value that fails the interpretation never reaches a
`values` check, because its `INVALID_FORMAT` or `OUT_OF_RANGE` problem stops its checks (§12). It
does take part in `unique`, `uniqueKey`, and `memberOf`, which compare with these keys after the
value's own problems have been reported.

## 6. Patterns

`pattern` and `keyPattern` hold an **I-Regexp** as defined by RFC 9485, with the clarifications
below. Patterns are matched over Unicode scalar values, and the match MUST cover the **whole**
string: no searching, no partial match, and no implicit anchors. A `keyPattern` narrows which
keys a document may use; it can never widen what a key may be, because a string outside the key
alphabet of §6.2 of `LANGUAGE_SPEC.md` never reaches validation: the document fails to parse.

The profile accepts exactly the patterns of the RFC 9485 grammar (Figure 1 of RFC 9485), plus the escape `\$`. Appendix C restates that grammar as ABNF with this one change, and is normative:

- Alternation `|`, concatenation, groups `( )`, the single-character wildcard `.`, character
  classes `[ ]`, and the quantifiers `?`, `*`, `+`, `{n}`, `{n,}`, `{n,m}`.
- `.` matches any code point except `U+000A` and `U+000D`.
- The only single-character escapes are `\(`, `\)`, `\*`, `\+`, `\-`, `\.`, `\?`, `\[`, `\\`, `\^`, `\]`, `\n`,
  `\r`, `\t`, `\{`, `\|`, `\}`, and `\$`. There is no `\d`, `\w`, `\s` or any other
  multi-character escape. RFC 9485 lists every one of these except `\$`, which this profile adds
  because it reads `$` as an assertion and a literal `$` then needs an escape or a class; `[$]` also
  matches a literal dollar, exactly as RFC 9485 allows.
- `\p{C}` and `\P{C}` are the only character-property escapes, where `C` is a Unicode general
  category from the RFC 9485 list: `L`, `Ll`, `Lm`, `Lo`, `Lt`, `Lu`, `M`, `Mc`, `Me`, `Mn`, `N`,
  `Nd`, `Nl`, `No`, `P`, `Pc`, `Pd`, `Pe`, `Pf`, `Pi`, `Po`, `Ps`, `S`, `Sc`, `Sk`, `Sm`, `So`, `Z`,
  `Zl`, `Zp`, `Zs`, `C`, `Cc`, `Cf`, `Cn`, `Co`. Blocks, script names, and an `Is` prefix are not
  part of the profile.
- Inside a class, a `-` is a range except as the first or last character, `^` negates only in the
  first position, and `[]` and `[^]` are not patterns. A range runs between two single characters
  (a literal or a single-character escape); a property escape cannot be a range end, so `[\p{L}-z]`
  is not a pattern. Following the grammar, `[` is not a literal class character (write `\[`), and
  `[a-c-e]` is not a pattern.
- A negated class matches every code point that is not in the class, including `U+000A` and
  `U+000D`.
- Reluctant and possessive quantifiers, backreferences, look-around, `\A`, `\z`, `\b`, inline
  flags, and named groups are not part of the profile.

Clarifications, where RFC 9485 leaves a choice open:

- `^` and `$` are zero-width assertions: `^` matches only at the start of the string and `$` only at
  its end. Because the match covers the whole string, both are redundant and SHOULD be omitted.
  In the grammar they are still atoms, so a quantifier may follow them, and a quantified assertion
  is still an assertion: `^*a`, `^{2}a`, and `a$+` all match exactly the string `a`.
  Reading them as assertions is what RFC 9485 §5.3 assumes when it maps an I-Regexp to an
  ECMAScript, PCRE, RE2 or Ruby pattern unchanged.
- A count in a range quantifier is decimal digits, and a leading zero is allowed, as the RFC 9485
  grammar allows: `a{01}` is `a{1}`. A count greater than 1000 (§14), in either
  position, is a problem (§11), whatever its number of digits. A range quantifier with a maximum
  smaller than its minimum, a quantifier with no preceding atom, and a quantifier that follows
  another quantifier (`a**`, `a*?`, `a{2}{3}`) are problems.
- A class range whose first character is greater than its last, such as `[z-a]`, is a problem.
- `\p{…}` and `\P{…}` resolve general categories from **Unicode 17.0.0** exactly, as the
  `General_Category` field of `UnicodeData.txt` in the Unicode 17.0.0 Character Database assigns
  them; a code point that file does not assign is `Cn`. An implementation MUST use these
  categories, never those of its host runtime when they differ, so every implementation accepts
  and rejects the same strings. A one-letter category matches every two-letter category that starts
  with that letter. Surrogate code points are not scalar values and are never matched.

A pattern that does not conform to the profile is a problem when the schema is loaded (§11), not
when data is validated.

A pattern is written as an ordinary Riffle string value, and the ordinary value rules of
`LANGUAGE_SPEC.md` §§5, 9 and 11 decide its spelling. After `= `, every character is data: a
pattern may begin or end with a quotation mark, and may begin with `[`, `{`, `@`, `}`, `]`, `#`,
`/#`, `~`, `<`, `=`, or any otherwise valid character. Backslashes are pattern escapes, not Riffle
escapes, and no escape processing occurs (`LANGUAGE_SPEC.md` §5.1). So `pattern = ^"[a-z]+"$` is a
pattern that holds two quotation marks, `pattern = \d+` is the pattern `\d+`, and
`pattern = [a-z]+` and `pattern = "[a-z]+"` denote the same pattern, because the paired outer
quotation marks are delimiters. A pattern whose text itself begins and ends with quotation marks
is written with one extra pair: `pattern = ""[a-z]+""` holds `"[a-z]+"` with its quotation marks.
An array element whose pattern text is `#x` is written `= #x` (`LANGUAGE_SPEC.md` §8.1). Paired
outer quotation marks are required when a pattern begins or ends with a literal space or tab
(bare single-line text is trimmed, `LANGUAGE_SPEC.md` §4.3); a tab inside the pair is data. A
pattern that must contain a line feed may be written as a heredoc. Characters that no Riffle 0.1.0
string can hold, such as CR, `U+FEFF`, and control characters other than tab, cannot be written in
a schema document.

A validator matches the string a value holds, never the whitespace that surrounded it on its line:
a data value written `= a ` is the string `a` before any pattern is applied, and
`pattern = "a "` matches the data value `name = "a "` and not `name = a`.

A pattern engine MUST NOT backtrack: matching MUST take time linear in the length of the matched
string for a fixed pattern (§14). An engine that can exhibit exponential backtracking is not
conformant unless it is restricted or replaced so that it cannot.

## 7. Maps and arrays

### Maps

| Keyword | Meaning |
| --- | --- |
| `keys` | A map from a key name to the node describing that key's value. Each entry is a member node (§4) |
| `otherKeys` | The node describing every key that `keys` does not name |
| `keyPattern` | An I-Regexp that every key described by `otherKeys` MUST match, whole |
| `minKeys`, `maxKeys` | Bounds on the number of entries in the map, counting every entry |

A `map` node describes a **closed** set of keys unless it declares `otherKeys`: a data key that
`keys` does not name is a problem (§10). `keyPattern` requires `otherKeys`, because it constrains
only keys that `otherKeys` describes (§11).

`keys` may be empty or absent. When `otherKeys` is present, `keys` still wins for the names it
declares, and `keyPattern` does not apply to those names.

### Arrays

| Keyword | Meaning |
| --- | --- |
| `items` | The node describing every element; required |
| `minItems`, `maxItems` | Bounds on the number of elements |
| `unique` | `true`: no two elements may be equal |
| `uniqueKey` | The name of a member of map elements whose values must be distinct |

`unique` compares elements with the comparison keys of §5 for the type of the item node. The item
node is resolved through `ref` nodes only. When it resolves to `string`, `integer`, `decimal`, or
`boolean`, string elements compare per that type; elements of another kind, including explicit
null, compare by the semantic equality of the value model (§3.2 of `LANGUAGE_SPEC.md`). Otherwise
(`null`, `any`, `map`, `array`, `taggedUnion`, or `kindUnion`) all elements compare by the semantic
equality of the value model. All explicit null values are equal, so with `unique` every explicit
null after the first is reported as `DUPLICATE`. For example, a `kindUnion` whose `string`
alternative is `decimal` does not make `1` and `1.0` duplicates, because the item node itself is
not a scalar type. `unique` and `uniqueKey` MUST NOT both appear on one node (§11).

With `uniqueKey`, only the elements that are maps and that have the named member take part; every
other element is skipped. Presence includes an explicit null value: a member present as explicit
null participates, while an absent member is skipped. The value of that member in each
participating element is compared with the comparison keys of §5, for the type of the node that
describes the member **in that element**:

1. Start from the item node. Resolve `ref` nodes, select the `kindUnion` alternative for a map, and
   select the `taggedUnion` case named by the element's discriminator, repeating until none of
   these applies.
2. If the result is a `map` node, the member node is its `keys` entry for the name, or else its
   `otherKeys` node, resolved through `ref` nodes.
3. If no member node results, because the result is not a `map` node, the discriminator selects no
   case, or the name is neither declared nor covered by `otherKeys`, the member compares by the
   semantic equality of the value model.

A member that is undeclared under `otherKeys` (a node of `type = any`) therefore compares by
value-model equality, so `id = 1`, `id = "1"`, and a heredoc holding `1` are duplicates, and two maps with the same entries
are duplicates. The same applies to an explicit null member: its comparison key is the null value
itself, so every participating element whose member is explicit null after the first is a
`DUPLICATE`; an element whose member is absent is not compared at all.

Both keywords report `DUPLICATE` once at each element that equals an earlier element, in element
order, however many earlier elements it equals: three equal elements give two problems, at the
second and the third. A `uniqueKey` duplicate is reported at the element, not at its member.

## 8. Rules

A `map` node may declare `rules`, a nonempty array in which each element is a map holding a `rule`
name and its operands. A rule may name only keys declared in the `keys` of the same map node; a
rule that names anything else is a problem (§11). Rules are checked in the order given (§12).
Presence always means that the key exists in the map: an entry holding explicit null is present for
every rule, exactly like an entry holding a string.

| `rule` | Operands | Satisfied when |
| --- | --- | --- |
| `exactlyOne` | `keys` | Exactly one of the named keys is present |
| `atMostOne` | `keys` | At most one of the named keys is present |
| `allOrNone` | `keys` | Either every named key is present, or none is |
| `requires` | `key`, `keys` | When `key` is present, every key in `keys` is present |
| `memberOf` | `key`, `array` | When both are present, the value of `key` is equal, per its type, to at least one element of `array` |

`exactlyOne`, `atMostOne` and `allOrNone` need at least two distinct members in `keys`, and every
member they name MUST be optional. `requires` names a `key` and at least one key in `keys`, and
every member named in `keys` MUST be optional; the rule constrains presence only, so `key` itself
may be required. No rule may name one member twice in its `keys`; that is the only repetition a
rule can have, so a `requires` that also names its `key` in `keys` is well-formed, and the
repetition adds nothing. `memberOf` names a scalar `key` member — one of the four scalar node types `string`, `integer`,
`decimal`, and `boolean`; a `null` node is not a scalar type for this rule — and an `array` member
whose item node has the same type as that `key` member, both compared after resolving `ref` nodes;
the rule is checked only when both are present, so presence is governed by the member declarations
alone (§11). An explicit null is present for this rule too; if a data value at either operand is
explicit null, it compares by value-model equality, matching only another explicit null, and never
causes an error. When the value of the `array` member is not an array, the rule is not checked:
that value's own `WRONG_KIND` already reports it.

A rule element holds only `rule` and its operands; any other key in a rule element is a problem.

## 9. Unions, references and the root

| Node | Keywords | Meaning |
| --- | --- | --- |
| `any` | none | Any value of any kind |
| `ref` | `definition` | The node named by `definition` in the top-level `definitions` map |
| `taggedUnion` | `discriminator`, `cases` | The data value is a map whose `discriminator` member is a string equal, exactly, to one key of `cases`; the value is then described by that case |
| `kindUnion` | `string`, `map`, `array`, `null` (at least two) | The kind of the data value selects which of these nodes describes it: string, map, array, or explicit null |

- A `taggedUnion` case MUST resolve (§9 `ref`) to a `map` node that declares the discriminator as a
  **required** member, and that member's node MUST have the type `string`. Matching a case performs
  no coercion and no case is tried more than once: the discriminator selects one case or the value
  is a problem (§10).
- A `kindUnion` MUST declare at least two of `string`, `map`, `array`, and `null`. The node at
  `string` MUST resolve to one of `string`, `integer`, `decimal`, `boolean`; the node at `map` MUST
  resolve to `map` or `taggedUnion`; the node at `array` MUST resolve to `array`; the node at
  `null` MUST resolve to `null`. None of the four alternatives may resolve to a `kindUnion` itself.
  A `kindUnion` has exactly one alternative per value kind: explicit null is selected only by the
  `null` alternative, and a value whose kind has no declared alternative is `WRONG_KIND` (§10,
  §12). A `kindUnion` therefore never matches a `boolean`-looking value as a separate kind:
  booleans are strings, and a `kindUnion` has exactly one alternative for strings.
- `ref` names one entry of `definitions`. A `ref` to a name that `definitions` does not hold is a
  problem (§10).
- Every definition MUST be reachable from `root` through `ref` nodes.
- Following `ref` nodes MUST terminate. A cycle of `ref` nodes is allowed only if it passes through
  a position that consumes one level of data: a value of a `keys` map, the `otherKeys` node, or the
  `items` node. A cycle made only of other positions — `cases` values, `definitions` values, and the
  `string`, `map`, `array`, and `null` alternatives of a `kindUnion` — never consumes data and is a
  problem (§11).
- The node at `root` MUST resolve to a `map` node or a `taggedUnion` node, because the root of a
  Riffle document is a map. Any other kind of root is a problem (§10).

## 10. Problem contract

A problem has exactly these parts:

| Part | Normative? | Meaning |
| --- | --- | --- |
| category | yes | One of the category names below |
| path | yes | The path (§10.1 of `LANGUAGE_SPEC.md`) of the value, key, or missing member the problem is about |
| location | yes, when known | The line and column of the offending text; a value built in code, and a key of such a value, have no location |
| reason | no | Human-readable text; wording is implementation-specific |

Columns, the source-name format, and the wording of `reason` are implementation-specific and are
not compared by conformance. Lines, categories, paths, order, and the number of problems are
normative.

The **line** of a location is fixed as follows, for data documents and schema documents alike:

| Problem is reported at | Line |
| --- | --- |
| a string value | The line of the value: its entry line or its element line |
| explicit null | The line of the entry or element that holds `~` |
| a map or array value | The line of its opener: the entry line `key {` or the element line `{`; empty and nonempty collections alike use this block opener |
| the root map | The line of the `---` separator that opens its document (§9.2 of `LANGUAGE_SPEC.md`); line 1 for a document that no separator opens, even when it begins with blank or comment lines, and even when it is empty |
| a key | The line of the entry that holds the key |
| a missing member | The line of the map that should hold it |

A value built in code, or inserted by the defaults operation (§13), has no location, so a problem
about it has no line. Its path is still computed (§12).

A reason MAY quote schema text — a bound, a list of allowed values, a case name, a pattern — but
MUST NOT contain data: no string, key, or scalar from a data document appears in a category, a
path beyond the keys it names, or a reason, because configuration files hold secrets
(§10 of `LANGUAGE_SPEC.md`). A reason MAY name the keys involved in a rule.

### Data categories

Reported while validating data (§12) and while checking a schema document against the meta-schema
(§11). "Reported at" fixes both the location and the path.

| Category | Trigger | Reported at |
| --- | --- | --- |
| `MISSING` | A required member is absent, or a discriminator member is absent; a member holding explicit null is present and does not trigger it | The map that should hold it; the path of the member |
| `WRONG_KIND` | The kind of the value is not the kind the node requires, and no `kindUnion` alternative fits; this includes explicit null checked against a scalar, map, array, or tagged-union node, and any non-null value checked against a `null` node | The value |
| `INVALID_FORMAT` | Text does not match the §13 interpretation required by an `integer`, `decimal`, or `boolean` node; explicit null never yields this category, because it is `WRONG_KIND` | The value |
| `OUT_OF_RANGE` | Text is outside the portable range of the interpretation, or outside `min`, `max` | The value |
| `NOT_ALLOWED` | Not one of `values`, or a discriminator that matches no `cases` entry | The value |
| `PATTERN_MISMATCH` | `pattern` or `keyPattern` does not match | The value, or the key |
| `INVALID_LENGTH` | `minLength` or `maxLength` is violated | The value |
| `BLANK` | `notBlank` is violated | The value |
| `INVALID_SIZE` | `minItems`, `maxItems`, `minKeys`, or `maxKeys` is violated | The collection |
| `DUPLICATE` | `unique` or `uniqueKey` is violated | The later element |
| `UNKNOWN_KEY` | A key that `keys` does not name, when the node has no `otherKeys` | The key |
| `RULE_VIOLATION` | A rule of §8 is not satisfied | The map, except `memberOf`, which reports at the `key` member |

### Schema categories

Reported only while loading a schema (§11). Each is reported at the offending text in the **schema
document**, and its path is the path of that text within the schema document.

| Category | Trigger |
| --- | --- |
| `UNSUPPORTED_VERSION` | `riffleSchema` is not the string `0.1.0` |
| `INVALID_PATTERN` | A `pattern` or `keyPattern` is not a valid I-Regexp, a range quantifier is malformed, or the pattern exceeds a pattern limit of §14 |
| `INVALID_CONSTRAINT` | A keyword combination or a declared bound is not usable: an empty allowed range, `values` combined with another constraint, duplicate `values` entries, an exclusive flag without its bound, `keyPattern` without `otherKeys`, `unique` with `uniqueKey`, `optional` or `default` on a node that is not a member, `default` without `optional = true`, a malformed `taggedUnion` or `kindUnion` (§9) |
| `INVALID_DEFAULT` | A `default` does not satisfy the node it belongs to |
| `INVALID_RULE` | A rule names a key that is not a declared member, repeats or requires fewer than two members, requires a member that is not optional, or has operands that do not fit the rule (§8) |
| `UNKNOWN_DEFINITION` | A `ref` names a definition that is not declared |
| `UNUSED_DEFINITION` | A definition is not reachable from `root` |
| `CIRCULAR_DEFINITION` | A cycle of `ref` nodes consumes no data (§9) |
| `INVALID_ROOT` | `root` does not resolve to a `map` node or a `taggedUnion` node |

The offending text, which gives both the path and the line, is:

| Category | Reported at |
| --- | --- |
| `UNSUPPORTED_VERSION` | The value of `riffleSchema` |
| `INVALID_PATTERN` | The value of the `pattern` or `keyPattern` |
| `INVALID_CONSTRAINT` | The node whose keywords conflict, with these exceptions. A `taggedUnion` case that is not a usable map is reported at the first such case, in the document order of `cases`. A `kindUnion` alternative of the wrong kind is reported at the first such alternative, in the order `string`, `map`, `array`, `null`. A `kindUnion` with fewer than two alternatives is reported at the union node. |
| `INVALID_DEFAULT` | The value of the `default` |
| `INVALID_RULE` | The element of `rules` that holds the rule |
| `UNKNOWN_DEFINITION` | The `type` entry of the `ref` node that names the missing definition |
| `UNUSED_DEFINITION` | The definition: the entry of `definitions` that holds it |
| `CIRCULAR_DEFINITION` | The `type` entry of one `ref` node of the cycle; see §11 |
| `INVALID_ROOT` | The node at `root` |

## 11. Loading a schema

Loading a schema document MUST run these phases in order. A later phase runs only when the earlier
phases produced no problem, because the semantic checks of phase 3 need well-formed structure.

1. **Version.** If the document has no `riffleSchema` key, report `MISSING` at the root, on the
   root map's line (§10).
   If its value is anything other than the string `0.1.0`, report `UNSUPPORTED_VERSION`; a map, an
   array, and the strings `01`, `1.0`, `2`, and `"0.1.0"` (written `riffleSchema = ""0.1.0""`, with
   its quotation marks as data) all qualify, while `riffleSchema = 0.1.0` and
   `riffleSchema = "0.1.0"` (whose paired outer quotation marks are delimiters) are the string
   `0.1.0` and are accepted. In either case stop: no other phase runs, and no other problem is
   reported.
2. **Structure.** Validate the schema document as data against the meta-schema of §15, collecting
   **every** problem it reports, in the order of §12. Paths and locations are those of the schema
   document.
3. **Semantics.** Walk the schema as described below and collect every problem from the checks
   below, then the definition checks.

Checks at a node, in this order:

1. Its keyword values are usable together: `values` is not combined with another constraint of the
   same type; every bound pair leaves a non-empty range, including the exclusive flags; an exclusive
   flag has its bound; `keyPattern` has `otherKeys`; `unique` and `uniqueKey` are not both present;
   `optional` and `default` appear only on a member node; `default` has `optional = true`; the
   values listed by `values` are distinct for the node's type. (`INVALID_CONSTRAINT`) Only the bound
   pairs `minLength`/`maxLength`, `min`/`max`, `minKeys`/`maxKeys`, and `minItems`/`maxItems` are
   checked: a node that no value can satisfy for another reason, such as a `maxKeys` smaller than
   its number of required members, is not a problem.
2. Every `pattern` and `keyPattern` is a valid I-Regexp under §6. (`INVALID_PATTERN`)
3. If the node is a `taggedUnion`, each case resolves to a `map` node that declares the
   discriminator as a required `string` member. (`INVALID_CONSTRAINT`)
4. If the node is a `kindUnion`, it declares at least two alternatives and each alternative
   resolves to a node of the kind §9 requires: `string` to a scalar type, `map` to `map` or
   `taggedUnion`, `array` to `array`, and `null` to `null`. (`INVALID_CONSTRAINT`) Fewer than two
   alternatives is reported at the union node; otherwise the first alternative of the wrong kind,
   in the order `string`, `map`, `array`, `null`, is reported at that alternative.
5. If the node is a `ref`, its definition exists. (`UNKNOWN_DEFINITION`)
6. If the node is `root`, it resolves to a `map` node or a `taggedUnion` node. (`INVALID_ROOT`)
7. If the node is a member node with a `default`, that value satisfies the member node.
   (`INVALID_DEFAULT`) The default is not checked when the member node, or a node it reaches
   through `keys`, `otherKeys`, `items`, `cases`, `kindUnion` alternatives, and `ref` targets, is a
   `ref` that does not resolve, a `kindUnion` alternative of the wrong kind, or a `taggedUnion` case
   that does not resolve to a `map` node; their own checks report those faults. A `pattern` that is
   not a valid I-Regexp constrains nothing while a default is checked.
8. If the node is a `map` node, its rules are well-formed under §8. (`INVALID_RULE`) The first rule
   in `rules` that is not is reported; later rules of that node are not, because the node stops
   after its first problem.

A node stops after the first problem its own checks report, because that problem already explains
why the node cannot be used; its child nodes are still walked, and other nodes are checked as if
nothing had happened.

A check that must resolve a `ref` to decide — the case, alternative, and root checks, the
discriminator member of a case, the operands of `memberOf`, and the default check — skips that
decision when the resolution meets a definition that does not exist or never ends. The `ref` node's
own check (`UNKNOWN_DEFINITION`) or pass 10 (`CIRCULAR_DEFINITION`) reports that fault, and nothing
else does.

The walk is depth-first and visits each node once. It starts with whichever of the top-level
entries `root` and `definitions` comes first in the schema document, and walks `definitions` one
definition at a time, in document order. At each node it runs the checks above, then walks the
node's children in this fixed order, whatever the order of their entries in the document: the
members of `keys` in document order, then `otherKeys`, then `items`, then the cases of `cases` in
document order, then the `string`, `map`, `array`, and `null` alternatives of a `kindUnion`, in that order. A
`null` node has no child nodes.
The child of a `ref` node is its target definition, so the walk follows a `ref` into a definition
that has not been walked yet and walks it there. A definition that has been walked is not walked
again, whether it is met through another `ref` or in `definitions`.

After the walk come two passes over `definitions`, the first completed before the second begins:

9. In the document order of `definitions`, each definition that is not reachable from `root` is
   `UNUSED_DEFINITION`.
10. Each `ref` cycle that consumes no data is `CIRCULAR_DEFINITION`, reported **once per cycle**.
    A cycle here is a largest set of definitions that each reach every other through `ref` nodes at
    positions that consume no data (§9), including a definition that refers to itself. Cycles are
    reported in the document order of their first definition. Each cycle is reported at the `type`
    entry of the first `ref` node, in document order, that lies inside the cycle's first definition
    and names a definition of the cycle. That `ref` node may sit at a position that consumes data:
    it is the first one that names a definition of the cycle, whether or not it is one of the
    references that form the cycle.

A definition can be both unused and circular, and then both problems are reported, each in its own
pass.

Loading a schema never reads a file or the network beyond reading the schema document itself, and
never reads the data document.

## 12. Validation

Validation checks a data document against the root node of a loaded schema. It MUST report
**every** problem, in the order below, and MUST NOT stop at the first one. Validation never inserts,
reorders, rewrites, or coerces anything (§1, §13).

For one value against one node:

1. Resolve a `ref` node to its definition and continue with that node.
2. If the node is a `kindUnion`, select the alternative for the kind of the value: `string` for a
   string, `map` for a map, `array` for an array, and `null` for explicit null. If the value has no
   matching alternative, report `WRONG_KIND` at the value and stop.
3. If the node is a `taggedUnion`, the value MUST be a map: if it is not (including when it is
   explicit null), report `WRONG_KIND` at the value and stop. The discriminator member MUST be present: if it is absent, report `MISSING` at
   the map with the path of the discriminator and stop, because no case is selected and nothing
   else in the map is checked. If it is present but is not a string, report
   `WRONG_KIND` at that member and stop. If its text matches no entry of `cases`, report
   `NOT_ALLOWED` at that member and stop, because the offending text is the discriminator rather
   than the whole map. Otherwise continue with the selected case.
4. Check the kind the node requires: a scalar node requires a string, a `null` node requires
   explicit null, a `map` node requires a map, an `array` node requires an array, and `any`
   matches every kind. On a mismatch, report `WRONG_KIND` at the value and stop: no problem is
   reported for anything inside a value of the wrong kind. Explicit null against a scalar, map, or
   array node is therefore `WRONG_KIND`; no string, map, or array value is ever accepted by a
   `null` node. Presence is independent of kind: an entry whose value is explicit null is present.
5. For a scalar node, check the value:
   - `integer`, `decimal`, `boolean`: the interpretation first. If the text does not match the
     interpretation, report `INVALID_FORMAT` and stop; if it matches but is outside the portable
     range, report `OUT_OF_RANGE` and stop. Then `min`/`max` (`OUT_OF_RANGE`), then `values`
     (`NOT_ALLOWED`).
   - `string`: `values` (`NOT_ALLOWED`) when present; otherwise `minLength` and `maxLength`
     (`INVALID_LENGTH`), then `notBlank` (`BLANK`), then `pattern` (`PATTERN_MISMATCH`). Each of
     these checks is independent, so one value can produce more than one problem.

   A `null` node has no check after step 4: any valid explicit null produces no problem, and any
   other kind was already reported as `WRONG_KIND` and stopped.
6. For an `array` node: every element, in element order; then `minItems` and `maxItems`
   (`INVALID_SIZE`); then `unique` and `uniqueKey` (`DUPLICATE`), reported once at each element
   that equals an earlier element, in element order (§7).
7. For a `map` node:
   - each entry in document order: if `keys` names the key, check the value against the member node;
     otherwise, if `otherKeys` is present, check `keyPattern` against the key (`PATTERN_MISMATCH`
     at the key) and then check the value against `otherKeys`; otherwise report `UNKNOWN_KEY` at the
     key;
   - then, in the document order of `keys`, each required member that is absent (`MISSING`);
   - then `minKeys` and `maxKeys` (`INVALID_SIZE`);
   - then each rule, in the order given in `rules` (`RULE_VIOLATION`).

The path of a problem is computed during this traversal, starting from the path of the value being
validated or from the root when that value has no path. Validating a subtree therefore reports paths
that begin where that subtree begins, and a document assembled in code still gets paths even where
it has no locations. Paths render in the absolute syntax of §10.1 of `LANGUAGE_SPEC.md`, so the root
is `/`.

Two runs of validation on equal inputs MUST produce equal problem lists, in the same order.

### Streams

An implementation that offers validation of a multi-document stream (§9.2 of `LANGUAGE_SPEC.md`)
MUST behave as follows:

1. Every document is validated independently, exactly as a single document is, against the schema
   selected for it. A document never affects the problems of another.
2. The schema for each document is selected by the host before validation: one schema for every
   document, a list holding exactly one schema per document in stream order, or another
   host-defined selection. A list whose length differs from the number of documents, or a
   selection that yields no schema for a document, is a host configuration error: validation
   reports no problem and refuses the configuration, and how it is refused is host-specific.
3. The result is one ordered list of **document problems**. Each is a problem of §10 together with
   the zero-based index of its document. Documents come in stream order, and the problems of one
   document come in the order of §12.
4. Paths are relative to the root of each document, so a document's root is `/`. Lines are
   stream-global: separator lines count, and the root map of a document is reported on the line
   that §10 gives it.

## 13. Defaults

Validation never inserts anything, and loading a schema never does either. An implementation that
offers a defaults operation MUST behave as follows:

1. Validate the input. If it produces any problem, report those problems and insert nothing.
2. Otherwise return a new value tree in which every absent optional member that declares a
   `default` holds that value, inserted **after** the entries the input already had and in the
   document order of `keys`. A member whose input entry holds explicit null is present, not
   absent, and is not replaced by its default.
3. Filling recurses into the values the input already had and into the values it inserted. The
   node that describes each value is selected as validation selects it (§12 steps 1 to 3): `ref`
   nodes are resolved, and the `kindUnion` alternative for the value's kind (including `null` for
   explicit null) and the `taggedUnion` case its discriminator names are selected. A map entry is
   then described by its `keys` member node, or else by `otherKeys`, and an array element by
   `items`. A string or explicit null has no children, and nothing is filled under `any`.
4. An inserted value is the value written in the schema, with no location, and with its path
   computed from the position it is inserted at. A default written as `default ~` is inserted as
   explicit null with no location and no children; such a default satisfies only a `null` node,
   an `any` node, or a union alternative that selects a `null` node, and is rejected as
   `INVALID_DEFAULT` otherwise (§11).
5. Nothing else changes: no entry is reordered, removed, renamed, or coerced, and a value that was
   present keeps exactly the value the document gave it, even if it also has a `default`.
   Explicit null is a value like any other: it is preserved unchanged and never treated as absent
   or as an empty value.

Applying defaults to a document that already satisfies every default inserts nothing and therefore
produces an equal tree.

### Streams

An implementation that offers defaults over a multi-document stream MUST make the operation atomic.
It first validates every document as §12 (Streams) states. If any document has a problem, it reports
every document problem and returns no document. Otherwise it applies defaults to each document as
this section states and returns the documents in stream order. Writing the result uses the stream
serializer of §11.1 of `LANGUAGE_SPEC.md`.

## 14. Resource limits

- A schema document and a data document are both subject to the portable nesting limit of 256
  (§12 of `LANGUAGE_SPEC.md`), or to a lower limit the host configures; exceeding it while reading
  either document is reported by the parser as `RESOURCE_LIMIT_EXCEEDED`. The limit counts every
  explicit map or array block, including empty and comment-only blocks; the implicit root map is
  depth zero, and strings, heredocs, comments, and explicit null do not add a nesting level.
  Explicit null is a leaf value, and an inserted null default has no children. Where a host applies
  the limit to validation or conversion, the same counting rule applies.
- The number of nested `ref` resolutions is bounded by the depth of the data: §9 forbids the only
  cycles that could grow without consuming data, so validation always terminates.
- Validation time is linear in the size of the data document for a fixed schema, and a fixed
  pattern is matched in time linear in the length of the matched string. An implementation MUST NOT
  let the number of problems grow without bound: there is no mandatory limit on the number of
  problems, because it is bounded by the size of the document.
- Every implementation applies exactly these three pattern limits, so a pattern loads in every
  implementation or in none. A pattern within all three MUST be accepted (unless the profile of §6
  rejects it for another reason), and a pattern beyond any of them MUST be rejected as
  `INVALID_PATTERN`. An implementation MUST NOT impose any other limit on a pattern.
  1. A count in a range quantifier is at most **1000**, in either position.
  2. Groups nest at most **100** levels deep.
  3. The **pattern size** is at most **100,000**. The size approximates the number of states of a
     Thompson construction of the pattern, so it bounds the memory and the time per character of a
     non-backtracking matcher. It is defined over the grammar of Appendix C:
     - an `atom` that is not a group (a literal, `.`, an escape, a property, a class, `^`, or `$`)
       has size 1, and a group `( pattern )` has the size of its `pattern`;
     - a `piece` without a quantifier has the size of its atom; with a quantifier, let `s` be the
       size of its atom and read the quantifier as a minimum `n` and a maximum `m`: `?` is
       `n = 0, m = 1`, `*` is `n = 0` with no maximum, `+` is `n = 1` with no maximum, `{n}` is
       `m = n`, and `{n,}` has no maximum. Its size is `n·s + s + 2` with no maximum and
       `n·s + (m − n)·(s + 1) + 1` otherwise;
     - a `branch` has the sum of the sizes of its pieces, or 1 when it has none;
     - a `pattern` of one branch has the size of that branch, and a pattern of `k ≥ 2` branches has
       the sum of their sizes plus `2k`.

     The size is computed exactly, never with arithmetic that can overflow: an implementation may
     stop counting once the size passes 100,000. For example `(a{0,135}){369}` has size
     369 · 271 + 1 = 100,000 and loads, while `(a{0,135}){370}` and twenty nested `{1000}`
     quantifiers do not.
- An implementation that offers defaults MUST traverse the input and inserted values without
  recursion that can exhaust the host stack. The filled result MUST NOT exceed the nesting limit in
  effect (256, or a lower limit the host configures): an operation that would exceed it fails and
  returns no tree. How that failure is reported is host-specific.

Apart from the pattern limits above, which are exact, implementations MAY impose further documented
resource limits, which MUST NOT reject any fixture of the conformance suite and MUST NOT change the
meaning of a conforming document within these limits.

## 15. Meta-schema

The meta-schema below is normative. It is the structure against which phase 2 of loading a schema
runs (§11). The same text MUST be published, unchanged, with every implementation as its
schema-validation contract; Appendix B notes where this repository keeps its copies.

The meta-schema validates itself: loading it succeeds, and validating it as data against itself
produces no problems.

Rules that the meta-schema cannot express are checked semantically in phase 3 (§11) instead. Those
are: the usability of keyword combinations and bounds, `values` exclusivity and `values`
duplicates, `optional` and `default` appearing only on a member node, `default` requiring
`optional = true`, `default` satisfying its node, the `taggedUnion` and `kindUnion` shape rules of
§9, the well-formedness of rules, `ref` existence, reachability and cycles, the root kind, and
pattern validity. The meta-schema additionally permits `optional` and `default` on every node,
because it cannot express the member-position rule; phase 3 rejects them elsewhere.

```riffle
riffleSchema = 0.1.0
description = The meta-schema for Riffle schema version 0.1.0; it validates every schema document.
definitions {
    version {
        type = string
    }
    typeName {
        type = string
        values [
            = any
            = array
            = boolean
            = decimal
            = integer
            = kindUnion
            = map
            = null
            = ref
            = string
            = taggedUnion
        ]
    }
    ruleName {
        type = string
    }
    text {
        type = string
        notBlank = true
    }
    count {
        type = integer
        min = 0
    }
    integerText {
        type = integer
    }
    decimalText {
        type = decimal
    }
    flag {
        type = string
        values [
            = true
        ]
    }
    documentation {
        type = string
    }
    anyValue {
        type = any
    }
    keyList {
        type = array
        minItems = 1
        items {
            type = ref
            definition = text
        }
    }
    node {
        type = taggedUnion
        discriminator = type
        cases {
            any {
                type = ref
                definition = anyNode
            }
            array {
                type = ref
                definition = arrayNode
            }
            boolean {
                type = ref
                definition = booleanNode
            }
            decimal {
                type = ref
                definition = decimalNode
            }
            integer {
                type = ref
                definition = integerNode
            }
            kindUnion {
                type = ref
                definition = kindUnionNode
            }
            map {
                type = ref
                definition = mapNode
            }
            null {
                type = ref
                definition = nullNode
            }
            ref {
                type = ref
                definition = referenceNode
            }
            string {
                type = ref
                definition = stringNode
            }
            taggedUnion {
                type = ref
                definition = taggedUnionNode
            }
        }
    }
    anyNode {
        type = map
        keys {
            type {
                type = ref
                definition = typeName
            }
            description {
                type = ref
                definition = documentation
                optional = true
            }
            optional {
                type = ref
                definition = flag
                optional = true
            }
            default {
                type = ref
                definition = anyValue
                optional = true
            }
        }
    }
    nullNode {
        type = map
        keys {
            type {
                type = ref
                definition = typeName
            }
            description {
                type = ref
                definition = documentation
                optional = true
            }
            optional {
                type = ref
                definition = flag
                optional = true
            }
            default {
                type = ref
                definition = anyValue
                optional = true
            }
        }
    }
    stringNode {
        type = map
        keys {
            type {
                type = ref
                definition = typeName
            }
            minLength {
                type = ref
                definition = count
                optional = true
            }
            maxLength {
                type = ref
                definition = count
                optional = true
            }
            notBlank {
                type = ref
                definition = flag
                optional = true
            }
            pattern {
                type = ref
                definition = text
                optional = true
            }
            values {
                type = array
                minItems = 1
                items {
                    type = string
                }
                optional = true
            }
            description {
                type = ref
                definition = documentation
                optional = true
            }
            optional {
                type = ref
                definition = flag
                optional = true
            }
            default {
                type = ref
                definition = anyValue
                optional = true
            }
        }
    }
    integerNode {
        type = map
        keys {
            type {
                type = ref
                definition = typeName
            }
            min {
                type = ref
                definition = integerText
                optional = true
            }
            max {
                type = ref
                definition = integerText
                optional = true
            }
            values {
                type = array
                minItems = 1
                items {
                    type = integer
                }
                optional = true
            }
            description {
                type = ref
                definition = documentation
                optional = true
            }
            optional {
                type = ref
                definition = flag
                optional = true
            }
            default {
                type = ref
                definition = anyValue
                optional = true
            }
        }
    }
    decimalNode {
        type = map
        keys {
            type {
                type = ref
                definition = typeName
            }
            min {
                type = ref
                definition = decimalText
                optional = true
            }
            max {
                type = ref
                definition = decimalText
                optional = true
            }
            minExclusive {
                type = ref
                definition = flag
                optional = true
            }
            maxExclusive {
                type = ref
                definition = flag
                optional = true
            }
            values {
                type = array
                minItems = 1
                items {
                    type = decimal
                }
                optional = true
            }
            description {
                type = ref
                definition = documentation
                optional = true
            }
            optional {
                type = ref
                definition = flag
                optional = true
            }
            default {
                type = ref
                definition = anyValue
                optional = true
            }
        }
    }
    booleanNode {
        type = map
        keys {
            type {
                type = ref
                definition = typeName
            }
            description {
                type = ref
                definition = documentation
                optional = true
            }
            optional {
                type = ref
                definition = flag
                optional = true
            }
            default {
                type = ref
                definition = anyValue
                optional = true
            }
        }
    }
    mapNode {
        type = map
        keys {
            type {
                type = ref
                definition = typeName
            }
            keys {
                type = map
                otherKeys {
                    type = ref
                    definition = node
                }
                optional = true
            }
            otherKeys {
                type = ref
                definition = node
                optional = true
            }
            keyPattern {
                type = ref
                definition = text
                optional = true
            }
            minKeys {
                type = ref
                definition = count
                optional = true
            }
            maxKeys {
                type = ref
                definition = count
                optional = true
            }
            rules {
                type = array
                minItems = 1
                items {
                    type = ref
                    definition = ruleNode
                }
                optional = true
            }
            description {
                type = ref
                definition = documentation
                optional = true
            }
            optional {
                type = ref
                definition = flag
                optional = true
            }
            default {
                type = ref
                definition = anyValue
                optional = true
            }
        }
    }
    arrayNode {
        type = map
        keys {
            type {
                type = ref
                definition = typeName
            }
            items {
                type = ref
                definition = node
            }
            minItems {
                type = ref
                definition = count
                optional = true
            }
            maxItems {
                type = ref
                definition = count
                optional = true
            }
            unique {
                type = ref
                definition = flag
                optional = true
            }
            uniqueKey {
                type = ref
                definition = text
                optional = true
            }
            description {
                type = ref
                definition = documentation
                optional = true
            }
            optional {
                type = ref
                definition = flag
                optional = true
            }
            default {
                type = ref
                definition = anyValue
                optional = true
            }
        }
    }
    referenceNode {
        type = map
        keys {
            type {
                type = ref
                definition = typeName
            }
            definition {
                type = ref
                definition = text
            }
            description {
                type = ref
                definition = documentation
                optional = true
            }
            optional {
                type = ref
                definition = flag
                optional = true
            }
            default {
                type = ref
                definition = anyValue
                optional = true
            }
        }
    }
    taggedUnionNode {
        type = map
        keys {
            type {
                type = ref
                definition = typeName
            }
            discriminator {
                type = ref
                definition = text
            }
            cases {
                type = map
                minKeys = 1
                otherKeys {
                    type = ref
                    definition = node
                }
            }
            description {
                type = ref
                definition = documentation
                optional = true
            }
            optional {
                type = ref
                definition = flag
                optional = true
            }
            default {
                type = ref
                definition = anyValue
                optional = true
            }
        }
    }
    kindUnionNode {
        type = map
        keys {
            type {
                type = ref
                definition = typeName
            }
            string {
                type = ref
                definition = node
                optional = true
            }
            map {
                type = ref
                definition = node
                optional = true
            }
            array {
                type = ref
                definition = node
                optional = true
            }
            null {
                type = ref
                definition = node
                optional = true
            }
            description {
                type = ref
                definition = documentation
                optional = true
            }
            optional {
                type = ref
                definition = flag
                optional = true
            }
            default {
                type = ref
                definition = anyValue
                optional = true
            }
        }
    }
    ruleNode {
        type = taggedUnion
        discriminator = rule
        cases {
            exactlyOne {
                type = map
                keys {
                    rule {
                        type = ref
                        definition = ruleName
                    }
                    keys {
                        type = ref
                        definition = keyList
                    }
                }
            }
            atMostOne {
                type = map
                keys {
                    rule {
                        type = ref
                        definition = ruleName
                    }
                    keys {
                        type = ref
                        definition = keyList
                    }
                }
            }
            allOrNone {
                type = map
                keys {
                    rule {
                        type = ref
                        definition = ruleName
                    }
                    keys {
                        type = ref
                        definition = keyList
                    }
                }
            }
            requires {
                type = map
                keys {
                    rule {
                        type = ref
                        definition = ruleName
                    }
                    key {
                        type = ref
                        definition = text
                    }
                    keys {
                        type = ref
                        definition = keyList
                    }
                }
            }
            memberOf {
                type = map
                keys {
                    rule {
                        type = ref
                        definition = ruleName
                    }
                    key {
                        type = ref
                        definition = text
                    }
                    array {
                        type = ref
                        definition = text
                    }
                }
            }
        }
    }
}
root {
    type = map
    keys {
        riffleSchema {
            type = ref
            definition = version
        }
        description {
            type = ref
            definition = documentation
            optional = true
        }
        root {
            type = ref
            definition = node
        }
        definitions {
            type = map
            otherKeys {
                type = ref
                definition = node
            }
            optional = true
        }
    }
}
```

## 16. Conformance examples

`conformance/schema/` holds the full suite, its manifest, and the contract for running it. The
examples here are the ones a first implementation should pass before opening the suite.

### 16.1 Valid schemas

The schema of §2, the meta-schema of §15, and each schema below MUST load with no problem.

```riffle
riffleSchema = 0.1.0
root {
    type = map
    otherKeys {
        type = any
    }
}
```

```riffle
riffleSchema = 0.1.0
definitions {
    tree {
        type = map
        keys {
            name {
                type = string
            }
            children {
                type = array
                optional = true
                items {
                    type = ref
                    definition = tree
                }
            }
        }
    }
}
root {
    type = ref
    definition = tree
}
```

```riffle
riffleSchema = 0.1.0
root {
    type = map
    keys {
        note {
            type = null
            optional = true
        }
        fallback {
            type = any
            optional = true
            default ~
        }
    }
}
```

```riffle
riffleSchema = 0.1.0
root {
    type = map
    keys {
        shape {
            type = taggedUnion
            discriminator = shape
            cases {
                circle {
                    type = map
                    keys {
                        shape {
                            type = string
                        }
                        radius {
                            type = decimal
                            min = 0
                        }
                    }
                }
                square {
                    type = map
                    keys {
                        shape {
                            type = string
                        }
                        side {
                            type = decimal
                            min = 0
                        }
                    }
                }
            }
        }
    }
}
```

### 16.2 Invalid schemas

Each input is one schema document. It MUST load with exactly the listed problem.

| Input | Category | Path |
| --- | --- | --- |
| `root {\n    type = any\n}` | `MISSING` | `/riffleSchema` |
| `riffleSchema = 2\nroot {\n    type = any\n}` | `UNSUPPORTED_VERSION` | `/riffleSchema` |
| `riffleSchema = 0.1.0\nroot {\n    type = any\n}\nversion = 1` | `UNKNOWN_KEY` | `/version` |
| `riffleSchema = 0.1.0\nroot {\n    type = string\n    minLength = -1\n}` | `OUT_OF_RANGE` | `/root/minLength` |
| `riffleSchema = 0.1.0\nroot {\n    type = null\n}` | `INVALID_ROOT` | `/root` |
| `riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = kindUnion\n            string {\n                type = string\n            }\n            null {\n                type = string\n            }\n        }\n    }\n}` | `INVALID_CONSTRAINT` | `/root/keys/a/null` |
| `riffleSchema = 0.1.0\nroot {\n    type = integer\n    minLength = 3\n}` | `UNKNOWN_KEY` | `/root/minLength` |
| `riffleSchema = 0.1.0\nroot {\n    type = maps\n}` | `NOT_ALLOWED` | `/root/type` |
| `riffleSchema = 0.1.0\nroot {\n    type = map\n    keyPattern = x\n}` | `INVALID_CONSTRAINT` | `/root` |
| `riffleSchema = 0.1.0\nroot {\n    type = string\n    pattern = ([a-z]\n}` | `INVALID_PATTERN` | `/root/pattern` |
| `riffleSchema = 0.1.0\ndefinitions {\n    unused {\n        type = any\n    }\n}\nroot {\n    type = map\n}` | `UNUSED_DEFINITION` | `/definitions/unused` |
| `riffleSchema = 0.1.0\nroot {\n    type = integer\n    min = 1\n    max = 0\n}` | `INVALID_CONSTRAINT` | `/root` |
| `riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = any\n            default = 1\n        }\n    }\n}` | `INVALID_CONSTRAINT` | `/root/keys/a` |
| `riffleSchema = 0.1.0\nroot {\n    type = string\n}` | `INVALID_ROOT` | `/root` |

The first two rows show phase one of §11: an unreadable version stops the load, so nothing else the
document gets wrong is reported. `any` cannot be the root node, because the root of a document is a
map (§9); a schema that wants to accept any document says so with `otherKeys`.

### 16.3 Validation cases

Against the schema of §2:

| Document | Category | Path |
| --- | --- | --- |
| `name = gateway` | — | no problems |
| `name = gateway\nport = 70000` | `OUT_OF_RANGE` | `/port` |
| `name = gateway\ncommand = run\nurl = https://x` | `RULE_VIOLATION` | `/` |
| `name = gateway\nunknown = 1` | `UNKNOWN_KEY` | `/unknown` |
| `name =` | `BLANK` | `/name` |

Against a schema whose root map has `type = map` and a `keys` entry named `mode` with `type = kindUnion`,
`string` node `type = integer`, `map` node `type = map`, `array` node `type = array` with `items`
`type = any`, and `null` node `type = null` (schematic notation; write collections in multiline
Riffle form):

| Document | Category | Path |
| --- | --- | --- |
| `mode = 3` | — | no problems |
| `mode {\n}` | — | no problems |
| `mode ~` | — | no problems |
| `mode = 1.5` | `INVALID_FORMAT` | `/mode` |

Against a schema whose root map has `type = array` in `keys` under the name `values`, with
`unique = true`, and an `items` node with `type = decimal`:

| Document | Category | Path |
| --- | --- | --- |
| `values [\n    = 1\n    = 1.0\n]` | `DUPLICATE` | `/values[1]` |
| `values [\n    = 1\n    = -0\n]` | — | no problems |

### 16.4 Required test categories

An implementation SHOULD have table-driven tests covering: every node type and every keyword of
that type; each category of §10 from data and from a schema; each phase of §11 and the fact that a
failing phase stops the later ones; the order of §12, including the order inside one map, one
array, and one value; `MISSING` with and without a location; every rule of §8; `taggedUnion` and
`kindUnion` selection and rejection; `ref` reuse, recursion through `items` and `keys`, unknown,
unused and circular definitions; the root rule; `values` equality per type, including `-0` and
`1.0`; `unique` and `uniqueKey`; `keyPattern` with and without `otherKeys`; the closed vocabulary;
secrecy of data in every category; explicit null accepted only by `null`, `any`, and a `kindUnion` `null` alternative, rejected as `WRONG_KIND` by scalar, map, array, and tagged-union nodes; presence, defaults, `unique`, `uniqueKey`, and `memberOf` with explicit null; path rendering for valid keys including `.`, and for the root;
diagnostic-only rendering of invalid requested keys containing `/`, `[`, `"` and `U+FEFF`; defaults insertion position, order, recursion and absence; stream validation and stream defaults, including document indexes, stream-global lines, the root line of each document, atomic failure, and a misconfigured schema list; whole-string pattern
matching; a pathological pattern such as `(a+)+b` against 100000 `a` characters; and identical
results from repeated or concurrent validation with one schema.

## 17. Non-goals for schema version 0.1.0

The following are deliberately excluded:

- Building a schema in a host language instead of writing one; a schema document is the only way to
  obtain a schema.
- Extensions, custom keywords, host-language data types, and named formats such as `email` or
  `date-time`.
- A schema reference written in a data document: a data document never names its schema, and a
  legal key such as `riffleSchema` in data is an ordinary key.
- Imports between schema documents, and sharing nodes across documents.
- Warnings, hints, and any problem severity below a problem.
- Implicit insertion of defaults, computed values, coercion of a string into a number, and any
  rewriting of a document by a schema.
- Rules across different maps, and any computation over values.
- Untagged unions, in which every alternative is tried until one fits.
- Schema-aware serialization, and generating a document from a schema.
- Binding a document to typed records, classes, or generated code.

These may be considered in future versions only through explicit changes to this specification.

## 18. Implementation acceptance criteria

An implementation of schema version 0.1.0 is conformant when it:

1. Passes every case of the schema conformance suite in `conformance/schema/`, which is part of
   this contract, and in particular loads every valid schema of the suite, including the
   meta-schema, and rejects every invalid one with exactly the listed categories, paths and lines
   (§11).
2. Reports, for every schema-plus-document case of the suite, exactly the listed problem list, in
   the listed order, with no problem added, missing, or reordered (§12).
3. Enforces the closed vocabulary: no unknown or misplaced keyword is accepted, and no extension
   mechanism is offered (§4).
4. Never places a data value in a category, a path beyond the keys it names, or a reason (§10).
5. Matches `pattern` and `keyPattern` against the whole string, over code points, with an engine
   that cannot backtrack, resolves `\p{…}` from the Unicode 17.0.0 general categories, and accepts and rejects exactly the patterns of every pattern case of the
   suite (§6).
6. Applies the pattern limits of §14 and the portable nesting limit (or a lower host-configured
   limit), including on filled defaults, using traversal that cannot exhaust the host stack.
7. Publishes the meta-schema of §15 unchanged, and shows that it loads and validates itself.
8. Produces identical problem lists for repeated and concurrent runs on one schema and equal
   documents (§12), and, where stream validation or stream defaults are offered, behaves as §12
   and §13 (Streams) state and passes every stream case of the suite.
9. Applies defaults exactly as §13 states, produces the exact output of every defaults case of the
   suite, and never inserts a default in any other situation.
10. Does not introduce undocumented extensions that change the meaning of a conforming version 0.1.0
    schema or document.

## Appendix A: Java mapping (non-normative)

This appendix describes one Java mapping of the schema specification. It is informative and does
not define Riffle schemas.

| Spec concept | Java 17 |
| --- | --- |
| schema | `RiffleSchema`, immutable and thread-safe |
| loading | `RiffleSchema.parse(String)`, `parse(Reader)`, `parse(Path)`; a syntax error is `RiffleParseException`, an invalid schema is `RiffleSchemaException` |
| validating | `RiffleSchema.validate(RiffleObject)`, returning an immutable `List<RiffleProblem>` that is empty exactly when the document is valid; and `Riffle.parseOne(text, schema)`, which is `Riffle.parseOne(text)` followed by validation and throws `RiffleValidationException` when the document is invalid |
| defaults | `RiffleSchema.applyDefaults(RiffleObject)` |
| stream validating | `Riffle.validateDocuments(List<RiffleObject>, RiffleSchema)` or a positional `List<RiffleSchema>`, returning `List<RiffleDocumentProblem>` with zero-based document indexes; `Riffle.applyDefaultsDocuments` applies per-document defaults atomically and throws `RiffleStreamValidationException` |
| stream parsing | `Riffle.parse(...)` returns a non-empty `List<RiffleObject>`; `Riffle.write(List<...>)` writes the canonical stream, and `parseOne`/`writeOne` are the single-document conveniences |
| explicit null | `RiffleNull`, immutable and metadata-free with `RiffleNull.of()`, returned by `RiffleValue.asNull()`; `RiffleJavaValues.toJava` maps it to Java `null` and `fromJava(null)` maps back to explicit `RiffleNull` while preserving it inside maps and lists |
| problem | `RiffleProblem`: `category()`, `path()`, `location()`, `reason()`, value equality |
| category | `RiffleValidationError`, one constant per category of §10 |
| path | `RifflePath`, which renders the absolute syntax of §10.1 of `LANGUAGE_SPEC.md`; `RiffleValue.path()` and `RiffleAccessException.path()` return it, and `RiffleAccessor` resolves one against a root |

All three `parseOne` forms exist for both a schema and a document, so a caller can hold both in
memory and need never touch a file. `parse(Reader)` does not close the reader; `parse(Path)` decodes
strict UTF-8 and names the file in locations. Stream forms of `parse` and the stream validation
helpers accept multiple documents and preserve the same per-document paths and stream-global line
numbers in diagnostics.

`RiffleSchemaException` and `RiffleValidationException` are final subclasses of the sealed
`RiffleException`, so a caller can tell a broken schema, which is a programming error, from invalid
configuration, which is a user error. Both expose the same ordered `List<RiffleProblem>`. Their
message is the first problem, followed by `(and N more problems)` when there are more.

Java counts string length in Unicode code points, not UTF-16 code units, so §5 matches the
specification rather than `String.length()`. Decimal comparison uses
`BigDecimal.compareTo`, not the scale-sensitive `BigDecimal.equals`. Java columns count UTF-16
code units, which is implementation-specific per §10. The pattern engine is a Thompson
construction simulated in lockstep over code points, so it never backtracks and does not use
`java.util.regex`. It applies the pattern limits of §14 exactly: counts up to 1000, 100 nested
groups, and a pattern size of 100,000. Separately, Java
parse, write, validation, defaults, and Java-conversion operations without options use
`RiffleOptions.DEFAULT`, the portable nesting limit of 256. Pass `RiffleOptions.maxDepth(int)` with
a value from 0 to 256 for a lower limit; it applies to a schema document while loading and to the
data tree while validating or filling defaults.

## Appendix B: Informative host-language notes (non-normative)

These notes are guidance for other implementations, not requirements.

**Meta-schema copies.** This repository keeps byte-identical copies of the §15 meta-schema in
`conformance/schema/meta-schema.riffle` and in each implementation's package
(`implementations/java/src/main/resources/io/github/dhoard/riffle/meta-schema.riffle`,
`implementations/python/riffle/meta-schema.riffle`, `implementations/go/meta-schema.riffle`,
`implementations/rust/src/meta-schema.riffle`, and
`implementations/typescript/src/meta-schema.riffle`); `scripts/check-meta-schema.py` checks them against
§15.

**Pattern engines.** RFC 9485 §5 maps an I-Regexp onto other dialects: replace every unescaped `.`
outside a character class with `[^\n\r]`, then anchor the whole expression with `^(?:` … `)$` for
ECMAScript, or `\A(?:` … `)\z` for PCRE, RE2 and Ruby. That mapping is enough to *evaluate* an
I-Regexp, but two parts of this specification need care:

- An engine that backtracks can take exponential time on a pattern such as `(a+)+b` (§6, §14),
  which the ECMAScript, PCRE, and .NET `Regex` mappings do not prevent. A mapping onto a guaranteed
  linear-time engine — RE2, Go `regexp`, Rust `regex`, or a Thompson construction of your own —
  satisfies §6 and §14 directly.
- The RFC 9485 grammar is narrower than the dialects it maps to. Checking that a pattern conforms
  to the profile of §6, rather than accepting whatever the host dialect parses, needs a small
  parser over the grammar of Appendix C.

`\p{…}` needs the Unicode 17.0.0 general categories (§6). Host tables such as `Character.getType`
in Java, `unicodedata` in Python, Go's `unicode` package, or .NET `CharUnicodeInfo` follow the
runtime's own Unicode version, which changes from release to release, so they are not a substitute. This repository
derives one table from `UnicodeData.txt` into
`conformance/schema/unicode/general-category-17.0.0.txt` (merged `first;last;category` ranges,
surrogates omitted) and generates every implementation's table from it with
`scripts/generate-unicode-categories.py`, which `./build.sh` also runs as a check.

**String length.** §5 counts code points: `String.length` in Java counts UTF-16 units,
`String.length` in JavaScript counts UTF-16 units, C# `string.Length` counts UTF-16 code units
(surrogate pairs count as two), `len()` in Python counts code points, and a Rust `str` gives both
through `chars().count()` and `len()`. Use code points.

**Decimal equality.** §5 needs mathematical equality: `BigDecimal.compareTo` in Java, `a == b` on
`decimal.Decimal` in Python, `==` on a decimal or rational type in Rust, and a comparison of the
normalized coefficient and exponent in any language that keeps the text and an exponent directly.
Scale-sensitive equality — `BigDecimal.equals` in Java, or comparing two digit strings — is wrong.
In C#, keep sign, normalized coefficient digits, and a `long` exponent and compare those directly;
`decimal` has a fixed 96-bit mantissa and cannot represent every valid Riffle decimal.

**Ordered maps.** Riffle maps preserve insertion order (Appendix B of `LANGUAGE_SPEC.md`), and a
`keys` map, a `cases` map, and a `definitions` map in a schema document are read in that order,
because §11 and §12 walk them in document order. In C#, `Dictionary` does not preserve insertion
order; keep an ordered entry sequence alongside any lookup index.

**Explicit null.** Riffle explicit null is a present value of its own kind, distinct from an
absent key and from an empty string. In a host language where the same null or `None` value means
both absence and explicit null, keep a presence flag alongside it (as the Python implementation does), or
use a distinct null wrapper (as the C# implementation does with `RiffleNull`). Never let explicit null satisfy a check for absence, and never let it
be converted to text.

> **Guidance for an AI implementer:** Load a schema in the three phases of §11 and stop as soon as
> a phase reports anything. Validate with the traversal and the check order of §12, reporting every
> problem rather than the first one, and give each problem the category, path and reported-at
> location of the table in §10. Reuse the ordinary parser and the interpretations of
> `LANGUAGE_SPEC.md` §13; do not invent a second number grammar, do not coerce a string, and never
> insert a value during validation. Keep data out of every message. Use or build a matching engine
> that cannot backtrack, and check a pattern against the RFC 9485 profile of §6 before using it.
> When a case is not specified here, prefer a problem with a regression test over a permissive
> guess.

## Appendix C: Pattern grammar (normative)

This grammar accepts exactly the patterns that the grammar of RFC 9485 (Figure 1) accepts, plus the
escape `\$`; it is the syntax of §6, written in ABNF (RFC 5234). Every quoted string in it is
case-sensitive, as if written with the `%s` prefix of RFC 7405, and `DIGIT` is `%x30-39`. The
grammar fixes only which patterns are syntactically valid. §6 adds the meaning of `^` and `$`, and
§6 and §14 add the problems that the grammar alone accepts: a class range whose first character is
greater than its last, a range quantifier whose maximum is smaller than its minimum, and the
pattern limits of §14 (counts, group nesting, and pattern size).

```abnf
pattern      = branch *( "|" branch )
branch       = *piece                 ; a branch may be empty: "a|", "()", "(|)"
piece        = atom [ quantifier ]
quantifier   = "*" / "+" / "?" / "{" count [ "," [ count ] ] "}"
count        = 1*DIGIT                ; leading zeros are allowed: "a{01}"
atom         = literal / "." / escape / property / class / "(" pattern ")"
literal      = %x00-27 / %x2C-2D / %x2F-3E / %x40-5A / %x5E-7A / %x7E-D7FF / %xE000-10FFFF
               ; every scalar value except ( ) * + . ? [ \ ] { | }
               ; "$" (%x24) and "^" (%x5E) are literals here; §6 reads them as assertions
escape       = "\" ( "(" / ")" / "*" / "+" / "-" / "." / "?" / "[" / "\" / "]" / "^"
                    / "n" / "r" / "t" / "{" / "|" / "}" / "$" )
               ; "\$" is the profile's addition to RFC 9485
property     = "\p{" category "}" / "\P{" category "}"
category     = "L" [ "l" / "m" / "o" / "t" / "u" ]
             / "M" [ "c" / "e" / "n" ]
             / "N" [ "d" / "l" / "o" ]
             / "P" [ "c" / "d" / "e" / "f" / "i" / "o" / "s" ]
             / "Z" [ "l" / "p" / "s" ]
             / "S" [ "c" / "k" / "m" / "o" ]
             / "C" [ "c" / "f" / "n" / "o" ]
class        = "[" [ "^" ] ( "-" / class-item ) *class-item [ "-" ] "]"
               ; "[^]" is not a class, although this rule alone would read it as
               ; a class holding "^"
class-item   = class-char [ "-" class-char ] / property
class-char   = %x00-2C / %x2E-5A / %x5E-D7FF / %xE000-10FFFF / escape
               ; every scalar value except - [ \ ], or an escape
```
