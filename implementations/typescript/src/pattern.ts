// The I-Regexp profile of SCHEMA_SPEC.md §6 and Appendix C, with the exact pattern limits of §14,
// matched by a Thompson NFA simulated in lockstep over code points: matching never backtracks and
// takes time linear in the length of the string for a fixed pattern.

import { RiffleError } from "./errors.js";
import { categoryOf } from "./unicode-categories.js";

/** A pattern does not conform to the profile or exceeds a pattern limit. */
export class PatternError extends RiffleError {}

/** The largest count of a range quantifier (§14). */
export const MAX_QUANTIFIER_COUNT = 1000;
/** The deepest group nesting (§14). */
export const MAX_GROUP_DEPTH = 100;
/** The largest pattern size (§14). */
export const MAX_PATTERN_SIZE = 100000;

const CATEGORIES = new Set([
    "L", "Ll", "Lm", "Lo", "Lt", "Lu", "M", "Mc", "Me", "Mn", "N", "Nd", "Nl", "No",
    "P", "Pc", "Pd", "Pe", "Pf", "Pi", "Po", "Ps", "S", "Sc", "Sk", "Sm", "So",
    "Z", "Zl", "Zp", "Zs", "C", "Cc", "Cf", "Cn", "Co",
]);

// ------------------------------------------------------------------------------------------- AST

interface PropertyTest {
    readonly category: string;
    readonly negated: boolean;
}

type CharTest =
    | { readonly type: "literal"; readonly cp: number }
    | { readonly type: "any" }
    | { readonly type: "property"; readonly property: PropertyTest }
    | {
          readonly type: "class";
          readonly negated: boolean;
          readonly ranges: readonly (readonly [number, number])[];
          readonly properties: readonly PropertyTest[];
      };

type Node =
    | { readonly type: "char"; readonly test: CharTest }
    | { readonly type: "start" }
    | { readonly type: "end" }
    | { readonly type: "concat"; readonly items: readonly Node[] }
    | { readonly type: "alt"; readonly branches: readonly Node[] }
    | { readonly type: "repeat"; readonly node: Node; readonly min: number; readonly max: number | undefined };

function propertyMatches(property: PropertyTest, cp: number): boolean {
    const category = categoryOf(cp);
    const hit = property.category.length === 1 ? category.charCodeAt(0) === property.category.charCodeAt(0) : category === property.category;
    return hit !== property.negated;
}

function testMatches(test: CharTest, cp: number): boolean {
    if (cp >= 0xd800 && cp <= 0xdfff) {
        return false; // surrogates are not scalar values and are never matched
    }
    switch (test.type) {
        case "literal":
            return cp === test.cp;
        case "any":
            return cp !== 0x0a && cp !== 0x0d;
        case "property":
            return propertyMatches(test.property, cp);
        case "class": {
            let inside = false;
            for (const [lo, hi] of test.ranges) {
                if (cp >= lo && cp <= hi) {
                    inside = true;
                    break;
                }
            }
            if (!inside) {
                for (const property of test.properties) {
                    if (propertyMatches(property, cp)) {
                        inside = true;
                        break;
                    }
                }
            }
            return inside !== test.negated;
        }
    }
}

// ---------------------------------------------------------------------------------------- parser

const SINGLE_ESCAPES = new Map<number, number>([
    [0x28, 0x28], [0x29, 0x29], [0x2a, 0x2a], [0x2b, 0x2b], [0x2d, 0x2d], [0x2e, 0x2e], [0x3f, 0x3f],
    [0x5b, 0x5b], [0x5c, 0x5c], [0x5d, 0x5d], [0x5e, 0x5e], [0x6e, 0x0a], [0x72, 0x0d], [0x74, 0x09],
    [0x7b, 0x7b], [0x7c, 0x7c], [0x7d, 0x7d], [0x24, 0x24],
]);

function isLiteral(cp: number): boolean {
    // every scalar value except ( ) * + . ? [ \ ] { | }
    return !(cp === 0x28 || cp === 0x29 || cp === 0x2a || cp === 0x2b || cp === 0x2e || cp === 0x3f || cp === 0x5b || cp === 0x5c || cp === 0x5d || cp === 0x7b || cp === 0x7c || cp === 0x7d) && !(cp >= 0xd800 && cp <= 0xdfff);
}

