//! Riffle schemas, version 0.1.0 (SCHEMA_SPEC.md): loading, validation, defaults.
const std = @import("std");
const diag = @import("diagnostics.zig");
const model = @import("model.zig");
const parser = @import("parser.zig");
const writer = @import("writer.zig");
const path_mod = @import("path.zig");
const access = @import("access.zig");
const pattern_mod = @import("pattern.zig");
const utf8 = @import("utf8.zig");

pub const META_SCHEMA_TEXT = @embedFile("meta-schema.riffle");

const KIND_ALTERNATIVES = [_][]const u8{ "string", "map", "array", "null" };

fn altIndex(name: []const u8) ?usize {
    for (KIND_ALTERNATIVES, 0..) |n, i| if (std.mem.eql(u8, n, name)) return i;
    return null;
}

fn isScalar(t: []const u8) bool {
    return std.mem.eql(u8, t, "string") or std.mem.eql(u8, t, "integer") or std.mem.eql(u8, t, "decimal") or std.mem.eql(u8, t, "boolean");
}

fn isAlternativeType(alt: []const u8, node_type: []const u8) bool {
    if (std.mem.eql(u8, alt, "string")) return isScalar(node_type);
    if (std.mem.eql(u8, alt, "map")) return std.mem.eql(u8, node_type, "map") or std.mem.eql(u8, node_type, "taggedUnion");
    if (std.mem.eql(u8, alt, "array")) return std.mem.eql(u8, node_type, "array");
    return std.mem.eql(u8, node_type, "null");
}

const KeyNode = struct { name: []const u8, node: *SchemaNode };
const CaseNode = struct { name: []const u8, node: *SchemaNode };

pub const SchemaNode = struct {
    value: *const model.Value,
    path: []const path_mod.Segment,
    member: bool,
    node_type: []const u8,
    keys: []KeyNode = &.{},
    other_keys: ?*SchemaNode = null,
    items: ?*SchemaNode = null,
    cases: []CaseNode = &.{},
    alts: [4]?*SchemaNode = .{ null, null, null, null },
    definition: ?[]const u8 = null,
    optional: bool = false,
    default: ?*const model.Value = null,
    min_length: ?i64 = null,
    max_length: ?i64 = null,
    not_blank: bool = false,
    pattern_text: ?[]const u8 = null,
    pattern: ?pattern_mod.Pattern = null,
    pattern_error: ?[]const u8 = null,
    values: ?[]const *const model.Value = null,
    min_int: ?i64 = null,
    max_int: ?i64 = null,
    min_dec: ?access.Decimal = null,
    max_dec: ?access.Decimal = null,
    min_excl: bool = false,
    max_excl: bool = false,
    key_pattern_text: ?[]const u8 = null,
    key_pattern: ?pattern_mod.Pattern = null,
    key_pattern_error: ?[]const u8 = null,
    min_keys: ?i64 = null,
    max_keys: ?i64 = null,
    rules: []const model.Value = &.{},
    min_items: ?i64 = null,
    max_items: ?i64 = null,
    unique: bool = false,
    unique_key: ?[]const u8 = null,
    discriminator: ?[]const u8 = null,
};

pub const Def = struct { name: []const u8, node: *SchemaNode };

pub const Defs = struct {
    entries: []Def = &.{},

    pub fn get(self: *const Defs, name: []const u8) ?*SchemaNode {
        for (self.entries) |d| {
            if (std.mem.eql(u8, d.name, name)) return d.node;
        }
        return null;
    }
};

pub const Schema = struct {
    root: *SchemaNode,
    defs: Defs,
};

pub const LoadSchemaResult = union(enum) {
    success: Schema,
    parse_error: diag.Diagnostic,
    schema_error: []diag.Problem,
};

pub const ApplyDefaultsResult = union(enum) {
    success: model.Value,
    validation_problems: []diag.Problem,
    write_error: diag.Diagnostic,
    configuration: diag.Diagnostic,
};

pub const Policy = union(enum) {
    uniform: *const Schema,
    list: []const *const Schema,
    selector: Selector,

    pub const Selector = struct {
        context: ?*anyopaque = null,
        func: *const fn (context: ?*anyopaque, index: usize, doc: *const model.Value) ?*const Schema,
    };
};

pub const ValidateDocumentsResult = union(enum) {
    success: []diag.DocumentProblem,
    configuration: diag.Diagnostic,
};

pub const ApplyDefaultsDocumentsResult = union(enum) {
    success: []model.Value,
    validation_problems: []diag.DocumentProblem,
    configuration: diag.Diagnostic,
    write_error: diag.Diagnostic,
};

fn pathWithKey(allocator: std.mem.Allocator, path: []const path_mod.Segment, key: []const u8) ![]const path_mod.Segment {
    const out = try allocator.alloc(path_mod.Segment, path.len + 1);
    @memcpy(out[0..path.len], path);
    out[path.len] = .{ .key = key };
    return out;
}

fn pathWithIndex(allocator: std.mem.Allocator, path: []const path_mod.Segment, index: usize) ![]const path_mod.Segment {
    const out = try allocator.alloc(path_mod.Segment, path.len + 1);
    @memcpy(out[0..path.len], path);
    out[path.len] = .{ .index = index };
    return out;
}

fn nodeKey(node: *const SchemaNode, name: []const u8) ?*SchemaNode {
    for (node.keys) |k| {
        if (std.mem.eql(u8, k.name, name)) return k.node;
    }
    return null;
}

fn nodeCase(node: *const SchemaNode, name: []const u8) ?*SchemaNode {
    for (node.cases) |k| {
        if (std.mem.eql(u8, k.name, name)) return k.node;
    }
    return null;
}

fn countValue(value: ?*const model.Value) ?i64 {
    const v = value orelse return null;
    return switch (access.interpretInt64(v.data.string)) {
        .success => |n| n,
        .failure => null,
    };
}

fn intOrValue(value: ?*const model.Value) ?i64 {
    return countValue(value);
}

fn buildNode(allocator: std.mem.Allocator, value: *const model.Value, path: []const path_mod.Segment, member: bool) !*SchemaNode {
    const node = try allocator.create(SchemaNode);
    node.* = .{
        .value = value,
        .path = path,
        .member = member,
        .node_type = model.mapGet(&value.data.map, "type").?.data.string,
    };
    const map = &value.data.map;
    const t = node.node_type;
    node.optional = model.mapGet(map, "optional") != null;
    node.default = model.mapGet(map, "default");
    if (std.mem.eql(u8, t, "string")) {
        node.min_length = countValue(model.mapGet(map, "minLength"));
        node.max_length = countValue(model.mapGet(map, "maxLength"));
        node.not_blank = model.mapGet(map, "notBlank") != null;
        if (model.mapGet(map, "pattern")) |p| {
            node.pattern_text = p.data.string;
            const compiled = try pattern_mod.compilePattern(allocator, p.data.string);
            switch (compiled) {
                .success => |pat| node.pattern = pat,
                .failure => |d| node.pattern_error = d.reason,
            }
        }
        if (model.mapGet(map, "values")) |vals| {
            const items = vals.data.array.items;
            const ptrs = try allocator.alloc(*const model.Value, items.len);
            for (items, 0..) |*item, i| ptrs[i] = item;
            node.values = ptrs;
        }
    } else if (std.mem.eql(u8, t, "integer")) {
        node.min_int = intOrValue(model.mapGet(map, "min"));
        node.max_int = intOrValue(model.mapGet(map, "max"));
        if (model.mapGet(map, "values")) |vals| {
            const items = vals.data.array.items;
            const ptrs = try allocator.alloc(*const model.Value, items.len);
            for (items, 0..) |*item, i| ptrs[i] = item;
            node.values = ptrs;
        }
    } else if (std.mem.eql(u8, t, "decimal")) {
        if (model.mapGet(map, "min")) |v| {
            switch (try access.interpretDecimal(allocator, v.data.string)) {
                .success => |d| node.min_dec = d,
                .failure => {},
            }
        }
        if (model.mapGet(map, "max")) |v| {
            switch (try access.interpretDecimal(allocator, v.data.string)) {
                .success => |d| node.max_dec = d,
                .failure => {},
            }
        }
        node.min_excl = model.mapGet(map, "minExclusive") != null;
        node.max_excl = model.mapGet(map, "maxExclusive") != null;
        if (model.mapGet(map, "values")) |vals| {
            const items = vals.data.array.items;
            const ptrs = try allocator.alloc(*const model.Value, items.len);
            for (items, 0..) |*item, i| ptrs[i] = item;
            node.values = ptrs;
        }
    } else if (std.mem.eql(u8, t, "map")) {
        if (model.mapGet(map, "keyPattern")) |p| {
            node.key_pattern_text = p.data.string;
            const compiled = try pattern_mod.compilePattern(allocator, p.data.string);
            switch (compiled) {
                .success => |pat| node.key_pattern = pat,
                .failure => |d| node.key_pattern_error = d.reason,
            }
        }
        node.min_keys = countValue(model.mapGet(map, "minKeys"));
        node.max_keys = countValue(model.mapGet(map, "maxKeys"));
        if (model.mapGet(map, "rules")) |rules| node.rules = rules.data.array.items;
    } else if (std.mem.eql(u8, t, "array")) {
        node.min_items = countValue(model.mapGet(map, "minItems"));
        node.max_items = countValue(model.mapGet(map, "maxItems"));
        node.unique = model.mapGet(map, "unique") != null;
        if (model.mapGet(map, "uniqueKey")) |u| node.unique_key = u.data.string;
    } else if (std.mem.eql(u8, t, "ref")) {
        node.definition = model.mapGet(map, "definition").?.data.string;
    } else if (std.mem.eql(u8, t, "taggedUnion")) {
        node.discriminator = model.mapGet(map, "discriminator").?.data.string;
    }
    return node;
}

