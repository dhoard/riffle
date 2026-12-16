"""Value introducers: source locations, literal-versus-escaped forms, and a seeded round trip."""

import random

import pytest

from riffle import Arr, Map, Null, RiffleParseError, Str, get, parse_one as parse, semantic_equal, write_one as write


def test_value_locations_follow_the_introducer():
    doc = parse(
        "lit =   text\n"
        "empty =\n"
        "esc \"x\"\n"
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
    assert (doc.entries["esc"].line, doc.entries["esc"].column) == (3, 5)
    assert (doc.entries["nil"].line, doc.entries["nil"].column) == (4, 5)
    assert (doc.entries["m"].line, doc.entries["m"].column) == (5, 3)
    assert (doc.entries["a"].line, doc.entries["a"].column) == (7, 3)
    element = doc.entries["a"].items[0]
    assert (element.line, element.column) == (8, 5)
    assert (doc.entries["h"].line, doc.entries["h"].column) == (10, 3)


def test_literal_and_escaped_forms_decode_to_the_same_string():
    doc = parse('a = hello\nb "hello"\nc = "hello"\nd "\\"hello\\""\n')
    assert semantic_equal(doc.entries["a"], doc.entries["b"])
    assert semantic_equal(doc.entries["c"], doc.entries["d"])
    assert get(doc, "/c").text == '"hello"'


@pytest.mark.parametrize(
    "text,category",
    [
        ("k \"abc\\\\\\\"", "UNTERMINATED_STRING"),
        ("k \"abc\\\\\"", None),
        ("k \"\\\\\\\\\"", None),
        ("k \"a\\\"b\" x", "TRAILING_TOKENS"),
        ("k \"\\q", "UNTERMINATED_STRING"),
        ("k \"\\q\"", "INVALID_ESCAPE"),
    ],
)
def test_backslash_runs_decide_the_closing_quote(text, category):
    if category is None:
        parse(text)
        return
    with pytest.raises(RiffleParseError) as exc:
        parse(text)
    assert exc.value.category == category


_ALPHABET = list(' \t"\\=~{}[]<>#/,:;\'`$@!?*+-_.') + list("abcXYZ019") + [
    "\n",
    "\r",
    "\x01",
    "\x7f",
    "\ufeff",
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
