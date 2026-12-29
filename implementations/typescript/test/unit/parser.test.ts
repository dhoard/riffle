// Parser behavior from LANGUAGE_SPEC.md §§2–10 and §15, derived from the specification tables.

import assert from "node:assert/strict";
import { test } from "node:test";
import {
    MAX_DEPTH,
    RiffleConfigurationError,
    RiffleDocumentCountError,
    RiffleMap,
    RiffleNull,
    RiffleParseError,
    RiffleString,
    parse,
    parseOne,
    writeOne,
} from "../../src/index.js";
import { bytes, rejects, roundTrip } from "./helpers.js";

const BAD_UTF8 = [0xc3, 0x28];

test("§15.2 invalid and contrast table", () => {
    const valid = [
        "x = 1 y : 2",
        "x = prefix { x = y }",
        'x = "{}"',
        'x = "unterminated',
        'x = a\tb',
        "x {\n}",
        "x [\n]",
        "x = =<< EOF",
        "x = < EOF",
        "x = << EOF",
        "x < EOF\n    =< OLD\n    EOF",
        "a = 1\n---\nb = 2",
        "---\na = 1",
        "a = 1\n---",
        "x < EOF\n---\nEOF\n---\ny = 1",
    ];
    for (const input of valid) {
        if (!input.includes("---")) {
            roundTrip(input);
        }
        assert.doesNotThrow(() => parse(input), input);
    }
    const table: [string, string, number][] = [
        ["x {} y = 2", "TRAILING_TOKENS", 1],
        ["x {} # comment", "TRAILING_TOKENS", 1],
        ['x "a" # comment', "MISSING_ENTRY_DELIMITER", 1],
        ["x ~ # note", "TRAILING_TOKENS", 1],
        ["x ~x", "TRAILING_TOKENS", 1],
        ["x ~~", "TRAILING_TOKENS", 1],
        ["x =foo", "INVALID_VALUE", 1],
        ["x =+", "INVALID_VALUE", 1],
        ["x ==", "INVALID_VALUE", 1],
        ['x ="text"', "INVALID_VALUE", 1],
        ["x =}", "INVALID_VALUE", 1],
        ["x =]", "INVALID_VALUE", 1],
        ["x =~", "INVALID_VALUE", 1],
        ["x ={\n}", "INVALID_VALUE", 1],
        ["x =[\n]", "INVALID_VALUE", 1],
        ["x =< EOF\n    a\n    EOF", "INVALID_VALUE", 1],
        ["x [\n    =~\n]", "INVALID_VALUE", 2],
        ["x [\n    foo\n]", "INVALID_VALUE", 2],
        ["x [\n    - foo\n]", "INVALID_VALUE", 2],
        ["x [\n    name = value\n]", "INVALID_VALUE", 2],
        ["x { a = b }", "TRAILING_TOKENS", 1],
        ["x [ = a ]", "TRAILING_TOKENS", 1],
        ["x { }", "TRAILING_TOKENS", 1],
        ["x [ ]", "TRAILING_TOKENS", 1],
        ["x {} extra", "TRAILING_TOKENS", 1],
        ["x []x", "TRAILING_TOKENS", 1],
        ["x [\n    {}\n]", "TRAILING_TOKENS", 2],
        ["x <", "INVALID_VALUE", 1],
        ["x < 1EOF", "INVALID_VALUE", 1],
        ['x < "EOF"', "INVALID_VALUE", 1],
        ["x < A-B", "INVALID_VALUE", 1],
        ["x < -EOF", "INVALID_VALUE", 1],
        ["x <EOF\n    a\n    EOF", "INVALID_VALUE", 1],
        ["x << EOF\n    body\n    EOF", "INVALID_VALUE", 1],
        ["x < EOF extra", "TRAILING_TOKENS", 1],
        ["x < EOF # note", "TRAILING_TOKENS", 1],
        ["x < EOF\n  text", "UNTERMINATED_STRING", 1],
        ["x < EOF\ntext\n  EOF", "INVALID_INDENTATION", 2],
        ["x < EOF\n  a\n  EOF\u00a0", "UNTERMINATED_STRING", 1],
        ["x < EOF\n    EOF\n    more\n    EOF", "MISSING_ENTRY_DELIMITER", 3],
        ["x : value", "MISSING_ENTRY_DELIMITER", 1],
        ["x : {", "INVALID_KEY", 1],
        ["x : [", "INVALID_KEY", 1],
        ["x : {}", "INVALID_KEY", 1],
        ["x : []", "INVALID_KEY", 1],
        ["x{", "MISSING_ENTRY_DELIMITER", 1],
        ["x[", "MISSING_ENTRY_DELIMITER", 1],
        ["x~", "MISSING_ENTRY_DELIMITER", 1],
        ["x< EOF", "MISSING_ENTRY_DELIMITER", 1],
        ['x"a"', "MISSING_ENTRY_DELIMITER", 1],
        ["x : value = y", "INVALID_KEY", 1],
        ["x [\n  = 1\n}", "MISMATCHED_CLOSER", 3],
        ["}", "UNEXPECTED_CLOSER", 1],
        ["} x", "UNEXPECTED_CLOSER", 1],
        ["x [\n  } x\n]", "MISMATCHED_CLOSER", 2],
        ["x [\n  ] x\n]", "TRAILING_TOKENS", 2],
        ["x {\n  y [\n", "UNCLOSED_COLLECTION", 2],
        ["x {", "UNCLOSED_COLLECTION", 1],
        ["x = a\nx = b", "DUPLICATE_KEY", 2],
        ["x = first\nx {", "DUPLICATE_KEY", 2],
        ["x = first\nx{", "DUPLICATE_KEY", 2],
        ['x = first\nx "abc', "MISSING_ENTRY_DELIMITER", 2],
        ["x = first\nx < EOF", "DUPLICATE_KEY", 2],
        ["@int 1 = a", "INVALID_KEY", 1],
        ["foo bar", "MISSING_ENTRY_DELIMITER", 1],
        ["k", "MISSING_ENTRY_DELIMITER", 1],
        ["k value", "MISSING_ENTRY_DELIMITER", 1],
        ['k """', "MISSING_ENTRY_DELIMITER", 1],
        ['k"x" = y', "INVALID_KEY", 1],
        ["key= value", "MISSING_ENTRY_DELIMITER", 1],
        ["key=~", "MISSING_ENTRY_DELIMITER", 1],
        ['"key" = value', "INVALID_KEY", 1],
        ['"key"= value', "INVALID_KEY", 1],
        ['"" = a', "INVALID_KEY", 1],
        ['".hidden" = a', "INVALID_KEY", 1],
        ['bad key "x" = {y}', "INVALID_KEY", 1],
        ["a b = c", "INVALID_KEY", 1],
        ["a b {", "INVALID_KEY", 1],
        ["= text", "INVALID_KEY", 1],
        ['"text"', "MISSING_ENTRY_DELIMITER", 1],
        ["~", "INVALID_KEY", 1],
        ["{", "INVALID_KEY", 1],
        ["[", "INVALID_KEY", 1],
        ["< EOF", "INVALID_KEY", 1],
        ['a.b = x\n"a.b" = y', "INVALID_KEY", 2],
        ['x "abc', "MISSING_ENTRY_DELIMITER", 1],
        ['x "abc\\"', "MISSING_ENTRY_DELIMITER", 1],
        ['x "He said "hi""', "MISSING_ENTRY_DELIMITER", 1],
        ['x "a" "b"', "MISSING_ENTRY_DELIMITER", 1],
        ['x "a",', "MISSING_ENTRY_DELIMITER", 1],
        ['x "bad\\q"', "MISSING_ENTRY_DELIMITER", 1],
        ['x "\\w+"', "MISSING_ENTRY_DELIMITER", 1],
        ['x "\\u0000"', "MISSING_ENTRY_DELIMITER", 1],
        ["x {\n y = z", "UNCLOSED_COLLECTION", 1],
        ["/#\n x = y", "UNCLOSED_COMMENT", 1],
        ["/#\n/#\n#/", "UNCLOSED_COMMENT", 1],
        ["x = a\u0001b", "INVALID_CHARACTER", 1],
        ['x "a\\q" junk', "MISSING_ENTRY_DELIMITER", 1],
        ['x [\n    "hello"\n]', "INVALID_VALUE", 2],
        ["x = a\nx =@bad", "DUPLICATE_KEY", 2],
        ["# a\ufeffb", "INVALID_CHARACTER", 1],
        ["m {\n    ---\n}", "UNEXPECTED_SEPARATOR", 2],
        ["--- # note\na = 1", "MISSING_ENTRY_DELIMITER", 1],
        ["---\n\ufeffa = 1", "INVALID_CHARACTER", 2],
        ["// comment", "MISSING_ENTRY_DELIMITER", 1],
        ["/* comment */", "MISSING_ENTRY_DELIMITER", 1],
    ];
    for (const [input, category, line] of table) {
        rejects(input, category, line);
    }
    rejects(bytes("}\n", BAD_UTF8), "INVALID_UTF8", 2);
    rejects(bytes("a = x\ufeff\nb = ", BAD_UTF8), "INVALID_UTF8", 2);
});

