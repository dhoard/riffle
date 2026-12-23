"""Riffle 0.1.0 and Riffle schema version 0.1.0, implemented from the specifications alone.

Python 3 standard library only.
"""

from .access import (
    RDecimal,
    as_array,
    as_boolean,
    as_decimal,
    as_int32,
    as_int64,
    as_map,
    as_null,
    as_string,
    exists,
    find,
    get,
    interpret_boolean,
    interpret_decimal,
    interpret_int32,
    interpret_int64,
    is_null,
    resolve,
)
from .errors import (
    RiffleAccessError,
    RiffleDocumentCountError,
    RiffleConfigurationError,
    RiffleError,
    RiffleParseError,
    RiffleSchemaError,
    RiffleStreamValidationError,
    RiffleValidationError,
    RiffleWriteError,
)
from .model import MAX_DEPTH, Arr, Map, Null, Str, Value, is_valid_key, semantic_equal
from .parser import parse, parse_one
from .path import parse_path, render_path
from .pattern import PatternError, compile_pattern
from .schema import (
    META_SCHEMA_TEXT,
    DocumentProblem,
    Problem,
    Schema,
    apply_defaults_documents,
    load_schema,
    load_schema_document,
    parse_with_schema,
    validate_documents,
)
from .writer import write, write_text, write_one, write_one_text

__version__ = "0.1.0"

__all__ = [
    "Arr", "Map", "Null", "Str", "Value", "RDecimal", "Problem", "DocumentProblem", "Schema",
    "RiffleError", "RiffleParseError", "RiffleAccessError", "RiffleDocumentCountError",
    "RiffleConfigurationError", "RiffleStreamValidationError", "RiffleWriteError",
    "RiffleSchemaError", "RiffleValidationError", "PatternError",
    "parse", "parse_one", "write", "write_text", "write_one", "write_one_text", "parse_path", "render_path", "is_valid_key", "semantic_equal", "MAX_DEPTH",
    "resolve", "get", "find", "exists",
    "as_string", "as_int32", "as_int64", "as_decimal", "as_boolean", "as_map", "as_array",
    "is_null", "as_null",
    "interpret_int32", "interpret_int64", "interpret_decimal", "interpret_boolean",
    "compile_pattern", "load_schema", "load_schema_document", "parse_with_schema",
    "validate_documents", "apply_defaults_documents", "META_SCHEMA_TEXT",
]
