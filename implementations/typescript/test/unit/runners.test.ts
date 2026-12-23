// Runner self-tests: hand-written mini suites that must pass, cases that must fail, and manifests
// that must be rejected (exit status 2), so a runner can never pass by checking nothing.

import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { after, test } from "node:test";
import { fileURLToPath } from "node:url";

const DIST_TEST = join(dirname(fileURLToPath(import.meta.url)), "..");
const LANGUAGE_RUNNER = join(DIST_TEST, "run-conformance.js");
const SCHEMA_RUNNER = join(DIST_TEST, "run-schema-conformance.js");
const scratch = mkdtempSync(join(tmpdir(), "riffle-ts-runner-"));
after(() => rmSync(scratch, { recursive: true, force: true }));

let counter = 0;

/** Writes a suite directory: a manifest object plus files, returning its path. */
function suite(manifest: unknown, files: Record<string, string | Uint8Array>): string {
    const dir = join(scratch, `suite-${counter++}`);
    for (const [relative, content] of Object.entries(files)) {
        const path = join(dir, ...relative.split("/"));
        mkdirSync(dirname(path), { recursive: true });
        writeFileSync(path, content);
    }
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "manifest.json"), typeof manifest === "string" ? manifest : JSON.stringify(manifest));
    return dir;
}

function run(runner: string, dir: string, ...extra: string[]): { status: number | null; out: string } {
    const result = spawnSync(process.execPath, [runner, "--suite", dir, "-v", ...extra], { encoding: "utf-8" });
    return { status: result.status, out: result.stdout + result.stderr };
}

const LANGUAGE_FILES = {
    "valid/a.riffle": "b = 1\nn ~\nm {\n}\n",
    "canonical/a.riffle": "b = 1\nn ~\nm {\n}\n",
    "invalid/a.riffle": "x = 1\nx = 2\n",
    "invalid/bad.bin": Uint8Array.from([0x61, 0x20, 0x3d, 0x20, 0xff, 0x0a]),
    "valid/bom.riffle": Uint8Array.from([0xef, 0xbb, 0xbf, 0x61, 0x20, 0x3d, 0x20, 0x31, 0x0a]),
    "canonical/bom.riffle": "a = 1\n",
    "canonical/w.riffle": "k = v\n",
    "valid/s.riffle": "a = 1\n---\nb = 2\n",
    "canonical/s.riffle": "---\na = 1\n---\nb = 2\n",
    "invalid/s.riffle": "a = 1\n---\nm {\n---\n}\n",
};

const LANGUAGE_CASES = [
    {
        id: "valid.a",
        expectation: "valid",
        input: "valid/a.riffle",
        expectedCanonical: "canonical/a.riffle",
        semantics: [
            { path: "/b", kind: "string", value: "1" },
            { path: "/n", kind: "null" },
            { path: "/m", kind: "map" },
            { path: "/zz", kind: "missing" },
        ],
        accessors: [
            { path: "/b", as: "integer64", value: "1" },
            { path: "/b", as: "integer32", value: "1" },
            { path: "/b", as: "decimal", value: "1E0" },
            { path: "/b", as: "string", value: "1" },
            { path: "/b", as: "boolean", error: "INVALID_FORMAT" },
            { path: "/n", as: "null" },
            { path: "/m", as: "map" },
            { path: "/m", as: "array", error: "WRONG_KIND" },
            { path: "/b/x", as: "string", error: "WRONG_KIND" },
            { path: "/zz", as: "string", error: "MISSING" },
        ],
        options: { maxDepth: 1 },
    },
    { id: "valid.bom", expectation: "valid", input: "valid/bom.riffle", expectedCanonical: "canonical/bom.riffle", semantics: [], encoding: "UTF-8 with BOM" },
    { id: "invalid.a", expectation: "invalid", input: "invalid/a.riffle", errorCategory: "DUPLICATE_KEY", errorLine: 2 },
    { id: "invalid.bin", expectation: "invalid", input: "invalid/bad.bin", errorCategory: "INVALID_UTF8", errorLine: 1, encoding: "invalid UTF-8" },
    { id: "write.a", expectation: "write", tree: { map: [["k", "v"]] }, expectedCanonical: "canonical/w.riffle" },
    { id: "write-invalid.a", expectation: "write-invalid", tree: { map: [["bad key", "v"]] } },
    { id: "write-invalid.depth", expectation: "write-invalid", tree: { map: [["a", { map: [["b", { array: [] }]] }]] }, options: { maxDepth: 1 } },
    { id: "path.valid", expectation: "path-valid", path: "/a[0]/b", segments: [{ key: "a" }, { index: "0" }, { key: "b" }] },
    { id: "path.invalid", expectation: "path-invalid", path: "/a[01]", error: "INVALID_PATH" },
    { id: "path.range", expectation: "path-invalid", path: "/a[2147483648]", error: "OUT_OF_RANGE" },
    {
        id: "stream.valid",
        expectation: "stream-valid",
        input: "valid/s.riffle",
        expectedCanonical: "canonical/s.riffle",
        documents: [{ semantics: [{ path: "/a", kind: "string", value: "1" }] }, { accessors: [{ path: "/b", as: "integer32", value: "2" }] }],
    },
    { id: "stream.invalid", expectation: "stream-invalid", input: "invalid/s.riffle", errorCategory: "UNEXPECTED_SEPARATOR", errorLine: 4 },
    { id: "stream.write", expectation: "stream-write", trees: [{ map: [["a", "1"]] }, { map: [["b", "2"]] }], expectedCanonical: "canonical/s.riffle" },
    { id: "stream.write-invalid", expectation: "stream-write-invalid", trees: [] },
];

