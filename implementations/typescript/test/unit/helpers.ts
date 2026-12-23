// Shared helpers for the unit tests.

import assert from "node:assert/strict";
import { RiffleParseError, parse, parseOne, writeOne, type RiffleMap, type RiffleOptions } from "../../src/index.js";

const encoder = new TextEncoder();

/** Encodes text as UTF-8 bytes. */
export function utf8(text: string): Uint8Array {
    return encoder.encode(text);
}

/** Concatenates byte chunks and strings (strings are UTF-8 encoded). */
export function bytes(...parts: (string | number[])[]): Uint8Array {
    const chunks = parts.map((p) => (typeof p === "string" ? encoder.encode(p) : Uint8Array.from(p)));
    const out = new Uint8Array(chunks.reduce((n, c) => n + c.length, 0));
    let at = 0;
    for (const chunk of chunks) {
        out.set(chunk, at);
        at += chunk.length;
    }
    return out;
}

function wellFormed(text: string): boolean {
    return !/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(text);
}

/** Asserts that parsing fails with exactly `category` at `line`, for both text and byte input. */
export function rejects(input: string | Uint8Array, category: string, line: number, options?: RiffleOptions): RiffleParseError {
    // Text with an unpaired surrogate has no UTF-8 form, so only the text input is checked then.
    const inputs: (string | Uint8Array)[] = typeof input !== "string" ? [input] : wellFormed(input) ? [input, utf8(input)] : [input];
    let last: RiffleParseError | undefined;
    for (const candidate of inputs) {
        try {
            parse(candidate, options);
        } catch (error) {
            assert.ok(error instanceof RiffleParseError, `expected RiffleParseError, got ${String(error)}`);
            assert.equal(error.category, category, `category for ${JSON.stringify(typeof input === "string" ? input : "<bytes>")}`);
            assert.equal(error.line, line, `line for ${JSON.stringify(typeof input === "string" ? input : "<bytes>")}`);
            assert.ok(error.column >= 1);
            last = error;
            continue;
        }
        assert.fail(`expected ${category} at line ${line} for ${JSON.stringify(typeof input === "string" ? input : "<bytes>")}`);
    }
    return last!;
}

/** Parses one document from text and checks that canonical output round-trips byte-identically. */
export function roundTrip(text: string, options?: RiffleOptions): RiffleMap {
    const document = parseOne(text, options);
    const canonical = writeOne(document, options);
    const reparsed = parseOne(canonical, options);
    assert.ok(reparsed.equals(document), "canonical output reparses to an equal tree");
    assert.equal(writeOne(reparsed, options), canonical, "canonical output is byte-idempotent");
    return document;
}

/** A small deterministic PRNG (mulberry32) for seeded generation. */
export function prng(seed: number): () => number {
    let a = seed >>> 0;
    return () => {
        a = (a + 0x6d2b79f5) >>> 0;
        let t = a;
        t = Math.imul(t ^ (t >>> 15), t | 1);
        t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
        return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
}
