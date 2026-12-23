"""Riffle parser (LANGUAGE_SPEC §4–§10).

The parser follows the line procedure of §9.2 literally: a document check in three passes, then a
single line scanner with an explicit stack of open collections. Every value starts with one of the
six value introducers ``=``, ``"``, ``~``, ``{``, ``[``, and ``<``; map entries and array elements
share one value classifier that dispatches on that first character. It never recurses. Nesting is
bounded by the portable limit of 256 (§12), or by a lower ``max_depth``.
"""

from __future__ import annotations

from .errors import RiffleDocumentCountError, RiffleParseError
from .model import Arr, Map, Null, Str, is_valid_key, resolve_max_depth

__all__ = ["parse", "parse_one", "decode_document"]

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
_INTRODUCERS = frozenset('="~{[<')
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


def _closing_quote(raw: str, opening: int) -> int:
    """Return the index of the first unescaped ``"`` after ``opening``, or -1 (§5.2).

    A backslash skips the character after it without validating the escape, so runs of
    backslashes pair off before a quote is considered.
    """
    n = len(raw)
    j = opening + 1
    while j < n:
        ch = raw[j]
        if ch == "\\":
            j += 2
        elif ch == '"':
            return j
        else:
            j += 1
    return -1


def _decode_escapes(span: str, lineno: int, column: int) -> str:
    """Decode the interior span of an explicit escaped string, left to right (§5.2)."""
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
            raise RiffleParseError("INVALID_CHARACTER", lineno, column + i, "control character in an escaped string")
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
    """Read one map key and return ``(key, introducer_index)`` (§9.2.1).

    Keys are never quoted: the line is scanned to the first value introducer (one of
    ``= " ~ { [ <``) and the text before it, with trailing horizontal whitespace removed, is the
    key. The introducer found by this scan always selects the value form.
    """
    n = len(raw)
    intro = start
    while intro < n and raw[intro] not in _INTRODUCERS:
        intro += 1
    if intro >= n:
        raise RiffleParseError("MISSING_ENTRY_DELIMITER", lineno, start + 1, "entry has no value introducer")
    raw_key = raw[start:intro]
    key = raw_key.strip(_HWS)
    separated = bool(raw_key) and raw_key[-1] in _HWS
    if not is_valid_key(key):
        raise RiffleParseError("INVALID_KEY", lineno, start + 1, "key is outside the key alphabet")
    if key in top.value.entries:
        raise RiffleParseError("DUPLICATE_KEY", lineno, start + 1, "duplicate key")
    if not separated:
        raise RiffleParseError(
            "MISSING_ENTRY_DELIMITER",
            lineno,
            intro + 1,
            "a space or tab is required between the key and its value introducer",
        )
    return key, intro


def _collection(raw: str, at: int, lineno: int, path, top, stack) -> tuple:
    n = len(raw)
    open_ch = raw[at]
    column = at + 1
    i = _first_non_ws(raw, at + 1)
    if i < n:
        raise RiffleParseError("TRAILING_TOKENS", lineno, i + 1, "unexpected text after the value")
    value = (
        Map(line=lineno, column=column, path=path)
        if open_ch == "{"
        else Arr(line=lineno, column=column, path=path)
    )
    frame = _Frame("map" if open_ch == "{" else "array", value, lineno)
    return value, frame


def _read_heredoc(lines, start: int, opener_line: int, intro: int, delimiter: str, path):
    n = len(lines)
    closer = start
    while closer < n and lines[closer].strip(_HWS) != delimiter:
        closer += 1
    if closer >= n:
        raise RiffleParseError("UNTERMINATED_STRING", opener_line, intro + 1, "heredoc has no closing delimiter")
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
    return Str("\n".join(out), opener_line, intro + 1, path), closer + 1


