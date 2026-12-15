use crate::errors::ParseError;
use crate::path::Segment;
use crate::value::{Doc, NodeId, NodeKind, Value};
use std::sync::Arc;

fn parse_error(category: &str, line: usize, column: usize, reason: &str) -> ParseError {
    ParseError {
        category: category.to_string(),
        line,
        column,
        reason: reason.to_string(),
    }
}

fn is_control(ch: char) -> bool {
    (ch as u32) < 0x20 || (ch as u32) == 0x7F
}

fn line_and_column(text: &str, byte_index: usize) -> (usize, usize) {
    let prefix = &text[..byte_index];
    let line = prefix.bytes().filter(|&b| b == b'\n').count() + 1;
    let start = prefix.rfind('\n').map(|i| i + 1).unwrap_or(0);
    let column = prefix[start..].chars().count() + 1;
    (line, column)
}

fn first_non_ws(line: &str, start: usize) -> usize {
    let bytes = line.as_bytes();
    let mut i = start;
    while i < bytes.len() && (bytes[i] == b' ' || bytes[i] == b'\t') {
        i += 1;
    }
    i
}

fn trim_end_ws(line: &str, start: usize) -> usize {
    let bytes = line.as_bytes();
    let mut end = bytes.len();
    while end > start && (bytes[end - 1] == b' ' || bytes[end - 1] == b'\t') {
        end -= 1;
    }
    end
}

fn decode_document(data: &[u8]) -> Result<String, ParseError> {
    // Pass 1: INVALID_UTF8.
    let text = match std::str::from_utf8(data) {
        Ok(s) => s.to_string(),
        Err(e) => {
            let valid = e.valid_up_to();
            let line = data[..valid].iter().filter(|&&b| b == b'\n').count() + 1;
            return Err(parse_error("INVALID_UTF8", line, 1, "malformed UTF-8"));
        }
    };
    // Pass 2: INVALID_LINE_ENDING.
    let bytes = text.as_bytes();
    for i in 0..bytes.len() {
        if bytes[i] == b'\r' && (i + 1 >= bytes.len() || bytes[i + 1] != b'\n') {
            let (line, column) = line_and_column(&text, i);
            return Err(parse_error(
                "INVALID_LINE_ENDING",
                line,
                column,
                "carriage return without line feed",
            ));
        }
    }
    // Pass 3: INVALID_CHARACTER, a U+FEFF that is not the first character.
    let mut bom_index: Option<usize> = None;
    for (idx, ch) in text.char_indices() {
        if ch == '\u{FEFF}' && idx != 0 {
            bom_index = Some(idx);
            break;
        }
    }
    if let Some(idx) = bom_index {
        let (line, column) = line_and_column(&text, idx);
        return Err(parse_error(
            "INVALID_CHARACTER",
            line,
            column,
            "byte-order mark inside the document",
        ));
    }
    if text.starts_with('\u{FEFF}') {
        Ok(text['\u{FEFF}'.len_utf8()..].to_string())
    } else {
        Ok(text)
    }
}

