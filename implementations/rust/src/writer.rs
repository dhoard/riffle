use crate::access::is_valid_key;
use crate::errors::WriteError;
use crate::value::{Doc, NodeKind, Value};

fn write_error(category: &str, reason: &str) -> WriteError {
    WriteError {
        category: category.to_string(),
        reason: reason.to_string(),
    }
}

fn check_text(text: &str, what: &str) -> Result<(), WriteError> {
    if text.contains('\0') {
        return Err(write_error(
            "INVALID_TREE",
            &format!("a {} cannot hold U+0000", what),
        ));
    }
    Ok(())
}

fn has_control(text: &str, allow_tab: bool, allow_lf: bool) -> bool {
    for ch in text.chars() {
        let cp = ch as u32;
        if cp >= 0x20 && cp != 0x7F {
            continue;
        }
        if (ch == '\t' && allow_tab) || (ch == '\n' && allow_lf) {
            continue;
        }
        return true;
    }
    false
}

/// Whether text is written in the canonical bare form `= text` (spec §11.2).
pub fn is_bare(text: &str) -> bool {
    if text.is_empty() || text.contains('\n') {
        return false;
    }
    let bytes = text.as_bytes();
    if bytes[0] == b' ' || bytes[0] == b'\t' {
        return false;
    }
    let last = text.chars().last().unwrap();
    if last == ' ' || last == '\t' {
        return false;
    }
    if bytes.len() >= 2 && bytes[0] == b'"' && bytes[bytes.len() - 1] == b'"' {
        return false;
    }
    if text.contains('\u{FEFF}') || has_control(text, true, false) {
        return false;
    }
    true
}

fn heredoc_ok(text: &str) -> bool {
    if !text.contains('\n') || text.contains('\r') || text.contains('\u{FEFF}') {
        return false;
    }
    !has_control(text, true, true)
}

fn render_heredoc(text: &str, level: usize) -> String {
    let lines: Vec<&str> = text.split('\n').collect();
    let present: std::collections::HashSet<&str> = lines
        .iter()
        .map(|l| l.trim_matches(|c| c == ' ' || c == '\t'))
        .collect();
    let mut number = 0usize;
    let delimiter = loop {
        let candidate = if number == 0 {
            "EOF".to_string()
        } else {
            format!("EOF{}", number)
        };
        if !present.contains(candidate.as_str()) {
            break candidate;
        }
        number += 1;
    };
    let indent = "    ".repeat(level + 1);
    let mut out = String::new();
    out.push_str("< ");
    out.push_str(&delimiter);
    out.push('\n');
    for line in lines {
        if !line.is_empty() {
            out.push_str(&indent);
        }
        out.push_str(line);
        out.push('\n');
    }
    out.push_str(&indent);
    out.push_str(&delimiter);
    out
}

fn single_line_ok(text: &str) -> bool {
    if text.contains('\n') || text.contains('\r') || text.contains('\u{FEFF}') {
        return false;
    }
    !has_control(text, true, false)
}

fn needs_quotes(text: &str) -> bool {
    let bytes = text.as_bytes();
    if bytes[0] == b' ' || bytes[0] == b'\t' {
        return true;
    }
    let last = text.chars().last().unwrap();
    if last == ' ' || last == '\t' {
        return true;
    }
    bytes.len() >= 2 && bytes[0] == b'"' && bytes[bytes.len() - 1] == b'"'
}

/// Renders a string value written at nesting level, including its value introducer.
pub fn render_string(text: &str, level: usize) -> Result<String, WriteError> {
    check_text(text, "string")?;
    if text.is_empty() {
        return Ok("=".to_string());
    }
    if heredoc_ok(text) {
        return Ok(render_heredoc(text, level));
    }
    if !single_line_ok(text) {
        return Err(write_error(
            "INVALID_TREE",
            "a string holds a character that cannot be represented in Riffle 0.1.0",
        ));
    }
    if needs_quotes(text) {
        return Ok(format!("= \"{}\"", text));
    }
    Ok(format!("= {}", text))
}

enum WriteFrame {
    Map {
        entries: Vec<(String, Value)>,
        idx: usize,
        level: usize,
    },
    Array {
        items: Vec<Value>,
        idx: usize,
        level: usize,
    },
}

/// Serializes a non-empty sequence of root maps to canonical text (§11).
pub fn write_text(documents: &[Value]) -> Result<String, WriteError> {
    write_text_with_options(documents, None)
}

/// Serializes a sequence of root maps with a nesting limit per document; see
/// [`write_text_one_with_options`] for the meaning of `max_depth`.
pub fn write_text_with_options(
    documents: &[Value],
    max_depth: Option<usize>,
) -> Result<String, WriteError> {
    crate::value::resolve_max_depth(max_depth)
        .map_err(|reason| write_error("INVALID_CONFIGURATION", &reason))?;
    if documents.is_empty() {
        return Err(write_error(
            "INVALID_TREE",
            "a stream has at least one document",
        ));
    }
    if documents.len() == 1 {
        return write_text_one_with_options(&documents[0], max_depth);
    }
    let mut out = String::new();
    for document in documents {
        out.push_str("---\n");
        out.push_str(&write_text_one_with_options(document, max_depth)?);
    }
    Ok(out)
}

