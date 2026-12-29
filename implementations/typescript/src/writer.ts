// The canonical serializer of LANGUAGE_SPEC.md §11, written without recursion (§12).

import { RiffleWriteError } from "./errors.js";
import { RiffleArray, RiffleMap, RiffleNull, RiffleString, RiffleValue } from "./model.js";
import { resolveMaxDepth, type RiffleOptions } from "./parser.js";
import { isValidKey } from "./path.js";

/** Returns why `text` cannot be a Riffle string or key (§3.1), or undefined when it can. */
function invalidText(text: string): string | undefined {
    for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i);
        if (c === 0) {
            return "U+0000 cannot occur in a string or key";
        }
        if (c >= 0xd800 && c <= 0xdbff) {
            const d = i + 1 < text.length ? text.charCodeAt(i + 1) : 0;
            if (d >= 0xdc00 && d <= 0xdfff) {
                i++;
                continue;
            }
            return "a string or key holds an unpaired surrogate";
        }
        if (c >= 0xdc00 && c <= 0xdfff) {
            return "a string or key holds an unpaired surrogate";
        }
    }
    return undefined;
}

function isHws(c: number): boolean {
    return c === 0x20 || c === 0x09;
}

function canBeSingleLine(text: string): boolean {
    for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i);
        if (c === 0x09) {
            continue;
        }
        if (c < 0x20 || c === 0x7f || c === 0xfeff) {
            return false;
        }
    }
    return true;
}

function needsQuotes(text: string): boolean {
    if (isHws(text.charCodeAt(0)) || isHws(text.charCodeAt(text.length - 1))) {
        return true;
    }
    return text.length >= 2 && text.charCodeAt(0) === 0x22 && text.charCodeAt(text.length - 1) === 0x22;
}

function canBeHeredoc(text: string): boolean {
    if (!text.includes("\n")) {
        return false;
    }
    for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i);
        if (c === 0x09 || c === 0x0a) {
            continue;
        }
        if (c < 0x20 || c === 0x7f || c === 0xfeff) {
            return false;
        }
    }
    return true;
}

/** Selects the first noncolliding delimiter of EOF, EOF1, EOF2, ... in one scan of the lines. */
function chooseDelimiter(lines: readonly string[]): string {
    const used = new Set<number>(); // 0 stands for EOF, n for EOFn
    for (const line of lines) {
        let s = 0;
        let e = line.length;
        while (s < e && isHws(line.charCodeAt(s))) {
            s++;
        }
        while (e > s && isHws(line.charCodeAt(e - 1))) {
            e--;
        }
        if (e - s < 3 || !line.startsWith("EOF", s)) {
            continue;
        }
        const digits = line.slice(s + 3, e);
        if (digits.length === 0) {
            used.add(0);
            continue;
        }
        // Only a canonical positive integer (no leading zero) can equal a candidate EOFn. Any n
        // beyond the number of lines cannot be the first free candidate, so it is ignored.
        if (digits.charCodeAt(0) === 0x30 || digits.length > 10) {
            continue;
        }
        let n = 0;
        let ok = true;
        for (let i = 0; i < digits.length; i++) {
            const d = digits.charCodeAt(i) - 0x30;
            if (d < 0 || d > 9) {
                ok = false;
                break;
            }
            n = n * 10 + d;
        }
        if (ok && n <= lines.length) {
            used.add(n);
        }
    }
    let n = 0;
    while (used.has(n)) {
        n++;
    }
    return n === 0 ? "EOF" : `EOF${n}`;
}

type Task = { readonly value: RiffleValue; readonly key: string | undefined; readonly level: number } | { readonly close: string; readonly level: number };

function indent(level: number): string {
    return "    ".repeat(level);
}