const BuildNodesResult = struct { root: *SchemaNode, defs: Defs };

fn buildNodes(allocator: std.mem.Allocator, doc: *const model.Value) !BuildNodesResult {
    var defs_list: std.ArrayList(Def) = .empty;
    var stack: std.ArrayList(*SchemaNode) = .empty;
    const root_value = model.mapGet(&doc.data.map, "root").?;
    const root = try buildNode(allocator, root_value, try pathWithKey(allocator, &.{}, "root"), false);
    try stack.append(allocator, root);
    if (model.mapGet(&doc.data.map, "definitions")) |definitions| {
        if (definitions.isMap()) {
            for (definitions.data.map.entries.items) |*entry| {
                var path_buf: [2]path_mod.Segment = .{ .{ .key = "definitions" }, .{ .key = entry.key } };
                const path = try allocator.dupe(path_mod.Segment, &path_buf);
                const node = try buildNode(allocator, &entry.value, path, false);
                try defs_list.append(allocator, .{ .name = entry.key, .node = node });
                try stack.append(allocator, node);
            }
        }
    }
    while (stack.pop()) |node| {
        const map = &node.value.data.map;
        if (std.mem.eql(u8, node.node_type, "map")) {
            if (model.mapGet(map, "keys")) |keys| {
                if (keys.isMap()) {
                    const keys_path = try pathWithKey(allocator, node.path, "keys");
                    var children: std.ArrayList(KeyNode) = .empty;
                    for (keys.data.map.entries.items) |*entry| {
                        const child = try buildNode(allocator, &entry.value, try pathWithKey(allocator, keys_path, entry.key), true);
                        try children.append(allocator, .{ .name = entry.key, .node = child });
                        try stack.append(allocator, child);
                    }
                    node.keys = try children.toOwnedSlice(allocator);
                }
            }
            if (model.mapGet(map, "otherKeys")) |other| {
                node.other_keys = try buildNode(allocator, other, try pathWithKey(allocator, node.path, "otherKeys"), false);
                try stack.append(allocator, node.other_keys.?);
            }
        } else if (std.mem.eql(u8, node.node_type, "array")) {
            node.items = try buildNode(allocator, model.mapGet(map, "items").?, try pathWithKey(allocator, node.path, "items"), false);
            try stack.append(allocator, node.items.?);
        } else if (std.mem.eql(u8, node.node_type, "taggedUnion")) {
            const cases_path = try pathWithKey(allocator, node.path, "cases");
            var children: std.ArrayList(CaseNode) = .empty;
            const cases_value = model.mapGet(map, "cases").?;
            for (cases_value.data.map.entries.items) |*entry| {
                const child = try buildNode(allocator, &entry.value, try pathWithKey(allocator, cases_path, entry.key), false);
                try children.append(allocator, .{ .name = entry.key, .node = child });
                try stack.append(allocator, child);
            }
            node.cases = try children.toOwnedSlice(allocator);
        } else if (std.mem.eql(u8, node.node_type, "kindUnion")) {
            for (KIND_ALTERNATIVES, 0..) |alt, idx| {
                if (model.mapGet(map, alt)) |child_val| {
                    const child = try buildNode(allocator, child_val, try pathWithKey(allocator, node.path, alt), false);
                    node.alts[idx] = child;
                    try stack.append(allocator, child);
                }
            }
        }
    }
    return .{ .root = root, .defs = .{ .entries = try defs_list.toOwnedSlice(allocator) } };
}

fn resolveNode(allocator: std.mem.Allocator, node_in: ?*SchemaNode, defs: *const Defs) ?*SchemaNode {
    var node = node_in;
    var seen: std.ArrayList(*SchemaNode) = .empty;
    defer seen.deinit(allocator);
    while (node) |n| {
        if (!std.mem.eql(u8, n.node_type, "ref")) return n;
        for (seen.items) |s| if (s == n) return null;
        seen.append(allocator, n) catch return null;
        node = defs.get(n.definition orelse return null);
    }
    return null;
}

fn walkChildren(allocator: std.mem.Allocator, node: *const SchemaNode) ![]const *SchemaNode {
    var out: std.ArrayList(*SchemaNode) = .empty;
    for (node.keys) |k| try out.append(allocator, k.node);
    if (node.other_keys) |o| try out.append(allocator, o);
    if (node.items) |it| try out.append(allocator, it);
    for (node.cases) |c| try out.append(allocator, c.node);
    for (node.alts) |alt| if (alt) |a| try out.append(allocator, a);
    return out.toOwnedSlice(allocator);
}

fn documentChildren(allocator: std.mem.Allocator, node: *const SchemaNode) ![]const *SchemaNode {
    var out: std.ArrayList(*SchemaNode) = .empty;
    for (node.value.data.map.entries.items) |*entry| {
        const kw = entry.key;
        if (std.mem.eql(u8, kw, "keys") and std.mem.eql(u8, node.node_type, "map")) {
            for (node.keys) |k| try out.append(allocator, k.node);
        } else if (std.mem.eql(u8, kw, "otherKeys") and std.mem.eql(u8, node.node_type, "map")) {
            if (node.other_keys) |o| try out.append(allocator, o);
        } else if (std.mem.eql(u8, kw, "items") and std.mem.eql(u8, node.node_type, "array")) {
            if (node.items) |it| try out.append(allocator, it);
        } else if (std.mem.eql(u8, kw, "cases") and std.mem.eql(u8, node.node_type, "taggedUnion")) {
            for (node.cases) |c| try out.append(allocator, c.node);
        } else if (std.mem.eql(u8, node.node_type, "kindUnion")) {
            if (altIndex(kw)) |idx| {
                if (node.alts[idx]) |a| try out.append(allocator, a);
            }
        }
    }
    return out.toOwnedSlice(allocator);
}

fn hasUnusableReference(allocator: std.mem.Allocator, node: *SchemaNode, defs: *const Defs) !bool {
    var seen = std.AutoHashMapUnmanaged(*SchemaNode, void){};
    var pending: std.ArrayList(*SchemaNode) = .empty;
    try pending.append(allocator, node);
    while (pending.pop()) |current| {
        if (seen.contains(current)) continue;
        try seen.put(allocator, current, {});
        if (resolveNode(allocator, current, defs) == null) return true;
        for (current.alts, 0..) |alt_opt, idx| {
            if (alt_opt) |alt| {
                const resolved = resolveNode(allocator, alt, defs);
                if (resolved == null or !isAlternativeType(KIND_ALTERNATIVES[idx], resolved.?.node_type)) return true;
            }
        }
        for (current.cases) |c| {
            const resolved = resolveNode(allocator, c.node, defs);
            if (resolved == null or !std.mem.eql(u8, resolved.?.node_type, "map")) return true;
        }
        for (try walkChildren(allocator, current)) |child| try pending.append(allocator, child);
        if (std.mem.eql(u8, current.node_type, "ref")) {
            if (defs.get(current.definition orelse "")) |target| try pending.append(allocator, target);
        }
    }
    return false;
}

