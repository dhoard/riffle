#!/usr/bin/env python3
"""Runner for the Riffle schema version 0.1.0 conformance suite (conformance/schema/README.md).

Usage:
    python3 run_schema_conformance.py [--suite DIR] [--json OUT] [--verbose]

``DIR`` defaults to ``../../conformance/schema`` next to this file. Exit status is 0 when every
case passes, 1 when a case fails, and 2 when the manifest itself is rejected.
"""

from __future__ import annotations

import argparse
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from riffle import (  # noqa: E402
    Map,
    RiffleConfigurationError,
    RiffleParseError,
    RiffleSchemaError,
    RiffleStreamValidationError,
    RiffleValidationError,
    Str,
    apply_defaults_documents,
    load_schema,
    parse,
    parse_one,
    validate_documents,
    write,
)
from run_conformance import CaseFailure, ManifestError, read_bytes, summarize  # noqa: E402

DEFAULT_SUITE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "conformance", "schema")

TOP_FIELDS = {"schemaVersion", "cases"}
CASE_FIELDS = {
    "schema-valid": ({"schema"}, set()),
    "schema-invalid": ({"schema", "problems"}, set()),
    "document": ({"schema", "input", "problems"}, set()),
    "defaults": ({"schema", "input"}, {"expectedCanonical", "problems"}),
    "pattern-valid": ({"pattern", "matches", "nonMatches"}, set()),
    "pattern-invalid": ({"pattern"}, set()),
    "stream-document": ({"input", "problems"}, {"schema", "schemas"}),
    "stream-defaults": ({"input"}, {"schema", "schemas", "expectedCanonical", "problems"}),
    "stream-misconfigured": ({"schemas", "input"}, set()),
}
PROBLEM_FIELDS = {"category", "path", "line"}
STREAM_PROBLEM_FIELDS = PROBLEM_FIELDS | {"document"}
STREAM_EXPECTATIONS = {"stream-document", "stream-defaults", "stream-misconfigured"}
HARNESS_PATTERN_PATH = "/root/keys/value/pattern"


def check_manifest(manifest) -> None:
    if not isinstance(manifest, dict):
        raise ManifestError("manifest is not a JSON object")
    extra = set(manifest) - TOP_FIELDS
    if extra:
        raise ManifestError(f"undefined manifest field(s) {sorted(extra)}")
    if manifest.get("schemaVersion") != 1:
        raise ManifestError("schemaVersion must be 1")
    if not isinstance(manifest.get("cases"), list):
        raise ManifestError("cases must be an array")
    seen = set()
    for case in manifest["cases"]:
        if not isinstance(case, dict) or not isinstance(case.get("id"), str):
            raise ManifestError("every case needs a string id")
        if case["id"] in seen:
            raise ManifestError(f"duplicate case id {case['id']!r}")
        seen.add(case["id"])


def check_case_fields(case) -> None:
    expectation = case.get("expectation")
    if expectation not in CASE_FIELDS:
        raise ManifestError(f"undefined expectation {expectation!r}")
    required, optional = CASE_FIELDS[expectation]
    present = set(case) - {"id", "expectation"}
    if required - present:
        raise ManifestError(f"missing field(s) {sorted(required - present)}")
    if present - required - optional:
        raise ManifestError(f"undefined field(s) {sorted(present - required - optional)} for {expectation}")
    if expectation in ("defaults", "stream-defaults") and (("expectedCanonical" in case) == ("problems" in case)):
        raise ManifestError(f"a {expectation} case has exactly one of expectedCanonical or problems")
    if expectation in ("stream-document", "stream-defaults") and (("schema" in case) == ("schemas" in case)):
        raise ManifestError(f"a {expectation} case has exactly one of schema or schemas")
    if "schemas" in case and not (isinstance(case["schemas"], list) and case["schemas"]
                                  and all(isinstance(s, str) for s in case["schemas"])):
        raise ManifestError("schemas must be a non-empty array of strings")
    fields = STREAM_PROBLEM_FIELDS if expectation in STREAM_EXPECTATIONS else PROBLEM_FIELDS
    for problem in case.get("problems", []):
        if not isinstance(problem, dict) or set(problem) != fields:
            raise ManifestError("a problem has exactly " + ", ".join(sorted(fields)))
    for field in ("matches", "nonMatches"):
        if field in case and not (isinstance(case[field], list) and all(isinstance(t, str) for t in case[field])):
            raise ManifestError(f"{field} must be an array of strings")
    if "pattern" in case and not isinstance(case["pattern"], str):
        raise ManifestError("pattern must be a string")


