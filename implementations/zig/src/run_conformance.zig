//! Runner for the Riffle 0.1.0 language conformance suite.
const std = @import("std");
const riffle = @import("riffle");
const json = @import("json.zig");
const common = @import("conformance_common.zig");
const model = riffle.model;
const diag = riffle.diagnostics;

pub const Ctx = common.Ctx;
const Result = common.Result;

const empty_array = [_]json.Value{};

fn jsonArray(v: ?json.Value) []const json.Value {
    return switch (v orelse return &empty_array) {
        .array => |items| items,
        else => &empty_array,
    };
}

fn isOneOf(name: []const u8, options: []const []const u8) bool {
    for (options) |opt| if (std.mem.eql(u8, opt, name)) return true;
    return false;
}

const Spec = struct { required: []const []const u8, optional: []const []const u8 };

fn caseSpec(expectation: []const u8) ?Spec {
    const specs = .{
        .{ "valid", &.{ "input", "expectedCanonical", "semantics" }, &.{ "accessors", "options", "encoding" } },
        .{ "invalid", &.{ "input", "errorCategory", "errorLine" }, &.{ "options", "encoding" } },
        .{ "write", &.{ "tree", "expectedCanonical" }, &.{"options"} },
        .{ "write-invalid", &.{"tree"}, &.{"options"} },
        .{ "path-valid", &.{ "path", "segments" }, &.{} },
        .{ "path-invalid", &.{ "path", "error" }, &.{} },
        .{ "stream-valid", &.{ "input", "expectedCanonical", "documents" }, &.{ "options", "encoding" } },
        .{ "stream-invalid", &.{ "input", "errorCategory", "errorLine" }, &.{ "options", "encoding" } },
        .{ "stream-write", &.{ "trees", "expectedCanonical" }, &.{"options"} },
        .{ "stream-write-invalid", &.{"trees"}, &.{"options"} },
    };
    inline for (specs) |s| {
        if (std.mem.eql(u8, expectation, s[0])) return .{ .required = s[1], .optional = s[2] };
    }
    return null;
}

fn checkAssertions(ctx: *Ctx, semantics: []const json.Value, accessors: []const json.Value) common.RunError!void {
    const kinds = [_][]const u8{ "string", "null", "map", "array", "missing" };
    const accessor_as = [_][]const u8{ "string", "integer32", "integer64", "decimal", "boolean", "map", "array", "null" };
    const access_errors = [_][]const u8{ "MISSING", "WRONG_KIND", "INVALID_FORMAT", "OUT_OF_RANGE", "INVALID_VALUE" };
    for (semantics) |assertion| {
        if (!assertion.isObject()) return ctx.manifestFail("undefined semantic assertion field");
        for (assertion.object) |field| {
            if (!isOneOf(field.key, &.{ "path", "kind", "value" })) return ctx.manifestFail("undefined semantic assertion field");
        }
        const kind = assertion.get("kind") orelse return ctx.manifestFail("undefined semantic kind");
        if (kind != .string or !isOneOf(kind.string, &kinds)) return ctx.manifestFail("undefined semantic kind");
        const has_value = assertion.has("value");
        if ((std.mem.eql(u8, kind.string, "string")) != has_value) {
            return ctx.manifestFail("a semantic value is given exactly for kind string");
        }
    }
    for (accessors) |accessor| {
        if (!accessor.isObject()) return ctx.manifestFail("undefined accessor field");
        for (accessor.object) |field| {
            if (!isOneOf(field.key, &.{ "path", "as", "value", "error" })) return ctx.manifestFail("undefined accessor field");
        }
        const as_val = accessor.get("as") orelse return ctx.manifestFail("undefined accessor as");
        if (as_val != .string or !isOneOf(as_val.string, &accessor_as)) return ctx.manifestFail("undefined accessor as");
        const collection = std.mem.eql(u8, as_val.string, "map") or std.mem.eql(u8, as_val.string, "array") or std.mem.eql(u8, as_val.string, "null");
        const has_value = accessor.has("value");
        const has_error = accessor.has("error");
        if ((has_value == has_error) and !collection) {
            return ctx.manifestFail("an accessor has exactly one of value or error");
        }
        if (has_value and collection) return ctx.manifestFail("map, array and null accessors take no value");
        if (has_error) {
            const err_val = accessor.get("error") orelse return ctx.manifestFail("undefined access error");
            if (err_val != .string or !isOneOf(err_val.string, &access_errors)) return ctx.manifestFail("undefined access error");
        }
    }
}