// ---------------------------------------------------------------------------------------------
// Validation

const Validator = struct {
    allocator: std.mem.Allocator,
    defs: *const Defs,
    problems: std.ArrayList(diag.Problem) = .empty,
    interner: model.Interner,
    allowed: std.AutoHashMapUnmanaged(*SchemaNode, std.StringHashMapUnmanaged(void)) = .empty,
    path: std.ArrayList(path_mod.Segment) = .empty,

    fn init(allocator: std.mem.Allocator, defs: *const Defs) Validator {
        return .{ .allocator = allocator, .defs = defs, .interner = model.Interner.init(allocator) };
    }

    fn addCurrent(self: *Validator, category: []const u8, line: ?u32, column: ?u32, reason: []const u8) !void {
        const rendered = try path_mod.renderPath(self.allocator, self.path.items);
        try self.problems.append(self.allocator, .{ .category = category, .path = rendered, .line = line, .column = column, .reason = reason });
    }

    fn addAtKey(self: *Validator, category: []const u8, key: []const u8, line: ?u32, column: ?u32, reason: []const u8, at_key: bool) !void {
        try self.path.append(self.allocator, .{ .key = key });
        defer _ = self.path.pop();
        try self.addCurrent(category, line, if (at_key) null else column, reason);
    }

    fn addAtIndex(self: *Validator, category: []const u8, index: usize, line: ?u32, column: ?u32, reason: []const u8) !void {
        try self.path.append(self.allocator, .{ .index = index });
        defer _ = self.path.pop();
        try self.addCurrent(category, line, column, reason);
    }

    fn addAt(self: *Validator, category: []const u8, path: []const path_mod.Segment, line: ?u32, column: ?u32, reason: []const u8) !void {
        const rendered = try path_mod.renderPath(self.allocator, path);
        try self.problems.append(self.allocator, .{ .category = category, .path = rendered, .line = line, .column = column, .reason = reason });
    }

    fn select(self: *Validator, value: *const model.Value, node_in: *SchemaNode) !?*SchemaNode {
        var node = node_in;
        var seen: std.ArrayList(*SchemaNode) = .empty;
        defer seen.deinit(self.allocator);
        while (true) {
            for (seen.items) |s| if (s == node) return null;
            try seen.append(self.allocator, node);
            if (std.mem.eql(u8, node.node_type, "ref")) {
                node = self.defs.get(node.definition orelse return null) orelse return null;
                continue;
            }
            if (std.mem.eql(u8, node.node_type, "kindUnion")) {
                const idx = switch (value.data) {
                    .string => @as(usize, 0),
                    .map => @as(usize, 1),
                    .array => @as(usize, 2),
                    .null_value => @as(usize, 3),
                };
                const alt = node.alts[idx] orelse {
                    try self.addCurrent("WRONG_KIND", value.line, value.column, "no kindUnion alternative accepts this kind");
                    return null;
                };
                node = alt;
                continue;
            }
            if (std.mem.eql(u8, node.node_type, "taggedUnion")) {
                if (!value.isMap()) {
                    try self.addCurrent("WRONG_KIND", value.line, value.column, "a taggedUnion requires a map");
                    return null;
                }
                const disc = node.discriminator orelse return null;
                const member = model.mapGet(&value.data.map, disc) orelse {
                    try self.addAtKey("MISSING", disc, value.line, value.column, "missing discriminator", false);
                    return null;
                };
                if (!member.isString()) {
                    try self.addAtKey("WRONG_KIND", disc, member.line, member.column, "the discriminator must be a string", false);
                    return null;
                }
                const case_node = nodeCase(node, member.data.string) orelse {
                    var allowed: std.ArrayList(u8) = .empty;
                    for (node.cases, 0..) |c, i| {
                        if (i > 0) try allowed.appendSlice(self.allocator, ", ");
                        try allowed.appendSlice(self.allocator, c.name);
                    }
                    try self.addAtKey("NOT_ALLOWED", disc, member.line, member.column, "discriminator is not one of the allowed cases", false);
                    return null;
                };
                node = case_node;
                continue;
            }
            return node;
        }
    }

    fn comparisonKey(self: *Validator, value: *const model.Value, type_name: ?[]const u8) ![]const u8 {
        if (value.data == .string and type_name != null) {
            if (std.mem.eql(u8, type_name.?, "integer")) {
                switch (access.interpretInt64(value.data.string)) {
                    .success => |n| {
                        const dec = try access.decimalFromInt(self.allocator, n);
                        const s = try access.formatDecimal(self.allocator, dec);
                        return std.fmt.allocPrint(self.allocator, "i:{s}", .{s});
                    },
                    .failure => {},
                }
            } else if (std.mem.eql(u8, type_name.?, "decimal")) {
                switch (try access.interpretDecimal(self.allocator, value.data.string)) {
                    .success => |dec| {
                        const s = try access.formatDecimal(self.allocator, dec);
                        return std.fmt.allocPrint(self.allocator, "d:{s}", .{s});
                    },
                    .failure => {},
                }
            }
        }
        const id = try self.interner.ident(value);
        return std.fmt.allocPrint(self.allocator, "v:{d}", .{id});
    }

    fn allowedKeys(self: *Validator, node: *SchemaNode) !*std.StringHashMapUnmanaged(void) {
        if (self.allowed.getPtr(node)) |ptr| return ptr;
        var map = std.StringHashMapUnmanaged(void){};
        if (node.values) |vals| {
            for (vals) |v| {
                const key = try self.comparisonKey(v, node.node_type);
                try map.put(self.allocator, key, {});
            }
        }
        try self.allowed.put(self.allocator, node, map);
        return self.allowed.getPtr(node).?;
    }

    fn scalarType(self: *Validator, node: ?*SchemaNode) ?[]const u8 {
        const n = node orelse return null;
        const resolved = resolveNode(self.allocator, n, self.defs) orelse return null;
        if (isScalar(resolved.node_type)) return resolved.node_type;
        return null;
    }

    fn validateNode(self: *Validator, value: *const model.Value, node_in: *SchemaNode) anyerror!void {
        const node = (try self.select(value, node_in)) orelse return;
        const t = node.node_type;
        if (std.mem.eql(u8, t, "any")) return;
        if (std.mem.eql(u8, t, "null")) {
            if (!value.isNull()) try self.addCurrent("WRONG_KIND", value.line, value.column, "expected null");
            return;
        }
        if (isScalar(t)) {
            if (!value.isString()) {
                try self.addCurrent("WRONG_KIND", value.line, value.column, "expected a string");
                return;
            }
            try self.checkScalar(value, node);
            return;
        }
        if (std.mem.eql(u8, t, "map")) {
            if (!value.isMap()) {
                try self.addCurrent("WRONG_KIND", value.line, value.column, "expected a map");
                return;
            }
            try self.checkMap(value, node);
            return;
        }
        if (std.mem.eql(u8, t, "array")) {
            if (!value.isArray()) {
                try self.addCurrent("WRONG_KIND", value.line, value.column, "expected an array");
                return;
            }
            try self.checkArray(value, node);
            return;
        }
    }

    fn checkScalar(self: *Validator, value: *const model.Value, node: *SchemaNode) !void {
        const text = value.data.string;
        const t = node.node_type;
        if (std.mem.eql(u8, t, "integer")) {
            const number = switch (access.interpretInt64(text)) {
                .success => |n| n,
                .failure => |d| {
                    try self.addCurrent(d.category, value.line, value.column, "invalid integer");
                    return;
                },
            };
            if (node.min_int != null and number < node.min_int.?) {
                try self.addCurrent("OUT_OF_RANGE", value.line, value.column, "below the minimum");
            } else if (node.max_int != null and number > node.max_int.?) {
                try self.addCurrent("OUT_OF_RANGE", value.line, value.column, "above the maximum");
            }
            if (node.values != null) {
                const dec = try access.decimalFromInt(self.allocator, number);
                const s = try access.formatDecimal(self.allocator, dec);
                const key = try std.fmt.allocPrint(self.allocator, "i:{s}", .{s});
                const allowed = try self.allowedKeys(node);
                if (!allowed.contains(key)) try self.addCurrent("NOT_ALLOWED", value.line, value.column, "not one of the allowed values");
            }
            return;
        }
        if (std.mem.eql(u8, t, "decimal")) {
            const number = switch (try access.interpretDecimal(self.allocator, text)) {
                .success => |n| n,
                .failure => |d| {
                    try self.addCurrent(d.category, value.line, value.column, "invalid decimal");
                    return;
                },
            };
            if (node.min_dec != null and (access.decimalCompare(number, node.min_dec.?) < 0 or (node.min_excl and access.decimalCompare(number, node.min_dec.?) == 0))) {
                try self.addCurrent("OUT_OF_RANGE", value.line, value.column, "below the minimum");
            } else if (node.max_dec != null and (access.decimalCompare(number, node.max_dec.?) > 0 or (node.max_excl and access.decimalCompare(number, node.max_dec.?) == 0))) {
                try self.addCurrent("OUT_OF_RANGE", value.line, value.column, "above the maximum");
            }
            if (node.values != null) {
                const s = try access.formatDecimal(self.allocator, number);
                const key = try std.fmt.allocPrint(self.allocator, "d:{s}", .{s});
                const allowed = try self.allowedKeys(node);
                if (!allowed.contains(key)) try self.addCurrent("NOT_ALLOWED", value.line, value.column, "not one of the allowed values");
            }
            return;
        }
        if (std.mem.eql(u8, t, "boolean")) {
            if (!std.mem.eql(u8, text, "true") and !std.mem.eql(u8, text, "false")) {
                try self.addCurrent("INVALID_FORMAT", value.line, value.column, "not a boolean (true or false)");
            }
            return;
        }
        // string
        if (node.values != null) {
            const key = try self.comparisonKey(value, "string");
            const allowed = try self.allowedKeys(node);
            if (!allowed.contains(key)) try self.addCurrent("NOT_ALLOWED", value.line, value.column, "not one of the allowed values");
            return;
        }
        const length: i64 = @intCast(utf8.codepointCount(text) orelse text.len);
        if (node.min_length != null and length < node.min_length.?) {
            try self.addCurrent("INVALID_LENGTH", value.line, value.column, "shorter than minLength");
        } else if (node.max_length != null and length > node.max_length.?) {
            try self.addCurrent("INVALID_LENGTH", value.line, value.column, "longer than maxLength");
        }
        if (node.not_blank) {
            var all_blank = true;
            for (text) |b| {
                if (b != ' ' and b != '\t' and b != '\n' and b != '\r') {
                    all_blank = false;
                    break;
                }
            }
            if (all_blank) try self.addCurrent("BLANK", value.line, value.column, "must not be blank");
        }
        if (node.pattern) |*pat| {
            const matched = try pattern_mod.fullmatch(self.allocator, pat, text);
            if (!matched) try self.addCurrent("PATTERN_MISMATCH", value.line, value.column, "does not match pattern");
        }
    }

    fn uniqueMemberNode(self: *Validator, node_in: ?*SchemaNode, element: *const model.Value, name: []const u8) ?*SchemaNode {
        var node = node_in;
        var seen: std.ArrayList(*SchemaNode) = .empty;
        defer seen.deinit(self.allocator);
        while (node) |n| {
            for (seen.items) |s| if (s == n) return null;
            seen.append(self.allocator, n) catch return null;
            if (std.mem.eql(u8, n.node_type, "ref")) {
                node = self.defs.get(n.definition orelse return null);
            } else if (std.mem.eql(u8, n.node_type, "kindUnion")) {
                node = n.alts[1];
            } else if (std.mem.eql(u8, n.node_type, "taggedUnion")) {
                if (!element.isMap()) return null;
                const disc = model.mapGet(&element.data.map, n.discriminator orelse return null) orelse return null;
                if (!disc.isString()) return null;
                node = nodeCase(n, disc.data.string);
            } else break;
        }
        const n = node orelse return null;
        if (!std.mem.eql(u8, n.node_type, "map")) return null;
        return nodeKey(n, name) orelse n.other_keys;
    }

    fn checkArray(self: *Validator, value: *const model.Value, node: *SchemaNode) !void {
        const items = value.data.array.items;
        for (items, 0..) |*element, index| {
            try self.path.append(self.allocator, .{ .index = index });
            defer _ = self.path.pop();
            try self.validateNode(element, node.items.?);
        }
        const count: i64 = @intCast(items.len);
        if (node.min_items != null and count < node.min_items.?) {
            try self.addCurrent("INVALID_SIZE", value.line, value.column, "fewer than minItems");
        } else if (node.max_items != null and count > node.max_items.?) {
            try self.addCurrent("INVALID_SIZE", value.line, value.column, "more than maxItems");
        }
        if (node.unique) {
            const type_name = self.scalarType(node.items);
            var seen = std.StringHashMapUnmanaged(void){};
            for (items, 0..) |*element, index| {
                const key = try self.comparisonKey(element, type_name);
                if (seen.contains(key)) {
                    try self.addAtIndex("DUPLICATE", index, element.line, element.column, "duplicates an earlier element");
                } else {
                    try seen.put(self.allocator, key, {});
                }
            }
        } else if (node.unique_key) |name| {
            var seen = std.StringHashMapUnmanaged(void){};
            for (items, 0..) |*element, index| {
                if (!element.isMap()) continue;
                const member_val = model.mapGet(&element.data.map, name) orelse continue;
                const member_node = self.uniqueMemberNode(node.items, element, name);
                const type_name = self.scalarType(member_node);
                const key = try self.comparisonKey(member_val, type_name);
                if (seen.contains(key)) {
                    try self.addAtIndex("DUPLICATE", index, element.line, element.column, "duplicates the unique key of an earlier element");
                } else {
                    try seen.put(self.allocator, key, {});
                }
            }
        }
    }

    fn checkMap(self: *Validator, value: *const model.Value, node: *SchemaNode) !void {
        for (value.data.map.entries.items) |*entry| {
            const key = entry.key;
            const child = &entry.value;
            const member = nodeKey(node, key);
            if (member) |m| {
                try self.path.append(self.allocator, .{ .key = key });
                defer _ = self.path.pop();
                try self.validateNode(child, m);
            } else if (node.other_keys) |other| {
                try self.path.append(self.allocator, .{ .key = key });
                defer _ = self.path.pop();
                if (node.key_pattern) |*kp| {
                    if (!(try pattern_mod.fullmatch(self.allocator, kp, key))) {
                        try self.addCurrent("PATTERN_MISMATCH", child.line, null, "key does not match keyPattern");
                    }
                }
                try self.validateNode(child, other);
            } else {
                try self.path.append(self.allocator, .{ .key = key });
                defer _ = self.path.pop();
                try self.addCurrent("UNKNOWN_KEY", child.line, null, "key is not declared");
            }
        }
        for (node.keys) |k| {
            if (!k.node.optional and model.mapGet(&value.data.map, k.name) == null) {
                try self.path.append(self.allocator, .{ .key = k.name });
                defer _ = self.path.pop();
                try self.addCurrent("MISSING", value.line, value.column, "required member is absent");
            }
        }
        const count: i64 = @intCast(value.data.map.entries.items.len);
        if (node.min_keys != null and count < node.min_keys.?) {
            try self.addCurrent("INVALID_SIZE", value.line, value.column, "fewer than minKeys");
        } else if (node.max_keys != null and count > node.max_keys.?) {
            try self.addCurrent("INVALID_SIZE", value.line, value.column, "more than maxKeys");
        }
        for (node.rules) |*rule| try self.checkRule(rule, value, node);
    }

    fn checkRule(self: *Validator, rule: *const model.Value, value: *const model.Value, node: *SchemaNode) !void {
        const e = &rule.data.map;
        const name = model.mapGet(e, "rule").?.data.string;
        if (std.mem.eql(u8, name, "memberOf")) {
            const key_name = model.mapGet(e, "key").?.data.string;
            const array_name = model.mapGet(e, "array").?.data.string;
            const key_value = model.mapGet(&value.data.map, key_name) orelse return;
            const array_value = model.mapGet(&value.data.map, array_name) orelse return;
            if (!array_value.isArray()) return;
            const type_name = self.scalarType(nodeKey(node, key_name));
            const wanted = try self.comparisonKey(key_value, type_name);
            for (array_value.data.array.items) |*element| {
                const got = try self.comparisonKey(element, type_name);
                if (std.mem.eql(u8, got, wanted)) return;
            }
            try self.addAtKey("RULE_VIOLATION", key_name, key_value.line, key_value.column, "memberOf: member is not an element of the array", false);
            return;
        }
        const keys_value = model.mapGet(e, "keys").?;
        const names = keys_value.data.array.items;
        var present: usize = 0;
        for (names) |*item| {
            if (model.mapGet(&value.data.map, item.data.string) != null) present += 1;
        }
        var ok = true;
        if (std.mem.eql(u8, name, "exactlyOne")) {
            ok = present == 1;
        } else if (std.mem.eql(u8, name, "atMostOne")) {
            ok = present <= 1;
        } else if (std.mem.eql(u8, name, "allOrNone")) {
            ok = present == 0 or present == names.len;
        } else if (std.mem.eql(u8, name, "requires")) {
            const key_name = model.mapGet(e, "key").?.data.string;
            ok = model.mapGet(&value.data.map, key_name) == null or present == names.len;
        }
        if (!ok) try self.addCurrent("RULE_VIOLATION", value.line, value.column, "rule on keys is violated");
    }
};

