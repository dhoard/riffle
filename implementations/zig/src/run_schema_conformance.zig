//! Runner for the Riffle schema version 0.1.0 conformance suite.
const std = @import("std");
const riffle = @import("riffle");
const json = @import("json.zig");
const common = @import("conformance_common.zig");
const model = riffle.model;
const diag = riffle.diagnostics;
const schema_mod = riffle.schema;

const Ctx = common.Ctx;
const Result = common.Result;

const HARNESS_PATTERN_PATH = "/root/keys/value/pattern";

fn jsonArray(v: ?json.Value) []const json.Value {
    const empty = [_]json.Value{};
    return switch (v orelse return &empty) {
        .array => |items| items,
        else => &empty,
    };
}

fn isOneOf(name: []const u8, options: []const []const u8) bool {
    for (options) |opt| if (std.mem.eql(u8, opt, name)) return true;
    return false;
}

const Spec = struct { required: []const []const u8, optional: []const []const u8 };

fn caseSpec(expectation: []const u8) ?Spec {
    const specs = .{
        .{ "schema-valid", &.{"schema"}, &.{} },
        .{ "schema-invalid", &.{ "schema", "problems" }, &.{} },
        .{ "document", &.{ "schema", "input", "problems" }, &.{} },
        .{ "defaults", &.{ "schema", "input" }, &.{ "expectedCanonical", "problems" } },
        .{ "pattern-valid", &.{ "pattern", "matches", "nonMatches" }, &.{} },
        .{ "pattern-invalid", &.{"pattern"}, &.{} },
        .{ "stream-document", &.{ "input", "problems" }, &.{ "schema", "schemas" } },
        .{ "stream-defaults", &.{"input"}, &.{ "schema", "schemas", "expectedCanonical", "problems" } },
        .{ "stream-misconfigured", &.{ "schemas", "input" }, &.{} },
    };
    inline for (specs) |s| {
        if (std.mem.eql(u8, expectation, s[0])) return .{ .required = s[1], .optional = s[2] };
    }
    return null;
}

fn isStreamExpectation(name: []const u8) bool {
    return std.mem.eql(u8, name, "stream-document") or std.mem.eql(u8, name, "stream-defaults") or std.mem.eql(u8, name, "stream-misconfigured");
}

fn checkManifest(ctx: *Ctx, manifest: json.Value) common.RunError!void {
    if (!manifest.isObject()) return ctx.manifestFail("manifest is not a JSON object");
    for (manifest.object) |field| {
        if (!isOneOf(field.key, &.{ "schemaVersion", "cases" })) return ctx.manifestFailFmt("undefined manifest field {s}", .{field.key});
    }
    const version = manifest.get("schemaVersion") orelse return ctx.manifestFail("schemaVersion must be 1");
    if (version != .number or version.asInt() != 1) return ctx.manifestFail("schemaVersion must be 1");
    const cases = manifest.get("cases") orelse return ctx.manifestFail("cases must be an array");
    if (!cases.isArray()) return ctx.manifestFail("cases must be an array");
    var seen = std.StringHashMapUnmanaged(void){};
    for (cases.array) |case| {
        if (!case.isObject()) return ctx.manifestFail("every case needs a string id");
        const id = case.get("id") orelse return ctx.manifestFail("every case needs a string id");
        if (id != .string) return ctx.manifestFail("every case needs a string id");
        if (seen.contains(id.string)) return ctx.manifestFail("duplicate case id");
        try seen.put(ctx.allocator, id.string, {});
    }
}

