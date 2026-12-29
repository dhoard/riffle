//! Riffle diagnostic and problem records. Reasons never contain scalar values from a document.

pub const Diagnostic = struct {
    category: []const u8,
    line: ?u32 = null,
    column: ?u32 = null,
    path: ?[]const u8 = null,
    reason: []const u8 = "",
};

pub const Problem = struct {
    category: []const u8,
    path: []const u8,
    line: ?u32 = null,
    column: ?u32 = null,
    reason: []const u8 = "",
};

pub const DocumentProblem = struct {
    document: usize,
    problem: Problem,
};

pub const Options = struct {
    max_depth: ?u16 = null,
};

pub const MAX_DEPTH: usize = 256;
pub const MAX_INDEX: usize = 2147483647;