pub fn validate(allocator: std.mem.Allocator, schema: *const Schema, document: *const model.Value) ![]diag.Problem {
    var validator = Validator.init(allocator, &schema.defs);
    try validator.validateNode(document, schema.root);
    return validator.problems.toOwnedSlice(allocator);
}

// ---------------------------------------------------------------------------------------------
// Defaults

const Filler = struct {
    allocator: std.mem.Allocator,
    defs: *const Defs,

    fn select(self: *Filler, value: *const model.Value, node_in: ?*SchemaNode) ?*SchemaNode {
        var node = node_in;
        var seen: std.ArrayList(*SchemaNode) = .empty;
        defer seen.deinit(self.allocator);
        while (node) |n| {
            for (seen.items) |s| if (s == n) return null;
            seen.append(self.allocator, n) catch return null;
            if (std.mem.eql(u8, n.node_type, "ref")) {
                node = self.defs.get(n.definition orelse return null);
            } else if (std.mem.eql(u8, n.node_type, "kindUnion")) {
                const idx = switch (value.data) {
                    .string => @as(usize, 0),
                    .map => @as(usize, 1),
                    .array => @as(usize, 2),
                    .null_value => @as(usize, 3),
                };
                node = n.alts[idx];
            } else if (std.mem.eql(u8, n.node_type, "taggedUnion")) {
                if (!value.isMap()) return null;
                const disc = model.mapGet(&value.data.map, n.discriminator orelse return null) orelse return null;
                if (!disc.isString()) return null;
                node = nodeCase(n, disc.data.string);
            } else return n;
        }
        return null;
    }

    fn fill(self: *Filler, value: *const model.Value, node: ?*SchemaNode) anyerror!model.Value {
        const resolved = self.select(value, node) orelse return value.*;
        if (std.mem.eql(u8, resolved.node_type, "map") and value.isMap()) {
            var out: model.Map = .{};
            for (value.data.map.entries.items) |*entry| {
                var member = nodeKey(resolved, entry.key);
                if (member == null) member = resolved.other_keys;
                if (member) |m| {
                    const child = try self.fill(&entry.value, m);
                    try out.entries.append(self.allocator, .{ .key = entry.key, .value = child });
                } else {
                    try out.entries.append(self.allocator, .{ .key = entry.key, .value = entry.value });
                }
            }
            for (resolved.keys) |k| {
                if (model.mapGet(&value.data.map, k.name) == null and k.node.optional and k.node.default != null) {
                    const inserted = try model.cloneWithoutLocation(self.allocator, k.node.default.?);
                    const filled = try self.fill(&inserted, k.node);
                    try out.entries.append(self.allocator, .{ .key = k.name, .value = filled });
                }
            }
            return .{ .data = .{ .map = out }, .line = value.line, .column = value.column };
        }
        if (std.mem.eql(u8, resolved.node_type, "array") and value.isArray()) {
            var items: std.ArrayList(model.Value) = .empty;
            for (value.data.array.items) |*child| {
                try items.append(self.allocator, try self.fill(child, resolved.items));
            }
            return .{ .data = .{ .array = items }, .line = value.line, .column = value.column };
        }
        return value.*;
    }
};

