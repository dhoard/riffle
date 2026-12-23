// Runs the shared language conformance suite (conformance/manifest.json) against this library.
// Usage: node dist/test/run-conformance.js [--suite DIR] [--json OUT] [-v]

import { join } from "node:path";
import {
    RiffleAccessError,
    RiffleError,
    RiffleParseError,
    RifflePath,
    parse,
    write,
    writeBytes,
    type RiffleMap,
    type RiffleValue,
} from "../src/index.js";
import {
    CaseFailure,
    ManifestError,
    buildTree,
    bytesEqual,
    checkFields,
    isObject,
    loadManifest,
    parseArgs,
    readFixture,
    readOptions,
    repositoryRoot,
    requireArray,
    requireInteger,
    requireString,
    runCases,
    type Json,
    type JsonObject,
} from "./support.js";

const ENCODINGS = ["UTF-8 with BOM", "invalid UTF-8"];
const KINDS = ["string", "null", "map", "array", "missing"];
const ACCESSORS = ["string", "integer32", "integer64", "decimal", "boolean", "map", "array", "null"];
const ACCESS_ERRORS = ["MISSING", "WRONG_KIND", "INVALID_FORMAT", "OUT_OF_RANGE", "INVALID_VALUE"];

const FIELDS: Record<string, { required: string[]; optional: string[] }> = {
    valid: { required: ["input", "expectedCanonical", "semantics"], optional: ["accessors", "options", "encoding"] },
    invalid: { required: ["input", "errorCategory", "errorLine"], optional: ["options", "encoding"] },
    write: { required: ["tree", "expectedCanonical"], optional: ["options"] },
    "write-invalid": { required: ["tree"], optional: ["options"] },
    "path-valid": { required: ["path", "segments"], optional: [] },
    "path-invalid": { required: ["path", "error"], optional: [] },
    "stream-valid": { required: ["input", "expectedCanonical", "documents"], optional: ["options", "encoding"] },
    "stream-invalid": { required: ["input", "errorCategory", "errorLine"], optional: ["options", "encoding"] },
    "stream-write": { required: ["trees", "expectedCanonical"], optional: ["options"] },
    "stream-write-invalid": { required: ["trees"], optional: ["options"] },
};

function readInput(suite: string, testCase: JsonObject): Uint8Array {
    const bytes = readFixture(suite, requireString(testCase, "input", "case"));
    if ("encoding" in testCase) {
        const encoding = testCase["encoding"];
        if (typeof encoding !== "string" || !ENCODINGS.includes(encoding)) {
            throw new CaseFailure("undefined encoding");
        }
        const hasBom = bytes.length >= 3 && bytes[0] === 0xef && bytes[1] === 0xbb && bytes[2] === 0xbf;
        if (encoding === "UTF-8 with BOM" && !hasBom) {
            throw new CaseFailure("the input is marked as starting with a BOM but does not");
        }
    }
    return bytes;
}

function checkSemantics(document: RiffleValue, assertions: Json[]): void {
    for (const assertion of assertions) {
        if (!isObject(assertion)) {
            throw new CaseFailure("a semantic assertion must be an object");
        }
        const kind = requireString(assertion, "kind", "semantic assertion");
        if (!KINDS.includes(kind)) {
            throw new CaseFailure(`undefined semantic kind ${kind}`);
        }
        checkFields(assertion, ["path", "kind"], kind === "string" ? ["value"] : [], "semantic assertion");
        const path = requireString(assertion, "path", "semantic assertion");
        if (kind === "missing") {
            try {
                document.get(path);
            } catch (error) {
                if (error instanceof RiffleAccessError && error.category === "MISSING") {
                    continue;
                }
                throw new CaseFailure(`${path}: expected MISSING, got ${String(error)}`);
            }
            throw new CaseFailure(`${path}: expected MISSING, but a value exists`);
        }
        const value = document.get(path);
        if (value.kind !== kind) {
            throw new CaseFailure(`${path}: expected kind ${kind}, got ${value.kind}`);
        }
        if (kind === "string") {
            const expected = requireString(assertion, "value", "semantic assertion");
            if (value.asString() !== expected) {
                throw new CaseFailure(`${path}: string value differs`);
            }
        }
    }
}

function readAs(value: RiffleValue, as: string): string | undefined {
    switch (as) {
        case "string":
            return value.asString();
        case "integer32":
            return String(value.asInt32());
        case "integer64":
            return value.asInt64().toString();
        case "decimal":
            return value.asDecimal().toString();
        case "boolean":
            return String(value.asBoolean());
        case "map":
            value.asMap();
            return undefined;
        case "array":
            value.asArray();
            return undefined;
        default:
            value.asNull();
            return undefined;
    }
}

