# RESULTS

## First run (Phase 2, step 1)

Both suites were run exactly once with the Phase-1 code, unchanged (sha256 of every file in
`results/phase1-hashes.txt`, a copy in `snapshots/phase1/`). This section was written from
`results/first-run-language.json` and `results/first-run-schema.json` before any fixture file or
expected value was opened. The full runner output is in `results/first-run-language.txt` and
`results/first-run-schema.txt`.

### Language suite (`spec/conformance/manifest.json`): 222 / 222 passed

| expectation | pass | fail |
| --- | ---: | ---: |
| valid | 38 | 0 |
| invalid | 128 | 0 |
| write | 4 | 0 |
| write-invalid | 6 | 0 |
| path-valid | 12 | 0 |
| path-invalid | 34 | 0 |
| **total** | **222** | **0** |

Failing case ids: none.

### Schema suite (`spec/conformance/schema/manifest.json`): 244 / 244 passed

| expectation | pass | fail |
| --- | ---: | ---: |
| schema-valid | 19 | 0 |
| schema-invalid | 35 | 0 |
| document | 58 | 0 |
| defaults | 6 | 0 |
| pattern-valid | 56 | 0 |
| pattern-invalid | 70 | 0 |
| **total** | **244** | **0** |

Failing case ids: none.

## Headline: a full pass does not certify the untested major guesses

Four **major** guesses are untested by either suite, and taking the opposite reading measurably
changes output:

| Guess | What the opposite reading changes |
| --- | --- |
| G07 | the order of semantic schema problems |
| G12 | the path of CIRCULAR_DEFINITION; the literal text can even point outside the cycle |
| G13 | whether `^*` / `$+` are accepted |
| G26 | the order of semantic schema problems |

An implementation that took all four opposite readings would still pass all 466 cases. On the
experiment's question, the specs got this port to 100%. They do not yet make independent
implementations agree on these behaviors.

The hand-made inputs in `tools/probe_sanity.py` (output in `results/probe-sanity.txt`) already
tell the readings apart. They are proposed as new conformance cases, for these guesses and for the
untested minors G04, G10, G11, G15, G17, G23, G24, and G27.

## Phase 2 triage

No case failed, so no failure needed one of the classes (a) port bug, (b) ambiguous, (c) silent, or
(d) contradiction. The production code was never changed after Phase 1:
`sha256sum -c results/phase1-hashes.txt` reports every file OK. The only Phase-2 edits were to the
port's own tests and tools.

Phase 2 then did three things:

1. **Meta-schema.** `riffle/meta-schema.riffle`, extracted from the §15 code block of
   SCHEMA_SPEC.md, is byte-identical to `spec/conformance/schema/meta-schema.riffle` (sha256
   `261cf736…98b6` for both).
2. **Guess status.** Each Phase-1 guess was flipped to its alternative reading and both suites
   were rerun (`tools/probe_guesses.py` → `results/guess-probes.json`). Every flip that changed no
   case was shown to change behavior on a hand-made input (`tools/probe_sanity.py` →
   `results/probe-sanity.txt`), so "untested" means the suite cannot tell the readings apart.
   Results: **12 confirmed, 0 contradicted, 22 untested** of 34. GUESSES.md gives each status, the
   pinning case ids, and proposed wording.
3. **Contract mismatch.** One mismatch between a contract and its fixtures was found without any
   case failing: G01, class (d). The language README requires rejecting undefined manifest
   fields, but the manifest has three undefined top-level fields. The README is the wrong side.

## Final run

Same code as the first run (hash-verified). Outputs: `results/final-language.{json,txt}` and
`results/final-schema.{json,txt}`.

| suite | expectation | pass | fail |
| --- | --- | ---: | ---: |
| language | valid | 38 | 0 |
| language | invalid | 128 | 0 |
| language | write | 4 | 0 |
| language | write-invalid | 6 | 0 |
| language | path-valid | 12 | 0 |
| language | path-invalid | 34 | 0 |
| **language** | **total** | **222** | **0** |
| schema | schema-valid | 19 | 0 |
| schema | schema-invalid | 35 | 0 |
| schema | document | 58 | 0 |
| schema | defaults | 6 | 0 |
| schema | pattern-valid | 56 | 0 |
| schema | pattern-invalid | 70 | 0 |
| **schema** | **total** | **244** | **0** |