pub fn applyDefaults(allocator: std.mem.Allocator, schema: *const Schema, document: *const model.Value, options: diag.Options) !ApplyDefaultsResult {
    const max_depth = switch (model.resolveMaxDepth(options)) {
        .ok => |d| d,
        .invalid => return .{ .configuration = .{ .category = "INVALID_CONFIGURATION", .reason = "max_depth must be an integer from 0 to 256" } },
    };
    const problems = try validate(allocator, schema, document);
    if (problems.len > 0) return .{ .validation_problems = problems };
    var filler = Filler{ .allocator = allocator, .defs = &schema.defs };
    const result = try filler.fill(document, schema.root);
    const depth = try model.treeDepth(allocator, &result);
    if (depth > max_depth) {
        return .{ .write_error = .{ .category = "RESOURCE_LIMIT_EXCEEDED", .reason = "filled result exceeds the nesting limit" } };
    }
    return .{ .success = result };
}

// ---------------------------------------------------------------------------------------------
// Loading (SCHEMA_SPEC §11)

const Loader = struct {
    allocator: std.mem.Allocator,
    root: *SchemaNode,
    defs: *const Defs,
    problems: std.ArrayList(diag.Problem) = .empty,

    fn problemAt(self: *Loader, category: []const u8, path: []const path_mod.Segment, value: *const model.Value, reason: []const u8) !diag.Problem {
        return .{
            .category = category,
            .path = try path_mod.renderPath(self.allocator, path),
            .line = value.line,
            .column = value.column,
            .reason = reason,
        };
    }

    fn appendProblemAtNode(self: *Loader, category: []const u8, node: *const SchemaNode, value: *const model.Value, reason: []const u8) !void {
        try self.problems.append(self.allocator, try self.problemAt(category, node.path, value, reason));
    }

    fn run(self: *Loader, doc: *const model.Value) ![]diag.Problem {
        var visited_defs = std.StringHashMapUnmanaged(void){};
        for (doc.data.map.entries.items) |*entry| {
            if (std.mem.eql(u8, entry.key, "root")) {
                try self.walk(self.root, &visited_defs);
            } else if (std.mem.eql(u8, entry.key, "definitions")) {
                for (self.defs.entries) |def| {
                    if (!visited_defs.contains(def.name)) {
                        try visited_defs.put(self.allocator, def.name, {});
                        try self.walk(def.node, &visited_defs);
                    }
                }
            }
        }
        try self.unusedPass();
        try self.circularPass();
        return self.problems.toOwnedSlice(self.allocator);
    }

    fn walk(self: *Loader, start: *SchemaNode, visited_defs: *std.StringHashMapUnmanaged(void)) !void {
        var stack: std.ArrayList(*SchemaNode) = .empty;
        try stack.append(self.allocator, start);
        while (stack.pop()) |node| {
            if (try self.checkNode(node)) |found| try self.problems.append(self.allocator, found);
            var children: std.ArrayList(*SchemaNode) = .empty;
            try children.appendSlice(self.allocator, try walkChildren(self.allocator, node));
            if (std.mem.eql(u8, node.node_type, "ref")) {
                if (node.definition) |def_name| {
                    if (self.defs.get(def_name)) |target| {
                        if (!visited_defs.contains(def_name)) {
                            try visited_defs.put(self.allocator, def_name, {});
                            try children.append(self.allocator, target);
                        }
                    }
                }
            }
            var i = children.items.len;
            while (i > 0) {
                i -= 1;
                try stack.append(self.allocator, children.items[i]);
            }
        }
    }

    fn checkNode(self: *Loader, node: *SchemaNode) !?diag.Problem {
        if (try self.checkConstraints(node)) |p| return p;
        if (try self.checkPatterns(node)) |p| return p;
        if (try self.checkTaggedUnion(node)) |p| return p;
        if (try self.checkKindUnion(node)) |p| return p;
        if (try self.checkRef(node)) |p| return p;
        if (try self.checkRoot(node)) |p| return p;
        if (try self.checkDefault(node)) |p| return p;
        if (try self.checkRules(node)) |p| return p;
        return null;
    }

    fn constraintCombines(node: *const SchemaNode, kw: []const u8) bool {
        const t = node.node_type;
        if (std.mem.eql(u8, t, "string")) return std.mem.eql(u8, kw, "minLength") or std.mem.eql(u8, kw, "maxLength") or std.mem.eql(u8, kw, "notBlank") or std.mem.eql(u8, kw, "pattern");
        if (std.mem.eql(u8, t, "integer")) return std.mem.eql(u8, kw, "min") or std.mem.eql(u8, kw, "max");
        if (std.mem.eql(u8, t, "decimal")) return std.mem.eql(u8, kw, "min") or std.mem.eql(u8, kw, "max") or std.mem.eql(u8, kw, "minExclusive") or std.mem.eql(u8, kw, "maxExclusive");
        return false;
    }

    fn checkConstraints(self: *Loader, node: *SchemaNode) !?diag.Problem {
        const map = &node.value.data.map;
        const bad = struct {
            fn make(l: *Loader, n: *SchemaNode, reason: []const u8) !?diag.Problem {
                return try l.problemAt("INVALID_CONSTRAINT", n.path, n.value, reason);
            }
        }.make;
        if (model.mapGet(map, "values") != null) {
            for (map.entries.items) |*entry| {
                if (constraintCombines(node, entry.key)) {
                    return try bad(self, node, "values cannot be combined with another constraint");
                }
            }
        }
        if (node.min_length != null and node.max_length != null and node.min_length.? > node.max_length.?) {
            return try bad(self, node, "minLength is greater than maxLength");
        }
        if (std.mem.eql(u8, node.node_type, "integer") and node.min_int != null and node.max_int != null and node.min_int.? > node.max_int.?) {
            return try bad(self, node, "min is greater than max");
        }
        if (std.mem.eql(u8, node.node_type, "decimal") and node.min_dec != null and node.max_dec != null) {
            const c = access.decimalCompare(node.min_dec.?, node.max_dec.?);
            if (c > 0 or (c == 0 and (node.min_excl or node.max_excl))) {
                return try bad(self, node, "min and max leave an empty range");
            }
        }
        if (node.min_keys != null and node.max_keys != null and node.min_keys.? > node.max_keys.?) {
            return try bad(self, node, "minKeys is greater than maxKeys");
        }
        if (node.min_items != null and node.max_items != null and node.min_items.? > node.max_items.?) {
            return try bad(self, node, "minItems is greater than maxItems");
        }
        if (std.mem.eql(u8, node.node_type, "decimal") and ((node.min_excl and node.min_dec == null) or (node.max_excl and node.max_dec == null))) {
            return try bad(self, node, "an exclusive flag requires its bound");
        }
        if (std.mem.eql(u8, node.node_type, "map") and node.key_pattern_text != null and node.other_keys == null) {
            return try bad(self, node, "keyPattern requires otherKeys");
        }
        if (std.mem.eql(u8, node.node_type, "array") and node.unique and node.unique_key != null) {
            return try bad(self, node, "unique and uniqueKey cannot both appear");
        }
        if (!node.member and (model.mapGet(map, "optional") != null or model.mapGet(map, "default") != null)) {
            return try bad(self, node, "optional and default are allowed only on a member node");
        }
        if (model.mapGet(map, "default") != null and model.mapGet(map, "optional") == null) {
            return try bad(self, node, "default requires optional : true");
        }
        if (node.values) |vals| {
            var keyer = Validator.init(self.allocator, self.defs);
            var seen = std.StringHashMapUnmanaged(void){};
            for (vals) |item| {
                const key = try keyer.comparisonKey(item, node.node_type);
                if (seen.contains(key)) return try bad(self, node, "values holds two equal entries");
                try seen.put(self.allocator, key, {});
            }
        }
        return null;
    }

    fn checkPatterns(self: *Loader, node: *SchemaNode) !?diag.Problem {
        const map = &node.value.data.map;
        if (std.mem.eql(u8, node.node_type, "string") and node.pattern_error != null) {
            const p = model.mapGet(map, "pattern").?;
            return try self.problemAt("INVALID_PATTERN", try pathWithKey(self.allocator, node.path, "pattern"), p, "not a valid I-Regexp");
        }
        if (std.mem.eql(u8, node.node_type, "map") and node.key_pattern_error != null) {
            const p = model.mapGet(map, "keyPattern").?;
            return try self.problemAt("INVALID_PATTERN", try pathWithKey(self.allocator, node.path, "keyPattern"), p, "not a valid I-Regexp");
        }
        return null;
    }

    fn checkTaggedUnion(self: *Loader, node: *SchemaNode) !?diag.Problem {
        if (!std.mem.eql(u8, node.node_type, "taggedUnion")) return null;
        const disc = node.discriminator.?;
        for (node.cases) |case| {
            const resolved = resolveNode(self.allocator, case.node, self.defs) orelse continue;
            var usable = false;
            if (std.mem.eql(u8, resolved.node_type, "map")) {
                if (nodeKey(resolved, disc)) |member| {
                    if (!member.optional) {
                        const member_resolved = resolveNode(self.allocator, member, self.defs);
                        usable = member_resolved == null or std.mem.eql(u8, member_resolved.?.node_type, "string");
                    }
                }
            }
            if (!usable) {
                return try self.problemAt("INVALID_CONSTRAINT", case.node.path, case.node.value, "case must be a map declaring the discriminator as a required string member");
            }
        }
        return null;
    }

    fn checkKindUnion(self: *Loader, node: *SchemaNode) !?diag.Problem {
        if (!std.mem.eql(u8, node.node_type, "kindUnion")) return null;
        var count: usize = 0;
        for (node.alts) |alt| if (alt != null) {
            count += 1;
        };
        if (count < 2) return try self.problemAt("INVALID_CONSTRAINT", node.path, node.value, "a kindUnion declares at least two alternatives");
        for (node.alts, 0..) |alt_opt, idx| {
            if (alt_opt) |child| {
                const resolved = resolveNode(self.allocator, child, self.defs) orelse continue;
                if (!isAlternativeType(KIND_ALTERNATIVES[idx], resolved.node_type)) {
                    return try self.problemAt("INVALID_CONSTRAINT", child.path, child.value, "the kindUnion alternative has the wrong kind of node");
                }
            }
        }
        return null;
    }

    fn checkRef(self: *Loader, node: *SchemaNode) !?diag.Problem {
        if (std.mem.eql(u8, node.node_type, "ref") and self.defs.get(node.definition orelse "") == null) {
            const type_val = model.mapGet(&node.value.data.map, "type").?;
            return try self.problemAt("UNKNOWN_DEFINITION", try pathWithKey(self.allocator, node.path, "type"), type_val, "no definition with this name");
        }
        return null;
    }

    fn checkRoot(self: *Loader, node: *SchemaNode) !?diag.Problem {
        if (node != self.root) return null;
        const resolved = resolveNode(self.allocator, node, self.defs) orelse return null;
        if (!std.mem.eql(u8, resolved.node_type, "map") and !std.mem.eql(u8, resolved.node_type, "taggedUnion")) {
            return try self.problemAt("INVALID_ROOT", node.path, node.value, "root must resolve to a map or taggedUnion node");
        }
        return null;
    }

    fn checkDefault(self: *Loader, node: *SchemaNode) !?diag.Problem {
        if (!node.member or node.default == null) return null;
        const member = resolveNode(self.allocator, node, self.defs) orelse return null;
        if (try hasUnusableReference(self.allocator, member, self.defs)) return null;
        const default_path = try pathWithKey(self.allocator, node.path, "default");
        var validator = Validator.init(self.allocator, self.defs);
        try validator.path.appendSlice(self.allocator, default_path);
        try validator.validateNode(node.default.?, node);
        if (validator.problems.items.len > 0) {
            return try self.problemAt("INVALID_DEFAULT", default_path, node.default.?, "default does not satisfy its node");
        }
        return null;
    }

    fn checkRules(self: *Loader, node: *SchemaNode) !?diag.Problem {
        if (!std.mem.eql(u8, node.node_type, "map")) return null;
        for (node.rules, 0..) |*rule, index| {
            if (ruleFault(self, rule, node)) |reason| {
                const base = try pathWithKey(self.allocator, node.path, "rules");
                const rule_path = try pathWithIndex(self.allocator, base, index);
                return try self.problemAt("INVALID_RULE", rule_path, rule, reason);
            }
        }
        return null;
    }

    fn ruleFault(self: *Loader, rule: *const model.Value, node: *SchemaNode) ?[]const u8 {
        const map = &rule.data.map;
        const name = model.mapGet(map, "rule").?.data.string;
        if (std.mem.eql(u8, name, "memberOf")) {
            const key_name = model.mapGet(map, "key").?.data.string;
            const array_name = model.mapGet(map, "array").?.data.string;
            const key_node_orig = nodeKey(node, key_name) orelse return "memberOf names a key that is not a declared member";
            const array_node_orig = nodeKey(node, array_name) orelse return "memberOf names a key that is not a declared member";
            if (std.mem.eql(u8, key_name, array_name)) return "memberOf repeats a member";
            const key_node = resolveNode(self.allocator, key_node_orig, self.defs) orelse return null;
            const array_node = resolveNode(self.allocator, array_node_orig, self.defs) orelse return null;
            if (!isScalar(key_node.node_type)) return "memberOf key must be a scalar member";
            if (!std.mem.eql(u8, array_node.node_type, "array")) return "memberOf array must be an array member";
            const item_node = resolveNode(self.allocator, array_node.items, self.defs) orelse return null;
            if (!std.mem.eql(u8, item_node.node_type, key_node.node_type)) return "memberOf array items must have the type of the key member";
            return null;
        }
        const names_value = model.mapGet(map, "keys").?;
        const names = names_value.data.array.items;
        if (std.mem.eql(u8, name, "requires")) {
            const key_name = model.mapGet(map, "key").?.data.string;
            if (nodeKey(node, key_name) == null) return "requires names a key that is not a declared member";
        }
        var seen = std.StringHashMapUnmanaged(void){};
        for (names) |*item| {
            const n = item.data.string;
            if (nodeKey(node, n) == null) return "rule names a key that is not a declared member";
            if (seen.contains(n)) return "rule repeats a member";
            seen.put(self.allocator, n, {}) catch {};
        }
        if ((std.mem.eql(u8, name, "exactlyOne") or std.mem.eql(u8, name, "atMostOne") or std.mem.eql(u8, name, "allOrNone")) and names.len < 2) {
            return "rule needs at least two members";
        }
        for (names) |*item| {
            const member = nodeKey(node, item.data.string).?;
            if (!member.optional) return "rule names a member that is not optional";
        }
        return null;
    }

    fn reachable(self: *Loader) !std.StringHashMapUnmanaged(void) {
        var reached = std.StringHashMapUnmanaged(void){};
        var seen_nodes = std.AutoHashMapUnmanaged(*SchemaNode, void){};
        var stack: std.ArrayList(*SchemaNode) = .empty;
        try stack.append(self.allocator, self.root);
        while (stack.pop()) |node| {
            if (seen_nodes.contains(node)) continue;
            try seen_nodes.put(self.allocator, node, {});
            for (try walkChildren(self.allocator, node)) |child| try stack.append(self.allocator, child);
            if (std.mem.eql(u8, node.node_type, "ref")) {
                if (node.definition) |def_name| {
                    if (self.defs.get(def_name)) |target| {
                        if (!reached.contains(def_name)) {
                            try reached.put(self.allocator, def_name, {});
                            try stack.append(self.allocator, target);
                        }
                    }
                }
            }
        }
        return reached;
    }

    fn unusedPass(self: *Loader) !void {
        const reached = try self.reachable();
        for (self.defs.entries) |def| {
            if (!reached.contains(def.name)) {
                try self.problems.append(self.allocator, try self.problemAt("UNUSED_DEFINITION", def.node.path, def.node.value, "definition is not reachable from root"));
            }
        }
    }

    fn circularPass(self: *Loader) !void {
        const names = self.defs.entries;
        const count = names.len;
        if (count == 0) return;
        const edges = try self.allocator.alloc(std.ArrayList(usize), count);
        for (edges) |*e| e.* = .empty;
        for (names, 0..) |def, idx| {
            var stack: std.ArrayList(*SchemaNode) = .empty;
            try stack.append(self.allocator, def.node);
            while (stack.pop()) |node| {
                if (std.mem.eql(u8, node.node_type, "ref")) {
                    for (names, 0..) |target_def, target_idx| {
                        if (node.definition != null and std.mem.eql(u8, target_def.name, node.definition.?)) {
                            try edges[idx].append(self.allocator, target_idx);
                        }
                    }
                } else if (std.mem.eql(u8, node.node_type, "taggedUnion")) {
                    for (node.cases) |c| try stack.append(self.allocator, c.node);
                } else if (std.mem.eql(u8, node.node_type, "kindUnion")) {
                    for (node.alts) |alt| if (alt) |a| try stack.append(self.allocator, a);
                }
            }
        }
        const index_of = try self.allocator.alloc(?usize, count);
        @memset(index_of, null);
        const low = try self.allocator.alloc(usize, count);
        @memset(low, 0);
        const on_stack = try self.allocator.alloc(bool, count);
        @memset(on_stack, false);
        var stack: std.ArrayList(usize) = .empty;
        var counter: usize = 0;
        var components: std.ArrayList([]usize) = .empty;
        const Work = struct { node: usize, edge: usize };
        var work: std.ArrayList(Work) = .empty;
        var root_idx: usize = 0;
        while (root_idx < count) : (root_idx += 1) {
            if (index_of[root_idx] != null) continue;
            index_of[root_idx] = counter;
            low[root_idx] = counter;
            counter += 1;
            try stack.append(self.allocator, root_idx);
            on_stack[root_idx] = true;
            try work.append(self.allocator, .{ .node = root_idx, .edge = 0 });
            while (work.items.len > 0) {
                const top = &work.items[work.items.len - 1];
                const node_idx = top.node;
                if (top.edge < edges[node_idx].items.len) {
                    const target = edges[node_idx].items[top.edge];
                    top.edge += 1;
                    if (index_of[target] == null) {
                        index_of[target] = counter;
                        low[target] = counter;
                        counter += 1;
                        try stack.append(self.allocator, target);
                        on_stack[target] = true;
                        try work.append(self.allocator, .{ .node = target, .edge = 0 });
                    } else if (on_stack[target]) {
                        low[node_idx] = @min(low[node_idx], index_of[target].?);
                    }
                    continue;
                }
                _ = work.pop();
                if (work.items.len > 0) {
                    const parent = work.items[work.items.len - 1].node;
                    low[parent] = @min(low[parent], low[node_idx]);
                }
                if (low[node_idx] == index_of[node_idx].?) {
                    var component: std.ArrayList(usize) = .empty;
                    while (true) {
                        const item = stack.pop().?;
                        on_stack[item] = false;
                        try component.append(self.allocator, item);
                        if (item == node_idx) break;
                    }
                    try components.append(self.allocator, try component.toOwnedSlice(self.allocator));
                }
            }
        }
        var cycles: std.ArrayList([]usize) = .empty;
        for (components.items) |comp| {
            var is_cycle = comp.len > 1;
            if (!is_cycle) {
                const only = comp[0];
                for (edges[only].items) |target| if (target == only) {
                    is_cycle = true;
                };
            }
            if (is_cycle) {
                std.mem.sort(usize, comp, {}, std.sort.asc(usize));
                try cycles.append(self.allocator, comp);
            }
        }
        std.mem.sort([]usize, cycles.items, {}, struct {
            fn lessThan(_: void, a: []usize, b: []usize) bool {
                return a[0] < b[0];
            }
        }.lessThan);
        for (cycles.items) |comp| {
            var members = std.StringHashMapUnmanaged(void){};
            for (comp) |idx| try members.put(self.allocator, names[idx].name, {});
            const first = names[comp[0]].node;
            const ref_node = try self.firstRefInDocumentOrder(first, &members);
            const type_val = model.mapGet(&ref_node.value.data.map, "type").?;
            try self.problems.append(self.allocator, try self.problemAt(
                "CIRCULAR_DEFINITION",
                try pathWithKey(self.allocator, ref_node.path, "type"),
                type_val,
                "definitions refer to each other without consuming data",
            ));
        }
    }

    fn firstRefInDocumentOrder(self: *Loader, start: *SchemaNode, members: *const std.StringHashMapUnmanaged(void)) !*SchemaNode {
        var stack: std.ArrayList(*SchemaNode) = .empty;
        try stack.append(self.allocator, start);
        while (stack.pop()) |node| {
            if (std.mem.eql(u8, node.node_type, "ref")) {
                if (node.definition) |def_name| {
                    if (members.contains(def_name)) return node;
                }
            }
            const children = try documentChildren(self.allocator, node);
            var i = children.len;
            while (i > 0) {
                i -= 1;
                try stack.append(self.allocator, children[i]);
            }
        }
        return start;
    }
};

