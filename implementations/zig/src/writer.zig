//! Canonical serializer (LANGUAGE_SPEC §11, §12).
const std = @import("std");
const diag = @import("diagnostics.zig");
const model = @import("model.zig");
const utf8 = @import("utf8.zig");

pub const WriteResult = union(enum) {
    success: []u8,
    failure: diag.Diagnostic,
};

fn failure(category: []const u8, reason: []const u8) WriteResult {
    return .{ .failure = .{ .category = category, .reason = reason } };
}

fn isHws(b: u8) bool {
    return b == ' ' or b == '\t';
}

fn hasControl(text: []const u8, allow_tab: bool, allow_lf: bool) bool {
    for (text) |b| {
        if (allow_tab and b == '\t') continue;
        if (allow_lf and b == '\n') continue;
        if (b < 0x20 or b == 0x7F) return true;
    }
    return false;
}

fn checkText(allocator: std.mem.Allocator, text: []const u8, what: []const u8) !?diag.Diagnostic {
    _ = what;
    if (std.mem.indexOfScalar(u8, text, 0) != null) {
        return .{ .category = "INVALID_TREE", .reason = "a string cannot hold U+0000" };
    }
    var bad: usize = 0;
    if (!utf8.validate(text, &bad)) {
        _ = allocator;
        return .{ .category = "INVALID_TREE", .reason = "a string must be valid UTF-8" };
    }
    return null;
}

pub fn isBare(text: []const u8) bool {
    if (text.len == 0) return false;
    if (std.mem.indexOfScalar(u8, text, '\n') != null) return false;
    if (isHws(text[0]) or isHws(text[text.len - 1])) return false;
    if (text.len >= 2 and text[0] == '"' and text[text.len - 1] == '"') return false;
    if (std.mem.indexOf(u8, text, utf8.BOM) != null) return false;
    if (hasControl(text, true, false)) return false;
    return true;
}

fn trimHws(text: []const u8) []const u8 {
    var start: usize = 0;
    var end = text.len;
    while (start < end and isHws(text[start])) start += 1;
    while (end > start and isHws(text[end - 1])) end -= 1;
    return text[start..end];
}

fn heredocOk(text: []const u8) bool {
    if (std.mem.indexOfScalar(u8, text, '\n') == null) return false;
    if (std.mem.indexOfScalar(u8, text, '\r') != null) return false;
    if (std.mem.indexOf(u8, text, utf8.BOM) != null) return false;
    return !hasControl(text, true, true);
}

fn heredoc(allocator: std.mem.Allocator, text: []const u8, level: usize) ![]u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    defer lines.deinit(allocator);
    var start: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        if (text[i] == '\n') {
            try lines.append(allocator, text[start..i]);
            start = i + 1;
        }
    }
    try lines.append(allocator, text[start..]);

    var present: std.StringHashMapUnmanaged(void) = .empty;
    defer present.deinit(allocator);
    for (lines.items) |line| {
        const trimmed = trimHws(line);
        try present.put(allocator, trimmed, {});
    }
    var number: usize = 0;
    var delim_buf: [32]u8 = undefined;
    var delimiter: []const u8 = "EOF";
    while (true) {
        if (number == 0) {
            delimiter = "EOF";
        } else {
            delimiter = try std.fmt.bufPrint(&delim_buf, "EOF{d}", .{number});
        }
        if (!present.contains(delimiter)) break;
        number += 1;
    }

    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(allocator, "< ");
    try out.appendSlice(allocator, delimiter);
    try out.append(allocator, '\n');
    const indent_count = level + 1;
    const indent = "    ";
    for (lines.items) |line| {
        if (line.len != 0) {
            var n: usize = 0;
            while (n < indent_count) : (n += 1) try out.appendSlice(allocator, indent);
        }
        try out.appendSlice(allocator, line);
        try out.append(allocator, '\n');
    }
    var n: usize = 0;
    while (n < indent_count) : (n += 1) try out.appendSlice(allocator, indent);
    try out.appendSlice(allocator, delimiter);
    return out.toOwnedSlice(allocator);
}

fn singleLineOk(text: []const u8) bool {
    if (std.mem.indexOfScalar(u8, text, '\n') != null) return false;
    if (std.mem.indexOfScalar(u8, text, '\r') != null) return false;
    if (std.mem.indexOf(u8, text, utf8.BOM) != null) return false;
    return !hasControl(text, true, false);
}

fn needsQuotes(text: []const u8) bool {
    if (isHws(text[0]) or isHws(text[text.len - 1])) return true;
    return text.len >= 2 and text[0] == '"' and text[text.len - 1] == '"';
}

pub const RenderResult = union(enum) {
    success: []u8,
    failure: diag.Diagnostic,
};

pub fn renderString(allocator: std.mem.Allocator, text: []const u8, level: usize) !RenderResult {
    if (try checkText(allocator, text, "string")) |d| return .{ .failure = d };
    if (text.len == 0) return .{ .success = try allocator.dupe(u8, "=") };
    if (heredocOk(text)) return .{ .success = try heredoc(allocator, text, level) };
    if (!singleLineOk(text)) {
        return .{ .failure = .{
            .category = "INVALID_TREE",
            .reason = "a string holds a character that cannot be represented in Riffle 0.1.0",
        } };
    }
    var out: std.ArrayList(u8) = .empty;
    if (needsQuotes(text)) {
        try out.appendSlice(allocator, "= \"");
        try out.appendSlice(allocator, text);
        try out.append(allocator, '"');
    } else {
        try out.appendSlice(allocator, "= ");
        try out.appendSlice(allocator, text);
    }
    return .{ .success = try out.toOwnedSlice(allocator) };
}

