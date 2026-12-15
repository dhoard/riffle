"""Value interpretation (LANGUAGE_SPEC §13) and reading values by path (§10.1, §13.3).

The accepted grammars are checked character by character over ASCII; no host number or boolean
parser decides anything, and decimals never pass through binary floating point.
"""

from __future__ import annotations

from .errors import RiffleAccessError
from .model import Arr, Map, Null, Str, kind_of
from .path import parse_path, segments_of

__all__ = [
    "RDecimal",
    "interpret_int64",
    "interpret_int32",
    "interpret_decimal",
    "interpret_boolean",
    "decimal_compare",
    "resolve",
    "get",
    "find",
    "exists",
    "as_string",
    "as_int32",
    "as_int64",
    "as_decimal",
    "as_boolean",
    "as_map",
    "as_array",
    "is_null",
    "as_null",
]

INT64_MIN = -(2**63)
INT64_MAX = 2**63 - 1
INT32_MIN = -(2**31)
INT32_MAX = 2**31 - 1
EXP_MIN = -2147483647
EXP_MAX = 2147483648
_DIGITS = frozenset("0123456789")


class RDecimal:
    """A normalized exact decimal: ``(-1)^negative * int(coefficient) * 10^exponent`` (§13.2).

    Zero is ``RDecimal(False, "0", 0)``. ``coefficient`` has no leading or trailing zeros otherwise.
    """

    __slots__ = ("negative", "coefficient", "exponent")

    def __init__(self, negative: bool, coefficient: str, exponent: int) -> None:
        self.negative = negative
        self.coefficient = coefficient
        self.exponent = exponent

    @classmethod
    def from_int(cls, value: int) -> "RDecimal":
        if value == 0:
            return cls(False, "0", 0)
        digits = str(abs(value))
        stripped = digits.rstrip("0")
        return cls(value < 0, stripped, len(digits) - len(stripped))

    def is_zero(self) -> bool:
        return self.coefficient == "0"

    def key(self) -> tuple:
        return (self.negative, self.coefficient, self.exponent)

    def __eq__(self, other) -> bool:
        return isinstance(other, RDecimal) and self.key() == other.key()

    def __hash__(self) -> int:
        return hash(self.key())

    def __str__(self) -> str:
        return ("-" if self.negative else "") + self.coefficient + "E" + str(self.exponent)

    __repr__ = __str__


def _all_digits(text: str) -> bool:
    return bool(text) and all(c in _DIGITS for c in text)


def _match_integer(text: str):
    """Return ``(negative, digits)`` when ``text`` matches ``-?(0|[1-9][0-9]*)``, else None."""
    negative = text.startswith("-")
    digits = text[1:] if negative else text
    if not _all_digits(digits):
        return None
    if len(digits) > 1 and digits[0] == "0":
        return None
    return negative, digits


def interpret_int64(text: str) -> int:
    """The 64-bit integer interpretation. Raises INVALID_FORMAT or OUT_OF_RANGE."""
    match = _match_integer(text)
    if match is None:
        raise RiffleAccessError("INVALID_FORMAT", "not an integer")
    negative, digits = match
    if len(digits) > 19:
        raise RiffleAccessError("OUT_OF_RANGE", "integer outside the signed 64-bit range")
    value = int(digits)
    if negative:
        value = -value
    if value < INT64_MIN or value > INT64_MAX:
        raise RiffleAccessError("OUT_OF_RANGE", "integer outside the signed 64-bit range")
    return value


def interpret_int32(text: str) -> int:
    value = interpret_int64(text)
    if value < INT32_MIN or value > INT32_MAX:
        raise RiffleAccessError("OUT_OF_RANGE", "integer outside the signed 32-bit range")
    return value


def interpret_decimal(text: str) -> RDecimal:
    """The decimal interpretation with §13.2 normalization. Raises INVALID_FORMAT or OUT_OF_RANGE."""
    n = len(text)
    i = 0
    negative = False
    if i < n and text[i] == "-":
        negative = True
        i += 1
    start = i
    while i < n and text[i] in _DIGITS:
        i += 1
    int_digits = text[start:i]
    if not int_digits or (len(int_digits) > 1 and int_digits[0] == "0"):
        raise RiffleAccessError("INVALID_FORMAT", "not a decimal")
    frac_digits = ""
    if i < n and text[i] == ".":
        i += 1
        start = i
        while i < n and text[i] in _DIGITS:
            i += 1
        frac_digits = text[start:i]
        if not frac_digits:
            raise RiffleAccessError("INVALID_FORMAT", "not a decimal")
    exp_negative = False
    exp_digits = ""
    has_exp = False
    if i < n and text[i] in "eE":
        has_exp = True
        i += 1
        if i < n and text[i] in "+-":
            exp_negative = text[i] == "-"
            i += 1
        start = i
        while i < n and text[i] in _DIGITS:
            i += 1
        exp_digits = text[start:i]
        if not exp_digits:
            raise RiffleAccessError("INVALID_FORMAT", "not a decimal")
    if i != n:
        raise RiffleAccessError("INVALID_FORMAT", "not a decimal")
    digits = int_digits + frac_digits
    stripped_lead = digits.lstrip("0")
    if stripped_lead == "":
        return RDecimal(False, "0", 0)
    coefficient = stripped_lead.rstrip("0")
    trailing = len(stripped_lead) - len(coefficient)
    exponent_value = 0
    if has_exp:
        significant = exp_digits.lstrip("0")
        # |X| >= 10**4000 cannot be brought back into range by F or t, which are bounded by the
        # length of a string that fits in memory; this avoids Python's int-string digit limit.
        if len(significant) > 4000:
            raise RiffleAccessError("OUT_OF_RANGE", "decimal exponent outside the supported range")
        exponent_value = int(significant) if significant else 0
        if exp_negative:
            exponent_value = -exponent_value
    exponent = exponent_value - len(frac_digits) + trailing
    if exponent < EXP_MIN or exponent > EXP_MAX:
        raise RiffleAccessError("OUT_OF_RANGE", "decimal exponent outside the supported range")
    return RDecimal(negative, coefficient, exponent)


