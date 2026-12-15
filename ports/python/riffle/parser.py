"""Riffle 0.1.0 parser (LANGUAGE_SPEC §4–§10).

The parser follows the line procedure of §9.2 literally: a document check in three passes, then a
single line scanner with three modes (normal, block comment, raw block) and an explicit stack of
open collections. It never recurses, so nesting is bounded only by memory unless the caller passes
``max_depth`` (§12).
"""

from __future__ import annotations

from .errors import RiffleParseError
from .model import Arr, Map, Str, is_valid_key

__all__ = ["parse", "decode_document"]

_HWS = " \t"
_HEX = frozenset("0123456789abcdefABCDEF")
_SIMPLE_ESCAPES = {
    '"': '"',
    "\\": "\\",
    "n": "\n",
    "r": "\r",
    "t": "\t",
    "b": "\b",
    "f": "\f",
}


def _is_control(ch: str) -> bool:
    cp = ord(ch)
    return cp < 0x20 or cp == 0x7F


def _line_of(text: str, index: int) -> int:
    return text.count("\n", 0, index) + 1


def _column_of(text: str, index: int) -> int:
    start = text.rfind("\n", 0, index) + 1
    return index - start + 1


def decode_document(data) -> str:
    """Apply the document check of §9.2 and return the text with a leading BOM removed.

    ``data`` is ``bytes`` (decoded as strict UTF-8) or ``str`` (host text, which must hold no
    surrogate code point, GUESSES G16).
    """
    # Pass 1: INVALID_UTF8.
    if isinstance(data, (bytes, bytearray, memoryview)):
        raw = bytes(data)
        try:
            text = raw.decode("utf-8", errors="strict")
        except UnicodeDecodeError as exc:
            line = raw.count(b"\n", 0, exc.start) + 1
            col = exc.start - (raw.rfind(b"\n", 0, exc.start) + 1) + 1
            raise RiffleParseError("INVALID_UTF8", line, col, "malformed UTF-8") from None
    elif isinstance(data, str):
        text = data
        for index, ch in enumerate(text):
            if "\ud800" <= ch <= "\udfff":
                raise RiffleParseError(
                    "INVALID_UTF8", _line_of(text, index), _column_of(text, index), "unpaired surrogate"
                )
    else:
        raise TypeError("parse() takes bytes or str")
    # Pass 2: INVALID_LINE_ENDING, a CR not immediately followed by LF.
    pos = text.find("\r")
    while pos >= 0:
        if pos + 1 >= len(text) or text[pos + 1] != "\n":
            raise RiffleParseError(
                "INVALID_LINE_ENDING", _line_of(text, pos), _column_of(text, pos), "carriage return without line feed"
            )
        pos = text.find("\r", pos + 1)
    # Pass 3: INVALID_CHARACTER, a U+FEFF that is not the first character.
    pos = text.find("﻿", 1)
    if pos >= 0:
        raise RiffleParseError(
            "INVALID_CHARACTER", _line_of(text, pos), _column_of(text, pos), "byte-order mark inside the document"
        )
    if text.startswith("﻿"):
        text = text[1:]
    return text


def _decode_escapes(span: str, lineno: int, column: int) -> str:
    """Decode the interior span of a quoted key or value, left to right (§5.2, §9.2.1 step 4)."""
    out = []
    i = 0
    n = len(span)
    while i < n:
        ch = span[i]
        if ch == "\\":
            if i + 1 >= n:
                raise RiffleParseError("INVALID_ESCAPE", lineno, column + i, "backslash with nothing to escape")
            esc = span[i + 1]
            simple = _SIMPLE_ESCAPES.get(esc)
            if simple is not None:
                out.append(simple)
                i += 2
                continue
            if esc != "u":
                raise RiffleParseError("INVALID_ESCAPE", lineno, column + i, "unsupported escape")
            hex4 = span[i + 2 : i + 6]
            if len(hex4) != 4 or any(c not in _HEX for c in hex4):
                raise RiffleParseError("INVALID_ESCAPE", lineno, column + i, "malformed \\u escape")
            cp = int(hex4, 16)
            if cp == 0:
                raise RiffleParseError("INVALID_ESCAPE", lineno, column + i, "\\u0000 is not allowed")
            if 0xD800 <= cp <= 0xDBFF:
                low = span[i + 6 : i + 12]
                if (
                    len(low) == 6
                    and low[0] == "\\"
                    and low[1] == "u"
                    and all(c in _HEX for c in low[2:])
                    and 0xDC00 <= int(low[2:], 16) <= 0xDFFF
                ):
                    lo = int(low[2:], 16)
                    out.append(chr(0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)))
                    i += 12
                    continue
                raise RiffleParseError("INVALID_ESCAPE", lineno, column + i, "isolated surrogate escape")
            if 0xDC00 <= cp <= 0xDFFF:
                raise RiffleParseError("INVALID_ESCAPE", lineno, column + i, "isolated surrogate escape")
            out.append(chr(cp))
            i += 6
            continue
        if _is_control(ch) or ch == "﻿":
            raise RiffleParseError("INVALID_CHARACTER", lineno, column + i, "control character in a quoted string")
        out.append(ch)
        i += 1
    return "".join(out)


