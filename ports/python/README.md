# Riffle in Python: a clean-room port

This is Riffle 0.1.0 (`LANGUAGE_SPEC.md`) and Riffle schema version 1 (`SCHEMA_SPEC.md`),
implemented in Python 3 with the standard library only. It is a second implementation of both
specifications, kept to test them: run against the same conformance suites as the Java reference,
any behavior where the two disagree is a gap in the specification or a bug in one of them.

**Current live syntax (updated 2026-12-15).** The live port implements Riffle 0.1.0 with the
unified assignment grammar: every entry uses `=` (`key = value` for a string, `key =~` for explicit
null, `key =<< EOF` for a heredoc, `key ={` / `key =[` for block collections, and `key ={}` /
`key =[]` for empty collections). Keys require horizontal whitespace before `=`, collection and null
operators are contiguous with `=`, old colon forms are `MISSING_ENTRY_DELIMITER`, and values model
four kinds: string, explicit null, map, and array. The live code, tests, meta-schema, and fixtures
have been migrated to that grammar and value model; the live Python suite now runs 294 language
cases and 290 schema cases. This is not the untouched clean-room snapshot described below: the
original experiment, its source snapshot, hashes, and recorded first-run counts (`222` language and
`244` schema cases against the earlier specification) are preserved unchanged as historical
evidence in `snapshots/`, `results/`, `GUESSES.md`, `BOUNDARY.md`, and `RESULTS.md`.

## Provenance

An AI agent wrote this port on 2026-12-13 from `LANGUAGE_SPEC.md`, `SCHEMA_SPEC.md`, and
`conformance/` as of commit `63e0776`, and nothing else: it had no access to the Java source, and
an audit of its tool calls found no read outside its copy of those documents. It wrote the whole
implementation and both runners before it opened any fixture, then ran both suites once and passed
222/222 language and 244/244 schema cases. The experiment record is kept here unchanged:

| Path | Contents |
| --- | --- |
| `GUESSES.md` | Every place the text did not decide a behavior, with what was chosen and whether a fixture confirmed it |
| `RESULTS.md` | First-run and final results |
| `BOUNDARY.md` | What the agent read |
| `results/`, `tools/` | Run outputs, and the tools that tested each guess |
| `snapshots/phase1/` | The code exactly as written in the clean room |

Comparing the port with Java on the guesses the suites did not test found six behaviors where they
disagreed. Each was settled in the specifications and pinned by new fixtures; the Java reference
changed for two of them (G02, G08) and this port for the other four:

- G10: a `requires` rule may name its `key` in `keys` as well (SCHEMA_SPEC §8).
- G13: `^` and `$` take quantifiers, as atoms of the RFC 9485 grammar (SCHEMA_SPEC §6, Appendix C).
- G14: a default is not checked through a `ref` that does not resolve or a malformed union
  (SCHEMA_SPEC §11 check 7).
- G24: an integer comparison key never equals a decimal key (SCHEMA_SPEC §5).

`results/phase1-hashes.txt` verifies the clean-room snapshot, not the live code:
`cd snapshots/phase1 && sha256sum -c ../../results/phase1-hashes.txt` passes. Run against the live
code, it fails for the files changed since the experiment, including `riffle/parser.py`,
`riffle/writer.py`, and `riffle/model.py` for the unified assignment grammar and explicit null,
`riffle/pattern.py` and `riffle/schema.py` for the decisions below, and both runners, changed to
point at this repository's suites.

The runners now default to the suites in this repository. `tools/probe_guesses.py` flips the
experiment's original readings against the live implementation and current suites; it is a
diagnostic tool, and its recorded output in `results/guess-probes.json` remains the historical
first-run evidence, not a claim about the current port. `tools/probe_sanity.py` uses hand-made
inputs with the current live unified-assignment syntax; its G13 and G24 checks report
`PROBE INEFFECTIVE` on the live implementation because those readings are already settled in the
specifications and live code, so the tool exits 1. The original experiment and its evidence were
not rewritten. The clean-room snapshot itself keeps the old grammar untouched and is verified only
by its historical hash manifest.

## Run the conformance suites

From this directory (`ports/python`):

```sh
python3 run_conformance.py            # language suite: ../../conformance/manifest.json
python3 run_schema_conformance.py     # schema suite:   ../../conformance/schema/manifest.json
```

Both runners accept these options:

- `--suite DIR` points at another conformance directory.
- `--json OUT` writes a summary (counts per expectation, failing ids).
- `-v` prints full failure details.

The exit status is 0 when every case passes, 1 when any case fails, and 2 when the manifest is
rejected.

## Other checks

From the repository root, `./build.sh --python-only` runs these tests and both conformance suites, and
fails if pytest is missing.

```sh
python3 -m pytest -q -p no:cacheprovider tests   # the port's own tests (pytest is optional)
python3 tools/probe_guesses.py                   # flip each GUESSES.md entry, list the cases that change
python3 tools/probe_sanity.py                    # show each zero-flip probe does change behavior
```

## Layout

| Path | Contents |
| --- | --- |
| `riffle/parser.py` | Document check, then the §9.2 line scanner (normal, block-comment, and heredoc modes), assignment and heredoc delimiter handling, and explicit stack |
| `riffle/writer.py` | Canonical serializer (§11), including unified `=` operators, explicit null, and deterministic heredoc-delimiter selection; refuses trees no document can hold |
| `riffle/path.py` | Path parsing and rendering (§10.1), including the diagnostic-only quoted form |
| `riffle/access.py` | Interpretations (§13): integer32, integer64, decimal, boolean; reading by path; explicit-null access (`is_null`, `as_null`) |
| `riffle/pattern.py` | Strict I-Regexp profile parser and a Thompson-NFA matcher that runs in linear time |
| `riffle/schema.py` | Schema loading (three phases of §11), validation (§12), and defaults (§13) |
| `riffle/meta-schema.riffle` | The current §15 meta-schema in unified-assignment syntax; byte-identical to the spec text and the suite's copy |
| `run_conformance.py`, `run_schema_conformance.py` | Conformance runners, written from the two READMEs |
| `tests/` | Tests from the spec text (current syntax), pattern tests, runner self-tests on hand-written mini-suites with negative controls |
| `tools/` | Phase-2 evidence tools |
| `results/` | First-run and final outputs, guess-probe results, Phase-1 code hashes |
| `snapshots/phase1/` | The code as it stood before any fixture was opened |
| `GUESSES.md`, `RESULTS.md`, `BOUNDARY.md` | Experiment findings |

## Minimal API

```python
import riffle

doc = riffle.parse(b"port = 8080\nnullable =~\n")          # bytes or str; max_depth=None
riffle.as_int64(riffle.get(doc, "/port"))                  # 8080
riffle.is_null(riffle.get(doc, "/nullable"))               # True
riffle.write(doc)                                          # b"port = 8080\nnullable =~\n"

schema = riffle.load_schema(schema_text)                   # raises RiffleSchemaError(problems)
schema.validate(doc)                                       # [Problem(category, path, line, ...)]
schema.apply_defaults(doc)                                 # new tree; RiffleValidationError if invalid
```

## Documented limits

These are allowed by the spec (§14 of SCHEMA_SPEC, §12 of LANGUAGE_SPEC):

- A range-quantifier count above 1000 is rejected.
- Pattern groups may nest at most 100 levels.
- A compiled pattern may hold at most 100,000 matcher states.
- There is no nesting limit unless the caller passes `max_depth`.
