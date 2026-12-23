"""Riffle value model: strings, explicit null, insertion-ordered maps, and arrays (LANGUAGE_SPEC §3).

Every value may carry diagnostic metadata: a 1-based ``line`` and ``column`` (``None`` for a
value built in code) and a ``path`` (a linked path cell, see :mod:`riffle.path`, or ``None``).
Metadata is never part of semantic equality (§3.2).
"""

from __future__ import annotations

from .errors import RiffleConfigurationError, RiffleWriteError

__all__ = [
    "Value",
    "Str",
    "Null",
    "Map",
    "Arr",
    "kind_of",
    "is_valid_key",
    "semantic_equal",
    "SemanticInterner",
    "tree_depth",
    "MAX_DEPTH",
    "resolve_max_depth",
]


_KEY_START = frozenset("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_")
_KEY_CHAR = _KEY_START | frozenset(".-")


def is_valid_key(text: object) -> bool:
    """True when ``text`` matches ``[A-Za-z0-9_][A-Za-z0-9_.-]*`` exactly (§6.2), ASCII only."""
    if not isinstance(text, str) or not text:
        return False
    if text[0] not in _KEY_START:
        return False
    for ch in text:
        if ch not in _KEY_CHAR:
            return False
    return True


class Value:
    __slots__ = ("line", "column", "path")

    def __init__(self) -> None:
        self.line = None
        self.column = None
        self.path = None


class Str(Value):
    __slots__ = ("text",)

    def __init__(self, text: str, line=None, column=None, path=None) -> None:
        if not isinstance(text, str):
            raise TypeError("a Riffle string holds text")
        self.text = text
        self.line = line
        self.column = column
        self.path = path

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return f"Str({self.text!r})"


class Null(Value):
    """Explicit null: a value of its own kind, distinct from an absent member and from empty text."""

    __slots__ = ()

    def __init__(self, line=None, column=None, path=None) -> None:
        self.line = line
        self.column = column
        self.path = path

    def __repr__(self) -> str:  # pragma: no cover - debugging aid
        return "Null()"


class Map(Value):
    __slots__ = ("entries",)

    def __init__(self, entries=None, line=None, column=None, path=None) -> None:
        self.entries = {} if entries is None else entries
        self.line = line
        self.column = column
        self.path = path

    @classmethod
    def from_pairs(cls, pairs) -> "Map":
        """Build a map from ``(key, value)`` pairs, refusing a repeated key.

        A map with two entries for one key cannot be held by any document (§3.2), so it is
        refused at construction.
        """
        entries = {}
        for key, value in pairs:
            if not isinstance(key, str):
                raise RiffleWriteError("a map key must be text")
            if key in entries:
                raise RiffleWriteError("a map cannot hold the same key twice")
            if not isinstance(value, Value):
                raise TypeError("a map entry value must be a Riffle value")
            entries[key] = value
        return cls(entries)

    def __repr__(self) -> str:  # pragma: no cover
        return f"Map({self.entries!r})"


class Arr(Value):
    __slots__ = ("items",)

    def __init__(self, items=None, line=None, column=None, path=None) -> None:
        self.items = [] if items is None else items
        self.line = line
        self.column = column
        self.path = path

    def __repr__(self) -> str:  # pragma: no cover
        return f"Arr({self.items!r})"


def kind_of(value: Value) -> str:
    if isinstance(value, Str):
        return "string"
    if isinstance(value, Null):
        return "null"
    if isinstance(value, Map):
        return "map"
    if isinstance(value, Arr):
        return "array"
    raise TypeError("not a Riffle value")


class SemanticInterner:
    """Assigns equal integers to semantically equal values (§3.2), without recursion.

    Strings compare by exact text, arrays by element order, maps by their entry set regardless of
    order. Composite identities are flat tuples of child identities, so hashing never recurses
    deeply even for very deep trees.
    """

    def __init__(self) -> None:
        self._table: dict = {}

    def _intern(self, key) -> int:
        ident = self._table.get(key)
        if ident is None:
            ident = len(self._table)
            self._table[key] = ident
        return ident

    def ident(self, value: Value) -> int:
        if isinstance(value, Str):
            return self._intern(("s", value.text))
        if isinstance(value, Null):
            return self._intern(("n",))
        results: dict = {}
        stack = [(value, False)]
        while stack:
            node, expanded = stack.pop()
            if isinstance(node, Str):
                results[id(node)] = self._intern(("s", node.text))
                continue
            if isinstance(node, Null):
                results[id(node)] = self._intern(("n",))
                continue
            if not expanded:
                stack.append((node, True))
                children = node.entries.values() if isinstance(node, Map) else node.items
                for child in children:
                    if id(child) not in results:
                        stack.append((child, False))
                continue
            if isinstance(node, Map):
                key = ("m", frozenset((k, results[id(v)]) for k, v in node.entries.items()))
            else:
                key = ("a", tuple(results[id(v)] for v in node.items))
            results[id(node)] = self._intern(key)
        return results[id(value)]


def semantic_equal(a: Value, b: Value) -> bool:
    interner = SemanticInterner()
    return interner.ident(a) == interner.ident(b)


MAX_DEPTH = 256
"""The portable nesting limit of LANGUAGE_SPEC §12."""


def resolve_max_depth(max_depth) -> int:
    """Return the nesting limit in effect: ``None`` means :data:`MAX_DEPTH`.

    A host may only lower the limit; a value that is not an integer from 0 to 256 raises
    :class:`RiffleConfigurationError` (LANGUAGE_SPEC §12).
    """
    if max_depth is None:
        return MAX_DEPTH
    if isinstance(max_depth, bool) or not isinstance(max_depth, int):
        raise RiffleConfigurationError("max_depth must be an integer from 0 to 256")
    if max_depth < 0 or max_depth > MAX_DEPTH:
        raise RiffleConfigurationError("max_depth must be an integer from 0 to 256")
    return max_depth


def tree_depth(value: Value) -> int:
    """Nesting depth counted as §12 does: every explicit collection below the root counts; root is 0."""
    best = 0
    stack = [(value, 0)]
    while stack:
        node, depth = stack.pop()
        if isinstance(node, Map):
            children = list(node.entries.values())
        elif isinstance(node, Arr):
            children = node.items
        else:
            continue
        if node is not value:
            depth += 1
            if depth > best:
                best = depth
        for child in children:
            stack.append((child, depth))
    return best
