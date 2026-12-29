//! Value interpretation (LANGUAGE_SPEC §13) and reading values by path (§10.1, §13.3).
const std = @import("std");
const diag = @import("diagnostics.zig");
const model = @import("model.zig");
const path_mod = @import("path.zig");
const utf8 = @import("utf8.zig");

pub const INT64_MIN: i64 = std.math.minInt(i64);
pub const INT64_MAX: i64 = std.math.maxInt(i64);
pub const INT32_MIN: i64 = -2147483648;
pub const INT32_MAX: i64 = 2147483647;
pub const EXP_MIN: i64 = -2147483647;
pub const EXP_MAX: i64 = 2147483648;

pub const Decimal = struct {
    negative: bool,
    coefficient: []const u8,
    exponent: i64,

    pub fn isZero(self: Decimal) bool {
        return std.mem.eql(u8, self.coefficient, "0");
    }
};

pub fn decimalFromInt(allocator: std.mem.Allocator, value: i64) !Decimal {
    if (value == 0) return .{ .negative = false, .coefficient = "0", .exponent = 0 };
    const text = try std.fmt.allocPrint(allocator, "{d}", .{value});
    const negative = text.len > 0 and text[0] == '-';
    const digits = if (negative) text[1..] else text;
    var end = digits.len;
    while (end > 0 and digits[end - 1] == '0') end -= 1;
    return .{ .negative = negative, .coefficient = digits[0..end], .exponent = @intCast(digits.len - end) };
}

pub fn formatDecimal(allocator: std.mem.Allocator, dec: Decimal) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}{s}E{d}", .{ if (dec.negative) "-" else "", dec.coefficient, dec.exponent });
}

pub const IntResult = union(enum) {
    success: i64,
    failure: diag.Diagnostic,
};

fn allDigits(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |b| {
        if (b < '0' or b > '9') return false;
    }
    return true;
}

fn compareDigits(a: []const u8, b: []const u8) std.math.Order {
    if (a.len != b.len) return if (a.len < b.len) .lt else .gt;
    return std.mem.order(u8, a, b);
}

pub fn interpretInt64(text: []const u8) IntResult {
    const negative = text.len > 0 and text[0] == '-';
    const digits = if (negative) text[1..] else text;
    if (!allDigits(digits)) {
        return .{ .failure = .{ .category = "INVALID_FORMAT", .reason = "not an integer" } };
    }
    if (digits.len > 1 and digits[0] == '0') {
        return .{ .failure = .{ .category = "INVALID_FORMAT", .reason = "not an integer" } };
    }
    if (digits.len > 19) {
        return .{ .failure = .{ .category = "OUT_OF_RANGE", .reason = "integer outside the signed 64-bit range" } };
    }
    const bound: []const u8 = if (negative) "9223372036854775808" else "9223372036854775807";
    if (compareDigits(digits, bound) == .gt) {
        return .{ .failure = .{ .category = "OUT_OF_RANGE", .reason = "integer outside the signed 64-bit range" } };
    }
    if (negative and std.mem.eql(u8, digits, "9223372036854775808")) {
        return .{ .success = std.math.minInt(i64) };
    }
    var magnitude: u64 = 0;
    for (digits) |b| magnitude = magnitude * 10 + (b - '0');
    if (negative) return .{ .success = -@as(i64, @intCast(magnitude)) };
    return .{ .success = @intCast(magnitude) };
}

pub fn interpretInt32(text: []const u8) IntResult {
    const r = interpretInt64(text);
    switch (r) {
        .failure => return r,
        .success => |v| {
            if (v < INT32_MIN or v > INT32_MAX) {
                return .{ .failure = .{ .category = "OUT_OF_RANGE", .reason = "integer outside the signed 32-bit range" } };
            }
            return .{ .success = v };
        },
    }
}

pub const DecimalResult = union(enum) {
    success: Decimal,
    failure: diag.Diagnostic,
};