test("§9.2.1 key and entry delimiter table", () => {
    const table: [string, string | undefined][] = [
        ["k", "MISSING_ENTRY_DELIMITER"],
        ["k value", "MISSING_ENTRY_DELIMITER"],
        ["k : value", "MISSING_ENTRY_DELIMITER"],
        ["k : value = x", "INVALID_KEY"],
        ["k : {", "INVALID_KEY"],
        ["bad key {", "INVALID_KEY"],
        ['"k" = value', "INVALID_KEY"],
        ['k"x" = y', "INVALID_KEY"],
        ['k """', "MISSING_ENTRY_DELIMITER"],
        ["a b = c", "INVALID_KEY"],
        ["k= value", "MISSING_ENTRY_DELIMITER"],
        ['k"text"', "MISSING_ENTRY_DELIMITER"],
        ["k =", undefined],
        ["k = text", undefined],
        ["k = {", undefined],
        ["k = ~", undefined],
        ['k = "x', undefined],
        ["k = [a-z]+", undefined],
        ["k =text", "INVALID_VALUE"],
        ["k =}", "INVALID_VALUE"],
        ["k =<< EOF", "INVALID_VALUE"],
        ['k ="x"', "INVALID_VALUE"],
        ["k ~", undefined],
        ["k ~ extra", "TRAILING_TOKENS"],
        ['k "x"', "MISSING_ENTRY_DELIMITER"],
        ['k "abc', "MISSING_ENTRY_DELIMITER"],
        ['k "abc\\"', "MISSING_ENTRY_DELIMITER"],
        ['k "\\q"', "MISSING_ENTRY_DELIMITER"],
        ['k "\\q" extra', "MISSING_ENTRY_DELIMITER"],
        ['k "a" x', "MISSING_ENTRY_DELIMITER"],
        ["k {}", "TRAILING_TOKENS"],
        ["k [ ]", "TRAILING_TOKENS"],
        ["k { x = y }", "TRAILING_TOKENS"],
        ["k [ = x ]", "TRAILING_TOKENS"],
        ["k <", "INVALID_VALUE"],
        ["k <EOF", "INVALID_VALUE"],
        ["k << EOF", "INVALID_VALUE"],
        ["k < 1EOF", "INVALID_VALUE"],
        ["k < EOF extra", "TRAILING_TOKENS"],
        ["k = ", undefined],
        ["k {", "UNCLOSED_COLLECTION"],
        ["k < EOF", "UNTERMINATED_STRING"],
        ["k\t=\tvalue", undefined],
        ["k\u0001 = v", "INVALID_KEY"],
    ];
    for (const [line, category] of table) {
        if (category === undefined) {
            assert.doesNotThrow(() => parse(line), line);
        } else {
            rejects(line, category, 1);
        }
    }
});

