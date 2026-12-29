// Canonical serialization (LANGUAGE_SPEC.md §11, §12) and value-model equality.

import assert from "node:assert/strict";
import { test } from "node:test";
import {
    RiffleArray,
    RiffleConfigurationError,
    RiffleError,
    RiffleMap,
    RiffleNull,
    RiffleString,
    RiffleWriteError,
    parse,
    parseOne,
    valuesEqual,
    write,
    writeBytes,
    writeOne,
    writeOneBytes,
    type RiffleValue,
} from "../../src/index.js";
import { prng } from "./helpers.js";

const s = (text: string): RiffleString => new RiffleString(text);
const map = (...entries: [string, RiffleValue][]): RiffleMap => new RiffleMap(entries);
const arr = (...items: RiffleValue[]): RiffleArray => new RiffleArray(items);

test("§11.2 canonical string spellings", () => {
    const table: [string, string][] = [
        ["", "value ="],
        ["hello", "value = hello"],
        ['"hello"', 'value = ""hello""'],
        ['"', 'value = "'],
        ['""', 'value = """"'],
        ['"""', 'value = """""'],
        ["null", "value = null"],
        ["~", "value = ~"],
        ["[", "value = ["],
        ["\\n", "value = \\n"],
        ["  hello  ", 'value = "  hello  "'],
        ["a\tb", "value = a\tb"],
        ["\ttab\t", 'value = "\ttab\t"'],
        [' "', 'value = " ""'],
        ['"hello', 'value = "hello'],
        ['hello"', 'value = hello"'],
        ["a\u0085\u2028😀", "value = a\u0085\u2028😀"],
        ["\u00a0x\u3000", "value = \u00a0x\u3000"],
        ["#x", "value = #x"],
        ["/# x", "value = /# x"],
        ["{}", "value = {}"],
        ["=< EOF", "value = =< EOF"],
        ["a\\b", "value = a\\b"],
    ];
    for (const [text, line] of table) {
        assert.equal(writeOne(map(["value", s(text)])), line + "\n", JSON.stringify(text));
        assert.equal(parseOne(line).get("/value").asString(), text);
    }
    assert.equal(writeOne(map(["a", arr(s(""), s("x"), s(" y"), new RiffleNull())])), 'a [\n    =\n    = x\n    = " y"\n    ~\n]\n');
});

test("heredocs, delimiter collision, and multiline fallbacks", () => {
    assert.equal(writeOne(map(["collision", s("first\nEOF\nlast")])), "collision < EOF1\n    first\n    EOF\n    last\n    EOF1\n");
    assert.equal(writeOne(map(["trailing", s("first\n")])), "trailing < EOF\n    first\n\n    EOF\n");
    assert.equal(writeOne(map(["k", s("\n")])), "k < EOF\n\n\n    EOF\n");
    assert.equal(writeOne(map(["k", s("  EOF  \nEOF1\n\tEOF2\nEOF01\nEOF3x")])), "k < EOF3\n      EOF  \n    EOF1\n    \tEOF2\n    EOF01\n    EOF3x\n    EOF3\n");
    assert.equal(writeOne(map(["k", s("a\n  \nb")])), "k < EOF\n    a\n      \n    b\n    EOF\n");
    assert.equal(writeOne(map(["k", s("a\tb\nc")])), "k < EOF\n    a\tb\n    c\n    EOF\n");
    for (const bad of ["a\r\nb", "a\nb\ufeff", "a\n\u0001"]) {
        assert.throws(() => writeOne(map(["k", s(bad)])), RiffleWriteError);
    }
    assert.equal(writeOne(map(["k", arr(s("x\ny"))])), "k [\n    < EOF\n        x\n        y\n        EOF\n]\n");
    // Many colliding lines still pick the first free delimiter in one pass.
    const lines = ["EOF", ...Array.from({ length: 500 }, (_, i) => `EOF${i + 1}`)];
    assert.match(writeOne(map(["k", s(lines.join("\n"))])), /^k < EOF501\n/);
    for (const text of ["first\nEOF\nlast", "a\n", "\n\n", "  x\n\ty  "]) {
        const document = map(["k", s(text)]);
        assert.ok(parseOne(writeOne(document)).equals(document));
    }
});

