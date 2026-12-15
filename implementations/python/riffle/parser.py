"""Riffle parser (LANGUAGE_SPEC §4–§10).

The parser follows the line procedure of §9.2 literally: a document check in three passes, then a
single line scanner with an explicit stack of open collections. Every value starts with ``=``;
map entries and array elements share one value classifier. It never recurses, so nesting is
bounded only by memory unless the caller passes ``max_depth``.
"""

from __future__ import annotations

from .errors import RiffleParseError
from .model import Arr, Map, Null, Str, is_valid_key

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
_DELIMITER_START = frozenset("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_")
_DELIMITER_CHAR = _DELIMITER_START | frozenset("0123456789")


def _is_control(ch: str) -> bool:
    cp = ord(ch)
    return cp < 0x20 or cp == 0x7F


def _line_of(text: str, index: int) -> int:
    return text.count("\n", 0, index) + 1


def _column_of(text: str, index: int) -> int:
    start = text.rfind("\n", 0, index) + 1
    return index - start + 1


def _first_non_ws(line: str, start: int) -> int:
    n = len(line)
    while start < n and line[start] in _HWS:
        start += 1
    return start


def _trim_end(line: str, start: int) -> int:
    end = len(line)
    while end > start and line[end - 1] in _HWS:
        end -= 1
    return end


