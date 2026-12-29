//! I-Regexp patterns (SCHEMA_SPEC §6, §14; RFC 9485 profile) with a Thompson NFA.
const std = @import("std");
const diag = @import("diagnostics.zig");
const utf8 = @import("utf8.zig");
const categories = @import("unicode_categories.zig");

pub const MAX_COUNT: u32 = 1000;
pub const MAX_GROUP_DEPTH: u32 = 100;
pub const MAX_STATES: u64 = 100000;

const CharRange = struct { lo: u21, hi: u21 };
const CategoryCond = struct { name: []const u8, positive: bool };

pub const CharSet = struct {
    ranges: []const CharRange = &.{},
    cats: []const CategoryCond = &.{},
    negated: bool = false,

    pub fn contains(self: CharSet, cp: u21) bool {
        var hit = false;
        for (self.ranges) |r| {
            if (cp >= r.lo and cp <= r.hi) {
                hit = true;
                break;
            }
        }
        if (!hit and self.cats.len > 0) {
            const cat = categories.categoryOf(cp);
            for (self.cats) |cond| {
                const inside = if (cond.name.len == 2)
                    std.mem.eql(u8, cat, cond.name)
                else
                    (cat.len > 0 and cat[0] == cond.name[0]);
                if (inside == cond.positive) {
                    hit = true;
                    break;
                }
            }
        }
        return hit != self.negated;
    }
};

const dot_ranges = [_]CharRange{ .{ .lo = 0x0A, .hi = 0x0A }, .{ .lo = 0x0D, .hi = 0x0D } };
const DOT = CharSet{ .ranges = &dot_ranges, .cats = &.{}, .negated = true };

const Node = union(enum) {
    set: CharSet,
    cat: []const *Node,
    alt: []const *Node,
    rep: Rep,
    bol: void,
    eol: void,

    const Rep = struct { child: *Node, low: u32, high: ?u32 };
};

const PatternFailure = error{ PatternFailure, OutOfMemory };