fn checkCaseFields(ctx: *Ctx, case: json.Value) common.RunError!void {
    const expectation_val = case.get("expectation") orelse return ctx.manifestFail("undefined expectation");
    if (expectation_val != .string) return ctx.manifestFail("undefined expectation");
    const expectation = expectation_val.string;
    const spec = caseSpec(expectation) orelse return ctx.manifestFailFmt("undefined expectation {s}", .{expectation});
    for (case.object) |field| {
        if (std.mem.eql(u8, field.key, "id") or std.mem.eql(u8, field.key, "expectation")) continue;
        if (!isOneOf(field.key, spec.required) and !isOneOf(field.key, spec.optional)) {
            return ctx.manifestFailFmt("undefined field {s} for {s}", .{ field.key, expectation });
        }
    }
    for (spec.required) |field| {
        if (!case.has(field)) return ctx.manifestFailFmt("missing field {s}", .{field});
    }
    const is_defaults = std.mem.eql(u8, expectation, "defaults") or std.mem.eql(u8, expectation, "stream-defaults");
    if (is_defaults and (case.has("expectedCanonical") == case.has("problems"))) {
        return ctx.manifestFail("a defaults case has exactly one of expectedCanonical or problems");
    }
    const is_stream_doc = std.mem.eql(u8, expectation, "stream-document") or std.mem.eql(u8, expectation, "stream-defaults");
    if (is_stream_doc and (case.has("schema") == case.has("schemas"))) {
        return ctx.manifestFail("a stream document case has exactly one of schema or schemas");
    }
    if (case.get("schemas")) |schemas| {
        if (!schemas.isArray() or schemas.array.len == 0) return ctx.manifestFail("schemas must be a non-empty array of strings");
        for (schemas.array) |s| {
            if (s != .string) return ctx.manifestFail("schemas must be a non-empty array of strings");
        }
    }
    const stream_exp = isStreamExpectation(expectation);
    if (case.get("problems")) |problems| {
        if (!problems.isArray()) return ctx.manifestFail("problems must be an array");
        for (problems.array) |problem| {
            if (!problem.isObject()) return ctx.manifestFail("a problem has exactly the required fields");
            const fields: []const []const u8 = if (stream_exp) &.{ "category", "path", "line", "document" } else &.{ "category", "path", "line" };
            if (problem.object.len != fields.len) return ctx.manifestFail("a problem has exactly the required fields");
            for (problem.object) |field| {
                if (!isOneOf(field.key, fields)) return ctx.manifestFail("a problem has an undefined field");
            }
        }
    }
    for ([_][]const u8{ "matches", "nonMatches" }) |field_name| {
        if (case.get(field_name)) |arr| {
            if (!arr.isArray()) return ctx.manifestFailFmt("{s} must be an array of strings", .{field_name});
            for (arr.array) |t| {
                if (t != .string) return ctx.manifestFailFmt("{s} must be an array of strings", .{field_name});
            }
        }
    }
    if (case.get("pattern")) |p| {
        if (p != .string) return ctx.manifestFail("pattern must be a string");
    }
}

fn lineMatches(problem: diag.Problem, expected: json.Value) bool {
    if (expected == .null) return problem.line == null;
    if (expected != .number) return false;
    const want = expected.asInt() orelse return false;
    if (problem.line) |line| return @as(i64, @intCast(line)) == want;
    return false;
}

fn compareProblems(ctx: *Ctx, got: []const diag.Problem, expected_arr: []const json.Value) !void {
    var same = got.len == expected_arr.len;
    if (same) {
        for (got, expected_arr) |p, want| {
            const want_cat = want.get("category").?.string;
            const want_path = want.get("path").?.string;
            const want_line = want.get("line").?;
            if (!std.mem.eql(u8, p.category, want_cat) or !std.mem.eql(u8, p.path, want_path) or !lineMatches(p, want_line)) {
                same = false;
                break;
            }
        }
    }
    if (same) return;
    var lines: std.ArrayList(u8) = .empty;
    try lines.appendSlice(ctx.allocator, "problem lists differ\n  got:");
    if (got.len == 0) try lines.appendSlice(ctx.allocator, "\n    (none)");
    for (got) |p| {
        try lines.print(ctx.allocator, "\n    {s} {s} {?d}", .{ p.category, p.path, p.line });
    }
    try lines.appendSlice(ctx.allocator, "\n  expected:");
    if (expected_arr.len == 0) try lines.appendSlice(ctx.allocator, "\n    (none)");
    for (expected_arr) |w| {
        const cat = if (w.get("category")) |v| (if (v == .string) v.string else "") else "";
        const path = if (w.get("path")) |v| (if (v == .string) v.string else "") else "";
        const line = if (w.get("line")) |v| (if (v == .number) v.asInt() orelse 0 else 0) else 0;
        try lines.print(ctx.allocator, "\n    {s} {s} {d}", .{ cat, path, line });
    }
    return ctx.fail(lines.items);
}

