#![allow(dead_code)]

pub mod runner;

use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};

use riffle::{Value, WriteError};

#[derive(Clone, Debug)]
pub enum Json {
    Null,
    Bool(bool),
    Number(String),
    Str(String),
    Array(Vec<Json>),
    Object(HashMap<String, Json>),
}

struct Parser {
    chars: Vec<char>,
    pos: usize,
}

impl Parser {
    fn peek(&self) -> Option<char> {
        self.chars.get(self.pos).copied()
    }
    fn take(&mut self) -> Option<char> {
        let ch = self.peek()?;
        self.pos += 1;
        Some(ch)
    }
    fn skip_ws(&mut self) {
        while let Some(c) = self.peek() {
            if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
                self.pos += 1;
            } else {
                break;
            }
        }
    }
    fn consume(&mut self, expected: &str) -> Result<(), String> {
        for c in expected.chars() {
            if self.take() != Some(c) {
                return Err(format!("expected '{}' at offset {}", expected, self.pos));
            }
        }
        Ok(())
    }
    fn parse_value(&mut self) -> Result<Json, String> {
        self.skip_ws();
        match self.peek() {
            None => Err("unexpected end of JSON".to_string()),
            Some('{') => self.parse_object(),
            Some('[') => self.parse_array(),
            Some('"') => Ok(Json::Str(self.parse_string()?)),
            Some('t') => {
                self.consume("true")?;
                Ok(Json::Bool(true))
            }
            Some('f') => {
                self.consume("false")?;
                Ok(Json::Bool(false))
            }
            Some('n') => {
                self.consume("null")?;
                Ok(Json::Null)
            }
            Some(c) if c == '-' || c.is_ascii_digit() => self.parse_number(),
            Some(c) => Err(format!(
                "unexpected character '{}' at offset {}",
                c, self.pos
            )),
        }
    }
    fn parse_string(&mut self) -> Result<String, String> {
        if self.take() != Some('"') {
            return Err("expected string".to_string());
        }
        let mut out = String::new();
        loop {
            let ch = self
                .take()
                .ok_or_else(|| "unterminated JSON string".to_string())?;
            if ch == '"' {
                return Ok(out);
            }
            if ch == '\\' {
                let esc = self
                    .take()
                    .ok_or_else(|| "unterminated escape".to_string())?;
                match esc {
                    '"' => out.push('"'),
                    '\\' => out.push('\\'),
                    '/' => out.push('/'),
                    'b' => out.push('\u{0008}'),
                    'f' => out.push('\u{000C}'),
                    'n' => out.push('\n'),
                    'r' => out.push('\r'),
                    't' => out.push('\t'),
                    'u' => {
                        let cp = self.parse_hex4()?;
                        if (0xD800..=0xDBFF).contains(&cp) {
                            if self.take() != Some('\\') || self.take() != Some('u') {
                                return Err("unpaired surrogate in JSON string".to_string());
                            }
                            let lo = self.parse_hex4()?;
                            if !(0xDC00..=0xDFFF).contains(&lo) {
                                return Err("unpaired surrogate in JSON string".to_string());
                            }
                            let scalar = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                            out.push(
                                char::from_u32(scalar)
                                    .ok_or_else(|| "invalid surrogate pair".to_string())?,
                            );
                        } else if (0xDC00..=0xDFFF).contains(&cp) {
                            return Err("unpaired surrogate in JSON string".to_string());
                        } else {
                            out.push(
                                char::from_u32(cp)
                                    .ok_or_else(|| "invalid code point".to_string())?,
                            );
                        }
                    }
                    _ => return Err("invalid JSON escape".to_string()),
                }
            } else if (ch as u32) < 0x20 {
                return Err("control character in JSON string".to_string());
            } else {
                out.push(ch);
            }
        }
    }
    fn parse_hex4(&mut self) -> Result<u32, String> {
        let mut value = 0u32;
        for _ in 0..4 {
            let ch = self.take().ok_or_else(|| "short \\u escape".to_string())?;
            let digit = ch
                .to_digit(16)
                .ok_or_else(|| "bad \\u escape".to_string())?;
            value = value * 16 + digit;
        }
        Ok(value)
    }
    fn parse_number(&mut self) -> Result<Json, String> {
        let start = self.pos;
        if self.peek() == Some('-') {
            self.take();
        }
        let mut digits = 0;
        while let Some(c) = self.peek() {
            if c.is_ascii_digit() {
                self.take();
                digits += 1;
            } else {
                break;
            }
        }
        if digits == 0 {
            return Err("invalid JSON number".to_string());
        }
        if self.peek() == Some('.') {
            self.take();
            let mut frac = 0;
            while let Some(c) = self.peek() {
                if c.is_ascii_digit() {
                    self.take();
                    frac += 1;
                } else {
                    break;
                }
            }
            if frac == 0 {
                return Err("invalid JSON number".to_string());
            }
        }
        if matches!(self.peek(), Some('e') | Some('E')) {
            self.take();
            if matches!(self.peek(), Some('+') | Some('-')) {
                self.take();
            }
            let mut exp = 0;
            while let Some(c) = self.peek() {
                if c.is_ascii_digit() {
                    self.take();
                    exp += 1;
                } else {
                    break;
                }
            }
            if exp == 0 {
                return Err("invalid JSON number".to_string());
            }
        }
        let raw: String = self.chars[start..self.pos].iter().collect();
        Ok(Json::Number(raw))
    }
    fn parse_array(&mut self) -> Result<Json, String> {
        self.take();
        self.skip_ws();
        let mut items = Vec::new();
        if self.peek() == Some(']') {
            self.take();
            return Ok(Json::Array(items));
        }
        loop {
            items.push(self.parse_value()?);
            self.skip_ws();
            match self.take() {
                Some(',') => continue,
                Some(']') => break,
                _ => return Err("expected ',' or ']'".to_string()),
            }
        }
        Ok(Json::Array(items))
    }
    fn parse_object(&mut self) -> Result<Json, String> {
        self.take();
        self.skip_ws();
        let mut map = HashMap::new();
        if self.peek() == Some('}') {
            self.take();
            return Ok(Json::Object(map));
        }
        loop {
            self.skip_ws();
            let key = self.parse_string()?;
            self.skip_ws();
            if self.take() != Some(':') {
                return Err("expected ':'".to_string());
            }
            let value = self.parse_value()?;
            if map.insert(key.clone(), value).is_some() {
                return Err(format!("duplicate JSON object key {:?}", key));
            }
            self.skip_ws();
            match self.take() {
                Some(',') => continue,
                Some('}') => break,
                _ => return Err("expected ',' or '}'".to_string()),
            }
        }
        Ok(Json::Object(map))
    }
}