var META_INITIALIZED: bool = false;
var META_ARENA: std.heap.ArenaAllocator = undefined;
var META_SCHEMA: Schema = undefined;

fn metaSchema() !*const Schema {
    if (!META_INITIALIZED) {
        META_ARENA = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        const allocator = META_ARENA.allocator();
        const parsed = try parser.parseOne(allocator, META_SCHEMA_TEXT, .{});
        switch (parsed) {
            .failure => return error.InvalidMetaSchema,
            .success => |docs| {
                const doc = docs[0];
                const built = try buildNodes(allocator, &doc);
                META_SCHEMA = .{ .root = built.root, .defs = built.defs };
                META_INITIALIZED = true;
            },
        }
    }
    return &META_SCHEMA;
}

pub fn loadSchemaDocument(allocator: std.mem.Allocator, doc: *const model.Value) !LoadSchemaResult {
    if (!doc.isMap()) return .{ .parse_error = .{ .category = "INVALID_SCHEMA_DOCUMENT", .reason = "a schema document is a map" } };
    const version = model.mapGet(&doc.data.map, "riffleSchema");
    if (version == null) {
        const path = try pathWithKey(allocator, &.{}, "riffleSchema");
        const rendered = try path_mod.renderPath(allocator, path);
        const problems = try allocator.alloc(diag.Problem, 1);
        problems[0] = .{ .category = "MISSING", .path = rendered, .line = doc.line, .column = doc.column, .reason = "the schema has no riffleSchema key" };
        return .{ .schema_error = problems };
    }
    if (!version.?.isString() or !std.mem.eql(u8, version.?.data.string, "0.1.0")) {
        const path = try pathWithKey(allocator, &.{}, "riffleSchema");
        const rendered = try path_mod.renderPath(allocator, path);
        const problems = try allocator.alloc(diag.Problem, 1);
        problems[0] = .{ .category = "UNSUPPORTED_VERSION", .path = rendered, .line = version.?.line, .column = version.?.column, .reason = "riffleSchema must be the string 0.1.0" };
        return .{ .schema_error = problems };
    }
    const meta = try metaSchema();
    const problems = try validate(allocator, meta, doc);
    if (problems.len > 0) return .{ .schema_error = problems };
    const built = try buildNodes(allocator, doc);
    var loader = Loader{ .allocator = allocator, .root = built.root, .defs = &built.defs };
    const loader_problems = try loader.run(doc);
    if (loader_problems.len > 0) return .{ .schema_error = loader_problems };
    return .{ .success = .{ .root = built.root, .defs = built.defs } };
}