fn compareStreamProblems(ctx: *Ctx, got: []const diag.DocumentProblem, expected_arr: []const json.Value) !void {
    var same = got.len == expected_arr.len;
    if (same) {
        for (got, expected_arr) |p, want| {
            const want_doc = want.get("document").?.asInt() orelse -1;
            const want_cat = want.get("category").?.string;
            const want_path = want.get("path").?.string;
            const want_line = want.get("line").?;
            if (@as(i64, @intCast(p.document)) != want_doc or !std.mem.eql(u8, p.problem.category, want_cat) or !std.mem.eql(u8, p.problem.path, want_path) or !lineMatches(p.problem, want_line)) {
                same = false;
                break;
            }
        }
    }
    if (same) return;
    var lines: std.ArrayList(u8) = .empty;
    try lines.appendSlice(ctx.allocator, "problem lists differ\n  got:");
    if (got.len == 0) try lines.appendSlice(ctx.allocator, "\n    (none)");
    for (got) |p| {
        try lines.print(ctx.allocator, "\n    doc {d} {s} {s} {?d}", .{ p.document, p.problem.category, p.problem.path, p.problem.line });
    }
    try lines.appendSlice(ctx.allocator, "\n  expected:");
    if (expected_arr.len == 0) try lines.appendSlice(ctx.allocator, "\n    (none)");
    for (expected_arr) |w| {
        const doc = w.get("document").?.asInt() orelse 0;
        const cat = w.get("category").?.string;
        const path = w.get("path").?.string;
        const line = w.get("line").?.asInt() orelse 0;
        try lines.print(ctx.allocator, "\n    doc {d} {s} {s} {d}", .{ doc, cat, path, line });
    }
    return ctx.fail(lines.items);
}

fn readBytes(ctx: *Ctx, io: std.Io, suite: []const u8, relative: []const u8) ![]u8 {
    const path = try common.suitePath(ctx.allocator, suite, relative);
    return common.readFile(ctx.allocator, io, path) catch |err| return ctx.failFmt("cannot read {s}: {s}", .{ relative, @errorName(err) });
}

const LoadOutcome = union(enum) {
    success: schema_mod.Schema,
    parse_error: diag.Diagnostic,
    schema_error: []diag.Problem,
};

fn loadSchemaBytes(ctx: *Ctx, allocator: std.mem.Allocator, data: []const u8) !LoadOutcome {
    const result = try schema_mod.loadSchema(allocator, data, .{});
    return switch (result) {
        .success => |s| .{ .success = s },
        .parse_error => |d| blk: {
            _ = ctx;
            break :blk .{ .parse_error = d };
        },
        .schema_error => |p| .{ .schema_error = p },
    };
}

fn loadOk(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, relative: []const u8) !schema_mod.Schema {
    const data = try readBytes(ctx, io, suite, relative);
    const loaded = try loadSchemaBytes(ctx, allocator, data);
    switch (loaded) {
        .success => |s| return s,
        .parse_error => |d| return ctx.failFmt("schema does not parse: {s} at line {d}", .{ d.category, d.line orelse 0 }),
        .schema_error => |problems| {
            var lines: std.ArrayList(u8) = .empty;
            try lines.appendSlice(ctx.allocator, "schema did not load:");
            for (problems) |p| try lines.print(ctx.allocator, "\n    {s} {s} {?d}", .{ p.category, p.path, p.line });
            return ctx.fail(lines.items);
        },
    }
}

fn parseInput(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, relative: []const u8) !model.Value {
    const data = try readBytes(ctx, io, suite, relative);
    const parsed = try riffle.parseOne(allocator, data, .{});
    return switch (parsed) {
        .success => |docs| docs[0],
        .failure => |d| ctx.failFmt("document does not parse: {s} at line {d}", .{ d.category, d.line orelse 0 }),
    };
}

pub fn runSchemaValid(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    _ = try loadOk(ctx, allocator, io, suite, case.get("schema").?.string);
}

pub fn runSchemaInvalid(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    const data = try readBytes(ctx, io, suite, case.get("schema").?.string);
    const loaded = try loadSchemaBytes(ctx, allocator, data);
    switch (loaded) {
        .success => return ctx.fail("schema loaded, expected problems"),
        .parse_error => |d| return ctx.failFmt("schema does not parse: {s} at line {d}", .{ d.category, d.line orelse 0 }),
        .schema_error => |problems| try compareProblems(ctx, problems, case.get("problems").?.array),
    }
}

pub fn runDocument(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    const schema = try loadOk(ctx, allocator, io, suite, case.get("schema").?.string);
    const doc = try parseInput(ctx, allocator, io, suite, case.get("input").?.string);
    const problems = try schema_mod.validate(allocator, &schema, &doc);
    try compareProblems(ctx, problems, case.get("problems").?.array);
}