function isClassChar(cp: number): boolean {
    // every scalar value except - [ \ ]
    return !(cp === 0x2d || cp === 0x5b || cp === 0x5c || cp === 0x5d) && !(cp >= 0xd800 && cp <= 0xdfff);
}

/** Saturating addition and multiplication that stop counting just past the size limit. */
const CAP = MAX_PATTERN_SIZE + 1;
function add(a: number, b: number): number {
    return Math.min(CAP, a + b);
}
function mul(a: number, b: number): number {
    return Math.min(CAP, a * b);
}

class PatternParser {
    private readonly cps: number[];
    private pos = 0;
    private depth = 0;

    constructor(text: string) {
        this.cps = Array.from(text, (ch) => ch.codePointAt(0)!);
    }

    private fail(reason: string): never {
        throw new PatternError(`invalid pattern: ${reason}`);
    }

    private peek(offset = 0): number {
        const i = this.pos + offset;
        return i < this.cps.length ? this.cps[i]! : -1;
    }

    parse(): { node: Node; size: number } {
        const result = this.alternation();
        if (this.pos !== this.cps.length) {
            this.fail("unexpected character");
        }
        if (result.size > MAX_PATTERN_SIZE) {
            this.fail(`the pattern size exceeds ${MAX_PATTERN_SIZE}`);
        }
        return result;
    }

    private alternation(): { node: Node; size: number } {
        const branches: Node[] = [];
        const sizes: number[] = [];
        while (true) {
            const branch = this.branch();
            branches.push(branch.node);
            sizes.push(branch.size);
            if (this.peek() !== 0x7c) {
                break;
            }
            this.pos++;
        }
        if (branches.length === 1) {
            return { node: branches[0]!, size: sizes[0]! };
        }
        let size = mul(2, branches.length);
        for (const s of sizes) {
            size = add(size, s);
        }
        return { node: { type: "alt", branches }, size };
    }

    private branch(): { node: Node; size: number } {
        const items: Node[] = [];
        let size = 0;
        while (this.pos < this.cps.length) {
            const c = this.peek();
            if (c === 0x7c || c === 0x29) {
                break;
            }
            const atom = this.atom();
            const piece = this.quantifier(atom.node, atom.size);
            items.push(piece.node);
            size = add(size, piece.size);
        }
        if (items.length === 0) {
            return { node: { type: "concat", items }, size: 1 };
        }
        return { node: items.length === 1 ? items[0]! : { type: "concat", items }, size };
    }

    private atom(): { node: Node; size: number } {
        const c = this.peek();
        if (c === 0x28) {
            this.pos++;
            this.depth++;
            if (this.depth > MAX_GROUP_DEPTH) {
                this.fail(`groups nest deeper than ${MAX_GROUP_DEPTH}`);
            }
            const inner = this.alternation();
            if (this.peek() !== 0x29) {
                this.fail("a group is not closed");
            }
            this.pos++;
            this.depth--;
            return inner;
        }
        if (c === 0x2e) {
            this.pos++;
            return { node: { type: "char", test: { type: "any" } }, size: 1 };
        }
        if (c === 0x5b) {
            return { node: { type: "char", test: this.charClass() }, size: 1 };
        }
        if (c === 0x5c) {
            const next = this.peek(1);
            if (next === 0x70 || next === 0x50) {
                return { node: { type: "char", test: { type: "property", property: this.property() } }, size: 1 };
            }
            return { node: { type: "char", test: { type: "literal", cp: this.escape() } }, size: 1 };
        }
        if (c === 0x5e) {
            this.pos++;
            return { node: { type: "start" }, size: 1 };
        }
        if (c === 0x24) {
            this.pos++;
            return { node: { type: "end" }, size: 1 };
        }
        if (c < 0 || !isLiteral(c)) {
            this.fail("a quantifier or metacharacter has no atom to apply to");
        }
        this.pos++;
        return { node: { type: "char", test: { type: "literal", cp: c } }, size: 1 };
    }

