//! Riffle parser (LANGUAGE_SPEC §4-§10).
const std = @import("std");
const diag = @import("diagnostics.zig");
const model = @import("model.zig");
const utf8 = @import("utf8.zig");

pub const ParseResult = union(enum) {
    success: []model.Value,
    failure: diag.Diagnostic,
};

const InternalError = error{ ParseFailure, OutOfMemory };

const Ctx = struct {
    allocator: std.mem.Allocator,
    diagnostic: diag.Diagnostic = .{ .category = "" },

    fn fail(self: *Ctx, category: []const u8, line: ?u32, column: ?u32, reason: []const u8) InternalError {
        self.diagnostic = .{ .category = category, .line = line, .column = column, .reason = reason };
        return error.ParseFailure;
    }
};

fn isHws(b: u8) bool {
    return b == ' ' or b == '\t';
}

fn isControl(b: u8) bool {
    return b < 0x20 or b == 0x7F;
}

fn firstNonWs(raw: []const u8, start_in: usize) usize {
    var start = start_in;
    while (start < raw.len and isHws(raw[start])) start += 1;
    return start;
}

fn trimEnd(raw: []const u8, start: usize) usize {
    var end = raw.len;
    while (end > start and isHws(raw[end - 1])) end -= 1;
    return end;
}

fn trimHws(text: []const u8) []const u8 {
    var start: usize = 0;
    var end = text.len;
    while (start < end and isHws(text[start])) start += 1;
    while (end > start and isHws(text[end - 1])) end -= 1;
    return text[start..end];
}

fn lineOf(text: []const u8, index: usize) u32 {
    var line: u32 = 1;
    for (text[0..@min(index, text.len)]) |b| {
        if (b == '\n') line += 1;
    }
    return line;
}

fn columnOf(text: []const u8, index: usize) u32 {
    const bounded = @min(index, text.len);
    var last_nl: usize = 0;
    var i: usize = 0;
    while (i < bounded) : (i += 1) {
        if (text[i] == '\n') last_nl = i + 1;
    }
    return @intCast(bounded - last_nl + 1);
}

fn decodeDocument(ctx: *Ctx, data: []const u8) InternalError![]const u8 {
    // Pass 1: strict UTF-8.
    var bad: usize = 0;
    if (!utf8.validate(data, &bad)) {
        return ctx.fail("INVALID_UTF8", lineOf(data, bad), columnOf(data, bad), "malformed UTF-8");
    }
    // Pass 2: CR not immediately followed by LF.
    var i: usize = 0;
    while (i < data.len) : (i += 1) {
        if (data[i] == '\r') {
            if (i + 1 >= data.len or data[i + 1] != '\n') {
                return ctx.fail("INVALID_LINE_ENDING", lineOf(data, i), columnOf(data, i), "carriage return without line feed");
            }
        }
    }
    // Pass 3: BOM not at the first character.
    const search_from: usize = if (std.mem.startsWith(u8, data, utf8.BOM)) utf8.BOM.len else 0;
    if (std.mem.indexOfPos(u8, data, search_from, utf8.BOM)) |bom_pos| {
        return ctx.fail("INVALID_CHARACTER", lineOf(data, bom_pos), columnOf(data, bom_pos), "byte-order mark inside the document");
    }
    if (std.mem.startsWith(u8, data, utf8.BOM)) return data[utf8.BOM.len..];
    return data;
}

fn splitLines(allocator: std.mem.Allocator, text: []const u8) !std.ArrayList([]const u8) {
    var lines: std.ArrayList([]const u8) = .empty;
    if (text.len == 0) return lines;
    var start: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\n') {
            try lines.append(allocator, text[start..i]);
            start = i + 1;
        }
    }
    if (start < text.len) try lines.append(allocator, text[start..]);
    for (lines.items, 0..) |line, idx| {
        if (line.len > 0 and line[line.len - 1] == '\r') {
            lines.items[idx] = line[0 .. line.len - 1];
        }
    }
    return lines;
}

fn onlyWs(ctx: *Ctx, raw: []const u8, start: usize, lineno: u32) InternalError!void {
    const i = firstNonWs(raw, start);
    if (i < raw.len) {
        return ctx.fail("TRAILING_TOKENS", lineno, @intCast(i + 1), "unexpected text after the value");
    }
}

const KeyRead = struct { key: []const u8, intro: usize };