pub fn loadSchema(allocator: std.mem.Allocator, data: []const u8, options: diag.Options) !LoadSchemaResult {
    const parsed = try parser.parseOne(allocator, data, options);
    switch (parsed) {
        .failure => |d| return .{ .parse_error = d },
        .success => |docs| return loadSchemaDocument(allocator, &docs[0]),
    }
}

pub const ParseWithSchemaResult = union(enum) {
    success: model.Value,
    parse_error: diag.Diagnostic,
    validation_problems: []diag.Problem,
};

pub fn parseWithSchema(allocator: std.mem.Allocator, data: []const u8, schema: *const Schema, options: diag.Options) !ParseWithSchemaResult {
    const parsed = try parser.parseOne(allocator, data, options);
    const doc = switch (parsed) {
        .failure => |d| return .{ .parse_error = d },
        .success => |docs| docs[0],
    };
    const problems = try validate(allocator, schema, &doc);
    if (problems.len > 0) return .{ .validation_problems = problems };
    return .{ .success = doc };
}

fn resolvePolicy(allocator: std.mem.Allocator, documents: []const model.Value, policies_in: Policy) !union(enum) { ok: []const *const Schema, configuration: diag.Diagnostic } {
    if (documents.len == 0) return .{ .configuration = .{ .category = "INVALID_CONFIGURATION", .reason = "a stream has at least one document" } };
    var resolved: std.ArrayList(*const Schema) = .empty;
    switch (policies_in) {
        .uniform => |schema| {
            for (documents) |_| try resolved.append(allocator, schema);
        },
        .list => |list| {
            if (list.len != documents.len) return .{ .configuration = .{ .category = "INVALID_CONFIGURATION", .reason = "the schema sequence length differs from the document count" } };
            for (list) |schema| try resolved.append(allocator, schema);
        },
        .selector => |selector| {
            for (documents, 0..) |*doc, index| {
                const schema = selector.func(selector.context, index, doc) orelse {
                    return .{ .configuration = .{ .category = "INVALID_CONFIGURATION", .reason = "the schema selector did not return a Schema" } };
                };
                try resolved.append(allocator, schema);
            }
        },
    }
    return .{ .ok = try resolved.toOwnedSlice(allocator) };
}

