"""Canonical serializer (LANGUAGE_SPEC §11, §12).

The serializer validates while it walks, without recursion, and returns bytes only when the whole
tree is writable: a refused tree produces no output (§11.2).
"""

from __future__ import annotations

from .errors import RiffleWriteError
from .model import Arr, Map, Null, Str, is_valid_key, resolve_max_depth

__all__ = ["write", "write_text", "write_one", "write_one_text", "render_string", "is_bare"]

_HWS = " \t"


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
    """Whether ``text`` is written in the canonical literal form ``= text`` (§11.2)."""
    if text == "":
        return False
    if text[0] in _HWS or text[-1] in _HWS:
        return False
    if "\ufeff" in text or _has_control(text):
        return False
    return True


def _heredoc_ok(text: str) -> bool:
    if "\n" not in text or "\r" in text or "\ufeff" in text:
        return False
    return not _has_control(text, allowed="\t\n")


def _quote(text: str) -> str:
    out = ['"']
    for ch in text:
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
        elif cp < 0x20 or cp == 0x7F or cp == 0xFEFF:
            out.append("\\u%04X" % cp)
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def _heredoc(text: str, level: int) -> str:
    lines = text.split("\n")
    present = {line.strip(_HWS) for line in lines}
    number = 0
    while True:
        delimiter = "EOF" if number == 0 else f"EOF{number}"
        if delimiter not in present:
            break
        number += 1
    indent = "    " * (level + 1)
    parts = ["< ", delimiter, "\n"]
    for line in lines:
        if line != "":
            parts.append(indent)
        parts.append(line)
        parts.append("\n")
    parts.append(indent)
    parts.append(delimiter)
    return "".join(parts)


def render_string(text: str, level: int) -> str:
    """Render a string value written at nesting ``level``, including its value introducer."""
    if text == "":
        return "="
    if is_bare(text):
        return "= " + text
    if _heredoc_ok(text):
        return _heredoc(text, level)
    return _quote(text)


_END = object()


def _write_document(tree, max_depth=None) -> str:
    """Serialize one root map to canonical text without a separator."""
    max_depth = resolve_max_depth(max_depth)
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
            prefix = indent + key + " "
        else:
            value = item
            prefix = indent
        if isinstance(value, Null):
            out.append(prefix + "~\n")
        elif isinstance(value, Str):
            _check_text(value.text, "string")
            out.append(prefix + render_string(value.text, level) + "\n")
        elif isinstance(value, Map):
            depth = level + 1
            if depth > max_depth:
                raise RiffleWriteError(f"nesting exceeds the limit of {max_depth}", "RESOURCE_LIMIT_EXCEEDED")
            out.append(prefix + "{\n")
            stack.append((iter(value.entries.items()), depth, "}", True))
        elif isinstance(value, Arr):
            depth = level + 1
            if depth > max_depth:
                raise RiffleWriteError(f"nesting exceeds the limit of {max_depth}", "RESOURCE_LIMIT_EXCEEDED")
            out.append(prefix + "[\n")
            stack.append((iter(value.items), depth, "]", False))
        else:
            raise RiffleWriteError("a value must be a string, null, map, or array")
    return "".join(out)


def write_text(documents, max_depth=None) -> str:
    """Serialize a non-empty sequence of root maps to canonical text."""
    try:
        docs = list(documents)
    except TypeError:
        raise RiffleWriteError("write expects a sequence of document root maps") from None
    if not docs:
        raise RiffleWriteError("a stream has at least one document")
    only = _write_document(docs[0], max_depth)
    if len(docs) == 1:
        return only
    parts = ["---\n", only]
    for tree in docs[1:]:
        parts.append("---\n")
        parts.append(_write_document(tree, max_depth))
    return "".join(parts)


def write_one_text(tree, max_depth=None) -> str:
    """Serialize one root map to canonical text."""
    return _write_document(tree, max_depth)


def write_one(tree, max_depth=None) -> bytes:
    """Serialize one root map to canonical UTF-8 bytes."""
    return write_one_text(tree, max_depth).encode("utf-8")


def write(documents, max_depth=None) -> bytes:
    """Serialize a non-empty sequence of root maps to canonical UTF-8 bytes (§11.1)."""
    return write_text(documents, max_depth).encode("utf-8")