function checkAccessors(document: RiffleValue, assertions: Json[]): void {
    for (const assertion of assertions) {
        if (!isObject(assertion)) {
            throw new CaseFailure("an accessor assertion must be an object");
        }
        checkFields(assertion, ["path", "as"], ["value", "error"], "accessor assertion");
        const path = requireString(assertion, "path", "accessor assertion");
        const as = requireString(assertion, "as", "accessor assertion");
        if (!ACCESSORS.includes(as)) {
            throw new CaseFailure(`undefined accessor ${as}`);
        }
        if ("value" in assertion && "error" in assertion) {
            throw new CaseFailure("an accessor assertion has both value and error");
        }
        if ("error" in assertion) {
            const expected = requireString(assertion, "error", "accessor assertion");
            if (!ACCESS_ERRORS.includes(expected)) {
                throw new CaseFailure(`undefined access category ${expected}`);
            }
            try {
                readAs(document.get(path), as);
            } catch (error) {
                if (error instanceof RiffleAccessError && error.category === expected) {
                    continue;
                }
                throw new CaseFailure(`${path} as ${as}: expected ${expected}, got ${String(error)}`);
            }
            throw new CaseFailure(`${path} as ${as}: expected ${expected}, but the read succeeded`);
        }
        const actual = readAs(document.get(path), as);
        if ("value" in assertion) {
            const expected = requireString(assertion, "value", "accessor assertion");
            if (actual !== expected) {
                throw new CaseFailure(`${path} as ${as}: expected ${expected}, got ${String(actual)}`);
            }
        } else if (actual !== undefined && !["map", "array", "null"].includes(as)) {
            throw new CaseFailure(`${path} as ${as}: an assertion needs a value or an error`);
        }
    }
}

function checkCanonical(suite: string, testCase: JsonObject, documents: RiffleMap[], options: { maxDepth?: number }): void {
    const expected = readFixture(suite, requireString(testCase, "expectedCanonical", "case"));
    const written = writeBytes(documents, options);
    if (!bytesEqual(written, expected)) {
        throw new CaseFailure("canonical bytes differ");
    }
    const reparsed = parse(written, options);
    if (reparsed.length !== documents.length) {
        throw new CaseFailure("the canonical output reparses to a different number of documents");
    }
    for (let i = 0; i < documents.length; i++) {
        if (!reparsed[i]!.equals(documents[i]!)) {
            throw new CaseFailure("the canonical output reparses to a different value");
        }
    }
    if (!bytesEqual(writeBytes(reparsed, options), written)) {
        throw new CaseFailure("canonical output is not byte-idempotent");
    }
}

function expectParseError(suite: string, testCase: JsonObject, options: { maxDepth?: number }): void {
    const category = requireString(testCase, "errorCategory", "case");
    const line = requireInteger(testCase, "errorLine", "case");
    const input = readInput(suite, testCase);
    try {
        parse(input, options);
    } catch (error) {
        if (!(error instanceof RiffleParseError)) {
            throw error;
        }
        if (error.category !== category || error.line !== line) {
            throw new CaseFailure(`expected ${category} at line ${line}, got ${error.category} at line ${error.line}`);
        }
        return;
    }
    throw new CaseFailure(`expected ${category} at line ${line}, but the input parsed`);
}

function expectRefusal(build: () => RiffleValue[], options: { maxDepth?: number }): void {
    let output: string;
    try {
        output = write(build(), options);
    } catch (error) {
        if (error instanceof RiffleError || error instanceof CaseFailure) {
            if (error instanceof CaseFailure) {
                throw error;
            }
            return;
        }
        throw error;
    }
    throw new CaseFailure(`expected the tree to be refused, but it was written (${output.length} characters)`);
}

