use crate::decimal::{
    interpret_boolean, interpret_decimal, interpret_int32, interpret_int64, Decimal,
};
use crate::errors::AccessError;
use crate::path::{render_segments, Path, Segment};
use crate::value::{Kind, NodeKind, Value};

impl Value {
    fn source_path_string(&self) -> Option<String> {
        self.node().path.map(|p| self.doc.render_path(Some(p)))
    }

    fn wrong_kind(&self, requested: &str) -> AccessError {
        AccessError {
            category: "WRONG_KIND".to_string(),
            path: self.source_path_string(),
            line: self.line(),
            column: self.column(),
            reason: format!(
                "{} was requested but the value is a {}",
                requested,
                self.kind()
            ),
        }
    }

    fn resolve_segments(&self, segments: &[Segment]) -> Result<Value, AccessError> {
        let mut current = self.clone();
        let mut path_segs: Vec<Segment> = Vec::new();
        for seg in segments {
            match seg {
                Segment::Index(index) => {
                    if current.kind() != Kind::Array {
                        return Err(AccessError {
                            category: "WRONG_KIND".to_string(),
                            path: Some(render_segments(&path_segs)),
                            line: current.line(),
                            column: current.column(),
                            reason: format!("index applied to a {}", current.kind()),
                        });
                    }
                    path_segs.push(seg.clone());
                    match current.get_index(*index) {
                        Some(child) => current = child,
                        None => {
                            return Err(AccessError {
                                category: "MISSING".to_string(),
                                path: Some(render_segments(&path_segs)),
                                line: current.line(),
                                column: current.column(),
                                reason: "no element at this index".to_string(),
                            })
                        }
                    }
                }
                Segment::Key(key) => {
                    if current.kind() != Kind::Map {
                        return Err(AccessError {
                            category: "WRONG_KIND".to_string(),
                            path: Some(render_segments(&path_segs)),
                            line: current.line(),
                            column: current.column(),
                            reason: format!("key applied to a {}", current.kind()),
                        });
                    }
                    path_segs.push(seg.clone());
                    match current.get_member(key) {
                        Some(child) => current = child,
                        None => {
                            return Err(AccessError {
                                category: "MISSING".to_string(),
                                path: Some(render_segments(&path_segs)),
                                line: current.line(),
                                column: current.column(),
                                reason: "no such key".to_string(),
                            })
                        }
                    }
                }
            }
        }
        Ok(current)
    }

    /// Reads a value by the normative absolute path syntax.
    pub fn get(&self, path: &str) -> Result<Value, AccessError> {
        let parsed = Path::parse(path)?;
        self.resolve_segments(parsed.segments())
    }

    /// Reads a value by a parsed path.
    pub fn get_path(&self, path: &Path) -> Result<Value, AccessError> {
        self.resolve_segments(path.segments())
    }

    /// Optional read: suppresses only MISSING (§13.3).
    pub fn find(&self, path: &str) -> Result<Option<Value>, AccessError> {
        match self.get(path) {
            Ok(v) => Ok(Some(v)),
            Err(e) if e.category == "MISSING" => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Reports whether the path resolves to a value; explicit null counts as present.
    pub fn exists(&self, path: &str) -> Result<bool, AccessError> {
        Ok(self.find(path)?.is_some())
    }

    fn require_string(&self) -> Result<&str, AccessError> {
        match self.kind_ref() {
            NodeKind::Str(s) => Ok(s.as_str()),
            _ => Err(self.wrong_kind("a string")),
        }
    }

    fn rewrap(&self, err: AccessError) -> AccessError {
        AccessError {
            category: err.category,
            path: self.source_path_string(),
            line: self.line(),
            column: self.column(),
            reason: err.reason,
        }
    }

    /// The string itself; refuses other kinds.
    pub fn as_str(&self) -> Result<&str, AccessError> {
        self.require_string()
    }

    /// Interprets a string value as a 64-bit integer.
    pub fn as_i64(&self) -> Result<i64, AccessError> {
        let text = self.require_string()?.to_string();
        interpret_int64(&text).map_err(|e| self.rewrap(e))
    }

    /// Interprets a string value as a 32-bit integer.
    pub fn as_i32(&self) -> Result<i32, AccessError> {
        let text = self.require_string()?.to_string();
        interpret_int32(&text).map_err(|e| self.rewrap(e))
    }

    /// Interprets a string value as a normalized exact decimal.
    pub fn as_decimal(&self) -> Result<Decimal, AccessError> {
        let text = self.require_string()?.to_string();
        interpret_decimal(&text).map_err(|e| self.rewrap(e))
    }

    /// Interprets a string value as a boolean.
    pub fn as_bool(&self) -> Result<bool, AccessError> {
        let text = self.require_string()?.to_string();
        interpret_boolean(&text).map_err(|e| self.rewrap(e))
    }

    /// Requires explicit null.
    pub fn as_null(&self) -> Result<(), AccessError> {
        if self.kind() == Kind::Null {
            Ok(())
        } else {
            Err(self.wrong_kind("null"))
        }
    }

    /// Requires a map.
    pub fn as_map(&self) -> Result<(), AccessError> {
        if self.kind() == Kind::Map {
            Ok(())
        } else {
            Err(self.wrong_kind("a map"))
        }
    }

    /// Requires an array.
    pub fn as_array(&self) -> Result<(), AccessError> {
        if self.kind() == Kind::Array {
            Ok(())
        } else {
            Err(self.wrong_kind("an array"))
        }
    }
}

/// True when the value is explicit null.
pub fn is_null(value: &Value) -> bool {
    value.kind() == Kind::Null
}

/// True when text matches the key alphabet `[A-Za-z0-9_][A-Za-z0-9_.-]*`, ASCII only.
pub fn is_valid_key(text: &str) -> bool {
    crate::value::is_valid_key(text)
}