fn decode_escapes(span: &str, lineno: usize, column: usize) -> Result<String, ParseError> {
    let bytes = span.as_bytes();
    let mut out = String::new();
    let mut i = 0usize;
    while i < bytes.len() {
        if bytes[i] == b'\\' {
            if i + 1 >= bytes.len() {
                return Err(parse_error(
                    "INVALID_ESCAPE",
                    lineno,
                    column + i,
                    "backslash with nothing to escape",
                ));
            }
            let esc = bytes[i + 1];
            let simple = match esc {
                b'"' => Some('"'),
                b'\\' => Some('\\'),
                b'n' => Some('\n'),
                b'r' => Some('\r'),
                b't' => Some('\t'),
                b'b' => Some('\u{0008}'),
                b'f' => Some('\u{000C}'),
                _ => None,
            };
            if let Some(ch) = simple {
                out.push(ch);
                i += 2;
                continue;
            }
            if esc != b'u' {
                return Err(parse_error(
                    "INVALID_ESCAPE",
                    lineno,
                    column + i,
                    "unsupported escape",
                ));
            }
            if i + 6 > bytes.len() {
                return Err(parse_error(
                    "INVALID_ESCAPE",
                    lineno,
                    column + i,
                    "malformed \\u escape",
                ));
            }
            let hex4 = |s: &str| -> Option<u32> {
                if s.len() != 4 || !s.bytes().all(|b| b.is_ascii_hexdigit()) {
                    None
                } else {
                    u32::from_str_radix(s, 16).ok()
                }
            };
            let cp = hex4(&span[i + 2..i + 6]).ok_or_else(|| {
                parse_error("INVALID_ESCAPE", lineno, column + i, "malformed \\u escape")
            })?;
            if cp == 0 {
                return Err(parse_error(
                    "INVALID_ESCAPE",
                    lineno,
                    column + i,
                    "\\u0000 is not allowed",
                ));
            }
            if (0xD800..=0xDBFF).contains(&cp) {
                let mut combined: Option<char> = None;
                if i + 12 <= bytes.len() && bytes[i + 6] == b'\\' && bytes[i + 7] == b'u' {
                    if let Some(lo) = hex4(&span[i + 8..i + 12]) {
                        if (0xDC00..=0xDFFF).contains(&lo) {
                            let scalar = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                            combined = char::from_u32(scalar);
                        }
                    }
                }
                match combined {
                    Some(ch) => {
                        out.push(ch);
                        i += 12;
                        continue;
                    }
                    None => {
                        return Err(parse_error(
                            "INVALID_ESCAPE",
                            lineno,
                            column + i,
                            "isolated surrogate escape",
                        ))
                    }
                }
            }
            if (0xDC00..=0xDFFF).contains(&cp) {
                return Err(parse_error(
                    "INVALID_ESCAPE",
                    lineno,
                    column + i,
                    "isolated surrogate escape",
                ));
            }
            match char::from_u32(cp) {
                Some(ch) => out.push(ch),
                None => {
                    return Err(parse_error(
                        "INVALID_ESCAPE",
                        lineno,
                        column + i,
                        "malformed \\u escape",
                    ))
                }
            }
            i += 6;
            continue;
        }
        let ch = span[i..].chars().next().unwrap();
        if is_control(ch) || ch == '\u{FEFF}' {
            return Err(parse_error(
                "INVALID_CHARACTER",
                lineno,
                column + i,
                "control character in a quoted string",
            ));
        }
        out.push(ch);
        i += ch.len_utf8();
    }
    Ok(out)
}

fn only_ws(raw: &str, start: usize, lineno: usize) -> Result<(), ParseError> {
    let i = first_non_ws(raw, start);
    if i < raw.len() {
        return Err(parse_error(
            "TRAILING_TOKENS",
            lineno,
            i + 1,
            "unexpected text after the value",
        ));
    }
    Ok(())
}

fn is_valid_key(text: &str) -> bool {
    crate::value::is_valid_key(text)
}