const Parser = struct {
    allocator: std.mem.Allocator,
    cps: []const u21,
    pos: usize = 0,
    depth: u32 = 0,
    failure: diag.Diagnostic = .{ .category = "INVALID_PATTERN" },

    fn fail(self: *Parser, message: []const u8) PatternFailure {
        self.failure = .{ .category = "INVALID_PATTERN", .reason = message };
        return error.PatternFailure;
    }

    fn peek(self: *Parser, offset: usize) ?u21 {
        const index = self.pos + offset;
        if (index < self.cps.len) return self.cps[index];
        return null;
    }

    fn take(self: *Parser) u21 {
        const cp = self.cps[self.pos];
        self.pos += 1;
        return cp;
    }

    fn newNode(self: *Parser, node: Node) !*Node {
        const ptr = try self.allocator.create(Node);
        ptr.* = node;
        return ptr;
    }

    fn parse(self: *Parser) PatternFailure!*Node {
        const node = try self.regexp();
        if (self.pos != self.cps.len) return self.fail("unmatched ')'");
        return node;
    }

    fn regexp(self: *Parser) PatternFailure!*Node {
        var branches: std.ArrayList(*Node) = .empty;
        try branches.append(self.allocator, try self.branch());
        while (self.peek(0) == '|') {
            _ = self.take();
            try branches.append(self.allocator, try self.branch());
        }
        if (branches.items.len == 1) return branches.items[0];
        return self.newNode(.{ .alt = try branches.toOwnedSlice(self.allocator) });
    }

    fn branch(self: *Parser) PatternFailure!*Node {
        var pieces: std.ArrayList(*Node) = .empty;
        while (true) {
            const cp = self.peek(0) orelse break;
            if (cp == '|' or cp == ')') break;
            try pieces.append(self.allocator, try self.piece());
        }
        return self.newNode(.{ .cat = try pieces.toOwnedSlice(self.allocator) });
    }

    fn isQuantifier(cp: ?u21) bool {
        const c = cp orelse return false;
        return c == '*' or c == '+' or c == '?' or c == '{';
    }

    fn piece(self: *Parser) PatternFailure!*Node {
        if (isQuantifier(self.peek(0))) return self.fail("quantifier with no preceding atom");
        const atom_node = try self.atom();
        if (isQuantifier(self.peek(0))) {
            const q = try self.quantifier();
            if (isQuantifier(self.peek(0))) return self.fail("quantifier after a quantifier");
            return self.newNode(.{ .rep = .{ .child = atom_node, .low = q.low, .high = q.high } });
        }
        return atom_node;
    }

    fn quantifier(self: *Parser) PatternFailure!struct { low: u32, high: ?u32 } {
        const ch = self.take();
        if (ch == '*') return .{ .low = 0, .high = null };
        if (ch == '+') return .{ .low = 1, .high = null };
        if (ch == '?') return .{ .low = 0, .high = 1 };
        const low = try self.count();
        if (self.peek(0) == '}') {
            _ = self.take();
            return .{ .low = low, .high = low };
        }
        if (self.peek(0) != ',') return self.fail("malformed range quantifier");
        _ = self.take();
        if (self.peek(0) == '}') {
            _ = self.take();
            return .{ .low = low, .high = null };
        }
        const high = try self.count();
        if (self.peek(0) != '}') return self.fail("malformed range quantifier");
        _ = self.take();
        if (high < low) return self.fail("range quantifier maximum is smaller than its minimum");
        return .{ .low = low, .high = high };
    }

    fn count(self: *Parser) PatternFailure!u32 {
        const start = self.pos;
        var value: u32 = 0;
        while (self.peek(0)) |cp| {
            if (cp < '0' or cp > '9') break;
            _ = self.take();
            value = value * 10 + @as(u32, @intCast(cp - '0'));
            if (value > MAX_COUNT) return self.fail("range quantifier count exceeds 1000");
        }
        if (self.pos == start) return self.fail("range quantifier needs a count");
        return value;
    }

    fn isNotNormal(cp: u21) bool {
        return switch (cp) {
            '(', ')', '*', '+', '.', '?', '[', '\\', ']', '{', '|', '}', '^', '$' => true,
            else => false,
        };
    }

    fn atom(self: *Parser) PatternFailure!*Node {
        const cp = self.take();
        if (cp == '(') {
            self.depth += 1;
            if (self.depth > MAX_GROUP_DEPTH) return self.fail("groups nest more than 100 levels");
            const node = try self.regexp();
            if (self.peek(0) != ')') return self.fail("unclosed group");
            _ = self.take();
            self.depth -= 1;
            return node;
        }
        if (cp == '.') return self.newNode(.{ .set = DOT });
        if (cp == '[') return self.newNode(.{ .set = try self.charClass() });
        if (cp == '\\') return self.newNode(.{ .set = try self.escape() });
        if (cp == '^') return self.newNode(.{ .bol = {} });
        if (cp == '$') return self.newNode(.{ .eol = {} });
        if (isNotNormal(cp)) {
            self.pos -= 1;
            return self.fail("unescaped syntax character");
        }
        const ranges = try self.allocator.alloc(CharRange, 1);
        ranges[0] = .{ .lo = cp, .hi = cp };
        return self.newNode(.{ .set = .{ .ranges = ranges } });
    }

    fn propertyEscape(self: *Parser, positive: bool) PatternFailure!CharSet {
        if (self.peek(0) != '{') return self.fail("property escape needs braces");
        _ = self.take();
        const start = self.pos;
        while (self.peek(0) != null and self.peek(0) != '}') _ = self.take();
        if (self.peek(0) != '}') return self.fail("unclosed property escape");
        var buf: std.ArrayList(u8) = .empty;
        for (self.cps[start..self.pos]) |cp| {
            if (cp >= 0x80) return self.fail("unknown general category");
            try buf.append(self.allocator, @intCast(cp));
        }
        _ = self.take();
        const name = buf.items;
        if (!isCategoryName(name)) return self.fail("unknown general category");
        const cats = try self.allocator.alloc(CategoryCond, 1);
        cats[0] = .{ .name = name, .positive = positive };
        return .{ .cats = cats };
    }

    fn isCategoryName(name: []const u8) bool {
        const known = [_][]const u8{
            "L",  "Ll", "Lm", "Lo", "Lt", "Lu", "M",  "Mc", "Me", "Mn", "N",  "Nd", "Nl", "No",
            "P",  "Pc", "Pd", "Pe", "Pf", "Pi", "Po", "Ps", "S",  "Sc", "Sk", "Sm", "So", "Z",
            "Zl", "Zp", "Zs", "C",  "Cc", "Cf", "Cn", "Co",
        };
        for (known) |k| if (std.mem.eql(u8, k, name)) return true;
        return false;
    }

    fn singleEscape(cp: u21) ?u21 {
        return switch (cp) {
            '(', ')', '*', '+', '-', '.', '?', '[', '\\', '^', ']', '{', '|', '}', '$' => cp,
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            else => null,
        };
    }

    fn escape(self: *Parser) PatternFailure!CharSet {
        const cp = self.peek(0) orelse return self.fail("backslash at end of pattern");
        _ = self.take();
        if (cp == 'p' or cp == 'P') return self.propertyEscape(cp == 'p');
        const literal = singleEscape(cp) orelse {
            self.pos -= 1;
            return self.fail("unsupported escape");
        };
        const ranges = try self.allocator.alloc(CharRange, 1);
        ranges[0] = .{ .lo = literal, .hi = literal };
        return .{ .ranges = ranges };
    }

    fn classChar(self: *Parser) PatternFailure!u21 {
        const cp = self.peek(0) orelse return self.fail("unclosed character class");
        if (cp == '\\') {
            _ = self.take();
            const nxt = self.peek(0) orelse return self.fail("backslash at end of pattern");
            if (nxt == 'p' or nxt == 'P') return self.fail("a property escape cannot be a range end");
            const literal = singleEscape(nxt) orelse return self.fail("unsupported escape");
            _ = self.take();
            return literal;
        }
        if (cp == '[' or cp == ']' or cp == '-') return self.fail("not a class character here");
        _ = self.take();
        return cp;
    }

    fn cce1(self: *Parser, ranges: *std.ArrayList(CharRange), cats: *std.ArrayList(CategoryCond)) PatternFailure!void {
        if (self.peek(0) == '\\' and (self.peek(1) == 'p' or self.peek(1) == 'P')) {
            _ = self.take();
            const positive = self.take() == 'p';
            const charset = try self.propertyEscape(positive);
            try cats.appendSlice(self.allocator, charset.cats);
            return;
        }
        const lo = try self.classChar();
        if (self.peek(0) == '-' and self.peek(1) != null and self.peek(1) != ']') {
            _ = self.take();
            const hi = try self.classChar();
            if (lo > hi) return self.fail("class range is reversed");
            try ranges.append(self.allocator, .{ .lo = lo, .hi = hi });
        } else {
            try ranges.append(self.allocator, .{ .lo = lo, .hi = lo });
        }
    }

    fn charClass(self: *Parser) PatternFailure!CharSet {
        var negated = false;
        if (self.peek(0) == '^') {
            _ = self.take();
            negated = true;
        }
        var ranges: std.ArrayList(CharRange) = .empty;
        var cats: std.ArrayList(CategoryCond) = .empty;
        if (self.peek(0) == '-') {
            _ = self.take();
            try ranges.append(self.allocator, .{ .lo = '-', .hi = '-' });
        } else if (self.peek(0) == ']' or self.peek(0) == null) {
            return self.fail("empty character class");
        } else {
            try self.cce1(&ranges, &cats);
        }
        while (true) {
            const cp = self.peek(0) orelse return self.fail("unclosed character class");
            if (cp == ']') {
                _ = self.take();
                break;
            }
            if (cp == '-') {
                _ = self.take();
                if (self.peek(0) != ']') return self.fail("'-' inside a class must be first, last, or a range");
                _ = self.take();
                try ranges.append(self.allocator, .{ .lo = '-', .hi = '-' });
                break;
            }
            try self.cce1(&ranges, &cats);
        }
        return .{
            .ranges = try ranges.toOwnedSlice(self.allocator),
            .cats = try cats.toOwnedSlice(self.allocator),
            .negated = negated,
        };
    }
};

