// The stream check of LANGUAGE_SPEC.md §9.2: strict UTF-8 (or unpaired surrogates in text), then a
// lone CR, then a misplaced U+FEFF, each pass over the whole stream, before any line is read.

import { RiffleParseError } from "./errors.js";

/** Counts the code points of `text` between `start` and `end` (UTF-16 indexes). */
export function codePointCount(text: string, start = 0, end = text.length): number {
    let count = 0;
    for (let i = start; i < end; i++) {
        const c = text.charCodeAt(i);
        if (c >= 0xd800 && c <= 0xdbff && i + 1 < end) {
            const d = text.charCodeAt(i + 1);
            if (d >= 0xdc00 && d <= 0xdfff) {
                i++;
            }
        }
        count++;
    }
    return count;
}

/** Returns the 1-based line and code-point column of UTF-16 index `index` in `text`. */
export function positionOf(text: string, index: number): { line: number; column: number } {
    let line = 1;
    let lineStart = 0;
    for (let i = 0; i < index; i++) {
        if (text.charCodeAt(i) === 0x0a) {
            line++;
            lineStart = i + 1;
        }
    }
    return { line, column: codePointCount(text, lineStart, index) + 1 };
}

/** Validates strict UTF-8 and reports the line of the first malformed sequence. */
function checkUtf8(bytes: Uint8Array): void {
    let line = 1;
    let column = 1;
    let i = 0;
    const n = bytes.length;
    const fail = (): never => {
        throw new RiffleParseError("INVALID_UTF8", line, column, "malformed UTF-8");
    };
    while (i < n) {
        const b = bytes[i]!;
        if (b < 0x80) {
            if (b === 0x0a) {
                line++;
                column = 1;
            } else {
                column++;
            }
            i++;
            continue;
        }
        let need: number;
        let lower = 0x80;
        let upper = 0xbf;
        if (b >= 0xc2 && b <= 0xdf) {
            need = 1;
        } else if (b >= 0xe0 && b <= 0xef) {
            need = 2;
            if (b === 0xe0) {
                lower = 0xa0; // no overlongs
            } else if (b === 0xed) {
                upper = 0x9f; // no encoded surrogates
            }
        } else if (b >= 0xf0 && b <= 0xf4) {
            need = 3;
            if (b === 0xf0) {
                lower = 0x90; // no overlongs
            } else if (b === 0xf4) {
                upper = 0x8f; // nothing above U+10FFFF
            }
        } else {
            fail();
            return;
        }
        for (let k = 1; k <= need; k++) {
            if (i + k >= n) {
                fail();
            }
            const c = bytes[i + k]!;
            const lo = k === 1 ? lower : 0x80;
            const hi = k === 1 ? upper : 0xbf;
            if (c < lo || c > hi) {
                fail();
            }
        }
        i += need + 1;
        column++;
    }
}

/** Reports the first unpaired surrogate code unit in host text as INVALID_UTF8. */
function checkSurrogates(text: string): void {
    for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i);
        if (c >= 0xd800 && c <= 0xdbff) {
            const d = i + 1 < text.length ? text.charCodeAt(i + 1) : 0;
            if (d >= 0xdc00 && d <= 0xdfff) {
                i++;
                continue;
            }
        } else if (c < 0xdc00 || c > 0xdfff) {
            continue;
        }
        const { line, column } = positionOf(text, i);
        throw new RiffleParseError("INVALID_UTF8", line, column, "unpaired surrogate");
    }
}

/**
 * Decodes `input` and applies the three document-level passes in order. Returns the text with a
 * leading byte-order mark removed; line numbers are unaffected by that removal.
 */
export function decodeAndCheck(input: string | Uint8Array): string {
    let text: string;
    if (typeof input === "string") {
        checkSurrogates(input);
        text = input;
    } else if (input instanceof Uint8Array) {
        checkUtf8(input);
        text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(input);
    } else {
        throw new TypeError("Riffle input must be a string or a Uint8Array");
    }
    for (let i = text.indexOf("\r"); i >= 0; i = text.indexOf("\r", i + 1)) {
        if (i + 1 >= text.length || text.charCodeAt(i + 1) !== 0x0a) {
            const { line, column } = positionOf(text, i);
            throw new RiffleParseError("INVALID_LINE_ENDING", line, column, "a carriage return is not followed by a line feed");
        }
    }
    const bom = text.indexOf("﻿", 1);
    if (bom >= 1) {
        const { line, column } = positionOf(text, bom);
        throw new RiffleParseError("INVALID_CHARACTER", line, column, "U+FEFF is allowed only as the first character");
    }
    return text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
}