class _Frame:
    __slots__ = ("kind", "value", "line")

    def __init__(self, kind: str, value, line: int) -> None:
        self.kind = kind
        self.value = value
        self.line = line


# Value-fragment outcomes.
_SCALAR = 0
_RAW = 1
_EMPTY_MAP = 2
_EMPTY_ARRAY = 3
_OPEN_MAP = 4
_OPEN_ARRAY = 5


def _read_fragment(fragment: str, lineno: int, column: int):
    """Classify a value fragment (§9.2.2). Returns ``(kind, text_or_None)``."""
    if fragment == "":
        return _SCALAR, ""
    if fragment == '"""':
        return _RAW, None
    first = fragment[0]
    if first == '"':
        last = fragment.rfind('"')
        if last == 0:
            raise RiffleParseError("UNTERMINATED_STRING", lineno, column, "quoted value has no closing quote")
        text = _decode_escapes(fragment[1:last], lineno, column + 1)
        if fragment[last + 1 :].strip(_HWS) != "":
            raise RiffleParseError("TRAILING_TOKENS", lineno, column + last + 1, "text after a quoted value")
        return _SCALAR, text
    if first in "@}]":
        raise RiffleParseError(
            "INVALID_VALUE", lineno, column, "value starts with a reserved character; quote the value"
        )
    if first in "{[":
        closer = "}" if first == "{" else "]"
        if len(fragment) >= 2 and fragment[1] == closer:
            if len(fragment) > 2:
                raise RiffleParseError("TRAILING_TOKENS", lineno, column + 2, "text after an empty collection")
            return (_EMPTY_MAP if first == "{" else _EMPTY_ARRAY), None
        if len(fragment) > 1:
            raise RiffleParseError(
                "UNSUPPORTED_INLINE_COLLECTION",
                lineno,
                column,
                "quote the value, or write a collection in block form (an empty one as {} or [])",
            )
        return (_OPEN_MAP if first == "{" else _OPEN_ARRAY), None
    for offset, ch in enumerate(fragment):
        if _is_control(ch):
            raise RiffleParseError(
                "INVALID_CHARACTER", lineno, column + offset, "control character in a bare value; quote it"
            )
    return _SCALAR, fragment


def parse(data, max_depth=None) -> Map:
    """Parse a Riffle document (``bytes`` or ``str``) into a root :class:`Map`.

    ``max_depth`` is the optional host nesting limit of §12 (``None`` means no limit).
    Raises :class:`RiffleParseError` with the category and line that §9.2 and §10 require.
    """
    text = decode_document(data)
    lines = text.split("\n")
    if lines and lines[-1] == "" and text.endswith("\n"):
        lines.pop()
    elif text == "":
        lines = []
    # Remove the CR of each CRLF (every remaining CR precedes an LF after the document check).
    lines = [ln[:-1] if ln.endswith("\r") else ln for ln in lines]

    root = Map(line=1, column=1, path=())
    stack = [_Frame("map", root, 1)]
    nlines = len(lines)
    i = 0
    comment_depth = 0
    comment_line = 0
    while i < nlines:
        raw = lines[i]
        lineno = i + 1
        content = raw.strip(_HWS)
        lead = len(raw) - len(raw.lstrip(_HWS))
        col0 = lead + 1
        i += 1
        if comment_depth:
            if content.startswith("/#"):
                comment_depth += 1
            elif content == "#/":
                comment_depth -= 1
            continue
        if content == "" or content[0] == "#":
            continue
        if content.startswith("/#"):
            comment_depth = 1
            comment_line = lineno
            continue
        top = stack[-1]
        first = content[0]
        if first == "}" or first == "]":
            if len(stack) == 1:
                raise RiffleParseError("UNEXPECTED_CLOSER", lineno, col0, "closing delimiter with no open collection")
            if (first == "}") != (top.kind == "map"):
                raise RiffleParseError(
                    "MISMATCHED_CLOSER", lineno, col0, "closing delimiter does not match the open collection"
                )
            if len(content) > 1:
                raise RiffleParseError("TRAILING_TOKENS", lineno, col0 + 1, "text after a closing delimiter")
            stack.pop()
            continue

        if top.kind == "map":
            key, delimiter, frag_start = _read_key(content, lineno, col0)
            if not is_valid_key(key):
                raise RiffleParseError("INVALID_KEY", lineno, col0, "key is outside the key alphabet")
            entries = top.value.entries
            if key in entries:
                raise RiffleParseError("DUPLICATE_KEY", lineno, col0, f"duplicate key '{key}'")
            seg = key
            if delimiter == ":":
                rest = content[frag_start:]
                stripped = rest.lstrip(_HWS)
                fcol = col0 + frag_start + (len(rest) - len(stripped))
                fragment = stripped.rstrip(_HWS)
                if fragment and fragment[0] in "{[":
                    raise RiffleParseError(
                        "INVALID_VALUE",
                        lineno,
                        fcol,
                        "a map or array declaration omits the colon; a literal string starting with a brace or bracket must be quoted",
                    )
            else:
                fragment = content[frag_start:].rstrip(_HWS)
                fcol = col0 + frag_start
        else:
            entries = None
            fragment = content
            fcol = col0
            seg = len(top.value.items)

        kind, text_value = _read_fragment(fragment, lineno, fcol)
        path = (top.value.path, seg)
        if kind == _SCALAR:
            value = Str(text_value, lineno, fcol, path)
        elif kind == _RAW:
            value, i = _read_raw_block(lines, i, lineno, fcol, path)
        elif kind == _EMPTY_MAP:
            value = Map(line=lineno, column=fcol, path=path)
        elif kind == _EMPTY_ARRAY:
            value = Arr(line=lineno, column=fcol, path=path)
        else:
            depth = len(stack)  # open collections below the root, after pushing this one
            if max_depth is not None and depth > max_depth:
                raise RiffleParseError(
                    "RESOURCE_LIMIT_EXCEEDED", lineno, fcol, f"nesting exceeds the limit of {max_depth}"
                )
            if kind == _OPEN_MAP:
                value = Map(line=lineno, column=fcol, path=path)
                frame = _Frame("map", value, lineno)
            else:
                value = Arr(line=lineno, column=fcol, path=path)
                frame = _Frame("array", value, lineno)
        if entries is not None:
            entries[seg] = value
        else:
            top.value.items.append(value)
        if kind == _OPEN_MAP or kind == _OPEN_ARRAY:
            stack.append(frame)

    if comment_depth:
        raise RiffleParseError("UNCLOSED_COMMENT", comment_line, 1, "block comment is not closed")
    if len(stack) > 1:
        inner = stack[-1]
        raise RiffleParseError("UNCLOSED_COLLECTION", inner.line, inner.value.column or 1, "collection is not closed")
    return root