fn isIntroducer(b: u8) bool {
    return b == '=' or b == '~' or b == '{' or b == '[' or b == '<';
}

fn readKey(ctx: *Ctx, raw: []const u8, start: usize, lineno: u32, top: *const model.Value) InternalError!KeyRead {
    var intro = start;
    while (intro < raw.len and !isIntroducer(raw[intro])) intro += 1;
    if (intro >= raw.len) {
        return ctx.fail("MISSING_ENTRY_DELIMITER", lineno, @intCast(start + 1), "entry has no value introducer");
    }
    const raw_key = raw[start..intro];
    const key = trimHws(raw_key);
    const separated = raw_key.len > 0 and isHws(raw_key[raw_key.len - 1]);
    if (!model.isValidKey(key)) {
        return ctx.fail("INVALID_KEY", lineno, @intCast(start + 1), "key is outside the key alphabet");
    }
    if (model.mapHas(&top.data.map, key)) {
        return ctx.fail("DUPLICATE_KEY", lineno, @intCast(start + 1), "duplicate key");
    }
    if (!separated) {
        return ctx.fail("MISSING_ENTRY_DELIMITER", lineno, @intCast(intro + 1), "a space or tab is required between the key and its value introducer");
    }
    return .{ .key = key, .intro = intro };
}

fn readHeredoc(ctx: *Ctx, lines: []const []const u8, start: usize, opener_line: u32, intro_col: u32, delimiter: []const u8) InternalError!struct { value: model.Value, next_line: usize } {
    var closer = start;
    while (closer < lines.len and !std.mem.eql(u8, trimHws(lines[closer]), delimiter)) closer += 1;
    if (closer >= lines.len) {
        return ctx.fail("UNTERMINATED_STRING", opener_line, intro_col, "heredoc has no closing delimiter");
    }
    const closer_raw = lines[closer];
    var indent_len: usize = 0;
    while (indent_len < closer_raw.len and isHws(closer_raw[indent_len])) indent_len += 1;
    const indent = closer_raw[0..indent_len];

    var out: std.ArrayList(u8) = .empty;
    var k = start;
    while (k < closer) : (k += 1) {
        const line = lines[k];
        const lineno: u32 = @intCast(k + 1);
        for (line, 0..) |b, idx| {
            if ((isControl(b) and b != '\t') or b == 0x7F) {
                return ctx.fail("INVALID_CHARACTER", lineno, @intCast(idx + 1), "control character in a heredoc");
            }
        }
        var content: []const u8 = line;
        if (line.len == 0 or (trimHws(line).len == 0 and line.len < indent_len)) {
            content = "";
        } else if (std.mem.startsWith(u8, line, indent)) {
            content = line[indent_len..];
        } else {
            var column: usize = 0;
            while (column < line.len and column < indent.len and line[column] == indent[column]) column += 1;
            return ctx.fail("INVALID_INDENTATION", lineno, @intCast(column + 1), "heredoc line does not start with the closer's indentation");
        }
        if (k > start) try out.append(ctx.allocator, '\n');
        try out.appendSlice(ctx.allocator, content);
    }
    const text = try out.toOwnedSlice(ctx.allocator);
    return .{ .value = model.Value.str(text, opener_line, intro_col), .next_line = closer + 1 };
}

const ReadValue = struct {
    value: model.Value,
    next_line: usize,
    is_collection: bool,
};