def expected_problems(case):
    return [(p["category"], p["path"], p["line"]) for p in case["problems"]]


def got_problems(problems):
    return [(p.category, p.path_text, p.line) for p in problems]


def compare(got, want) -> None:
    if got != want:
        lines = ["problem lists differ", "  got:"]
        lines += [f"    {g}" for g in got] or ["    (none)"]
        lines.append("  expected:")
        lines += [f"    {w}" for w in want] or ["    (none)"]
        raise CaseFailure("\n".join(lines))


def load(suite, relative):
    data = read_bytes(suite, relative)
    try:
        return load_schema(data)
    except RiffleParseError as exc:  # A parse failure never matches a problem list.
        raise CaseFailure(f"schema does not parse: {exc.category} at line {exc.line}")


def load_ok(suite, relative):
    try:
        return load(suite, relative)
    except RiffleSchemaError as exc:
        raise CaseFailure("schema did not load:\n" + "\n".join(f"    {p}" for p in got_problems(exc.problems)))


def parse_input(suite, relative):
    try:
        return parse_one(read_bytes(suite, relative))
    except RiffleParseError as exc:
        raise CaseFailure(f"document does not parse: {exc.category} at line {exc.line}")


def run_schema_valid(suite, case) -> None:
    load_ok(suite, case["schema"])


def run_schema_invalid(suite, case) -> None:
    try:
        load(suite, case["schema"])
    except RiffleSchemaError as exc:
        compare(got_problems(exc.problems), expected_problems(case))
        return
    raise CaseFailure("schema loaded, expected problems")


def run_document(suite, case) -> None:
    schema = load_ok(suite, case["schema"])
    doc = parse_input(suite, case["input"])
    compare(got_problems(schema.validate(doc)), expected_problems(case))


def run_defaults(suite, case) -> None:
    schema = load_ok(suite, case["schema"])
    doc = parse_input(suite, case["input"])
    try:
        filled = schema.apply_defaults(doc)
    except RiffleValidationError as exc:
        if "problems" not in case:
            raise CaseFailure("defaults reported problems:\n" + "\n".join(f"    {p}" for p in got_problems(exc.problems)))
        compare(got_problems(exc.problems), expected_problems(case))
        return
    if "problems" in case:
        raise CaseFailure("defaults succeeded, expected problems")
    out = write([filled])
    expected = read_bytes(suite, case["expectedCanonical"])
    if out != expected:
        raise CaseFailure("canonical bytes differ\n--- got ---\n%r\n--- expected ---\n%r" % (out, expected))


def stream_schemas(suite, case):
    """The case's one schema, or its positional list of schemas."""
    if "schema" in case:
        return load_ok(suite, case["schema"])
    return [load_ok(suite, relative) for relative in case["schemas"]]


def parse_stream(suite, relative):
    try:
        return parse(read_bytes(suite, relative))
    except RiffleParseError as exc:
        raise CaseFailure(f"stream does not parse: {exc.category} at line {exc.line}")


def expected_stream_problems(case):
    return [(p["document"], p["category"], p["path"], p["line"]) for p in case["problems"]]


def got_stream_problems(problems):
    return [(p.document, p.problem.category, p.problem.path_text, p.problem.line) for p in problems]


def run_stream_document(suite, case) -> None:
    schemas = stream_schemas(suite, case)
    documents = parse_stream(suite, case["input"])
    compare(got_stream_problems(validate_documents(documents, schemas)), expected_stream_problems(case))


def run_stream_defaults(suite, case) -> None:
    schemas = stream_schemas(suite, case)
    documents = parse_stream(suite, case["input"])
    try:
        filled = apply_defaults_documents(documents, schemas)
    except RiffleStreamValidationError as exc:
        if "problems" not in case:
            raise CaseFailure("stream defaults reported problems: %s" % got_stream_problems(exc.problems))
        compare(got_stream_problems(exc.problems), expected_stream_problems(case))
        return
    if "problems" in case:
        raise CaseFailure("stream defaults succeeded, expected problems")
    out = write(filled)
    expected = read_bytes(suite, case["expectedCanonical"])
    if out != expected:
        raise CaseFailure("canonical bytes differ\n--- got ---\n%r\n--- expected ---\n%r" % (out, expected))


