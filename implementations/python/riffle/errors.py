"""Riffle exception types.

Messages never contain scalar values from a document (LANGUAGE_SPEC §10, SCHEMA_SPEC §10).
"""

from __future__ import annotations


class RiffleError(Exception):
    """Base class of every Riffle failure."""


class RiffleParseError(RiffleError):
    """A document failed to parse: a §10 category plus a 1-based line and column."""

    def __init__(self, category: str, line: int, column: int, message: str) -> None:
        super().__init__(f"{category} at line {line}, column {column}: {message}")
        self.category = category
        self.line = line
        self.column = column
        self.reason = message


class RiffleDocumentCountError(RiffleError):
    """The single-document convenience was given a stream with zero or several documents."""

    def __init__(self, actual: int, expected: int = 1) -> None:
        super().__init__(f"expected {expected} document, found {actual}")
        self.actual = actual
        self.expected = expected


class RiffleConfigurationError(RiffleError):
    """A host supplied an invalid configuration, such as a schema count mismatch or a nesting limit above 256."""


class RiffleStreamValidationError(RiffleError):
    """One or more documents in a stream failed schema validation (with document indexes)."""

    def __init__(self, problems) -> None:
        self.problems = list(problems)
        first = str(self.problems[0]) if self.problems else "invalid document stream"
        more = len(self.problems) - 1
        super().__init__(first + (f" (and {more} more problems)" if more > 0 else ""))


class RiffleAccessError(RiffleError):
    """Reading a value failed with an access category of §13.3."""

    def __init__(self, category: str, message: str, path=None, line=None, column=None) -> None:
        where = ""
        if path is not None:
            from .path import render_path

            where = f" at {render_path(path)}"
        if line is not None:
            where += f" (line {line})"
        super().__init__(f"{category}{where}: {message}")
        self.category = category
        self.path = path
        self.line = line
        self.column = column
        self.reason = message


class RiffleWriteError(RiffleError):
    """A value tree cannot be serialized (§11.2, §12)."""

    def __init__(self, message: str, category: str = "INVALID_TREE") -> None:
        super().__init__(message)
        self.category = category


class RiffleSchemaError(RiffleError):
    """A schema document loaded with problems (SCHEMA_SPEC §11)."""

    def __init__(self, problems) -> None:
        self.problems = list(problems)
        first = str(self.problems[0]) if self.problems else "invalid schema"
        more = len(self.problems) - 1
        super().__init__(first + (f" (and {more} more problems)" if more > 0 else ""))


class RiffleValidationError(RiffleError):
    """A data document failed schema validation (SCHEMA_SPEC §12)."""

    def __init__(self, problems) -> None:
        self.problems = list(problems)
        first = str(self.problems[0]) if self.problems else "invalid document"
        more = len(self.problems) - 1
        super().__init__(first + (f" (and {more} more problems)" if more > 0 else ""))
