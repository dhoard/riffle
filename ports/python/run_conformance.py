#!/usr/bin/env python3
"""Runner for the Riffle 0.1.0 language conformance suite (conformance/README.md).

Usage:
    python3 run_conformance.py [--suite DIR] [--json OUT] [--verbose]

``DIR`` defaults to ``../../conformance`` next to this file. Exit status is 0 when every case
passes, 1 when a case fails, and 2 when the manifest itself is rejected.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from collections import Counter, OrderedDict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from riffle import (  # noqa: E402
    Arr,
    Map,
    Null,
    RiffleAccessError,
    RiffleError,
    RiffleParseError,
    RiffleWriteError,
    Str,
    as_array,
    as_boolean,
    as_decimal,
    as_int32,
    as_int64,
    as_map,
    as_null,
    as_string,
    parse,
    parse_path,
    render_path,
    resolve,
    semantic_equal,
    write,
)

DEFAULT_SUITE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "conformance")

TOP_FIELDS = {"schemaVersion", "cases"}
# Present in the manifest but not defined by the README (GUESSES G01); accepted, with their values
# checked against the README's stated defaults.
UNDOCUMENTED_TOP_FIELDS = {"description": None, "defaultEncoding": "UTF-8", "defaultLineEndings": "LF"}

CASE_FIELDS = {
    "valid": ({"input", "expectedCanonical", "semantics"}, {"accessors", "options", "encoding"}),
    "invalid": ({"input", "errorCategory", "errorLine"}, {"options", "encoding"}),
    "write": ({"tree", "expectedCanonical"}, {"options"}),
    "write-invalid": ({"tree"}, {"options"}),
    "path-valid": ({"path", "segments"}, set()),
    "path-invalid": ({"path", "error"}, set()),
}
ENCODINGS = {"UTF-8 with BOM", "invalid UTF-8"}
KINDS = {"string", "null", "map", "array", "missing"}
ACCESSOR_AS = {"string", "integer32", "integer64", "decimal", "boolean", "map", "array", "null"}
ACCESS_ERRORS = {"MISSING", "WRONG_KIND", "INVALID_FORMAT", "OUT_OF_RANGE", "INVALID_VALUE"}
PATH_ERRORS = {"INVALID_PATH", "OUT_OF_RANGE"}
OPTION_KEYS = {"maxDepth"}


class ManifestError(Exception):
    """The manifest breaks the README contract."""


class CaseFailure(Exception):
    """A case did not meet its expectation."""


# ------------------------------------------------------------------------------------------------
# Manifest checks


def check_manifest(manifest) -> None:
    if not isinstance(manifest, dict):
        raise ManifestError("manifest is not a JSON object")
    for field in manifest:
        if field not in TOP_FIELDS and field not in UNDOCUMENTED_TOP_FIELDS:
            raise ManifestError(f"undefined manifest field {field!r}")
    for field, expected in UNDOCUMENTED_TOP_FIELDS.items():
        if field in manifest and expected is not None and manifest[field] != expected:
            raise ManifestError(f"manifest field {field!r} has an unsupported value")
    if manifest.get("schemaVersion") != 1:
        raise ManifestError("schemaVersion must be 1")
    cases = manifest.get("cases")
    if not isinstance(cases, list):
        raise ManifestError("cases must be an array")
    seen = set()
    for case in cases:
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
    missing = required - present
    if missing:
        raise ManifestError(f"missing field(s) {sorted(missing)}")
    extra = present - required - optional
    if extra:
        raise ManifestError(f"undefined field(s) {sorted(extra)} for {expectation}")
    if "encoding" in case and case["encoding"] not in ENCODINGS:
        raise ManifestError(f"undefined encoding {case['encoding']!r}")
    if "options" in case:
        options = case["options"]
        if not isinstance(options, dict) or set(options) - OPTION_KEYS:
            raise ManifestError("undefined options key")
        if "maxDepth" in options and (not isinstance(options["maxDepth"], int) or isinstance(options["maxDepth"], bool)):
            raise ManifestError("maxDepth must be a JSON number")
    if expectation == "invalid" and (not isinstance(case["errorLine"], int) or isinstance(case["errorLine"], bool)):
        raise ManifestError("errorLine must be a JSON number")
    for assertion in case.get("semantics", []):
        if not isinstance(assertion, dict) or set(assertion) - {"path", "kind", "value"}:
            raise ManifestError("undefined semantic assertion field")
        if assertion.get("kind") not in KINDS:
            raise ManifestError(f"undefined semantic kind {assertion.get('kind')!r}")
        if (assertion["kind"] == "string") != ("value" in assertion):
            raise ManifestError("a semantic value is given exactly for kind string")
    for accessor in case.get("accessors", []):
        if not isinstance(accessor, dict) or set(accessor) - {"path", "as", "value", "error"}:
            raise ManifestError("undefined accessor field")
        if accessor.get("as") not in ACCESSOR_AS:
            raise ManifestError(f"undefined accessor as {accessor.get('as')!r}")
        if ("value" in accessor) == ("error" in accessor) and accessor["as"] not in ("map", "array", "null"):
            raise ManifestError("an accessor has exactly one of value or error")
        if "value" in accessor and accessor["as"] in ("map", "array", "null"):
            raise ManifestError("map, array and null accessors take no value")
        if "error" in accessor and accessor["error"] not in ACCESS_ERRORS:
            raise ManifestError(f"undefined access error {accessor['error']!r}")
    if expectation == "path-invalid" and case["error"] not in PATH_ERRORS:
        raise ManifestError(f"undefined path error {case['error']!r}")
    if expectation == "path-valid":
        for seg in case["segments"]:
            if not isinstance(seg, dict) or len(seg) != 1 or not (set(seg) <= {"key", "index"}):
                raise ManifestError("a segment is {key} or {index}")


# ------------------------------------------------------------------------------------------------
# Helpers


def build_tree(notation):
    """Build a value from the README tree notation; refusals propagate as RiffleWriteError."""
    if isinstance(notation, str):
        return Str(notation)
    if isinstance(notation, dict) and len(notation) == 1:
        if "map" in notation and isinstance(notation["map"], list):
            pairs = []
            for pair in notation["map"]:
                if not (isinstance(pair, list) and len(pair) == 2 and isinstance(pair[0], str)):
                    raise ManifestError("a map entry is a [key, value] pair")
                pairs.append((pair[0], build_tree(pair[1])))
            return Map.from_pairs(pairs)
        if "array" in notation and isinstance(notation["array"], list):
            return Arr([build_tree(item) for item in notation["array"]])
        if "null" in notation and notation["null"] is True:
            return Null()
    raise ManifestError("undefined tree notation")


def read_bytes(suite: str, relative: str) -> bytes:
    with open(os.path.join(suite, *relative.split("/")), "rb") as fh:
        return fh.read()


def max_depth_of(case):
    return case.get("options", {}).get("maxDepth")


def interpret(value, as_name: str) -> str:
    if as_name == "string":
        return as_string(value)
    if as_name == "integer32":
        return str(as_int32(value))
    if as_name == "integer64":
        return str(as_int64(value))
    if as_name == "decimal":
        return str(as_decimal(value))
    if as_name == "boolean":
        return "true" if as_boolean(value) else "false"
    if as_name == "map":
        as_map(value)
        return None
    if as_name == "null":
        as_null(value)
        return None
    as_array(value)
    return None


def check_semantics(doc, assertions) -> None:
    for assertion in assertions:
        path, kind = assertion["path"], assertion["kind"]
        try:
            value = resolve(doc, path)
        except RiffleAccessError as exc:
            if kind == "missing" and exc.category == "MISSING":
                continue
            raise CaseFailure(f"semantic {path}: expected {kind}, got access error {exc.category}")
        if kind == "missing":
            raise CaseFailure(f"semantic {path}: expected missing, found a value")
        if kind == "string":
            if not isinstance(value, Str):
                raise CaseFailure(f"semantic {path}: expected string, got another kind")
            if value.text != assertion["value"]:
                raise CaseFailure(f"semantic {path}: string text differs")
        elif kind == "null":
            if not isinstance(value, Null):
                raise CaseFailure(f"semantic {path}: expected null, got another kind")
        elif kind == "map" and not isinstance(value, Map):
            raise CaseFailure(f"semantic {path}: expected map")
        elif kind == "array" and not isinstance(value, Arr):
            raise CaseFailure(f"semantic {path}: expected array")


def check_accessors(doc, accessors) -> None:
    for accessor in accessors:
        path, as_name = accessor["path"], accessor["as"]
        try:
            value = resolve(doc, path)
            got = interpret(value, as_name)
        except RiffleAccessError as exc:
            if "error" in accessor and exc.category == accessor["error"]:
                continue
            raise CaseFailure(f"accessor {path} as {as_name}: unexpected {exc.category}")
        if "error" in accessor:
            raise CaseFailure(f"accessor {path} as {as_name}: expected {accessor['error']}, read succeeded")
        if "value" in accessor and got != accessor["value"]:
            raise CaseFailure(f"accessor {path} as {as_name}: got {got!r}, expected {accessor['value']!r}")


# ------------------------------------------------------------------------------------------------
# Expectations


def run_valid(suite, case) -> None:
    data = read_bytes(suite, case["input"])
    if case.get("encoding") == "UTF-8 with BOM" and not data.startswith(b"\xef\xbb\xbf"):
        raise CaseFailure("fixture marked 'UTF-8 with BOM' does not start with a BOM")
    depth = max_depth_of(case)
    try:
        doc = parse(data, depth)
    except RiffleParseError as exc:
        raise CaseFailure(f"parse failed: {exc.category} at line {exc.line}")
    out = write(doc, depth)
    expected = read_bytes(suite, case["expectedCanonical"])
    if out != expected:
        raise CaseFailure("canonical bytes differ\n--- got ---\n%r\n--- expected ---\n%r" % (out, expected))
    again = parse(out, depth)
    if not semantic_equal(doc, again):
        raise CaseFailure("canonical output does not reparse to an equal tree")
    if write(again, depth) != out:
        raise CaseFailure("second write differs")
    check_semantics(doc, case["semantics"])
    check_accessors(doc, case.get("accessors", []))


def run_invalid(suite, case) -> None:
    data = read_bytes(suite, case["input"])
    try:
        parse(data, max_depth_of(case))
    except RiffleParseError as exc:
        got = (exc.category, exc.line)
        want = (case["errorCategory"], case["errorLine"])
        if got != want:
            raise CaseFailure(f"got {got[0]} at line {got[1]}, expected {want[0]} at line {want[1]}")
        return
    raise CaseFailure(f"parsed, expected {case['errorCategory']} at line {case['errorLine']}")


def run_write(suite, case) -> None:
    tree = build_tree(case["tree"])
    depth = max_depth_of(case)
    try:
        out = write(tree, depth)
    except RiffleWriteError as exc:
        raise CaseFailure(f"writer refused the tree: {exc}")
    expected = read_bytes(suite, case["expectedCanonical"])
    if out != expected:
        raise CaseFailure("canonical bytes differ\n--- got ---\n%r\n--- expected ---\n%r" % (out, expected))
    if not semantic_equal(parse(out, depth), tree):
        raise CaseFailure("output does not parse back to the tree")


def run_write_invalid(suite, case) -> None:
    try:
        tree = build_tree(case["tree"])
    except RiffleWriteError:
        return
    try:
        write(tree, max_depth_of(case))
    except RiffleWriteError:
        return
    raise CaseFailure("writer produced output for a tree no document can hold")


def run_path_valid(suite, case) -> None:
    try:
        segments = parse_path(case["path"])
    except RiffleAccessError as exc:
        raise CaseFailure(f"path refused with {exc.category}")
    got = [{"index": str(s)} if isinstance(s, int) else {"key": s} for s in segments]
    if got != case["segments"]:
        raise CaseFailure(f"segments {got} differ from {case['segments']}")
    rendered = render_path(segments)
    if rendered != case["path"]:
        raise CaseFailure(f"rendered {rendered!r}")


def run_path_invalid(suite, case) -> None:
    try:
        parse_path(case["path"])
    except RiffleAccessError as exc:
        if exc.category != case["error"]:
            raise CaseFailure(f"got {exc.category}, expected {case['error']}")
        return
    raise CaseFailure(f"path accepted, expected {case['error']}")


RUNNERS = {
    "valid": run_valid,
    "invalid": run_invalid,
    "write": run_write,
    "write-invalid": run_write_invalid,
    "path-valid": run_path_valid,
    "path-invalid": run_path_invalid,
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
        except (RiffleError, Exception) as exc:  # an unexpected exception is a failure, not a crash
            results.append((case["id"], expectation, False, f"unexpected {type(exc).__name__}: {exc}"))
    return results


def summarize(results, title: str, verbose: bool, stream=sys.stdout) -> dict:
    by_kind: "OrderedDict[str, Counter]" = OrderedDict()
    for _, expectation, ok, _ in results:
        by_kind.setdefault(expectation, Counter())["pass" if ok else "fail"] += 1
    failures = [(cid, exp, msg) for cid, exp, ok, msg in results if not ok]
    for cid, exp, msg in failures if verbose else []:
        print(f"FAIL {cid} [{exp}]: {msg}", file=stream)
    if not verbose:
        for cid, exp, msg in failures:
            print(f"FAIL {cid} [{exp}]: {msg.splitlines()[0] if msg else ''}", file=stream)
    total_pass = sum(c["pass"] for c in by_kind.values())
    print(f"\n{title}: {total_pass}/{len(results)} passed", file=stream)
    for kind, counts in by_kind.items():
        print(f"  {kind:16s} pass {counts['pass']:4d}  fail {counts['fail']:4d}", file=stream)
    return {
        "suite": title,
        "total": len(results),
        "passed": total_pass,
        "byExpectation": {k: {"pass": v["pass"], "fail": v["fail"]} for k, v in by_kind.items()},
        "failures": [{"id": cid, "expectation": exp, "message": msg} for cid, exp, msg in failures],
    }


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--suite", default=DEFAULT_SUITE, help="conformance directory")
    parser.add_argument("--json", help="write a JSON summary to this file")
    parser.add_argument("--verbose", "-v", action="store_true", help="print full failure details")
    args = parser.parse_args(argv)
    try:
        results = run_suite(args.suite)
    except ManifestError as exc:
        print(f"manifest rejected: {exc}", file=sys.stderr)
        return 2
    summary = summarize(results, "language conformance", args.verbose)
    if args.json:
        with open(args.json, "w", encoding="utf-8") as fh:
            json.dump(summary, fh, indent=2)
    return 0 if summary["passed"] == summary["total"] else 1


if __name__ == "__main__":
    sys.exit(main())