fn readValue(ctx: *Ctx, raw: []const u8, at: usize, lineno: u32, lines: []const []const u8, next_i: usize) InternalError!ReadValue {
    const first = raw[at];
    switch (first) {
        '=' => {
            const after = at + 1;
            if (firstNonWs(raw, after) >= raw.len) {
                return .{ .value = model.Value.str("", lineno, @intCast(after + 1)), .next_line = next_i, .is_collection = false };
            }
            if (after >= raw.len or !isHws(raw[after])) {
                return ctx.fail("INVALID_VALUE", lineno, @intCast(after + 1), "single-line text needs a space or tab after '='");
            }
            var start = firstNonWs(raw, after);
            var end = trimEnd(raw, start);
            const location: u32 = @intCast(start + 1);
            if (end - start >= 2 and raw[start] == '"' and raw[end - 1] == '"') {
                start += 1;
                end -= 1;
            }
            for (raw[start..end], start..) |b, idx| {
                if ((isControl(b) and b != '\t') or b == 0x7F) {
                    return ctx.fail("INVALID_CHARACTER", lineno, @intCast(idx + 1), "control character in single-line text");
                }
            }
            return .{ .value = model.Value.str(raw[start..end], lineno, location), .next_line = next_i, .is_collection = false };
        },
        '~' => {
            try onlyWs(ctx, raw, at + 1, lineno);
            return .{ .value = model.Value.nullValue(lineno, @intCast(at + 1)), .next_line = next_i, .is_collection = false };
        },
        '{', '[' => {
            const i = firstNonWs(raw, at + 1);
            if (i < raw.len) {
                return ctx.fail("TRAILING_TOKENS", lineno, @intCast(i + 1), "unexpected text after the value");
            }
            const v = if (first == '{')
                model.Value.emptyMap(lineno, @intCast(at + 1))
            else
                model.Value.emptyArray(lineno, @intCast(at + 1));
            return .{ .value = v, .next_line = next_i, .is_collection = true };
        },
        '<' => {
            if (at + 1 >= raw.len or !isHws(raw[at + 1])) {
                return ctx.fail("INVALID_VALUE", lineno, @intCast(at + 2), "a heredoc needs a space or tab between '<' and its delimiter");
            }
            const start = firstNonWs(raw, at + 1);
            if (start >= raw.len) {
                return ctx.fail("INVALID_VALUE", lineno, @intCast(start + 1), "a heredoc needs a delimiter matching [A-Za-z_][A-Za-z0-9_]*");
            }
            const b = raw[start];
            if (!((b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z') or b == '_')) {
                return ctx.fail("INVALID_VALUE", lineno, @intCast(start + 1), "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*");
            }
            var end = start + 1;
            while (end < raw.len) : (end += 1) {
                const c = raw[end];
                if (!((c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '_')) break;
            }
            if (end < raw.len and !isHws(raw[end])) {
                return ctx.fail("INVALID_VALUE", lineno, @intCast(end + 1), "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*");
            }
            const delimiter = raw[start..end];
            const trailing = firstNonWs(raw, end);
            if (trailing < raw.len) {
                return ctx.fail("TRAILING_TOKENS", lineno, @intCast(trailing + 1), "unexpected text after the heredoc delimiter");
            }
            const h = try readHeredoc(ctx, lines, next_i, lineno, @intCast(at + 1), delimiter);
            return .{ .value = h.value, .next_line = h.next_line, .is_collection = false };
        },
        else => return ctx.fail("INVALID_VALUE", lineno, @intCast(at + 1), "a value starts with '=', '~', '{', '[', or '<'"),
    }
}

const Frame = struct {
    is_map: bool,
    value: *model.Value,
    line: u32,
    column: u32,
};

fn parseInternal(ctx: *Ctx, input: []const u8, max_depth: usize) InternalError![]model.Value {
    const text = try decodeDocument(ctx, input);
    var lines = try splitLines(ctx.allocator, text);
    defer lines.deinit(ctx.allocator);

    var root = model.Value.emptyMap(1, 1);
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(ctx.allocator);
    try stack.append(ctx.allocator, .{ .is_map = true, .value = &root, .line = 1, .column = 1 });
    var documents: std.ArrayList(model.Value) = .empty;
    var explicit_document = false;
    var i: usize = 0;
    var comment_depth: usize = 0;
    var comment_line: u32 = 0;
    while (i < lines.items.len) {
        const raw = lines.items[i];
        const lineno: u32 = @intCast(i + 1);
        const lead = firstNonWs(raw, 0);
        const col0: u32 = @intCast(lead + 1);
        i += 1;
        if (comment_depth > 0) {
            const content = trimHws(raw);
            if (std.mem.startsWith(u8, content, "/#")) {
                comment_depth += 1;
            } else if (std.mem.eql(u8, content, "#/")) {
                comment_depth -= 1;
            }
            continue;
        }
        if (lead >= raw.len or raw[lead] == '#') continue;
        if (raw.len - lead >= 2 and raw[lead] == '/' and raw[lead + 1] == '#') {
            comment_depth = 1;
            comment_line = lineno;
            continue;
        }
        if (std.mem.eql(u8, trimHws(raw), "---")) {
            if (stack.items.len != 1) {
                return ctx.fail("UNEXPECTED_SEPARATOR", lineno, col0, "a document separator cannot appear inside a collection");
            }
            if (explicit_document or root.data.map.entries.items.len > 0) {
                try documents.append(ctx.allocator, root);
            }
            root = model.Value.emptyMap(lineno, 1);
            stack.clearRetainingCapacity();
            try stack.append(ctx.allocator, .{ .is_map = true, .value = &root, .line = lineno, .column = 1 });
            explicit_document = true;
            continue;
        }
        const top = stack.items[stack.items.len - 1].value;
        const first = raw[lead];
        if (first == '}' or first == ']') {
            if (stack.items.len == 1) {
                return ctx.fail("UNEXPECTED_CLOSER", lineno, col0, "closing delimiter with no open collection");
            }
            const top_frame = stack.items[stack.items.len - 1];
            if ((first == '}') != top_frame.is_map) {
                return ctx.fail("MISMATCHED_CLOSER", lineno, col0, "closing delimiter does not match the open collection");
            }
            const trailing = firstNonWs(raw, lead + 1);
            if (trailing < raw.len) {
                return ctx.fail("TRAILING_TOKENS", lineno, @intCast(trailing + 1), "text after a closing delimiter");
            }
            _ = stack.pop();
            continue;
        }
        if (top.isMap()) {
            const kr = try readKey(ctx, raw, lead, lineno, top);
            const rv = try readValue(ctx, raw, kr.intro, lineno, lines.items, i);
            try top.data.map.entries.append(ctx.allocator, .{ .key = kr.key, .value = rv.value });
            i = rv.next_line;
            if (rv.is_collection) {
                if (stack.items.len > max_depth) {
                    return ctx.fail("RESOURCE_LIMIT_EXCEEDED", lineno, rv.value.column, "nesting exceeds the limit");
                }
                const child = &top.data.map.entries.items[top.data.map.entries.items.len - 1].value;
                try stack.append(ctx.allocator, .{ .is_map = child.isMap(), .value = child, .line = lineno, .column = rv.value.column orelse 1 });
            }
        } else {
            const rv = try readValue(ctx, raw, lead, lineno, lines.items, i);
            try top.data.array.append(ctx.allocator, rv.value);
            i = rv.next_line;
            if (rv.is_collection) {
                if (stack.items.len > max_depth) {
                    return ctx.fail("RESOURCE_LIMIT_EXCEEDED", lineno, rv.value.column, "nesting exceeds the limit");
                }
                const child = &top.data.array.items[top.data.array.items.len - 1];
                try stack.append(ctx.allocator, .{ .is_map = child.isMap(), .value = child, .line = lineno, .column = rv.value.column orelse 1 });
            }
        }
    }
    if (comment_depth > 0) {
        return ctx.fail("UNCLOSED_COMMENT", comment_line, 1, "block comment is not closed");
    }
    if (stack.items.len > 1) {
        const inner = stack.items[stack.items.len - 1];
        return ctx.fail("UNCLOSED_COLLECTION", inner.line, inner.column, "collection is not closed");
    }
    try documents.append(ctx.allocator, root);
    return documents.toOwnedSlice(ctx.allocator);
}

pub fn parse(allocator: std.mem.Allocator, input: []const u8, options: diag.Options) error{OutOfMemory}!ParseResult {
    const max_depth = switch (model.resolveMaxDepth(options)) {
        .ok => |d| d,
        .invalid => return .{ .failure = .{ .category = "INVALID_CONFIGURATION", .reason = "max_depth must be an integer from 0 to 256" } },
    };
    var ctx = Ctx{ .allocator = allocator };
    const docs = parseInternal(&ctx, input, max_depth) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseFailure => return .{ .failure = ctx.diagnostic },
    };
    return .{ .success = docs };
}

pub fn parseOne(allocator: std.mem.Allocator, input: []const u8, options: diag.Options) error{OutOfMemory}!ParseResult {
    const result = try parse(allocator, input, options);
    switch (result) {
        .failure => return result,
        .success => |docs| {
            if (docs.len != 1) {
                return .{ .failure = .{ .category = "DOCUMENT_COUNT", .reason = "expected 1 document" } };
            }
            const one = allocator.alloc(model.Value, 1) catch |err| return err;
            one[0] = docs[0];
            return .{ .success = one };
        },
    }
}
