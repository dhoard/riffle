// Package contract: zero runtime dependencies, a platform-neutral core, and the public surface.

import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import * as riffle from "../../src/index.js";

const PACKAGE = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "..");

test("the package has no runtime dependencies and pins its dev tools", () => {
    const manifest = JSON.parse(readFileSync(join(PACKAGE, "package.json"), "utf-8")) as Record<string, unknown>;
    assert.equal(manifest["name"], "riffle");
    assert.equal(manifest["version"], "0.1.0");
    assert.equal(manifest["license"], "MIT");
    assert.equal(manifest["dependencies"], undefined);
    assert.equal(manifest["type"], "module");
    for (const version of Object.values(manifest["devDependencies"] as Record<string, string>)) {
        assert.match(version, /^\d+\.\d+\.\d+$/, "dev dependencies are pinned exactly");
    }
});

test("the library core imports no host modules", () => {
    const source = join(PACKAGE, "src");
    for (const name of readdirSync(source).filter((n) => n.endsWith(".ts"))) {
        const text = readFileSync(join(source, name), "utf-8");
        assert.ok(!/from\s+["']node:/.test(text) && !/\brequire\(\s*["']/.test(text), `${name} imports a host module`);
        assert.ok(!/\.trim\(\)|parseInt\(|parseFloat\(|new RegExp\(/.test(text), `${name} uses a host shortcut the spec forbids`);
    }
});

test("the LICENSE is a copy of the repository license", () => {
    assert.equal(readFileSync(join(PACKAGE, "LICENSE"), "utf-8"), readFileSync(join(PACKAGE, "..", "..", "LICENSE"), "utf-8"));
});

test("the public surface exports every documented entry point", () => {
    const expected = [
        "parse", "parseOne", "write", "writeOne", "writeBytes", "writeOneBytes", "MAX_DEPTH",
        "RiffleValue", "RiffleString", "RiffleNull", "RiffleMap", "RiffleArray", "valuesEqual",
        "RifflePath", "MAX_PATH_INDEX", "isValidKey",
        "RiffleDecimal", "interpretInt32", "interpretInt64", "interpretDecimal", "interpretBoolean",
        "RiffleError", "RiffleParseError", "RiffleAccessError", "RiffleWriteError", "RiffleConfigurationError",
        "RiffleDocumentCountError", "RiffleSchemaError", "RiffleValidationError", "RiffleStreamValidationError",
        "RiffleLimitError", "PatternError",
        "RiffleSchema", "Problem", "DocumentProblem", "validateDocuments", "applyDefaultsDocuments", "parseWithSchema",
        "META_SCHEMA_TEXT", "CompiledPattern", "MAX_QUANTIFIER_COUNT", "MAX_GROUP_DEPTH", "MAX_PATTERN_SIZE", "UNICODE_VERSION",
    ];
    const actual = Object.keys(riffle).sort();
    assert.deepEqual(actual, [...expected].sort());
    // Every error type shares the base class.
    for (const name of actual.filter((n) => n.endsWith("Error") && n !== "RiffleError")) {
        const ctor = (riffle as Record<string, unknown>)[name] as { prototype: object };
        assert.ok(ctor.prototype instanceof riffle.RiffleError, name);
    }
});

test("the quick example from the README works", () => {
    const doc = riffle.parseOne("port = 8080\nnullable ~\n");
    assert.equal(doc.get("/port").asInt64(), 8080n);
    assert.equal(doc.get("/nullable").isNull(), true);
    assert.equal(riffle.writeOne(doc), "port = 8080\nnullable ~\n");
    const schema = riffle.RiffleSchema.load(
        "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        port {\n            type = integer\n            min = 1\n            max = 65535\n        }\n        nullable {\n            type = null\n        }\n        label {\n            type = string\n            optional = true\n            default = service\n        }\n    }\n}\n",
    );
    assert.deepEqual(schema.validate(doc), []);
    assert.equal(riffle.writeOne(schema.applyDefaults(doc)), "port = 8080\nnullable ~\nlabel = service\n");
});