pub fn runDefaults(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    const schema = try loadOk(ctx, allocator, io, suite, case.get("schema").?.string);
    const doc = try parseInput(ctx, allocator, io, suite, case.get("input").?.string);
    const result = try schema_mod.applyDefaults(allocator, &schema, &doc, .{});
    switch (result) {
        .validation_problems => |problems| {
            if (case.get("problems")) |expected| {
                try compareProblems(ctx, problems, expected.array);
                return;
            }
            return ctx.fail("defaults reported problems");
        },
        .success => |filled| {
            if (case.has("problems")) return ctx.fail("defaults succeeded, expected problems");
            const docs = [_]model.Value{filled};
            const written = try riffle.write(allocator, &docs, .{});
            const out = switch (written) {
                .failure => |d| return ctx.failFmt("writer refused defaults result: {s}", .{d.reason}),
                .success => |bytes| bytes,
            };
            const expected = try readBytes(ctx, io, suite, case.get("expectedCanonical").?.string);
            if (!std.mem.eql(u8, out, expected)) return ctx.fail("canonical bytes differ");
        },
        .write_error => |d| return ctx.failFmt("defaults write error: {s}", .{d.reason}),
        .configuration => |d| return ctx.failFmt("defaults configuration error: {s}", .{d.reason}),
    }
}

const StreamSchemas = struct {
    storage: []schema_mod.Schema,
    pointers: []const *const schema_mod.Schema,
    policy: schema_mod.Policy,
};

