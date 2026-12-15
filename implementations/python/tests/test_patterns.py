"""Pattern-engine tests from the text of SCHEMA_SPEC §6 and §14."""

import os
import sys
import time

import pytest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from riffle import PatternError, compile_pattern  # noqa: E402


@pytest.mark.parametrize(
    "pattern",
    [
        "[\\p{L}-z]", "[a-c-e]", "[]", "[^]", "[z-a]", "a**", "a*?", "a{2}{3}", "*a", "(*)", "a|*",
        "a{1001}", "a{0,1001}", "a{1001,}", "a{00001001}", "a{3,2}", "a{,3}", "a{}", "a{1", "(a", "a)",
        "\\d", "\\w", "\\s", "\\b", "\\A", "\\z", "(?:a)", "(?=a)", "a+?", "a++", "\\p{Cs}", "\\p{IsBasicLatin}",
        "\\p{L&}", "\\pL", "\\p{l}", "[[]", "a]", "a}", "{", "\\", "[a", "[a-", "[\\d]",
    ],
)
def test_rejected(pattern):
    with pytest.raises(PatternError):
        compile_pattern(pattern)


@pytest.mark.parametrize(
    "pattern,matches,non_matches",
    [
        ("a{01}", ["a"], ["", "aa"]),
        ("a{2,3}", ["aa", "aaa"], ["a", "aaaa"]),
        ("a{2,}", ["aa", "aaaaa"], ["a"]),
        ("a{0,1000}", ["", "a" * 1000], ["a" * 1001]),
        ("https?://.+", ["http://x", "https://example.org"], ["ftp://x", "http://"]),
        ("[A-Z_][A-Z0-9_]*", ["STAGE", "_X1"], ["region", "lower_key", ""]),
        (".", ["a", "é", "\U0001F600"], ["\n", "\r", "", "ab"]),
        ("[^a]", ["\n", "\r", "b"], ["a", ""]),
        ("^abc$", ["abc"], ["xabc", "abcx"]),
        ("\\$", ["$"], ["", "\\$"]),
        ("[$]", ["$"], ["a"]),
        ("a|", ["a", ""], ["b"]),
        ("()", [""], ["a"]),
        ("[-]", ["-"], ["a"]),
        ("[--]", ["-"], ["a"]),
        ("[a-]", ["a", "-"], ["b"]),
        ("[^-a]", ["b"], ["-", "a"]),
        ("[\\-\\]\\[]", ["-", "]", "["], ["a"]),
        ("[.]", ["."], ["a"]),
        ("[a^]", ["a", "^"], ["b"]),
        ("\\p{Lu}+", ["ABC", "É"], ["aBC", ""]),
        ("\\P{L}", ["1", " "], ["a"]),
        ("[\\p{N}x]+", ["12x3"], ["y"]),
        ("\\n\\r\\t", ["\n\r\t"], ["nrt"]),
        ("(a|b)*c", ["c", "ababc"], ["abab", "abcx"]),
        ("a b", ["a b"], ["ab"]),
        ("(a*)*", ["", "aaa"], ["b"]),
        ("x(^a)?", ["x"], ["xa"]),
        # `^` and `$` are atoms of the RFC 9485 grammar, so they take quantifiers (SCHEMA_SPEC §6).
        ("^*a", ["a"], ["", "^a"]),
        ("a$+", ["a"], ["", "a$"]),
    ],
)
def test_matching(pattern, matches, non_matches):
    compiled = compile_pattern(pattern)
    for text in matches:
        assert compiled.fullmatch(text), (pattern, text)
    for text in non_matches:
        assert not compiled.fullmatch(text), (pattern, text)


def test_pathological_pattern_is_linear():
    compiled = compile_pattern("(a+)+b")
    subject = "a" * 100000
    start = time.perf_counter()
    assert not compiled.fullmatch(subject)
    elapsed = time.perf_counter() - start
    assert elapsed < 10.0
    start = time.perf_counter()
    assert compiled.fullmatch(subject + "b")
    assert time.perf_counter() - start < 10.0


def test_nested_quantifier_state_limit():
    with pytest.raises(PatternError):
        compile_pattern("((a{1000}){1000}){1000}")


def test_group_depth_limit():
    compile_pattern("(" * 100 + "a" + ")" * 100)
    with pytest.raises(PatternError):
        compile_pattern("(" * 101 + "a" + ")" * 101)