def _read_value(raw: str, at: int, lineno: int, path, top, stack, lines, next_i: int):
    """Classify the value whose introducer is ``raw[at]`` (§9.2.2) and read it."""
    n = len(raw)
    first = raw[at]
    if first == "=":
        after = at + 1
        if _first_non_ws(raw, after) >= n:
            return Str("", lineno, after + 1, path), next_i, None
        if raw[after] not in _HWS:
            raise RiffleParseError(
                "INVALID_VALUE", lineno, after + 1, "literal text needs a space or tab after '='"
            )
        vs = _first_non_ws(raw, after)
        end = _trim_end(raw, vs)
        text = raw[vs:end]
        for offset, ch in enumerate(text):
            if _is_control(ch):
                raise RiffleParseError(
                    "INVALID_CHARACTER",
                    lineno,
                    vs + offset + 1,
                    "control character in literal text; use an escaped string",
                )
        return Str(text, lineno, vs + 1, path), next_i, None
    if first == '"':
        closing = _closing_quote(raw, at)
        if closing < 0:
            raise RiffleParseError("UNTERMINATED_STRING", lineno, at + 1, "escaped string has no closing quote")
        text = _decode_escapes(raw[at + 1 : closing], lineno, at + 2)
        i = _first_non_ws(raw, closing + 1)
        if i < n:
            raise RiffleParseError("TRAILING_TOKENS", lineno, i + 1, "text after an escaped string")
        return Str(text, lineno, at + 1, path), next_i, None
    if first == "~":
        _only_ws(raw, at + 1, lineno)
        return Null(lineno, at + 1, path), next_i, None
    if first == "{" or first == "[":
        value, frame = _collection(raw, at, lineno, path, top, stack)
        return value, next_i, frame
    if first == "<":
        if at + 1 >= n or raw[at + 1] not in _HWS:
            raise RiffleParseError(
                "INVALID_VALUE", lineno, at + 2, "a heredoc needs a space or tab between '<' and its delimiter"
            )
        start = _first_non_ws(raw, at + 1)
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
        value, next_i = _read_heredoc(lines, next_i, lineno, at, delimiter, path)
        return value, next_i, None
    raise RiffleParseError(
        "INVALID_VALUE",
        lineno,
        at + 1,
        "a value starts with '=', '\"', '~', '{', '[', or '<'",
    )


def parse(data, max_depth=None) -> list:
    """Parse a Riffle stream (``bytes`` or ``str``) into a non-empty list of root maps.

    A stream without a ``---`` marker is one document. A ``---`` line trimmed to exactly three
    hyphens starts a new document at root collection depth; see LANGUAGE_SPEC §9.2.
    ``max_depth`` is a lower host nesting limit applied to each document; ``None`` means the
    portable limit of 256, and a value outside 0..256 raises :class:`RiffleConfigurationError` (§12).
    """
    max_depth = resolve_max_depth(max_depth)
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
    documents = []
    explicit_document = False
    nlines = len(lines)
    i = 0
    comment_depth = 0
    comment_line = 0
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
        if raw.strip(_HWS) == "---":
            if len(stack) != 1:
                raise RiffleParseError(
                    "UNEXPECTED_SEPARATOR", lineno, col0, "a document separator cannot appear inside a collection"
                )
            if explicit_document or root.entries:
                documents.append(root)
            root = Map(line=lineno, column=1, path=())
            stack = [_Frame("map", root, lineno)]
            explicit_document = True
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
            key, intro = _read_key(raw, lead, lineno, top)
            path = (top.value.path, key)
            value, i, child = _read_value(raw, intro, lineno, path, top, stack, lines, i)
            top.value.entries[key] = value
        else:
            path = (top.value.path, len(top.value.items))
            value, i, child = _read_value(raw, lead, lineno, path, top, stack, lines, i)
            top.value.items.append(value)
        if child is not None:
            if len(stack) > max_depth:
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
    documents.append(root)
    return documents


def parse_one(data, max_depth=None) -> Map:
    """Parse a stream and return its only document; raises when the count is not one."""
    documents = parse(data, max_depth)
    if len(documents) != 1:
        raise RiffleDocumentCountError(len(documents), 1)
    return documents[0]
