#!/usr/bin/env python3
"""Phase-2 evidence tool: flip each Phase-1 guess to its alternative reading, rerun both suites
in-process, and report which case ids change. A guess is *confirmed* only when some case fails
under the alternative reading; if nothing flips, the suite does not test it.

The patches are temporary monkeypatches; production code is never edited.

Usage: python3 tools/probe_guesses.py [--json OUT]
"""

from __future__ import annotations

import argparse
import contextlib
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))

import riffle  # noqa: E402
import riffle.access as A  # noqa: E402
import riffle.model as M  # noqa: E402
import riffle.parser as P  # noqa: E402
import riffle.path as PA  # noqa: E402
import riffle.pattern as PT  # noqa: E402
import riffle.schema as S  # noqa: E402
import run_conformance as RC  # noqa: E402
import run_schema_conformance as RS  # noqa: E402
from riffle.errors import RiffleAccessError  # noqa: E402
from riffle.model import Map, Str  # noqa: E402


@contextlib.contextmanager
def patched(*triples):
    saved = []
    try:
        for obj, name, value in triples:
            saved.append((obj, name, getattr(obj, name)))
            setattr(obj, name, value)
        yield
    finally:
        for obj, name, value in reversed(saved):
            setattr(obj, name, value)


def failing_ids():
    lang = RC.run_suite(RC.DEFAULT_SUITE)
    schema = RS.run_suite(RS.DEFAULT_SUITE)
    return sorted(cid for cid, _, ok, _ in lang + schema if not ok)


# ------------------------------------------------------------------------------------------ G03
def g03():
    return patched((P, "_HEX", frozenset("0123456789ABCDEF")))


# ------------------------------------------------------------------------------------------ G04
def _parse_path_eager(text):
    """Alternative reading: range-check index digits as soon as they are read."""
    if not isinstance(text, str) or not text or text[0] != "/":
        raise RiffleAccessError("INVALID_PATH", "x")
    if text == "/":
        return []
    n, i, segs = len(text), 1, []
    while True:
        start = i
        if i >= n or text[i] not in PA._KEY_START:
            raise RiffleAccessError("INVALID_PATH", "x")
        i += 1
        while i < n and text[i] in PA._KEY_CHAR:
            i += 1
        segs.append(text[start:i])
        while i < n and text[i] == "[":
            i += 1
            ds = i
            while i < n and text[i] in PA._DIGITS:
                i += 1
            digits = text[ds:i]
            if digits and int(digits) > PA.MAX_INDEX:
                raise RiffleAccessError("OUT_OF_RANGE", "x")
            if i >= n or text[i] != "]" or not digits or (len(digits) > 1 and digits[0] == "0"):
                raise RiffleAccessError("INVALID_PATH", "x")
            i += 1
            segs.append(int(digits))
        if i == n:
            return segs
        if text[i] != "/":
            raise RiffleAccessError("INVALID_PATH", "x")
        i += 1


def g04():
    return patched((PA, "parse_path", _parse_path_eager), (A, "parse_path", _parse_path_eager),
                   (RC, "parse_path", _parse_path_eager))


# ------------------------------------------------------------------------------------------ G05 / G06
_orig_check_array = S._Validator.check_array


def _check_array_per_pair(self, value, node, path):
    if not node.unique:
        yield from _orig_check_array(self, value, node, path)
        return
    items = value.items
    for index, element in enumerate(items):
        yield self.validate(element, node.items, (path, index))
    count = len(items)
    if node.min_items is not None and count < node.min_items:
        self.add("INVALID_SIZE", path, value, "x")
    elif node.max_items is not None and count > node.max_items:
        self.add("INVALID_SIZE", path, value, "x")
    type_name = self.scalar_type(node.items)
    seen = {}
    for index, element in enumerate(items):
        key = self.comparison_key(element, type_name)
        for _ in range(seen.get(key, 0)):
            self.add("DUPLICATE", (path, index), element, "x")
        seen[key] = seen.get(key, 0) + 1


def g05():
    return patched((S._Validator, "check_array", _check_array_per_pair))


