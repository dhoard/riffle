// Paths (LANGUAGE_SPEC.md §10.1), interpretations (§13), and access errors (§13.3).

import assert from "node:assert/strict";
import { test } from "node:test";
import {
    MAX_PATH_INDEX,
    RiffleAccessError,
    RiffleArray,
    RiffleDecimal,
    RiffleMap,
    RiffleNull,
    RifflePath,
    RiffleString,
    interpretBoolean,
    interpretDecimal,
    interpretInt32,
    interpretInt64,
    isValidKey,
    parseOne,
} from "../../src/index.js";

function category(fn: () => unknown): string {
    try {
        fn();
    } catch (error) {
        assert.ok(error instanceof RiffleAccessError, `expected RiffleAccessError, got ${String(error)}`);
        return error.category;
    }
    return "OK";
}

test("§10.1 path table parses and renders canonically", () => {
    const table: [string, (string | number)[]][] = [
        ["/", []],
        ["/server/host", ["server", "host"]],
        ["/servers", ["servers"]],
        ["/servers[0]", ["servers", 0]],
        ["/servers[0]/host", ["servers", 0, "host"]],
        ["/matrix[0][1]", ["matrix", 0, 1]],
        ["/schema.version", ["schema.version"]],
        ["/settings/0", ["settings", "0"]],
        ["/settings[0]", ["settings", 0]],
        ["/a..b", ["a..b"]],
        ["/_x-1.y", ["_x-1.y"]],
        ["/a[2147483647]", ["a", 2147483647]],
    ];
    for (const [text, segments] of table) {
        const path = RifflePath.parse(text);
        assert.deepEqual(
            path.segments.map((seg) => ("key" in seg ? seg.key : seg.index)),
            segments,
            text,
        );
        assert.equal(path.toString(), text);
        assert.ok(RifflePath.of(path.segments).equals(path));
    }
    assert.equal(MAX_PATH_INDEX, 2147483647);
});

test("path faults: syntax before range, leftmost fault decides", () => {
    const table: [string, string][] = [
        ["", "INVALID_PATH"],
        ["a", "INVALID_PATH"],
        ["//", "INVALID_PATH"],
        ["/a/", "INVALID_PATH"],
        ["/a//b", "INVALID_PATH"],
        ["/.a", "INVALID_PATH"],
        ["/-a", "INVALID_PATH"],
        ["/.", "INVALID_PATH"],
        ["/..", "INVALID_PATH"],
        ["/a b", "INVALID_PATH"],
        ["/é", "INVALID_PATH"],
        ["/server%20host", "INVALID_PATH"],
        ["/server/host?x=1", "INVALID_PATH"],
        ["/server/host#top", "INVALID_PATH"],
        ["/servers/*", "INVALID_PATH"],
        ['/"a"', "INVALID_PATH"],
        ["/[0]", "INVALID_PATH"],
        ["/a[-1]", "INVALID_PATH"],
        ["/a[+1]", "INVALID_PATH"],
        ["/a[01]", "INVALID_PATH"],
        ["/a[1.0]", "INVALID_PATH"],
        ["/a[ 0 ]", "INVALID_PATH"],
        ["/a[]", "INVALID_PATH"],
        ["/a[0", "INVALID_PATH"],
        ["/a[0]x", "INVALID_PATH"],
        ["/a]", "INVALID_PATH"],
        ["/a[2147483648]", "OUT_OF_RANGE"],
        ["/a[99999999999999999999999999]", "OUT_OF_RANGE"],
        ["/a[2147483648]/b[01]", "OUT_OF_RANGE"],
        ["/a[01]/b[2147483648]", "INVALID_PATH"],
        ["/a[0999999999999]", "INVALID_PATH"],
        ["/a[99999999999", "INVALID_PATH"],
        [" /a", "INVALID_PATH"],
        ["/a ", "INVALID_PATH"],
    ];
    for (const [text, expected] of table) {
        assert.equal(category(() => RifflePath.parse(text)), expected, JSON.stringify(text));
    }
    assert.equal(category(() => RifflePath.parse(1 as unknown as string)), "INVALID_PATH");
    assert.equal(category(() => RifflePath.of([{ index: -1 }])), "INVALID_PATH");
    assert.equal(category(() => RifflePath.of([{ index: 1.5 }])), "INVALID_PATH");
    assert.equal(category(() => RifflePath.of([{ index: 2147483648 }])), "OUT_OF_RANGE");
    // The whole path is validated before any value is read.
    const doc = parseOne("a = 1");
    assert.equal(category(() => doc.get("/missing/b[01]")), "INVALID_PATH");
    assert.equal(category(() => doc.get("/missing[2147483648]")), "OUT_OF_RANGE");
});

