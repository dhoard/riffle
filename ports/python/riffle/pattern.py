"""I-Regexp patterns (SCHEMA_SPEC §6, §14; RFC 9485 profile).

A strict parser checks the pattern against the profile grammar (see GUESSES G25 for the exact ABNF
implemented), then a Thompson NFA is built and simulated in lockstep over the code points of the
subject. Matching never backtracks: each input code point costs at most one pass over the state
set, so the time is linear in the subject length for a fixed pattern.

Documented limits (§14): a range-quantifier count above 1000 is rejected; groups may nest at most
100 deep; a compiled matcher may hold at most 100,000 states.
"""

from __future__ import annotations

import unicodedata

__all__ = ["PatternError", "compile_pattern", "Pattern", "MAX_COUNT", "MAX_GROUP_DEPTH", "MAX_STATES"]

MAX_COUNT = 1000
MAX_GROUP_DEPTH = 100
MAX_STATES = 100_000

CATEGORIES = frozenset(
    "L Ll Lm Lo Lt Lu M Mc Me Mn N Nd Nl No P Pc Pd Pe Pf Pi Po Ps "
    "S Sc Sk Sm So Z Zl Zp Zs C Cc Cf Cn Co".split()
)

# Characters that may follow a backslash as a single-character escape (§6), and what they denote.
_SINGLE_ESCAPES = {
    "(": "(",
    ")": ")",
    "*": "*",
    "+": "+",
    "-": "-",
    ".": ".",
    "?": "?",
    "[": "[",
    "\\": "\\",
    "^": "^",
    "]": "]",
    "n": "\n",
    "r": "\r",
    "t": "\t",
    "{": "{",
    "|": "|",
    "}": "}",
    "$": "$",
}

# Outside a class, these are syntax and never a NormalChar.
_NOT_NORMAL = frozenset("()*+.?[\\]{|}^$")


class PatternError(ValueError):
    """The pattern does not conform to the profile of §6 or exceeds a §14 limit."""


# ----------------------------------------------------------------------------------------------
# Character sets


class CharSet:
    """A set of code points: ranges plus general categories, optionally negated."""

    __slots__ = ("ranges", "categories", "negated")

    def __init__(self, ranges=(), categories=(), negated=False) -> None:
        self.ranges = list(ranges)  # list of (lo, hi) inclusive, code points
        self.categories = list(categories)  # list of (name, positive)
        self.negated = negated

    def contains(self, cp: int) -> bool:
        hit = False
        for lo, hi in self.ranges:
            if lo <= cp <= hi:
                hit = True
                break
        if not hit and self.categories:
            cat = unicodedata.category(chr(cp))
            for name, positive in self.categories:
                inside = cat == name if len(name) == 2 else cat[0] == name
                if inside == positive:
                    hit = True
                    break
        return hit != self.negated


_DOT = CharSet(ranges=[(0x0A, 0x0A), (0x0D, 0x0D)], negated=True)


# ----------------------------------------------------------------------------------------------
# AST: ("set", CharSet) | ("cat", [nodes]) | ("alt", [nodes]) | ("rep", node, min, max|None)
#      | ("bol",) | ("eol",)