const SIZE_CAP: u64 = MAX_STATES + 1;

fn satAdd(a: u64, b: u64) u64 {
    if (a >= SIZE_CAP or b >= SIZE_CAP) return SIZE_CAP;
    const sum = a + b;
    return if (sum > SIZE_CAP) SIZE_CAP else sum;
}

fn satMul(a: u64, b: u64) u64 {
    if (a == 0 or b == 0) return 0;
    if (a >= SIZE_CAP or b >= SIZE_CAP) return SIZE_CAP;
    return if (a > SIZE_CAP / b) SIZE_CAP else @min(a * b, SIZE_CAP);
}

fn sizeOf(node: *const Node) u64 {
    return switch (node.*) {
        .set, .bol, .eol => 1,
        .cat => |children| blk: {
            var total: u64 = 0;
            for (children) |child| total = satAdd(total, sizeOf(child));
            break :blk if (total == 0) 1 else total;
        },
        .alt => |branches| blk: {
            var total: u64 = 0;
            for (branches) |child| total = satAdd(total, sizeOf(child));
            break :blk satAdd(total, 2 * @as(u64, branches.len));
        },
        .rep => |rep| blk: {
            const s = sizeOf(rep.child);
            if (rep.high) |high| {
                const extra = satMul(high - rep.low, satAdd(s, 1));
                break :blk satAdd(satAdd(satMul(rep.low, s), extra), 1);
            }
            break :blk satAdd(satAdd(satMul(rep.low, s), s), 2);
        },
    };
}

