use crate::errors::AccessError;
use crate::value::is_valid_key;

/// The largest supported array index in a path (LANGUAGE_SPEC §10.1).
pub const MAX_INDEX: usize = 2147483647;

/// One segment of an absolute path.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Segment {
    Key(String),
    Index(usize),
}

impl Segment {
    pub fn key(&self) -> Option<&str> {
        match self {
            Segment::Key(k) => Some(k),
            Segment::Index(_) => None,
        }
    }

    pub fn index(&self) -> Option<usize> {
        match self {
            Segment::Index(i) => Some(*i),
            Segment::Key(_) => None,
        }
    }
}

/// A parsed addressable absolute path.
#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub struct Path {
    segments: Vec<Segment>,
}

impl Path {
    pub fn parse(text: &str) -> Result<Path, AccessError> {
        let invalid = |reason: &str| AccessError {
            category: "INVALID_PATH".to_string(),
            path: None,
            line: 0,
            column: 0,
            reason: reason.to_string(),
        };
        let out_of_range = || AccessError {
            category: "OUT_OF_RANGE".to_string(),
            path: None,
            line: 0,
            column: 0,
            reason: "index exceeds the supported address range".to_string(),
        };
        let bytes = text.as_bytes();
        let n = bytes.len();
        if n == 0 || bytes[0] != b'/' {
            return Err(invalid("a path starts with '/'"));
        }
        if text == "/" {
            return Ok(Path {
                segments: Vec::new(),
            });
        }
        let mut segments = Vec::new();
        let mut i = 1usize;
        loop {
            let start = i;
            if i >= n || !is_key_start(bytes[i]) {
                return Err(invalid(&format!("expected a key at offset {}", i)));
            }
            i += 1;
            while i < n && is_key_char(bytes[i]) {
                i += 1;
            }
            segments.push(Segment::Key(text[start..i].to_string()));
            while i < n && bytes[i] == b'[' {
                i += 1;
                let digits_start = i;
                while i < n && bytes[i].is_ascii_digit() {
                    i += 1;
                }
                let digits = &text[digits_start..i];
                if i >= n
                    || bytes[i] != b']'
                    || digits.is_empty()
                    || (digits.len() > 1 && digits.starts_with('0'))
                {
                    return Err(invalid(&format!(
                        "malformed index at offset {}",
                        digits_start - 1
                    )));
                }
                i += 1;
                if digits.len() > 10 {
                    return Err(out_of_range());
                }
                let value: usize = digits.parse().map_err(|_| out_of_range())?;
                if value > MAX_INDEX {
                    return Err(out_of_range());
                }
                segments.push(Segment::Index(value));
            }
            if i == n {
                return Ok(Path { segments });
            }
            if bytes[i] != b'/' {
                return Err(invalid(&format!("unexpected character at offset {}", i)));
            }
            i += 1;
        }
    }

    pub fn segments(&self) -> &[Segment] {
        &self.segments
    }

    pub fn render(&self) -> String {
        render_segments(&self.segments)
    }

    pub fn from_segments(segments: Vec<Segment>) -> Path {
        Path { segments }
    }
}

fn is_key_start(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}
fn is_key_char(b: u8) -> bool {
    is_key_start(b) || b == b'.' || b == b'-'
}

pub(crate) fn quote_key_segment(key: &str) -> String {
    let mut out = String::from("\"");
    for ch in key.chars() {
        let cp = ch as u32;
        match ch {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{0008}' => out.push_str("\\b"),
            '\u{000C}' => out.push_str("\\f"),
            _ => {
                if cp < 0x20 || cp == 0x7F || cp == 0xFEFF || (0xD800..=0xDFFF).contains(&cp) {
                    out.push_str(&format!("\\u{:04X}", cp));
                } else {
                    out.push(ch);
                }
            }
        }
    }
    out.push('"');
    out
}

pub(crate) fn render_segments(segments: &[Segment]) -> String {
    if segments.is_empty() {
        return "/".to_string();
    }
    let mut out = String::new();
    for seg in segments {
        match seg {
            Segment::Index(i) => {
                if out.is_empty() {
                    out.push('/');
                }
                out.push_str(&format!("[{}]", i));
            }
            Segment::Key(k) => {
                out.push('/');
                if is_valid_key(k) {
                    out.push_str(k);
                } else {
                    out.push_str(&quote_key_segment(k));
                }
            }
        }
    }
    out
}