class _Parser:
    def __init__(self, text: str) -> None:
        self.text = text
        self.pos = 0
        self.depth = 0

    def peek(self, offset: int = 0):
        index = self.pos + offset
        return self.text[index] if index < len(self.text) else None

    def take(self) -> str:
        ch = self.text[self.pos]
        self.pos += 1
        return ch

    def fail(self, message: str):
        raise PatternError(f"{message} at offset {self.pos}")

    def parse(self):
        for ch in self.text:
            if "\ud800" <= ch <= "\udfff":
                raise PatternError("pattern holds a surrogate code point")
        node = self.regexp()
        if self.pos != len(self.text):
            self.fail("unmatched ')'")
        return node

    def regexp(self):
        branches = [self.branch()]
        while self.peek() == "|":
            self.take()
            branches.append(self.branch())
        return branches[0] if len(branches) == 1 else ("alt", branches)

    def branch(self):
        pieces = []
        while True:
            ch = self.peek()
            if ch is None or ch == "|" or ch == ")":
                break
            pieces.append(self.piece())
        return ("cat", pieces)

    def piece(self):
        ch = self.peek()
        if ch in ("*", "+", "?", "{"):
            self.fail("quantifier with no preceding atom")
        atom = self.atom()
        nxt = self.peek()
        if nxt in ("*", "+", "?", "{"):
            # `^` and `$` are atoms of the RFC 9485 grammar, so a quantifier may follow them
            # (SCHEMA_SPEC §6; GUESSES G13, settled after the experiment).
            low, high = self.quantifier()
            if self.peek() in ("*", "+", "?", "{"):
                self.fail("quantifier after a quantifier")
            return ("rep", atom, low, high)
        return atom

    def quantifier(self):
        ch = self.take()
        if ch == "*":
            return 0, None
        if ch == "+":
            return 1, None
        if ch == "?":
            return 0, 1
        low = self.count()
        if self.peek() == "}":
            self.take()
            return low, low
        if self.peek() != ",":
            self.fail("malformed range quantifier")
        self.take()
        if self.peek() == "}":
            self.take()
            return low, None
        high = self.count()
        if self.peek() != "}":
            self.fail("malformed range quantifier")
        self.take()
        if high < low:
            self.fail("range quantifier maximum is smaller than its minimum")
        return low, high

    def count(self) -> int:
        start = self.pos
        while self.peek() is not None and "0" <= self.peek() <= "9":
            self.take()
        digits = self.text[start : self.pos]
        if not digits:
            self.fail("range quantifier needs a count")
        significant = digits.lstrip("0") or "0"
        if len(significant) > 4 or int(significant) > MAX_COUNT:
            self.fail(f"range quantifier count exceeds {MAX_COUNT}")
        return int(significant)

    def atom(self):
        ch = self.take()
        if ch == "(":
            self.depth += 1
            if self.depth > MAX_GROUP_DEPTH:
                self.fail(f"groups nest more than {MAX_GROUP_DEPTH} levels")
            node = self.regexp()
            if self.peek() != ")":
                self.fail("unclosed group")
            self.take()
            self.depth -= 1
            return node
        if ch == ".":
            return ("set", _DOT)
        if ch == "[":
            return ("set", self.char_class())
        if ch == "\\":
            return ("set", self.escape(in_class=False))
        if ch == "^":
            return ("bol",)
        if ch == "$":
            return ("eol",)
        if ch in _NOT_NORMAL:
            self.pos -= 1
            self.fail(f"unescaped '{ch}'")
        cp = ord(ch)
        return ("set", CharSet(ranges=[(cp, cp)]))

    def property_escape(self, positive: bool) -> CharSet:
        if self.peek() != "{":
            self.fail("property escape needs braces")
        self.take()
        start = self.pos
        while self.peek() is not None and self.peek() != "}":
            self.take()
        if self.peek() != "}":
            self.fail("unclosed property escape")
        name = self.text[start : self.pos]
        self.take()
        if name not in CATEGORIES:
            self.fail("unknown general category")
        return CharSet(categories=[(name, positive)])

    def escape(self, in_class: bool) -> CharSet:
        """After a backslash: a single-character escape or a property escape."""
        ch = self.peek()
        if ch is None:
            self.fail("backslash at end of pattern")
        self.take()
        if ch == "p" or ch == "P":
            return self.property_escape(ch == "p")
        literal = _SINGLE_ESCAPES.get(ch)
        if literal is None:
            self.pos -= 1
            self.fail("unsupported escape")
        cp = ord(literal)
        return CharSet(ranges=[(cp, cp)])

    def class_char(self):
        """A CCchar: returns its code point, or fails."""
        ch = self.peek()
        if ch is None:
            self.fail("unclosed character class")
        if ch == "\\":
            self.take()
            nxt = self.peek()
            if nxt is None:
                self.fail("backslash at end of pattern")
            if nxt in ("p", "P"):
                self.fail("a property escape cannot be a range end")
            literal = _SINGLE_ESCAPES.get(nxt)
            if literal is None:
                self.fail("unsupported escape")
            self.take()
            return ord(literal)
        if ch in "[]-":
            self.fail(f"'{ch}' is not a class character here")
        self.take()
        return ord(ch)

    def cce1(self, ranges: list, categories: list) -> None:
        if self.peek() == "\\" and self.peek(1) in ("p", "P"):
            self.take()
            positive = self.take() == "p"
            charset = self.property_escape(positive)
            categories.extend(charset.categories)
            return
        lo = self.class_char()
        if self.peek() == "-" and self.peek(1) is not None and self.peek(1) != "]":
            self.take()
            hi = self.class_char()
            if lo > hi:
                self.fail("class range is reversed")
            ranges.append((lo, hi))
        else:
            ranges.append((lo, lo))

    def char_class(self) -> CharSet:
        negated = False
        if self.peek() == "^":
            self.take()
            negated = True
        ranges: list = []
        categories: list = []
        if self.peek() == "-":
            self.take()
            ranges.append((0x2D, 0x2D))
        elif self.peek() == "]" or self.peek() is None:
            self.fail("empty character class")
        else:
            self.cce1(ranges, categories)
        while True:
            ch = self.peek()
            if ch is None:
                self.fail("unclosed character class")
            if ch == "]":
                self.take()
                break
            if ch == "-":
                self.take()
                if self.peek() != "]":
                    self.fail("'-' inside a class must be first, last, or a range")
                self.take()
                ranges.append((0x2D, 0x2D))
                break
            self.cce1(ranges, categories)
        return CharSet(ranges, categories, negated)


# ----------------------------------------------------------------------------------------------
# Size estimate and NFA construction

_CHAR, _SPLIT, _BOL, _EOL, _MATCH, _JUMP = range(6)


