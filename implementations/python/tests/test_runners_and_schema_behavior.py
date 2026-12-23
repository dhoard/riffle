"""Runner self-tests on hand-written mini-suites, plus schema behaviors the READMEs ask
implementations to demonstrate with their own tests (concurrency, secrecy, explicit defaults)."""

import json
import os
import shutil
import sys
import tempfile
import threading

import pytest

HERE = os.path.dirname(__file__)
sys.path.insert(0, os.path.join(HERE, ".."))

import run_conformance  # noqa: E402
import run_schema_conformance  # noqa: E402
from riffle import load_schema, parse_one as parse, write_one as write  # noqa: E402
from test_spec_examples import BAD_SERVICE, SERVICE_SCHEMA  # noqa: E402

MINI = os.path.join(HERE, "mini")


def test_language_runner_mini_suite_passes():
    results = run_conformance.run_suite(os.path.join(MINI, "language"))
    assert all(ok for _, _, ok, _ in results), results


def test_language_runner_negative_controls_fail():
    results = run_conformance.run_suite(os.path.join(MINI, "language-negative"))
    assert not any(ok for _, _, ok, _ in results), results


def test_schema_runner_mini_suite_passes():
    results = run_schema_conformance.run_suite(os.path.join(MINI, "schema"))
    assert all(ok for _, _, ok, _ in results), results


def test_schema_runner_negative_controls_fail():
    results = run_schema_conformance.run_suite(os.path.join(MINI, "schema-negative"))
    assert not any(ok for _, _, ok, _ in results), results


@pytest.mark.parametrize("runner,suite", [(run_conformance, "language"), (run_schema_conformance, "schema")])
def test_runners_reject_undefined_fields(runner, suite):
    with tempfile.TemporaryDirectory() as tmp:
        target = os.path.join(tmp, "suite")
        shutil.copytree(os.path.join(MINI, suite), target)
        path = os.path.join(target, "manifest.json")
        manifest = json.load(open(path))
        manifest["extraTopLevel"] = 1
        json.dump(manifest, open(path, "w"))
        with pytest.raises(runner.ManifestError):
            runner.run_suite(target)
        del manifest["extraTopLevel"]
        manifest["cases"][0]["surprise"] = True
        json.dump(manifest, open(path, "w"))
        results = runner.run_suite(target)
        assert not results[0][2] and "manifest violation" in results[0][3]


def test_repeated_and_concurrent_validation_is_identical():
    schema = load_schema(SERVICE_SCHEMA)
    doc = parse(BAD_SERVICE)
    baseline = [p.key() for p in schema.validate(doc)]
    results = []

    def work():
        for _ in range(20):
            results.append([p.key() for p in schema.validate(parse(BAD_SERVICE))])

    threads = [threading.Thread(target=work) for _ in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert len(results) == 160 and all(r == baseline for r in results)


def test_no_data_in_problem_reasons():
    schema = load_schema(SERVICE_SCHEMA)
    secret = "s3cr3t-value"
    doc = parse(f"name = {secret}\nport = {secret}\nurl = {secret}\nenv {{\n    lower{secret.replace('-', '_')} = {secret}\n}}\n")
    problems = schema.validate(doc)
    assert problems
    for p in problems:
        assert secret not in p.reason and secret not in p.category


def test_defaults_only_by_explicit_operation():
    schema = load_schema(SERVICE_SCHEMA)
    doc = parse("name = gateway\n")
    assert schema.validate(doc) == []
    assert "port" not in doc.entries  # validation inserted nothing
    filled = schema.apply_defaults(doc)
    assert "port" not in doc.entries  # the input is unchanged
    assert write(filled) == b"name = gateway\nport = 8080\n"


def test_deep_validation_and_defaults_without_recursion():
    from test_spec_examples import VALID_16_1

    tree_schema = VALID_16_1[1].replace(
        "            children {\n                type = array\n                optional = true\n",
        "            tag {\n                type = string\n                optional = true\n                default = leaf\n            }\n"
        "            children {\n                type = array\n                optional = true\n",
    )
    schema = load_schema(tree_schema)
    # Each level adds a map and an array; 1 + 2 * 127 = 255 stays within the portable limit.
    depth = 127
    text = "name = n\nchildren [\n" + "{\nname = n\nchildren [\n" * depth + "]\n}\n" * depth + "]\n"
    doc = parse(text)
    assert schema.validate(doc) == []
    filled = schema.apply_defaults(doc)
    node = filled
    for _ in range(depth):
        assert node.entries["tag"].text == "leaf"
        node = node.entries["children"].items[0]
    bad = parse(text + "extra = 1\n")
    assert [p.category for p in schema.validate(bad)] == ["UNKNOWN_KEY"]

    # A tree built in code may be far deeper: validation still finishes without recursion, and a
    # filled result deeper than the limit is refused rather than returned.
    from riffle import Arr, Map, RiffleWriteError, Str

    deep = Map({"name": Str("n"), "children": Arr([])})
    for _ in range(5000):
        deep = Map({"name": Str("n"), "children": Arr([deep])})
    assert schema.validate(deep) == []
    with pytest.raises(RiffleWriteError):
        schema.apply_defaults(deep)
