// The line-oriented parser of LANGUAGE_SPEC.md §9: a three-mode scanner (normal, block comment,
// heredoc) with a context stack. Faults are met in the order of §9.2 and reported at the line §10
// gives for each category.

import { codePointCount, decodeAndCheck } from "./decode.js";
import { RiffleConfigurationError, RiffleDocumentCountError, RiffleParseError, type ParseErrorCategory } from "./errors.js";
import { RiffleArray, RiffleMap, RiffleNull, RiffleString, type RiffleValue } from "./model.js";
import { RifflePath, isValidKey } from "./path.js";

/** The portable nesting limit of LANGUAGE_SPEC.md §12. */
export const MAX_DEPTH = 256;

/** Host options shared by parsing, writing, schema loading, validation, and defaults. */
export interface RiffleOptions {
    /** A nesting limit from 0 to 256; the portable limit 256 applies when omitted (§12). */
    readonly maxDepth?: number | undefined;
}

/** Returns the nesting limit in effect for `options`, rejecting a limit outside 0 to 256. */
export function resolveMaxDepth(options: RiffleOptions | undefined): number {
    const value = options?.maxDepth;
    if (value === undefined) {
        return MAX_DEPTH;
    }
    if (typeof value !== "number" || !Number.isInteger(value) || value < 0 || value > MAX_DEPTH) {
        throw new RiffleConfigurationError(`maxDepth must be an integer from 0 to ${MAX_DEPTH}`);
    }
    return value;
}

function isHws(c: number): boolean {
    return c === 0x20 || c === 0x09;
}

function isControl(c: number): boolean {
    return c < 0x20 || c === 0x7f;
}

function isIntroducer(c: number): boolean {
    // = " ~ { [ <
    return c === 0x3d || c === 0x22 || c === 0x7e || c === 0x7b || c === 0x5b || c === 0x3c;
}

function isDelimiterStart(c: number): boolean {
    return (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) || c === 0x5f;
}

function isDelimiterChar(c: number): boolean {
    return isDelimiterStart(c) || (c >= 0x30 && c <= 0x39);
}

function hexValue(c: number): number {
    if (c >= 0x30 && c <= 0x39) {
        return c - 0x30;
    }
    if (c >= 0x41 && c <= 0x46) {
        return c - 0x41 + 10;
    }
    if (c >= 0x61 && c <= 0x66) {
        return c - 0x61 + 10;
    }
    return -1;
}

interface Frame {
    readonly kind: "map" | "array";
    readonly entries: [string, RiffleValue | undefined][];
    readonly items: (RiffleValue | undefined)[];
    readonly keys: Set<string>;
    readonly line: number;
    readonly column: number;
    readonly path: RifflePath;
    readonly depth: number;
    /** Where the finished collection goes in the parent frame (an entry or item index). */
    readonly slot: number;
}

function newFrame(kind: "map" | "array", line: number, column: number, path: RifflePath, depth: number, slot: number): Frame {
    return { kind, entries: [], items: [], keys: new Set(), line, column, path, depth, slot };
}

function finishFrame(frame: Frame): RiffleValue {
    const metadata = { location: { line: frame.line, column: frame.column }, path: frame.path };
    if (frame.kind === "map") {
        return new RiffleMap(frame.entries as [string, RiffleValue][], metadata);
    }
    return new RiffleArray(frame.items as RiffleValue[], metadata);
}

class Parser {
    private readonly lines: string[];
    private readonly maxDepth: number;
    private readonly documents: RiffleMap[] = [];
    private stack: Frame[] = [];
    private explicitStarted = false;
    private index = 0;

    constructor(text: string, maxDepth: number) {
        const lines = text.split("\n");
        for (let i = 0; i < lines.length; i++) {
            const line = lines[i]!;
            // The stream check guarantees that every CR is followed by LF, so it ends the line.
            if (line.length > 0 && line.charCodeAt(line.length - 1) === 0x0d) {
                lines[i] = line.slice(0, -1);
            }
        }
        // A final line terminator does not start another line.
        if (lines.length > 1 && lines[lines.length - 1] === "") {
            lines.pop();
        }
        this.lines = lines;
        this.maxDepth = maxDepth;
        this.stack = [newFrame("map", 1, 1, RifflePath.ROOT, 0, -1)];
    }