test("diagnostic-only path rendering of keys no document can hold", () => {
    assert.equal(RifflePath.ROOT.child("display name").toString(), '/"display name"');
    assert.equal(RifflePath.ROOT.child("a/b").toString(), '/"a/b"');
    assert.equal(RifflePath.ROOT.child("a[b]").toString(), '/"a[b]"');
    assert.equal(RifflePath.ROOT.child('say "hi"').toString(), '/"say \\"hi\\""');
    assert.equal(RifflePath.ROOT.child("x﻿").toString(), '/"x\\uFEFF"');
    assert.equal(RifflePath.ROOT.child("back\\slash").toString(), '/"back\\\\slash"');
    assert.equal(RifflePath.ROOT.child("").toString(), '/""');
    assert.equal(RifflePath.ROOT.index(0).toString(), "/[0]");
    assert.equal(RifflePath.ROOT.index(0).index(2).child("k").toString(), "/[0][2]/k");
    assert.equal(RifflePath.ROOT.child("a").concat(RifflePath.parse("/b[1]")).toString(), "/a/b[1]");
    assert.equal(RifflePath.ROOT.concat(RifflePath.ROOT), RifflePath.ROOT);
    assert.equal(category(() => RifflePath.parse('/"display name"')), "INVALID_PATH");
    assert.equal(RifflePath.ROOT.child("a").equals(RifflePath.ROOT.index(0)), false);
    assert.equal(RifflePath.ROOT.index(1).equals(RifflePath.ROOT.index(2)), false);
    assert.equal(RifflePath.ROOT.child("a").equals(RifflePath.ROOT), false);
    // Direct map access with an arbitrary key reports a diagnostic-only path.
    const doc = parseOne("a = 1");
    try {
        doc.require("display name");
        assert.fail("expected MISSING");
    } catch (error) {
        assert.ok(error instanceof RiffleAccessError);
        assert.equal(error.category, "MISSING");
        assert.equal(error.path?.toString(), '/"display name"');
    }
    assert.equal(doc.require("a").asString(), "1");
    for (const key of ["a", "A9", "_", "0", "a.b-c", "a..b"]) {
        assert.ok(isValidKey(key), key);
    }
    for (const key of ["", ".a", "-a", "a b", "a/b", "é", "a\u0000"]) {
        assert.ok(!isValidKey(key), key);
    }
});

test("resolution: wrong segment kinds, null obstruction, missing, and paths", () => {
    const doc = parseOne("servers [\n    {\n        host = a\n    }\n]\nnone ~\nsettings {\n    0 = zero\n}\ntext = x");
    assert.equal(doc.get("/servers[0]/host").asString(), "a");
    assert.equal(doc.get("/settings/0").asString(), "zero");
    assert.equal(category(() => doc.get("/servers/0")), "WRONG_KIND");
    assert.equal(category(() => doc.get("/settings[0]")), "WRONG_KIND");
    assert.equal(category(() => doc.get("/text[0]")), "WRONG_KIND");
    assert.equal(category(() => doc.get("/text/x")), "WRONG_KIND");
    assert.equal(category(() => doc.get("/none/x")), "WRONG_KIND");
    assert.equal(category(() => doc.get("/none[0]")), "WRONG_KIND");
    assert.equal(category(() => doc.get("/servers[1]")), "MISSING");
    assert.equal(category(() => doc.get("/absent")), "MISSING");
    assert.equal(category(() => doc.get("/servers[0]/port")), "MISSING");
    // find and exists suppress only MISSING.
    assert.equal(doc.find("/absent"), undefined);
    assert.equal(doc.exists("/absent"), false);
    assert.equal(doc.exists("/none"), true);
    assert.ok(doc.find("/none")!.isNull());
    assert.equal(category(() => doc.find("/servers/0")), "WRONG_KIND");
    assert.equal(category(() => doc.exists("/a[01]")), "INVALID_PATH");
    assert.equal(doc.get("/"), doc);
    assert.equal(doc.get(RifflePath.parse("/text")).asString(), "x");
    // Errors report the parsed path and location, also when read through a subtree.
    const server = doc.get("/servers[0]");
    try {
        server.get("/port");
        assert.fail("expected MISSING");
    } catch (error) {
        assert.ok(error instanceof RiffleAccessError);
        assert.equal(error.path?.toString(), "/servers[0]/port");
        assert.equal(error.location?.line, 2);
    }
    try {
        doc.get("/none/x");
    } catch (error) {
        assert.ok(error instanceof RiffleAccessError);
        assert.equal(error.path?.toString(), "/none");
        assert.equal(error.location?.line, 6);
    }
    // A value built in code reports paths relative to the value read, and no location.
    const built = new RiffleMap([["m", new RiffleMap([["k", new RiffleString("v")]])]]);
    try {
        built.get("/m/z");
    } catch (error) {
        assert.ok(error instanceof RiffleAccessError);
        assert.equal(error.path?.toString(), "/m/z");
        assert.equal(error.location, undefined);
    }
});