def _size(node) -> int:
    kind = node[0]
    if kind == "set" or kind == "bol" or kind == "eol":
        return 1
    if kind == "cat":
        return sum(_size(child) for child in node[1]) or 1
    if kind == "alt":
        return sum(_size(child) for child in node[1]) + 2 * len(node[1])
    _, child, low, high = node
    s = _size(child)
    if high is None:
        return low * s + s + 2
    return low * s + (high - low) * (s + 1) + 1


class _Builder:
    def __init__(self) -> None:
        self.kind: list = []
        self.out1: list = []
        self.out2: list = []
        self.cset: list = []

    def state(self, kind, cset=None) -> int:
        self.kind.append(kind)
        self.out1.append(-1)
        self.out2.append(-1)
        self.cset.append(cset)
        return len(self.kind) - 1

    def build(self, node):
        """Return (start, [dangling (state, slot)]) for ``node``."""
        kind = node[0]
        if kind == "set":
            s = self.state(_CHAR, node[1])
            return s, [(s, 1)]
        if kind == "bol" or kind == "eol":
            s = self.state(_BOL if kind == "bol" else _EOL)
            return s, [(s, 1)]
        if kind == "cat":
            if not node[1]:
                s = self.state(_JUMP)
                return s, [(s, 1)]
            start, outs = self.build(node[1][0])
            for child in node[1][1:]:
                cstart, couts = self.build(child)
                self.patch(outs, cstart)
                outs = couts
            return start, outs
        if kind == "alt":
            branches = [self.build(child) for child in node[1]]
            start, outs = branches[-1]
            for bstart, bouts in reversed(branches[:-1]):
                split = self.state(_SPLIT)
                self.out1[split] = bstart
                self.out2[split] = start
                start = split
                outs = bouts + outs
            return start, outs
        _, child, low, high = node
        start = None
        outs: list = []

        def append(frag_start, frag_outs):
            nonlocal start, outs
            if start is None:
                start = frag_start
            else:
                self.patch(outs, frag_start)
            outs = frag_outs

        for _ in range(low):
            append(*self.build(child))
        if high is None:
            split = self.state(_SPLIT)
            cstart, couts = self.build(child)
            self.out1[split] = cstart
            self.patch(couts, split)
            append(split, [(split, 2)])
        else:
            for _ in range(high - low):
                split = self.state(_SPLIT)
                cstart, couts = self.build(child)
                self.out1[split] = cstart
                append(split, couts + [(split, 2)])
        if start is None:
            s = self.state(_JUMP)
            return s, [(s, 1)]
        return start, outs

    def patch(self, outs, target: int) -> None:
        for state, slot in outs:
            if slot == 1:
                self.out1[state] = target
            else:
                self.out2[state] = target


class Pattern:
    """A compiled pattern; :meth:`fullmatch` tests the whole subject."""

    __slots__ = ("source", "_kind", "_out1", "_out2", "_cset", "_start")

    def __init__(self, source: str, builder: _Builder, start: int) -> None:
        self.source = source
        self._kind = builder.kind
        self._out1 = builder.out1
        self._out2 = builder.out2
        self._cset = builder.cset
        self._start = start

    def _closure(self, seeds, pos: int, length: int, marks: list, gen: int):
        kind = self._kind
        out1 = self._out1
        out2 = self._out2
        result = []
        stack = list(seeds)
        while stack:
            s = stack.pop()
            if s < 0 or marks[s] == gen:
                continue
            marks[s] = gen
            k = kind[s]
            if k == _SPLIT:
                stack.append(out2[s])
                stack.append(out1[s])
            elif k == _JUMP:
                stack.append(out1[s])
            elif k == _BOL:
                if pos == 0:
                    stack.append(out1[s])
            elif k == _EOL:
                if pos == length:
                    stack.append(out1[s])
            else:
                result.append(s)
        return result

    def fullmatch(self, subject: str) -> bool:
        length = len(subject)
        marks = [0] * len(self._kind)
        gen = 1
        current = self._closure([self._start], 0, length, marks, gen)
        kind = self._kind
        cset = self._cset
        out1 = self._out1
        pos = 0
        for ch in subject:
            if not current:
                return False
            cp = ord(ch)
            nxt = []
            for s in current:
                if kind[s] == _CHAR and cset[s].contains(cp):
                    nxt.append(out1[s])
            pos += 1
            gen += 1
            current = self._closure(nxt, pos, length, marks, gen)
        for s in current:
            if kind[s] == _MATCH:
                return True
        return False


def compile_pattern(source: str) -> Pattern:
    """Check ``source`` against the profile and compile it, or raise :class:`PatternError`."""
    if not isinstance(source, str):
        raise PatternError("a pattern is text")
    ast = _Parser(source).parse()
    if _size(ast) > MAX_STATES:
        raise PatternError(f"pattern needs more than {MAX_STATES} matcher states")
    builder = _Builder()
    start, outs = builder.build(ast)
    match = builder.state(_MATCH)
    builder.patch(outs, match)
    return Pattern(source, builder, start)