    private fail(category: ParseErrorCategory, lineIndex: number, at: number, detail: string): never {
        const line = this.lines[lineIndex] ?? "";
        throw new RiffleParseError(category, lineIndex + 1, codePointCount(line, 0, Math.min(at, line.length)) + 1, detail);
    }

    parse(): RiffleMap[] {
        const lines = this.lines;
        while (this.index < lines.length) {
            const lineIndex = this.index;
            const line = lines[lineIndex]!;
            this.index++;
            let start = 0;
            let end = line.length;
            while (start < end && isHws(line.charCodeAt(start))) {
                start++;
            }
            while (end > start && isHws(line.charCodeAt(end - 1))) {
                end--;
            }
            if (start === end) {
                continue; // blank line
            }
            const c = line.charCodeAt(start);
            if (c === 0x23) {
                continue; // line comment, including one that starts with #/
            }
            if (c === 0x2f && line.charCodeAt(start + 1) === 0x23) {
                this.skipBlockComment(lineIndex);
                continue;
            }
            if (end - start === 3 && line.startsWith("---", start)) {
                this.separator(lineIndex, start);
                continue;
            }
            if (c === 0x7d || c === 0x5d) {
                this.closer(lineIndex, line, start, end);
                continue;
            }
            const top = this.stack[this.stack.length - 1]!;
            if (top.kind === "map") {
                this.entry(top, lineIndex, line, start, end);
            } else {
                if (!isIntroducer(c)) {
                    this.fail("INVALID_VALUE", lineIndex, start, "an array element must start with a value introducer");
                }
                this.value(top, undefined, lineIndex, line, start, end);
            }
        }
        if (this.stack.length > 1) {
            const innermost = this.stack[this.stack.length - 1]!;
            throw new RiffleParseError("UNCLOSED_COLLECTION", innermost.line, innermost.column, "the stream ended inside a collection");
        }
        this.documents.push(finishFrame(this.stack[0]!) as RiffleMap);
        return this.documents;
    }

    private skipBlockComment(openerIndex: number): void {
        let depth = 1;
        const lines = this.lines;
        while (this.index < lines.length) {
            const line = lines[this.index]!;
            this.index++;
            let start = 0;
            let end = line.length;
            while (start < end && isHws(line.charCodeAt(start))) {
                start++;
            }
            while (end > start && isHws(line.charCodeAt(end - 1))) {
                end--;
            }
            if (line.startsWith("/#", start)) {
                depth++;
            } else if (end - start === 2 && line.startsWith("#/", start)) {
                depth--;
                if (depth === 0) {
                    return;
                }
            }
        }
        const opener = lines[openerIndex]!;
        let column = 0;
        while (isHws(opener.charCodeAt(column))) {
            column++;
        }
        this.fail("UNCLOSED_COMMENT", openerIndex, column, "the stream ended inside a block comment");
    }

    private separator(lineIndex: number, start: number): void {
        if (this.stack.length > 1) {
            this.fail("UNEXPECTED_SEPARATOR", lineIndex, start, "a document separator cannot appear inside a collection");
        }
        const root = this.stack[0]!;
        if (this.explicitStarted || root.entries.length > 0) {
            this.documents.push(finishFrame(root) as RiffleMap);
        }
        this.explicitStarted = true;
        this.stack = [newFrame("map", lineIndex + 1, 1, RifflePath.ROOT, 0, -1)];
    }

