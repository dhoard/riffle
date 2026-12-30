const std = @import("std");
const riffle = @import("riffle");
const model = riffle.model;
const json = @import("json.zig");
const run_conformance = @import("run_conformance.zig");

fn parseOk(a: std.mem.Allocator, text: []const u8) !model.Value {
    const result = try riffle.parseOne(a, text, .{});
    return switch (result) {
        .success => |docs| docs[0],
        .failure => |d| {
            std.debug.print("parse failed: {s} at line {?d}\n", .{ d.category, d.line });
            return error.TestUnexpectedResult;
        },
    };
}

fn parseFails(a: std.mem.Allocator, text: []const u8, category: []const u8) !void {
    const result = try riffle.parse(a, text, .{});
    switch (result) {
        .success => return error.TestUnexpectedResult,
        .failure => |d| try std.testing.expectEqualStrings(category, d.category),
    }
}

fn writeOk(a: std.mem.Allocator, value: *const model.Value) ![]u8 {
    const result = try riffle.writeOne(a, value, .{});
    return switch (result) {
        .success => |bytes| bytes,
        .failure => |d| {
            std.debug.print("write failed: {s} {s}\n", .{ d.category, d.reason });
            return error.TestUnexpectedResult;
        },
    };
}

fn expectAccessError(a: std.mem.Allocator, doc: *const model.Value, path: []const u8, category: []const u8) !void {
    const result = try riffle.access.resolveText(a, doc, path);
    switch (result) {
        .success => return error.TestUnexpectedResult,
        .failure => |d| try std.testing.expectEqualStrings(category, d.category),
    }
}

test "quick example" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try parseOk(a, "port = 8080\nnullable ~\n");
    try std.testing.expectEqualStrings("port = 8080\nnullable ~\n", try writeOk(a, &doc));
    const port = try riffle.access.resolveText(a, &doc, "/port");
    try std.testing.expect(port == .success);
    try std.testing.expectEqual(@as(i64, 8080), riffle.access.asInt64(port.success).success);
    const nullable = try riffle.access.resolveText(a, &doc, "/nullable");
    try std.testing.expect(riffle.access.isNullValue(nullable.success));
}

test "duplicate keys are refused in builders and nested maps" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var doc = try parseOk(a, "owner ~\nchild {\n    owner ~\n}\n");
    try std.testing.expectError(error.DuplicateKey, model.mapAppend(a, &doc.data.map, "owner", model.Value.nullValue(null, null)));
    try std.testing.expectEqualStrings("owner ~\nchild {\n    owner ~\n}\n", try writeOk(a, &doc));

    const child = model.mapGetMut(&doc.data.map, "child").?;
    try child.data.map.entries.append(a, .{ .key = "owner", .value = model.Value.str("other", null, null) });
    const result = try riffle.writeOne(a, &doc, .{});
    try std.testing.expect(result == .failure);
    try std.testing.expectEqualStrings("INVALID_TREE", result.failure.category);
}

test "single-line text and paired quotation marks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try parseOk(a, "a = hello\nb = \"  keep  \"\nc = \"\"hello\"\"\nd = \"hello\ne = hello\"\nf =\ng = \"\"\nh = a\\nb\n");
    const map = &doc.data.map;
    try std.testing.expectEqualStrings("hello", model.mapGet(map, "a").?.data.string);
    try std.testing.expectEqualStrings("  keep  ", model.mapGet(map, "b").?.data.string);
    try std.testing.expectEqualStrings("\"hello\"", model.mapGet(map, "c").?.data.string);
    try std.testing.expectEqualStrings("\"hello", model.mapGet(map, "d").?.data.string);
    try std.testing.expectEqualStrings("hello\"", model.mapGet(map, "e").?.data.string);
    try std.testing.expectEqualStrings("", model.mapGet(map, "f").?.data.string);
    try std.testing.expectEqualStrings("", model.mapGet(map, "g").?.data.string);
    try std.testing.expectEqualStrings("a\\nb", model.mapGet(map, "h").?.data.string);
    const doc2 = try parseOk(a, "k = \"\"x\"\"\n");
    try std.testing.expectEqualStrings("k = \"\"x\"\"\n", try writeOk(a, &doc2));
}