fn streamSchemas(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !StreamSchemas {
    if (case.get("schema")) |s| {
        const storage = try allocator.alloc(schema_mod.Schema, 1);
        storage[0] = try loadOk(ctx, allocator, io, suite, s.string);
        const pointers = try allocator.alloc(*const schema_mod.Schema, 1);
        pointers[0] = &storage[0];
        return .{ .storage = storage, .pointers = pointers, .policy = .{ .uniform = &storage[0] } };
    }
    const relatives = case.get("schemas").?.array;
    const storage = try allocator.alloc(schema_mod.Schema, relatives.len);
    const pointers = try allocator.alloc(*const schema_mod.Schema, relatives.len);
    for (relatives, 0..) |rel, i| {
        storage[i] = try loadOk(ctx, allocator, io, suite, rel.string);
        pointers[i] = &storage[i];
    }
    return .{ .storage = storage, .pointers = pointers, .policy = .{ .list = pointers } };
}

fn parseStream(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, relative: []const u8) ![]model.Value {
    const data = try readBytes(ctx, io, suite, relative);
    const parsed = try riffle.parse(allocator, data, .{});
    return switch (parsed) {
        .success => |docs| docs,
        .failure => |d| ctx.failFmt("stream does not parse: {s} at line {d}", .{ d.category, d.line orelse 0 }),
    };
}

pub fn runStreamDocument(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    const schemas = try streamSchemas(ctx, allocator, io, suite, case);
    const docs = try parseStream(ctx, allocator, io, suite, case.get("input").?.string);
    const result = try schema_mod.validateDocuments(allocator, docs, schemas.policy);
    switch (result) {
        .success => |problems| try compareStreamProblems(ctx, problems, case.get("problems").?.array),
        .configuration => |d| return ctx.failFmt("stream configuration error: {s}", .{d.reason}),
    }
}

pub fn runStreamDefaults(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    const schemas = try streamSchemas(ctx, allocator, io, suite, case);
    const docs = try parseStream(ctx, allocator, io, suite, case.get("input").?.string);
    const result = try schema_mod.applyDefaultsDocuments(allocator, docs, schemas.policy, .{});
    switch (result) {
        .validation_problems => |problems| {
            if (case.get("problems")) |expected| {
                try compareStreamProblems(ctx, problems, expected.array);
                return;
            }
            return ctx.fail("stream defaults reported problems");
        },
        .success => |filled| {
            if (case.has("problems")) return ctx.fail("stream defaults succeeded, expected problems");
            const written = try riffle.write(allocator, filled, .{});
            const out = switch (written) {
                .failure => |d| return ctx.failFmt("writer refused stream defaults result: {s}", .{d.reason}),
                .success => |bytes| bytes,
            };
            const expected = try readBytes(ctx, io, suite, case.get("expectedCanonical").?.string);
            if (!std.mem.eql(u8, out, expected)) return ctx.fail("canonical bytes differ");
        },
        .configuration => |d| return ctx.failFmt("stream configuration error: {s}", .{d.reason}),
        .write_error => |d| return ctx.failFmt("stream write error: {s}", .{d.reason}),
    }
}

pub fn runStreamMisconfigured(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    const schemas = try streamSchemas(ctx, allocator, io, suite, case);
    const docs = try parseStream(ctx, allocator, io, suite, case.get("input").?.string);
    const result = try schema_mod.validateDocuments(allocator, docs, schemas.policy);
    switch (result) {
        .configuration => return,
        .success => return ctx.fail("stream validation accepted a misconfigured schema list"),
    }
}

fn harnessSchema(ctx: *Ctx, allocator: std.mem.Allocator, pattern_text: []const u8) !LoadOutcome {
    const value_node = model.Value{ .data = .{ .map = blk: {
        var m: model.Map = .{};
        try m.entries.append(allocator, .{ .key = "type", .value = model.Value.str("string", null, null) });
        try m.entries.append(allocator, .{ .key = "pattern", .value = model.Value.str(pattern_text, null, null) });
        break :blk m;
    } } };
    const keys_node = model.Value{ .data = .{ .map = blk: {
        var m: model.Map = .{};
        try m.entries.append(allocator, .{ .key = "value", .value = value_node });
        break :blk m;
    } } };
    const root_node = model.Value{ .data = .{ .map = blk: {
        var m: model.Map = .{};
        try m.entries.append(allocator, .{ .key = "type", .value = model.Value.str("map", null, null) });
        try m.entries.append(allocator, .{ .key = "keys", .value = keys_node });
        break :blk m;
    } } };
    const tree = model.Value{ .data = .{ .map = blk: {
        var m: model.Map = .{};
        try m.entries.append(allocator, .{ .key = "riffleSchema", .value = model.Value.str("0.1.0", null, null) });
        try m.entries.append(allocator, .{ .key = "root", .value = root_node });
        break :blk m;
    } } };
    const docs = [_]model.Value{tree};
    const written = try riffle.write(allocator, &docs, .{});
    const bytes = switch (written) {
        .failure => return ctx.failFmt("harness writer refused: {s}", .{written.failure.reason}),
        .success => |b| b,
    };
    return loadSchemaBytes(ctx, allocator, bytes);
}

pub fn runPatternValid(ctx: *Ctx, allocator: std.mem.Allocator, case: json.Value) !void {
    const loaded = try harnessSchema(ctx, allocator, case.get("pattern").?.string);
    const schema = switch (loaded) {
        .success => |s| s,
        .parse_error => |d| return ctx.failFmt("pattern schema does not parse: {s}", .{d.category}),
        .schema_error => |problems| {
            var lines: std.ArrayList(u8) = .empty;
            try lines.appendSlice(ctx.allocator, "pattern rejected:");
            for (problems) |p| try lines.print(ctx.allocator, "\n    {s} {s}", .{ p.category, p.path });
            return ctx.fail(lines.items);
        },
    };
    for (case.get("matches").?.array) |text| {
        const doc = model.Value{ .data = .{ .map = blk: {
            var m: model.Map = .{};
            try m.entries.append(allocator, .{ .key = "value", .value = model.Value.str(text.string, null, null) });
            break :blk m;
        } } };
        const problems = try schema_mod.validate(allocator, &schema, &doc);
        if (problems.len > 0) return ctx.failFmt("pattern should match {s}", .{text.string});
    }
    for (case.get("nonMatches").?.array) |text| {
        const doc = model.Value{ .data = .{ .map = blk: {
            var m: model.Map = .{};
            try m.entries.append(allocator, .{ .key = "value", .value = model.Value.str(text.string, null, null) });
            break :blk m;
        } } };
        const problems = try schema_mod.validate(allocator, &schema, &doc);
        if (problems.len != 1 or !std.mem.eql(u8, problems[0].category, "PATTERN_MISMATCH") or !std.mem.eql(u8, problems[0].path, "/value")) {
            return ctx.failFmt("pattern should not match {s}", .{text.string});
        }
    }
}

pub fn runPatternInvalid(ctx: *Ctx, allocator: std.mem.Allocator, case: json.Value) !void {
    const loaded = try harnessSchema(ctx, allocator, case.get("pattern").?.string);
    switch (loaded) {
        .success => return ctx.fail("pattern accepted, expected INVALID_PATTERN"),
        .parse_error => |d| return ctx.failFmt("pattern schema does not parse: {s}", .{d.category}),
        .schema_error => |problems| {
            if (problems.len != 1 or !std.mem.eql(u8, problems[0].category, "INVALID_PATTERN") or !std.mem.eql(u8, problems[0].path, HARNESS_PATTERN_PATH)) {
                var lines: std.ArrayList(u8) = .empty;
                try lines.appendSlice(ctx.allocator, "got:");
                for (problems) |p| try lines.print(ctx.allocator, "\n    {s} {s}", .{ p.category, p.path });
                return ctx.fail(lines.items);
            }
        },
    }
}

fn runCase(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    try checkCaseFields(ctx, case);
    const expectation = case.get("expectation").?.string;
    if (std.mem.eql(u8, expectation, "schema-valid")) return runSchemaValid(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "schema-invalid")) return runSchemaInvalid(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "document")) return runDocument(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "defaults")) return runDefaults(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "pattern-valid")) return runPatternValid(ctx, allocator, case);
    if (std.mem.eql(u8, expectation, "pattern-invalid")) return runPatternInvalid(ctx, allocator, case);
    if (std.mem.eql(u8, expectation, "stream-document")) return runStreamDocument(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "stream-defaults")) return runStreamDefaults(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "stream-misconfigured")) return runStreamMisconfigured(ctx, allocator, io, suite, case);
    return ctx.manifestFail("undefined expectation");
}