pub fn checkManifest(ctx: *Ctx, manifest: json.Value) common.RunError!void {
    if (!manifest.isObject()) return ctx.manifestFail("manifest is not a JSON object");
    for (manifest.object) |field| {
        if (!isOneOf(field.key, &.{ "schemaVersion", "cases", "description", "defaultEncoding", "defaultLineEndings" })) {
            return ctx.manifestFailFmt("undefined manifest field {s}", .{field.key});
        }
    }
    if (manifest.get("description")) |d| {
        if (d != .string) return ctx.manifestFail("description must be a string");
    }
    if (manifest.get("defaultEncoding")) |d| {
        if (d != .string or !std.mem.eql(u8, d.string, "UTF-8")) return ctx.manifestFail("manifest field 'defaultEncoding' has an unsupported value");
    }
    if (manifest.get("defaultLineEndings")) |d| {
        if (d != .string or !std.mem.eql(u8, d.string, "LF")) return ctx.manifestFail("manifest field 'defaultLineEndings' has an unsupported value");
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

pub fn checkCaseFields(ctx: *Ctx, case: json.Value) common.RunError!void {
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
    if (case.get("encoding")) |enc| {
        if (enc != .string or !isOneOf(enc.string, &.{ "UTF-8 with BOM", "invalid UTF-8" })) {
            return ctx.manifestFail("undefined encoding");
        }
    }
    if (case.get("options")) |opts| {
        if (!opts.isObject()) return ctx.manifestFail("undefined options key");
        for (opts.object) |field| {
            if (!std.mem.eql(u8, field.key, "maxDepth")) return ctx.manifestFail("undefined options key");
        }
        if (opts.get("maxDepth")) |m| {
            if (m != .number) return ctx.manifestFail("maxDepth must be a JSON number");
        }
    }
    if (std.mem.eql(u8, expectation, "invalid") or std.mem.eql(u8, expectation, "stream-invalid")) {
        const line = case.get("errorLine") orelse return ctx.manifestFail("errorLine must be a JSON number");
        if (line != .number) return ctx.manifestFail("errorLine must be a JSON number");
    }
    try checkAssertions(ctx, jsonArray(case.get("semantics")), jsonArray(case.get("accessors")));
    if (std.mem.eql(u8, expectation, "stream-valid") or std.mem.eql(u8, expectation, "stream-invalid") or
        std.mem.eql(u8, expectation, "stream-write") or std.mem.eql(u8, expectation, "stream-write-invalid"))
    {
        if (std.mem.eql(u8, expectation, "stream-valid")) {
            const documents = case.get("documents") orelse return ctx.manifestFail("documents must be a non-empty array");
            if (!documents.isArray() or documents.array.len == 0) return ctx.manifestFail("documents must be a non-empty array");
            for (documents.array) |doc| {
                if (!doc.isObject()) return ctx.manifestFail("undefined documents entry field");
                for (doc.object) |field| {
                    if (!isOneOf(field.key, &.{ "semantics", "accessors" })) return ctx.manifestFail("undefined documents entry field");
                }
                try checkAssertions(ctx, jsonArray(doc.get("semantics")), jsonArray(doc.get("accessors")));
            }
        }
        if (std.mem.eql(u8, expectation, "stream-write") or std.mem.eql(u8, expectation, "stream-write-invalid")) {
            const trees = case.get("trees") orelse return ctx.manifestFail("trees must be an array");
            if (!trees.isArray()) return ctx.manifestFail("trees must be an array");
        }
    }
    if (std.mem.eql(u8, expectation, "path-invalid")) {
        const err_val = case.get("error") orelse return ctx.manifestFail("undefined path error");
        if (err_val != .string or !isOneOf(err_val.string, &.{ "INVALID_PATH", "OUT_OF_RANGE" })) {
            return ctx.manifestFail("undefined path error");
        }
    }
    if (std.mem.eql(u8, expectation, "path-valid")) {
        const segments = case.get("segments") orelse return ctx.manifestFail("segments must be an array");
        if (!segments.isArray()) return ctx.manifestFail("segments must be an array");
        for (segments.array) |seg| {
            if (!seg.isObject() or seg.object.len != 1) return ctx.manifestFail("a segment is {key} or {index}");
            const key = seg.object[0].key;
            if (!std.mem.eql(u8, key, "key") and !std.mem.eql(u8, key, "index")) {
                return ctx.manifestFail("a segment is {key} or {index}");
            }
        }
    }
}

fn getString(case: json.Value, key: []const u8) []const u8 {
    const v = case.get(key).?;
    return v.string;
}

fn maxDepthOf(case: json.Value) diag.Options {
    if (case.get("options")) |opts| {
        if (opts.get("maxDepth")) |m| {
            const value = m.asInt() orelse 0;
            return .{ .max_depth = @intCast(@max(0, @min(value, 65535))) };
        }
    }
    return .{};
}

fn readCaseBytes(ctx: *Ctx, io: std.Io, suite: []const u8, relative: []const u8) ![]u8 {
    const path = try common.suitePath(ctx.allocator, suite, relative);
    return common.readFile(ctx.allocator, io, path) catch |err| {
        return ctx.failFmt("cannot read fixture {s}: {s}", .{ relative, @errorName(err) });
    };
}

fn checkBom(ctx: *Ctx, case: json.Value, data: []const u8) !void {
    if (case.get("encoding")) |enc| {
        if (enc == .string and std.mem.eql(u8, enc.string, "UTF-8 with BOM") and !std.mem.startsWith(u8, data, "\xEF\xBB\xBF")) {
            return ctx.fail("fixture marked 'UTF-8 with BOM' does not start with a BOM");
        }
    }
}

fn parseDocs(ctx: *Ctx, allocator: std.mem.Allocator, data: []const u8, depth: diag.Options) ![]model.Value {
    const parsed = try riffle.parse(allocator, data, depth);
    switch (parsed) {
        .failure => |d| {
            return ctx.failFmt("parse failed: {s} at line {d}", .{ d.category, d.line orelse 0 });
        },
        .success => |docs| return docs,
    }
}

fn checkSemantics(ctx: *Ctx, allocator: std.mem.Allocator, doc: *const model.Value, assertions: []const json.Value) !void {
    for (assertions) |assertion| {
        const path_val = assertion.get("path") orelse continue;
        const kind_val = assertion.get("kind") orelse continue;
        const path = if (path_val == .string) path_val.string else return ctx.fail("semantic path must be a string");
        const kind = kind_val.string;
        const resolved = try riffle.access.resolveText(allocator, doc, path);
        switch (resolved) {
            .failure => |d| {
                if (std.mem.eql(u8, kind, "missing") and std.mem.eql(u8, d.category, "MISSING")) continue;
                return ctx.failFmt("semantic {s}: expected {s}, got access error {s}", .{ path, kind, d.category });
            },
            .success => |value| {
                if (std.mem.eql(u8, kind, "missing")) return ctx.failFmt("semantic {s}: expected missing, found a value", .{path});
                if (std.mem.eql(u8, kind, "string")) {
                    if (value.data != .string) return ctx.failFmt("semantic {s}: expected string, got another kind", .{path});
                    const want = assertion.get("value").?;
                    if (want != .string or !std.mem.eql(u8, value.data.string, want.string)) {
                        return ctx.failFmt("semantic {s}: string text differs", .{path});
                    }
                } else if (std.mem.eql(u8, kind, "null")) {
                    if (!value.isNull()) return ctx.failFmt("semantic {s}: expected null, got another kind", .{path});
                } else if (std.mem.eql(u8, kind, "map")) {
                    if (!value.isMap()) return ctx.failFmt("semantic {s}: expected map", .{path});
                } else if (std.mem.eql(u8, kind, "array")) {
                    if (!value.isArray()) return ctx.failFmt("semantic {s}: expected array", .{path});
                }
            },
        }
    }
}

const InterpResult = union(enum) {
    value: []const u8,
    no_value: void,
    failure: diag.Diagnostic,
};

fn interpretAccessor(allocator: std.mem.Allocator, value: *const model.Value, as_name: []const u8) !InterpResult {
    if (std.mem.eql(u8, as_name, "string")) {
        switch (riffle.access.asString(value)) {
            .success => |s| return .{ .value = s },
            .failure => |d| return .{ .failure = d },
        }
    }
    if (std.mem.eql(u8, as_name, "integer32")) {
        switch (riffle.access.asInt32(value)) {
            .success => |n| return .{ .value = try std.fmt.allocPrint(allocator, "{d}", .{n}) },
            .failure => |d| return .{ .failure = d },
        }
    }
    if (std.mem.eql(u8, as_name, "integer64")) {
        switch (riffle.access.asInt64(value)) {
            .success => |n| return .{ .value = try std.fmt.allocPrint(allocator, "{d}", .{n}) },
            .failure => |d| return .{ .failure = d },
        }
    }
    if (std.mem.eql(u8, as_name, "decimal")) {
        switch (try riffle.access.asDecimal(allocator, value)) {
            .success => |dec| return .{ .value = try riffle.access.formatDecimal(allocator, dec) },
            .failure => |d| return .{ .failure = d },
        }
    }
    if (std.mem.eql(u8, as_name, "boolean")) {
        switch (riffle.access.asBoolean(value)) {
            .success => |b| return .{ .value = if (b) "true" else "false" },
            .failure => |d| return .{ .failure = d },
        }
    }
    if (std.mem.eql(u8, as_name, "map")) {
        switch (riffle.access.asMap(value)) {
            .success => return .no_value,
            .failure => |d| return .{ .failure = d },
        }
    }
    if (std.mem.eql(u8, as_name, "null")) {
        switch (riffle.access.asNull(value)) {
            .success => return .no_value,
            .failure => |d| return .{ .failure = d },
        }
    }
    switch (riffle.access.asArray(value)) {
        .success => return .no_value,
        .failure => |d| return .{ .failure = d },
    }
}

fn checkAccessors(ctx: *Ctx, allocator: std.mem.Allocator, doc: *const model.Value, accessors: []const json.Value) !void {
    for (accessors) |accessor| {
        const path_val = accessor.get("path") orelse continue;
        const as_val = accessor.get("as") orelse continue;
        const path = path_val.string;
        const as_name = as_val.string;
        // pcall equivalent: interpret returns failure rather than aborting.
        const resolved = try riffle.access.resolveText(allocator, doc, path);
        var result: InterpResult = undefined;
        switch (resolved) {
            .failure => |d| result = .{ .failure = d },
            .success => |value| result = try interpretAccessor(allocator, value, as_name),
        }
        const expected_error: ?[]const u8 = if (accessor.get("error")) |e| (if (e == .string) e.string else null) else null;
        switch (result) {
            .failure => |d| {
                if (expected_error) |want| {
                    if (std.mem.eql(u8, d.category, want)) continue;
                }
                return ctx.failFmt("accessor {s} as {s}: unexpected {s}", .{ path, as_name, d.category });
            },
            .no_value => {
                if (expected_error != null) return ctx.failFmt("accessor {s} as {s}: expected {s}, read succeeded", .{ path, as_name, expected_error.? });
            },
            .value => |got| {
                if (expected_error != null) return ctx.failFmt("accessor {s} as {s}: expected {s}, read succeeded", .{ path, as_name, expected_error.? });
                if (accessor.get("value")) |want| {
                    if (want != .string or !std.mem.eql(u8, got, want.string)) {
                        return ctx.failFmt("accessor {s} as {s}: got {s}, expected {s}", .{ path, as_name, got, if (want == .string) want.string else "" });
                    }
                }
            },
        }
    }
}

pub fn runValid(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    const data = try readCaseBytes(ctx, io, suite, getString(case, "input"));
    try checkBom(ctx, case, data);
    const depth = maxDepthOf(case);
    const docs = try parseDocs(ctx, allocator, data, depth);
    if (docs.len != 1) return ctx.failFmt("expected one document, got {d}", .{docs.len});
    const out_res = try riffle.write(allocator, docs, depth);
    const out = switch (out_res) {
        .failure => |d| return ctx.failFmt("writer refused: {s}", .{d.reason}),
        .success => |bytes| bytes,
    };
    const expected = try readCaseBytes(ctx, io, suite, getString(case, "expectedCanonical"));
    if (!std.mem.eql(u8, out, expected)) return ctx.fail("canonical bytes differ");
    const again = try parseDocs(ctx, allocator, out, depth);
    if (again.len != 1 or !(try model.semanticEqual(allocator, &docs[0], &again[0]))) {
        return ctx.fail("canonical output does not reparse to an equal tree");
    }
    const out2_res = try riffle.write(allocator, again, depth);
    const out2 = switch (out2_res) {
        .failure => return ctx.fail("second write refused"),
        .success => |bytes| bytes,
    };
    if (!std.mem.eql(u8, out2, out)) return ctx.fail("second write differs");
    try checkSemantics(ctx, allocator, &docs[0], jsonArray(case.get("semantics")));
    try checkAccessors(ctx, allocator, &docs[0], jsonArray(case.get("accessors")));
}

fn expectParseFailure(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    const data = try readCaseBytes(ctx, io, suite, getString(case, "input"));
    const parsed = try riffle.parse(allocator, data, maxDepthOf(case));
    switch (parsed) {
        .success => return ctx.failFmt("parsed, expected {s} at line {d}", .{ getString(case, "errorCategory"), case.get("errorLine").?.asInt() orelse 0 }),
        .failure => |d| {
            const want_cat = getString(case, "errorCategory");
            const want_line = case.get("errorLine").?.asInt() orelse -1;
            const got_line: i64 = @intCast(d.line orelse 0);
            if (!std.mem.eql(u8, d.category, want_cat) or got_line != want_line) {
                return ctx.failFmt("got {s} at line {d}, expected {s} at line {d}", .{ d.category, got_line, want_cat, want_line });
            }
        },
    }
}

const TreeBuild = union(enum) {
    value: model.Value,
    refused: void,
};

fn buildTree(ctx: *Ctx, allocator: std.mem.Allocator, notation: json.Value) !TreeBuild {
    switch (notation) {
        .string => |text| return .{ .value = model.Value.str(text, null, null) },
        .object => |fields| {
            if (fields.len != 1) return ctx.manifestFail("undefined tree notation");
            const key = fields[0].key;
            const value = fields[0].value;
            if (std.mem.eql(u8, key, "map") and value.isArray()) {
                var map: model.Map = .{};
                for (value.array) |pair| {
                    if (!pair.isArray() or pair.array.len != 2 or pair.array[0] != .string) {
                        return ctx.manifestFail("a map entry is a [key, value] pair");
                    }
                    const entry_key = pair.array[0].string;
                    if (model.mapHas(&map, entry_key)) return .refused;
                    const child = try buildTree(ctx, allocator, pair.array[1]);
                    switch (child) {
                        .refused => return .refused,
                        .value => |v| try model.mapAppend(allocator, &map, entry_key, v),
                    }
                }
                return .{ .value = .{ .data = .{ .map = map } } };
            }
            if (std.mem.eql(u8, key, "array") and value.isArray()) {
                var array: std.ArrayList(model.Value) = .empty;
                for (value.array) |item| {
                    const child = try buildTree(ctx, allocator, item);
                    switch (child) {
                        .refused => return .refused,
                        .value => |v| try array.append(allocator, v),
                    }
                }
                return .{ .value = .{ .data = .{ .array = array } } };
            }
            if (std.mem.eql(u8, key, "null") and value == .boolean and value.boolean) {
                return .{ .value = model.Value.nullValue(null, null) };
            }
            return ctx.manifestFail("undefined tree notation");
        },
        else => return ctx.manifestFail("undefined tree notation"),
    }
}

fn runWrite(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    const built = try buildTree(ctx, allocator, case.get("tree").?);
    const tree = switch (built) {
        .refused => return ctx.fail("writer refused the tree"),
        .value => |v| v,
    };
    const depth = maxDepthOf(case);
    const docs = [_]model.Value{tree};
    const out_res = try riffle.write(allocator, &docs, depth);
    const out = switch (out_res) {
        .failure => |d| return ctx.failFmt("writer refused the tree: {s}", .{d.reason}),
        .success => |bytes| bytes,
    };
    const expected = try readCaseBytes(ctx, io, suite, getString(case, "expectedCanonical"));
    if (!std.mem.eql(u8, out, expected)) return ctx.fail("canonical bytes differ");
    const parsed = try riffle.parse(allocator, out, depth);
    switch (parsed) {
        .failure => return ctx.fail("output does not parse"),
        .success => |again| {
            if (again.len != 1 or !(try model.semanticEqual(allocator, &again[0], &tree))) {
                return ctx.fail("output does not parse back to the tree");
            }
        },
    }
}

fn runWriteInvalid(ctx: *Ctx, allocator: std.mem.Allocator, case: json.Value) !void {
    const built = try buildTree(ctx, allocator, case.get("tree").?);
    const tree = switch (built) {
        .refused => return,
        .value => |v| v,
    };
    const docs = [_]model.Value{tree};
    const out_res = try riffle.write(allocator, &docs, maxDepthOf(case));
    switch (out_res) {
        .failure => return,
        .success => return ctx.fail("writer produced output for a tree no document can hold"),
    }
}

fn runPathValid(ctx: *Ctx, allocator: std.mem.Allocator, case: json.Value) !void {
    const path_text = getString(case, "path");
    const parsed = try riffle.parsePath(allocator, path_text);
    const segments = switch (parsed) {
        .failure => |d| return ctx.failFmt("path refused with {s}", .{d.category}),
        .success => |s| s,
    };
    const expected_segments = case.get("segments").?.array;
    if (segments.len != expected_segments.len) return ctx.fail("segments differ from expected");
    for (segments, expected_segments) |seg, expected| {
        const field = expected.object[0];
        switch (seg) {
            .key => |key| {
                if (!std.mem.eql(u8, field.key, "key") or field.value != .string or !std.mem.eql(u8, key, field.value.string)) {
                    return ctx.fail("segments differ from expected");
                }
            },
            .index => |idx| {
                if (!std.mem.eql(u8, field.key, "index") or field.value != .string) return ctx.fail("segments differ from expected");
                const got = try std.fmt.allocPrint(allocator, "{d}", .{idx});
                if (!std.mem.eql(u8, got, field.value.string)) return ctx.fail("segments differ from expected");
            },
        }
    }
    const rendered = try riffle.renderPath(allocator, segments);
    if (!std.mem.eql(u8, rendered, path_text)) return ctx.fail("rendered path differs");
}

fn runPathInvalid(ctx: *Ctx, allocator: std.mem.Allocator, case: json.Value) !void {
    const parsed = try riffle.parsePath(allocator, getString(case, "path"));
    switch (parsed) {
        .success => return ctx.fail("path accepted"),
        .failure => |d| {
            const want = getString(case, "error");
            if (!std.mem.eql(u8, d.category, want)) return ctx.failFmt("got {s}, expected {s}", .{ d.category, want });
        },
    }
}

fn runStreamValid(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    const data = try readCaseBytes(ctx, io, suite, getString(case, "input"));
    try checkBom(ctx, case, data);
    const depth = maxDepthOf(case);
    const docs = try parseDocs(ctx, allocator, data, depth);
    const expected_docs = case.get("documents").?.array;
    if (docs.len != expected_docs.len) return ctx.failFmt("expected {d} documents, got {d}", .{ expected_docs.len, docs.len });
    const out_res = try riffle.write(allocator, docs, depth);
    const out = switch (out_res) {
        .failure => |d| return ctx.failFmt("writer refused: {s}", .{d.reason}),
        .success => |bytes| bytes,
    };
    const expected = try readCaseBytes(ctx, io, suite, getString(case, "expectedCanonical"));
    if (!std.mem.eql(u8, out, expected)) return ctx.fail("canonical bytes differ");
    const again = try parseDocs(ctx, allocator, out, depth);
    if (again.len != docs.len) return ctx.fail("canonical output does not reparse to equal documents");
    for (docs, again) |*a, *b| {
        if (!(try model.semanticEqual(allocator, a, b))) return ctx.fail("canonical output does not reparse to equal documents");
    }
    const out2_res = try riffle.write(allocator, again, depth);
    const out2 = switch (out2_res) {
        .failure => return ctx.fail("second write refused"),
        .success => |bytes| bytes,
    };
    if (!std.mem.eql(u8, out2, out)) return ctx.fail("second write differs");
    for (docs, expected_docs) |*doc, expected_doc| {
        try checkSemantics(ctx, allocator, doc, jsonArray(expected_doc.get("semantics")));
        try checkAccessors(ctx, allocator, doc, jsonArray(expected_doc.get("accessors")));
    }
}

fn runStreamWrite(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    const trees_json = case.get("trees").?.array;
    var trees: std.ArrayList(model.Value) = .empty;
    for (trees_json) |notation| {
        const built = try buildTree(ctx, allocator, notation);
        switch (built) {
            .refused => return ctx.fail("writer refused the stream"),
            .value => |v| try trees.append(allocator, v),
        }
    }
    const depth = maxDepthOf(case);
    const out_res = try riffle.write(allocator, trees.items, depth);
    const out = switch (out_res) {
        .failure => |d| return ctx.failFmt("writer refused the stream: {s}", .{d.reason}),
        .success => |bytes| bytes,
    };
    const expected = try readCaseBytes(ctx, io, suite, getString(case, "expectedCanonical"));
    if (!std.mem.eql(u8, out, expected)) return ctx.fail("canonical bytes differ");
    const parsed = try riffle.parse(allocator, out, depth);
    const again = switch (parsed) {
        .failure => return ctx.fail("output does not parse"),
        .success => |d| d,
    };
    if (again.len != trees.items.len) return ctx.fail("output does not parse back to the trees");
    for (trees.items, again) |*tree, *doc| {
        if (!(try model.semanticEqual(allocator, tree, doc))) return ctx.fail("output does not parse back to the trees");
    }
}

fn runStreamWriteInvalid(ctx: *Ctx, allocator: std.mem.Allocator, case: json.Value) !void {
    const trees_json = case.get("trees").?.array;
    var trees: std.ArrayList(model.Value) = .empty;
    for (trees_json) |notation| {
        const built = try buildTree(ctx, allocator, notation);
        switch (built) {
            .refused => return,
            .value => |v| try trees.append(allocator, v),
        }
    }
    const out_res = try riffle.write(allocator, trees.items, maxDepthOf(case));
    switch (out_res) {
        .failure => return,
        .success => return ctx.fail("writer produced output for an invalid document stream"),
    }
}

fn runCase(ctx: *Ctx, allocator: std.mem.Allocator, io: std.Io, suite: []const u8, case: json.Value) !void {
    try checkCaseFields(ctx, case);
    const expectation = case.get("expectation").?.string;
    if (std.mem.eql(u8, expectation, "valid")) return runValid(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "invalid")) return expectParseFailure(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "write")) return runWrite(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "write-invalid")) return runWriteInvalid(ctx, allocator, case);
    if (std.mem.eql(u8, expectation, "path-valid")) return runPathValid(ctx, allocator, case);
    if (std.mem.eql(u8, expectation, "path-invalid")) return runPathInvalid(ctx, allocator, case);
    if (std.mem.eql(u8, expectation, "stream-valid")) return runStreamValid(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "stream-invalid")) return expectParseFailure(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "stream-write")) return runStreamWrite(ctx, allocator, io, suite, case);
    if (std.mem.eql(u8, expectation, "stream-write-invalid")) return runStreamWriteInvalid(ctx, allocator, case);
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
    const cli = try common.parseCli(allocator, args, "../../conformance");
    if (cli.help) {
        try common.printOut(init.io, "Usage: run-conformance [--suite DIR] [--json OUT] [--verbose]\n", .{});
        return 0;
    }
    if (!cli.valid) {
        try common.printErr(init.io, "usage: run-conformance [--suite DIR] [--json OUT] [--verbose]\n", .{});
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
    const summary = try common.summarize(allocator, init.io, results, "language conformance", cli.verbose);
    if (cli.json_path) |path| {
        const data = try common.writeSummaryJson(allocator, &summary);
        try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = data });
    }
    return if (summary.passed == summary.total) 0 else 1;
}