test "introducers and source locations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try parseOk(a, "lit =   text\nempty =\nnil ~\nm {\n}\na [\n    ~\n]\nh < EOF\n    body\n    EOF\n");
    const map = &doc.data.map;
    try std.testing.expectEqualStrings("text", model.mapGet(map, "lit").?.data.string);
    try std.testing.expectEqualStrings("", model.mapGet(map, "empty").?.data.string);
    try std.testing.expect(model.mapGet(map, "nil").?.isNull());
    try std.testing.expect(model.mapGet(map, "m").?.isMap());
    const arr = model.mapGet(map, "a").?;
    try std.testing.expect(arr.data.array.items[0].isNull());
    try std.testing.expectEqualStrings("body", model.mapGet(map, "h").?.data.string);
    try std.testing.expectEqual(@as(?u32, 1), model.mapGet(map, "lit").?.line);
    try std.testing.expectEqual(@as(?u32, 6), arr.line);
    try std.testing.expectEqual(@as(?u32, 7), arr.data.array.items[0].line);
    try std.testing.expectEqual(@as(?u32, 9), model.mapGet(map, "h").?.line);
}

test "heredoc delimiter collision selection" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try parseOk(a, "k = hello\nm < END\n    EOF\n    EOF1\n    text\n    END\n");
    try std.testing.expectEqualStrings("EOF\nEOF1\ntext", model.mapGet(&doc.data.map, "m").?.data.string);
    try std.testing.expectEqualStrings("k = hello\nm < EOF2\n    EOF\n    EOF1\n    text\n    EOF2\n", try writeOk(a, &doc));
}

test "comments and document separators" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed = try riffle.parse(a, "# comment\n/#\n#/\na = 1\n---\nb = 2\n", .{});
    try std.testing.expect(parsed == .success);
    const docs = parsed.success;
    try std.testing.expectEqual(@as(usize, 2), docs.len);
    try std.testing.expectEqualStrings("---\na = 1\n---\nb = 2\n", (try riffle.write(a, docs, .{})).success);
    const d2 = try parseOk(a, "k = ---\nh < EOF\n    ---\n    EOF\n");
    try std.testing.expectEqualStrings("---", model.mapGet(&d2.data.map, "k").?.data.string);
    try std.testing.expectEqualStrings("---", model.mapGet(&d2.data.map, "h").?.data.string);
}

test "invalid document categories and precedence" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try parseFails(a, "a = x\x01y\n", "INVALID_CHARACTER");
    try parseFails(a, "a = 1\rb = 2\n", "INVALID_LINE_ENDING");
    try parseFails(a, "\xff", "INVALID_UTF8");
    try parseFails(a, "k = a\nk = b\n", "DUPLICATE_KEY");
    try parseFails(a, "k {}\n", "TRAILING_TOKENS");
    try parseFails(a, "k =~\n", "INVALID_VALUE");
    try parseFails(a, "a {\n", "UNCLOSED_COLLECTION");
    try parseFails(a, "/# open\n", "UNCLOSED_COMMENT");
    try parseFails(a, "a {\n]\n", "MISMATCHED_CLOSER");
    try parseFails(a, "a {\n---\n}\n", "UNEXPECTED_SEPARATOR");
    try parseFails(a, "k \"x\"\n", "MISSING_ENTRY_DELIMITER");
}

test "depth limits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(a, "a {\n");
    var i: usize = 0;
    while (i < 256) : (i += 1) try text.appendSlice(a, "b {\n");
    const result = try riffle.parse(a, text.items, .{});
    try std.testing.expect(result == .failure);
    try std.testing.expectEqualStrings("RESOURCE_LIMIT_EXCEEDED", result.failure.category);
    const one = try riffle.parseOne(a, "a {\n}\n", .{ .max_depth = 1 });
    try std.testing.expect(one == .success);
    const zero = try riffle.parseOne(a, "a {\n", .{ .max_depth = 0 });
    try std.testing.expect(zero == .failure);
    try std.testing.expectEqualStrings("RESOURCE_LIMIT_EXCEEDED", zero.failure.category);
    const badcfg = try riffle.parseOne(a, "", .{ .max_depth = 257 });
    try std.testing.expectEqualStrings("INVALID_CONFIGURATION", badcfg.failure.category);
    const deep = try parseOk(a, "a {\nb {\nc =\n}\n}\n");
    const c = try riffle.access.resolveText(a, &deep, "/a/b/c");
    try std.testing.expectEqualStrings("", c.success.data.string);
}