def interpret_boolean(text: str) -> bool:
    if text == "true":
        return True
    if text == "false":
        return False
    raise RiffleAccessError("INVALID_FORMAT", "not a boolean")


def _magnitude_compare(a: RDecimal, b: RDecimal) -> int:
    adj_a = len(a.coefficient) + a.exponent
    adj_b = len(b.coefficient) + b.exponent
    if adj_a != adj_b:
        return -1 if adj_a < adj_b else 1
    width = max(len(a.coefficient), len(b.coefficient))
    ca = a.coefficient.ljust(width, "0")
    cb = b.coefficient.ljust(width, "0")
    if ca == cb:
        return 0
    return -1 if ca < cb else 1


def decimal_compare(a: RDecimal, b: RDecimal) -> int:
    """Mathematical comparison: -1, 0 or 1."""
    sa = 0 if a.is_zero() else (-1 if a.negative else 1)
    sb = 0 if b.is_zero() else (-1 if b.negative else 1)
    if sa != sb:
        return -1 if sa < sb else 1
    if sa == 0:
        return 0
    mag = _magnitude_compare(a, b)
    return mag if sa > 0 else -mag


# ---------------------------------------------------------------------------------------------
# Reading by path


def _value_path(value, fallback):
    return value.path if value is not None and value.path is not None else fallback


def resolve(root, path):
    """Resolve a path (text or segment list) against ``root``.

    A key segment requires a map and an index segment an array (else WRONG_KIND); an absent key
    or a representable index outside the array is MISSING (§13.3). Text is validated whole first.
    """
    segments = parse_path(path) if isinstance(path, str) else segments_of(path)
    current = root
    current_path = root.path if root.path is not None else ()
    for seg in segments:
        if isinstance(seg, int):
            if seg < 0:
                raise RiffleAccessError("INVALID_PATH", "negative index segment", current_path)
            if not isinstance(current, Arr):
                raise RiffleAccessError(
                    "WRONG_KIND", f"index applied to a {kind_of(current)}", current_path, current.line, current.column
                )
            next_path = (current_path, seg)
            if seg >= len(current.items):
                raise RiffleAccessError("MISSING", "no element at this index", next_path, current.line, current.column)
            current = current.items[seg]
        else:
            if not isinstance(current, Map):
                raise RiffleAccessError(
                    "WRONG_KIND", f"key applied to a {kind_of(current)}", current_path, current.line, current.column
                )
            next_path = (current_path, seg)
            child = current.entries.get(seg)
            if child is None:
                raise RiffleAccessError("MISSING", "no such key", next_path, current.line, current.column)
            current = child
        current_path = _value_path(current, next_path)
    return current


def get(root, path):
    return resolve(root, path)


def find(root, path):
    """Optional read: suppresses only MISSING (§13.3)."""
    try:
        return resolve(root, path)
    except RiffleAccessError as exc:
        if exc.category == "MISSING":
            return None
        raise


def exists(root, path) -> bool:
    return find(root, path) is not None


def _require_string(value) -> str:
    if not isinstance(value, Str):
        raise RiffleAccessError("WRONG_KIND", f"a string was requested but the value is a {kind_of(value)}",
                                value.path, value.line, value.column)
    return value.text


def _interpret(value, fn):
    text = _require_string(value)
    try:
        return fn(text)
    except RiffleAccessError as exc:
        raise RiffleAccessError(exc.category, exc.reason, value.path, value.line, value.column) from None


def as_string(value) -> str:
    return _require_string(value)


def as_int64(value) -> int:
    return _interpret(value, interpret_int64)


def as_int32(value) -> int:
    return _interpret(value, interpret_int32)


def as_decimal(value) -> RDecimal:
    return _interpret(value, interpret_decimal)


def as_boolean(value) -> bool:
    return _interpret(value, interpret_boolean)


def as_map(value) -> Map:
    if not isinstance(value, Map):
        raise RiffleAccessError("WRONG_KIND", f"a map was requested but the value is a {kind_of(value)}",
                                value.path, value.line, value.column)
    return value


def as_array(value) -> Arr:
    if not isinstance(value, Arr):
        raise RiffleAccessError("WRONG_KIND", f"an array was requested but the value is a {kind_of(value)}",
                                value.path, value.line, value.column)
    return value


def is_null(value) -> bool:
    """True when ``value`` is explicit null."""
    return isinstance(value, Null)


def as_null(value) -> Null:
    if not isinstance(value, Null):
        raise RiffleAccessError("WRONG_KIND", f"null was requested but the value is a {kind_of(value)}",
                                value.path, value.line, value.column)
    return value