function languageManifest(cases: unknown[]): unknown {
    return { schemaVersion: 1, description: "mini", defaultEncoding: "UTF-8", defaultLineEndings: "LF", cases };
}

test("language runner: a mini suite covering every expectation passes", () => {
    const dir = suite(languageManifest(LANGUAGE_CASES), LANGUAGE_FILES);
    const json = join(dir, "summary.json");
    const { status, out } = run(LANGUAGE_RUNNER, dir, "--json", json);
    assert.equal(status, 0, out);
    assert.match(out, new RegExp(`language conformance: ${LANGUAGE_CASES.length}/${LANGUAGE_CASES.length} passed`));
    const summary = JSON.parse(readFileSync(json, "utf-8")) as { total: number; passed: number };
    assert.equal(summary.total, LANGUAGE_CASES.length);
    assert.equal(summary.passed, LANGUAGE_CASES.length);
});

test("language runner: wrong expectations and undefined fields fail their cases", () => {
    const broken = [
        { ...LANGUAGE_CASES[0], id: "x.semantic", semantics: [{ path: "/b", kind: "string", value: "2" }], accessors: [] },
        { ...LANGUAGE_CASES[0], id: "x.kind", semantics: [{ path: "/n", kind: "string", value: "" }], accessors: [] },
        { ...LANGUAGE_CASES[0], id: "x.missing", semantics: [{ path: "/b", kind: "missing" }], accessors: [] },
        { ...LANGUAGE_CASES[0], id: "x.accessor", semantics: [], accessors: [{ path: "/b", as: "integer64", value: "2" }] },
        { ...LANGUAGE_CASES[0], id: "x.accessor-error", semantics: [], accessors: [{ path: "/b", as: "integer64", error: "WRONG_KIND" }] },
        { ...LANGUAGE_CASES[0], id: "x.undefined-as", semantics: [], accessors: [{ path: "/b", as: "float" }] },
        { ...LANGUAGE_CASES[0], id: "x.undefined-kind", semantics: [{ path: "/b", kind: "number" }], accessors: [] },
        { ...LANGUAGE_CASES[0], id: "x.options", options: { maxDepth: 1, extra: true } },
        { ...LANGUAGE_CASES[0], id: "x.options-range", options: { maxDepth: 300 } },
        { ...LANGUAGE_CASES[0], id: "x.canonical", expectedCanonical: "canonical/w.riffle" },
        { ...LANGUAGE_CASES[0], id: "x.extra", unexpected: 1 },
        { ...LANGUAGE_CASES[1], id: "x.encoding", encoding: "Latin-1" },
        { ...LANGUAGE_CASES[0], id: "x.bom-claim", encoding: "UTF-8 with BOM" },
        { ...LANGUAGE_CASES[2], id: "x.line", errorLine: 1 },
        { ...LANGUAGE_CASES[2], id: "x.category", errorCategory: "INVALID_KEY" },
        { ...LANGUAGE_CASES[4], id: "x.write", tree: { map: [["k", "w"]] } },
        { ...LANGUAGE_CASES[4], id: "x.tree", tree: { mapp: [] } },
        { ...LANGUAGE_CASES[4], id: "x.tree-dup", tree: { map: [["k", "v"], ["k", "v"]] } },
        { ...LANGUAGE_CASES[5], id: "x.write-invalid", tree: { map: [["ok", "v"]] } },
        { ...LANGUAGE_CASES[7], id: "x.segments", segments: [{ key: "a" }] },
        { ...LANGUAGE_CASES[8], id: "x.path-error", error: "OUT_OF_RANGE" },
        { ...LANGUAGE_CASES[10], id: "x.documents", documents: [{}] },
        { ...LANGUAGE_CASES[12], id: "x.stream-write", trees: [{ map: [["a", "1"]] }] },
        { ...LANGUAGE_CASES[13], id: "x.stream-write-invalid", trees: [{ map: [] }] },
        { id: "x.expectation", expectation: "maybe" },
        { ...LANGUAGE_CASES[2], id: "x.escape", input: "../outside.riffle" },
        { ...LANGUAGE_CASES[2], id: "x.missing-field", errorLine: undefined },
    ];
    const dir = suite(languageManifest(broken), LANGUAGE_FILES);
    const { status, out } = run(LANGUAGE_RUNNER, dir);
    assert.equal(status, 1, out);
    assert.match(out, new RegExp(`language conformance: 0/${broken.length} passed`));
    for (const testCase of broken) {
        assert.ok(out.includes(`FAIL ${testCase.id}`), `${testCase.id} should fail`);
    }
});