test "write refusals and heredoc output" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: model.Map = .{};
    try m.entries.append(a, .{ .key = "k", .value = model.Value.str("a\rb", null, null) });
    const bad = model.Value{ .data = .{ .map = m } };
    const r1 = try riffle.writeOne(a, &bad, .{});
    try std.testing.expect(r1 == .failure);
    var m2: model.Map = .{};
    try m2.entries.append(a, .{ .key = "bad key", .value = model.Value.str("x", null, null) });
    const bad_key = model.Value{ .data = .{ .map = m2 } };
    try std.testing.expect((try riffle.writeOne(a, &bad_key, .{})) == .failure);
    const empty = try riffle.write(a, &.{}, .{});
    try std.testing.expect(empty == .failure);
    var m3: model.Map = .{};
    try m3.entries.append(a, .{ .key = "k", .value = model.Value.str("line one\nline two \xe2\x98\xba", null, null) });
    const multi = model.Value{ .data = .{ .map = m3 } };
    try std.testing.expectEqualStrings("k < EOF\n    line one\n    line two \xe2\x98\xba\n    EOF\n", try writeOk(a, &multi));
}

test "semantic equality ignores map order but preserves types" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try parseOk(a, "x {\n a = 1\n b = 2\n}\n");
    const y = try parseOk(a, "x {\n b = 2\n a = 1\n}\n");
    try std.testing.expect(try model.semanticEqual(a, &x, &y));
    const n1 = try parseOk(a, "n ~\n");
    const n2 = try parseOk(a, "n = null\n");
    try std.testing.expect(!(try model.semanticEqual(a, &n1, &n2)));
    const n3 = try parseOk(a, "n ~\n");
    try std.testing.expect(try model.semanticEqual(a, &n1, &n3));
}

test "paths and access" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const parsed = try riffle.parsePath(a, "/server/endpoints[0]/port");
    try std.testing.expect(parsed == .success);
    try std.testing.expectEqual(@as(usize, 4), parsed.success.len);
    try std.testing.expectEqualStrings("/server/endpoints[0]/port", try riffle.renderPath(a, parsed.success));
    const root = try riffle.parsePath(a, "/");
    try std.testing.expectEqualStrings("/", try riffle.renderPath(a, root.success));
    try std.testing.expectEqualStrings("INVALID_PATH", (try riffle.parsePath(a, "a/b")).failure.category);
    try std.testing.expectEqualStrings("INVALID_PATH", (try riffle.parsePath(a, "/a[01]")).failure.category);
    try std.testing.expectEqualStrings("OUT_OF_RANGE", (try riffle.parsePath(a, "/a[2147483648]")).failure.category);
    const doc = try parseOk(a, "a [\n    = x\n]\nm {\n}\n");
    const elem = try riffle.access.resolveText(a, &doc, "/a[0]");
    try std.testing.expectEqualStrings("x", elem.success.data.string);
    try expectAccessError(a, &doc, "/a[5]", "MISSING");
    try expectAccessError(a, &doc, "/a/key", "WRONG_KIND");
    try expectAccessError(a, &doc, "/m[0]", "WRONG_KIND");
    try std.testing.expect((try riffle.access.findText(a, &doc, "/missing")) == .missing);
    try std.testing.expect(try riffle.access.existsText(a, &doc, "/a[0]"));
}

