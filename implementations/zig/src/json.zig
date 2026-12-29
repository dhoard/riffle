//! Minimal strict JSON reader used by the conformance runners and tests.
const std = @import("std");

pub const Field = struct {
    key: []const u8,
    value: Value,
};

pub const Value = union(enum) {
    null,
    boolean: bool,
    number: f64,
    string: []const u8,
    array: []Value,
    object: []Field,

    pub fn isObject(self: Value) bool {
        return self == .object;
    }

    pub fn isArray(self: Value) bool {
        return self == .array;
    }

    pub fn get(self: Value, key: []const u8) ?Value {
        switch (self) {
            .object => |fields| {
                for (fields) |field| {
                    if (std.mem.eql(u8, field.key, key)) return field.value;
                }
                return null;
            },
            else => return null,
        }
    }

    pub fn has(self: Value, key: []const u8) bool {
        return self.get(key) != null;
    }

    pub fn asInt(self: Value) ?i64 {
        switch (self) {
            .number => |n| {
                if (!std.math.isFinite(n)) return null;
                if (@trunc(n) != n) return null;
                if (n < -9_007_199_254_740_992 or n > 9_007_199_254_740_992) return null;
                return @intFromFloat(n);
            },
            else => return null,
        }
    }
};

pub const ParseError = error{ InvalidJson, OutOfMemory };

fn encodeUtf8(buf: []u8, cp: u21) usize {
    if (cp < 0x80) {
        buf[0] = @intCast(cp);
        return 1;
    }
    if (cp < 0x800) {
        buf[0] = @intCast(0xC0 + (cp >> 6));
        buf[1] = @intCast(0x80 + (cp & 0x3F));
        return 2;
    }
    if (cp < 0x10000) {
        buf[0] = @intCast(0xE0 + (cp >> 12));
        buf[1] = @intCast(0x80 + ((cp >> 6) & 0x3F));
        buf[2] = @intCast(0x80 + (cp & 0x3F));
        return 3;
    }
    buf[0] = @intCast(0xF0 + (cp >> 18));
    buf[1] = @intCast(0x80 + ((cp >> 12) & 0x3F));
    buf[2] = @intCast(0x80 + ((cp >> 6) & 0x3F));
    buf[3] = @intCast(0x80 + (cp & 0x3F));
    return 4;
}

