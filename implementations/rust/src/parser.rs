use crate::errors::ParseError;
use crate::path::Segment;
use crate::value::{Doc, NodeId, NodeKind, Value};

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
            let cp = span.get(i + 2..i + 6).and_then(hex4).ok_or_else(|| {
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
                    if let Some(lo) = span.get(i + 8..i + 12).and_then(hex4) {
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
                "control character in an escaped string",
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

/// Whether `b` is one of the six value introducers `= " ~ { [ <`.
fn is_introducer(b: u8) -> bool {
    matches!(b, b'=' | b'"' | b'~' | b'{' | b'[' | b'<')
}

fn read_key(
    raw: &str,
    start: usize,
    lineno: usize,
    doc: &Doc,
    top_node: NodeId,
) -> Result<(String, usize), ParseError> {
    // Keys are never quoted: the line is scanned to the first value introducer and the text
    // before it, with trailing horizontal whitespace removed, is the key. That introducer always
    // selects the value form.
    let intro = match raw.as_bytes()[start..]
        .iter()
        .position(|&b| is_introducer(b))
    {
        None => {
            return Err(parse_error(
                "MISSING_ENTRY_DELIMITER",
                lineno,
                start + 1,
                "entry has no value introducer",
            ))
        }
        Some(rel) => start + rel,
    };
    let raw_key = &raw[start..intro];
    let key = raw_key.trim_matches(|c| c == ' ' || c == '\t').to_string();
    let separated = raw_key
        .as_bytes()
        .last()
        .map(|&b| b == b' ' || b == b'\t')
        .unwrap_or(false);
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
            intro + 1,
            "a space or tab is required between the key and its value introducer",
        ));
    }
    Ok((key, intro))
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
    let (kind, node_kind) = if open_ch == b'{' {
        (CollectionKind::Map, NodeKind::Map(Vec::new()))
    } else {
        (CollectionKind::Array, NodeKind::Array(Vec::new()))
    };
    let column = at + 1;
    let i = first_non_ws(raw, at + 1);
    if i < n {
        return Err(parse_error(
            "TRAILING_TOKENS",
            lineno,
            i + 1,
            "unexpected text after the value",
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
    intro: usize,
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
            intro + 1,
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
    let id = doc.push_node(NodeKind::Str(out.join("\n")), opener_line, intro + 1, path);
    Ok((id, closer + 1))
}

/// Returns the byte index of the first unescaped `"` after `opening`. A backslash skips the byte
/// after it without validating the escape, so runs of backslashes pair off; neither `"` nor `\`
/// occurs inside a multibyte UTF-8 sequence.
fn closing_quote(bytes: &[u8], opening: usize) -> Option<usize> {
    let mut j = opening + 1;
    while j < bytes.len() {
        match bytes[j] {
            b'\\' => j += 2,
            b'"' => return Some(j),
            _ => j += 1,
        }
    }
    None
}

fn simple_result(node: NodeId, next_line: usize) -> ReadValueResult {
    ReadValueResult {
        node,
        next_line,
        frame: None,
    }
}

/// Classifies the value whose introducer is `raw[at]` (spec §9.2.2) and reads it.
fn read_value(
    doc: &mut Doc,
    raw: &str,
    at: usize,
    lineno: usize,
    path: Option<usize>,
    lines: &[&str],
    next_i: usize,
) -> Result<ReadValueResult, ParseError> {
    let n = raw.len();
    let bytes = raw.as_bytes();
    match bytes[at] {
        b'=' => {
            let after = at + 1;
            if first_non_ws(raw, after) >= n {
                let id = doc.push_node(NodeKind::Str(String::new()), lineno, after + 1, path);
                return Ok(simple_result(id, next_i));
            }
            if bytes[after] != b' ' && bytes[after] != b'\t' {
                return Err(parse_error(
                    "INVALID_VALUE",
                    lineno,
                    after + 1,
                    "literal text needs a space or tab after '='",
                ));
            }
            let vs = first_non_ws(raw, after);
            let end = trim_end_ws(raw, vs);
            let text = &raw[vs..end];
            for (offset, ch) in text.char_indices() {
                if is_control(ch) {
                    return Err(parse_error(
                        "INVALID_CHARACTER",
                        lineno,
                        vs + offset + 1,
                        "control character in literal text; use an escaped string",
                    ));
                }
            }
            let id = doc.push_node(NodeKind::Str(text.to_string()), lineno, vs + 1, path);
            Ok(simple_result(id, next_i))
        }
        b'"' => {
            let closing = closing_quote(bytes, at).ok_or_else(|| {
                parse_error(
                    "UNTERMINATED_STRING",
                    lineno,
                    at + 1,
                    "escaped string has no closing quote",
                )
            })?;
            let text = decode_escapes(&raw[at + 1..closing], lineno, at + 2)?;
            let i = first_non_ws(raw, closing + 1);
            if i < n {
                return Err(parse_error(
                    "TRAILING_TOKENS",
                    lineno,
                    i + 1,
                    "text after an escaped string",
                ));
            }
            let id = doc.push_node(NodeKind::Str(text), lineno, at + 1, path);
            Ok(simple_result(id, next_i))
        }
        b'~' => {
            only_ws(raw, at + 1, lineno)?;
            let id = doc.push_node(NodeKind::Null, lineno, at + 1, path);
            Ok(simple_result(id, next_i))
        }
        b'{' | b'[' => {
            let (id, frame) = read_collection(doc, raw, at, lineno, path)?;
            Ok(ReadValueResult {
                node: id,
                next_line: next_i,
                frame,
            })
        }
        b'<' => {
            if at + 1 >= n || (bytes[at + 1] != b' ' && bytes[at + 1] != b'\t') {
                return Err(parse_error(
                    "INVALID_VALUE",
                    lineno,
                    at + 2,
                    "a heredoc needs a space or tab between '<' and its delimiter",
                ));
            }
            let start = first_non_ws(raw, at + 1);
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
            let (id, next) = read_heredoc(doc, lines, next_i, lineno, at, delimiter, path)?;
            Ok(simple_result(id, next))
        }
        _ => Err(parse_error(
            "INVALID_VALUE",
            lineno,
            at + 1,
            "a value starts with '=', '\"', '~', '{', '[', or '<'",
        )),
    }
}

/// Parses a Riffle stream from raw bytes into a non-empty list of root maps.
pub fn parse(data: &[u8]) -> Result<Vec<Value>, ParseError> {
    let text = decode_document(data)?;
    parse_text(&text, crate::value::MAX_DEPTH)
}

/// Parses a Riffle stream with a nesting limit applied to each document.
///
/// `None` means the portable limit of 256 (LANGUAGE_SPEC §12). A host may only lower the limit:
/// `Some(n)` with `n > 256` is [`RiffleError::Configuration`](crate::errors::RiffleError).
pub fn parse_with_options(
    data: &[u8],
    max_depth: Option<usize>,
) -> Result<Vec<Value>, crate::errors::RiffleError> {
    let limit = crate::value::resolve_max_depth(max_depth)
        .map_err(crate::errors::RiffleError::Configuration)?;
    let text = decode_document(data)?;
    Ok(parse_text(&text, limit)?)
}

/// Parses a Riffle stream from text (which must be valid UTF-8).
pub fn parse_str(text: &str) -> Result<Vec<Value>, ParseError> {
    parse(text.as_bytes())
}

/// Parses a stream and returns its only document; fails unless there is exactly one.
pub fn parse_one(data: &[u8]) -> Result<Value, crate::errors::RiffleError> {
    parse_one_with_options(data, None)
}

/// Parses a stream with an optional nesting limit and returns its only document.
pub fn parse_one_with_options(
    data: &[u8],
    max_depth: Option<usize>,
) -> Result<Value, crate::errors::RiffleError> {
    let mut documents = parse_with_options(data, max_depth)?;
    if documents.len() != 1 {
        return Err(crate::errors::RiffleError::DocumentCount(
            crate::errors::DocumentCountError {
                actual: documents.len(),
                expected: 1,
            },
        ));
    }
    Ok(documents.remove(0))
}

/// Parses a stream from text and returns its only document.
pub fn parse_one_str(text: &str) -> Result<Value, crate::errors::RiffleError> {
    parse_one(text.as_bytes())
}

fn parse_text(text: &str, max_depth: usize) -> Result<Vec<Value>, ParseError> {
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
    let mut root = doc.push_node(NodeKind::Map(Vec::new()), 1, 1, None);
    let mut stack: Vec<Frame> = vec![Frame {
        kind: CollectionKind::Map,
        node: root,
        line: 1,
    }];
    let mut document_roots: Vec<NodeId> = Vec::new();
    let mut explicit_document = false;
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
        if raw.trim_matches(|c| c == ' ' || c == '\t') == "---" {
            if stack.len() != 1 {
                return Err(parse_error(
                    "UNEXPECTED_SEPARATOR",
                    lineno,
                    col0,
                    "a document separator cannot appear inside a collection",
                ));
            }
            let has_entries = match &doc.nodes[root].kind {
                NodeKind::Map(entries) => !entries.is_empty(),
                _ => false,
            };
            if explicit_document || has_entries {
                document_roots.push(root);
            }
            root = doc.push_node(NodeKind::Map(Vec::new()), lineno, 1, None);
            stack = vec![Frame {
                kind: CollectionKind::Map,
                node: root,
                line: lineno,
            }];
            explicit_document = true;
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
            let (key, intro) = read_key(raw, lead, lineno, &doc, top_node)?;
            let path = Some(doc.add_path(parent_path, Segment::Key(key.clone())));
            let result = read_value(&mut doc, raw, intro, lineno, path, &lines, i)?;
            i = result.next_line;
            match &mut doc.nodes[top_node].kind {
                NodeKind::Map(entries) => entries.push((key, result.node)),
                _ => unreachable!(),
            }
            result
        } else {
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
            if stack.len() > max_depth {
                let col = doc.nodes[value_result.node].column.max(1);
                return Err(parse_error(
                    "RESOURCE_LIMIT_EXCEEDED",
                    lineno,
                    col,
                    &format!("nesting exceeds the limit of {}", max_depth),
                ));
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
    document_roots.push(root);
    let shared = std::sync::Arc::new(doc);
    Ok(document_roots
        .into_iter()
        .map(|id| Value {
            doc: std::sync::Arc::clone(&shared),
            id,
        })
        .collect())
}