def decode_document(data) -> str:
    """Apply the document check of §9.2 and return the text with a leading BOM removed.

    ``data`` is ``bytes`` (decoded as strict UTF-8) or ``str`` (host text, which must hold no
    surrogate code point).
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
    pos = text.find("\ufeff", 1)
    if pos >= 0:
        raise RiffleParseError(
            "INVALID_CHARACTER", _line_of(text, pos), _column_of(text, pos), "byte-order mark inside the document"
        )
    if text.startswith("\ufeff"):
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
        if _is_control(ch) or ch == "\ufeff":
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


def _only_ws(raw: str, start: int, lineno: int) -> None:
    i = _first_non_ws(raw, start)
    if i < len(raw):
        raise RiffleParseError("TRAILING_TOKENS", lineno, i + 1, "unexpected text after the value")


def _read_key(raw: str, start: int, lineno: int, top) -> tuple:
    """Read one map key and return ``(key, equals_index)``."""
    n = len(raw)
    if raw[start] == '"':
        end = _trim_end(raw, start)
        j = start + 1
        while j < end:
            ch = raw[j]
            if ch == '"':
                break
            if ch == "\\":
                if j + 1 >= end:
                    raise RiffleParseError("INVALID_ESCAPE", lineno, j + 1, "backslash with nothing to escape")
                j += 1
            j += 1
        else:
            raise RiffleParseError("UNTERMINATED_STRING", lineno, start + 1, "quoted key has no closing quote")
        key = _decode_escapes(raw[start + 1 : j], lineno, start + 2)
        pos = _first_non_ws(raw, j + 1)
        if pos >= n or raw[pos] != "=":
            raise RiffleParseError("MISSING_ENTRY_DELIMITER", lineno, min(pos, n) + 1, "expected '=' after the key")
        equals = pos
        separated = pos > j + 1
    else:
        equals = raw.find("=", start)
        if equals < 0:
            raise RiffleParseError("MISSING_ENTRY_DELIMITER", lineno, start + 1, "entry has no '=' introducer")
        raw_key = raw[start:equals]
        key = raw_key.strip(_HWS)
        separated = bool(raw_key) and raw_key[-1] in _HWS
    if not is_valid_key(key):
        raise RiffleParseError("INVALID_KEY", lineno, start + 1, "key is outside the key alphabet")
    if key in top.value.entries:
        raise RiffleParseError("DUPLICATE_KEY", lineno, start + 1, "duplicate key")
    if not separated:
        raise RiffleParseError(
            "MISSING_ENTRY_DELIMITER", lineno, equals + 1, "a space or tab is required between the key and '='"
        )
    return key, equals


def _collection(raw: str, at: int, lineno: int, path, top, stack) -> tuple:
    n = len(raw)
    open_ch = raw[at]
    close_ch = "}" if open_ch == "{" else "]"
    column = at + 1
    if at + 1 < n and raw[at + 1] == close_ch:
        i = _first_non_ws(raw, at + 2)
        if i < n:
            raise RiffleParseError("TRAILING_TOKENS", lineno, i + 1, "unexpected text after the value")
        if open_ch == "{":
            return Map(line=lineno, column=column, path=path), None
        return Arr(line=lineno, column=column, path=path), None
    i = _first_non_ws(raw, at + 1)
    if i < n:
        raise RiffleParseError(
            "UNSUPPORTED_INLINE_COLLECTION",
            lineno,
            i + 1,
            "an inline collection is not supported; write it in block form",
        )
    value = (
        Map(line=lineno, column=column, path=path)
        if open_ch == "{"
        else Arr(line=lineno, column=column, path=path)
    )
    frame = _Frame("map" if open_ch == "{" else "array", value, lineno)
    return value, frame


def _read_heredoc(lines, start: int, opener_line: int, eq: int, delimiter: str, path):
    n = len(lines)
    closer = start
    while closer < n and lines[closer].strip(_HWS) != delimiter:
        closer += 1
    if closer >= n:
        raise RiffleParseError("UNTERMINATED_STRING", opener_line, eq + 1, "heredoc has no closing delimiter")
    closer_raw = lines[closer]
    indent = closer_raw[: len(closer_raw) - len(closer_raw.lstrip(_HWS))]
    plen = len(indent)
    out = []
    for k in range(start, closer):
        line = lines[k]
        lineno = k + 1
        for offset, ch in enumerate(line):
            if (_is_control(ch) and ch != "\t") or ch == "\ufeff":
                raise RiffleParseError("INVALID_CHARACTER", lineno, offset + 1, "control character in a heredoc")
        if line == "" or (line.strip(_HWS) == "" and len(line) < plen):
            out.append("")
        elif line.startswith(indent):
            out.append(line[plen:])
        else:
            column = 0
            while column < len(line) and line[column] == indent[column]:
                column += 1
            raise RiffleParseError(
                "INVALID_INDENTATION",
                lineno,
                column + 1,
                "heredoc line does not start with the closer's indentation",
            )
    return Str("\n".join(out), opener_line, eq + 1, path), closer + 1


def _read_value(raw: str, eq: int, lineno: int, path, top, stack, lines, next_i: int):
    n = len(raw)
    from_i = eq + 1
    if from_i >= n or _first_non_ws(raw, from_i) >= n:
        return Str("", lineno, from_i + 1, path), next_i, None
    first = raw[from_i]
    if first == "~":
        _only_ws(raw, from_i + 1, lineno)
        return Null(lineno, eq + 1, path), next_i, None
    if first == "<":
        if from_i + 1 >= n or raw[from_i + 1] != "<":
            raise RiffleParseError("INVALID_VALUE", lineno, from_i + 1, "a string starting with '<' needs a space after '='")
        start = _first_non_ws(raw, from_i + 2)
        if start >= n:
            raise RiffleParseError(
                "INVALID_VALUE", lineno, start + 1, "a heredoc needs a delimiter matching [A-Za-z_][A-Za-z0-9_]*"
            )
        if raw[start] not in _DELIMITER_START:
            raise RiffleParseError(
                "INVALID_VALUE", lineno, start + 1, "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*"
            )
        end = start + 1
        while end < n and raw[end] in _DELIMITER_CHAR:
            end += 1
        if end < n and raw[end] not in _HWS:
            raise RiffleParseError(
                "INVALID_VALUE", lineno, end + 1, "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*"
            )
        delimiter = raw[start:end]
        trailing = _first_non_ws(raw, end)
        if trailing < n:
            raise RiffleParseError(
                "TRAILING_TOKENS", lineno, trailing + 1, "unexpected text after the heredoc delimiter"
            )
        value, next_i = _read_heredoc(lines, next_i, lineno, eq, delimiter, path)
        return value, next_i, None
    if first in "{[":
        value, frame = _collection(raw, from_i, lineno, path, top, stack)
        return value, next_i, frame
    if first in _HWS:
        vs = _first_non_ws(raw, from_i)
        if raw[vs] == '"':
            closing = raw.rfind('"')
            if closing <= vs:
                raise RiffleParseError("UNTERMINATED_STRING", lineno, vs + 1, "quoted value has no closing quote")
            text = _decode_escapes(raw[vs + 1 : closing], lineno, vs + 2)
            i = _first_non_ws(raw, closing + 1)
            if i < n:
                raise RiffleParseError("TRAILING_TOKENS", lineno, i + 1, "text after a quoted value")
            return Str(text, lineno, vs + 1, path), next_i, None
        end = _trim_end(raw, vs)
        text = raw[vs:end]
        for offset, ch in enumerate(text):
            if _is_control(ch):
                raise RiffleParseError(
                    "INVALID_CHARACTER", lineno, vs + offset + 1, "control character in a bare string; quote it"
                )
        return Str(text, lineno, vs + 1, path), next_i, None
    raise RiffleParseError(
        "INVALID_VALUE",
        lineno,
        from_i + 1,
        "a value operator must be '= ', '=~', '=<<', '={', or '=['; a string needs a space after '='",
    )


def parse(data, max_depth=None) -> Map:
    """Parse a Riffle document (``bytes`` or ``str``) into a root :class:`Map`.

    ``max_depth`` is the optional host nesting limit (``None`` means no limit).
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
    if True:
        while i < nlines:
            raw = lines[i]
            lineno = i + 1
            lead = len(raw) - len(raw.lstrip(_HWS))
            col0 = lead + 1
            i += 1
            if comment_depth:
                content = raw.strip(_HWS)
                if content.startswith("/#"):
                    comment_depth += 1
                elif content == "#/":
                    comment_depth -= 1
                continue
            if lead >= len(raw) or raw[lead] == "#":
                continue
            if raw.startswith("/#", lead):
                comment_depth = 1
                comment_line = lineno
                continue
            top = stack[-1]
            first = raw[lead]
            if first == "}" or first == "]":
                if len(stack) == 1:
                    raise RiffleParseError("UNEXPECTED_CLOSER", lineno, col0, "closing delimiter with no open collection")
                if (first == "}") != (top.kind == "map"):
                    raise RiffleParseError(
                        "MISMATCHED_CLOSER", lineno, col0, "closing delimiter does not match the open collection"
                    )
                trailing = _first_non_ws(raw, lead + 1)
                if trailing < len(raw):
                    raise RiffleParseError(
                        "TRAILING_TOKENS", lineno, trailing + 1, "text after a closing delimiter"
                    )
                stack.pop()
                continue

            if top.kind == "map":
                key, eq = _read_key(raw, lead, lineno, top)
                path = (top.value.path, key)
                value, i, child = _read_value(raw, eq, lineno, path, top, stack, lines, i)
                top.value.entries[key] = value
            else:
                if first != "=":
                    raise RiffleParseError("INVALID_VALUE", lineno, col0, "an array element must start with '='")
                path = (top.value.path, len(top.value.items))
                value, i, child = _read_value(raw, lead, lineno, path, top, stack, lines, i)
                top.value.items.append(value)
            if child is not None:
                if max_depth is not None and len(stack) > max_depth:
                    raise RiffleParseError(
                        "RESOURCE_LIMIT_EXCEEDED",
                        lineno,
                        child.value.column or 1,
                        f"nesting exceeds the limit of {max_depth}",
                    )
                stack.append(child)

        if comment_depth:
            raise RiffleParseError("UNCLOSED_COMMENT", comment_line, 1, "block comment is not closed")
        if len(stack) > 1:
            inner = stack[-1]
            raise RiffleParseError("UNCLOSED_COLLECTION", inner.line, inner.value.column or 1, "collection is not closed")
        return root