def _read_key(content: str, lineno: int, col0: int):
    """Read the key of an entry line (§9.2.1).

    Returns ``(key, delimiter, fragment_start)`` where ``fragment_start`` is after the colon for
    a string assignment and at the opener for a collection declaration.
    """
    n = len(content)
    if content[0] == '"':
        j = 1
        while j < n:
            ch = content[j]
            if ch == "\\":
                if j + 1 >= n:
                    raise RiffleParseError("INVALID_ESCAPE", lineno, col0 + j, "backslash with nothing to escape")
                j += 2
                continue
            if ch == '"':
                break
            j += 1
        else:
            raise RiffleParseError("UNTERMINATED_STRING", lineno, col0, "quoted key has no closing quote")
        key = _decode_escapes(content[1:j], lineno, col0 + 1)
        k = j + 1
        while k < n and content[k] in _HWS:
            k += 1
        if k >= n or content[k] not in ":{[":
            raise RiffleParseError(
                "MISSING_ENTRY_DELIMITER", lineno, col0 + k, "key is not followed by ':', '{', or '['"
            )
        delimiter = content[k]
        return key, delimiter, k + 1 if delimiter == ":" else k
    delimiter_index = -1
    for idx, ch in enumerate(content):
        if ch in ":{[":
            delimiter_index = idx
            break
    if delimiter_index < 0:
        raise RiffleParseError("MISSING_ENTRY_DELIMITER", lineno, col0, "entry has no ':', '{', or '['")
    delimiter = content[delimiter_index]
    return (
        content[:delimiter_index].rstrip(_HWS),
        delimiter,
        delimiter_index + 1 if delimiter == ":" else delimiter_index,
    )


def _read_raw_block(lines, start: int, opener_line: int, column: int, path):
    """Read a raw block whose opener is on ``opener_line``; ``start`` indexes the next line."""
    n = len(lines)
    closer = -1
    j = start
    while j < n:
        if lines[j].strip(_HWS) == '"""':
            closer = j
            break
        j += 1
    if closer < 0:
        raise RiffleParseError("UNTERMINATED_STRING", opener_line, column, "raw block has no closing delimiter")
    closer_raw = lines[closer]
    indent = closer_raw[: len(closer_raw) - len(closer_raw.lstrip(_HWS))]
    plen = len(indent)
    out = []
    for k in range(start, closer):
        line = lines[k]
        lineno = k + 1
        for offset, ch in enumerate(line):
            if (_is_control(ch) and ch != "\t") or ch == "﻿":
                raise RiffleParseError("INVALID_CHARACTER", lineno, offset + 1, "control character in a raw block")
        if line == "" or (line.strip(_HWS) == "" and len(line) < plen):
            out.append("")
        elif line.startswith(indent):
            out.append(line[plen:])
        else:
            raise RiffleParseError(
                "INVALID_INDENTATION", lineno, 1, "raw-block line does not start with the closer's indentation"
            )
    return Str("\n".join(out), opener_line, column, path), closer + 1