test("language runner: malformed manifests are rejected with exit status 2", () => {
    const manifests = [
        "not json",
        JSON.stringify([]),
        JSON.stringify({ schemaVersion: 1, cases: [], bogus: true }),
        JSON.stringify({ schemaVersion: 2, cases: [] }),
        JSON.stringify({ schemaVersion: 1 }),
        JSON.stringify({ schemaVersion: 1, cases: [{ id: "a", expectation: "valid" }, { id: "a", expectation: "valid" }] }),
        JSON.stringify({ schemaVersion: 1, cases: [{ expectation: "valid" }] }),
    ];
    for (const manifest of manifests) {
        const { status, out } = run(LANGUAGE_RUNNER, suite(manifest, {}));
        assert.equal(status, 2, `${manifest}: ${out}`);
        assert.match(out, /manifest rejected/);
    }
    const usage = spawnSync(process.execPath, [LANGUAGE_RUNNER, "--bogus"], { encoding: "utf-8" });
    assert.equal(usage.status, 2);
});

const SERVICE = "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        name {\n            type = string\n        }\n        port {\n            type = integer\n            optional = true\n            default = 1\n        }\n    }\n}\n";

const SCHEMA_FILES = {
    "schemas/valid/s.riffle": SERVICE,
    "schemas/invalid/s.riffle": "riffleSchema = 2\nroot {\n    type = map\n}\n",
    "documents/ok.riffle": "name = x\n",
    "documents/bad.riffle": "port = x\n",
    "documents/stream.riffle": "name = a\n---\nport = 1\n",
    "defaults/ok.riffle": "name = x\nport = 1\n",
    "defaults/stream.riffle": "---\nname = a\nport = 1\n---\nname = b\nport = 1\n",
    "documents/stream-ok.riffle": "name = a\n---\nname = b\n",
};

const SCHEMA_CASES = [
    { id: "schema.valid", expectation: "schema-valid", schema: "schemas/valid/s.riffle" },
    { id: "schema.invalid", expectation: "schema-invalid", schema: "schemas/invalid/s.riffle", problems: [{ category: "UNSUPPORTED_VERSION", path: "/riffleSchema", line: 1 }] },
    { id: "document.ok", expectation: "document", schema: "schemas/valid/s.riffle", input: "documents/ok.riffle", problems: [] },
    {
        id: "document.bad",
        expectation: "document",
        schema: "schemas/valid/s.riffle",
        input: "documents/bad.riffle",
        problems: [
            { category: "INVALID_FORMAT", path: "/port", line: 1 },
            { category: "MISSING", path: "/name", line: 1 },
        ],
    },
    { id: "defaults.ok", expectation: "defaults", schema: "schemas/valid/s.riffle", input: "documents/ok.riffle", expectedCanonical: "defaults/ok.riffle" },
    {
        id: "defaults.bad",
        expectation: "defaults",
        schema: "schemas/valid/s.riffle",
        input: "documents/bad.riffle",
        problems: [
            { category: "INVALID_FORMAT", path: "/port", line: 1 },
            { category: "MISSING", path: "/name", line: 1 },
        ],
    },
    { id: "pattern.valid", expectation: "pattern-valid", pattern: "[a-c]+", matches: ["abc", "a"], nonMatches: ["", "abd", "\n"] },
    { id: "pattern.invalid", expectation: "pattern-invalid", pattern: "a**" },
    {
        id: "stream.document",
        expectation: "stream-document",
        schema: "schemas/valid/s.riffle",
        input: "documents/stream.riffle",
        problems: [{ category: "MISSING", path: "/name", line: 2, document: 1 }],
    },
    { id: "stream.defaults", expectation: "stream-defaults", schemas: ["schemas/valid/s.riffle", "schemas/valid/s.riffle"], input: "documents/stream-ok.riffle", expectedCanonical: "defaults/stream.riffle" },
    {
        id: "stream.defaults-bad",
        expectation: "stream-defaults",
        schema: "schemas/valid/s.riffle",
        input: "documents/stream.riffle",
        problems: [{ category: "MISSING", path: "/name", line: 2, document: 1 }],
    },
    { id: "stream.misconfigured", expectation: "stream-misconfigured", schemas: ["schemas/valid/s.riffle"], input: "documents/stream.riffle" },
];