fn read_key(
    raw: &str,
    start: usize,
    lineno: usize,
    doc: &Doc,
    top_node: NodeId,
) -> Result<(String, usize), ParseError> {
    let bytes = raw.as_bytes();
    let n = bytes.len();
    let key: String;
    let equals: usize;
    let separated: bool;
    if bytes[start] == b'"' {
        let end = trim_end_ws(raw, start);
        let mut j = start + 1;
        let mut found = false;
        while j < end {
            let b = bytes[j];
            if b == b'"' {
                found = true;
                break;
            }
            if b == b'\\' {
                if j + 1 >= end {
                    return Err(parse_error(
                        "INVALID_ESCAPE",
                        lineno,
                        j + 1,
                        "backslash with nothing to escape",
                    ));
                }
                j += 1;
            }
            j += 1;
        }
        if !found {
            return Err(parse_error(
                "UNTERMINATED_STRING",
                lineno,
                start + 1,
                "quoted key has no closing quote",
            ));
        }
        key = decode_escapes(&raw[start + 1..j], lineno, start + 2)?;
        let pos = first_non_ws(raw, j + 1);
        if pos >= n || bytes[pos] != b'=' {
            let col = pos.min(n);
            return Err(parse_error(
                "MISSING_ENTRY_DELIMITER",
                lineno,
                col + 1,
                "expected '=' after the key",
            ));
        }
        equals = pos;
        separated = pos > j + 1;
    } else {
        match raw[start..].find('=') {
            None => {
                return Err(parse_error(
                    "MISSING_ENTRY_DELIMITER",
                    lineno,
                    start + 1,
                    "entry has no '=' introducer",
                ))
            }
            Some(rel) => equals = start + rel,
        }
        let raw_key = &raw[start..equals];
        key = raw_key.trim_matches(|c| c == ' ' || c == '\t').to_string();
        separated = raw_key
            .as_bytes()
            .last()
            .map(|&b| b == b' ' || b == b'\t')
            .unwrap_or(false);
    }
    if !is_valid_key(&key) {
        return Err(parse_error(
            "INVALID_KEY",
            lineno,
            start + 1,
            "key is outside the key alphabet",
        ));
    }
    if let NodeKind::Map(entries) = &doc.nodes[top_node].kind {
        if entries.iter().any(|(k, _)| k == &key) {
            return Err(parse_error(
                "DUPLICATE_KEY",
                lineno,
                start + 1,
                "duplicate key",
            ));
        }
    }
    if !separated {
        return Err(parse_error(
            "MISSING_ENTRY_DELIMITER",
            lineno,
            equals + 1,
            "a space or tab is required between the key and '='",
        ));
    }
    Ok((key, equals))
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum CollectionKind {
    Map,
    Array,
}

struct Frame {
    kind: CollectionKind,
    node: NodeId,
    line: usize,
}

struct ReadValueResult {
    node: NodeId,
    next_line: usize,
    frame: Option<Frame>,
}

fn read_collection(
    doc: &mut Doc,
    raw: &str,
    at: usize,
    lineno: usize,
    path: Option<usize>,
) -> Result<(NodeId, Option<Frame>), ParseError> {
    let n = raw.len();
    let bytes = raw.as_bytes();
    let open_ch = bytes[at];
    let (close_ch, kind, node_kind) = if open_ch == b'{' {
        (b'}', CollectionKind::Map, NodeKind::Map(Vec::new()))
    } else {
        (b']', CollectionKind::Array, NodeKind::Array(Vec::new()))
    };
    let column = at + 1;
    if at + 1 < n && bytes[at + 1] == close_ch {
        let i = first_non_ws(raw, at + 2);
        if i < n {
            return Err(parse_error(
                "TRAILING_TOKENS",
                lineno,
                i + 1,
                "unexpected text after the value",
            ));
        }
        let id = doc.push_node(node_kind, lineno, column, path);
        return Ok((id, None));
    }
    let i = first_non_ws(raw, at + 1);
    if i < n {
        return Err(parse_error(
            "UNSUPPORTED_INLINE_COLLECTION",
            lineno,
            i + 1,
            "an inline collection is not supported; write it in block form",
        ));
    }
    let id = doc.push_node(node_kind, lineno, column, path);
    Ok((
        id,
        Some(Frame {
            kind,
            node: id,
            line: lineno,
        }),
    ))
}

fn is_delimiter_start(b: u8) -> bool {
    b.is_ascii_alphabetic() || b == b'_'
}
fn is_delimiter_char(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

fn read_heredoc(
    doc: &mut Doc,
    lines: &[&str],
    start: usize,
    opener_line: usize,
    eq: usize,
    delimiter: &str,
    path: Option<usize>,
) -> Result<(NodeId, usize), ParseError> {
    let mut closer = start;
    while closer < lines.len() && lines[closer].trim_matches(|c| c == ' ' || c == '\t') != delimiter
    {
        closer += 1;
    }
    if closer >= lines.len() {
        return Err(parse_error(
            "UNTERMINATED_STRING",
            opener_line,
            eq + 1,
            "heredoc has no closing delimiter",
        ));
    }
    let closer_raw = lines[closer];
    let indent_len = closer_raw
        .bytes()
        .take_while(|&b| b == b' ' || b == b'\t')
        .count();
    let indent = &closer_raw[..indent_len];
    let mut out: Vec<String> = Vec::with_capacity(closer - start);
    for (k, &line) in lines.iter().enumerate().take(closer).skip(start) {
        let lineno = k + 1;
        for (offset, ch) in line.char_indices() {
            if (is_control(ch) && ch != '\t') || ch == '\u{FEFF}' {
                return Err(parse_error(
                    "INVALID_CHARACTER",
                    lineno,
                    offset + 1,
                    "control character in a heredoc",
                ));
            }
        }
        let trimmed = line.trim_matches(|c| c == ' ' || c == '\t');
        if line.is_empty() || (trimmed.is_empty() && line.len() < indent_len) {
            out.push(String::new());
        } else if line.starts_with(indent) {
            out.push(line[indent_len..].to_string());
        } else {
            let mut column = 0usize;
            let lb = line.as_bytes();
            let ib = indent.as_bytes();
            while column < lb.len() && column < ib.len() && lb[column] == ib[column] {
                column += 1;
            }
            return Err(parse_error(
                "INVALID_INDENTATION",
                lineno,
                column + 1,
                "heredoc line does not start with the closer's indentation",
            ));
        }
    }
    let id = doc.push_node(NodeKind::Str(out.join("\n")), opener_line, eq + 1, path);
    Ok((id, closer + 1))
}

fn read_value(
    doc: &mut Doc,
    raw: &str,
    eq: usize,
    lineno: usize,
    path: Option<usize>,
    lines: &[&str],
    next_i: usize,
) -> Result<ReadValueResult, ParseError> {
    let n = raw.len();
    let bytes = raw.as_bytes();
    let from_i = eq + 1;
    if from_i >= n || first_non_ws(raw, from_i) >= n {
        let id = doc.push_node(NodeKind::Str(String::new()), lineno, from_i + 1, path);
        return Ok(ReadValueResult {
            node: id,
            next_line: next_i,
            frame: None,
        });
    }
    let first = bytes[from_i];
    if first == b'~' {
        only_ws(raw, from_i + 1, lineno)?;
        let id = doc.push_node(NodeKind::Null, lineno, eq + 1, path);
        return Ok(ReadValueResult {
            node: id,
            next_line: next_i,
            frame: None,
        });
    }
    if first == b'<' {
        if from_i + 1 >= n || bytes[from_i + 1] != b'<' {
            return Err(parse_error(
                "INVALID_VALUE",
                lineno,
                from_i + 1,
                "a string starting with '<' needs a space after '='",
            ));
        }
        let start = first_non_ws(raw, from_i + 2);
        if start >= n {
            return Err(parse_error(
                "INVALID_VALUE",
                lineno,
                start + 1,
                "a heredoc needs a delimiter matching [A-Za-z_][A-Za-z0-9_]*",
            ));
        }
        if !is_delimiter_start(bytes[start]) {
            return Err(parse_error(
                "INVALID_VALUE",
                lineno,
                start + 1,
                "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*",
            ));
        }
        let mut end = start + 1;
        while end < n && is_delimiter_char(bytes[end]) {
            end += 1;
        }
        if end < n && bytes[end] != b' ' && bytes[end] != b'\t' {
            return Err(parse_error(
                "INVALID_VALUE",
                lineno,
                end + 1,
                "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*",
            ));
        }
        let delimiter = &raw[start..end];
        let trailing = first_non_ws(raw, end);
        if trailing < n {
            return Err(parse_error(
                "TRAILING_TOKENS",
                lineno,
                trailing + 1,
                "unexpected text after the heredoc delimiter",
            ));
        }
        let (id, next) = read_heredoc(doc, lines, next_i, lineno, eq, delimiter, path)?;
        return Ok(ReadValueResult {
            node: id,
            next_line: next,
            frame: None,
        });
    }
    if first == b'{' || first == b'[' {
        let (id, frame) = read_collection(doc, raw, from_i, lineno, path)?;
        return Ok(ReadValueResult {
            node: id,
            next_line: next_i,
            frame,
        });
    }
    if first == b' ' || first == b'\t' {
        let vs = first_non_ws(raw, from_i);
        if bytes[vs] == b'"' {
            let closing = raw.rfind('"').unwrap();
            if closing <= vs {
                return Err(parse_error(
                    "UNTERMINATED_STRING",
                    lineno,
                    vs + 1,
                    "quoted value has no closing quote",
                ));
            }
            let text = decode_escapes(&raw[vs + 1..closing], lineno, vs + 2)?;
            let i = first_non_ws(raw, closing + 1);
            if i < n {
                return Err(parse_error(
                    "TRAILING_TOKENS",
                    lineno,
                    i + 1,
                    "text after a quoted value",
                ));
            }
            let id = doc.push_node(NodeKind::Str(text), lineno, vs + 1, path);
            return Ok(ReadValueResult {
                node: id,
                next_line: next_i,
                frame: None,
            });
        }
        let end = trim_end_ws(raw, vs);
        let text = &raw[vs..end];
        for (offset, ch) in text.char_indices() {
            if is_control(ch) {
                return Err(parse_error(
                    "INVALID_CHARACTER",
                    lineno,
                    vs + offset + 1,
                    "control character in a bare string; quote it",
                ));
            }
        }
        let id = doc.push_node(NodeKind::Str(text.to_string()), lineno, vs + 1, path);
        return Ok(ReadValueResult {
            node: id,
            next_line: next_i,
            frame: None,
        });
    }
    Err(parse_error(
        "INVALID_VALUE",
        lineno,
        from_i + 1,
        "a value operator must be '= ', '=~', '=<<', '={', or '=['; a string needs a space after '='",
    ))
}

/// Parses a Riffle document from raw bytes into a root map.
pub fn parse(data: &[u8]) -> Result<Value, ParseError> {
    parse_with_options(data, None)
}

/// Parses a Riffle document with an optional host nesting limit.
pub fn parse_with_options(data: &[u8], max_depth: Option<usize>) -> Result<Value, ParseError> {
    let text = decode_document(data)?;
    parse_text(&text, max_depth)
}

/// Parses a Riffle document from text (which must be valid UTF-8).
pub fn parse_str(text: &str) -> Result<Value, ParseError> {
    parse(text.as_bytes())
}

fn parse_text(text: &str, max_depth: Option<usize>) -> Result<Value, ParseError> {
    let mut lines: Vec<&str> = if text.is_empty() {
        Vec::new()
    } else {
        text.split('\n').collect()
    };
    if !lines.is_empty() && lines.last() == Some(&"") && text.ends_with('\n') {
        lines.pop();
    }
    let lines: Vec<&str> = lines
        .into_iter()
        .map(|l| l.strip_suffix('\r').unwrap_or(l))
        .collect();
    let mut doc = Doc::default();
    let root = doc.push_node(NodeKind::Map(Vec::new()), 1, 1, None);
    let mut stack: Vec<Frame> = vec![Frame {
        kind: CollectionKind::Map,
        node: root,
        line: 1,
    }];
    let nlines = lines.len();
    let mut i = 0usize;
    let mut comment_depth = 0usize;
    let mut comment_line = 0usize;
    while i < nlines {
        let raw = lines[i];
        let lineno = i + 1;
        let bytes = raw.as_bytes();
        let lead = bytes
            .iter()
            .take_while(|&&b| b == b' ' || b == b'\t')
            .count();
        let col0 = lead + 1;
        i += 1;
        if comment_depth > 0 {
            let content = raw.trim_matches(|c| c == ' ' || c == '\t');
            if content.starts_with("/#") {
                comment_depth += 1;
            } else if content == "#/" {
                comment_depth -= 1;
            }
            continue;
        }
        if lead >= raw.len() || bytes[lead] == b'#' {
            continue;
        }
        if raw[lead..].starts_with("/#") {
            comment_depth = 1;
            comment_line = lineno;
            continue;
        }
        let top_kind = stack.last().unwrap().kind;
        let top_node = stack.last().unwrap().node;
        let first = bytes[lead];
        if first == b'}' || first == b']' {
            if stack.len() == 1 {
                return Err(parse_error(
                    "UNEXPECTED_CLOSER",
                    lineno,
                    col0,
                    "closing delimiter with no open collection",
                ));
            }
            if (first == b'}') != (top_kind == CollectionKind::Map) {
                return Err(parse_error(
                    "MISMATCHED_CLOSER",
                    lineno,
                    col0,
                    "closing delimiter does not match the open collection",
                ));
            }
            let trailing = first_non_ws(raw, lead + 1);
            if trailing < raw.len() {
                return Err(parse_error(
                    "TRAILING_TOKENS",
                    lineno,
                    trailing + 1,
                    "text after a closing delimiter",
                ));
            }
            stack.pop();
            continue;
        }
        let parent_path = doc.nodes[top_node].path;
        let value_result = if top_kind == CollectionKind::Map {
            let (key, eq) = read_key(raw, lead, lineno, &doc, top_node)?;
            let path = Some(doc.add_path(parent_path, Segment::Key(key.clone())));
            let result = read_value(&mut doc, raw, eq, lineno, path, &lines, i)?;
            i = result.next_line;
            match &mut doc.nodes[top_node].kind {
                NodeKind::Map(entries) => entries.push((key, result.node)),
                _ => unreachable!(),
            }
            result
        } else {
            if first != b'=' {
                return Err(parse_error(
                    "INVALID_VALUE",
                    lineno,
                    col0,
                    "an array element must start with '='",
                ));
            }
            let index = match &doc.nodes[top_node].kind {
                NodeKind::Array(items) => items.len(),
                _ => 0,
            };
            let path = Some(doc.add_path(parent_path, Segment::Index(index)));
            let result = read_value(&mut doc, raw, lead, lineno, path, &lines, i)?;
            i = result.next_line;
            match &mut doc.nodes[top_node].kind {
                NodeKind::Array(items) => items.push(result.node),
                _ => unreachable!(),
            }
            result
        };
        if let Some(child) = value_result.frame {
            if let Some(limit) = max_depth {
                if stack.len() > limit {
                    let col = doc.nodes[value_result.node].column.max(1);
                    return Err(parse_error(
                        "RESOURCE_LIMIT_EXCEEDED",
                        lineno,
                        col,
                        &format!("nesting exceeds the limit of {}", limit),
                    ));
                }
            }
            stack.push(child);
        }
    }
    if comment_depth > 0 {
        return Err(parse_error(
            "UNCLOSED_COMMENT",
            comment_line,
            1,
            "block comment is not closed",
        ));
    }
    if stack.len() > 1 {
        let inner = stack.last().unwrap();
        let col = doc.nodes[inner.node].column.max(1);
        return Err(parse_error(
            "UNCLOSED_COLLECTION",
            inner.line,
            col,
            "collection is not closed",
        ));
    }
    let id = stack[0].node;
    Ok(Value {
        doc: Arc::new(doc),
        id,
    })
}