    private escape(): number {
        const next = this.peek(1);
        const value = SINGLE_ESCAPES.get(next);
        if (value === undefined) {
            this.fail("unsupported escape");
        }
        this.pos += 2;
        return value;
    }

    private property(): PropertyTest {
        const negated = this.peek(1) === 0x50;
        if (this.peek(2) !== 0x7b) {
            this.fail("a property escape needs braces");
        }
        let i = this.pos + 3;
        let name = "";
        while (i < this.cps.length && this.cps[i] !== 0x7d) {
            name += String.fromCodePoint(this.cps[i]!);
            i++;
            if (name.length > 2) {
                break;
            }
        }
        if (i >= this.cps.length || this.cps[i] !== 0x7d || !CATEGORIES.has(name)) {
            this.fail("unsupported character property");
        }
        this.pos = i + 1;
        return { category: name, negated };
    }

    /** class = "[" [ "^" ] ( "-" / class-item ) *class-item [ "-" ] "]" */
    private charClass(): CharTest {
        this.pos++; // [
        let negated = false;
        if (this.peek() === 0x5e) {
            negated = true;
            this.pos++;
        }
        const ranges: [number, number][] = [];
        const properties: PropertyTest[] = [];
        let count = 0;
        if (this.peek() === 0x2d) {
            ranges.push([0x2d, 0x2d]);
            this.pos++;
            count++;
        }
        while (true) {
            const c = this.peek();
            if (c === 0x5d) {
                break;
            }
            if (c === 0x2d) {
                // only a final "-" may stand here
                if (this.peek(1) !== 0x5d || count === 0) {
                    this.fail("a '-' in a class must be first, last, or a range");
                }
                ranges.push([0x2d, 0x2d]);
                this.pos++;
                count++;
                continue;
            }
            if (c < 0) {
                this.fail("a class is not closed");
            }
            if (c === 0x5c && (this.peek(1) === 0x70 || this.peek(1) === 0x50)) {
                properties.push(this.property());
                count++;
                continue;
            }
            const lo = this.classChar();
            if (this.peek() === 0x2d && this.peek(1) !== 0x5d && this.peek(1) >= 0) {
                this.pos++; // -
                if (this.peek() === 0x5c && (this.peek(1) === 0x70 || this.peek(1) === 0x50)) {
                    this.fail("a property cannot end a range");
                }
                const hi = this.classChar();
                if (lo > hi) {
                    this.fail("a class range runs backwards");
                }
                ranges.push([lo, hi]);
            } else {
                ranges.push([lo, lo]);
            }
            count++;
        }
        if (count === 0) {
            this.fail("an empty class is not a pattern");
        }
        this.pos++; // ]
        return { type: "class", negated, ranges, properties };
    }

    private classChar(): number {
        const c = this.peek();
        if (c === 0x5c) {
            return this.escape();
        }
        if (c < 0 || !isClassChar(c)) {
            this.fail("invalid character in a class");
        }
        this.pos++;
        return c;
    }

    private count(): number {
        const start = this.pos;
        while (this.peek() >= 0x30 && this.peek() <= 0x39) {
            this.pos++;
        }
        if (this.pos === start) {
            this.fail("a range quantifier needs a count");
        }
        let first = start;
        while (first < this.pos - 1 && this.cps[first] === 0x30) {
            first++;
        }
        if (this.pos - first > 4) {
            this.fail(`a range quantifier count exceeds ${MAX_QUANTIFIER_COUNT}`);
        }
        let value = 0;
        for (let i = first; i < this.pos; i++) {
            value = value * 10 + (this.cps[i]! - 0x30);
        }
        if (value > MAX_QUANTIFIER_COUNT) {
            this.fail(`a range quantifier count exceeds ${MAX_QUANTIFIER_COUNT}`);
        }
        return value;
    }

