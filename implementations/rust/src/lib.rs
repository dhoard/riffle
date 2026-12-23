//! Riffle 0.1.0 and Riffle schema version 0.1.0.
//!
//! The library implements the language and schema specifications directly: an immutable
//! four-kind value model (string, explicit null, insertion-ordered map, array), a parser and
//! canonical writer, absolute paths and exact typed interpretations, and schema loading,
//! validation, defaults, and the strict I-Regexp profile.

pub mod access;
pub mod decimal;
pub mod errors;
pub mod parser;
pub mod path;
pub mod pattern;
pub mod schema;
pub mod unicode_categories;
pub mod value;
pub mod writer;

pub use access::{is_null, is_valid_key};
pub use decimal::{
    interpret_boolean, interpret_decimal, interpret_int32, interpret_int64, Decimal,
};
pub use errors::{
    AccessError, DocumentCountError, DocumentProblem, ParseError, Problem, RiffleError,
    SchemaError, StreamValidationError, ValidationError, WriteError,
};
pub use parser::{
    parse, parse_one, parse_one_str, parse_one_with_options, parse_str, parse_with_options,
};
pub use path::{Path, Segment, MAX_INDEX};
pub use pattern::{compile_pattern, Pattern, PatternError};
pub use schema::{
    apply_defaults_documents, apply_defaults_documents_with, apply_defaults_documents_with_schema,
    meta_schema_text, parse_with_schema, validate_documents, validate_documents_with,
    validate_documents_with_schema, Schema, META_SCHEMA_TEXT,
};
pub use value::{semantic_equal, tree_depth, Kind, Value, MAX_DEPTH};
pub use writer::{
    write, write_one, write_one_text, write_one_with_options, write_text, write_text_with_options,
    write_with_options,
};

/// The library version, matching the Riffle language and schema contract.
pub const VERSION: &str = "0.1.0";