test("schema runner: a mini suite covering every expectation passes", () => {
    const dir = suite({ schemaVersion: 1, cases: SCHEMA_CASES }, SCHEMA_FILES);
    const { status, out } = run(SCHEMA_RUNNER, dir);
    assert.equal(status, 0, out);
    assert.match(out, new RegExp(`schema conformance: ${SCHEMA_CASES.length}/${SCHEMA_CASES.length} passed`));
});

test("schema runner: wrong expectations and undefined fields fail their cases", () => {
    const broken = [
        { ...SCHEMA_CASES[0], id: "x.schema-valid", schema: "schemas/invalid/s.riffle" },
        { ...SCHEMA_CASES[1], id: "x.schema-invalid", schema: "schemas/valid/s.riffle" },
        { ...SCHEMA_CASES[1], id: "x.line", problems: [{ category: "UNSUPPORTED_VERSION", path: "/riffleSchema", line: 2 }] },
        { ...SCHEMA_CASES[2], id: "x.document", problems: [{ category: "MISSING", path: "/name", line: 1 }] },
        { ...SCHEMA_CASES[3], id: "x.order", problems: [...(SCHEMA_CASES[3]!.problems as unknown[])].reverse() },
        { ...SCHEMA_CASES[3], id: "x.count", problems: [(SCHEMA_CASES[3]!.problems as unknown[])[0]] },
        { ...SCHEMA_CASES[3], id: "x.problem-field", problems: [{ category: "MISSING", path: "/name", line: 1, column: 1 }] },
        { ...SCHEMA_CASES[4], id: "x.defaults", expectedCanonical: "documents/ok.riffle" },
        { ...SCHEMA_CASES[4], id: "x.defaults-both", problems: [] },
        { ...SCHEMA_CASES[6], id: "x.pattern-match", matches: ["abd"] },
        { ...SCHEMA_CASES[6], id: "x.pattern-nonmatch", nonMatches: ["abc"] },
        { ...SCHEMA_CASES[7], id: "x.pattern-invalid", pattern: "a*" },
        { ...SCHEMA_CASES[8], id: "x.document-index", problems: [{ category: "MISSING", path: "/name", line: 2, document: 0 }] },
        { ...SCHEMA_CASES[8], id: "x.both-schemas", schemas: ["schemas/valid/s.riffle", "schemas/valid/s.riffle"] },
        { ...SCHEMA_CASES[11], id: "x.misconfigured", schemas: ["schemas/valid/s.riffle", "schemas/valid/s.riffle"] },
        { ...SCHEMA_CASES[0], id: "x.extra", extra: 1 },
        { id: "x.expectation", expectation: "schema-maybe" },
    ];
    const dir = suite({ schemaVersion: 1, cases: broken }, SCHEMA_FILES);
    const { status, out } = run(SCHEMA_RUNNER, dir);
    assert.equal(status, 1, out);
    assert.match(out, new RegExp(`schema conformance: 0/${broken.length} passed`));
    for (const testCase of broken) {
        assert.ok(out.includes(`FAIL ${testCase.id}`), `${testCase.id} should fail`);
    }
});

test("schema runner: malformed manifests are rejected with exit status 2", () => {
    for (const manifest of ["{", JSON.stringify({ schemaVersion: 1, cases: [], description: "not defined here" }), JSON.stringify({ cases: [] })]) {
        const { status, out } = run(SCHEMA_RUNNER, suite(manifest, {}));
        assert.equal(status, 2, out);
    }
});