    private quantifier(node: Node, s: number): { node: Node; size: number } {
        const c = this.peek();
        let min: number;
        let max: number | undefined;
        if (c === 0x2a) {
            this.pos++;
            min = 0;
            max = undefined;
        } else if (c === 0x2b) {
            this.pos++;
            min = 1;
            max = undefined;
        } else if (c === 0x3f) {
            this.pos++;
            min = 0;
            max = 1;
        } else if (c === 0x7b) {
            this.pos++;
            min = this.count();
            if (this.peek() === 0x2c) {
                this.pos++;
                max = this.peek() === 0x7d ? undefined : this.count();
            } else {
                max = min;
            }
            if (this.peek() !== 0x7d) {
                this.fail("a range quantifier is not closed");
            }
            this.pos++;
            if (max !== undefined && max < min) {
                this.fail("a range quantifier's maximum is smaller than its minimum");
            }
        } else {
            return { node, size: s };
        }
        const size = max === undefined ? add(add(mul(min, s), s), 2) : add(add(mul(min, s), mul(max - min, s + 1)), 1);
        return { node: { type: "repeat", node, min, max }, size };
    }
}

// -------------------------------------------------------------------------------------------- NFA

const CHAR = 0;
const SPLIT = 1;
const START = 2;
const END = 3;
const MATCH = 4;
const EPSILON = 5;

interface State {
    kind: number;
    test: CharTest | undefined;
    out: number;
    out2: number;
}

interface Fragment {
    start: number;
    holes: { state: number; second: boolean }[];
}

class Compiler {
    readonly states: State[] = [];

    private state(kind: number, test?: CharTest): number {
        this.states.push({ kind, test, out: -1, out2: -1 });
        return this.states.length - 1;
    }

    private patch(holes: readonly { state: number; second: boolean }[], target: number): void {
        for (const hole of holes) {
            if (hole.second) {
                this.states[hole.state]!.out2 = target;
            } else {
                this.states[hole.state]!.out = target;
            }
        }
    }

    compile(node: Node): Fragment {
        switch (node.type) {
            case "char": {
                const s = this.state(CHAR, node.test);
                return { start: s, holes: [{ state: s, second: false }] };
            }
            case "start":
            case "end": {
                const s = this.state(node.type === "start" ? START : END);
                return { start: s, holes: [{ state: s, second: false }] };
            }
            case "concat": {
                if (node.items.length === 0) {
                    const s = this.state(EPSILON);
                    return { start: s, holes: [{ state: s, second: false }] };
                }
                let first: Fragment | undefined;
                let holes: { state: number; second: boolean }[] = [];
                for (const item of node.items) {
                    const fragment = this.compile(item);
                    if (first === undefined) {
                        first = fragment;
                    } else {
                        this.patch(holes, fragment.start);
                    }
                    holes = fragment.holes;
                }
                return { start: first!.start, holes };
            }
            case "alt": {
                // A chain of splits, one per branch after the first.
                let start = -1;
                let previousSplit = -1;
                const holes: { state: number; second: boolean }[] = [];
                for (let i = 0; i < node.branches.length; i++) {
                    const fragment = this.compile(node.branches[i]!);
                    holes.push(...fragment.holes);
                    if (i < node.branches.length - 1) {
                        const split = this.state(SPLIT);
                        this.states[split]!.out = fragment.start;
                        if (previousSplit < 0) {
                            start = split;
                        } else {
                            this.states[previousSplit]!.out2 = split;
                        }
                        previousSplit = split;
                    } else if (previousSplit < 0) {
                        start = fragment.start;
                    } else {
                        this.states[previousSplit]!.out2 = fragment.start;
                    }
                }
                return { start, holes };
            }
            case "repeat":
                return this.repeat(node.node, node.min, node.max);
        }
    }