const StateKind = enum { char, split, bol, eol, match, jump };

const OutSlot = struct { state: usize, slot: u8 };

const Frag = struct {
    start: usize,
    outs: std.ArrayList(OutSlot),
};

const NO_STATE = std.math.maxInt(usize);

const Builder = struct {
    allocator: std.mem.Allocator,
    kind: std.ArrayList(StateKind) = .empty,
    out1: std.ArrayList(usize) = .empty,
    out2: std.ArrayList(usize) = .empty,
    cset: std.ArrayList(?CharSet) = .empty,

    fn state(self: *Builder, kind: StateKind, cset: ?CharSet) !usize {
        const idx = self.kind.items.len;
        try self.kind.append(self.allocator, kind);
        try self.out1.append(self.allocator, NO_STATE);
        try self.out2.append(self.allocator, NO_STATE);
        try self.cset.append(self.allocator, cset);
        return idx;
    }

    fn patch(self: *Builder, outs: []const OutSlot, target: usize) void {
        for (outs) |o| {
            if (o.slot == 1) self.out1.items[o.state] = target else self.out2.items[o.state] = target;
        }
    }

    fn build(self: *Builder, node: *const Node) !Frag {
        switch (node.*) {
            .set => |cs| {
                const s = try self.state(.char, cs);
                var outs: std.ArrayList(OutSlot) = .empty;
                try outs.append(self.allocator, .{ .state = s, .slot = 1 });
                return .{ .start = s, .outs = outs };
            },
            .bol, .eol => {
                const k: StateKind = if (node.* == .bol) .bol else .eol;
                const s = try self.state(k, null);
                var outs: std.ArrayList(OutSlot) = .empty;
                try outs.append(self.allocator, .{ .state = s, .slot = 1 });
                return .{ .start = s, .outs = outs };
            },
            .cat => |children| {
                if (children.len == 0) {
                    const s = try self.state(.jump, null);
                    var outs: std.ArrayList(OutSlot) = .empty;
                    try outs.append(self.allocator, .{ .state = s, .slot = 1 });
                    return .{ .start = s, .outs = outs };
                }
                const first = try self.build(children[0]);
                var outs = first.outs;
                for (children[1..]) |child| {
                    const next = try self.build(child);
                    self.patch(outs.items, next.start);
                    outs = next.outs;
                }
                return .{ .start = first.start, .outs = outs };
            },
            .alt => |branches| {
                var built: std.ArrayList(Frag) = .empty;
                for (branches) |child| try built.append(self.allocator, try self.build(child));
                var start = built.items[built.items.len - 1].start;
                var outs = built.items[built.items.len - 1].outs;
                var i = built.items.len - 1;
                while (i > 0) {
                    i -= 1;
                    const b = built.items[i];
                    const split = try self.state(.split, null);
                    self.out1.items[split] = b.start;
                    self.out2.items[split] = start;
                    start = split;
                    var merged: std.ArrayList(OutSlot) = .empty;
                    try merged.appendSlice(self.allocator, b.outs.items);
                    try merged.appendSlice(self.allocator, outs.items);
                    outs = merged;
                }
                return .{ .start = start, .outs = outs };
            },
            .rep => |rep| {
                var start: ?usize = null;
                var outs: std.ArrayList(OutSlot) = .empty;
                const appendFrag = struct {
                    fn run(b: *Builder, s: *?usize, o: *std.ArrayList(OutSlot), frag: Frag) void {
                        if (s.*) |_| {
                            b.patch(o.items, frag.start);
                        } else {
                            s.* = frag.start;
                        }
                        o.* = frag.outs;
                    }
                }.run;
                var n: u32 = 0;
                while (n < rep.low) : (n += 1) {
                    const frag = try self.build(rep.child);
                    appendFrag(self, &start, &outs, frag);
                }
                if (rep.high == null) {
                    const split = try self.state(.split, null);
                    const frag = try self.build(rep.child);
                    self.out1.items[split] = frag.start;
                    self.patch(frag.outs.items, split);
                    var star_outs: std.ArrayList(OutSlot) = .empty;
                    try star_outs.append(self.allocator, .{ .state = split, .slot = 2 });
                    appendFrag(self, &start, &outs, .{ .start = split, .outs = star_outs });
                } else {
                    const high = rep.high.?;
                    var extra: u32 = 0;
                    while (extra < high - rep.low) : (extra += 1) {
                        const split = try self.state(.split, null);
                        const frag = try self.build(rep.child);
                        self.out1.items[split] = frag.start;
                        var fused: std.ArrayList(OutSlot) = .empty;
                        try fused.appendSlice(self.allocator, frag.outs.items);
                        try fused.append(self.allocator, .{ .state = split, .slot = 2 });
                        appendFrag(self, &start, &outs, .{ .start = split, .outs = fused });
                    }
                }
                if (start == null) {
                    const s = try self.state(.jump, null);
                    var jump_outs: std.ArrayList(OutSlot) = .empty;
                    try jump_outs.append(self.allocator, .{ .state = s, .slot = 1 });
                    return .{ .start = s, .outs = jump_outs };
                }
                return .{ .start = start.?, .outs = outs };
            },
        }
    }
};

