//! Riffle value model: strings, explicit null, insertion-ordered maps, and arrays.
const std = @import("std");
const diag = @import("diagnostics.zig");
const utf8 = @import("utf8.zig");

pub const MAX_DEPTH = diag.MAX_DEPTH;

pub const Map = struct {
    entries: std.ArrayList(Entry) = .empty,
};

pub const Entry = struct {
    key: []const u8,
    value: Value,
};

pub const Value = struct {
    data: Data,
    line: ?u32 = null,
    column: ?u32 = null,

    pub const Data = union(enum) {
        string: []const u8,
        null_value: void,
        map: Map,
        array: std.ArrayList(Value),
    };

    pub fn str(text: []const u8, line: ?u32, column: ?u32) Value {
        return .{ .data = .{ .string = text }, .line = line, .column = column };
    }

    pub fn nullValue(line: ?u32, column: ?u32) Value {
        return .{ .data = .{ .null_value = {} }, .line = line, .column = column };
    }

    pub fn emptyMap(line: ?u32, column: ?u32) Value {
        return .{ .data = .{ .map = .{} }, .line = line, .column = column };
    }

    pub fn emptyArray(line: ?u32, column: ?u32) Value {
        return .{ .data = .{ .array = .empty }, .line = line, .column = column };
    }

    pub fn kind(self: *const Value) []const u8 {
        return switch (self.data) {
            .string => "string",
            .null_value => "null",
            .map => "map",
            .array => "array",
        };
    }

    pub fn isString(self: *const Value) bool {
        return self.data == .string;
    }

    pub fn isNull(self: *const Value) bool {
        return self.data == .null_value;
    }

    pub fn isMap(self: *const Value) bool {
        return self.data == .map;
    }

    pub fn isArray(self: *const Value) bool {
        return self.data == .array;
    }
};

pub fn isValidKey(text: []const u8) bool {
    if (text.len == 0) return false;
    if (!isKeyStart(text[0])) return false;
    for (text[1..]) |b| {
        if (!isKeyChar(b)) return false;
    }
    return true;
}