test("typed accessors and explicit null", () => {
    const doc = parseOne("n ~\ns = text\nm {\n}\na [\n]\nempty =\nliteralNull = null");
    assert.ok(doc.get("/n").asNull() instanceof RiffleNull);
    assert.equal(doc.get("/n").isNull(), true);
    assert.equal(doc.get("/literalNull").isNull(), false);
    assert.equal(doc.get("/empty").asString(), "");
    for (const as of ["asString", "asMap", "asArray", "asInt32", "asInt64", "asDecimal", "asBoolean"] as const) {
        assert.equal(category(() => doc.get("/n")[as]()), "WRONG_KIND", as);
    }
    assert.equal(category(() => doc.get("/s").asNull()), "WRONG_KIND");
    assert.equal(category(() => doc.get("/s").asMap()), "WRONG_KIND");
    assert.equal(category(() => doc.get("/s").asArray()), "WRONG_KIND");
    assert.equal(category(() => doc.get("/m").asString()), "WRONG_KIND");
    assert.equal(category(() => doc.get("/m").asInt64()), "WRONG_KIND");
    assert.equal(category(() => doc.get("/a").asMap()), "WRONG_KIND");
    assert.ok(doc.get("/m").asMap() instanceof RiffleMap);
    assert.ok(doc.get("/a").asArray() instanceof RiffleArray);
    assert.equal(category(() => doc.get("/s").asInt64()), "INVALID_FORMAT");
    assert.equal(category(() => doc.get("/literalNull").asBoolean()), "INVALID_FORMAT");
    try {
        doc.get("/s").asInt32();
    } catch (error) {
        assert.ok(error instanceof RiffleAccessError);
        assert.equal(error.path?.toString(), "/s");
        assert.deepEqual(error.location, { line: 2, column: 5 });
        assert.ok(!error.message.includes("text"), "an access message never holds the value");
    }
    // The same interpretation whatever the spelling.
    const spelled = parseOne('a = 8080\nb = "8080"\nc < EOF\n    8080\n    EOF\nd = ""8080""');
    assert.equal(spelled.get("/a").asInt64(), 8080n);
    assert.equal(spelled.get("/b").asInt64(), 8080n);
    assert.equal(spelled.get("/c").asInt64(), 8080n);
    assert.equal(category(() => spelled.get("/d").asInt64()), "INVALID_FORMAT");
});