pub fn interpretDecimal(allocator: std.mem.Allocator, text: []const u8) !DecimalResult {
    const n = text.len;
    var i: usize = 0;
    var negative = false;
    if (i < n and text[i] == '-') {
        negative = true;
        i += 1;
    }
    const int_start = i;
    while (i < n and text[i] >= '0' and text[i] <= '9') i += 1;
    const int_digits = text[int_start..i];
    if (int_digits.len == 0 or (int_digits.len > 1 and int_digits[0] == '0')) {
        return .{ .failure = .{ .category = "INVALID_FORMAT", .reason = "not a decimal" } };
    }
    var frac_digits: []const u8 = "";
    if (i < n and text[i] == '.') {
        i += 1;
        const start = i;
        while (i < n and text[i] >= '0' and text[i] <= '9') i += 1;
        frac_digits = text[start..i];
        if (frac_digits.len == 0) {
            return .{ .failure = .{ .category = "INVALID_FORMAT", .reason = "not a decimal" } };
        }
    }
    var exp_negative = false;
    var exp_digits: []const u8 = "";
    var has_exp = false;
    if (i < n and (text[i] == 'e' or text[i] == 'E')) {
        has_exp = true;
        i += 1;
        if (i < n and (text[i] == '+' or text[i] == '-')) {
            exp_negative = text[i] == '-';
            i += 1;
        }
        const start = i;
        while (i < n and text[i] >= '0' and text[i] <= '9') i += 1;
        exp_digits = text[start..i];
        if (exp_digits.len == 0) {
            return .{ .failure = .{ .category = "INVALID_FORMAT", .reason = "not a decimal" } };
        }
    }
    if (i != n) return .{ .failure = .{ .category = "INVALID_FORMAT", .reason = "not a decimal" } };

    const all = try allocator.alloc(u8, int_digits.len + frac_digits.len);
    @memcpy(all[0..int_digits.len], int_digits);
    @memcpy(all[int_digits.len..], frac_digits);
    var first_nonzero: usize = 0;
    while (first_nonzero < all.len and all[first_nonzero] == '0') first_nonzero += 1;
    if (first_nonzero == all.len) {
        return .{ .success = .{ .negative = false, .coefficient = "0", .exponent = 0 } };
    }
    const stripped_lead = all[first_nonzero..];
    var end = stripped_lead.len;
    while (end > 0 and stripped_lead[end - 1] == '0') end -= 1;
    const coefficient = stripped_lead[0..end];
    const trailing = stripped_lead.len - end;

    var exponent_value: i64 = 0;
    if (has_exp) {
        var sig_start: usize = 0;
        while (sig_start < exp_digits.len and exp_digits[sig_start] == '0') sig_start += 1;
        const significant = exp_digits[sig_start..];
        if (significant.len > 10) {
            return .{ .failure = .{ .category = "OUT_OF_RANGE", .reason = "decimal exponent outside the supported range" } };
        }
        var value: i64 = 0;
        for (significant) |b| value = value * 10 + (b - '0');
        exponent_value = if (exp_negative) -value else value;
    }
    const exponent = exponent_value - @as(i64, @intCast(frac_digits.len)) + @as(i64, @intCast(trailing));
    if (exponent < EXP_MIN or exponent > EXP_MAX) {
        return .{ .failure = .{ .category = "OUT_OF_RANGE", .reason = "decimal exponent outside the supported range" } };
    }
    return .{ .success = .{ .negative = negative, .coefficient = coefficient, .exponent = exponent } };
}

fn magnitudeCompare(a: Decimal, b: Decimal) i32 {
    const adj_a = @as(i64, @intCast(a.coefficient.len)) + a.exponent;
    const adj_b = @as(i64, @intCast(b.coefficient.len)) + b.exponent;
    if (adj_a != adj_b) return if (adj_a < adj_b) -1 else 1;
    const width = @max(a.coefficient.len, b.coefficient.len);
    var i: usize = 0;
    while (i < width) : (i += 1) {
        const ca: u8 = if (i < a.coefficient.len) a.coefficient[i] else '0';
        const cb: u8 = if (i < b.coefficient.len) b.coefficient[i] else '0';
        if (ca != cb) return if (ca < cb) -1 else 1;
    }
    return 0;
}

pub fn decimalCompare(a: Decimal, b: Decimal) i32 {
    const sa: i32 = if (a.isZero()) 0 else if (a.negative) -1 else 1;
    const sb: i32 = if (b.isZero()) 0 else if (b.negative) -1 else 1;
    if (sa != sb) return if (sa < sb) -1 else 1;
    if (sa == 0) return 0;
    const mag = magnitudeCompare(a, b);
    return if (sa > 0) mag else -mag;
}

pub const BoolResult = union(enum) {
    success: bool,
    failure: diag.Diagnostic,
};

pub fn interpretBoolean(text: []const u8) BoolResult {
    if (std.mem.eql(u8, text, "true")) return .{ .success = true };
    if (std.mem.eql(u8, text, "false")) return .{ .success = false };
    return .{ .failure = .{ .category = "INVALID_FORMAT", .reason = "not a boolean" } };
}

pub const AccessResult = union(enum) {
    success: *const model.Value,
    failure: diag.Diagnostic,
};

fn accessFailure(allocator: std.mem.Allocator, category: []const u8, reason: []const u8, segments: []const path_mod.Segment, value: ?*const model.Value) !AccessResult {
    const rendered = try path_mod.renderPath(allocator, segments);
    return .{ .failure = .{
        .category = category,
        .path = rendered,
        .line = if (value) |v| v.line else null,
        .column = if (value) |v| v.column else null,
        .reason = reason,
    } };
}

