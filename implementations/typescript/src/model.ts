// The four-kind value model of LANGUAGE_SPEC.md §3: string, explicit null, map, and array.

import { RiffleAccessError, RiffleError, type Location } from "./errors.js";
import { RiffleDecimal, interpretBoolean, interpretDecimal, interpretInt32, interpretInt64 } from "./interpret.js";
import { RifflePath } from "./path.js";

/** The four value kinds. */
export type Kind = "string" | "null" | "map" | "array";

/** Optional source metadata. It is diagnostic only and never part of semantic equality (§3.2). */
export interface ValueMetadata {
    /** The 1-based line and column of the value in the text it was parsed from. */
    readonly location?: Location;
    /** The absolute path of the value in the document it was parsed from. */
    readonly path?: RifflePath;
}

/** The common base of the four value kinds. Values are immutable. */
export abstract class RiffleValue {
    abstract readonly kind: Kind;
    /** Where the value was parsed, when it was parsed; values built in code have none. */
    readonly location: Location | undefined;
    /** The absolute path of the value in its parsed document, when it was parsed. */
    readonly path: RifflePath | undefined;

    protected constructor(metadata: ValueMetadata | undefined) {
        this.location = metadata?.location;
        this.path = metadata?.path;
    }

    /** Returns whether this value is explicit null. */
    isNull(): boolean {
        return this.kind === "null";
    }

    /** Returns the string, or throws `WRONG_KIND`. */
    asString(): string {
        throw this.wrongKind("string");
    }

    /** Returns this explicit null, or throws `WRONG_KIND`. */
    asNull(): RiffleNull {
        throw this.wrongKind("null");
    }

    /** Returns this map, or throws `WRONG_KIND`. */
    asMap(): RiffleMap {
        throw this.wrongKind("map");
    }

    /** Returns this array, or throws `WRONG_KIND`. */
    asArray(): RiffleArray {
        throw this.wrongKind("array");
    }

    /** Interprets the string as a signed 32-bit integer (§13.1). */
    asInt32(): number {
        return this.interpret(interpretInt32);
    }

    /** Interprets the string as a signed 64-bit integer (§13.1). */
    asInt64(): bigint {
        return this.interpret(interpretInt64);
    }

    /** Interprets the string as an exact decimal (§13.1, §13.2). */
    asDecimal(): RiffleDecimal {
        return this.interpret(interpretDecimal);
    }

    /** Interprets the string as a boolean (§13.1). */
    asBoolean(): boolean {
        return this.interpret(interpretBoolean);
    }

    /**
     * Resolves an absolute path (§10.1) against this value. Throws `RiffleAccessError` with
     * `MISSING`, `WRONG_KIND`, `INVALID_PATH`, or `OUT_OF_RANGE` (§13.3).
     */
    get(path: string | RifflePath): RiffleValue {
        const parsed = typeof path === "string" ? RifflePath.parse(path) : path;
        let current: RiffleValue = this;
        let relative = RifflePath.ROOT;
        for (const segment of parsed.segments) {
            const here = current.path ?? relative;
            if ("key" in segment) {
                if (!(current instanceof RiffleMap)) {
                    throw new RiffleAccessError("WRONG_KIND", `a key segment needs a map, found ${current.kind}`, here, current.location);
                }
                const next = current.member(segment.key);
                relative = relative.child(segment.key);
                if (next === undefined) {
                    throw new RiffleAccessError("MISSING", "no such key", here.child(segment.key), current.location);
                }
                current = next;
            } else {
                if (!(current instanceof RiffleArray)) {
                    throw new RiffleAccessError("WRONG_KIND", `an index segment needs an array, found ${current.kind}`, here, current.location);
                }
                relative = relative.index(segment.index);
                if (segment.index >= current.items.length) {
                    throw new RiffleAccessError("MISSING", "no such index", here.index(segment.index), current.location);
                }
                current = current.items[segment.index]!;
            }
        }
        return current;
    }

    /** Like `get`, but returns `undefined` for `MISSING`; every other category is still thrown. */
    find(path: string | RifflePath): RiffleValue | undefined {
        try {
            return this.get(path);
        } catch (error) {
            if (error instanceof RiffleAccessError && error.category === "MISSING") {
                return undefined;
            }
            throw error;
        }
    }

    /** Returns whether a value exists at the path; only `MISSING` is suppressed. Explicit null exists. */
    exists(path: string | RifflePath): boolean {
        return this.find(path) !== undefined;
    }

    /** Semantic equality (§3.2): metadata and map entry order are ignored. */
    equals(other: RiffleValue): boolean {
        return valuesEqual(this, other);
    }

    protected wrongKind(wanted: Kind): RiffleAccessError {
        return new RiffleAccessError("WRONG_KIND", `expected ${wanted}, found ${this.kind}`, this.path, this.location);
    }

    private interpret<T>(fn: (text: string) => T): T {
        if (!(this instanceof RiffleString)) {
            throw this.wrongKind("string");
        }
        try {
            return fn(this.value);
        } catch (error) {
            if (error instanceof RiffleAccessError) {
                throw new RiffleAccessError(error.category, describe(error.category), this.path, this.location);
            }
            throw error;
        }
    }
}