test("§15.1 valid cases have the stated meanings", () => {
    const text = [
        "# blank string and literal strings",
        "empty =",
        "stringTrue = true",
        "stringNull = null",
        "stringTilde = ~",
        "port = 8080",
        'escapedPort = "8080"',
        'quotedPort = ""8080""',
        "literalAt = @scope/name",
        "dotted.key = a=b",
        "url = https://example.org/a#fragment",
        "note = prod # primary",
        "nullable ~",
        "emptyMap {",
        "}",
        "emptyArray [",
        "]",
        "complex {",
        "    items [",
        "        = text",
        "        = 9000000000",
        "        = 1.25",
        "        ~",
        "        {",
        "            enabled = false",
        "        }",
        "        [",
        "            = nested",
        "        ]",
        "    ]",
        "}",
        "query < EOF",
        "    SELECT *",
        "      FROM users",
        "    EOF",
        "/#",
        "disabled = 1",
        "#/",
    ].join("\n");
    const doc = roundTrip(text);
    assert.equal(doc.get("/stringTrue").asBoolean(), true);
    assert.equal(doc.get("/stringNull").asString(), "null");
    assert.equal(doc.get("/stringTilde").asString(), "~");
    assert.ok(doc.get("/nullable").isNull());
    assert.ok(doc.get("/nullable") instanceof RiffleNull);
    assert.equal(doc.get("/empty").asString(), "");
    assert.ok(doc.get("/port").equals(doc.get("/escapedPort")));
    assert.equal(doc.get("/port").asInt64(), 8080n);
    assert.equal(doc.get("/escapedPort").asInt32(), 8080);
    assert.equal(doc.get("/quotedPort").asString(), '"8080"');
    assert.equal(doc.get("/literalAt").asString(), "@scope/name");
    assert.equal(doc.get("/dotted.key").asString(), "a=b");
    assert.equal(doc.get("/note").asString(), "prod # primary");
    assert.equal(doc.get("/url").asString(), "https://example.org/a#fragment");
    assert.equal(doc.get("/query").asString(), "SELECT *\n  FROM users");
    assert.equal(doc.get("/complex/items").asArray().length, 6);
    assert.ok(doc.get("/complex/items[3]").isNull());
    assert.equal(doc.get("/complex/items[4]/enabled").asBoolean(), false);
    assert.equal(doc.get("/complex/items[5][0]").asString(), "nested");
    assert.equal(doc.exists("/disabled"), false);
    assert.equal(doc.get("/emptyMap").asMap().size, 0);
    assert.equal(doc.get("/emptyArray").asArray().length, 0);
});