Own tests: `python3 -m pytest -q -p no:cacheprovider tests` → 172 passed. They cover:

- every row of LANGUAGE_SPEC §15.2 and the meanings of §15.1;
- the §10.1 path table;
- §13 boundaries;
- writer forms and refusals;
- 200,000-level parsing;
- the exact 6-problem list of SCHEMA_SPEC §2;
- §16.1–§16.3;
- a meta-schema self-load and self-validation;
- pattern profile cases, and `(a+)+b` against 100,000 `a` characters (about 0.2 s);
- validation and defaults 5,000 levels deep;
- concurrent validation;
- data secrecy in reasons;
- runner self-tests with negative controls.

## Remaining failures

None.

## Where the effort went (even where the spec was clear)

1. **Schema loading (§11).**
   - The per-node stop rule, the walk order, and the two passes over `definitions`. A "cycle" is a
     largest set of definitions, which needs strongly connected components.
   - Bootstrapping a meta-schema that must validate schemas, and itself, before it can be loaded
     through the normal path.
   - This area produced most of the guesses (G07–G12, G26–G29, G34).
2. **Stack-safe traversal everywhere** (LANGUAGE_SPEC §12, SCHEMA_SPEC §14, §18.6).
   - The parser and writer are loops over an explicit stack.
   - Validation and defaults are generators driven by a trampoline, which keeps the exact §12
     problem order without host recursion.
   - Value-model equality and hashing use interning into flat tuples, because CPython's tuple hash
     itself recurses.
   - The canonical output of a deeply nested tree is necessarily quadratic in depth (four spaces
     per level), which matters when testing it.
3. **The pattern engine (§6, §14).**
   - A strict parser for an RFC 9485 grammar that the supplied text does not reproduce (G25).
   - A Thompson NFA whose epsilon closure evaluates `^`/`$` by position.
   - Counted repetition by expansion, with a state budget so nested counts cannot exhaust memory.
4. **Fault precedence (§9.2, §10).**
   - The three document-check passes run before line scanning.
   - Key before value; quoted interior before trailing text; the closer kind before trailing text.
   - Locating the raw-block closer before examining content.
   - The procedure is precise, but every step is a place to get wrong.
5. **Comparison keys (§5, §7).**
   - A number is never equal to a text.
   - The per-element member-node selection for `uniqueKey` goes through ref, kindUnion, and
     taggedUnion.
   - `unique` has to stay linear, which needs hashable keys.
6. **Decimals (§13.2).**
   - Normalization and comparison with exponents near ±2^31 need adjusted-exponent comparison,
     not zero padding.
   - Exponent strings can be arbitrarily long, while Python refuses `int()` on strings over 4,300
     digits. An exponent with more than 4,000 significant digits is therefore out of range by
     argument, not by conversion.
7. **The runners.**
   - Strict field checking: "MUST reject" for undefined fields (G01, G31).
   - The tree notation.
   - Hand-written mini-suites with negative controls, so that a 100% first run could be trusted
     as a result and not taken for a runner that checks nothing.

## Spec observations that needed no guess

These are wording points noticed while implementing. None changed behavior.

- **SCHEMA_SPEC §16.2.** The table gives category and path but no line, although §18 item 1 says
  lines are compared.
- **References outside the spec.** Both specs cite files of the reference implementation that a
  clean-room reader cannot see: `examples/service.schema.riffle` and `src/main/resources/...`.
  Both READMEs end with Java/Maven steps for adding a case.
- **`INVALID_VALUE`.** conformance/README.md lists it as an accessor error, but no built-in
  interpretation can produce it (§13.3: "An application-defined conversion failed").
- **SCHEMA_SPEC §3.** It calls `uniqueKey` names and rule operands keys that "MUST satisfy §6.2 ...
  a parse failure". They are string values, so they can never cause a parse failure (G22).