    private closer(lineIndex: number, line: string, start: number, end: number): void {
        if (this.stack.length === 1) {
            this.fail("UNEXPECTED_CLOSER", lineIndex, start, "a closing delimiter has no open collection");
        }
        const top = this.stack[this.stack.length - 1]!;
        const wanted = top.kind === "map" ? 0x7d : 0x5d;
        if (line.charCodeAt(start) !== wanted) {
            this.fail("MISMATCHED_CLOSER", lineIndex, start, "the closing delimiter does not match the open collection");
        }
        if (end - start > 1) {
            this.fail("TRAILING_TOKENS", lineIndex, this.skipHws(line, start + 1, end), "text follows a closing delimiter");
        }
        this.stack.pop();
        const parent = this.stack[this.stack.length - 1]!;
        const value = finishFrame(top);
        if (parent.kind === "map") {
            parent.entries[top.slot]![1] = value;
        } else {
            parent.items[top.slot] = value;
        }
    }

    private skipHws(line: string, from: number, end: number): number {
        let i = from;
        while (i < end && isHws(line.charCodeAt(i))) {
            i++;
        }
        return i;
    }

    private entry(frame: Frame, lineIndex: number, line: string, start: number, end: number): void {
        let intro = start;
        while (intro < end && !isIntroducer(line.charCodeAt(intro))) {
            intro++;
        }
        if (intro === end) {
            this.fail("MISSING_ENTRY_DELIMITER", lineIndex, start, "the entry has no value introducer");
        }
        let keyEnd = intro;
        while (keyEnd > start && isHws(line.charCodeAt(keyEnd - 1))) {
            keyEnd--;
        }
        const key = line.slice(start, keyEnd);
        if (!isValidKey(key)) {
            this.fail("INVALID_KEY", lineIndex, start, "the key is empty or holds a character outside the key alphabet");
        }
        if (frame.keys.has(key)) {
            this.fail("DUPLICATE_KEY", lineIndex, start, `duplicate key ${key}`);
        }
        if (keyEnd === intro) {
            this.fail("MISSING_ENTRY_DELIMITER", lineIndex, intro, `a space or tab must separate key ${key} from its value`);
        }
        this.value(frame, key, lineIndex, line, intro, end);
    }

    /** Classifies the value that starts at `pos` (§9.2.2) and adds it to `frame`. */
    private value(frame: Frame, key: string | undefined, lineIndex: number, line: string, pos: number, end: number): void {
        const path = key === undefined ? frame.path.index(frame.items.length) : frame.path.child(key);
        const lineNo = lineIndex + 1;
        const column = (at: number): number => codePointCount(line, 0, at) + 1;
        const c = line.charCodeAt(pos);
        switch (c) {
            case 0x3d: {
                // = literal text
                if (pos + 1 === end) {
                    this.add(frame, key, new RiffleString("", { location: { line: lineNo, column: column(pos + 1) }, path }));
                    return;
                }
                if (!isHws(line.charCodeAt(pos + 1))) {
                    this.fail("INVALID_VALUE", lineIndex, pos + 1, "'=' must be followed by a space or tab");
                }
                const textStart = this.skipHws(line, pos + 1, end);
                for (let i = textStart; i < end; i++) {
                    if (isControl(line.charCodeAt(i))) {
                        this.fail("INVALID_CHARACTER", lineIndex, i, "literal text cannot hold a control character");
                    }
                }
                this.add(frame, key, new RiffleString(line.slice(textStart, end), { location: { line: lineNo, column: column(textStart) }, path }));
                return;
            }
            case 0x22: {
                const text = this.escaped(lineIndex, line, pos, end);
                this.add(frame, key, new RiffleString(text, { location: { line: lineNo, column: column(pos) }, path }));
                return;
            }
            case 0x7e: {
                if (pos + 1 < end) {
                    this.fail("TRAILING_TOKENS", lineIndex, this.skipHws(line, pos + 1, end), "text follows an explicit null");
                }
                this.add(frame, key, new RiffleNull({ location: { line: lineNo, column: column(pos) }, path }));
                return;
            }
            case 0x7b:
            case 0x5b: {
                if (pos + 1 < end) {
                    this.fail("TRAILING_TOKENS", lineIndex, this.skipHws(line, pos + 1, end), "text follows a collection opener");
                }
                const depth = frame.depth + 1;
                if (depth > this.maxDepth) {
                    this.fail("RESOURCE_LIMIT_EXCEEDED", lineIndex, pos, `collections nest deeper than the limit ${this.maxDepth}`);
                }
                let slot: number;
                if (key === undefined) {
                    slot = frame.items.length;
                    frame.items.push(undefined);
                } else {
                    slot = frame.entries.length;
                    frame.entries.push([key, undefined]);
                    frame.keys.add(key);
                }
                this.stack.push(newFrame(c === 0x7b ? "map" : "array", lineNo, column(pos), path, depth, slot));
                return;
            }
            case 0x3c: {
                const text = this.heredoc(lineIndex, line, pos, end);
                this.add(frame, key, new RiffleString(text, { location: { line: lineNo, column: column(pos) }, path }));
                return;
            }
            default:
                this.fail("INVALID_VALUE", lineIndex, pos, "a value must start with a value introducer");
        }
    }