pub fn parse_json(text: &str) -> Result<Json, String> {
    let mut parser = Parser {
        chars: text.chars().collect(),
        pos: 0,
    };
    let value = parser.parse_value()?;
    parser.skip_ws();
    if parser.pos != parser.chars.len() {
        return Err("trailing JSON content".to_string());
    }
    Ok(value)
}

pub fn as_object(value: &Json) -> Result<&HashMap<String, Json>, String> {
    match value {
        Json::Object(m) => Ok(m),
        _ => Err("expected a JSON object".to_string()),
    }
}

pub fn as_array(value: &Json) -> Result<&Vec<Json>, String> {
    match value {
        Json::Array(a) => Ok(a),
        _ => Err("expected a JSON array".to_string()),
    }
}

pub fn as_str(value: &Json) -> Result<&str, String> {
    match value {
        Json::Str(s) => Ok(s.as_str()),
        _ => Err("expected a JSON string".to_string()),
    }
}

pub fn as_int(value: &Json) -> Result<i64, String> {
    match value {
        Json::Number(n) => {
            if n.contains('.') || n.contains('e') || n.contains('E') {
                return Err(format!("expected an integer, got {}", n));
            }
            n.parse::<i64>()
                .map_err(|_| format!("invalid integer {}", n))
        }
        _ => Err("expected a JSON number".to_string()),
    }
}

pub fn get_str<'a>(
    obj: &'a HashMap<String, Json>,
    key: &str,
    context: &str,
) -> Result<&'a str, String> {
    let value = obj
        .get(key)
        .ok_or_else(|| format!("{}: missing field {:?}", context, key))?;
    as_str(value).map_err(|e| format!("{}: field {:?}: {}", context, key, e))
}

pub fn get_array<'a>(
    obj: &'a HashMap<String, Json>,
    key: &str,
    context: &str,
) -> Result<&'a Vec<Json>, String> {
    let value = obj
        .get(key)
        .ok_or_else(|| format!("{}: missing field {:?}", context, key))?;
    as_array(value).map_err(|e| format!("{}: field {:?}: {}", context, key, e))
}

pub fn get_int(obj: &HashMap<String, Json>, key: &str, context: &str) -> Result<i64, String> {
    let value = obj
        .get(key)
        .ok_or_else(|| format!("{}: missing field {:?}", context, key))?;
    as_int(value).map_err(|e| format!("{}: field {:?}: {}", context, key, e))
}

pub fn check_fields(
    obj: &HashMap<String, Json>,
    required: &[&str],
    optional: &[&str],
    context: &str,
) -> Result<(), String> {
    for req in required {
        if !obj.contains_key(*req) {
            return Err(format!("{}: missing required field {:?}", context, req));
        }
    }
    for key in obj.keys() {
        if !required.contains(&key.as_str()) && !optional.contains(&key.as_str()) {
            return Err(format!("{}: unknown field {:?}", context, key));
        }
    }
    Ok(())
}