pub fn runSuite(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, manifest: json.Value) ![]Result {
    var results: std.ArrayList(Result) = .empty;
    const cases = manifest.get("cases").?.array;
    for (cases) |case| {
        const id = case.get("id").?.string;
        const expectation_val = case.get("expectation") orelse json.Value{ .string = "undefined" };
        const expectation = if (expectation_val == .string) expectation_val.string else "undefined";
        ctx.message = "";
        const ok = if (runCase(ctx, allocator, io, suite, case)) |_| true else |err| switch (err) {
            error.CaseFailure => false,
            error.ManifestError => blk: {
                ctx.message = try std.fmt.allocPrint(allocator, "manifest violation: {s}", .{ctx.message});
                break :blk false;
            },
            error.OutOfMemory => return error.OutOfMemory,
            else => return err,
        };
        try results.append(allocator, .{ .id = id, .expectation = expectation, .ok = ok, .message = if (ok) "" else ctx.message });
    }
    return results.toOwnedSlice(allocator);
}

pub fn main(init: std.process.Init) !u8 {
    const allocator = init.arena.allocator();
    const args = try common.collectArgs(allocator, init.minimal);
    const cli = try common.parseCli(allocator, args, "../../conformance/schema");
    if (cli.help) {
        try common.printOut(init.io, "Usage: run-schema-conformance [--suite DIR] [--json OUT] [--verbose]\n", .{});
        return 0;
    }
    if (!cli.valid) {
        try common.printErr(init.io, "usage: run-schema-conformance [--suite DIR] [--json OUT] [--verbose]\n", .{});
        return 2;
    }
    const manifest_path = try common.suitePath(allocator, cli.suite, "manifest.json");
    const raw = common.readFile(allocator, init.io, manifest_path) catch |err| {
        try common.printErr(init.io, "manifest rejected: cannot read manifest: {s}\n", .{@errorName(err)});
        return 2;
    };
    const manifest = json.decode(allocator, raw) catch {
        try common.printErr(init.io, "manifest rejected: invalid JSON\n", .{});
        return 2;
    };
    var ctx = Ctx{ .allocator = allocator };
    checkManifest(&ctx, manifest) catch |err| switch (err) {
        error.ManifestError => {
            try common.printErr(init.io, "manifest rejected: {s}\n", .{ctx.message});
            return 2;
        },
        else => return err,
    };
    const results = try runSuite(&ctx, allocator, init.io, cli.suite, manifest);
    const summary = try common.summarize(allocator, init.io, results, "schema conformance", cli.verbose);
    if (cli.json_path) |path| {
        const data = try common.writeSummaryJson(allocator, &summary);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = data });
    }
    return if (summary.passed == summary.total) 0 else 1;
}