const Parser = struct {
    allocator: std.mem.Allocator,
    text: []const u8,
    pos: usize = 0,

    fn skipWs(self: *Parser) void {
        while (self.pos < self.text.len) {
            const b = self.text[self.pos];
            if (b == ' ' or b == '\t' or b == '\n' or b == '\r') self.pos += 1 else break;
        }
    }

    fn parseString(self: *Parser) ParseError![]const u8 {
        if (self.pos >= self.text.len or self.text[self.pos] != '"') return error.InvalidJson;
        self.pos += 1;
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            if (self.pos >= self.text.len) return error.InvalidJson;
            const b = self.text[self.pos];
            if (b == '"') {
                self.pos += 1;
                return out.toOwnedSlice(self.allocator);
            }
            if (b == '\\') {
                self.pos += 1;
                if (self.pos >= self.text.len) return error.InvalidJson;
                const esc = self.text[self.pos];
                self.pos += 1;
                switch (esc) {
                    '"' => try out.append(self.allocator, '"'),
                    '\\' => try out.append(self.allocator, '\\'),
                    '/' => try out.append(self.allocator, '/'),
                    'b' => try out.append(self.allocator, 0x08),
                    'f' => try out.append(self.allocator, 0x0C),
                    'n' => try out.append(self.allocator, '\n'),
                    'r' => try out.append(self.allocator, '\r'),
                    't' => try out.append(self.allocator, '\t'),
                    'u' => {
                        var cp = try self.parseHex4();
                        if (cp >= 0xD800 and cp <= 0xDBFF) {
                            if (self.pos + 2 > self.text.len or self.text[self.pos] != '\\' or self.text[self.pos + 1] != 'u') return error.InvalidJson;
                            self.pos += 2;
                            const low = try self.parseHex4();
                            if (low < 0xDC00 or low > 0xDFFF) return error.InvalidJson;
                            cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
                        } else if (cp >= 0xDC00 and cp <= 0xDFFF) {
                            return error.InvalidJson;
                        }
                        var buf: [4]u8 = undefined;
                        const n = encodeUtf8(&buf, @intCast(cp));
                        try out.appendSlice(self.allocator, buf[0..n]);
                    },
                    else => return error.InvalidJson,
                }
            } else if (b < 0x20) {
                return error.InvalidJson;
            } else {
                try out.append(self.allocator, b);
                self.pos += 1;
            }
        }
    }

    fn parseHex4(self: *Parser) ParseError!u32 {
        if (self.pos + 4 > self.text.len) return error.InvalidJson;
        var value: u32 = 0;
        var i: usize = 0;
        while (i < 4) : (i += 1) {
            const c = self.text[self.pos + i];
            const digit: u32 = switch (c) {
                '0'...'9' => c - '0',
                'a'...'f' => c - 'a' + 10,
                'A'...'F' => c - 'A' + 10,
                else => return error.InvalidJson,
            };
            value = value * 16 + digit;
        }
        self.pos += 4;
        return value;
    }

    fn parseValue(self: *Parser) ParseError!Value {
        self.skipWs();
        if (self.pos >= self.text.len) return error.InvalidJson;
        const b = self.text[self.pos];
        switch (b) {
            '"' => return .{ .string = try self.parseString() },
            '{' => {
                self.pos += 1;
                var fields: std.ArrayList(Field) = .empty;
                self.skipWs();
                if (self.pos < self.text.len and self.text[self.pos] == '}') {
                    self.pos += 1;
                    return .{ .object = try fields.toOwnedSlice(self.allocator) };
                }
                while (true) {
                    self.skipWs();
                    const key = try self.parseString();
                    self.skipWs();
                    if (self.pos >= self.text.len or self.text[self.pos] != ':') return error.InvalidJson;
                    self.pos += 1;
                    const value = try self.parseValue();
                    try fields.append(self.allocator, .{ .key = key, .value = value });
                    self.skipWs();
                    if (self.pos >= self.text.len) return error.InvalidJson;
                    const ch = self.text[self.pos];
                    self.pos += 1;
                    if (ch == ',') continue;
                    if (ch == '}') break;
                    return error.InvalidJson;
                }
                return .{ .object = try fields.toOwnedSlice(self.allocator) };
            },
            '[' => {
                self.pos += 1;
                var items: std.ArrayList(Value) = .empty;
                self.skipWs();
                if (self.pos < self.text.len and self.text[self.pos] == ']') {
                    self.pos += 1;
                    return .{ .array = try items.toOwnedSlice(self.allocator) };
                }
                while (true) {
                    const item = try self.parseValue();
                    try items.append(self.allocator, item);
                    self.skipWs();
                    if (self.pos >= self.text.len) return error.InvalidJson;
                    const ch = self.text[self.pos];
                    self.pos += 1;
                    if (ch == ',') continue;
                    if (ch == ']') break;
                    return error.InvalidJson;
                }
                return .{ .array = try items.toOwnedSlice(self.allocator) };
            },
            't' => {
                if (!std.mem.startsWith(u8, self.text[self.pos..], "true")) return error.InvalidJson;
                self.pos += 4;
                return .{ .boolean = true };
            },
            'f' => {
                if (!std.mem.startsWith(u8, self.text[self.pos..], "false")) return error.InvalidJson;
                self.pos += 5;
                return .{ .boolean = false };
            },
            'n' => {
                if (!std.mem.startsWith(u8, self.text[self.pos..], "null")) return error.InvalidJson;
                self.pos += 4;
                return .null;
            },
            '-', '0'...'9' => {
                const start = self.pos;
                if (self.text[self.pos] == '-') self.pos += 1;
                if (self.pos >= self.text.len) return error.InvalidJson;
                if (self.text[self.pos] == '0') {
                    self.pos += 1;
                } else if (self.text[self.pos] >= '1' and self.text[self.pos] <= '9') {
                    while (self.pos < self.text.len and self.text[self.pos] >= '0' and self.text[self.pos] <= '9') self.pos += 1;
                } else return error.InvalidJson;
                if (self.pos < self.text.len and self.text[self.pos] == '.') {
                    self.pos += 1;
                    const frac_start = self.pos;
                    while (self.pos < self.text.len and self.text[self.pos] >= '0' and self.text[self.pos] <= '9') self.pos += 1;
                    if (self.pos == frac_start) return error.InvalidJson;
                }
                if (self.pos < self.text.len and (self.text[self.pos] == 'e' or self.text[self.pos] == 'E')) {
                    self.pos += 1;
                    if (self.pos < self.text.len and (self.text[self.pos] == '+' or self.text[self.pos] == '-')) self.pos += 1;
                    const exp_start = self.pos;
                    while (self.pos < self.text.len and self.text[self.pos] >= '0' and self.text[self.pos] <= '9') self.pos += 1;
                    if (self.pos == exp_start) return error.InvalidJson;
                }
                const num = std.fmt.parseFloat(f64, self.text[start..self.pos]) catch return error.InvalidJson;
                return .{ .number = num };
            },
            else => return error.InvalidJson,
        }
    }
};

pub fn decode(allocator: std.mem.Allocator, text: []const u8) ParseError!Value {
    var parser = Parser{ .allocator = allocator, .text = text };
    const value = try parser.parseValue();
    parser.skipWs();
    if (parser.pos != text.len) return error.InvalidJson;
    return value;
}

pub fn writeEscaped(allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    try out.append(allocator, '"');
    for (text) |b| {
        switch (b) {
            '"' => try out.appendSlice(allocator, "\\\""),
            '\\' => try out.appendSlice(allocator, "\\\\"),
            0x08 => try out.appendSlice(allocator, "\\b"),
            0x0C => try out.appendSlice(allocator, "\\f"),
            '\n' => try out.appendSlice(allocator, "\\n"),
            '\r' => try out.appendSlice(allocator, "\\r"),
            '\t' => try out.appendSlice(allocator, "\\t"),
            else => {
                if (b < 0x20) {
                    try out.print(allocator, "\\u{X:0>4}", .{b});
                } else {
                    try out.append(allocator, b);
                }
            },
        }
    }
    try out.append(allocator, '"');
}
