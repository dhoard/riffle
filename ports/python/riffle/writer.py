"""Canonical serializer (LANGUAGE_SPEC §11, §12).

The serializer validates while it walks, without recursion, and returns bytes only when the whole
tree is writable: a refused tree produces no output (§11.2).
"""

from __future__ import annotations

from .errors import RiffleWriteError
from .model import Arr, Map, Str, is_valid_key

__all__ = ["write", "write_text", "render_string", "is_bare"]

_RESERVED_FIRST = frozenset('@{[}]"#')


def _check_text(text: str, what: str) -> None:
    if not isinstance(text, str):
        raise RiffleWriteError(f"a {what} must be text")
    if "\x00" in text:
        raise RiffleWriteError(f"a {what} cannot hold U+0000")
    for ch in text:
        if "\ud800" <= ch <= "\udfff":
            raise RiffleWriteError(f"a {what} cannot hold an unpaired surrogate")


def _has_control(text: str, allowed: str = "") -> bool:
    for ch in text:
        cp = ord(ch)
        if (cp < 0x20 or cp == 0x7F) and ch not in allowed:
            return True
    return False


def is_bare(text: str) -> bool:
    """§11.2 form 1: the string parses back to itself both as a map value and an array element."""
    if text == "":
        return False
    if text[0] in _RESERVED_FIRST or text.startswith("/#"):
        return False
    if text[0] in " \t" or text[-1] in " \t":
        return False
    if "﻿" in text or _has_control(text):
        return False
    return True


def _raw_block_ok(text: str) -> bool:
    if "\n" not in text or "\r" in text or "﻿" in text:
        return False
    if _has_control(text, allowed="\t\n"):
        return False
    for line in text.split("\n"):
        if line.strip(" \t") == '"""':
            return False
    return True


def _quote(text: str) -> str:
    if text == '"':
        return '"\\""'
    out = ['"']
    for ch in text:
        cp = ord(ch)
        if ch == "\\":
            out.append("\\\\")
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
        elif cp < 0x20 or cp == 0x7F or cp == 0xFEFF:
            out.append("\\u%04X" % cp)
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def render_string(text: str, level: int) -> str:
    """Render a string value written at nesting ``level`` (its line's indentation is 4*level)."""
    if is_bare(text):
        return text
    if _raw_block_ok(text):
        indent = "    " * (level + 1)
        parts = ['"""\n']
        for line in text.split("\n"):
            parts.append((indent + line) if line != "" else "")
            parts.append("\n")
        parts.append(indent)
        parts.append('"""')
        return "".join(parts)
    return _quote(text)


_END = object()


def write_text(tree, max_depth=None) -> str:
    """Serialize a root map to canonical text. Raises :class:`RiffleWriteError` when refused."""
    if not isinstance(tree, Map):
        raise RiffleWriteError("the root of a document must be a map")
    out: list = []
    # Each frame: (iterator, level of its entries, closer text or None, is_map)
    stack = [(iter(tree.entries.items()), 0, None, True)]
    while stack:
        iterator, level, closer, is_map = stack[-1]
        item = next(iterator, _END)
        if item is _END:
            stack.pop()
            if closer is not None:
                out.append("    " * (level - 1) + closer + "\n")
            continue
        indent = "    " * level
        if is_map:
            key, value = item
            _check_text(key, "key")
            if not is_valid_key(key):
                raise RiffleWriteError("a key is outside the key alphabet")
            prefix = indent + key + (" : " if isinstance(value, Str) else " ")
        else:
            value = item
            prefix = indent
        if isinstance(value, Str):
            _check_text(value.text, "string")
            out.append(prefix + render_string(value.text, level) + "\n")
        elif isinstance(value, Map):
            if not value.entries:
                out.append(prefix + "{}\n")
                continue
            depth = level + 1
            if max_depth is not None and depth > max_depth:
                raise RiffleWriteError(f"nesting exceeds the limit of {max_depth}", "RESOURCE_LIMIT_EXCEEDED")
            out.append(prefix + "{\n")
            stack.append((iter(value.entries.items()), depth, "}", True))
        elif isinstance(value, Arr):
            if not value.items:
                out.append(prefix + "[]\n")
                continue
            depth = level + 1
            if max_depth is not None and depth > max_depth:
                raise RiffleWriteError(f"nesting exceeds the limit of {max_depth}", "RESOURCE_LIMIT_EXCEEDED")
            out.append(prefix + "[\n")
            stack.append((iter(value.items), depth, "]", False))
        else:
            raise RiffleWriteError("a value must be a string, map, or array")
    return "".join(out)


def write(tree, max_depth=None) -> bytes:
    """Serialize a root map to canonical UTF-8 bytes (§11.1)."""
    return write_text(tree, max_depth).encode("utf-8")
