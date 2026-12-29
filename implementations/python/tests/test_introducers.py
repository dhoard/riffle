"""Value introducers: source locations, single-line text forms, and a seeded round trip."""

import random

import pytest

from riffle import Arr, Map, Null, RiffleParseError, RiffleWriteError, Str, get, parse_one as parse, semantic_equal, write_one as write


def test_value_locations_follow_the_introducer():
    doc = parse(
        "lit =   text\n"
        "empty =\n"
        "esc = \"x\"\n"
        "nil ~\n"
        "m {\n"
        "}\n"
        "a [\n"
        "    ~\n"
        "]\n"
        "h < EOF\n"
        "    body\n"
        "    EOF\n"
    )
    assert (doc.entries["lit"].line, doc.entries["lit"].column) == (1, 9)
    assert (doc.entries["empty"].line, doc.entries["empty"].column) == (2, 8)
    assert (doc.entries["esc"].line, doc.entries["esc"].column) == (3, 7)
    assert (doc.entries["nil"].line, doc.entries["nil"].column) == (4, 5)
    assert (doc.entries["m"].line, doc.entries["m"].column) == (5, 3)
    assert (doc.entries["a"].line, doc.entries["a"].column) == (7, 3)
    element = doc.entries["a"].items[0]
    assert (element.line, element.column) == (8, 5)
    assert (doc.entries["h"].line, doc.entries["h"].column) == (10, 3)


def test_bare_and_paired_forms_decode_to_the_same_string():
    doc = parse('a = hello\nb = "hello"\nc < EOF\n    hello\n    EOF\nd = ""hello""\ne = "hello\nf = hello"\n')
    assert semantic_equal(doc.entries["a"], doc.entries["b"])
    assert semantic_equal(doc.entries["a"], doc.entries["c"])
    assert doc.entries["d"].text == '"hello"'
    assert doc.entries["e"].text == '"hello'
    assert doc.entries["f"].text == 'hello"'
    backslashes = parse('b = \\n\\t\\u0041\nq = "\\n"')
    assert backslashes.entries["b"].text == "\\n\\t\\u0041"
    assert backslashes.entries["q"].text == "\\n"
    for line in ("e = a\x01b\n", "e = a\ufeffb\n"):
        with pytest.raises(RiffleParseError) as exc:
            parse(line)
        assert exc.value.category == "INVALID_CHARACTER"


def test_paired_quotes_and_literal_backslashes():
    assert parse('k = "abc\\"').entries["k"].text == "abc\\"
    assert parse('k = "a\\\\"').entries["k"].text == "a\\\\"
    assert parse('k = "a\\"b"').entries["k"].text == 'a\\"b'
    assert parse('k = """').entries["k"].text == '"'
    assert parse('k = """"').entries["k"].text == '""'
    assert parse('k = "a" trailing').entries["k"].text == '"a" trailing'
    for text in ('k "a\\"', 'k "a\\"b" x'):
        with pytest.raises(RiffleParseError) as exc:
            parse(text)
        assert exc.value.category == "MISSING_ENTRY_DELIMITER"


_ALPHABET = list(' \t"\\=~{}[]<>#/,:;\'`$@!?*+-_.') + list("abcXYZ019") + [
    "\n",
    "\u00a0",
    "\u0085",
    "\u2028",
    "\u00e9",
    "\U0001f600",
]


def _random_text(rng):
    return "".join(rng.choice(_ALPHABET) for _ in range(rng.randrange(0, 12)))


def _random_tree(rng, depth):
    if depth > 3 or rng.random() < 0.5:
        roll = rng.random()
        if roll < 0.1:
            return Null()
        return Str(_random_text(rng))
    if rng.random() < 0.5:
        return Arr([_random_tree(rng, depth + 1) for _ in range(rng.randrange(0, 4))])
    return Map.from_pairs([(f"k{i}", _random_tree(rng, depth + 1)) for i in range(rng.randrange(0, 4))])


def test_seeded_round_trip_of_punctuation_heavy_trees():
    rng = random.Random(20261215)
    for _ in range(500):
        tree = Map.from_pairs([(f"k{i}", _random_tree(rng, 0)) for i in range(rng.randrange(0, 5))])
        out = write(tree)
        reparsed = parse(out)
        assert semantic_equal(reparsed, tree), out
        assert write(reparsed) == out


def test_writer_refuses_unrepresentable_strings():
    for text in ("a\rb", "a\x01b", "a\x7fb", "a\ufeffb", "a\nb\rc", "a\nb\x01c"):
        with pytest.raises(RiffleWriteError):
            write(Map.from_pairs([("k", Str(text))]))