test("§2 canonical example is already canonical", () => {
    const text = [
        "schemaVersion = 1",
        "provider = chatgpt",
        "model = gpt-6-sol",
        "transport = chatgpt-oauth",
        "capabilities {",
        "    tools = true",
        "    streaming = true",
        "    contextWindow = 272000",
        "    maxOutputTokens = 128000",
        "    reasoning [",
        "        = none",
        "        = low",
        "        = medium",
        "        = high",
        "        = xhigh",
        "        = max",
        "    ]",
        "    defaultReasoning = high",
        "    tokenizer = heuristic",
        "    replayRequirements [",
        "        = chatgpt-oauth",
        "    ]",
        "}",
        "options {",
        "    chatgpt-oauth {",
        "    }",
        "}",
        "",
    ].join("\n");
    assert.equal(writeOne(parseOne(text)), text);
});

test("single-line text table of §5.1", () => {
    const table: [string, string][] = [
        ["a =", ""],
        ["a = hello world", "hello world"],
        ['a = "hello"', "hello"],
        ['a = ""', ""],
        ['a = "', '"'],
        ['a = "unterminated', '"unterminated'],
        ['a = ""hello""', '"hello"'],
        ['a = """', '"'],
        ["a = C:\\temp\\new", "C:\\temp\\new"],
        ["a = \\n", "\\n"],
        ["a = # comment", "# comment"],
        ["a = prod # note", "prod # note"],
        ["a = {", "{"],
        ["a = ]", "]"],
        ["a = {}", "{}"],
        ["a = null", "null"],
        ["a = ~", "~"],
        ["a = < EOF", "< EOF"],
        ["a = =< EOF", "=< EOF"],
        ["a = name = value", "name = value"],
        ["a = 'hello'", "'hello'"],
        ["a = a,", "a,"],
        ["a =\t \tpadded\t ", "padded"],
        ["a = a\tb", "a\tb"],
        ["a = \"\ttab\t\"", "\ttab\t"],
        ["a = /# not a comment #/", "/# not a comment #/"],
        ["a = x\u00a0", "x\u00a0"],
        ["a = \u2028\u0085", "\u2028\u0085"],
    ];
    for (const [line, expected] of table) {
        assert.equal(parseOne(line).get("/a").asString(), expected, line);
        assert.equal(parseOne(`a [\n    ${line.slice(2)}\n]`).get("/a[0]").asString(), expected, `element ${line}`);
    }
});

