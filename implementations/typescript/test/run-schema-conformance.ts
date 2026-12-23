// Runs the shared schema conformance suite (conformance/schema/manifest.json) against this library.
// Usage: node dist/test/run-schema-conformance.js [--suite DIR] [--json OUT] [-v]

import { join } from "node:path";
import {
    RiffleConfigurationError,
    RiffleMap,
    RiffleSchema,
    RiffleSchemaError,
    RiffleStreamValidationError,
    RiffleString,
    RiffleValidationError,
    applyDefaultsDocuments,
    parse,
    parseOne,
    validateDocuments,
    writeBytes,
    writeOneBytes,
    type Problem,
} from "../src/index.js";
import {
    CaseFailure,
    ManifestError,
    bytesEqual,
    checkFields,
    isObject,
    loadManifest,
    parseArgs,
    readFixture,
    repositoryRoot,
    requireArray,
    requireString,
    runCases,
    type Json,
    type JsonObject,
} from "./support.js";

const FIELDS: Record<string, { required: string[]; optional: string[] }> = {
    "schema-valid": { required: ["schema"], optional: [] },
    "schema-invalid": { required: ["schema", "problems"], optional: [] },
    document: { required: ["schema", "input", "problems"], optional: [] },
    defaults: { required: ["schema", "input"], optional: ["expectedCanonical", "problems"] },
    "pattern-valid": { required: ["pattern", "matches", "nonMatches"], optional: [] },
    "pattern-invalid": { required: ["pattern"], optional: [] },
    "stream-document": { required: ["input", "problems"], optional: ["schema", "schemas"] },
    "stream-defaults": { required: ["input"], optional: ["schema", "schemas", "expectedCanonical", "problems"] },
    "stream-misconfigured": { required: ["schemas", "input"], optional: [] },
};

interface Expected {
    category: string;
    path: string;
    line: number | undefined;
    document: number | undefined;
}

function readExpected(testCase: JsonObject, stream: boolean, compareLine = true): Expected[] {
    return requireArray(testCase, "problems", "case").map((entry: Json) => {
        if (!isObject(entry)) {
            throw new CaseFailure("a problem must be an object");
        }
        checkFields(entry, stream ? ["category", "path", "line", "document"] : ["category", "path", "line"], [], "problem");
        const line = entry["line"];
        const document = entry["document"];
        if (typeof line !== "number" || !Number.isInteger(line)) {
            throw new CaseFailure("problem line must be an integer");
        }
        if (stream && (typeof document !== "number" || !Number.isInteger(document))) {
            throw new CaseFailure("problem document must be an integer");
        }
        return {
            category: requireString(entry, "category", "problem"),
            path: requireString(entry, "path", "problem"),
            line: compareLine ? line : undefined,
            document: stream ? (document as number) : undefined,
        };
    });
}

function compareProblems(actual: readonly (Problem & { document?: number })[], expected: readonly Expected[]): void {
    const render = (p: { category: string; path: string; line: number | undefined; document: number | undefined }): string =>
        `${p.document === undefined ? "" : `#${p.document} `}${p.category} ${p.path} line ${p.line ?? "-"}`;
    const got = actual.map((p) => ({ category: p.category, path: p.path.toString(), line: p.location?.line, document: p.document }));
    const same =
        got.length === expected.length &&
        got.every((g, i) => {
            const e = expected[i]!;
            return g.category === e.category && g.path === e.path && (e.line === undefined || g.line === e.line) && g.document === e.document;
        });
    if (!same) {
        throw new CaseFailure(`problems differ\n  expected: ${expected.map(render).join("; ")}\n  actual:   ${got.map(render).join("; ")}`);
    }
}

function loadSchema(suite: string, relative: string): RiffleSchema {
    return RiffleSchema.load(readFixture(suite, relative));
}

function schemaSelection(suite: string, testCase: JsonObject): RiffleSchema | RiffleSchema[] {
    const hasOne = "schema" in testCase;
    const hasMany = "schemas" in testCase;
    if (hasOne === hasMany) {
        throw new CaseFailure("a stream case needs exactly one of schema or schemas");
    }
    if (hasOne) {
        return loadSchema(suite, requireString(testCase, "schema", "case"));
    }
    return requireArray(testCase, "schemas", "case").map((entry) => {
        if (typeof entry !== "string") {
            throw new CaseFailure("schemas must hold strings");
        }
        return loadSchema(suite, entry);
    });
}

function exactlyOneOutcome(testCase: JsonObject): "expectedCanonical" | "problems" {
    const canonical = "expectedCanonical" in testCase;
    const problems = "problems" in testCase;
    if (canonical === problems) {
        throw new CaseFailure("a defaults case needs exactly one of expectedCanonical or problems");
    }
    return canonical ? "expectedCanonical" : "problems";
}

/** Builds the pattern harness schema of conformance/schema/README.md as a value tree. */
function harnessSchema(pattern: string): RiffleMap {
    const value = new RiffleMap([
        ["type", new RiffleString("string")],
        ["pattern", new RiffleString(pattern)],
    ]);
    return new RiffleMap([
        ["riffleSchema", new RiffleString("0.1.0")],
        [
            "root",
            new RiffleMap([
                ["type", new RiffleString("map")],
                ["keys", new RiffleMap([["value", value]])],
            ]),
        ],
    ]);
}

function stringList(testCase: JsonObject, field: string): string[] {
    return requireArray(testCase, field, "case").map((entry) => {
        if (typeof entry !== "string") {
            throw new CaseFailure(`${field} must hold strings`);
        }
        return entry;
    });
}