const Frame = struct {
    is_map: bool,
    map_entries: []const model.Entry = &.{},
    seen: std.StringHashMapUnmanaged(void) = .empty,
    array_items: []const model.Value = &.{},
    index: usize = 0,
    level: usize,
    closer: ?[]const u8 = null,
};

fn appendIndent(allocator: std.mem.Allocator, out: *std.ArrayList(u8), level: usize) !void {
    var i: usize = 0;
    while (i < level) : (i += 1) try out.appendSlice(allocator, "    ");
}

pub fn writeDocument(allocator: std.mem.Allocator, tree: *const model.Value, max_depth_opt: diag.Options) !WriteResult {
    const resolved = model.resolveMaxDepth(max_depth_opt);
    const max_depth = switch (resolved) {
        .ok => |d| d,
        .invalid => return failure("INVALID_CONFIGURATION", "max_depth must be an integer from 0 to 256"),
    };
    if (!tree.isMap()) return failure("INVALID_TREE", "the root of a document must be a map");

    var out: std.ArrayList(u8) = .empty;
    var stack: std.ArrayList(Frame) = .empty;
    defer {
        for (stack.items) |*frame| frame.seen.deinit(allocator);
        stack.deinit(allocator);
    }
    switch (tree.data) {
        .map => |*map| try stack.append(allocator, .{ .is_map = true, .map_entries = map.entries.items, .level = 0 }),
        else => unreachable,
    }
    while (stack.items.len > 0) {
        var frame = &stack.items[stack.items.len - 1];
        const count = if (frame.is_map) frame.map_entries.len else frame.array_items.len;
        if (frame.index >= count) {
            var done = stack.pop().?;
            done.seen.deinit(allocator);
            if (done.closer) |closer| {
                try appendIndent(allocator, &out, done.level - 1);
                try out.appendSlice(allocator, closer);
                try out.append(allocator, '\n');
            }
            continue;
        }
        const indent_level = frame.level;
        var prefix_buf: std.ArrayList(u8) = .empty;
        defer prefix_buf.deinit(allocator);
        try appendIndent(allocator, &prefix_buf, indent_level);
        var value: *const model.Value = undefined;
        if (frame.is_map) {
            const entry = &frame.map_entries[frame.index];
            frame.index += 1;
            if (try checkText(allocator, entry.key, "key")) |d| return .{ .failure = d };
            if (!model.isValidKey(entry.key)) return failure("INVALID_TREE", "a key is outside the key alphabet");
            const key = try frame.seen.getOrPut(allocator, entry.key);
            if (key.found_existing) return failure("INVALID_TREE", "a map cannot hold the same key twice");
            try prefix_buf.appendSlice(allocator, entry.key);
            try prefix_buf.append(allocator, ' ');
            value = &entry.value;
        } else {
            value = &frame.array_items[frame.index];
            frame.index += 1;
        }
        switch (value.data) {
            .null_value => {
                try out.appendSlice(allocator, prefix_buf.items);
                try out.appendSlice(allocator, "~\n");
            },
            .string => |text| {
                if (try checkText(allocator, text, "string")) |d| return .{ .failure = d };
                const rendered = try renderString(allocator, text, indent_level);
                switch (rendered) {
                    .failure => |d| return .{ .failure = d },
                    .success => |bytes| {
                        try out.appendSlice(allocator, prefix_buf.items);
                        try out.appendSlice(allocator, bytes);
                        try out.append(allocator, '\n');
                    },
                }
            },
            .map => |*map| {
                const depth = indent_level + 1;
                if (depth > max_depth) return failure("RESOURCE_LIMIT_EXCEEDED", "nesting exceeds the limit");
                try out.appendSlice(allocator, prefix_buf.items);
                try out.appendSlice(allocator, "{\n");
                // `frame` may be invalidated by the append below, so recompute values first.
                try stack.append(allocator, .{ .is_map = true, .map_entries = map.entries.items, .level = depth, .closer = "}" });
            },
            .array => |*array| {
                const depth = indent_level + 1;
                if (depth > max_depth) return failure("RESOURCE_LIMIT_EXCEEDED", "nesting exceeds the limit");
                try out.appendSlice(allocator, prefix_buf.items);
                try out.appendSlice(allocator, "[\n");
                try stack.append(allocator, .{ .is_map = false, .array_items = array.items, .level = depth, .closer = "]" });
            },
        }
    }
    return .{ .success = try out.toOwnedSlice(allocator) };
}

pub fn writeOne(allocator: std.mem.Allocator, tree: *const model.Value, options: diag.Options) !WriteResult {
    return writeDocument(allocator, tree, options);
}

pub fn write(allocator: std.mem.Allocator, documents: []const model.Value, options: diag.Options) !WriteResult {
    if (documents.len == 0) return failure("INVALID_TREE", "a stream has at least one document");
    const first = try writeDocument(allocator, &documents[0], options);
    if (first == .failure) return first;
    if (documents.len == 1) return first;
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(allocator, "---\n");
    try out.appendSlice(allocator, first.success);
    for (documents[1..]) |*doc| {
        try out.appendSlice(allocator, "---\n");
        const rendered = try writeDocument(allocator, doc, options);
        if (rendered == .failure) return rendered;
        try out.appendSlice(allocator, rendered.success);
    }
    return .{ .success = try out.toOwnedSlice(allocator) };
}