test("bare and paired forms decode to the same string", () => {
    const doc = parseOne('a = hello\nb = "hello"\nc < EOF\n    hello\n    EOF\nd = ""hello""\ne = "hello\nf = hello"\n');
    assert.ok(doc.get("/a").equals(doc.get("/b")));
    assert.ok(doc.get("/a").equals(doc.get("/c")));
    assert.equal(doc.get("/d").asString(), '"hello"');
    assert.equal(doc.get("/e").asString(), '"hello');
    assert.equal(doc.get("/f").asString(), 'hello"');
    const backslashes = parseOne('b = \\n\\t\\u0041\nq = "\\n"');
    assert.equal(backslashes.get("/b").asString(), "\\n\\t\\u0041");
    assert.equal(backslashes.get("/q").asString(), "\\n");
    rejects("e = a\u0001b", "INVALID_CHARACTER", 1);
    rejects("e = a\ufeffb", "INVALID_CHARACTER", 1);
});

test("paired quotes and literal backslashes", () => {
    assert.equal(parseOne('k = "a\\"').get("/k").asString(), "a\\");
    assert.equal(parseOne('k = "a\\\\"').get("/k").asString(), "a\\\\");
    assert.equal(parseOne('k = "a\\"b"').get("/k").asString(), 'a\\"b');
    assert.equal(parseOne('k = """').get("/k").asString(), '"');
    assert.equal(parseOne('k = """"').get("/k").asString(), '""');
    rejects('k "a\\"', "MISSING_ENTRY_DELIMITER", 1);
    assert.equal(parseOne('k = "a" trailing').get("/k").asString(), '"a" trailing');
});

test("value locations follow the introducer", () => {
    const doc = parseOne("a =   text\nb = \"x\"\nc ~\nd {\n}\ne [\n    = x\n]\nf < EOF\n    y\n    EOF\ng =\n");
    assert.deepEqual(doc.get("/a").location, { line: 1, column: 7 });
    assert.deepEqual(doc.get("/b").location, { line: 2, column: 5 });
    assert.deepEqual(doc.get("/c").location, { line: 3, column: 3 });
    assert.deepEqual(doc.get("/d").location, { line: 4, column: 3 });
    assert.deepEqual(doc.get("/e").location, { line: 6, column: 3 });
    assert.deepEqual(doc.get("/e[0]").location, { line: 7, column: 7 });
    assert.deepEqual(doc.get("/f").location, { line: 9, column: 3 });
    assert.deepEqual(doc.get("/g").location, { line: 12, column: 4 });
    assert.deepEqual(doc.location, { line: 1, column: 1 });
    assert.equal(doc.get("/e[0]").path?.toString(), "/e[0]");
    // Columns count code points.
    assert.deepEqual(parseOne("k = 😀 x").get("/k").location, { line: 1, column: 5 });
    const error = rejects("k = 😀\u0001x", "INVALID_CHARACTER", 1);
    assert.equal(error.column, 6);
});