test("integer bounds and formats (§13.1)", () => {
    assert.equal(interpretInt64("9223372036854775807"), 9223372036854775807n);
    assert.equal(interpretInt64("-9223372036854775808"), -9223372036854775808n);
    assert.equal(interpretInt64("-0"), 0n);
    assert.equal(interpretInt32("2147483647"), 2147483647);
    assert.equal(interpretInt32("-2147483648"), -2147483648);
    assert.ok(Object.is(interpretInt32("-0"), 0));
    assert.equal(category(() => interpretInt64("9223372036854775808")), "OUT_OF_RANGE");
    assert.equal(category(() => interpretInt64("-9223372036854775809")), "OUT_OF_RANGE");
    assert.equal(category(() => interpretInt64("1" + "0".repeat(400))), "OUT_OF_RANGE");
    assert.equal(category(() => interpretInt32("2147483648")), "OUT_OF_RANGE");
    assert.equal(category(() => interpretInt32("-2147483649")), "OUT_OF_RANGE");
    for (const bad of ["", "-", "+5", "01", "-01", "1_000", "0x10", "1.0", "1e3", " 1", "1 ", "١", "Infinity", "NaN", "--1", "1-"]) {
        assert.equal(category(() => interpretInt64(bad)), "INVALID_FORMAT", JSON.stringify(bad));
        assert.equal(category(() => interpretInt32(bad)), "INVALID_FORMAT", JSON.stringify(bad));
    }
    assert.equal(interpretBoolean("true"), true);
    assert.equal(interpretBoolean("false"), false);
    for (const bad of ["True", "FALSE", "yes", "1", "", " true", "true "]) {
        assert.equal(category(() => interpretBoolean(bad)), "INVALID_FORMAT", bad);
    }
});

test("decimal normal form, range, comparison, and rejections (§13.2)", () => {
    const table: [string, string][] = [
        ["0", "0E0"],
        ["-0", "0E0"],
        ["0.000", "0E0"],
        ["-0.0e-99999999999", "0E0"],
        ["1", "1E0"],
        ["1.0", "1E0"],
        ["1.00", "1E0"],
        ["1.50", "15E-1"],
        ["8080", "808E1"],
        ["1e3", "1E3"],
        ["1E+3", "1E3"],
        ["-12.340e-2", "-1234E-4"],
        ["0.001", "1E-3"],
        ["100", "1E2"],
        ["12", "12E0"],
        ["1e2147483648", "1E2147483648"],
        ["1e-2147483647", "1E-2147483647"],
        ["10e2147483647", "1E2147483648"],
        ["0.1e-2147483646", "1E-2147483647"],
        ["123456789012345678901234567890.5", "1234567890123456789012345678905E-1"],
    ];
    for (const [text, normal] of table) {
        assert.equal(interpretDecimal(text).toString(), normal, text);
        assert.equal(RiffleDecimal.parse(text).toString(), normal);
    }
    assert.equal(category(() => interpretDecimal("1e2147483649")), "OUT_OF_RANGE");
    assert.equal(category(() => interpretDecimal("1e-2147483648")), "OUT_OF_RANGE");
    assert.equal(category(() => interpretDecimal("100e2147483647")), "OUT_OF_RANGE");
    for (const bad of ["", ".5", "1.", "+1", "01", "1e", "1e+", "1.5.5", "1,5", "NaN", "-Infinity", "1_0", " 1", "1 ", "0x1", "1d", "--1"]) {
        assert.equal(category(() => interpretDecimal(bad)), "INVALID_FORMAT", JSON.stringify(bad));
    }
    const d = (text: string): RiffleDecimal => interpretDecimal(text);
    assert.ok(d("1").equals(d("1.000")));
    assert.ok(d("-0").equals(d("0")));
    assert.equal(d("0").negative, false);
    assert.ok(d("0").isZero());
    assert.equal(d("1").compare(d("2")) < 0, true);
    assert.equal(d("-1").compare(d("-2")) > 0, true);
    assert.equal(d("-1").compare(d("1")) < 0, true);
    assert.equal(d("0").compare(d("-1")) > 0, true);
    assert.equal(d("0").compare(d("1e-9")) < 0, true);
    assert.equal(d("1.5").compare(d("1.49999")) > 0, true);
    assert.equal(d("10").compare(d("9.99")) > 0, true);
    assert.equal(d("123").compare(d("1.23e2")), 0);
    assert.equal(d("1e10").compare(d("999999999")) > 0, true);
    assert.equal(d("12").compare(d("1.2")) > 0, true);
    assert.equal(d("12").compare(d("123e-1")) < 0, true);
    assert.equal(RiffleDecimal.ZERO.toString(), "0E0");
    assert.equal(parseOne("x = 1.50").get("/x").asDecimal().toString(), "15E-1");
});
