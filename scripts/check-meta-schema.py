#!/usr/bin/env python3
"""Check or synchronize the live Riffle meta-schema copies against SCHEMA_SPEC.md §15.

Usage:
  python3 scripts/check-meta-schema.py            # non-mutating --check (default)
  python3 scripts/check-meta-schema.py --check
  python3 scripts/check-meta-schema.py --sync     # write the live copies from the normative fence
  python3 scripts/check-meta-schema.py --self-test
"""

from __future__ import annotations

import argparse
import os
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPEC = "SCHEMA_SPEC.md"
TARGETS = [
    "conformance/schema/meta-schema.riffle",
    "implementations/java/src/main/resources/io/github/dhoard/riffle/meta-schema.riffle",
    "implementations/python/riffle/meta-schema.riffle",
    "implementations/go/meta-schema.riffle",
    "implementations/rust/src/meta-schema.riffle",
    "implementations/typescript/src/meta-schema.riffle",
    "implementations/csharp/src/Riffle/Resources/meta-schema.riffle",
    "implementations/zig/src/meta-schema.riffle",
    "implementations/lua/riffle/meta-schema.riffle",
]
HEADING = "## 15. Meta-schema"


def extract_spec_meta_schema(spec_text: str) -> bytes:
    """Return the exact bytes of the fenced §15 meta-schema, including its final newline."""
    headings = [line for line in spec_text.splitlines() if line.startswith("## 15.")]
    if len(headings) != 1 or headings[0].strip() != HEADING:
        raise ValueError("SCHEMA_SPEC.md must have exactly one '## 15. Meta-schema' heading")
    section = spec_text.index(HEADING) + len(HEADING)
    # Bound the search to the §15 section (up to the next level-2 heading).
    rest = spec_text[section:]
    next_heading = rest.find("\n## ")
    if next_heading >= 0:
        rest = rest[:next_heading]
    fence_start = rest.find("```riffle\n")
    if fence_start < 0:
        raise ValueError("SCHEMA_SPEC.md §15 has no ```riffle fence")
    if rest.find("```riffle\n", fence_start + 1) >= 0:
        raise ValueError("SCHEMA_SPEC.md §15 has more than one ```riffle fence")
    content_start = fence_start + len("```riffle\n")
    fence_end = rest.find("\n```\n", content_start)
    if fence_end < 0:
        raise ValueError("SCHEMA_SPEC.md §15 fence is not closed")
    return rest[content_start : fence_end + 1].encode("utf-8")


def check(root: str) -> list[str]:
    problems: list[str] = []
    spec_path = os.path.join(root, SPEC)
    with open(spec_path, encoding="utf-8", newline="") as fh:
        spec_text = fh.read()
    normative = extract_spec_meta_schema(spec_text)
    for rel in TARGETS:
        path = os.path.join(root, rel)
        if not os.path.isfile(path):
            problems.append(f"missing meta-schema copy: {rel}")
            continue
        with open(path, "rb") as fh:
            data = fh.read()
        if data != normative:
            problems.append(f"meta-schema copy differs from SCHEMA_SPEC.md §15 fence: {rel}")
    return problems


def sync(root: str) -> None:
    spec_path = os.path.join(root, SPEC)
    with open(spec_path, encoding="utf-8", newline="") as fh:
        spec_text = fh.read()
    normative = extract_spec_meta_schema(spec_text)
    for rel in TARGETS:
        path = os.path.join(root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as fh:
            fh.write(normative)


def self_test() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        with open(os.path.join(tmp, SPEC), "w", encoding="utf-8", newline="") as fh:
            fh.write("# Spec\n\n## 15. Meta-schema\n\n```riffle\nriffleSchema = 0.1.0\n```\n")
        sync(tmp)
        if check(tmp):
            raise AssertionError("freshly synchronized copies should check clean")
        victim = os.path.join(tmp, TARGETS[0])
        with open(victim, "ab") as fh:
            fh.write(b"tampered\n")
        if not check(tmp):
            raise AssertionError("mismatch was not detected")
        with open(os.path.join(tmp, SPEC), "w", encoding="utf-8") as fh:
            fh.write("# Spec\n\n## 15. Meta-schema\n\nno fence here\n")
        try:
            extract_spec_meta_schema(open(os.path.join(tmp, SPEC), encoding="utf-8").read())
        except ValueError:
            pass
        else:
            raise AssertionError("missing fence was not rejected")
    print("meta-schema check self-test passed")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--check", action="store_true", help="verify copies (default)")
    group.add_argument("--sync", action="store_true", help="write copies from the spec fence")
    group.add_argument("--self-test", action="store_true", help="exercise mismatch detection")
    args = parser.parse_args(argv)
    if args.self_test:
        try:
            self_test()
        except AssertionError as exc:
            print(f"meta-schema self-test failed: {exc}", file=sys.stderr)
            return 1
        return 0
    try:
        if args.sync:
            sync(ROOT)
            print("synchronized the live meta-schema copies")
            return 0
        problems = check(ROOT)
    except (OSError, ValueError) as exc:
        print(f"meta-schema check error: {exc}", file=sys.stderr)
        return 1
    if problems:
        for problem in problems:
            print(f"ERROR: {problem}", file=sys.stderr)
        print("run: python3 scripts/check-meta-schema.py --sync", file=sys.stderr)
        return 1
    print(f"meta-schema: {len(TARGETS)} live copies match SCHEMA_SPEC.md §15")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
