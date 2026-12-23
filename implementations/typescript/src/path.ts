// Absolute paths of LANGUAGE_SPEC.md §10.1.

import { RiffleAccessError } from "./errors.js";

/** One path segment: a map key or a zero-based array index. */
export type PathSegment = { readonly key: string } | { readonly index: number };

/** The largest addressable array index (LANGUAGE_SPEC.md §10.1). */
export const MAX_PATH_INDEX = 2147483647;

const MAX_INDEX_TEXT = "2147483647";

/** Returns whether `text` matches the key alphabet `[A-Za-z0-9_][A-Za-z0-9_.-]*` of §6.2. */
export function isValidKey(text: string): boolean {
    if (text.length === 0) {
        return false;
    }
    for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i);
        const alnum = (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) || c === 0x5f;
        if (alnum) {
            continue;
        }
        if (i > 0 && (c === 0x2e || c === 0x2d)) {
            continue;
        }
        return false;
    }
    return true;
}

/**
 * An absolute path: a sequence of key and index segments relative to some value. Paths are
 * immutable; `child` and `index` return new paths.
 */
export class RifflePath {
    /** The root path `/`. */
    static readonly ROOT: RifflePath = new RifflePath([]);

    readonly segments: readonly PathSegment[];

    private constructor(segments: readonly PathSegment[]) {
        this.segments = Object.freeze(segments.slice());
    }

    /** Builds a path from segments. Keys are not checked here; rendering quotes invalid keys. */
    static of(segments: readonly PathSegment[]): RifflePath {
        for (const segment of segments) {
            if ("index" in segment) {
                if (!Number.isSafeInteger(segment.index) || segment.index < 0) {
                    throw new RiffleAccessError("INVALID_PATH", "an index segment must be a nonnegative integer");
                }
                if (segment.index > MAX_PATH_INDEX) {
                    throw new RiffleAccessError("OUT_OF_RANGE", "an index segment exceeds 2147483647");
                }
            }
        }
        return segments.length === 0 ? RifflePath.ROOT : new RifflePath(segments);
    }

    /**
     * Parses the textual absolute path syntax of §10.1. The whole text is validated before it is
     * used; the leftmost fault decides between `INVALID_PATH` and `OUT_OF_RANGE`.
     */
    static parse(text: string): RifflePath {
        const invalid = (): RiffleAccessError => new RiffleAccessError("INVALID_PATH", "not an addressable absolute path");
        if (typeof text !== "string" || text.length === 0 || text.charCodeAt(0) !== 0x2f) {
            throw invalid();
        }
        if (text === "/") {
            return RifflePath.ROOT;
        }
        const segments: PathSegment[] = [];
        let i = 1;
        const n = text.length;
        while (true) {
            // member = key { index }
            const keyStart = i;
            while (i < n && text.charCodeAt(i) !== 0x2f && text.charCodeAt(i) !== 0x5b) {
                i++;
            }
            const key = text.slice(keyStart, i);
            if (!isValidKey(key)) {
                throw invalid();
            }
            segments.push({ key });
            while (i < n && text.charCodeAt(i) === 0x5b) {
                const close = text.indexOf("]", i + 1);
                if (close < 0) {
                    throw invalid();
                }
                const digits = text.slice(i + 1, close);
                if (!isIndexText(digits)) {
                    throw invalid();
                }
                if (digits.length > MAX_INDEX_TEXT.length || (digits.length === MAX_INDEX_TEXT.length && digits > MAX_INDEX_TEXT)) {
                    throw new RiffleAccessError("OUT_OF_RANGE", "a path index exceeds 2147483647");
                }
                segments.push({ index: Number(digits) });
                i = close + 1;
            }
            if (i === n) {
                break;
            }
            if (text.charCodeAt(i) !== 0x2f) {
                throw invalid();
            }
            i++;
            if (i === n) {
                throw invalid(); // trailing slash
            }
        }
        return new RifflePath(segments);
    }

    /** Returns this path extended with a key segment. */
    child(key: string): RifflePath {
        return new RifflePath([...this.segments, { key }]);
    }

    /** Returns this path extended with an index segment. */
    index(index: number): RifflePath {
        return new RifflePath([...this.segments, { index }]);
    }

    /** Returns this path followed by every segment of `other`. */
    concat(other: RifflePath): RifflePath {
        if (other.segments.length === 0) {
            return this;
        }
        if (this.segments.length === 0) {
            return other;
        }
        return new RifflePath([...this.segments, ...other.segments]);
    }

    /** Returns whether both paths have equal segments. */
    equals(other: RifflePath): boolean {
        if (this.segments.length !== other.segments.length) {
            return false;
        }
        for (let i = 0; i < this.segments.length; i++) {
            const a = this.segments[i]!;
            const b = other.segments[i]!;
            if ("key" in a) {
                if (!("key" in b) || a.key !== b.key) {
                    return false;
                }
            } else if (!("index" in b) || a.index !== b.index) {
                return false;
            }
        }
        return true;
    }

    /**
     * Renders the canonical text. A key outside the key alphabet is rendered quoted, which is
     * diagnostic-only display syntax (§10.1); a path that starts with an index renders as `/[0]`.
     */
    toString(): string {
        if (this.segments.length === 0) {
            return "/";
        }
        let out = "";
        let first = true;
        for (const segment of this.segments) {
            if ("key" in segment) {
                out += "/" + (isValidKey(segment.key) ? segment.key : quoteKey(segment.key));
            } else {
                if (first) {
                    out += "/";
                }
                out += `[${segment.index}]`;
            }
            first = false;
        }
        return out;
    }
}

function isIndexText(digits: string): boolean {
    if (digits.length === 0) {
        return false;
    }
    if (digits === "0") {
        return true;
    }
    const c0 = digits.charCodeAt(0);
    if (c0 < 0x31 || c0 > 0x39) {
        return false;
    }
    for (let i = 1; i < digits.length; i++) {
        const c = digits.charCodeAt(i);
        if (c < 0x30 || c > 0x39) {
            return false;
        }
    }
    return true;
}

/** Renders a key as a canonical escaped string (§11.2 escape table) for diagnostic display. */
export function quoteKey(key: string): string {
    return '"' + escapeString(key) + '"';
}

/** Applies the canonical escape table of LANGUAGE_SPEC.md §11.2. */
export function escapeString(text: string): string {
    let out = "";
    for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i);
        switch (c) {
            case 0x5c:
                out += "\\\\";
                break;
            case 0x22:
                out += '\\"';
                break;
            case 0x0a:
                out += "\\n";
                break;
            case 0x0d:
                out += "\\r";
                break;
            case 0x09:
                out += "\\t";
                break;
            case 0x08:
                out += "\\b";
                break;
            case 0x0c:
                out += "\\f";
                break;
            default:
                if (c < 0x20 || c === 0x7f || c === 0xfeff) {
                    out += "\\u" + c.toString(16).toUpperCase().padStart(4, "0");
                } else {
                    out += text[i];
                }
        }
    }
    return out;
}