pub fn resolveSegments(allocator: std.mem.Allocator, root: *const model.Value, segments: []const path_mod.Segment) !AccessResult {
    var current = root;
    var current_path: std.ArrayList(path_mod.Segment) = .empty;
    defer current_path.deinit(allocator);
    for (segments) |seg| {
        var next_path = std.ArrayList(path_mod.Segment).empty;
        defer next_path.deinit(allocator);
        try next_path.appendSlice(allocator, current_path.items);
        try next_path.append(allocator, seg);
        switch (seg) {
            .index => |idx| {
                if (!current.isArray()) {
                    return accessFailure(allocator, "WRONG_KIND", "index applied to a non-array", current_path.items, current);
                }
                if (idx >= current.data.array.items.len) {
                    return accessFailure(allocator, "MISSING", "no element at this index", next_path.items, current);
                }
                current = &current.data.array.items[idx];
            },
            .key => |key| {
                if (!current.isMap()) {
                    return accessFailure(allocator, "WRONG_KIND", "key applied to a non-map", current_path.items, current);
                }
                const child = model.mapGet(&current.data.map, key) orelse {
                    return accessFailure(allocator, "MISSING", "no such key", next_path.items, current);
                };
                current = child;
            },
        }
        current_path.clearRetainingCapacity();
        try current_path.appendSlice(allocator, next_path.items);
    }
    return .{ .success = current };
}

pub fn resolveText(allocator: std.mem.Allocator, root: *const model.Value, text: []const u8) !AccessResult {
    const parsed = try path_mod.parsePath(allocator, text);
    switch (parsed) {
        .failure => |d| return .{ .failure = d },
        .success => |segments| return resolveSegments(allocator, root, segments),
    }
}

pub const FindResult = union(enum) {
    found: *const model.Value,
    missing: void,
    failure: diag.Diagnostic,
};

pub fn findText(allocator: std.mem.Allocator, root: *const model.Value, text: []const u8) !FindResult {
    const r = try resolveText(allocator, root, text);
    switch (r) {
        .success => |v| return .{ .found = v },
        .failure => |d| {
            if (std.mem.eql(u8, d.category, "MISSING")) return .missing;
            return .{ .failure = d };
        },
    }
}

pub fn existsText(allocator: std.mem.Allocator, root: *const model.Value, text: []const u8) !bool {
    const r = try findText(allocator, root, text);
    return switch (r) {
        .found => true,
        .missing => false,
        .failure => false,
    };
}

pub const StringResult = union(enum) { success: []const u8, failure: diag.Diagnostic };

fn requireString(value: *const model.Value) StringResult {
    if (value.data != .string) {
        return .{ .failure = .{ .category = "WRONG_KIND", .line = value.line, .column = value.column, .reason = "a string was requested" } };
    }
    return .{ .success = value.data.string };
}

pub fn asString(value: *const model.Value) StringResult {
    return requireString(value);
}

pub fn asInt64(value: *const model.Value) IntResult {
    switch (requireString(value)) {
        .failure => |d| return .{ .failure = d },
        .success => |text| {
            var r = interpretInt64(text);
            if (r == .failure) {
                r.failure.line = value.line;
                r.failure.column = value.column;
            }
            return r;
        },
    }
}

pub fn asInt32(value: *const model.Value) IntResult {
    switch (requireString(value)) {
        .failure => |d| return .{ .failure = d },
        .success => |text| {
            var r = interpretInt32(text);
            if (r == .failure) {
                r.failure.line = value.line;
                r.failure.column = value.column;
            }
            return r;
        },
    }
}

pub fn asDecimal(allocator: std.mem.Allocator, value: *const model.Value) !DecimalResult {
    switch (requireString(value)) {
        .failure => |d| return .{ .failure = d },
        .success => |text| {
            var r = try interpretDecimal(allocator, text);
            if (r == .failure) {
                r.failure.line = value.line;
                r.failure.column = value.column;
            }
            return r;
        },
    }
}

pub fn asBoolean(value: *const model.Value) BoolResult {
    switch (requireString(value)) {
        .failure => |d| return .{ .failure = d },
        .success => |text| {
            var r = interpretBoolean(text);
            if (r == .failure) {
                r.failure.line = value.line;
                r.failure.column = value.column;
            }
            return r;
        },
    }
}

pub const CollectionResult = union(enum) {
    success: *const model.Value,
    failure: diag.Diagnostic,
};

pub fn asMap(value: *const model.Value) CollectionResult {
    if (!value.isMap()) return .{ .failure = .{ .category = "WRONG_KIND", .line = value.line, .column = value.column, .reason = "a map was requested" } };
    return .{ .success = value };
}

pub fn asArray(value: *const model.Value) CollectionResult {
    if (!value.isArray()) return .{ .failure = .{ .category = "WRONG_KIND", .line = value.line, .column = value.column, .reason = "an array was requested" } };
    return .{ .success = value };
}

pub fn asNull(value: *const model.Value) CollectionResult {
    if (!value.isNull()) return .{ .failure = .{ .category = "WRONG_KIND", .line = value.line, .column = value.column, .reason = "null was requested" } };
    return .{ .success = value };
}

pub fn isNullValue(value: *const model.Value) bool {
    return value.isNull();
}
