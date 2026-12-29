//! Absolute paths (LANGUAGE_SPEC §10.1).
const std = @import("std");
const diag = @import("diagnostics.zig");
const model = @import("model.zig");
const utf8 = @import("utf8.zig");

pub const Segment = union(enum) {
    key: []const u8,
    index: usize,
};

pub const PathResult = union(enum) {
    success: []Segment,
    failure: diag.Diagnostic,
};

fn isDigit(b: u8) bool {
    return b >= '0' and b <= '9';
}

pub fn parsePath(allocator: std.mem.Allocator, text: []const u8) error{OutOfMemory}!PathResult {
    const n = text.len;
    if (n == 0 or text[0] != '/') {
        return .{ .failure = .{ .category = "INVALID_PATH", .reason = "a path starts with '/'" } };
    }
    if (n == 1) return .{ .success = &.{} };
    var segments: std.ArrayList(Segment) = .empty;
    var i: usize = 1;
    while (true) {
        if (i >= n or !model.isKeyStart(text[i])) {
            return .{ .failure = .{ .category = "INVALID_PATH", .reason = "expected a key" } };
        }
        const start = i;
        i += 1;
        while (i < n and model.isKeyChar(text[i])) i += 1;
        try segments.append(allocator, .{ .key = text[start..i] });
        while (i < n and text[i] == '[') {
            i += 1;
            const digits_start = i;
            while (i < n and isDigit(text[i])) i += 1;
            const digits = text[digits_start..i];
            if (i >= n or text[i] != ']' or digits.len == 0 or (digits.len > 1 and digits[0] == '0')) {
                return .{ .failure = .{ .category = "INVALID_PATH", .reason = "malformed index" } };
            }
            i += 1;
            if (digits.len > 10 or (digits.len == 10 and std.mem.order(u8, digits, "2147483647") == .gt)) {
                return .{ .failure = .{ .category = "OUT_OF_RANGE", .reason = "index exceeds the supported address range" } };
            }
            var value: usize = 0;
            for (digits) |b| value = value * 10 + (b - '0');
            try segments.append(allocator, .{ .index = value });
        }
        if (i == n) return .{ .success = try segments.toOwnedSlice(allocator) };
        if (text[i] != '/') {
            return .{ .failure = .{ .category = "INVALID_PATH", .reason = "unexpected character" } };
        }
        i += 1;
    }
}

fn appendQuoted(allocator: std.mem.Allocator, out: *std.ArrayList(u8), key: []const u8) !void {
    try out.append(allocator, '"');
    var i: usize = 0;
    while (i < key.len) {
        var bad: usize = 0;
        var cp: u21 = undefined;
        var next: usize = undefined;
        if (utf8.decodeAt(key, i, &bad)) |d| {
            cp = d.cp;
            next = d.next;
        } else {
            cp = key[i];
            next = i + 1;
        }
        switch (cp) {
            '\\' => try out.appendSlice(allocator, "\\\\"),
            '"' => try out.appendSlice(allocator, "\\\""),
            '\n' => try out.appendSlice(allocator, "\\n"),
            '\r' => try out.appendSlice(allocator, "\\r"),
            '\t' => try out.appendSlice(allocator, "\\t"),
            0x08 => try out.appendSlice(allocator, "\\b"),
            0x0C => try out.appendSlice(allocator, "\\f"),
            else => {
                if (cp < 0x20 or cp == 0x7F or cp == 0xFEFF or (cp >= 0xD800 and cp <= 0xDFFF)) {
                    try out.print(allocator, "\\u{X:0>4}", .{cp});
                } else {
                    try out.appendSlice(allocator, key[i..next]);
                }
            },
        }
        i = next;
    }
    try out.append(allocator, '"');
}

pub fn renderPath(allocator: std.mem.Allocator, segments: []const Segment) ![]u8 {
    if (segments.len == 0) return allocator.dupe(u8, "/");
    var out: std.ArrayList(u8) = .empty;
    for (segments) |seg| {
        switch (seg) {
            .index => |idx| {
                if (out.items.len == 0) try out.append(allocator, '/');
                try out.print(allocator, "[{d}]", .{idx});
            },
            .key => |key| {
                try out.append(allocator, '/');
                if (model.isValidKey(key)) {
                    try out.appendSlice(allocator, key);
                } else {
                    try appendQuoted(allocator, &out, key);
                }
            },
        }
    }
    return out.toOwnedSlice(allocator);
}
