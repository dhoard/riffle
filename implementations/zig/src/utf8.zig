//! Strict UTF-8 decoding and Unicode scalar value helpers over byte slices.
const std = @import("std");

pub const BOM = "\xEF\xBB\xBF";

pub const Decoded = struct {
    cp: u21,
    next: usize,
};

/// Decode one scalar value at byte index `i`. Returns null with `bad` set to the fault index.
pub fn decodeAt(bytes: []const u8, i: usize, bad: *usize) ?Decoded {
    if (i >= bytes.len) {
        bad.* = i;
        return null;
    }
    const b1 = bytes[i];
    if (b1 < 0x80) return .{ .cp = @intCast(b1), .next = i + 1 };
    var need: usize = undefined;
    var cp: u32 = undefined;
    var min: u32 = undefined;
    if (b1 >= 0xC2 and b1 <= 0xDF) {
        need = 1;
        cp = b1 - 0xC0;
        min = 0x80;
    } else if (b1 >= 0xE0 and b1 <= 0xEF) {
        need = 2;
        cp = b1 - 0xE0;
        min = 0x800;
    } else if (b1 >= 0xF0 and b1 <= 0xF4) {
        need = 3;
        cp = b1 - 0xF0;
        min = 0x10000;
    } else {
        bad.* = i;
        return null;
    }
    if (i + need >= bytes.len + 0 and i + need > bytes.len - 1) {
        bad.* = i;
        return null;
    }
    var k: usize = 1;
    while (k <= need) : (k += 1) {
        const b = bytes[i + k];
        if (b < 0x80 or b > 0xBF) {
            bad.* = i + k;
            return null;
        }
        cp = cp * 64 + (b - 0x80);
    }
    if (cp < min or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF)) {
        bad.* = i;
        return null;
    }
    return .{ .cp = @intCast(cp), .next = i + need + 1 };
}

/// Validate a whole slice. Returns true or false with the fault byte index.
pub fn validate(bytes: []const u8, bad: *usize) bool {
    var i: usize = 0;
    while (i < bytes.len) {
        const d = decodeAt(bytes, i, bad) orelse return false;
        i = d.next;
    }
    return true;
}

pub fn codepointCount(bytes: []const u8) ?usize {
    var count: usize = 0;
    var i: usize = 0;
    var bad: usize = 0;
    while (i < bytes.len) {
        const d = decodeAt(bytes, i, &bad) orelse return null;
        count += 1;
        i = d.next;
    }
    return count;
}

pub fn encode(buf: []u8, cp: u21) usize {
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