pub fn validateDocuments(allocator: std.mem.Allocator, documents: []const model.Value, policies: Policy) !ValidateDocumentsResult {
    const resolved = switch (try resolvePolicy(allocator, documents, policies)) {
        .configuration => |d| return .{ .configuration = d },
        .ok => |list| list,
    };
    var problems: std.ArrayList(diag.DocumentProblem) = .empty;
    for (documents, resolved, 0..) |*doc, schema, index| {
        const doc_problems = try validate(allocator, schema, doc);
        for (doc_problems) |p| try problems.append(allocator, .{ .document = index, .problem = p });
    }
    return .{ .success = try problems.toOwnedSlice(allocator) };
}

pub fn applyDefaultsDocuments(allocator: std.mem.Allocator, documents: []const model.Value, policies: Policy, options: diag.Options) !ApplyDefaultsDocumentsResult {
    const resolved = switch (try resolvePolicy(allocator, documents, policies)) {
        .configuration => |d| return .{ .configuration = d },
        .ok => |list| list,
    };
    var problems: std.ArrayList(diag.DocumentProblem) = .empty;
    for (documents, resolved, 0..) |*doc, schema, index| {
        const doc_problems = try validate(allocator, schema, doc);
        for (doc_problems) |p| try problems.append(allocator, .{ .document = index, .problem = p });
    }
    if (problems.items.len > 0) return .{ .validation_problems = try problems.toOwnedSlice(allocator) };
    var out: std.ArrayList(model.Value) = .empty;
    for (documents, resolved) |*doc, schema| {
        switch (try applyDefaults(allocator, schema, doc, options)) {
            .success => |v| try out.append(allocator, v),
            .validation_problems => |p| {
                var wrapped: std.ArrayList(diag.DocumentProblem) = .empty;
                for (p) |item| try wrapped.append(allocator, .{ .document = 0, .problem = item });
                return .{ .validation_problems = try wrapped.toOwnedSlice(allocator) };
            },
            .write_error => |d| return .{ .write_error = d },
            .configuration => |d| return .{ .configuration = d },
        }
    }
    return .{ .success = try out.toOwnedSlice(allocator) };
}