def run_stream_misconfigured(suite, case) -> None:
    schemas = stream_schemas(suite, case)
    documents = parse_stream(suite, case["input"])
    try:
        validate_documents(documents, schemas)
    except RiffleConfigurationError:
        return
    raise CaseFailure("stream validation accepted a misconfigured schema list")


def harness_schema(pattern: str):
    """The README harness schema, built as a tree and written with the canonical writer."""
    tree = Map.from_pairs([
        ("riffleSchema", Str("0.1.0")),
        ("root", Map.from_pairs([
            ("type", Str("map")),
            ("keys", Map.from_pairs([
                ("value", Map.from_pairs([("type", Str("string")), ("pattern", Str(pattern))])),
            ])),
        ])),
    ])
    return load_schema(write([tree]))


def run_pattern_valid(suite, case) -> None:
    try:
        schema = harness_schema(case["pattern"])
    except RiffleSchemaError as exc:
        raise CaseFailure("pattern rejected:\n" + "\n".join(f"    {p}" for p in got_problems(exc.problems)))
    for text in case["matches"]:
        problems = schema.validate(Map.from_pairs([("value", Str(text))]))
        if problems:
            raise CaseFailure(f"pattern should match {text!r}, got {got_problems(problems)}")
    for text in case["nonMatches"]:
        problems = [(p.category, p.path_text) for p in schema.validate(Map.from_pairs([("value", Str(text))]))]
        if problems != [("PATTERN_MISMATCH", "/value")]:
            raise CaseFailure(f"pattern should not match {text!r}, got {problems}")


def run_pattern_invalid(suite, case) -> None:
    try:
        harness_schema(case["pattern"])
    except RiffleSchemaError as exc:
        got = [(p.category, p.path_text) for p in exc.problems]
        if got != [("INVALID_PATTERN", HARNESS_PATTERN_PATH)]:  # The problem line is not compared for harness-generated schemas.
            raise CaseFailure(f"got {got}")
        return
    raise CaseFailure("pattern accepted, expected INVALID_PATTERN")


RUNNERS = {
    "schema-valid": run_schema_valid,
    "schema-invalid": run_schema_invalid,
    "document": run_document,
    "defaults": run_defaults,
    "pattern-valid": run_pattern_valid,
    "pattern-invalid": run_pattern_invalid,
    "stream-document": run_stream_document,
    "stream-defaults": run_stream_defaults,
    "stream-misconfigured": run_stream_misconfigured,
}


def run_suite(suite: str):
    with open(os.path.join(suite, "manifest.json"), "rb") as fh:
        manifest = json.loads(fh.read().decode("utf-8"))
    check_manifest(manifest)
    results = []
    for case in manifest["cases"]:
        expectation = case.get("expectation")
        try:
            check_case_fields(case)
            RUNNERS[expectation](suite, case)
            results.append((case["id"], expectation, True, ""))
        except CaseFailure as exc:
            results.append((case["id"], expectation, False, str(exc)))
        except ManifestError as exc:
            results.append((case["id"], expectation, False, f"manifest violation: {exc}"))
        except Exception as exc:  # an unexpected exception is a failure, not a crash
            results.append((case["id"], expectation, False, f"unexpected {type(exc).__name__}: {exc}"))
    return results


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--suite", default=DEFAULT_SUITE, help="schema conformance directory")
    parser.add_argument("--json", help="write a JSON summary to this file")
    parser.add_argument("--verbose", "-v", action="store_true", help="print full failure details")
    args = parser.parse_args(argv)
    try:
        results = run_suite(args.suite)
    except ManifestError as exc:
        print(f"manifest rejected: {exc}", file=sys.stderr)
        return 2
    summary = summarize(results, "schema conformance", args.verbose)
    if args.json:
        with open(args.json, "w", encoding="utf-8") as fh:
            json.dump(summary, fh, indent=2)
    return 0 if summary["passed"] == summary["total"] else 1


if __name__ == "__main__":
    sys.exit(main())