_orig_add = S._Validator.add


def g06():
    def add(self, category, path, value, reason, at_key=False):
        if category == "DUPLICATE" and reason.startswith("duplicates the '"):
            name = reason.split("'")[1]
            return _orig_add(self, category, (path, name), value.entries[name], reason, at_key)
        return _orig_add(self, category, path, value, reason, at_key)
    return patched((S._Validator, "add", add))


# ------------------------------------------------------------------------------------------ G07 / G26
def g07():
    def walk(self, start, visited_defs):
        stack = [start]
        while stack:
            node = stack.pop()
            found = self.check_node(node)
            if found is not None:
                self.problems.append(found)
            stack.extend(reversed(S._walk_children(node)))

    def run(self):
        for top_key in self.doc.entries:
            if top_key == "root":
                self.walk(self.root, set())
            elif top_key == "definitions":
                for node in self.defs.values():
                    self.walk(node, set())
        self.unused_pass()
        self.circular_pass()
        return self.problems
    return patched((S._Loader, "walk", walk), (S._Loader, "run", run))


def g26():
    return patched((S, "_walk_children", S._document_children))


# ------------------------------------------------------------------------------------------ G08
class _Unresolved:
    type = "<unresolved>"
    keys = {}


_UNRESOLVED = _Unresolved()


def g08_patch():
    orig = S._resolve

    def resolve_marker(node, defs):
        out = orig(node, defs)
        return _UNRESOLVED if out is None else out
    # Only the loader's shape checks see the marker; validation keeps the original.
    loader_checks = {}
    for name in ("check_tagged_union", "check_kind_union", "check_root", "rule_fault"):
        fn = getattr(S._Loader, name)

        def wrapper(self, *args, _fn=fn):
            S._resolve = resolve_marker
            try:
                return _fn(self, *args)
            finally:
                S._resolve = orig
        loader_checks[name] = wrapper
    return patched(*[(S._Loader, k, v) for k, v in loader_checks.items()])


# ------------------------------------------------------------------------------------------ G09
def g09():
    def check_node(self, node):
        for check in (self.check_constraints, self.check_patterns, self.check_tagged_union,
                      self.check_kind_union, self.check_ref, self.check_root, self.check_default):
            found = check(node)
            if found is not None:
                return found
        if node.type == "map":
            extra = []
            for index, rule in enumerate(node.rules):
                reason = self.rule_fault(rule, node)
                if reason is not None:
                    extra.append(self.problem("INVALID_RULE", ((node.path, "rules"), index), rule, reason))
            if extra:
                self.problems.extend(extra[1:])  # appended after; order differs only if >1
                return extra[0]
        return None
    return patched((S._Loader, "check_node", check_node))


# ------------------------------------------------------------------------------------------ G10
def g10():
    orig = S._Loader.rule_fault

    def rule_fault(self, rule, node):
        if rule.entries["rule"].text == "requires":
            names = [i.text for i in rule.entries["keys"].items]
            key = rule.entries["key"].text
            if key not in node.keys or any(n not in node.keys for n in names):
                return "undeclared"
            if any(not node.keys[n].optional for n in names):
                return "not optional"
            return None
        return orig(self, rule, node)
    return patched((S._Loader, "rule_fault", rule_fault))


# ------------------------------------------------------------------------------------------ G11
def g11():
    orig = S._Loader.rule_fault

    def rule_fault(self, rule, node):
        if rule.entries["rule"].text == "memberOf":
            k = node.keys.get(rule.entries["key"].text)
            a = node.keys.get(rule.entries["array"].text)
            if k is not None and a is not None and a.items is not None and k.type != a.items.type:
                return "unresolved types differ"
        return orig(self, rule, node)
    return patched((S._Loader, "rule_fault", rule_fault))


# ------------------------------------------------------------------------------------------ G12
def g12():
    def first_ref(self, start, members):
        stack = [start]
        while stack:
            node = stack.pop()
            if node.type == "ref":
                if node.definition in members:
                    return node
                continue
            if node.type in ("taggedUnion", "kindUnion"):
                stack.extend(reversed(S._document_children(node)))
        return start
    return patched((S._Loader, "_first_ref_in_document_order", first_ref))


