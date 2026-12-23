// Shared helpers for the conformance runners: strict manifest field checks, value trees, and paths.

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { RiffleArray, RiffleMap, RiffleNull, RiffleString, type RiffleValue } from "../src/index.js";

/** A manifest that a runner must reject as a whole (exit status 2). */
export class ManifestError extends Error {}

/** A case failure with a human-readable reason. */
export class CaseFailure extends Error {
    override name = "CaseFailure";
}

export type Json = null | boolean | number | string | Json[] | { [key: string]: Json };
export type JsonObject = { [key: string]: Json };

/** The repository root, found from this compiled file at `dist/test/support.js`. */
export function repositoryRoot(): string {
    return resolve(dirname(fileURLToPath(import.meta.url)), "..", "..", "..", "..");
}

export function isObject(value: Json | undefined): value is JsonObject {
    return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** Fails unless `object` holds every required field and no field outside required and optional. */
export function checkFields(object: JsonObject, required: readonly string[], optional: readonly string[], what: string): void {
    for (const field of required) {
        if (!(field in object)) {
            throw new CaseFailure(`${what} is missing field ${field}`);
        }
    }
    for (const field of Object.keys(object)) {
        if (!required.includes(field) && !optional.includes(field)) {
            throw new CaseFailure(`${what} has undefined field ${field}`);
        }
    }
}

export function requireString(object: JsonObject, field: string, what: string): string {
    const value = object[field];
    if (typeof value !== "string") {
        throw new CaseFailure(`${what} field ${field} must be a string`);
    }
    return value;
}

export function requireArray(object: JsonObject, field: string, what: string): Json[] {
    const value = object[field];
    if (!Array.isArray(value)) {
        throw new CaseFailure(`${what} field ${field} must be an array`);
    }
    return value;
}

export function requireInteger(object: JsonObject, field: string, what: string): number {
    const value = object[field];
    if (typeof value !== "number" || !Number.isInteger(value)) {
        throw new CaseFailure(`${what} field ${field} must be an integer`);
    }
    return value;
}

/** Reads the `options` field: only `maxDepth`, an integer from 0 to 256. */
export function readOptions(testCase: JsonObject): { maxDepth?: number } {
    if (!("options" in testCase)) {
        return {};
    }
    const options = testCase["options"];
    if (!isObject(options)) {
        throw new CaseFailure("options must be an object");
    }
    checkFields(options, [], ["maxDepth"], "options");
    if (!("maxDepth" in options)) {
        return {};
    }
    const maxDepth = requireInteger(options, "maxDepth", "options");
    if (maxDepth < 0 || maxDepth > 256) {
        throw new CaseFailure("options.maxDepth must be from 0 to 256");
    }
    return { maxDepth };
}

/** Reads a fixture file relative to a suite directory, rejecting paths that leave it. */
export function readFixture(suite: string, relative: string): Uint8Array {
    if (relative.includes("\\") || relative.startsWith("/") || relative.split("/").includes("..")) {
        throw new CaseFailure(`fixture path must be relative and use '/' separators: ${relative}`);
    }
    return new Uint8Array(readFileSync(join(suite, ...relative.split("/"))));
}

/** Builds a value tree from the manifest notation. */
export function buildTree(node: Json): RiffleValue {
    if (typeof node === "string") {
        return new RiffleString(node);
    }
    if (!isObject(node)) {
        throw new CaseFailure("a tree node must be a string or an object");
    }
    const fields = Object.keys(node);
    if (fields.length !== 1) {
        throw new CaseFailure("a tree object must have exactly one field");
    }
    const field = fields[0]!;
    const body = node[field]!;
    if (field === "null") {
        if (body !== true) {
            throw new CaseFailure("a null tree node must be {\"null\": true}");
        }
        return new RiffleNull();
    }
    if (field === "map") {
        if (!Array.isArray(body)) {
            throw new CaseFailure("a map tree node holds an array of pairs");
        }
        const seen = new Set<string>();
        const entries: [string, RiffleValue][] = [];
        for (const pair of body) {
            if (!Array.isArray(pair) || pair.length !== 2 || typeof pair[0] !== "string") {
                throw new CaseFailure("a map tree entry must be a [key, value] pair");
            }
            if (seen.has(pair[0])) {
                throw new CaseFailure("a map tree repeats a key; the manifest is malformed");
            }
            seen.add(pair[0]);
            entries.push([pair[0], buildTree(pair[1]!)]);
        }
        return new RiffleMap(entries);
    }
    if (field === "array") {
        if (!Array.isArray(body)) {
            throw new CaseFailure("an array tree node holds an array");
        }
        return new RiffleArray(body.map(buildTree));
    }
    throw new CaseFailure(`undefined tree field ${field}`);
}

/** Decodes canonical bytes strictly for comparison and messages. */
export function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
    if (a.length !== b.length) {
        return false;
    }
    for (let i = 0; i < a.length; i++) {
        if (a[i] !== b[i]) {
            return false;
        }
    }
    return true;
}