/// Serializes one root map to canonical text.
pub fn write_one_text(tree: &Value) -> Result<String, WriteError> {
    write_text_one_with_options(tree, None)
}

/// Serializes one root map with a nesting limit: `None` means the portable limit of 256
/// (LANGUAGE_SPEC §12), and `Some(n)` with `n > 256` is refused with category
/// `INVALID_CONFIGURATION`.
pub fn write_text_one_with_options(
    tree: &Value,
    max_depth: Option<usize>,
) -> Result<String, WriteError> {
    let max_depth = crate::value::resolve_max_depth(max_depth)
        .map_err(|reason| write_error("INVALID_CONFIGURATION", &reason))?;
    if tree.kind() != crate::value::Kind::Map {
        return Err(write_error(
            "INVALID_TREE",
            "the root of a document must be a map",
        ));
    }
    let mut out = String::new();
    let mut stack: Vec<WriteFrame> = vec![WriteFrame::Map {
        entries: tree.entries(),
        idx: 0,
        level: 0,
    }];
    while let Some(frame) = stack.last_mut() {
        match frame {
            WriteFrame::Map {
                entries,
                idx,
                level,
            } => {
                if *idx >= entries.len() {
                    let level = *level;
                    stack.pop();
                    if level > 0 {
                        out.push_str(&"    ".repeat(level - 1));
                        out.push_str("}\n");
                    }
                    continue;
                }
                let (key, value) = entries[*idx].clone();
                *idx += 1;
                let level = *level;
                check_text(&key, "key")?;
                if !is_valid_key(&key) {
                    return Err(write_error(
                        "INVALID_TREE",
                        "a key is outside the key alphabet",
                    ));
                }
                let prefix = format!("{}{} ", "    ".repeat(level), key);
                write_value(&mut out, &prefix, &value, level, max_depth, &mut stack)?;
            }
            WriteFrame::Array { items, idx, level } => {
                if *idx >= items.len() {
                    let level = *level;
                    stack.pop();
                    if level > 0 {
                        out.push_str(&"    ".repeat(level - 1));
                        out.push_str("]\n");
                    }
                    continue;
                }
                let value = items[*idx].clone();
                *idx += 1;
                let level = *level;
                let prefix = "    ".repeat(level);
                write_value(&mut out, &prefix, &value, level, max_depth, &mut stack)?;
            }
        }
    }
    Ok(out)
}

fn write_value(
    out: &mut String,
    prefix: &str,
    value: &Value,
    level: usize,
    max_depth: usize,
    stack: &mut Vec<WriteFrame>,
) -> Result<(), WriteError> {
    match value.kind_ref() {
        NodeKind::Null => {
            out.push_str(prefix);
            out.push_str("~\n");
        }
        NodeKind::Str(text) => {
            check_text(text, "string")?;
            out.push_str(prefix);
            out.push_str(&render_string(text, level)?);
            out.push('\n');
        }
        NodeKind::Map(_) => {
            let depth = level + 1;
            if depth > max_depth {
                return Err(write_error(
                    "RESOURCE_LIMIT_EXCEEDED",
                    &format!("nesting exceeds the limit of {}", max_depth),
                ));
            }
            out.push_str(prefix);
            out.push_str("{\n");
            stack.push(WriteFrame::Map {
                entries: value.entries(),
                idx: 0,
                level: depth,
            });
        }
        NodeKind::Array(_) => {
            let depth = level + 1;
            if depth > max_depth {
                return Err(write_error(
                    "RESOURCE_LIMIT_EXCEEDED",
                    &format!("nesting exceeds the limit of {}", max_depth),
                ));
            }
            out.push_str(prefix);
            out.push_str("[\n");
            stack.push(WriteFrame::Array {
                items: value.items(),
                idx: 0,
                level: depth,
            });
        }
    }
    Ok(())
}

/// Serializes a non-empty sequence of root maps to canonical UTF-8 bytes (§11.1).
pub fn write(documents: &[Value]) -> Result<Vec<u8>, WriteError> {
    Ok(write_text(documents)?.into_bytes())
}

/// Serializes a sequence of root maps to canonical bytes with an optional nesting limit.
pub fn write_with_options(
    documents: &[Value],
    max_depth: Option<usize>,
) -> Result<Vec<u8>, WriteError> {
    Ok(write_text_with_options(documents, max_depth)?.into_bytes())
}

/// Serializes one root map to canonical UTF-8 bytes.
pub fn write_one(tree: &Value) -> Result<Vec<u8>, WriteError> {
    Ok(write_one_text(tree)?.into_bytes())
}

/// Serializes one root map to canonical UTF-8 bytes with an optional nesting limit.
pub fn write_one_with_options(
    tree: &Value,
    max_depth: Option<usize>,
) -> Result<Vec<u8>, WriteError> {
    Ok(write_text_one_with_options(tree, max_depth)?.into_bytes())
}

#[allow(dead_code)]
fn _unused(_: &Doc) {}
