"""Absolute paths (LANGUAGE_SPEC §10.1).

Two representations are used:

* a **segment list**: ``str`` for a map-key segment, ``int`` for an array-index segment;
* a **linked path**: ``ROOT`` (the empty tuple) or ``(parent, segment)``. Values and problems use
  the linked form so that building the path of a child is O(1) even in very deep documents.
"""

from __future__ import annotations

from .errors import RiffleAccessError
from .model import is_valid_key

__all__ = [
    "ROOT",
    "child",
    "segments_of",
    "linked_from_segments",
    "parse_path",
    "render_path",
    "MAX_INDEX",
]

ROOT: tuple = ()
MAX_INDEX = 2147483647


def child(path, segment):
    return (path, segment)


def segments_of(path) -> list:
    """Segment list of a linked path (or a segment list, returned as a new list)."""
    if isinstance(path, list):
        return list(path)
    out = []
    node = path
    while node:
        node, seg = node
        out.append(seg)
    out.reverse()
    return out


def linked_from_segments(segments) -> tuple:
    path = ROOT
    for seg in segments:
        path = (path, seg)
    return path


_DIGITS = frozenset("0123456789")
_KEY_START = frozenset("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_")
_KEY_CHAR = _KEY_START | frozenset(".-")


def parse_path(text: str) -> list:
    """Parse an addressable absolute path into a segment list.

    The whole text is validated before any value is read; the leftmost fault decides between
    ``INVALID_PATH`` and ``OUT_OF_RANGE`` (§10.1). An index token is first matched against the
    grammar as a whole, and only a well-formed index is range-checked (GUESSES G04).
    """
    if not isinstance(text, str):
        raise RiffleAccessError("INVALID_PATH", "a path is text")
    n = len(text)
    if n == 0 or text[0] != "/":
        raise RiffleAccessError("INVALID_PATH", "a path starts with '/'")
    if text == "/":
        return []
    segments: list = []
    i = 1
    while True:
        start = i
        if i >= n or text[i] not in _KEY_START:
            raise RiffleAccessError("INVALID_PATH", f"expected a key at offset {i}")
        i += 1
        while i < n and text[i] in _KEY_CHAR:
            i += 1
        segments.append(text[start:i])
        while i < n and text[i] == "[":
            i += 1
            digits_start = i
            while i < n and text[i] in _DIGITS:
                i += 1
            digits = text[digits_start:i]
            if (
                i >= n
                or text[i] != "]"
                or not digits
                or (len(digits) > 1 and digits[0] == "0")
            ):
                raise RiffleAccessError("INVALID_PATH", f"malformed index at offset {digits_start - 1}")
            i += 1
            if len(digits) > 10 or int(digits) > MAX_INDEX:
                raise RiffleAccessError("OUT_OF_RANGE", "index exceeds the supported address range")
            segments.append(int(digits))
        if i == n:
            return segments
        if text[i] != "/":
            raise RiffleAccessError("INVALID_PATH", f"unexpected character at offset {i}")
        i += 1


def _quote_segment(key: str) -> str:
    out = ['"']
    for ch in key:
        cp = ord(ch)
        if ch == "\\":
            out.append("\\\\")
        elif ch == '"':
            out.append('\\"')
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\r":
            out.append("\\r")
        elif ch == "\t":
            out.append("\\t")
        elif ch == "\b":
            out.append("\\b")
        elif ch == "\f":
            out.append("\\f")
        elif cp < 0x20 or cp == 0x7F or cp == 0xFEFF or 0xD800 <= cp <= 0xDFFF:
            out.append("\\u%04X" % cp)
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def render_path(path) -> str:
    """Render canonically: ``/`` for the root, ``/a/b[0][1]`` otherwise.

    A key outside the §6.2 alphabet is rendered quoted (diagnostic-only form), and a path that
    begins with an index renders as ``/[0]`` (also diagnostic-only).
    """
    segs = segments_of(path)
    if not segs:
        return "/"
    parts = []
    for seg in segs:
        if isinstance(seg, int):
            if not parts:
                parts.append("/")
            parts.append(f"[{seg}]")
        else:
            parts.append("/")
            parts.append(seg if is_valid_key(seg) else _quote_segment(seg))
    return "".join(parts)