test("collections, empty documents, and streams", () => {
    assert.equal(writeOne(new RiffleMap()), "");
    assert.equal(writeOne(map(["m", map()], ["a", arr()])), "m {\n}\na [\n]\n");
    assert.equal(
        writeOne(map(["m", map(["n", map(["x", s("1")])])], ["a", arr(map(), arr(arr()))])),
        "m {\n    n {\n        x = 1\n    }\n}\na [\n    {\n    }\n    [\n        [\n        ]\n    ]\n]\n",
    );
    assert.equal(write([map(["a", s("1")])]), "a = 1\n");
    assert.equal(write([map(["a", s("1")]), new RiffleMap()]), "---\na = 1\n---\n");
    assert.deepEqual(writeBytes([map(["e", s("é")])]), new TextEncoder().encode("e = é\n"));
    assert.deepEqual(writeOneBytes(map(["e", s("é")])), new TextEncoder().encode("e = é\n"));
    assert.throws(() => write([]), RiffleWriteError);
    assert.throws(() => write("x" as unknown as RiffleMap[]), RiffleWriteError);
    const docs = parse("a = 1\n---\nb = 2\n---\n");
    assert.equal(write(docs), "---\na = 1\n---\nb = 2\n---\n");
    assert.equal(parse(write(docs)).length, 3);
});

test("the writer refuses trees no document can hold", () => {
    const refusals: RiffleValue[] = [
        map(["bad key", s("x")]),
        map(["", s("x")]),
        map([".hidden", s("x")]),
        map(["k﻿", s("x")]),
        map(["k", s("a\u0000b")]),
        map(["k", s("\ud800")]),
        map(["k", s("x\udc00")]),
        map(["k", s("a\rb")]),
        map(["k", s("a\ufeffb")]),
        map(["k", s("a\u0001b")]),
        map(["k", s("a\u007fb")]),
        map(["k", s("a\nb\rc")]),
        map(["k", s("a\nb\u0001c")]),
        map(["k", arr(map(["é", s("x")]))]),
        arr(s("x")) as unknown as RiffleMap,
        s("x") as unknown as RiffleMap,
        new RiffleNull() as unknown as RiffleMap,
    ];
    for (const tree of refusals) {
        assert.throws(() => writeOne(tree), RiffleWriteError);
    }
    assert.throws(() => write([map(), arr() as unknown as RiffleMap]), RiffleWriteError);
    assert.throws(() => writeOne(map(), { maxDepth: 300 }), RiffleConfigurationError);
});

test("the writer applies the nesting limit to code-built trees", () => {
    const nested = (n: number): RiffleMap => {
        let value: RiffleValue = new RiffleMap();
        for (let i = 1; i < n; i++) {
            value = map(["a", value]);
        }
        return map(["a", value]);
    };
    assert.doesNotThrow(() => writeOne(nested(256)));
    assert.throws(() => writeOne(nested(257)), RiffleWriteError);
    assert.doesNotThrow(() => writeOne(map(["a", map()]), { maxDepth: 1 }));
    assert.throws(() => writeOne(map(["a", map(["b", arr()])]), { maxDepth: 1 }), RiffleWriteError);
    assert.doesNotThrow(() => writeOne(map(["a", map(["b", s("x")], ["c", new RiffleNull()])]), { maxDepth: 1 }));
    assert.equal(writeOne(nested(256)), writeOne(parseOne(writeOne(nested(256)))));
});

test("trees built in code are traversed without recursion", () => {
    let deep: RiffleValue = s("leaf");
    for (let i = 0; i < 100000; i++) {
        deep = i % 2 === 0 ? arr(deep) : map(["k", deep]);
    }
    const root = map(["root", deep]);
    assert.throws(() => writeOne(root), RiffleWriteError);
    assert.ok(valuesEqual(root, root));
    let other: RiffleValue = s("leaf");
    for (let i = 0; i < 100000; i++) {
        other = i % 2 === 0 ? arr(other) : map(["k", other]);
    }
    assert.ok(root.equals(map(["root", other])));
    assert.equal(root.equals(map(["root", s("leaf")])), false);
});

test("semantic equality ignores map order and metadata but not array order", () => {
    const a = parseOne("x = 1\ny {\n    p = 1\n    q = 2\n}");
    const b = map(["y", map(["q", s("2")], ["p", s("1")])], ["x", s("1")]);
    assert.ok(a.equals(b));
    assert.notEqual(writeOne(a), writeOne(b));
    assert.equal(arr(s("1"), s("2")).equals(arr(s("2"), s("1"))), false);
    assert.ok(new RiffleNull().equals(parseOne("n ~").get("/n")));
    assert.equal(new RiffleNull().equals(s("")), false);
    assert.equal(s("1.0").equals(s("1.00")), false);
    assert.equal(map(["a", s("1")]).equals(map(["a", s("1")], ["b", s("2")])), false);
    assert.equal(map(["a", s("1")]).equals(map(["b", s("1")])), false);
    assert.equal(map().equals(arr()), false);
    assert.equal(parseOne("a = x").get("/a").equals(parseOne('a = "x"').get("/a")), true);
});