pub fn isKeyStart(b: u8) bool {
    return (b >= '0' and b <= '9') or (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z') or b == '_';
}

pub fn isKeyChar(b: u8) bool {
    return isKeyStart(b) or b == '.' or b == '-';
}

pub fn mapGet(map: *const Map, key: []const u8) ?*const Value {
    for (map.entries.items) |*entry| {
        if (std.mem.eql(u8, entry.key, key)) return &entry.value;
    }
    return null;
}

pub fn mapGetMut(map: *Map, key: []const u8) ?*Value {
    for (map.entries.items) |*entry| {
        if (std.mem.eql(u8, entry.key, key)) return &entry.value;
    }
    return null;
}

pub fn mapHas(map: *const Map, key: []const u8) bool {
    return mapGet(map, key) != null;
}

/// Append a new entry. A duplicate key leaves the map unchanged.
pub fn mapAppend(allocator: std.mem.Allocator, map: *Map, key: []const u8, value: Value) !void {
    if (mapHas(map, key)) return error.DuplicateKey;
    try map.entries.append(allocator, .{ .key = key, .value = value });
}

pub fn resolveMaxDepth(options: diag.Options) union(enum) { ok: usize, invalid: void } {
    if (options.max_depth) |d| {
        if (d > MAX_DEPTH) return .invalid;
        return .{ .ok = d };
    }
    return .{ .ok = MAX_DEPTH };
}

/// Assigns stable canonical byte keys to semantically equal values for comparison sets.
pub const Interner = struct {
    allocator: std.mem.Allocator,
    table: std.StringHashMapUnmanaged(usize) = .empty,
    next_id: usize = 0,

    pub fn init(allocator: std.mem.Allocator) Interner {
        return .{ .allocator = allocator };
    }

    pub fn intern(self: *Interner, key: []const u8) !usize {
        if (self.table.get(key)) |id| return id;
        const owned = try self.allocator.dupe(u8, key);
        const id = self.next_id;
        self.next_id += 1;
        try self.table.put(self.allocator, owned, id);
        return id;
    }

    pub fn ident(self: *Interner, value: *const Value) !usize {
        const Frame = struct { value: *const Value, expanded: bool };
        var stack: std.ArrayList(Frame) = .empty;
        defer stack.deinit(self.allocator);
        var results = std.AutoHashMapUnmanaged(*const Value, usize){};
        try stack.append(self.allocator, .{ .value = value, .expanded = false });
        while (stack.pop()) |frame| {
            const node = frame.value;
            switch (node.data) {
                .string => |text| {
                    var buf = std.ArrayList(u8).empty;
                    defer buf.deinit(self.allocator);
                    try buf.append(self.allocator, 'S');
                    try buf.print(self.allocator, "{d}:{s}", .{ text.len, text });
                    try results.put(self.allocator, node, try self.intern(buf.items));
                },
                .null_value => {
                    try results.put(self.allocator, node, try self.intern("N"));
                },
                .map => |*map| {
                    if (!frame.expanded) {
                        try stack.append(self.allocator, .{ .value = node, .expanded = true });
                        for (map.entries.items) |*entry| {
                            if (!results.contains(&entry.value)) {
                                try stack.append(self.allocator, .{ .value = &entry.value, .expanded = false });
                            }
                        }
                    } else {
                        var parts = std.ArrayList([]const u8).empty;
                        defer parts.deinit(self.allocator);
                        for (map.entries.items) |*entry| {
                            const id = results.get(&entry.value).?;
                            const piece = try std.fmt.allocPrint(self.allocator, "{d}:{s}={d};", .{ entry.key.len, entry.key, id });
                            try parts.append(self.allocator, piece);
                        }
                        std.mem.sort([]const u8, parts.items, {}, struct {
                            fn lessThan(_: void, a: []const u8, b: []const u8) bool {
                                return std.mem.order(u8, a, b) == .lt;
                            }
                        }.lessThan);
                        var buf = std.ArrayList(u8).empty;
                        defer buf.deinit(self.allocator);
                        try buf.append(self.allocator, 'M');
                        for (parts.items) |piece| try buf.appendSlice(self.allocator, piece);
                        try results.put(self.allocator, node, try self.intern(buf.items));
                    }
                },
                .array => |*array| {
                    if (!frame.expanded) {
                        try stack.append(self.allocator, .{ .value = node, .expanded = true });
                        for (array.items) |*child| {
                            if (!results.contains(child)) {
                                try stack.append(self.allocator, .{ .value = child, .expanded = false });
                            }
                        }
                    } else {
                        var buf = std.ArrayList(u8).empty;
                        defer buf.deinit(self.allocator);
                        try buf.append(self.allocator, 'A');
                        for (array.items) |*child| {
                            try buf.print(self.allocator, "{d},", .{results.get(child).?});
                        }
                        try results.put(self.allocator, node, try self.intern(buf.items));
                    }
                },
            }
        }
        return results.get(value).?;
    }
};

pub fn semanticEqual(allocator: std.mem.Allocator, a: *const Value, b: *const Value) !bool {
    var interner = Interner.init(allocator);
    return (try interner.ident(a)) == (try interner.ident(b));
}

pub fn cloneWithoutLocation(allocator: std.mem.Allocator, value: *const Value) !Value {
    if (value.data == .string) return Value.str(try allocator.dupe(u8, value.data.string), null, null);
    if (value.data == .null_value) return Value.nullValue(null, null);
    const top = if (value.data == .map) Value.emptyMap(null, null) else Value.emptyArray(null, null);
    var out = top;
    const Frame = struct { src: *const Value, dst: *Value };
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(allocator);
    try stack.append(allocator, .{ .src = value, .dst = &out });
    while (stack.pop()) |frame| {
        const src = frame.src;
        const dst = frame.dst;
        if (src.data == .map) {
            for (src.data.map.entries.items) |*entry| {
                const child = &entry.value;
                var copy: Value = undefined;
                switch (child.data) {
                    .string => |text| copy = Value.str(try allocator.dupe(u8, text), null, null),
                    .null_value => copy = Value.nullValue(null, null),
                    .map => copy = Value.emptyMap(null, null),
                    .array => copy = Value.emptyArray(null, null),
                }
                try dst.data.map.entries.append(allocator, .{ .key = try allocator.dupe(u8, entry.key), .value = copy });
                if (copy.data == .map or copy.data == .array) {
                    const inserted = &dst.data.map.entries.items[dst.data.map.entries.items.len - 1].value;
                    try stack.append(allocator, .{ .src = child, .dst = inserted });
                }
            }
        } else {
            for (src.data.array.items) |*child| {
                var copy: Value = undefined;
                switch (child.data) {
                    .string => |text| copy = Value.str(try allocator.dupe(u8, text), null, null),
                    .null_value => copy = Value.nullValue(null, null),
                    .map => copy = Value.emptyMap(null, null),
                    .array => copy = Value.emptyArray(null, null),
                }
                try dst.data.array.append(allocator, copy);
                if (copy.data == .map or copy.data == .array) {
                    const inserted = &dst.data.array.items[dst.data.array.items.len - 1];
                    try stack.append(allocator, .{ .src = child, .dst = inserted });
                }
            }
        }
    }
    return out;
}

pub fn treeDepth(allocator: std.mem.Allocator, value: *const Value) !usize {
    const Frame = struct { node: *const Value, depth: usize };
    var best: usize = 0;
    var stack: std.ArrayList(Frame) = .empty;
    defer stack.deinit(allocator);
    try stack.append(allocator, .{ .node = value, .depth = 0 });
    while (stack.pop()) |frame| {
        const node = frame.node;
        var depth = frame.depth;
        const is_collection = node.data == .map or node.data == .array;
        if (!is_collection) continue;
        if (node != value) {
            depth += 1;
            if (depth > best) best = depth;
        }
        switch (node.data) {
            .map => |*map| for (map.entries.items) |*entry| {
                try stack.append(allocator, .{ .node = &entry.value, .depth = depth });
            },
            .array => |*array| for (array.items) |*child| {
                try stack.append(allocator, .{ .node = child, .depth = depth });
            },
            else => {},
        }
    }
    return best;
}