test("UTF-8, BOM, and line endings", () => {
    assert.equal(parseOne(bytes([0xef, 0xbb, 0xbf], "a = 1\n")).get("/a").asString(), "1");
    assert.equal(parseOne("\ufeffa = 1").get("/a").asString(), "1");
    assert.equal(parseOne("a = 1\r\nb = 2\r\n").get("/b").asString(), "2");
    rejects("a = 1\rb = 2", "INVALID_LINE_ENDING", 1);
    rejects("a = 1\nb = 2\r", "INVALID_LINE_ENDING", 2);
    rejects("a = x\ufeff", "INVALID_CHARACTER", 1);
    rejects("a b = x\ufeff", "INVALID_CHARACTER", 1);
    // Document-level pass order: UTF-8, then CR, then BOM, wherever each one is.
    rejects(bytes("a = \ufeff\nb = \r\nc = ", BAD_UTF8), "INVALID_UTF8", 3);
    rejects("a = \ufeff\nb = x\ry", "INVALID_LINE_ENDING", 2);
    // Strict UTF-8: overlongs, encoded surrogates, values above U+10FFFF, truncation, stray bytes.
    for (const bad of [[0xc0, 0xaf], [0xe0, 0x80, 0xaf], [0xed, 0xa0, 0x80], [0xf4, 0x90, 0x80, 0x80], [0xf5, 0x80, 0x80, 0x80], [0xe2, 0x82], [0x80], [0xff]]) {
        rejects(bytes("a = 1\nb = ", bad), "INVALID_UTF8", 2);
    }
    rejects(bytes("# comment ", [0xed, 0xbf, 0xbf]), "INVALID_UTF8", 1);
    // Unpaired surrogates in host text.
    rejects("a = \ud800", "INVALID_UTF8", 1);
    rejects("a = 1\nb = \udc00x", "INVALID_UTF8", 2);
    // Non-ASCII whitespace and line separators are characters, not separators or line ends.
    assert.equal(parseOne("a = x\u2028y").get("/a").asString(), "x\u2028y");
    rejects("a\u00a0= x", "INVALID_KEY", 1);
    rejects("a = \u000bx", "INVALID_CHARACTER", 1);
    rejects("a = x\u007f", "INVALID_CHARACTER", 1);
    // Control characters are legal in comments but nowhere else.
    assert.doesNotThrow(() => parse("# \u0000\u0001\t\u007f\n/#\n\u0000\n#/\n"));
    assert.doesNotThrow(() => parse(bytes("# ok\n")));
    assert.throws(() => parse(42 as unknown as string), TypeError);
});

test("comments, block comments, and whitespace", () => {
    const doc = roundTrip(
        [
            "# configuration",
            "/#",
            "disabled until later",
            "handler {",
            "#",
            "/#",
            "inner = 1",
            "#/",
            "#/",
            "url = https://example.com/a#frag",
            "pattern = path//segment",
            "slashes = a // b",
            "name = hello # value",
            "servers [",
            "    /#",
            "    second",
            "    #/ text keeps the region open",
            "    #/",
            "    = third",
            "]",
            "#/ a lone closer is a line comment",
            "   \t   ",
            "\t\tindented = yes\t\t",
            "/# #/",
            "still comment",
            "#/  \t",
        ].join("\n"),
    );
    assert.equal(doc.exists("/handler"), false);
    assert.equal(doc.get("/name").asString(), "hello # value");
    assert.equal(doc.get("/servers").asArray().length, 1);
    assert.equal(doc.get("/servers[0]").asString(), "third");
    assert.equal(doc.get("/indented").asString(), "yes");
    assert.equal(doc.exists("/still"), false);
    rejects("a = 1\n/#\n#/ x\n", "UNCLOSED_COMMENT", 2);
    rejects("/#\n#/\n  /# outer\n/#\n#/", "UNCLOSED_COMMENT", 3);
    // A heredoc opener inside a block comment is commented out, and /# inside a heredoc is content.
    assert.equal(parseOne("/#\nk < EOF\n#/\na = 1").size, 1);
    assert.equal(parseOne("k < EOF\n    /#\n    EOF\n").get("/k").asString(), "/#");
});