test "typed interpretation boundaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqual(@as(i64, std.math.minInt(i64)), riffle.access.interpretInt64("-9223372036854775808").success);
    try std.testing.expectEqual(@as(i64, std.math.maxInt(i64)), riffle.access.interpretInt64("9223372036854775807").success);
    try std.testing.expectEqualStrings("OUT_OF_RANGE", riffle.access.interpretInt64("-9223372036854775809").failure.category);
    try std.testing.expectEqualStrings("INVALID_FORMAT", riffle.access.interpretInt64("01").failure.category);
    try std.testing.expectEqual(@as(i64, 2147483647), riffle.access.interpretInt32("2147483647").success);
    try std.testing.expectEqualStrings("OUT_OF_RANGE", riffle.access.interpretInt32("2147483648").failure.category);
    const d1 = try riffle.access.interpretDecimal(a, "1.50");
    try std.testing.expectEqualStrings("15E-1", try riffle.access.formatDecimal(a, d1.success));
    const d0 = try riffle.access.interpretDecimal(a, "-0.0");
    try std.testing.expectEqualStrings("0E0", try riffle.access.formatDecimal(a, d0.success));
    const d2 = try riffle.access.interpretDecimal(a, "1e3");
    try std.testing.expectEqualStrings("1E3", try riffle.access.formatDecimal(a, d2.success));
    try std.testing.expectEqualStrings("OUT_OF_RANGE", (try riffle.access.interpretDecimal(a, "1e2147483649")).failure.category);
    try std.testing.expectEqualStrings("INVALID_FORMAT", (try riffle.access.interpretDecimal(a, "1.")).failure.category);
    try std.testing.expect(riffle.access.interpretBoolean("true").success);
    try std.testing.expect(!riffle.access.interpretBoolean("false").success);
    try std.testing.expectEqualStrings("INVALID_FORMAT", riffle.access.interpretBoolean("True").failure.category);
    const doc = try parseOk(a, "port = 8080\nnull ~\n");
    const null_val = try riffle.access.resolveText(a, &doc, "/null");
    try std.testing.expectEqualStrings("WRONG_KIND", riffle.access.asInt64(null_val.success).failure.category);
    const port = try riffle.access.resolveText(a, &doc, "/port");
    try std.testing.expectEqual(@as(i64, 8080), riffle.access.asInt64(port.success).success);
}

test "pattern engine profile and limits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const compiled = try riffle.pattern.compilePattern(a, "(a+)+b");
    try std.testing.expect(compiled == .success);
    const long = try a.alloc(u8, 20000);
    @memset(long, 'a');
    try std.testing.expect(!(try riffle.pattern.fullmatch(a, &compiled.success, long)));
    const with_b = try std.fmt.allocPrint(a, "{s}b", .{long});
    try std.testing.expect(try riffle.pattern.fullmatch(a, &compiled.success, with_b));
    const upper = try riffle.pattern.compilePattern(a, "\\p{Lu}+");
    try std.testing.expect(upper == .success);
    try std.testing.expect(try riffle.pattern.fullmatch(a, &upper.success, "ABC\xc3\x89"));
    const dot = try riffle.pattern.compilePattern(a, ".");
    try std.testing.expect(dot == .success);
    try std.testing.expect(try riffle.pattern.fullmatch(a, &dot.success, "\xf0\x9f\x98\x80"));
    try std.testing.expect(!(try riffle.pattern.fullmatch(a, &dot.success, "\n")));
    const anchors = try riffle.pattern.compilePattern(a, "^abc$");
    try std.testing.expect(anchors == .success);
    try std.testing.expect(try riffle.pattern.fullmatch(a, &anchors.success, "abc"));
    const bad_patterns = [_][]const u8{ "a{1001}", "a{3,2}", "(a", "a)", "\\d", "(?:a)", "\\p{Cs}", "[z-a]", "a**" };
    for (bad_patterns) |bad| {
        const r = try riffle.pattern.compilePattern(a, bad);
        try std.testing.expect(r == .failure);
    }
    const huge = try riffle.pattern.compilePattern(a, "((((((((((((((((((((a{1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}){1000}");
    try std.testing.expect(huge == .failure);
    var deep_ok: std.ArrayList(u8) = .empty;
    var j: usize = 0;
    while (j < 100) : (j += 1) try deep_ok.append(a, '(');
    try deep_ok.append(a, 'a');
    j = 0;
    while (j < 100) : (j += 1) try deep_ok.append(a, ')');
    try std.testing.expect((try riffle.pattern.compilePattern(a, deep_ok.items)) == .success);
    var too_deep: std.ArrayList(u8) = .empty;
    j = 0;
    while (j < 101) : (j += 1) try too_deep.append(a, '(');
    try too_deep.append(a, 'a');
    j = 0;
    while (j < 101) : (j += 1) try too_deep.append(a, ')');
    try std.testing.expect((try riffle.pattern.compilePattern(a, too_deep.items)) == .failure);
}