# ------------------------------------------------------------------------------------------ G13
def g13():
    orig_piece = PT._Parser.piece

    def piece(self):
        ch = self.peek()
        if ch in ("^", "$") and self.peek(1) in ("*", "+", "?", "{"):
            self.take()
            atom = ("bol",) if ch == "^" else ("eol",)
            low, high = self.quantifier()
            if self.peek() in ("*", "+", "?", "{"):
                self.fail("x")
            return ("rep", atom, low, high)
        return orig_piece(self)
    return patched((PT._Parser, "piece", piece))


# ------------------------------------------------------------------------------------------ G15
def g15():
    orig = S._Validator.check_rule

    def check_rule(self, rule, value, node, path):
        e = rule.entries
        if e["rule"].text == "memberOf":
            k, a = e["key"].text, e["array"].text
            if k in value.entries and a in value.entries and not isinstance(value.entries[a], M.Arr):
                self.add("RULE_VIOLATION", (path, k), value.entries[k], "x")
                return
        return orig(self, rule, value, node, path)
    return patched((S._Validator, "check_rule", check_rule))


# ------------------------------------------------------------------------------------------ G17
def g17():
    widened = {k: v + ("default",) for k, v in S._CONSTRAINTS.items()}
    return patched((S, "_CONSTRAINTS", widened))


# ------------------------------------------------------------------------------------------ G23
def g23():
    def from_pairs(cls, pairs):
        return cls(dict(pairs))
    return patched((M.Map, "from_pairs", classmethod(from_pairs)))


# ------------------------------------------------------------------------------------------ G24
def g24():
    """Integer and decimal keys distinct, only where unique/uniqueKey/memberOf compare members."""
    orig = S._Validator.comparison_key

    def comparison_key(self, value, type_name):
        key = orig(self, value, type_name)
        if key[0] == "n" and sys._getframe(1).f_code.co_name in ("check_array", "check_rule"):
            return ("i" if type_name == "integer" else "d",) + key[1:]
        return key
    return patched((S._Validator, "comparison_key", comparison_key))


# ------------------------------------------------------------------------------------------ G25
def g25_brackets():
    return patched((PT, "_NOT_NORMAL", PT._NOT_NORMAL - {"]", "}"}))


def g25_no_empty_branch():
    orig = PT._Parser.branch

    def branch(self):
        node = orig(self)
        if not node[1]:
            self.fail("empty branch")
        return node
    return patched((PT._Parser, "branch", branch))


def g25_literal_anchors():
    orig = PT._Parser.atom

    def atom(self):
        node = orig(self)
        if node[0] in ("bol", "eol"):
            cp = ord("^" if node[0] == "bol" else "$")
            return ("set", PT.CharSet(ranges=[(cp, cp)]))
        return node
    return patched((PT._Parser, "atom", atom))


def g25_no_dollar_escape():
    table = dict(PT._SINGLE_ESCAPES)
    del table["$"]
    return patched((PT, "_SINGLE_ESCAPES", table))


def g25_open_bracket_in_class():
    orig = PT._Parser.class_char

    def class_char(self):
        if self.peek() == "[":
            self.take()
            return ord("[")
        return orig(self)
    return patched((PT._Parser, "class_char", class_char))


def g25_caret_in_class_not_literal():
    orig = PT._Parser.class_char

    def class_char(self):
        if self.peek() == "^":
            self.fail("caret")
        return orig(self)
    return patched((PT._Parser, "class_char", class_char))


# ------------------------------------------------------------------------------------------ G27
def g27():
    orig = S._Loader.check_constraints

    def check_constraints(self, node):
        found = orig(self, node)
        if found is None and node.type == "map" and node.max_keys is not None:
            required = sum(1 for m in node.keys.values() if not m.optional)
            if required > node.max_keys:
                return self.problem("INVALID_CONSTRAINT", node.path, node.value, "x")
        return found
    return patched((S._Loader, "check_constraints", check_constraints))