test("heredoc indentation, characters, and joining", () => {
    assert.equal(parseOne("k < EOF\nEOF").get("/k").asString(), "");
    assert.equal(parseOne("k < EOF\n\nEOF").get("/k").asString(), "");
    assert.equal(parseOne("k < EOF\n    a\n\n    EOF").get("/k").asString(), "a\n");
    assert.equal(parseOne("k < EOF\n    a  \n      b\n  \n    EOF").get("/k").asString(), "a  \n  b\n");
    assert.equal(parseOne("k < EOF\n\ta\tb\n\tEOF").get("/k").asString(), "a\tb");
    assert.equal(parseOne("k < EOF\r\n    a\r\n    b\r\n    EOF\r\n").get("/k").asString(), "a\nb");
    assert.equal(parseOne("k <\t  END_1\n  # not a comment\n  } ] { [\n  END_1  ").get("/k").asString(), "# not a comment\n} ] { [");
    assert.equal(parseOne("k < EOF\n    eof\n    EOF extra\n    EOF").get("/k").asString(), "eof\nEOF extra");
    rejects("k < EOF\n\ta\n    EOF", "INVALID_INDENTATION", 2);
    rejects("k < EOF\n    a\u0001\n  b\n    EOF", "INVALID_CHARACTER", 2);
    rejects("k < EOF\n  b\u0001\n    EOF", "INVALID_CHARACTER", 2);
    rejects("k < EOF\n    a\n  \u0001", "UNTERMINATED_STRING", 1);
    rejects("k < A.1", "INVALID_VALUE", 1);
    rejects("k < A#", "INVALID_VALUE", 1);
    rejects("k < É", "INVALID_VALUE", 1);
    const arr = parseOne("a [\n    < TEXT\n        x\n        TEXT\n    = y\n]");
    assert.equal(arr.get("/a[0]").asString(), "x");
    assert.equal(arr.get("/a[1]").asString(), "y");
});

test("array elements are contextual values", () => {
    const doc = roundTrip('values [\n    = name : value\n    = server {\n    = items []\n    = ""{}""\n    = "{}"\n    {\n    }\n    [\n        = nested\n    ]\n    =\n    ~\n]');
    const items = doc.get("/values").asArray().items;
    assert.deepEqual(
        items.slice(0, 5).map((v) => v.asString()),
        ["name : value", "server {", "items []", '"{}"', "{}"],
    );
    assert.equal(items[5]!.kind, "map");
    assert.equal(items[6]!.kind, "array");
    assert.equal(items[7]!.asString(), "");
    assert.ok(items[8]!.isNull());
});

test("map order, duplicates in nested maps, and named collections", () => {
    const doc = roundTrip("b = 1\na = 2\n10 = x\n2 = y\nm {\n    a = 1\n}\nn {\n    a = 2\n}");
    assert.deepEqual([...doc.keys()], ["b", "a", "10", "2", "m", "n"]);
    rejects("m {\n    a = 1\n    a = 2\n}", "DUPLICATE_KEY", 3);
    rejects("m {\n}\nm [\n]", "DUPLICATE_KEY", 3);
});

test("portable depth limit and lower host limits", () => {
    const nested = (n: number): string => "a {\n".repeat(n) + "}\n".repeat(n);
    assert.equal(MAX_DEPTH, 256);
    assert.doesNotThrow(() => parse(nested(256)));
    rejects(nested(257), "RESOURCE_LIMIT_EXCEEDED", 257);
    assert.doesNotThrow(() => parse("a {\n}\nb [\n]", { maxDepth: 1 }));
    rejects("a {\n    b {\n    }\n}", "RESOURCE_LIMIT_EXCEEDED", 2, { maxDepth: 1 });
    rejects("a {\n    b {\n        # comment only\n    }\n}", "RESOURCE_LIMIT_EXCEEDED", 2, { maxDepth: 1 });
    assert.doesNotThrow(() => parse("a {\n    b = x\n    c ~\n    d < EOF\n        e\n        EOF\n}", { maxDepth: 1 }));
    assert.doesNotThrow(() => parse("a {\n    b {\n    }\n}", { maxDepth: 2 }));
    rejects("a {\n}", "RESOURCE_LIMIT_EXCEEDED", 1, { maxDepth: 0 });
    assert.doesNotThrow(() => parse("a = 1", { maxDepth: 0 }));
    // Opener-line syntax is validated before the depth check.
    rejects("a {}", "TRAILING_TOKENS", 1, { maxDepth: 0 });
    // The limit resets at every separator.
    assert.doesNotThrow(() => parse(`${nested(256)}---\n${nested(256)}`));
    for (const bad of [257, -1, 1.5, Number.NaN, "10" as unknown as number]) {
        assert.throws(() => parse("a = 1", { maxDepth: bad }), RiffleConfigurationError);
    }
});

