use std::fmt;

/// A document failed to parse (LANGUAGE_SPEC §10).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ParseError {
    pub category: String,
    pub line: usize,
    pub column: usize,
    pub reason: String,
}

impl fmt::Display for ParseError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "{} at line {}, column {}: {}",
            self.category, self.line, self.column, self.reason
        )
    }
}
impl std::error::Error for ParseError {}

/// A single-document convenience was given a stream of another length.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DocumentCountError {
    pub actual: usize,
    pub expected: usize,
}

impl fmt::Display for DocumentCountError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(
            f,
            "expected {} document, found {}",
            self.expected, self.actual
        )
    }
}
impl std::error::Error for DocumentCountError {}

/// A path read or value interpretation failed (LANGUAGE_SPEC §13.3).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AccessError {
    pub category: String,
    pub path: Option<String>,
    pub line: usize,
    pub column: usize,
    pub reason: String,
}

impl fmt::Display for AccessError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let mut where_ = String::new();
        if let Some(p) = &self.path {
            where_.push_str(" at ");
            where_.push_str(p);
        }
        if self.line != 0 {
            where_.push_str(&format!(" (line {})", self.line));
        }
        write!(f, "{}{}: {}", self.category, where_, self.reason)
    }
}
impl std::error::Error for AccessError {}

/// A value tree cannot be serialized (LANGUAGE_SPEC §11.2, §12).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WriteError {
    pub category: String,
    pub reason: String,
}

impl fmt::Display for WriteError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.reason)
    }
}
impl std::error::Error for WriteError {}

/// One schema load, validation, or defaults problem (SCHEMA_SPEC §10).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Problem {
    pub category: String,
    pub path: String,
    pub line: usize,
    pub column: usize,
    pub reason: String,
}

impl Problem {
    pub fn path(&self) -> &str {
        &self.path
    }
    pub fn key(&self) -> (String, String, usize) {
        (self.category.clone(), self.path.clone(), self.line)
    }
}

impl fmt::Display for Problem {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let where_ = if self.line != 0 {
            format!(" (line {})", self.line)
        } else {
            String::new()
        };
        write!(
            f,
            "{} at {}{}: {}",
            self.category, self.path, where_, self.reason
        )
    }
}

/// Problems found while loading a schema (SCHEMA_SPEC §11).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SchemaError {
    pub problems: Vec<Problem>,
}

impl fmt::Display for SchemaError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.problems.first() {
            None => write!(f, "invalid schema"),
            Some(first) => {
                write!(f, "{}", first)?;
                if self.problems.len() > 1 {
                    write!(f, " (and {} more problems)", self.problems.len() - 1)?;
                }
                Ok(())
            }
        }
    }
}
impl std::error::Error for SchemaError {}

/// Problems found while validating a document (SCHEMA_SPEC §12).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ValidationError {
    pub problems: Vec<Problem>,
}

impl fmt::Display for ValidationError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.problems.first() {
            None => write!(f, "invalid document"),
            Some(first) => {
                write!(f, "{}", first)?;
                if self.problems.len() > 1 {
                    write!(f, " (and {} more problems)", self.problems.len() - 1)?;
                }
                Ok(())
            }
        }
    }
}
impl std::error::Error for ValidationError {}

/// One schema problem wrapped with the zero-based document index in a stream.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DocumentProblem {
    pub document: usize,
    pub problem: Problem,
}

impl fmt::Display for DocumentProblem {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "document {}: {}", self.document, self.problem)
    }
}

/// Problems found while validating a stream of documents.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct StreamValidationError {
    pub problems: Vec<DocumentProblem>,
}

impl fmt::Display for StreamValidationError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.problems.first() {
            None => write!(f, "invalid document stream"),
            Some(first) => {
                write!(f, "{}", first)?;
                if self.problems.len() > 1 {
                    write!(f, " (and {} more problems)", self.problems.len() - 1)?;
                }
                Ok(())
            }
        }
    }
}
impl std::error::Error for StreamValidationError {}

/// The top-level error type for operations that can fail in more than one phase.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RiffleError {
    Parse(ParseError),
    Access(AccessError),
    Write(WriteError),
    Schema(SchemaError),
    Validation(ValidationError),
    DocumentCount(DocumentCountError),
    Configuration(String),
    StreamValidation(StreamValidationError),
}

impl fmt::Display for RiffleError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            RiffleError::Parse(e) => e.fmt(f),
            RiffleError::Access(e) => e.fmt(f),
            RiffleError::Write(e) => e.fmt(f),
            RiffleError::Schema(e) => e.fmt(f),
            RiffleError::Validation(e) => e.fmt(f),
            RiffleError::DocumentCount(e) => e.fmt(f),
            RiffleError::Configuration(reason) => write!(f, "{}", reason),
            RiffleError::StreamValidation(e) => e.fmt(f),
        }
    }
}
impl std::error::Error for RiffleError {}

impl From<ParseError> for RiffleError {
    fn from(e: ParseError) -> Self {
        RiffleError::Parse(e)
    }
}
impl From<AccessError> for RiffleError {
    fn from(e: AccessError) -> Self {
        RiffleError::Access(e)
    }
}
impl From<WriteError> for RiffleError {
    fn from(e: WriteError) -> Self {
        RiffleError::Write(e)
    }
}
impl From<SchemaError> for RiffleError {
    fn from(e: SchemaError) -> Self {
        RiffleError::Schema(e)
    }
}
impl From<ValidationError> for RiffleError {
    fn from(e: ValidationError) -> Self {
        RiffleError::Validation(e)
    }
}
impl From<DocumentCountError> for RiffleError {
    fn from(e: DocumentCountError) -> Self {
        RiffleError::DocumentCount(e)
    }
}
impl From<StreamValidationError> for RiffleError {
    fn from(e: StreamValidationError) -> Self {
        RiffleError::StreamValidation(e)
    }
}
