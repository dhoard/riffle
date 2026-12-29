//! Shared support for the language and schema conformance runners.
const std = @import("std");
const json = @import("json.zig");

pub const RunError = error{ CaseFailure, ManifestError, OutOfMemory };

pub const Ctx = struct {
    allocator: std.mem.Allocator,
    message: []const u8 = "",

    pub fn fail(self: *Ctx, message: []const u8) RunError {
        self.message = message;
        return error.CaseFailure;
    }

    pub fn failFmt(self: *Ctx, comptime fmt: []const u8, args: anytype) RunError {
        self.message = std.fmt.allocPrint(self.allocator, fmt, args) catch return error.OutOfMemory;
        return error.CaseFailure;
    }

    pub fn manifestFail(self: *Ctx, message: []const u8) RunError {
        self.message = message;
        return error.ManifestError;
    }

    pub fn manifestFailFmt(self: *Ctx, comptime fmt: []const u8, args: anytype) RunError {
        self.message = std.fmt.allocPrint(self.allocator, fmt, args) catch return error.OutOfMemory;
        return error.ManifestError;
    }
};

pub const Result = struct {
    id: []const u8,
    expectation: []const u8,
    ok: bool,
    message: []const u8,
};

pub const KindCount = struct {
    name: []const u8,
    pass: usize = 0,
    fail: usize = 0,
};

pub const Summary = struct {
    title: []const u8,
    total: usize,
    passed: usize,
    kinds: []const KindCount,
    results: []const Result,
};

pub fn summarize(allocator: std.mem.Allocator, io: std.Io, results: []const Result, title: []const u8, verbose: bool) !Summary {
    var kinds: std.ArrayList(KindCount) = .empty;
    for (results) |r| {
        var found = false;
        for (kinds.items) |*k| {
            if (std.mem.eql(u8, k.name, r.expectation)) {
                if (r.ok) k.pass += 1 else k.fail += 1;
                found = true;
                break;
            }
        }
        if (!found) {
            try kinds.append(allocator, .{
                .name = r.expectation,
                .pass = if (r.ok) 1 else 0,
                .fail = if (r.ok) 0 else 1,
            });
        }
    }
    var passed: usize = 0;
    for (results) |r| {
        if (r.ok) {
            passed += 1;
        } else {
            const shown = if (verbose) r.message else blk: {
                if (std.mem.indexOfScalar(u8, r.message, '\n')) |i| break :blk r.message[0..i];
                break :blk r.message;
            };
            try printOut(io, "FAIL {s} [{s}]: {s}\n", .{ r.id, r.expectation, shown });
        }
    }
    try printOut(io, "\n{s}: {d}/{d} passed\n", .{ title, passed, results.len });
    for (kinds.items) |k| {
        try printOut(io, "  {s: <16} pass {d: >4}  fail {d: >4}\n", .{ k.name, k.pass, k.fail });
    }
    return .{
        .title = title,
        .total = results.len,
        .passed = passed,
        .kinds = try kinds.toOwnedSlice(allocator),
        .results = results,
    };
}

/// Write text to stdout. Each call creates a fresh buffered writer so ordering is preserved.
pub fn printOut(io: std.Io, comptime fmt: []const u8, args: anytype) !void {
    var buf: [4096]u8 = undefined;
    var w = std.Io.File.stdout().writerStreaming(io, &buf);
    try w.interface.print(fmt, args);
    try w.interface.flush();
}

pub fn printErr(io: std.Io, comptime fmt: []const u8, args: anytype) !void {
    var buf: [4096]u8 = undefined;
    var w = std.Io.File.stderr().writerStreaming(io, &buf);
    try w.interface.print(fmt, args);
    try w.interface.flush();
}

pub const Cli = struct {
    suite: []const u8,
    json_path: ?[]const u8 = null,
    verbose: bool = false,
    help: bool = false,
    valid: bool = true,
};

pub fn parseCli(allocator: std.mem.Allocator, args: []const []const u8, default_suite: []const u8) !Cli {
    var cli = Cli{ .suite = default_suite };
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--suite")) {
            i += 1;
            if (i >= args.len) {
                cli.valid = false;
                return cli;
            }
            cli.suite = try allocator.dupe(u8, args[i]);
        } else if (std.mem.eql(u8, arg, "--json")) {
            i += 1;
            if (i >= args.len) {
                cli.valid = false;
                return cli;
            }
            cli.json_path = try allocator.dupe(u8, args[i]);
        } else if (std.mem.eql(u8, arg, "--verbose") or std.mem.eql(u8, arg, "-v")) {
            cli.verbose = true;
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            cli.help = true;
        } else {
            cli.valid = false;
            return cli;
        }
    }
    return cli;
}

pub fn collectArgs(allocator: std.mem.Allocator, minimal: std.process.Init.Minimal) ![]const []const u8 {
    var it = minimal.args.iterate();
    defer it.deinit();
    _ = it.next(); // program name
    var list: std.ArrayList([]const u8) = .empty;
    while (it.next()) |arg| try list.append(allocator, try allocator.dupe(u8, arg));
    return list.toOwnedSlice(allocator);
}

pub fn readFile(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited);
}

pub fn suitePath(allocator: std.mem.Allocator, suite: []const u8, relative: []const u8) ![]const u8 {
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ suite, relative });
}

pub fn writeSummaryJson(allocator: std.mem.Allocator, summary: *const Summary) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(allocator, "{\"suite\":");
    try json.writeEscaped(allocator, &out, summary.title);
    try out.print(allocator, ",\"total\":{d},\"passed\":{d},\"byExpectation\":{{", .{ summary.total, summary.passed });
    for (summary.kinds, 0..) |k, idx| {
        if (idx > 0) try out.append(allocator, ',');
        try json.writeEscaped(allocator, &out, k.name);
        try out.print(allocator, ":{{\"pass\":{d},\"fail\":{d}}}", .{ k.pass, k.fail });
    }
    try out.appendSlice(allocator, "},\"failures\":[");
    var first = true;
    for (summary.results) |r| {
        if (r.ok) continue;
        if (!first) try out.append(allocator, ',');
        first = false;
        try out.appendSlice(allocator, "{\"id\":");
        try json.writeEscaped(allocator, &out, r.id);
        try out.appendSlice(allocator, ",\"expectation\":");
        try json.writeEscaped(allocator, &out, r.expectation);
        try out.appendSlice(allocator, ",\"message\":");
        try json.writeEscaped(allocator, &out, r.message);
        try out.append(allocator, '}');
    }
    try out.appendSlice(allocator, "]}");
    return out.toOwnedSlice(allocator);
}

pub fn resultMessage(ctx: *const Ctx) []const u8 {
    return ctx.message;
}

pub fn toU32(v: i64) ?u32 {
    if (v < 0 or v > std.math.maxInt(u32)) return null;
    return @intCast(v);
}