function describe(category: string): string {
    switch (category) {
        case "INVALID_FORMAT":
            return "the string does not match the requested interpretation";
        case "OUT_OF_RANGE":
            return "the value is outside the range of the requested interpretation";
        default:
            return "the value cannot be read as requested";
    }
}

/** A string: a sequence of Unicode scalar values other than U+0000 (§3.1). */
export class RiffleString extends RiffleValue {
    readonly kind = "string" as const;
    readonly value: string;

    constructor(value: string, metadata?: ValueMetadata) {
        super(metadata);
        if (typeof value !== "string") {
            throw new RiffleError("a Riffle string needs a JavaScript string");
        }
        this.value = value;
        Object.freeze(this);
    }

    override asString(): string {
        return this.value;
    }
}

/** Explicit null (§3): a present value of its own kind, distinct from absence and from text. */
export class RiffleNull extends RiffleValue {
    readonly kind = "null" as const;

    constructor(metadata?: ValueMetadata) {
        super(metadata);
        Object.freeze(this);
    }

    override asNull(): RiffleNull {
        return this;
    }
}

/** An insertion-ordered map from string keys to values (§3.2). Keys are unique. */
export class RiffleMap extends RiffleValue {
    readonly kind = "map" as const;
    readonly #entries: Map<string, RiffleValue>;

    /** Builds a map from entries in order. A repeated key is refused. */
    constructor(entries: Iterable<readonly [string, RiffleValue]> = [], metadata?: ValueMetadata) {
        super(metadata);
        const map = new Map<string, RiffleValue>();
        for (const [key, value] of entries) {
            if (typeof key !== "string") {
                throw new RiffleError("a map key must be a string");
            }
            if (!(value instanceof RiffleValue)) {
                throw new RiffleError("a map value must be a RiffleValue");
            }
            if (map.has(key)) {
                throw new RiffleError("a map cannot hold the same key twice");
            }
            map.set(key, value);
        }
        this.#entries = map;
        Object.freeze(this);
    }

    /** The number of entries. */
    get size(): number {
        return this.#entries.size;
    }

    /** Returns the value of `key`, or `undefined` when absent. Explicit null is returned as `RiffleNull`. */
    member(key: string): RiffleValue | undefined {
        return this.#entries.get(key);
    }

    /** Returns whether the map holds `key`. */
    has(key: string): boolean {
        return this.#entries.has(key);
    }

    /** Returns the value of `key`, or throws `MISSING` with the path the member would have. */
    require(key: string): RiffleValue {
        const value = this.#entries.get(key);
        if (value === undefined) {
            throw new RiffleAccessError("MISSING", "no such key", (this.path ?? RifflePath.ROOT).child(key), this.location);
        }
        return value;
    }

    /** The keys in insertion order. */
    keys(): IterableIterator<string> {
        return this.#entries.keys();
    }

    /** The values in insertion order. */
    values(): IterableIterator<RiffleValue> {
        return this.#entries.values();
    }

    /** The entries in insertion order. */
    entries(): IterableIterator<[string, RiffleValue]> {
        return this.#entries.entries();
    }

    [Symbol.iterator](): IterableIterator<[string, RiffleValue]> {
        return this.#entries.entries();
    }

    override asMap(): RiffleMap {
        return this;
    }
}

/** An ordered sequence of values (§3.2). */
export class RiffleArray extends RiffleValue {
    readonly kind = "array" as const;
    readonly items: readonly RiffleValue[];

    constructor(items: Iterable<RiffleValue> = [], metadata?: ValueMetadata) {
        super(metadata);
        const list: RiffleValue[] = [];
        for (const item of items) {
            if (!(item instanceof RiffleValue)) {
                throw new RiffleError("an array element must be a RiffleValue");
            }
            list.push(item);
        }
        this.items = Object.freeze(list);
        Object.freeze(this);
    }

    /** The number of elements. */
    get length(): number {
        return this.items.length;
    }

    [Symbol.iterator](): IterableIterator<RiffleValue> {
        return this.items[Symbol.iterator]();
    }

    override asArray(): RiffleArray {
        return this;
    }
}

/** Semantic equality of two value trees (§3.2), computed without recursion. */
export function valuesEqual(a: RiffleValue, b: RiffleValue): boolean {
    const stack: [RiffleValue, RiffleValue][] = [[a, b]];
    while (stack.length > 0) {
        const [x, y] = stack.pop()!;
        if (x === y) {
            continue;
        }
        if (x.kind !== y.kind) {
            return false;
        }
        if (x instanceof RiffleString) {
            if (x.value !== (y as RiffleString).value) {
                return false;
            }
        } else if (x instanceof RiffleMap) {
            const other = y as RiffleMap;
            if (x.size !== other.size) {
                return false;
            }
            for (const [key, value] of x) {
                const match = other.member(key);
                if (match === undefined) {
                    return false;
                }
                stack.push([value, match]);
            }
        } else if (x instanceof RiffleArray) {
            const other = y as RiffleArray;
            if (x.items.length !== other.items.length) {
                return false;
            }
            for (let i = 0; i < x.items.length; i++) {
                stack.push([x.items[i]!, other.items[i]!]);
            }
        }
    }
    return true;
}