const SERVICE_SCHEMA =
    \\riffleSchema = 0.1.0
    \\root {
    \\    type = map
    \\    keys {
    \\        name {
    \\            type = string
    \\            minLength = 1
    \\            notBlank = true
    \\        }
    \\        port {
    \\            type = integer
    \\            min = 1
    \\            max = 65535
    \\        }
    \\        label {
    \\            type = string
    \\            optional = true
    \\            default = service
    \\        }
    \\    }
    \\}
    \\
;

test "schema load, validate, defaults and metadata self-validation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const loaded = try riffle.schema.loadSchema(a, SERVICE_SCHEMA, .{});
    try std.testing.expect(loaded == .success);
    const schema = loaded.success;
    const doc = try parseOk(a, "name = gateway\nport = 8080\n");
    const problems = try riffle.schema.validate(a, &schema, &doc);
    try std.testing.expectEqual(@as(usize, 0), problems.len);
    try std.testing.expect(model.mapGet(&doc.data.map, "label") == null);
    const filled_res = try riffle.schema.applyDefaults(a, &schema, &doc, .{});
    try std.testing.expect(filled_res == .success);
    try std.testing.expectEqualStrings("name = gateway\nport = 8080\nlabel = service\n", try writeOk(a, &filled_res.success));
    try std.testing.expect(model.mapGet(&doc.data.map, "label") == null);
    const bad_doc = try parseOk(a, "name = \"   \"\nport = 70000\n");
    const bad_problems = try riffle.schema.validate(a, &schema, &bad_doc);
    try std.testing.expect(bad_problems.len >= 2);
    try std.testing.expectEqualStrings("BLANK", bad_problems[0].category);
    try std.testing.expectEqualStrings("/name", bad_problems[0].path);
    const meta_loaded = try riffle.schema.loadSchema(a, riffle.META_SCHEMA_TEXT, .{});
    try std.testing.expect(meta_loaded == .success);
    const meta_doc = try parseOk(a, riffle.META_SCHEMA_TEXT);
    const meta_problems = try riffle.schema.validate(a, &meta_loaded.success, &meta_doc);
    try std.testing.expectEqual(@as(usize, 0), meta_problems.len);
}

test "schema errors and secrecy" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wrong = try riffle.schema.loadSchema(a, "riffleSchema = 0.2.0\nroot {\n type = map\n}\n", .{});
    try std.testing.expect(wrong == .schema_error);
    try std.testing.expectEqualStrings("UNSUPPORTED_VERSION", wrong.schema_error[0].category);
    const loaded = try riffle.schema.loadSchema(a, SERVICE_SCHEMA, .{});
    const secret = "s3cr3t-value";
    const text = try std.fmt.allocPrint(a, "name = {s}\nport = {s}\nunknown{s} = x\n", .{ secret, secret, secret });
    const doc = try parseOk(a, text);
    const problems = try riffle.schema.validate(a, &loaded.success, &doc);
    for (problems) |p| {
        try std.testing.expect(std.mem.indexOf(u8, p.reason, secret) == null);
        try std.testing.expect(std.mem.indexOf(u8, p.category, secret) == null);
    }
    const bad_default = try std.fmt.allocPrint(a, "riffleSchema = 0.1.0\nroot {{\n    type = map\n    keys {{\n        port {{\n            type = integer\n            optional = true\n            default = {s}\n        }}\n    }}\n}}\n", .{secret});
    const err = try riffle.schema.loadSchema(a, bad_default, .{});
    try std.testing.expect(err == .schema_error);
    try std.testing.expectEqualStrings("INVALID_DEFAULT", err.schema_error[0].category);
    try std.testing.expect(std.mem.indexOf(u8, err.schema_error[0].reason, secret) == null);
}