test("value constructors validate their inputs", () => {
    assert.throws(() => new RiffleMap([["a", s("1")], ["a", s("2")]]), RiffleError);
    assert.throws(() => new RiffleMap([[1 as unknown as string, s("1")]]), RiffleError);
    assert.throws(() => new RiffleMap([["a", "x" as unknown as RiffleValue]]), RiffleError);
    assert.throws(() => new RiffleArray(["x" as unknown as RiffleValue]), RiffleError);
    assert.throws(() => new RiffleString(1 as unknown as string), RiffleError);
    const m = map(["b", s("1")], ["a", s("2")]);
    assert.deepEqual([...m.keys()], ["b", "a"]);
    assert.deepEqual([...m.values()].map((v) => v.asString()), ["1", "2"]);
    assert.deepEqual([...m.entries()].map(([k]) => k), ["b", "a"]);
    assert.deepEqual([...m].map(([k]) => k), ["b", "a"]);
    assert.equal(m.has("a"), true);
    assert.equal(m.member("zz"), undefined);
    assert.equal(arr(s("x"), s("y")).length, 2);
    assert.deepEqual([...arr(s("x"))].map((v) => v.asString()), ["x"]);
});

/** Builds a random tree of punctuation-heavy strings, nulls, maps, and arrays. */
function randomTree(random: () => number, depth: number): RiffleValue {
    const alphabet = ['"', "\\", "#", "/#", "#/", "{", "}", "[", "]", "~", "<", "=", "@", " ", "\t", "\n", "a", "é", "😀", "\u00a0", "\u0085", "\u2028", "EOF", "---"];
    const choice = random();
    if (depth > 4 || choice < 0.45) {
        let text = "";
        const length = Math.floor(random() * 8);
        for (let i = 0; i < length; i++) {
            text += alphabet[Math.floor(random() * alphabet.length)];
        }
        return s(text);
    }
    if (choice < 0.55) {
        return new RiffleNull();
    }
    const count = Math.floor(random() * 4);
    if (choice < 0.8) {
        const entries: [string, RiffleValue][] = [];
        for (let i = 0; i < count; i++) {
            entries.push([`k${i}_${Math.floor(random() * 100)}.x-y`, randomTree(random, depth + 1)]);
        }
        return new RiffleMap(entries);
    }
    return new RiffleArray(Array.from({ length: count }, () => randomTree(random, depth + 1)));
}

test("seeded round trip of punctuation-heavy trees", () => {
    for (let seed = 1; seed <= 300; seed++) {
        const random = prng(seed);
        const entries: [string, RiffleValue][] = [];
        const count = 1 + Math.floor(random() * 5);
        for (let i = 0; i < count; i++) {
            entries.push([`key${i}`, randomTree(random, 0)]);
        }
        const document = new RiffleMap(entries);
        const text = writeOne(document);
        const reparsed = parseOne(text);
        assert.ok(reparsed.equals(document), `seed ${seed}`);
        assert.equal(writeOne(reparsed), text, `seed ${seed} idempotence`);
        assert.ok(parseOne(new TextEncoder().encode(text)).equals(document));
    }
});

test("deterministic fuzz: arbitrary text never crashes the parser", () => {
    const pieces = ["a", " ", "\t", "=", '"', "\\", "~", "{", "}", "[", "]", "<", " EOF", "EOF", "\n", "\r\n", "#", "/#", "#/", "---", "é", "﻿", "\u0000", "k ", "x = "];
    for (let seed = 1; seed <= 2000; seed++) {
        const random = prng(seed);
        let text = "";
        const length = Math.floor(random() * 30);
        for (let i = 0; i < length; i++) {
            text += pieces[Math.floor(random() * pieces.length)];
        }
        let documents: RiffleMap[];
        try {
            documents = parse(text);
        } catch (error) {
            assert.ok(error instanceof RiffleError, `seed ${seed}: ${String(error)}`);
            continue;
        }
        const out = write(documents);
        const again = parse(out);
        assert.equal(again.length, documents.length, `seed ${seed}`);
        assert.ok(again.every((d, i) => d.equals(documents[i]!)), `seed ${seed}`);
        assert.equal(write(again), out, `seed ${seed}`);
    }
});