function runCase(suite: string, testCase: JsonObject): void {
    const expectation = testCase["expectation"] as string;
    const fields = FIELDS[expectation];
    if (fields === undefined) {
        throw new CaseFailure(`undefined expectation ${expectation}`);
    }
    checkFields(testCase, ["id", "expectation", ...fields.required], fields.optional, "case");
    switch (expectation) {
        case "schema-valid":
            loadSchema(suite, requireString(testCase, "schema", "case"));
            return;
        case "schema-invalid": {
            const expected = readExpected(testCase, false);
            try {
                loadSchema(suite, requireString(testCase, "schema", "case"));
            } catch (error) {
                if (error instanceof RiffleSchemaError) {
                    compareProblems(error.problems, expected);
                    return;
                }
                throw error;
            }
            throw new CaseFailure("the schema loaded, but problems were expected");
        }
        case "document": {
            const schema = loadSchema(suite, requireString(testCase, "schema", "case"));
            const document = parseOne(readFixture(suite, requireString(testCase, "input", "case")));
            compareProblems(schema.validate(document), readExpected(testCase, false));
            // Repeated validation with one schema gives identical results (§12).
            compareProblems(schema.validate(document), readExpected(testCase, false));
            return;
        }
        case "defaults": {
            const outcome = exactlyOneOutcome(testCase);
            const schema = loadSchema(suite, requireString(testCase, "schema", "case"));
            const document = parseOne(readFixture(suite, requireString(testCase, "input", "case")));
            if (outcome === "expectedCanonical") {
                const filled = schema.applyDefaults(document);
                const expected = readFixture(suite, requireString(testCase, "expectedCanonical", "case"));
                if (!bytesEqual(writeOneBytes(filled), expected)) {
                    throw new CaseFailure("canonical bytes after defaults differ");
                }
                return;
            }
            const expected = readExpected(testCase, false);
            try {
                schema.applyDefaults(document);
            } catch (error) {
                if (error instanceof RiffleValidationError) {
                    compareProblems(error.problems, expected);
                    return;
                }
                throw error;
            }
            throw new CaseFailure("defaults were applied, but problems were expected");
        }
        case "pattern-valid": {
            const pattern = requireString(testCase, "pattern", "case");
            const schema = RiffleSchema.fromDocument(harnessSchema(pattern));
            for (const text of stringList(testCase, "matches")) {
                const problems = schema.validate(new RiffleMap([["value", new RiffleString(text)]]));
                if (problems.length !== 0) {
                    throw new CaseFailure(`a matching text was rejected: ${problems.map(String).join("; ")}`);
                }
            }
            for (const text of stringList(testCase, "nonMatches")) {
                const problems = schema.validate(new RiffleMap([["value", new RiffleString(text)]]));
                compareProblems(problems, [{ category: "PATTERN_MISMATCH", path: "/value", line: undefined, document: undefined }]);
            }
            return;
        }
        case "pattern-invalid": {
            const pattern = requireString(testCase, "pattern", "case");
            try {
                RiffleSchema.fromDocument(harnessSchema(pattern));
            } catch (error) {
                if (error instanceof RiffleSchemaError) {
                    compareProblems(error.problems, [{ category: "INVALID_PATTERN", path: "/root/keys/value/pattern", line: undefined, document: undefined }]);
                    return;
                }
                throw error;
            }
            throw new CaseFailure("the pattern loaded, but INVALID_PATTERN was expected");
        }
        case "stream-document": {
            const selection = schemaSelection(suite, testCase);
            const documents = parse(readFixture(suite, requireString(testCase, "input", "case")));
            compareProblems(validateDocuments(documents, selection), readExpected(testCase, true));
            return;
        }
        case "stream-defaults": {
            const outcome = exactlyOneOutcome(testCase);
            const selection = schemaSelection(suite, testCase);
            const documents = parse(readFixture(suite, requireString(testCase, "input", "case")));
            if (outcome === "expectedCanonical") {
                const filled = applyDefaultsDocuments(documents, selection);
                const expected = readFixture(suite, requireString(testCase, "expectedCanonical", "case"));
                if (!bytesEqual(writeBytes(filled), expected)) {
                    throw new CaseFailure("canonical stream bytes after defaults differ");
                }
                return;
            }
            const expected = readExpected(testCase, true);
            try {
                applyDefaultsDocuments(documents, selection);
            } catch (error) {
                if (error instanceof RiffleStreamValidationError) {
                    compareProblems(error.problems, expected);
                    return;
                }
                throw error;
            }
            throw new CaseFailure("stream defaults were applied, but problems were expected");
        }
        case "stream-misconfigured": {
            const selection = schemaSelection(suite, testCase);
            const documents = parse(readFixture(suite, requireString(testCase, "input", "case")));
            try {
                validateDocuments(documents, selection);
            } catch (error) {
                if (error instanceof RiffleConfigurationError) {
                    return;
                }
                throw error;
            }
            throw new CaseFailure("the misconfigured schema list was accepted");
        }
    }
}

function main(): void {
    const args = parseArgs(process.argv.slice(2), join(repositoryRoot(), "conformance", "schema"));
    let cases: JsonObject[];
    try {
        cases = loadManifest(args.suite, ["schemaVersion", "cases"]);
    } catch (error) {
        if (error instanceof ManifestError) {
            process.stderr.write(`manifest rejected: ${error.message}\n`);
            process.exit(2);
        }
        throw error;
    }
    runCases("schema", args, cases, (testCase) => runCase(args.suite, testCase));
}

main();