    private repeat(node: Node, min: number, max: number | undefined): Fragment {
        const parts: Fragment[] = [];
        for (let i = 0; i < min; i++) {
            parts.push(this.compile(node));
        }
        let tail: Fragment | undefined;
        if (max === undefined) {
            // x*: split -> x -> back to split
            const split = this.state(SPLIT);
            const body = this.compile(node);
            this.states[split]!.out = body.start;
            this.patch(body.holes, split);
            tail = { start: split, holes: [{ state: split, second: true }] };
        } else if (max > min) {
            // (x(x(x)?)?)? built from the innermost optional outward
            let inner: Fragment | undefined;
            for (let i = 0; i < max - min; i++) {
                const split = this.state(SPLIT);
                const body = this.compile(node);
                this.states[split]!.out = body.start;
                const holes = [{ state: split, second: true }];
                if (inner === undefined) {
                    holes.push(...body.holes);
                } else {
                    this.patch(body.holes, inner.start);
                    holes.push(...inner.holes);
                }
                inner = { start: split, holes };
            }
            tail = inner;
        }
        if (tail !== undefined) {
            parts.push(tail);
        }
        if (parts.length === 0) {
            const s = this.state(EPSILON);
            return { start: s, holes: [{ state: s, second: false }] };
        }
        for (let i = 1; i < parts.length; i++) {
            this.patch(parts[i - 1]!.holes, parts[i]!.start);
        }
        return { start: parts[0]!.start, holes: parts[parts.length - 1]!.holes };
    }

    finish(fragment: Fragment): number {
        const match = this.state(MATCH);
        this.patch(fragment.holes, match);
        return fragment.start;
    }
}

/** A compiled, immutable pattern that matches whole strings. Safe to share and reuse. */
export class CompiledPattern {
    readonly source: string;
    readonly #states: readonly State[];
    readonly #start: number;

    private constructor(source: string, states: readonly State[], start: number) {
        this.source = source;
        this.#states = states;
        this.#start = start;
        Object.freeze(this);
    }

    /** Checks `source` against the profile and limits, and compiles it. Throws `PatternError`. */
    static compile(source: string): CompiledPattern {
        for (let i = 0; i < source.length; i++) {
            const c = source.charCodeAt(i);
            if (c >= 0xd800 && c <= 0xdbff && i + 1 < source.length) {
                const d = source.charCodeAt(i + 1);
                if (d >= 0xdc00 && d <= 0xdfff) {
                    i++;
                    continue;
                }
            }
            if (c >= 0xd800 && c <= 0xdfff) {
                throw new PatternError("invalid pattern: an unpaired surrogate is not a scalar value");
            }
        }
        const { node } = new PatternParser(source).parse();
        const compiler = new Compiler();
        const start = compiler.finish(compiler.compile(node));
        return new CompiledPattern(source, Object.freeze(compiler.states), start);
    }

    /** Returns whether the pattern matches the whole of `text`. */
    matches(text: string): boolean {
        const states = this.#states;
        const cps = Array.from(text, (ch) => ch.codePointAt(0)!);
        const length = cps.length;
        const marks = new Int32Array(states.length).fill(-1);
        let current: number[] = [];
        let next: number[] = [];
        let generation = 0;
        const stack: number[] = [];
        const addClosure = (from: number, position: number, list: number[], gen: number): void => {
            stack.push(from);
            while (stack.length > 0) {
                const s = stack.pop()!;
                if (s < 0 || marks[s] === gen) {
                    continue;
                }
                marks[s] = gen;
                const state = states[s]!;
                switch (state.kind) {
                    case SPLIT:
                        stack.push(state.out2, state.out);
                        break;
                    case EPSILON:
                        stack.push(state.out);
                        break;
                    case START:
                        if (position === 0) {
                            stack.push(state.out);
                        }
                        break;
                    case END:
                        if (position === length) {
                            stack.push(state.out);
                        }
                        break;
                    default:
                        list.push(s);
                }
            }
        };
        addClosure(this.#start, 0, current, generation);
        for (let i = 0; i < length; i++) {
            if (current.length === 0) {
                return false;
            }
            const cp = cps[i]!;
            generation++;
            next.length = 0;
            for (const s of current) {
                const state = states[s]!;
                if (state.kind === CHAR && testMatches(state.test!, cp)) {
                    addClosure(state.out, i + 1, next, generation);
                }
            }
            const swap = current;
            current = next;
            next = swap;
        }
        for (const s of current) {
            if (states[s]!.kind === MATCH) {
                return true;
            }
        }
        return false;
    }
}