export interface RunnerArgs {
    suite: string;
    verbose: boolean;
    json: string | undefined;
}

/** Parses `--suite DIR`, `--json OUT`, and `-v`. */
export function parseArgs(argv: readonly string[], defaultSuite: string): RunnerArgs {
    const args: RunnerArgs = { suite: defaultSuite, verbose: false, json: undefined };
    for (let i = 0; i < argv.length; i++) {
        const arg = argv[i]!;
        if (arg === "--suite" && i + 1 < argv.length) {
            args.suite = resolve(argv[++i]!);
        } else if (arg === "--json" && i + 1 < argv.length) {
            args.json = resolve(argv[++i]!);
        } else if (arg === "-v" || arg === "--verbose") {
            args.verbose = true;
        } else {
            process.stderr.write(`usage: [--suite DIR] [--json OUT] [-v]\nunknown argument: ${arg}\n`);
            process.exit(2);
        }
    }
    return args;
}

/** Loads a manifest and validates its top-level fields. */
export function loadManifest(suite: string, topLevel: readonly string[]): JsonObject[] {
    let manifest: Json;
    try {
        manifest = JSON.parse(readFileSync(join(suite, "manifest.json"), "utf-8")) as Json;
    } catch (error) {
        throw new ManifestError(`cannot read manifest: ${(error as Error).message}`);
    }
    if (!isObject(manifest)) {
        throw new ManifestError("the manifest must be a JSON object");
    }
    for (const field of Object.keys(manifest)) {
        if (!topLevel.includes(field)) {
            throw new ManifestError(`the manifest has undefined top-level field ${field}`);
        }
    }
    if (manifest["schemaVersion"] !== 1) {
        throw new ManifestError("the manifest schemaVersion must be 1");
    }
    const cases = manifest["cases"];
    if (!Array.isArray(cases)) {
        throw new ManifestError("the manifest cases must be an array");
    }
    const ids = new Set<string>();
    const result: JsonObject[] = [];
    for (const entry of cases) {
        if (!isObject(entry) || typeof entry["id"] !== "string" || typeof entry["expectation"] !== "string") {
            throw new ManifestError("every case must be an object with a string id and expectation");
        }
        if (ids.has(entry["id"])) {
            throw new ManifestError(`duplicate case id ${entry["id"]}`);
        }
        ids.add(entry["id"]);
        result.push(entry);
    }
    return result;
}

/** Runs every case, prints the summary line the build greps for, and exits with 0, 1, or 2. */
export function runCases(
    label: string,
    args: RunnerArgs,
    cases: readonly JsonObject[],
    runOne: (testCase: JsonObject) => void,
): never {
    const failures: { id: string; reason: string }[] = [];
    for (const testCase of cases) {
        try {
            runOne(testCase);
        } catch (error) {
            const reason = error instanceof Error ? `${error.name}: ${error.message}` : String(error);
            failures.push({ id: testCase["id"] as string, reason });
        }
    }
    const passed = cases.length - failures.length;
    for (const failure of failures) {
        process.stdout.write(`FAIL ${failure.id}${args.verbose ? `: ${failure.reason}` : ""}\n`);
    }
    process.stdout.write(`${label} conformance: ${passed}/${cases.length} passed\n`);
    if (args.json !== undefined) {
        writeFileSync(args.json, JSON.stringify({ suite: label, total: cases.length, passed, failures }, null, 2) + "\n");
    }
    process.exit(failures.length === 0 ? 0 : 1);
}
