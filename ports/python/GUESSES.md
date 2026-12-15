# GUESSES

Every place where the written text (LANGUAGE_SPEC.md, SCHEMA_SPEC.md, the two conformance
READMEs) did not fully determine a behavior, recorded at the moment the choice was made during
Phase 1, before any fixture or expected value was opened. Phase 2 adds a status
(**confirmed** / **contradicted** / **untested**) and, for failures the fixtures settled, a class
and proposed wording.

Severity: **blocker** (could not determine without fixtures), **major** (independent
implementations would likely diverge), **minor** (wording or clarity only).

---

## G01 Language manifest top-level fields not defined by the README
- **Section:** conformance/README.md "Manifest schema"; manifest.json structure.
- **Question:** The README says "A runner MUST reject a manifest field ... that this file does not
  define" and defines only `schemaVersion` and `cases` at top level. The manifest structure (read
  for field names only) also has `description`, `defaultEncoding`, and `defaultLineEndings`.
- **Readings:** (1) obey the MUST and reject the manifest, so no case can ever run; (2) accept these
  three as informational and keep rejecting anything else.
- **Chosen:** (2). The runner accepts exactly these three extra top-level fields, checks that
  `defaultEncoding` is `UTF-8` and `defaultLineEndings` is `LF` (the README's stated defaults), and
  rejects every other unknown field.
- **Severity:** major (a literal implementation of the README's MUST cannot run the suite).

## G02 Quoted-key scan over the content or over the physical line
- **Section:** LANGUAGE_SPEC §9.2.1 steps 1–3, §4.3.
- **Question:** "If the scan reaches a `\` with no character after it on the line" — for a line
  `"a\<SPACE>` (no colon), is the trailing space "after it on the line" (so `\ ` is an escape and
  the result is UNTERMINATED_STRING), or is the scan over the *content* (trailing whitespace
  removed), giving INVALID_ESCAPE?
- **Readings:** physical line vs content.
- **Chosen:** content. §9.2.1 defines "A quoted key is a content that starts with `"`" and §4.3
  says a line is read as if trailing whitespace were removed.
- **Severity:** minor.

## G03 Case of hexadecimal digits in `\uXXXX`
- **Section:** LANGUAGE_SPEC §5.2.
- **Question:** "four ASCII hexadecimal digits" — are lowercase `a`–`f` accepted?
- **Readings:** both cases; uppercase only (the writer emits uppercase, §11.2).
- **Chosen:** both cases. "ASCII hexadecimal digits" conventionally includes `a`–`f`; only the
  serializer's output is constrained to uppercase.
- **Severity:** minor.

## G04 Fault order inside one path index
- **Section:** LANGUAGE_SPEC §10.1 (index syntax, "leftmost fault decides").
- **Question:** For an index like `[0999999999999]` (leading zero and too large) or
  `[99999999999` (too large and unterminated), which category?
- **Readings:** (1) the index token is first matched against the grammar as a whole; only a
  well-formed index is range-checked; (2) digits are range-checked as soon as they are read.
- **Chosen:** (1): malformed index → INVALID_PATH; well-formed but > 2147483647 → OUT_OF_RANGE.
  "An index whose decimal value is larger" presupposes an index, i.e. a grammatical one.
- **Severity:** minor.

## G05 `unique` / `uniqueKey`: one DUPLICATE per equal pair or per later element
- **Section:** SCHEMA_SPEC §12 step 6 ("reporting the later element of each pair that is equal"),
  §10 (`DUPLICATE` reported at "The later element"), §14 (linear validation time).
- **Question:** Three equal elements form three pairs (0,1), (0,2), (1,2). Is element 2 reported
  once or twice?
- **Readings:** (1) once per pair (element 2 twice, quadratic problem count); (2) once per element
  that equals some earlier element.
- **Chosen:** (2). Reading (1) makes the number of problems quadratic in the array length, which
  conflicts with §14's linear-time requirement; duplicates are reported in element order.
- **Severity:** major.

## G06 `uniqueKey` DUPLICATE: at the element or at its member
- **Section:** SCHEMA_SPEC §10 (`DUPLICATE` → "The later element").
- **Question:** For `uniqueKey : id`, is the path `/list[1]` or `/list[1]/id`?
- **Readings:** element; member.
- **Chosen:** element (path and line of the map element), as the table says for both keywords.
- **Severity:** minor.

## G07 Phase-3 walk: are `ref` targets walked where they are referenced?
- **Section:** SCHEMA_SPEC §11 ("then a ref target only once per definition. The top-level entries
  root and definitions are visited in the document order of the schema document").
- **Question:** Does the walk descend into a definition at the first `ref` that reaches it (so its
  problems appear at that point), with the top-level `definitions` walk then skipping already
  visited definitions; or does it walk `root` and `definitions` as two plain subtrees?
- **Readings:** (1) follow refs (first reach wins, each definition walked once); (2) no ref
  following: root subtree, then each definition in document order (or the reverse, by document
  order of the two top-level entries).
- **Chosen:** (1). The sentence lists "a ref target" among a node's children, which only makes
  sense if the walk follows refs; "only once per definition" then prevents re-walking.
- **Severity:** major (changes the order of semantic problems whenever a referenced definition and
  a later sibling both have problems).

## G08 Shape checks when a `ref` cannot be resolved
- **Section:** SCHEMA_SPEC §11 checks 3, 4, 6 ("each case resolves to a map node", "each
  alternative resolves to", "root resolves to").
- **Question:** If a case, alternative, or root reaches a `ref` to an undeclared definition, or a
  ref chain that never terminates (a CIRCULAR_DEFINITION), is that also INVALID_CONSTRAINT /
  INVALID_ROOT?
- **Readings:** (1) yes, report the shape problem too; (2) no, the resolution failure is reported
  by its own check (UNKNOWN_DEFINITION at the ref node, CIRCULAR_DEFINITION later), so the shape
  check is skipped for that case/alternative.
- **Chosen:** (2). For root this is forced anyway (a ref root stops at check 5 before check 6); for
  cases and alternatives I extend the same "already explained" principle.
- **Scope (as implemented):** the same skip applies wherever a load-time check must resolve a ref
  and cannot: a taggedUnion case's discriminator member that does not resolve is treated as usable;
  a `memberOf` rule whose `key` member, `array` member, or array `items` does not resolve is not
  INVALID_RULE.
- **Severity:** major (but probably rare).

## G09 Several malformed rules on one map node
- **Section:** SCHEMA_SPEC §11 check 8 ("each rule in rules is well-formed") and "A node stops after
  the first problem its own checks report".
- **Question:** If `rules[0]` and `rules[2]` are both malformed, are two INVALID_RULE problems
  reported or one?
- **Readings:** (1) one per malformed rule; (2) only the first, because the node stops after its
  first problem.
- **Chosen:** (2), the literal reading of the stop rule.
- **Severity:** major.

## G10 What counts as "repeats" in a rule
- **Section:** SCHEMA_SPEC §8, §10 (`INVALID_RULE`: "repeats or requires fewer than two members").
- **Question:** For `requires`, is `key` appearing inside `keys` a repetition? Are duplicate entries
  in `keys` a problem for `requires` (§8 only says "at least two distinct members" for the three
  group rules)?
- **Readings:** narrow (only duplicates inside `keys` of the group rules); broad (any member named
  twice by one rule).
- **Chosen:** broad: any rule that names the same member twice across its operands is INVALID_RULE.
- **Severity:** minor.

## G11 `memberOf` "same type"
- **Section:** SCHEMA_SPEC §8 ("an array member whose item node has the same type as that key
  member").
- **Question:** Are types compared after resolving `ref` nodes on both sides? Must the `key` member
  be scalar after resolution?
- **Chosen:** resolve both through `ref` nodes; the key member must resolve to `string`, `integer`,
  `decimal`, or `boolean`; the array member must resolve to `array` whose `items` resolves to a node
  with the same `type` name.
- **Severity:** minor.

## G12 Where a CIRCULAR_DEFINITION is reported
- **Section:** SCHEMA_SPEC §11 pass 10 ("the type entry of the first ref node, in document order,
  that lies inside the cycle's first definition and names a definition of the cycle").
- **Question:** Does "first ref node" include a ref at a data-consuming position (e.g. inside
  `keys`) that names a cycle member, or only the non-consuming refs that form the cycle?
- **Readings:** literal (any ref node inside the definition subtree); intended-cycle (only the refs
  that are edges of the non-consuming cycle).
- **Chosen:** literal. The sentence gives no position restriction.
- **Severity:** major.

## G13 Quantifier after `^` or `$`
- **Section:** SCHEMA_SPEC §6 (`^`/`$` are zero-width assertions; "a quantifier with no preceding
  atom ... are problems"); RFC 9485 grammar (where `^` and `$` are NormalChar atoms).
- **Question:** Is `^*` or `$+` a valid pattern?
- **Readings:** (1) assertions are not atoms, so a quantifier after one has no preceding atom →
  INVALID_PATTERN; (2) "The profile is the RFC 9485 grammar exactly", and in that grammar (as I
  recall it, see G25) `^` (%x5E) and `$` (%x24) are NormalChar atoms, so the grammar accepts `^*`
  and only the meaning changes.
- **Chosen:** (1). §6 calls them "zero-width assertions", and quantifying a zero-width assertion
  is rejected by the regex dialects that RFC 9485 §5.3 maps onto (ECMAScript with the `u` flag).
- **Severity:** major.

## G14 Checking a `default` when the member node's subtree is itself broken
- **Section:** SCHEMA_SPEC §11 check 7.
- **Question:** A default is validated against its member node, but that node may contain an
  invalid pattern deeper down, an unknown `ref`, or a non-terminating ref chain. What does "satisfy"
  mean then?
- **Chosen:** validate leniently: an invalid pattern is treated as matching, and an unresolvable
  ref accepts any value; those faults are reported by their own checks.
- **Severity:** minor.

## G15 `memberOf` when the `array` member's value is not an array
- **Section:** SCHEMA_SPEC §8 ("When both are present ...").
- **Question:** If the data value of the `array` member is a string or map (already a WRONG_KIND
  problem), is the rule checked (and violated) or skipped?
- **Chosen:** skipped: there is no array to search.
- **Severity:** minor.

## G16 Surrogates in a Python `str`
- **Section:** LANGUAGE_SPEC §3.1, §9.2 pass 1, Appendix B.
- **Question:** A Python `str` holds code points, not UTF-16 units; two surrogate code points in a
  row are not a "pair". Is any surrogate code point in host text rejected?
- **Chosen:** yes, every code point in U+D800–U+DFFF in a host string is INVALID_UTF8 (parser) or
  refused (writer).
- **Severity:** minor.

## G17 Which keywords count as "another constraint" next to `values`
- **Section:** SCHEMA_SPEC §4 ("`values` MUST NOT appear together with any other constraint keyword
  of the same node").
- **Question:** Are `description`, `optional`, and `default` constraint keywords?
- **Chosen:** no. Constraint keywords are the type-specific keywords of the §4 table:
  `minLength`, `maxLength`, `notBlank`, `pattern` (string); `min`, `max` (integer); `min`, `max`,
  `minExclusive`, `maxExclusive` (decimal).
- **Severity:** minor.

## G18 Writer rule for an interior `"` vs the one-character string `"`
- **Section:** LANGUAGE_SPEC §11.2 item 3 (table row "`\"` and every other character | Itself,
  unescaped" and the sentence "The one-character string `"` is emitted as `"\""`").
- **Question:** The table alone would produce `"""` for the string `"`. Is the sentence an exception
  to the table?
- **Chosen:** yes, a special case for exactly that string; every other `"` is literal.
- **Severity:** minor (wording).

## G19 Semantic assertion `missing` when the path cannot be applied
- **Section:** conformance/README.md "Semantic assertions" ("`missing` asserts that no key or
  element exists at the path").
- **Question:** If resolving the path hits WRONG_KIND (a key segment applied to a string), does the
  `missing` assertion pass?
- **Chosen:** only an access result of MISSING satisfies `missing`; WRONG_KIND fails the assertion.
- **Severity:** minor.

## G20 Expressing a schema-document parse failure in the schema manifest
- **Section:** SCHEMA_SPEC §3 (a syntax error in a schema is a parse failure, not a problem);
  conformance/schema/README.md.
- **Question:** No expectation kind expresses "this schema does not parse". How does a runner treat
  a parse failure in a `schema-invalid` case?
- **Chosen:** a parse failure is always a case failure in my runner (no problem list can match it).
- **Severity:** minor.

## G21 Line of the pattern-harness INVALID_PATTERN problem
- **Section:** conformance/schema/README.md "The pattern harness".
- **Question:** The harness says "exactly one problem: INVALID_PATTERN at /root/keys/value/pattern"
  but not its line, and allows "any other spelling" of the pattern, which can move the line.
- **Chosen:** compare category, path, and count only.
- **Severity:** minor.

## G22 Names that are values but "MUST satisfy §6.2"
- **Section:** SCHEMA_SPEC §3 ("every name a schema declares — ... a uniqueKey name, and the keys
  named by a rule — ... MUST satisfy §6.2 ... A schema document that holds a key outside that
  alphabet is a parse failure").
- **Question:** `uniqueKey`, rule `keys`/`key`/`array`, and `ref` `definition` are string *values*,
  so they cannot cause a parse failure. Is a value outside the key alphabet a schema problem?
- **Chosen:** no extra check: such a name simply never matches a declared member (INVALID_RULE for
  rules, UNKNOWN_DEFINITION for refs, no participants for `uniqueKey`).
- **Severity:** minor.

## G23 Duplicate keys in a code-built tree
- **Section:** LANGUAGE_SPEC §11.2 ("A serializer MUST reject a value tree that no conforming
  document can hold. This includes ..."); conformance/README.md tree notation (pairs).
- **Question:** The pair notation can express a map with two entries for one key. Is that tree
  refused?
- **Chosen:** yes, refused at construction: no document can hold duplicate keys.
- **Severity:** minor.

## G24 Integer vs decimal comparison keys across different member nodes
- **Section:** SCHEMA_SPEC §5 (comparison keys), §7 (`uniqueKey` per-element member node).
- **Question:** With `uniqueKey` under a `taggedUnion`, one element's member may be `integer` and
  another's `decimal`. Are integer `1` and decimal `1.0` equal?
- **Chosen:** yes: both keys are numbers and are compared mathematically; a number never equals a
  text. String-typed text keys and value-model string equality are the same key.
- **Severity:** minor (corner case).

## G25 The RFC 9485 grammar is normative but not supplied
- **Section:** SCHEMA_SPEC §6 ("The profile is the RFC 9485 grammar exactly"), Appendix B.
- **Question:** RFC 9485 is not in `spec/`, and this experiment forbids the network. The exact
  set of NormalChar, CCchar, and SingleCharEsc code points therefore comes from my memory of the
  RFC, not from the supplied text. §6 restates the escapes and some class rules, but not which
  unescaped characters are legal atoms outside a class.
- **Grammar I implement** (recalled RFC 9485 ABNF plus the §6 profile changes):
  ```
  i-regexp       = branch *( "|" branch )
  branch         = *piece                    ; empty branch allowed: a|, (), (|)
  piece          = atom [ quantifier ]
  quantifier     = "*" / "+" / "?" / "{" QuantExact [ "," [ QuantExact ] ] "}"
  QuantExact     = 1*DIGIT                   ; leading zeros allowed (§6)
  atom           = NormalChar / charClass / "(" i-regexp ")" / "^" / "$"   ; ^ $ are assertions (§6)
  NormalChar     = %x00-23 / %x25-27 / "," / "-" / %x2F-3E / %x40-5A / %x5F-7A
                 / %x7E-D7FF / %xE000-10FFFF          ; RFC: %x00-27 and %x5E-7A (incl. $ and ^)
  charClass      = "." / SingleCharEsc / charClassEsc / charClassExpr
  SingleCharEsc  = "\" ( %x28-2B / "-" / "." / "?" / %x5B-5E / "n" / "r" / "t" / %x7B-7D / "$" )
  charClassEsc   = "\p{" IsCategory "}" / "\P{" IsCategory "}"
  charClassExpr  = "[" [ "^" ] ( "-" / CCE1 ) *CCE1 [ "-" ] "]"
  CCE1           = ( CCchar [ "-" CCchar ] ) / charClassEsc
  CCchar         = %x00-2C / %x2E-5A / %x5E-D7FF / %xE000-10FFFF / SingleCharEsc
  ```
- **Points that rest on recall rather than on the supplied text:**
  - Unescaped `]`, `{`, `}` outside a class are not NormalChar, so `a]`, `a}` and a lone `{` are
    INVALID_PATTERN (confident; the RFC excludes %x5B-5D and %x7B-7D).
  - An empty branch is grammatical (`branch = *piece`), so `a|`, `()`, `(|)` are valid
    (confident).
  - In the RFC, `^` and `$` are NormalChar; the §6 profile reads them as assertions (see G13).
  - Inside a class `^` after the first position, `$`, `.`, `|`, `(`, `)`, `*`, `+`, `?`, `{`, `}`
    are literal CCchar; `[`, `\` (unescaped), `]`, and an interior `-` are not (confident on
    `[`, `]`, `\`, `-`; the rest follows from the ranges as recalled).
  - `\$` inside a class is accepted (the §6 escape list is not restricted to outside classes).
- **Severity:** major (the spec defers its central grammar to a document the implementer may not
  have; a one-character error in NormalChar or CCchar changes accepted patterns).

## G26 Phase-3 walk order of a node's children: document order or the listed order
- **Section:** SCHEMA_SPEC §11 ("The walk visits a node's child nodes in the document order of the
  entries that hold them: the entries of keys in document order, then otherKeys, then items, then
  the entries of cases in document order, then the string, map, and array alternatives").
- **Question:** If a map node writes `otherKeys` before `keys`, or a kindUnion writes `array`
  before `string`, which child is walked first?
- **Readings:** (1) true source order of the holding entries; (2) the fixed order the sentence
  enumerates (keys, otherKeys, items, cases, string, map, array), with document order only inside
  `keys` and `cases`.
- **Chosen:** (2). The enumeration is the more specific statement, and §10's INVALID_CONSTRAINT
  exception also fixes "the order string, map, array" for kindUnion alternatives.
- **Severity:** major (the sentence states both readings at once).

## G27 Unsatisfiable combinations that are not "bound pairs"
- **Section:** SCHEMA_SPEC §11 check 1 ("every bound pair leaves a non-empty range").
- **Question:** Is `maxKeys` smaller than the number of required members, or `minKeys` larger than
  the number of declared keys on a closed map, an INVALID_CONSTRAINT?
- **Chosen:** no. Only the explicit pairs minLength/maxLength, min/max (with exclusive flags),
  minKeys/maxKeys, minItems/maxItems are checked.
- **Severity:** minor.

## G28 Non-consuming ref loops during lenient default checking
- **Section:** SCHEMA_SPEC §11 check 7, §9.
- **Question:** A default is checked during the walk, before pass 10 has rejected circular
  definitions, so its validation can meet a cycle that never consumes data (for example a
  taggedUnion whose case is a ref back to the union). What happens?
- **Chosen:** the validator detects revisiting a node without consuming data and accepts the value
  there (the cycle is reported by pass 10).
- **Severity:** minor.

## G29 Is a definition reached from a `keys` entry a "member node"?
- **Section:** SCHEMA_SPEC §4 ("A member node is a node that is the value of an entry of a keys
  map. Only a member node may carry optional and default"), §11 check 1.
- **Question:** `keys : { a : { type : ref, definition : d } }` with `d : { type : string,
  optional : true }` — is `d` a member node because it describes a member?
- **Readings:** (1) positional: only the node written as the value of a `keys` entry; (2)
  functional: any node that describes a member, including a ref target.
- **Chosen:** (1). A definition node is the value of a `definitions` entry, so `optional` or
  `default` on it is INVALID_CONSTRAINT; the member keywords belong on the `ref` node in `keys`.
- **Severity:** major.

## G30 Which node describes a value while filling defaults
- **Section:** SCHEMA_SPEC §13 items 2–3 ("Filling recurses into the values the input already had
  and into the values it inserted").
- **Question:** §13 does not say how the recursion finds the node for a nested value.
- **Chosen:** the §12 selection: resolve refs, pick the kindUnion alternative for the value's kind,
  pick the taggedUnion case named by the discriminator; then a map entry uses its `keys` member
  node, else `otherKeys`; an array element uses `items`; under `any` nothing is filled.
- **Severity:** minor (the validation traversal is the obvious model).

## G31 Granularity of "a runner MUST reject" in both READMEs
- **Section:** conformance/README.md and conformance/schema/README.md, "Manifest schema".
- **Question:** "A runner MUST reject a manifest field, case field, expectation ... that this file
  does not define" — reject the whole manifest, or fail the case?
- **Chosen:** an undefined top-level field rejects the whole manifest (exit status 2); an
  undefined case field, expectation, kind, `as`, encoding, or options key fails that case with
  "manifest violation" and the run continues. Fields allowed for one expectation but present on
  another also count as undefined for that case.
- **Severity:** minor.

## G32 `map` / `array` accessor assertions with an `error`
- **Section:** conformance/README.md accessor table ("`map`, `array` | the collection itself | no
  `value`; the read must succeed").
- **Question:** "the read must succeed" suggests these assertions never carry `error`, but the
  general rule allows "either an expected value or an expected error".
- **Chosen:** a `map`/`array` accessor may carry `error` (e.g. WRONG_KIND), and without one the
  read must succeed; a `value` on them is a manifest violation.
- **Severity:** minor.

## G33 What a depth-limit breach while filling defaults reports
- **Section:** SCHEMA_SPEC §14 ("When a host supplies a depth limit, the filled result MUST NOT
  exceed it").
- **Question:** No category is given for a filled result that would exceed the limit.
- **Chosen:** the operation fails with RESOURCE_LIMIT_EXCEEDED (the parser's §12 category) and
  returns nothing.
- **Severity:** minor (no fixture can express it: defaults cases have no options).

## G34 kindUnion with one alternative that also has the wrong kind
- **Section:** SCHEMA_SPEC §11 check 4, §10 INVALID_CONSTRAINT exceptions.
- **Question:** The two faults are reported at different places (the union node vs the
  alternative). Which is checked first?
- **Chosen:** the count first (reported at the union node), following the order of the sentence
  "it declares at least two alternatives and each alternative resolves ...".
- **Severity:** minor.

--- end of Phase 1: 34 entries (G01–G34), written before any fixture file or expected value was opened ---

# Phase 2 annotations

Entries above the line are not edited. Phase 2 appends one block per entry below, in the fixed form
`- **Status:** confirmed|contradicted|untested (case: <id>)`, and adds new entries (G35 onward) for
failures the Phase-1 text did not anticipate.

Method. No case failed on the first run, so no failure needed classifying. A status therefore comes
from flipping each guess to its alternative reading (`tools/probe_guesses.py`, output in
`results/guess-probes.json`) and listing the cases that then fail. A guess is **confirmed** only when
a named case fails under the other reading. **Untested** means no case changes, and
`tools/probe_sanity.py` (`results/probe-sanity.txt`) shows that the same flip does change behavior
on a hand-made input, so the suite really does not test it. Where a fixture settled a real
ambiguity, the class it would have had as a failure is given ((b) ambiguous, (c) silent, (d)
contradiction), with proposed wording.

### G01
- **Status:** confirmed (case: language `manifest.json` top level — every run depends on it)
- **Class:** (d) contradiction between conformance/README.md and the manifest. The README says "A
  runner MUST reject a manifest field ... that this file does not define" and defines only
  `schemaVersion` and `cases`. The manifest also carries `description`, `defaultEncoding: "UTF-8"`,
  and `defaultLineEndings: "LF"`. **Wrong side:** the README, which is incomplete; the three fields
  are harmless and agree with the README's prose defaults.
- **Proposed wording:** add to the field table: "`description` (free text), `defaultEncoding`
  (always `UTF-8`), and `defaultLineEndings` (always `LF`) are informative top-level fields; a
  runner ignores `description` and MAY check the other two."

### G02
- **Status:** untested (no input line holds a quoted key ending in `\` plus trailing whitespace)
- **Proposed wording:** §9.2.1 step 2: "If the scan reaches a `\` that is the last character of
  the *content* ...".

### G03
- **Status:** confirmed (cases: invalid.quoted-key-escaped-non-ascii, valid.canonical-escapes,
  valid.canonical-raw-boundaries)
- **Class:** (b) ambiguous, mildly. The fixtures use lowercase hexadecimal digits in `\u` escapes.
- **Proposed wording:** §5.2: "`\uXXXX` (four ASCII hexadecimal digits, `0-9`, `a-f`, or `A-F`)".

### G04
- **Status:** untested (no path-invalid case combines a malformed index with an over-range value)
- **Proposed wording:** §10.1: "An index token that does not match the `index` production is
  INVALID_PATH; only a grammatical index is range-checked."

### G05
- **Status:** confirmed (case: document.comparison-keys — `decimals` holds three equal values and
  expects one DUPLICATE at `/decimals[5]`, not two)
- **Class:** (b) ambiguous: §12 step 6 says "reporting the later element of each pair that is
  equal".
- **Proposed wording:** "then `unique` and `uniqueKey` (DUPLICATE), reported once at each element
  that equals an earlier element, in element order."

### G06
- **Status:** confirmed (cases: document.comparison-keys, document.unique-key-duplicate,
  document.unique-key-undeclared-duplicate — e.g. DUPLICATE at `/records[1]`, not
  `/records[1]/id`)
- **Class:** (b), mild: the §10 table already says "The later element".
- **Proposed wording:** in §7, "a `uniqueKey` DUPLICATE is reported at the element, not at its
  member."

### G07
- **Status:** untested (no schema fixture has two semantic problems whose order depends on whether
  the walk follows refs). The flip does change order: see `results/probe-sanity.txt`.
- **Proposed wording:** §11: "When the walk meets a `ref` node whose definition has not yet been
  walked, it walks that definition next. When the walk reaches the top-level `definitions` entry,
  it walks, in document order, each definition not yet walked."

### G08
- **Status:** confirmed for the root (case: schema.invalid.unknown-and-circular — the root is a ref
  into the cycle `left`→`right`→`left`, and no INVALID_ROOT is expected); untested for taggedUnion
  cases, kindUnion alternatives, and `memberOf` operands.
- **Class:** (c) silent: §11 check 6 says only "it resolves to a map node or a taggedUnion node"
  and never says what happens when resolution does not terminate.
- **Correction to the Phase-1 rationale:** the entry says the root case is "forced anyway"
  because a ref root stops at check 5. In this fixture the root is `ref → left` and `left`
  exists, so check 5 passes. Only the skip-on-unresolvable choice prevents INVALID_ROOT, and the
  probe flip shows it. The fixture settled a real choice; the text did not force it.
- **Proposed wording:** §11: "A check that resolves a `ref` skips the node when the resolution
  meets an undeclared definition or does not terminate; UNKNOWN_DEFINITION or
  CIRCULAR_DEFINITION reports that fault."

### G09
- **Status:** confirmed (case: schema.invalid.rules — five rules, four malformed; only
  `/root/rules[0]` is expected)
- **Class:** (b) ambiguous: "each rule in rules is well-formed" vs "A node stops after the first
  problem its own checks report".
- **Proposed wording:** check 8: "the first rule in `rules`, in order, that is not well-formed
  (INVALID_RULE); later rules of the same node are not reported."

### G10
- **Status:** untested
- **Proposed wording:** §8: "No rule may name the same member twice, counting `key` and the
  entries of `keys` together."

### G11
- **Status:** untested
- **Proposed wording:** §8 memberOf: "the types are compared after resolving `ref` nodes on both
  sides."

### G12
- **Status:** untested (in all four CIRCULAR_DEFINITION fixtures the first ref in the first
  definition is also a cycle edge, so both readings agree)
- **Why it matters:** on the crafted schema in `results/probe-sanity.txt`, the literal reading
  (the port's choice) reports CIRCULAR_DEFINITION at `/definitions/a/cases/x/keys/child/type`.
  That ref sits at a data-consuming position (inside `keys`) and is not an edge of the cycle. The
  edge reading reports at `/definitions/a/cases/y/type`. As written, pass 10 can point outside
  the cycle it reports, which argues for the proposed wording below.
- **Proposed wording:** pass 10: "... at the `type` entry of the first `ref` node, in document
  order, that is an edge of the cycle (a ref at a position that consumes no data) ...".

### G13
- **Status:** untested (no pattern quantifies `^` or `$`)
- **Proposed wording:** §6: "`^` and `$` are not atoms: a quantifier after either is a problem."

### G14
- **Status:** untested (no schema puts a `default` inside a node whose subtree is otherwise broken)

### G15
- **Status:** untested

### G16
- **Status:** untested by the suite, by design (the README says manifests cannot hold unpaired
  surrogates). Covered by `tests/test_spec_examples.py::test_host_string_surrogates_rejected`
  and `test_writer_refusals`.

### G17
- **Status:** untested
- **Proposed wording:** §4: "`values` MUST NOT appear together with another type-specific keyword
  of the §4 table; `description`, `optional`, and `default` are not constraints."

### G18
- **Status:** confirmed (case: write.escapes — the string `"` is written `"\""`)
- **Class:** none; the explicit sentence decides it. Wording only: the table row "`\"` and every
  other character | Itself, unescaped" should say "except the one-character string `"`".

### G19
- **Status:** untested (none of the ten `missing` assertions reaches a WRONG_KIND)

### G20
- **Status:** untested (every schema fixture parses)

### G21
- **Status:** untested (nothing to settle; the harness never states a line)
- **Proposed wording:** README harness: "... exactly one problem: INVALID_PATTERN at
  `/root/keys/value/pattern`; its line is not compared."

### G22
- **Status:** untested (no schema fixture uses a non-key string as `uniqueKey`, a rule operand, or a
  `definition`)
- **Proposed wording:** §3: drop "and the keys named by a rule" and "a uniqueKey name" from the
  sentence about parse failures; those are string values and cannot fail parsing.

### G23
- **Status:** untested (no write-invalid tree repeats a key)

### G24
- **Status:** untested (no `uniqueKey`/`memberOf` compares members of different numeric types)

### G25
- **Status:** confirmed on every point the suite tests:
  - unescaped `]`/`}` rejected (pattern.invalid.close-brace, pattern.invalid.close-bracket);
  - empty branches valid (pattern.valid.empty-branch, pattern.valid.empty-branches,
    pattern.valid.empty-group);
  - `^`/`$` as assertions (pattern.valid.anchors-redundant, caret-alone, caret-inside,
    dollar-alone, dollar-inside);
  - `\$` accepted (pattern.valid.escaped-dollar, pattern.valid.every-single-character-escape);
  - `[` in a class rejected (pattern.invalid.unescaped-open-bracket-in-class);
  - `^` literal after the first class position (pattern.valid.caret-not-first,
    pattern.valid.negated-caret).
- **Class:** (c) silent relative to the supplied text for the first two points: whether `]`, `}`,
  and empty branches are legal is stated only by RFC 9485, which is not supplied. The other points
  are stated in §6.
- Also a (d)-flavored wording issue inside §6: "The profile is the RFC 9485 grammar exactly"
  sits next to two deliberate departures (`^`/`$` reinterpreted as assertions, `\$` added).
  **Wrong side:** the word "exactly".
- **Proposed wording:** reproduce the ABNF in the spec (an appendix), with the profile's changes
  applied, and state explicitly: "Outside a class, unescaped `(`, `)`, `*`, `+`, `.`, `?`, `[`,
  `\`, `]`, `{`, `|`, `}` are syntax; every other character, except `^` and `$`, matches itself.
  A branch may be empty."

### G26
- **Status:** untested (no fixture writes `otherKeys` before `keys` or kindUnion alternatives out
  of string/map/array order; the flip changes order on a crafted schema)
- **Proposed wording:** §11: "The walk visits a node's children in this fixed order, whatever
  their order in the document: ..." (or "in document order", if that is the intent; the current
  sentence says both).

### G27
- **Status:** untested

### G28
- **Status:** untested

### G29
- **Status:** confirmed (case: schema.invalid.optional-on-a-definition — `optional : true` on a
  definition referenced from `keys` is INVALID_CONSTRAINT at `/definitions/name`)
- **Class:** (b) ambiguous, mildly: §4 defines member nodes positionally, but a definition reached
  from `keys` does describe a member.
- **Proposed wording:** §4: "A definition is never a member node, even when a member refers to it;
  `optional` and `default` go on the `ref` node in `keys`."

### G30
- **Status:** confirmed (case: defaults.defaults-unions-selected — defaults inside a taggedUnion case
  and a kindUnion `map` alternative are inserted)
- **Class:** (c) silent: §13 says "Filling recurses" without saying which node describes a value.
- **Proposed wording:** §13 item 3: "Filling selects the node for each value exactly as
  validation does (§12 steps 1–3)."

### G31
- **Status:** untested (the manifests have no undefined case fields)

### G32
- **Status:** confirmed (cases: valid.arrays, valid.interpretation, valid.path-resolution carry
  `map`/`array` accessors with `error`)
- **Class:** (b) ambiguous README wording ("the read must succeed").
- **Proposed wording:** "`map`, `array` | the collection itself | no `value`; without `error`, the
  read must succeed".

### G33
- **Status:** untested (defaults cases take no options)

### G34
- **Status:** confirmed (case: schema.invalid.unions — a kindUnion with one alternative of the wrong
  kind is reported at the union node `/root/keys/mode`, not at the alternative)
- **Class:** (b) ambiguous ordering between two checks reported at different places.
- **Proposed wording:** §11 check 4: "first, fewer than two alternatives (at the union node); only
  then, an alternative of the wrong kind (at that alternative)."

### Tally
- **Severity** (Phase 1): 0 blocker, 10 major (G01, G05, G07, G08, G09, G12, G13, G25, G26, G29),
  24 minor.
- **Status totals:**
  - 12 confirmed (G01, G03, G05, G06, G08 for the root only, G09, G18, G25, G29, G30, G32, G34);
  - 0 contradicted;
  - 22 untested (G02, G04, G07, G10, G11, G12, G13, G14, G15, G16, G17, G19, G20, G21, G22, G23,
    G24, G26, G27, G28, G31, G33).
- No new entries were needed: no Phase-2 failure exposed an ambiguity that Phase 1 had not
  recorded.

# After the experiment

Added when the port moved into the repository; nothing above this heading was changed. Each guess
the suites did not test was run against the Java reference. Where the two disagreed, or the text
was unclear, the specification now decides and a fixture pins the result:

| Guess | Settled as | Where |
| --- | --- | --- |
| G01 | The three top-level fields are defined | conformance/README.md |
| G02 | The quoted-key scan covers the content; Java changed | LANGUAGE_SPEC §9.2.1 |
| G03 | `\u` digits may be either case | LANGUAGE_SPEC §5.2 |
| G04 | Index syntax is checked before range | LANGUAGE_SPEC §10.1 |
| G05, G06 | One DUPLICATE per later element, at the element | SCHEMA_SPEC §7, §12 |
| G07, G26 | The walk follows refs; children in a fixed order | SCHEMA_SPEC §11 |
| G08 | Checks skip a ref that does not resolve; Java changed for `memberOf` and the discriminator | SCHEMA_SPEC §11 |
| G09 | Only the first malformed rule is reported | SCHEMA_SPEC §11 check 8 |
| G10 | `requires` may name its `key` in `keys`; this port changed | SCHEMA_SPEC §8 |
| G11, G15 | memberOf types after resolving refs; skipped when the array value is not an array | SCHEMA_SPEC §8 |
| G12 | The literal reading, kept as Java has it | SCHEMA_SPEC §11 pass 10 |
| G13 | `^` and `$` take quantifiers; this port changed | SCHEMA_SPEC §6, Appendix C |
| G14 | A default is not checked through an unusable ref or union; this port changed | SCHEMA_SPEC §11 check 7 |
| G17 | Only the type-specific keywords conflict with `values` | SCHEMA_SPEC §4 |
| G18 | The writer table names the one-character string `"` as its exception | LANGUAGE_SPEC §11.2 |
| G19, G20, G21, G23, G31, G32 | Runner contracts stated | both conformance READMEs |
| G22 | Names written as values are not checked against the key alphabet | SCHEMA_SPEC §3 |
| G24 | Integer and decimal keys never compare equal; this port changed | SCHEMA_SPEC §5 |
| G25 | The grammar is restated as ABNF | SCHEMA_SPEC Appendix C |
| G27 | Only the listed bound pairs are checked | SCHEMA_SPEC §11 check 1 |
| G29 | A definition is never a member node | SCHEMA_SPEC §4 |
| G30 | Filling selects nodes as validation does | SCHEMA_SPEC §13 |
| G28 | Superseded by G14: such a default is not checked | SCHEMA_SPEC §11 check 7 |
| G33 | Exceeding the limit fails; how it is reported is host-specific | SCHEMA_SPEC §14 |
| G34 | A union with fewer than two alternatives is reported at the union first | SCHEMA_SPEC §11 check 4 |