    private add(frame: Frame, key: string | undefined, value: RiffleValue): void {
        if (key === undefined) {
            frame.items.push(value);
        } else {
            frame.entries.push([key, value]);
            frame.keys.add(key);
        }
    }

    /** Reads an explicit escaped string (§5.2): boundary, then interior, then trailing text. */
    private escaped(lineIndex: number, line: string, pos: number, end: number): string {
        let close = -1;
        for (let i = pos + 1; i < line.length; i++) {
            const c = line.charCodeAt(i);
            if (c === 0x5c) {
                i++;
            } else if (c === 0x22) {
                close = i;
                break;
            }
        }
        if (close < 0) {
            this.fail("UNTERMINATED_STRING", lineIndex, pos, "the escaped string has no closing quotation mark");
        }
        let out = "";
        let i = pos + 1;
        while (i < close) {
            const c = line.charCodeAt(i);
            if (c !== 0x5c) {
                if (isControl(c)) {
                    this.fail("INVALID_CHARACTER", lineIndex, i, "an escaped string cannot hold a literal control character");
                }
                out += line[i];
                i++;
                continue;
            }
            const e = line.charCodeAt(i + 1);
            switch (e) {
                case 0x22:
                    out += '"';
                    break;
                case 0x5c:
                    out += "\\";
                    break;
                case 0x6e:
                    out += "\n";
                    break;
                case 0x72:
                    out += "\r";
                    break;
                case 0x74:
                    out += "\t";
                    break;
                case 0x62:
                    out += "\b";
                    break;
                case 0x66:
                    out += "\f";
                    break;
                case 0x75: {
                    const unit = this.hex4(line, i + 2, close);
                    if (unit < 0 || unit === 0 || (unit >= 0xdc00 && unit <= 0xdfff)) {
                        this.fail("INVALID_ESCAPE", lineIndex, i, "invalid \\u escape");
                    }
                    if (unit >= 0xd800 && unit <= 0xdbff) {
                        const low = line.charCodeAt(i + 6) === 0x5c && line.charCodeAt(i + 7) === 0x75 ? this.hex4(line, i + 8, close) : -1;
                        if (low < 0xdc00 || low > 0xdfff) {
                            this.fail("INVALID_ESCAPE", lineIndex, i, "a high surrogate escape must be followed by a low surrogate escape");
                        }
                        out += String.fromCharCode(unit, low);
                        i += 12;
                        continue;
                    }
                    out += String.fromCharCode(unit);
                    i += 6;
                    continue;
                }
                default:
                    this.fail("INVALID_ESCAPE", lineIndex, i, "unsupported escape");
            }
            i += 2;
        }
        if (close + 1 < end) {
            this.fail("TRAILING_TOKENS", lineIndex, this.skipHws(line, close + 1, end), "text follows an escaped string");
        }
        return out;
    }