test "deep built tree validation and defaults" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\riffleSchema = 0.1.0
        \\root {
        \\    type = map
        \\    keys {
        \\        name {
        \\            type = string
        \\        }
        \\        children {
        \\            type = array
        \\            optional = true
        \\            items {
        \\                type = ref
        \\                definition = node
        \\            }
        \\        }
        \\    }
        \\}
        \\definitions {
        \\    node {
        \\        type = map
        \\        keys {
        \\            name {
        \\                type = string
        \\            }
        \\            tag {
        \\                type = string
        \\                optional = true
        \\                default = leaf
        \\            }
        \\            children {
        \\                type = array
        \\                optional = true
        \\                items {
        \\                    type = ref
        \\                    definition = node
        \\                }
        \\            }
        \\        }
        \\    }
        \\}
        \\
    ;
    const loaded = try riffle.schema.loadSchema(a, text, .{});
    try std.testing.expect(loaded == .success);
    var deep = blo: {
        var m: model.Map = .{};
        try m.entries.append(a, .{ .key = "name", .value = model.Value.str("n", null, null) });
        try m.entries.append(a, .{ .key = "children", .value = model.Value.emptyArray(null, null) });
        break :blo model.Value{ .data = .{ .map = m } };
    };
    var i: usize = 0;
    while (i < 5000) : (i += 1) {
        var m: model.Map = .{};
        try m.entries.append(a, .{ .key = "name", .value = model.Value.str("n", null, null) });
        var arr: std.ArrayList(model.Value) = .empty;
        try arr.append(a, deep);
        try m.entries.append(a, .{ .key = "children", .value = .{ .data = .{ .array = arr } } });
        deep = .{ .data = .{ .map = m } };
    }
    const problems = try riffle.schema.validate(a, &loaded.success, &deep);
    try std.testing.expectEqual(@as(usize, 0), problems.len);
    const applied = try riffle.schema.applyDefaults(a, &loaded.success, &deep, .{});
    try std.testing.expect(applied == .write_error);
}

test "stream validation, defaults and misconfiguration" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const loaded = try riffle.schema.loadSchema(a, SERVICE_SCHEMA, .{});
    const schema = loaded.success;
    const parsed = try riffle.parse(a, "name = a\nport = 1\n---\nname = b\n", .{});
    const docs = parsed.success;
    const result = try riffle.schema.validateDocuments(a, docs, .{ .uniform = &schema });
    try std.testing.expect(result == .success);
    try std.testing.expectEqual(@as(usize, 1), result.success.len);
    try std.testing.expectEqual(@as(usize, 1), result.success[0].document);
    try std.testing.expectEqualStrings("MISSING", result.success[0].problem.category);
    const empty_list = [_]*const riffle.Schema{};
    const mis1 = try riffle.schema.validateDocuments(a, docs, .{ .list = &empty_list });
    try std.testing.expect(mis1 == .configuration);
    const one_list = [_]*const riffle.Schema{&schema};
    const mis2 = try riffle.schema.validateDocuments(a, docs, .{ .list = &one_list });
    try std.testing.expect(mis2 == .configuration);
    const good = (try riffle.parse(a, "name = a\nport = 1\n---\nname = b\nport = 2\n", .{})).success;
    const filled = try riffle.schema.applyDefaultsDocuments(a, good, .{ .uniform = &schema }, .{});
    try std.testing.expect(filled == .success);
    try std.testing.expectEqualStrings("---\nname = a\nport = 1\nlabel = service\n---\nname = b\nport = 2\nlabel = service\n", (try riffle.write(a, filled.success, .{})).success);
}

test "runner manifest validation helpers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ctx = run_conformance.Ctx{ .allocator = a };
    const manifest = try json.decode(a, "{\"schemaVersion\":1,\"cases\":[]}");
    try run_conformance.checkManifest(&ctx, manifest);
    const manifest_bad = try json.decode(a, "{\"schemaVersion\":1,\"cases\":[],\"extraTopLevel\":1}");
    try std.testing.expectError(error.ManifestError, run_conformance.checkManifest(&ctx, manifest_bad));
    const bad_case = try json.decode(a, "{\"id\":\"x\",\"expectation\":\"valid\"}");
    try std.testing.expectError(error.ManifestError, run_conformance.checkCaseFields(&ctx, bad_case));
    const bogus_case = try json.decode(a, "{\"id\":\"x\",\"expectation\":\"bogus\"}");
    try std.testing.expectError(error.ManifestError, run_conformance.checkCaseFields(&ctx, bogus_case));
}

test "reference quick example" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const doc = try parseOk(a, "port = 8080\nnullable ~\n");
    try std.testing.expectEqual(@as(i64, 8080), riffle.access.asInt64((try riffle.access.resolveText(a, &doc, "/port")).success).success);
    try std.testing.expect(riffle.access.isNullValue((try riffle.access.resolveText(a, &doc, "/nullable")).success));
    try std.testing.expectEqualStrings("port = 8080\nnullable ~\n", try writeOk(a, &doc));
}