function runCase(suite: string, testCase: JsonObject): void {
    const expectation = testCase["expectation"] as string;
    const fields = FIELDS[expectation];
    if (fields === undefined) {
        throw new CaseFailure(`undefined expectation ${expectation}`);
    }
    checkFields(testCase, ["id", "expectation", ...fields.required], fields.optional, "case");
    const options = readOptions(testCase);
    switch (expectation) {
        case "valid": {
            const documents = parse(readInput(suite, testCase), options);
            if (documents.length !== 1) {
                throw new CaseFailure(`expected one document, got ${documents.length}`);
            }
            checkCanonical(suite, testCase, documents, options);
            checkSemantics(documents[0]!, requireArray(testCase, "semantics", "case"));
            if ("accessors" in testCase) {
                checkAccessors(documents[0]!, requireArray(testCase, "accessors", "case"));
            }
            return;
        }
        case "invalid":
        case "stream-invalid":
            expectParseError(suite, testCase, options);
            return;
        case "write":
        case "stream-write": {
            const trees = expectation === "write" ? [buildTree(testCase["tree"]!)] : requireArray(testCase, "trees", "case").map(buildTree);
            const expected = readFixture(suite, requireString(testCase, "expectedCanonical", "case"));
            const written = writeBytes(trees, options);
            if (!bytesEqual(written, expected)) {
                throw new CaseFailure("canonical bytes differ");
            }
            const reparsed = parse(written, options);
            if (reparsed.length !== trees.length || reparsed.some((doc, i) => !doc.equals(trees[i]!))) {
                throw new CaseFailure("the written bytes reparse to a different value");
            }
            return;
        }
        case "write-invalid":
            expectRefusal(() => [buildTree(testCase["tree"]!)], options);
            return;
        case "stream-write-invalid":
            expectRefusal(() => requireArray(testCase, "trees", "case").map(buildTree), options);
            return;
        case "path-valid": {
            const text = requireString(testCase, "path", "case");
            const path = RifflePath.parse(text);
            const segments = requireArray(testCase, "segments", "case");
            if (segments.length !== path.segments.length) {
                throw new CaseFailure("segment count differs");
            }
            segments.forEach((segment, i) => {
                if (!isObject(segment)) {
                    throw new CaseFailure("a segment must be an object");
                }
                const actual = path.segments[i]!;
                if ("key" in segment) {
                    checkFields(segment, ["key"], [], "segment");
                    if (!("key" in actual) || actual.key !== segment["key"]) {
                        throw new CaseFailure(`segment ${i} differs`);
                    }
                } else {
                    checkFields(segment, ["index"], [], "segment");
                    if (!("index" in actual) || String(actual.index) !== segment["index"]) {
                        throw new CaseFailure(`segment ${i} differs`);
                    }
                }
            });
            if (path.toString() !== text) {
                throw new CaseFailure("the path does not render back to the same text");
            }
            return;
        }
        case "path-invalid": {
            const expected = requireString(testCase, "error", "case");
            if (expected !== "INVALID_PATH" && expected !== "OUT_OF_RANGE") {
                throw new CaseFailure(`undefined path error ${expected}`);
            }
            try {
                RifflePath.parse(requireString(testCase, "path", "case"));
            } catch (error) {
                if (error instanceof RiffleAccessError && error.category === expected) {
                    return;
                }
                throw new CaseFailure(`expected ${expected}, got ${String(error)}`);
            }
            throw new CaseFailure(`expected ${expected}, but the path parsed`);
        }
        case "stream-valid": {
            const documents = parse(readInput(suite, testCase), options);
            const expectations = requireArray(testCase, "documents", "case");
            if (expectations.length === 0) {
                throw new CaseFailure("documents must be non-empty");
            }
            if (documents.length !== expectations.length) {
                throw new CaseFailure(`expected ${expectations.length} documents, got ${documents.length}`);
            }
            checkCanonical(suite, testCase, documents, options);
            expectations.forEach((entry, i) => {
                if (!isObject(entry)) {
                    throw new CaseFailure("a document expectation must be an object");
                }
                checkFields(entry, [], ["semantics", "accessors"], "document expectation");
                if ("semantics" in entry) {
                    checkSemantics(documents[i]!, requireArray(entry, "semantics", "document expectation"));
                }
                if ("accessors" in entry) {
                    checkAccessors(documents[i]!, requireArray(entry, "accessors", "document expectation"));
                }
            });
            return;
        }
    }
}

function main(): void {
    const args = parseArgs(process.argv.slice(2), join(repositoryRoot(), "conformance"));
    let cases: JsonObject[];
    try {
        cases = loadManifest(args.suite, ["schemaVersion", "description", "defaultEncoding", "defaultLineEndings", "cases"]);
    } catch (error) {
        if (error instanceof ManifestError) {
            process.stderr.write(`manifest rejected: ${error.message}\n`);
            process.exit(2);
        }
        throw error;
    }
    runCases("language", args, cases, (testCase) => runCase(args.suite, testCase));
}

main();