test("streams: separators, preamble, and per-document state", () => {
    assert.equal(parse("").length, 1);
    assert.equal(parse("").at(0)!.size, 0);
    assert.equal(parse("a = 1\n---\nb = 2").length, 2);
    assert.equal(parse("# preamble\n\n---\na = 1").length, 1);
    assert.equal(parse("---\na = 1").length, 1);
    assert.equal(parse("a = 1\n---").length, 2);
    assert.equal(parse("---\n---").length, 2);
    assert.equal(parse("---").length, 1);
    assert.equal(parse("a = 1\n---\n---\nb = 2").length, 3);
    assert.equal(parse("  ---  \na = 1\n\t---").length, 2);
    // Duplicate-key state is per document.
    assert.equal(parse("a = 1\n---\na = 2").length, 2);
    // A separator inside heredoc content or a block comment is not a separator.
    assert.equal(parse("k < EOF\n---\nEOF\n/#\n---\n#/").length, 1);
    rejects("a [\n---\n]", "UNEXPECTED_SEPARATOR", 2);
    rejects("a = 1\n---\nb {\n", "UNCLOSED_COLLECTION", 3);
    // The root map of a separator-opened document is located at the separator line.
    const docs = parse("a = 1\n# c\n---\nb = 2");
    assert.deepEqual(docs[1]!.location, { line: 3, column: 1 });
    assert.throws(() => parseOne("a = 1\n---\nb = 2"), RiffleDocumentCountError);
    assert.throws(() => parseOne("a = 1\n---"), (error: unknown) => error instanceof RiffleDocumentCountError && error.count === 2);
    // A later fault in scan order is reported even when a separator follows.
    rejects("a b = c\n---\n}", "INVALID_KEY", 1);
});

test("parse errors are typed and carry category, line, and column", () => {
    const error = rejects("ok = 1\n  bad key = x", "INVALID_KEY", 2);
    assert.equal(error.column, 3);
    assert.ok(error instanceof RiffleParseError);
    assert.equal(error.name, "RiffleParseError");
    assert.match(error.message, /INVALID_KEY at line 2, column 3/);
});

test("diagnostics never contain scalar values", () => {
    const secret = "s3cr3t-value";
    const inputs = [
        `password = ${secret}\u0001x`,
        `password "${secret}\\q"`,
        `password "${secret}`,
        `password "${secret}" trailing`,
        `password = ${secret}\npassword = ${secret}`,
        `list [\n    ${secret}\n]`,
        `password < EOF\n${secret}\n  EOF`,
        `password =${secret}`,
        `password ~${secret}`,
        `password { ${secret}`,
        `password < EOF ${secret}`,
        `password : ${secret}`,
    ];
    for (const input of inputs) {
        try {
            parse(input);
            assert.fail(`expected a parse error for ${input}`);
        } catch (error) {
            assert.ok(error instanceof RiffleParseError);
            assert.ok(!error.message.includes(secret), `message leaks a value: ${error.message}`);
        }
    }
});

test("parsed values are immutable and carry metadata", () => {
    const doc = parseOne("a {\n    b = 1\n}");
    assert.ok(Object.isFrozen(doc));
    assert.ok(Object.isFrozen(doc.get("/a/b")));
    const b = doc.get("/a/b") as RiffleString;
    assert.throws(() => {
        (b as { value: string }).value = "2";
    }, TypeError);
    assert.ok(doc.get("/a") instanceof RiffleMap);
    assert.equal(doc.get("/a").path?.toString(), "/a");
});