/** Writes one document's canonical text, appending to `out`. */
function writeDocument(root: RiffleValue, maxDepth: number, out: string[]): void {
    if (!(root instanceof RiffleMap)) {
        throw new RiffleWriteError("the root of a document must be a map");
    }
    const tasks: Task[] = [];
    const pushChildren = (map: RiffleMap | RiffleArray, level: number): void => {
        const children: Task[] = [];
        if (map instanceof RiffleMap) {
            for (const [key, value] of map) {
                children.push({ value, key, level });
            }
        } else {
            for (const value of map.items) {
                children.push({ value, key: undefined, level });
            }
        }
        for (let i = children.length - 1; i >= 0; i--) {
            tasks.push(children[i]!);
        }
    };
    pushChildren(root, 0);
    while (tasks.length > 0) {
        const task = tasks.pop()!;
        if ("close" in task) {
            out.push(indent(task.level) + task.close + "\n");
            continue;
        }
        const { value, key, level } = task;
        let head = indent(level);
        if (key !== undefined) {
            if (!isValidKey(key)) {
                throw new RiffleWriteError("a key is outside the key alphabet of LANGUAGE_SPEC.md §6.2");
            }
            head += key + " ";
        }
        if (value instanceof RiffleNull) {
            out.push(head + "~\n");
        } else if (value instanceof RiffleString) {
            out.push(renderString(head, value.value, level, key !== undefined));
        } else if (value instanceof RiffleMap || value instanceof RiffleArray) {
            if (level + 1 > maxDepth) {
                throw new RiffleWriteError(`the tree nests deeper than the limit ${maxDepth}`);
            }
            const isMap = value instanceof RiffleMap;
            out.push(head + (isMap ? "{" : "[") + "\n");
            tasks.push({ close: isMap ? "}" : "]", level });
            pushChildren(value, level + 1);
        } else {
            throw new RiffleWriteError("a value is not a Riffle value");
        }
    }
}

function renderString(head: string, text: string, level: number, named: boolean): string {
    const problem = invalidText(text);
    if (problem !== undefined) {
        throw new RiffleWriteError(problem);
    }
    if (text.length === 0) {
        return (named ? head.slice(0, -1) + " =" : head + "=") + "\n";
    }
    if (canBeHeredoc(text)) {
        const lines = text.split("\n");
        const delimiter = chooseDelimiter(lines);
        const pad = indent(level + 1);
        let out = head + "< " + delimiter + "\n";
        for (const line of lines) {
            out += (line.length === 0 ? "" : pad + line) + "\n";
        }
        return out + pad + delimiter + "\n";
    }
    if (!canBeSingleLine(text)) {
        throw new RiffleWriteError("a string holds a character that cannot be represented in Riffle 0.1.0");
    }
    if (needsQuotes(text)) {
        return head + '= "' + text + '"\n';
    }
    return head + "= " + text + "\n";
}

function writeAll(documents: readonly RiffleValue[], options: RiffleOptions | undefined): string {
    const maxDepth = resolveMaxDepth(options);
    if (!Array.isArray(documents)) {
        throw new RiffleWriteError("a stream must be an array of documents");
    }
    if (documents.length === 0) {
        throw new RiffleWriteError("a stream holds at least one document");
    }
    const out: string[] = [];
    for (const document of documents) {
        if (documents.length > 1) {
            out.push("---\n");
        }
        writeDocument(document, maxDepth, out);
    }
    return out.join("");
}

/** Writes a non-empty list of documents as a canonical stream (§11.1). */
export function write(documents: readonly RiffleValue[], options?: RiffleOptions): string {
    return writeAll(documents, options);
}

/** Writes one document canonically. */
export function writeOne(document: RiffleValue, options?: RiffleOptions): string {
    return writeAll([document], options);
}

/** Writes a non-empty list of documents as canonical UTF-8 bytes. */
export function writeBytes(documents: readonly RiffleValue[], options?: RiffleOptions): Uint8Array {
    return new TextEncoder().encode(writeAll(documents, options));
}

/** Writes one document as canonical UTF-8 bytes. */
export function writeOneBytes(document: RiffleValue, options?: RiffleOptions): Uint8Array {
    return new TextEncoder().encode(writeAll([document], options));
}