    private hex4(line: string, at: number, limit: number): number {
        if (at + 4 > limit) {
            return -1;
        }
        let value = 0;
        for (let k = 0; k < 4; k++) {
            const h = hexValue(line.charCodeAt(at + k));
            if (h < 0) {
                return -1;
            }
            value = value * 16 + h;
        }
        return value;
    }

    /** Reads a literal heredoc (§5.3, §9.2.3) and advances past its closer. */
    private heredoc(lineIndex: number, line: string, pos: number, end: number): string {
        if (pos + 1 >= end || !isHws(line.charCodeAt(pos + 1))) {
            this.fail("INVALID_VALUE", lineIndex, pos + 1, "'<' must be followed by a space or tab and a delimiter");
        }
        const tokenStart = this.skipHws(line, pos + 1, end);
        if (!isDelimiterStart(line.charCodeAt(tokenStart))) {
            this.fail("INVALID_VALUE", lineIndex, tokenStart, "invalid heredoc delimiter");
        }
        let tokenEnd = tokenStart + 1;
        while (tokenEnd < end && isDelimiterChar(line.charCodeAt(tokenEnd))) {
            tokenEnd++;
        }
        if (tokenEnd < end) {
            if (!isHws(line.charCodeAt(tokenEnd))) {
                this.fail("INVALID_VALUE", lineIndex, tokenEnd, "invalid heredoc delimiter");
            }
            this.fail("TRAILING_TOKENS", lineIndex, this.skipHws(line, tokenEnd, end), "text follows a heredoc delimiter");
        }
        const delimiter = line.slice(tokenStart, tokenEnd);
        const lines = this.lines;
        let closer = -1;
        for (let k = lineIndex + 1; k < lines.length; k++) {
            const candidate = lines[k]!;
            let s = 0;
            let e = candidate.length;
            while (s < e && isHws(candidate.charCodeAt(s))) {
                s++;
            }
            while (e > s && isHws(candidate.charCodeAt(e - 1))) {
                e--;
            }
            if (e - s === delimiter.length && candidate.startsWith(delimiter, s)) {
                closer = k;
                break;
            }
        }
        if (closer < 0) {
            this.fail("UNTERMINATED_STRING", lineIndex, pos, "the heredoc has no closing delimiter line");
        }
        const closerLine = lines[closer]!;
        let p = 0;
        while (isHws(closerLine.charCodeAt(p))) {
            p++;
        }
        const prefix = closerLine.slice(0, p);
        const content: string[] = [];
        for (let k = lineIndex + 1; k < closer; k++) {
            const text = lines[k]!;
            let blank = true;
            for (let i = 0; i < text.length; i++) {
                const ch = text.charCodeAt(i);
                if (ch !== 0x09 && isControl(ch)) {
                    this.fail("INVALID_CHARACTER", k, i, "heredoc content cannot hold a control character other than tab");
                }
                if (!isHws(ch)) {
                    blank = false;
                }
            }
            if (text.length === 0 || (blank && text.length < prefix.length)) {
                content.push("");
            } else if (text.startsWith(prefix)) {
                content.push(text.slice(prefix.length));
            } else {
                this.fail("INVALID_INDENTATION", k, 0, "the content line does not begin with the closer's indentation");
            }
        }
        this.index = closer + 1;
        return content.join("\n");
    }
}

/**
 * Parses a stream (LANGUAGE_SPEC.md §9.2) into a non-empty list of root maps. Accepts UTF-8 bytes or
 * host text; throws `RiffleParseError` for any invalid input.
 */
export function parse(input: string | Uint8Array, options?: RiffleOptions): RiffleMap[] {
    const maxDepth = resolveMaxDepth(options);
    const text = decodeAndCheck(input);
    return new Parser(text, maxDepth).parse();
}

/** Parses input that must hold exactly one document. */
export function parseOne(input: string | Uint8Array, options?: RiffleOptions): RiffleMap {
    const documents = parse(input, options);
    if (documents.length !== 1) {
        throw new RiffleDocumentCountError(documents.length);
    }
    return documents[0]!;
}