pub fn repository_root() -> Result<PathBuf, String> {
    let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    for dir in manifest_dir.ancestors() {
        if dir.join("LANGUAGE_SPEC.md").is_file()
            && dir.join("conformance").join("manifest.json").is_file()
        {
            return Ok(dir.to_path_buf());
        }
    }
    Err(format!(
        "cannot locate repository root from {}",
        manifest_dir.display()
    ))
}

pub fn safe_join(suite: &Path, rel: &str) -> Result<PathBuf, String> {
    if rel.is_empty() || rel.starts_with('/') || rel.contains('\\') {
        return Err(format!("invalid fixture path {:?}", rel));
    }
    for part in rel.split('/') {
        if part.is_empty() || part == "." || part == ".." {
            return Err(format!("invalid fixture path {:?}", rel));
        }
    }
    Ok(suite.join(rel))
}

pub fn read_fixture(suite: &Path, rel: &str) -> Result<Vec<u8>, String> {
    let path = safe_join(suite, rel)?;
    fs::read(&path).map_err(|e| format!("cannot read {}: {}", path.display(), e))
}

pub fn parse_options(obj: &HashMap<String, Json>) -> Result<Option<usize>, String> {
    let raw = match obj.get("options") {
        None => return Ok(None),
        Some(v) => v,
    };
    let opt = as_object(raw).map_err(|e| format!("options: {}", e))?;
    check_fields(opt, &[], &["maxDepth"], "options")?;
    match opt.get("maxDepth") {
        None => Ok(None),
        Some(v) => {
            let n = as_int(v).map_err(|e| format!("options.maxDepth: {}", e))?;
            if n < 0 || n > i32::MAX as i64 {
                return Err("options.maxDepth out of range".to_string());
            }
            Ok(Some(n as usize))
        }
    }
}

pub fn build_tree(node: &Json, context: &str) -> Result<Value, String> {
    match node {
        Json::Str(s) => Ok(Value::string(s.clone())),
        Json::Object(map) => {
            if map.len() != 1 {
                return Err(format!(
                    "{}: tree object must have exactly one tag",
                    context
                ));
            }
            if let Some(v) = map.get("null") {
                match v {
                    Json::Bool(true) => return Ok(Value::null()),
                    _ => return Err(format!("{}: null tag must be true", context)),
                }
            }
            if let Some(v) = map.get("map") {
                let pairs = as_array(v).map_err(|e| format!("{}: {}", context, e))?;
                let mut entries: Vec<(&str, Value)> = Vec::new();
                let mut keys: Vec<String> = Vec::new();
                let mut built: Vec<Value> = Vec::new();
                for (i, pair) in pairs.iter().enumerate() {
                    let parts = as_array(pair)
                        .map_err(|e| format!("{}: map pair {}: {}", context, i, e))?;
                    if parts.len() != 2 {
                        return Err(format!(
                            "{}: map pair {} must have two elements",
                            context, i
                        ));
                    }
                    let key = as_str(&parts[0])
                        .map_err(|e| format!("{}: map key {}: {}", context, i, e))?;
                    if keys.iter().any(|k| k == key) {
                        return Err(format!("{}: manifest repeats map key {:?}", context, key));
                    }
                    keys.push(key.to_string());
                    built.push(build_tree(&parts[1], context)?);
                }
                for (key, value) in keys.iter().zip(built) {
                    entries.push((key.as_str(), value));
                }
                Value::map(entries).map_err(|e: WriteError| format!("{}: {}", context, e))
            } else if let Some(v) = map.get("array") {
                let elements = as_array(v).map_err(|e| format!("{}: {}", context, e))?;
                let mut items = Vec::with_capacity(elements.len());
                for element in elements {
                    items.push(build_tree(element, context)?);
                }
                Ok(Value::array(items))
            } else {
                Err(format!("{}: unknown tree tag", context))
            }
        }
        _ => Err(format!("{}: invalid tree node", context)),
    }
}

pub fn compare_problems(
    got: &[riffle::Problem],
    expected: &Json,
    context: &str,
) -> Result<(), String> {
    let list = as_array(expected).map_err(|e| format!("{}: {}", context, e))?;
    if got.len() != list.len() {
        return Err(format!(
            "{}: expected {} problems, got {}: {:?}",
            context,
            list.len(),
            got.len(),
            got
        ));
    }
    for (i, item) in list.iter().enumerate() {
        let obj = as_object(item).map_err(|e| format!("{}: problem {}: {}", context, i, e))?;
        check_fields(obj, &["category", "path", "line"], &[], context)?;
        let category = get_str(obj, "category", context)?;
        let path = get_str(obj, "path", context)?;
        let line = get_int(obj, "line", context)?;
        if got[i].category != category || got[i].path() != path || got[i].line as i64 != line {
            return Err(format!(
                "{}: problem {} expected {{{} {} {}}}, got {{{} {} {}}}",
                context,
                i,
                category,
                path,
                line,
                got[i].category,
                got[i].path(),
                got[i].line
            ));
        }
    }
    Ok(())
}