pub const Pattern = struct {
    kind: []StateKind,
    out1: []usize,
    out2: []usize,
    cset: []?CharSet,
    start: usize,
};

pub const PatternResult = union(enum) {
    success: Pattern,
    failure: diag.Diagnostic,
};

pub fn compilePattern(allocator: std.mem.Allocator, source: []const u8) error{OutOfMemory}!PatternResult {
    var cps: std.ArrayList(u21) = .empty;
    defer cps.deinit(allocator);
    var i: usize = 0;
    var bad: usize = 0;
    while (i < source.len) {
        const d = utf8.decodeAt(source, i, &bad) orelse {
            return .{ .failure = .{ .category = "INVALID_PATTERN", .reason = "pattern is not valid UTF-8" } };
        };
        if (d.cp >= 0xD800 and d.cp <= 0xDFFF) {
            return .{ .failure = .{ .category = "INVALID_PATTERN", .reason = "pattern holds a surrogate code point" } };
        }
        try cps.append(allocator, d.cp);
        i = d.next;
    }
    var parser = Parser{ .allocator = allocator, .cps = cps.items };
    const ast = parser.parse() catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.PatternFailure => return .{ .failure = parser.failure },
    };
    if (sizeOf(ast) > MAX_STATES) {
        return .{ .failure = .{ .category = "INVALID_PATTERN", .reason = "pattern size exceeds 100000" } };
    }
    var builder = Builder{ .allocator = allocator };
    const frag = try builder.build(ast);
    const match_state = try builder.state(.match, null);
    builder.patch(frag.outs.items, match_state);
    return .{ .success = .{
        .kind = try builder.kind.toOwnedSlice(allocator),
        .out1 = try builder.out1.toOwnedSlice(allocator),
        .out2 = try builder.out2.toOwnedSlice(allocator),
        .cset = try builder.cset.toOwnedSlice(allocator),
        .start = frag.start,
    } };
}