# ------------------------------------------------------------------------------------------ G29
def g29():
    orig = S._build_nodes

    def build(doc):
        root, defs = orig(doc)
        for node in defs.values():
            node.member = True
        return root, defs
    return patched((S, "_build_nodes", build))


# ------------------------------------------------------------------------------------------ G30
def g30():
    orig = S._Filler.select

    def select(self, value, node):
        probe = node
        while probe is not None and probe.type == "ref":
            probe = self.defs.get(probe.definition)
        if probe is not None and probe.type in ("taggedUnion", "kindUnion"):
            return None
        return orig(self, value, node)
    return patched((S._Filler, "select", select))


# ------------------------------------------------------------------------------------------ G34
def g34():
    orig = S._Loader.check_kind_union

    def check_kind_union(self, node):
        if node.type != "kindUnion":
            return None
        for alt in S._KIND_ALTERNATIVES:
            child = node.alts.get(alt)
            if child is None:
                continue
            resolved = S._resolve(child, self.defs)
            if resolved is not None and resolved.type not in S._ALTERNATIVE_TYPES[alt]:
                return self.problem("INVALID_CONSTRAINT", child.path, child.value, "x")
        return orig(self, node)
    return patched((S._Loader, "check_kind_union", check_kind_union))


PROBES = [
    ("G03", "lowercase hex digits in \\uXXXX rejected", g03),
    ("G04", "index digits range-checked before the index is complete", g04),
    ("G05", "DUPLICATE once per equal pair", g05),
    ("G06", "uniqueKey DUPLICATE at the member", g06),
    ("G07", "walk does not follow refs", g07),
    ("G08", "shape checks report an unresolvable ref", g08_patch),
    ("G09", "every malformed rule reported", g09),
    ("G10", "requires: no repetition check", g10),
    ("G11", "memberOf compares unresolved type names", g11),
    ("G12", "circular reported at a cycle-edge ref only", g12),
    ("G13", "quantifier after ^ or $ accepted", g13),
    ("G15", "memberOf with non-array value is a violation", g15),
    ("G17", "default counts as a constraint next to values", g17),
    ("G23", "duplicate keys in a code-built tree allowed (last wins)", g23),
    ("G24", "integer and decimal keys never equal", g24),
    ("G25a", "unescaped ] and } are literal atoms", g25_brackets),
    ("G25b", "empty branch rejected", g25_no_empty_branch),
    ("G25c", "^ and $ are literal characters (RFC NormalChar)", g25_literal_anchors),
    ("G25d", "\\$ escape not accepted", g25_no_dollar_escape),
    ("G25e", "unescaped [ is a literal class character", g25_open_bracket_in_class),
    ("G25f", "^ after the first class position is not literal", g25_caret_in_class_not_literal),
    ("G26", "walk visits children in true source order", g26),
    ("G27", "maxKeys below required members is INVALID_CONSTRAINT", g27),
    ("G29", "definition nodes count as member nodes", g29),
    ("G30", "defaults do not recurse through unions", g30),
    ("G34", "kindUnion wrong-kind alternative checked before the count", g34),
]


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="flip each guess and list the cases that change")
    parser.add_argument("--json", help="write results to this file")
    args = parser.parse_args(argv)
    baseline = failing_ids()
    print(f"baseline failures: {len(baseline)}")
    out = {"baseline": baseline, "probes": []}
    for gid, label, factory in PROBES:
        S._META = None
        with factory():
            S._META = None
            fails = failing_ids()
        S._META = None
        flipped = sorted(set(fails) - set(baseline))
        print(f"{gid:5s} {label}: {len(flipped)} case(s) flip" + (f": {', '.join(flipped)}" if flipped else ""))
        out["probes"].append({"guess": gid, "alternative": label, "flipped": flipped})
    if args.json:
        with open(args.json, "w", encoding="utf-8") as fh:
            json.dump(out, fh, indent=2)
    return 0


if __name__ == "__main__":
    sys.exit(main())