/// Match a compiled pattern against the whole subject.
pub fn fullmatch(allocator: std.mem.Allocator, pattern: *const Pattern, subject: []const u8) !bool {
    var cps: std.ArrayList(u21) = .empty;
    defer cps.deinit(allocator);
    var i: usize = 0;
    var bad: usize = 0;
    while (i < subject.len) {
        const d = utf8.decodeAt(subject, i, &bad) orelse return false;
        try cps.append(allocator, d.cp);
        i = d.next;
    }
    const length = cps.items.len;
    const marks = try allocator.alloc(u32, pattern.kind.len);
    @memset(marks, 0);
    var gen: u32 = 1;
    var current: std.ArrayList(usize) = .empty;
    var next: std.ArrayList(usize) = .empty;
    var stack: std.ArrayList(usize) = .empty;
    const seed = [_]usize{pattern.start};
    try closureOf(allocator, pattern, &seed, 0, length, marks, gen, &current, &stack);
    for (cps.items, 0..) |cp, pos| {
        if (current.items.len == 0) return false;
        next.clearRetainingCapacity();
        for (current.items) |s| {
            if (pattern.kind[s] == .char) {
                if (pattern.cset[s].?.contains(cp)) try next.append(allocator, pattern.out1[s]);
            }
        }
        gen += 1;
        try closureOf(allocator, pattern, next.items, pos + 1, length, marks, gen, &current, &stack);
    }
    for (current.items) |s| {
        if (pattern.kind[s] == .match) return true;
    }
    return false;
}

fn closureOf(
    allocator: std.mem.Allocator,
    pattern: *const Pattern,
    seeds: []const usize,
    pos: usize,
    length: usize,
    marks: []u32,
    gen: u32,
    result: *std.ArrayList(usize),
    stack: *std.ArrayList(usize),
) !void {
    result.clearRetainingCapacity();
    stack.clearRetainingCapacity();
    try stack.appendSlice(allocator, seeds);
    while (stack.pop()) |s| {
        if (s == NO_STATE or marks[s] == gen) continue;
        marks[s] = gen;
        switch (pattern.kind[s]) {
            .split => {
                try stack.append(allocator, pattern.out2[s]);
                try stack.append(allocator, pattern.out1[s]);
            },
            .jump => try stack.append(allocator, pattern.out1[s]),
            .bol => if (pos == 0) try stack.append(allocator, pattern.out1[s]),
            .eol => if (pos == length) try stack.append(allocator, pattern.out1[s]),
            .char, .match => try result.append(allocator, s),
        }
    }
}
