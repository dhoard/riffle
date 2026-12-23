// Riffle schema version 0.1.0 (SCHEMA_SPEC.md): loading in three phases (§11), validation (§12),
// defaults (§13), and stream helpers. A schema is an ordinary Riffle document; the loaded schema
// keeps that document and walks it directly.

import { codePointCount } from "./decode.js";
import { RiffleConfigurationError, RiffleDocumentCountError, RiffleError, type Location } from "./errors.js";
import { META_SCHEMA_TEXT } from "./generated/meta-schema-text.js";
import { RiffleDecimal, interpretBoolean, interpretDecimal, interpretInt64 } from "./interpret.js";
import { RiffleArray, RiffleMap, RiffleNull, RiffleString, RiffleValue } from "./model.js";
import { parse, parseOne, resolveMaxDepth, type RiffleOptions } from "./parser.js";
import { RifflePath } from "./path.js";
import { CompiledPattern, PatternError } from "./pattern.js";

export { META_SCHEMA_TEXT };

/** The problem categories of SCHEMA_SPEC.md §10. */
export type ProblemCategory =
    | "MISSING"
    | "WRONG_KIND"
    | "INVALID_FORMAT"
    | "OUT_OF_RANGE"
    | "NOT_ALLOWED"
    | "PATTERN_MISMATCH"
    | "INVALID_LENGTH"
    | "BLANK"
    | "INVALID_SIZE"
    | "DUPLICATE"
    | "UNKNOWN_KEY"
    | "RULE_VIOLATION"
    | "UNSUPPORTED_VERSION"
    | "INVALID_PATTERN"
    | "INVALID_CONSTRAINT"
    | "INVALID_DEFAULT"
    | "INVALID_RULE"
    | "UNKNOWN_DEFINITION"
    | "UNUSED_DEFINITION"
    | "CIRCULAR_DEFINITION"
    | "INVALID_ROOT";

/** One violation (§10). The reason never contains data from a data document. */
export class Problem {
    readonly category: ProblemCategory;
    readonly path: RifflePath;
    /** The location of the offending text; absent for a value built in code or inserted by defaults. */
    readonly location: Location | undefined;
    readonly reason: string;

    constructor(category: ProblemCategory, path: RifflePath, location: Location | undefined, reason: string) {
        this.category = category;
        this.path = path;
        this.location = location;
        this.reason = reason;
        if (new.target === Problem) {
            Object.freeze(this);
        }
    }

    toString(): string {
        const where = this.location === undefined ? "" : ` (line ${this.location.line}, column ${this.location.column})`;
        return `${this.category} at ${this.path.toString()}${where}: ${this.reason}`;
    }
}

/** A problem of one document in a stream, with the document's zero-based index (§12 Streams). */
export class DocumentProblem extends Problem {
    readonly document: number;

    constructor(document: number, problem: Problem) {
        super(problem.category, problem.path, problem.location, problem.reason);
        this.document = document;
        Object.freeze(this);
    }

    override toString(): string {
        return `document ${this.document}: ${super.toString()}`;
    }
}

function summarize(problems: readonly Problem[]): string {
    if (problems.length === 0) {
        return "no problems";
    }
    const more = problems.length > 1 ? ` (and ${problems.length - 1} more problems)` : "";
    return problems[0]!.toString() + more;
}

/** A schema document failed to load (§11). */
export class RiffleSchemaError extends RiffleError {
    readonly problems: readonly Problem[];

    constructor(problems: readonly Problem[]) {
        super(summarize(problems));
        this.problems = Object.freeze(problems.slice());
    }
}

/** A document failed validation (§12). */
export class RiffleValidationError extends RiffleError {
    readonly problems: readonly Problem[];

    constructor(problems: readonly Problem[]) {
        super(summarize(problems));
        this.problems = Object.freeze(problems.slice());
    }
}

/** A stream failed validation; no document is returned (§13 Streams). */
export class RiffleStreamValidationError extends RiffleError {
    readonly problems: readonly DocumentProblem[];

    constructor(problems: readonly DocumentProblem[]) {
        super(summarize(problems));
        this.problems = Object.freeze(problems.slice());
    }
}

/** An operation would exceed the nesting limit in effect (LANGUAGE_SPEC.md §12, SCHEMA_SPEC.md §14). */
export class RiffleLimitError extends RiffleError {}

// --------------------------------------------------------------------------------- node helpers

const SCALAR_TYPES = new Set(["string", "integer", "decimal", "boolean"]);
const CONSTRAINTS = ["minLength", "maxLength", "notBlank", "pattern", "min", "max", "minExclusive", "maxExclusive"];
const ALTERNATIVES = ["string", "map", "array", "null"] as const;

function text(node: RiffleMap, key: string): string | undefined {
    const value = node.member(key);
    return value instanceof RiffleString ? value.value : undefined;
}

function typeOf(node: RiffleMap): string {
    return text(node, "type") ?? "";
}

function flag(node: RiffleMap, key: string): boolean {
    return text(node, key) === "true";
}

function mapMember(node: RiffleMap, key: string): RiffleMap | undefined {
    const value = node.member(key);
    return value instanceof RiffleMap ? value : undefined;
}

function kindAlternative(value: RiffleValue): (typeof ALTERNATIVES)[number] {
    return value.kind;
}

/** Iterative depth of a value tree, counting every map or array block. */
function treeDepth(root: RiffleValue): number {
    let max = 0;
    const stack: [RiffleValue, number][] = [[root, 0]];
    while (stack.length > 0) {
        const [value, depth] = stack.pop()!;
        if (depth > max) {
            max = depth;
        }
        if (value instanceof RiffleMap) {
            for (const child of value.values()) {
                stack.push([child, depth + 1]);
            }
        } else if (value instanceof RiffleArray) {
            for (const child of value.items) {
                stack.push([child, depth + 1]);
            }
        }
    }
    return max;
}

// ----------------------------------------------------------------------------- comparison keys

/** The value-model comparison key: equal keys exactly for semantically equal values (§3.2). */
function valueKey(value: RiffleValue): string {
    if (value instanceof RiffleString) {
        return "t:" + value.value;
    }
    return JSON.stringify(structure(value));
}

function structure(value: RiffleValue): unknown {
    if (value instanceof RiffleString) {
        return "t:" + value.value;
    }
    if (value instanceof RiffleNull) {
        return "n";
    }
    if (value instanceof RiffleMap) {
        const keys = [...value.keys()].sort();
        return ["m", keys.map((k) => [k, structure(value.member(k)!)])];
    }
    return ["a", (value as RiffleArray).items.map(structure)];
}

/** The comparison key of §5 for a node type: integer, decimal, text, or the value itself. */
function comparisonKey(value: RiffleValue, type: string | undefined): string {
    if (!(value instanceof RiffleString)) {
        return valueKey(value);
    }
    if (type === "integer") {
        try {
            return "i:" + interpretInt64(value.value).toString();
        } catch {
            return "t:" + value.value;
        }
    }
    if (type === "decimal") {
        try {
            return "d:" + interpretDecimal(value.value).toString();
        } catch {
            return "t:" + value.value;
        }
    }
    return "t:" + value.value;
}

// ------------------------------------------------------------------------------------ validator

/** Resolves `ref` nodes, or returns undefined when a definition is missing or the chain never ends. */
function safeResolve(node: RiffleMap, definitions: RiffleMap | undefined): RiffleMap | undefined {
    const seen = new Set<RiffleMap>();
    let current = node;
    while (typeOf(current) === "ref") {
        if (seen.has(current)) {
            return undefined;
        }
        seen.add(current);
        const name = text(current, "definition");
        const target = name === undefined || definitions === undefined ? undefined : definitions.member(name);
        if (!(target instanceof RiffleMap)) {
            return undefined;
        }
        current = target;
    }
    return current;
}

/** The validation traversal of §12 over the nodes of a schema document. */
class Validator {
    constructor(
        private readonly definitions: RiffleMap | undefined,
        private readonly patterns: Map<RiffleMap, CompiledPattern | null>,
    ) {}

    resolve(node: RiffleMap): RiffleMap {
        const resolved = safeResolve(node, this.definitions);
        if (resolved === undefined) {
            throw new RiffleError("a schema reference does not resolve");
        }
        return resolved;
    }

    private pattern(node: RiffleMap, key: string): CompiledPattern | null {
        let compiled = this.patterns.get(node);
        if (compiled === undefined) {
            const source = text(node, key);
            try {
                compiled = source === undefined ? null : CompiledPattern.compile(source);
            } catch (error) {
                if (!(error instanceof PatternError)) {
                    throw error;
                }
                compiled = null; // an invalid pattern constrains nothing (§11 check 7)
            }
            this.patterns.set(node, compiled);
        }
        return compiled;
    }

    /** Selects the node for a value as §12 steps 1 to 3 do, reporting a selection problem. */
    select(value: RiffleValue, start: RiffleMap, path: RifflePath, problems: Problem[] | undefined): RiffleMap | undefined {
        let node = this.resolve(start);
        if (typeOf(node) === "kindUnion") {
            const alternative = mapMember(node, kindAlternative(value));
            if (alternative === undefined) {
                problems?.push(new Problem("WRONG_KIND", path, value.location, `the union has no alternative for a ${value.kind}`));
                return undefined;
            }
            node = this.resolve(alternative);
        }
        if (typeOf(node) === "taggedUnion") {
            if (!(value instanceof RiffleMap)) {
                problems?.push(new Problem("WRONG_KIND", path, value.location, `expected a map, found ${value.kind}`));
                return undefined;
            }
            const discriminator = text(node, "discriminator")!;
            const tag = value.member(discriminator);
            if (tag === undefined) {
                problems?.push(new Problem("MISSING", path.child(discriminator), value.location, `the discriminator ${discriminator} is absent`));
                return undefined;
            }
            if (!(tag instanceof RiffleString)) {
                problems?.push(new Problem("WRONG_KIND", path.child(discriminator), tag.location, `the discriminator ${discriminator} must be a string`));
                return undefined;
            }
            const selected = mapMember(mapMember(node, "cases")!, tag.value);
            if (selected === undefined) {
                problems?.push(new Problem("NOT_ALLOWED", path.child(discriminator), tag.location, `the discriminator ${discriminator} matches no case`));
                return undefined;
            }
            node = this.resolve(selected);
        }
        return node;
    }

    validate(value: RiffleValue, start: RiffleMap, path: RifflePath, problems: Problem[]): void {
        const node = this.select(value, start, path, problems);
        if (node === undefined) {
            return;
        }
        const type = typeOf(node);
        const location = value.location;
        const required = SCALAR_TYPES.has(type) ? "string" : type === "any" ? undefined : type;
        if (required !== undefined && value.kind !== required) {
            problems.push(new Problem("WRONG_KIND", path, location, `expected ${required === "string" ? `a string (${type})` : required}, found ${value.kind}`));
            return;
        }
        if (value instanceof RiffleString) {
            this.scalar(value, node, type, path, problems);
        } else if (value instanceof RiffleArray && type === "array") {
            this.array(value, node, path, problems);
        } else if (value instanceof RiffleMap && type === "map") {
            this.map(value, node, path, problems);
        }
    }

    private scalar(value: RiffleString, node: RiffleMap, type: string, path: RifflePath, problems: Problem[]): void {
        const location = value.location;
        const values = node.member("values");
        if (type === "integer") {
            let n: bigint;
            try {
                n = interpretInt64(value.value);
            } catch (error) {
                const category = (error as { category?: string }).category === "OUT_OF_RANGE" ? "OUT_OF_RANGE" : "INVALID_FORMAT";
                problems.push(new Problem(category, path, location, category === "OUT_OF_RANGE" ? "outside the 64-bit integer range" : "not an integer"));
                return;
            }
            const min = text(node, "min");
            const max = text(node, "max");
            if (min !== undefined && n < interpretInt64(min)) {
                problems.push(new Problem("OUT_OF_RANGE", path, location, `less than the minimum ${min}`));
            } else if (max !== undefined && n > interpretInt64(max)) {
                problems.push(new Problem("OUT_OF_RANGE", path, location, `greater than the maximum ${max}`));
            }
            this.allowed(value, values, "integer", path, problems);
            return;
        }
        if (type === "decimal") {
            let d: RiffleDecimal;
            try {
                d = interpretDecimal(value.value);
            } catch (error) {
                const category = (error as { category?: string }).category === "OUT_OF_RANGE" ? "OUT_OF_RANGE" : "INVALID_FORMAT";
                problems.push(new Problem(category, path, location, category === "OUT_OF_RANGE" ? "outside the decimal exponent range" : "not a decimal"));
                return;
            }
            const min = text(node, "min");
            const max = text(node, "max");
            if (min !== undefined) {
                const c = d.compare(interpretDecimal(min));
                if (flag(node, "minExclusive") ? c <= 0 : c < 0) {
                    problems.push(new Problem("OUT_OF_RANGE", path, location, `below the minimum ${min}`));
                    this.allowed(value, values, "decimal", path, problems);
                    return;
                }
            }
            if (max !== undefined) {
                const c = d.compare(interpretDecimal(max));
                if (flag(node, "maxExclusive") ? c >= 0 : c > 0) {
                    problems.push(new Problem("OUT_OF_RANGE", path, location, `above the maximum ${max}`));
                }
            }
            this.allowed(value, values, "decimal", path, problems);
            return;
        }
        if (type === "boolean") {
            try {
                interpretBoolean(value.value);
            } catch {
                problems.push(new Problem("INVALID_FORMAT", path, location, "not a boolean"));
            }
            return;
        }
        // string
        if (values !== undefined) {
            this.allowed(value, values, "string", path, problems);
            return;
        }
        const minLength = text(node, "minLength");
        const maxLength = text(node, "maxLength");
        if (minLength !== undefined || maxLength !== undefined) {
            const length = BigInt(codePointCount(value.value));
            if (minLength !== undefined && length < BigInt(minLength)) {
                problems.push(new Problem("INVALID_LENGTH", path, location, `shorter than minLength ${minLength}`));
            } else if (maxLength !== undefined && length > BigInt(maxLength)) {
                problems.push(new Problem("INVALID_LENGTH", path, location, `longer than maxLength ${maxLength}`));
            }
        }
        if (flag(node, "notBlank") && !hasNonBlank(value.value)) {
            problems.push(new Problem("BLANK", path, location, "the string is blank"));
        }
        if (node.has("pattern")) {
            const pattern = this.pattern(node, "pattern");
            if (pattern !== null && !pattern.matches(value.value)) {
                problems.push(new Problem("PATTERN_MISMATCH", path, location, `does not match the pattern ${pattern.source}`));
            }
        }
    }

    private allowed(value: RiffleString, values: RiffleValue | undefined, type: string, path: RifflePath, problems: Problem[]): void {
        if (!(values instanceof RiffleArray)) {
            return;
        }
        const key = comparisonKey(value, type);
        for (const item of values.items) {
            if (comparisonKey(item, type) === key) {
                return;
            }
        }
        problems.push(new Problem("NOT_ALLOWED", path, value.location, "not one of the allowed values"));
    }

    private array(value: RiffleArray, node: RiffleMap, path: RifflePath, problems: Problem[]): void {
        const items = mapMember(node, "items")!;
        value.items.forEach((element, i) => this.validate(element, items, path.index(i), problems));
        const minItems = text(node, "minItems");
        const maxItems = text(node, "maxItems");
        const count = BigInt(value.items.length);
        if (minItems !== undefined && count < BigInt(minItems)) {
            problems.push(new Problem("INVALID_SIZE", path, value.location, `fewer than minItems ${minItems}`));
        } else if (maxItems !== undefined && count > BigInt(maxItems)) {
            problems.push(new Problem("INVALID_SIZE", path, value.location, `more than maxItems ${maxItems}`));
        }
        if (flag(node, "unique")) {
            const itemType = typeOf(this.resolve(items));
            const scalar = SCALAR_TYPES.has(itemType) ? itemType : undefined;
            const seen = new Set<string>();
            value.items.forEach((element, i) => {
                const key = scalar === undefined ? valueKey(element) : comparisonKey(element, scalar);
                if (seen.has(key)) {
                    problems.push(new Problem("DUPLICATE", path.index(i), element.location, "equals an earlier element"));
                } else {
                    seen.add(key);
                }
            });
        }
        const uniqueKey = text(node, "uniqueKey");
        if (uniqueKey !== undefined) {
            const seen = new Set<string>();
            value.items.forEach((element, i) => {
                if (!(element instanceof RiffleMap)) {
                    return;
                }
                const member = element.member(uniqueKey);
                if (member === undefined) {
                    return;
                }
                const memberNode = this.uniqueKeyNode(element, items, uniqueKey);
                const memberType = memberNode === undefined ? undefined : typeOf(memberNode);
                const key = memberType !== undefined && SCALAR_TYPES.has(memberType) ? comparisonKey(member, memberType) : valueKey(member);
                if (seen.has(key)) {
                    problems.push(new Problem("DUPLICATE", path.index(i), element.location, `member ${uniqueKey} equals that of an earlier element`));
                } else {
                    seen.add(key);
                }
            });
        }
    }

    /** The node describing `name` in a map element, as §7 (`uniqueKey`) selects it. */
    private uniqueKeyNode(element: RiffleMap, items: RiffleMap, name: string): RiffleMap | undefined {
        let node = this.resolve(items);
        for (;;) {
            const type = typeOf(node);
            if (type === "kindUnion") {
                const alternative = mapMember(node, "map");
                if (alternative === undefined) {
                    return undefined;
                }
                node = this.resolve(alternative);
            } else if (type === "taggedUnion") {
                const tag = element.member(text(node, "discriminator")!);
                const selected = tag instanceof RiffleString ? mapMember(mapMember(node, "cases")!, tag.value) : undefined;
                if (selected === undefined) {
                    return undefined;
                }
                node = this.resolve(selected);
            } else {
                break;
            }
        }
        if (typeOf(node) !== "map") {
            return undefined;
        }
        const member = mapMember(mapMember(node, "keys") ?? new RiffleMap(), name) ?? mapMember(node, "otherKeys");
        return member === undefined ? undefined : this.resolve(member);
    }

    private map(value: RiffleMap, node: RiffleMap, path: RifflePath, problems: Problem[]): void {
        const keys = mapMember(node, "keys");
        const otherKeys = mapMember(node, "otherKeys");
        for (const [key, member] of value) {
            const declared = keys?.member(key);
            if (declared instanceof RiffleMap) {
                this.validate(member, declared, path.child(key), problems);
            } else if (otherKeys !== undefined) {
                if (node.has("keyPattern")) {
                    const pattern = this.pattern(node, "keyPattern");
                    if (pattern !== null && !pattern.matches(key)) {
                        problems.push(new Problem("PATTERN_MISMATCH", path.child(key), member.location, `the key does not match the keyPattern ${pattern.source}`));
                    }
                }
                this.validate(member, otherKeys, path.child(key), problems);
            } else {
                problems.push(new Problem("UNKNOWN_KEY", path.child(key), member.location, "the key is not declared"));
            }
        }
        if (keys !== undefined) {
            for (const [key, member] of keys) {
                if (member instanceof RiffleMap && !flag(member, "optional") && !value.has(key)) {
                    problems.push(new Problem("MISSING", path.child(key), value.location, `the required member ${key} is absent`));
                }
            }
        }
        const minKeys = text(node, "minKeys");
        const maxKeys = text(node, "maxKeys");
        const count = BigInt(value.size);
        if (minKeys !== undefined && count < BigInt(minKeys)) {
            problems.push(new Problem("INVALID_SIZE", path, value.location, `fewer than minKeys ${minKeys}`));
        } else if (maxKeys !== undefined && count > BigInt(maxKeys)) {
            problems.push(new Problem("INVALID_SIZE", path, value.location, `more than maxKeys ${maxKeys}`));
        }
        const rules = node.member("rules");
        if (rules instanceof RiffleArray) {
            for (const rule of rules.items) {
                if (rule instanceof RiffleMap) {
                    this.rule(value, node, rule, path, problems);
                }
            }
        }
    }

    private rule(value: RiffleMap, node: RiffleMap, rule: RiffleMap, path: RifflePath, problems: Problem[]): void {
        const name = text(rule, "rule");
        const names = ruleKeys(rule);
        const present = names.filter((k) => value.has(k)).length;
        const describe = names.join(", ");
        let ok = true;
        switch (name) {
            case "exactlyOne":
                ok = present === 1;
                break;
            case "atMostOne":
                ok = present <= 1;
                break;
            case "allOrNone":
                ok = present === 0 || present === names.length;
                break;
            case "requires": {
                const key = text(rule, "key")!;
                ok = !value.has(key) || present === names.length;
                break;
            }
            case "memberOf": {
                const key = text(rule, "key")!;
                const arrayName = text(rule, "array")!;
                const keyValue = value.member(key);
                const arrayValue = value.member(arrayName);
                if (keyValue === undefined || !(arrayValue instanceof RiffleArray)) {
                    return;
                }
                const keys = mapMember(node, "keys")!;
                const keyType = typeOf(this.resolve(mapMember(keys, key)!));
                const arrayNode = this.resolve(mapMember(keys, arrayName)!);
                const itemType = typeOf(this.resolve(mapMember(arrayNode, "items")!));
                const wanted = comparisonKey(keyValue, keyType);
                if (!arrayValue.items.some((item) => comparisonKey(item, itemType) === wanted)) {
                    problems.push(new Problem("RULE_VIOLATION", path.child(key), keyValue.location, `memberOf: ${key} is not an element of ${arrayName}`));
                }
                return;
            }
        }
        if (!ok) {
            problems.push(new Problem("RULE_VIOLATION", path, value.location, `${name ?? "rule"}: ${describe}`));
        }
    }
}

function hasNonBlank(text: string): boolean {
    for (let i = 0; i < text.length; i++) {
        const c = text.charCodeAt(i);
        if (c !== 0x09 && c !== 0x0a && c !== 0x0d && c !== 0x20) {
            return true;
        }
    }
    return false;
}

function ruleKeys(rule: RiffleMap): string[] {
    const keys = rule.member("keys");
    if (!(keys instanceof RiffleArray)) {
        return [];
    }
    return keys.items.filter((k): k is RiffleString => k instanceof RiffleString).map((k) => k.value);
}

// ------------------------------------------------------------------------------------- defaults

/** Copies a schema value as an inserted default: no location, with the path of its new position. */
function copyDefault(value: RiffleValue, path: RifflePath): RiffleValue {
    if (value instanceof RiffleString) {
        return new RiffleString(value.value, { path });
    }
    if (value instanceof RiffleNull) {
        return new RiffleNull({ path });
    }
    if (value instanceof RiffleMap) {
        return new RiffleMap(
            [...value].map(([k, v]) => [k, copyDefault(v, path.child(k))] as [string, RiffleValue]),
            { path },
        );
    }
    return new RiffleArray(
        (value as RiffleArray).items.map((v, i) => copyDefault(v, path.index(i))),
        { path },
    );
}

// --------------------------------------------------------------------------------------- loading

interface WalkTask {
    readonly node: RiffleMap;
    readonly path: RifflePath;
    readonly member: boolean;
    readonly root: boolean;
    readonly definition: string | undefined;
}

class SemanticChecker {
    private readonly problems: Problem[] = [];
    private readonly definitions: RiffleMap | undefined;
    private readonly walked = new Set<string>();
    private readonly validator: Validator;

    constructor(private readonly document: RiffleMap) {
        this.definitions = mapMember(document, "definitions");
        this.validator = new Validator(this.definitions, new Map());
    }

    private resolve(node: RiffleMap): RiffleMap | undefined {
        return safeResolve(node, this.definitions);
    }

    run(): Problem[] {
        const definitionsPath = RifflePath.ROOT.child("definitions");
        for (const top of this.document.keys()) {
            if (top === "root") {
                this.walk({ node: mapMember(this.document, "root")!, path: RifflePath.ROOT.child("root"), member: false, root: true, definition: undefined });
            } else if (top === "definitions" && this.definitions !== undefined) {
                for (const [name, node] of this.definitions) {
                    if (node instanceof RiffleMap && !this.walked.has(name)) {
                        this.walk({ node, path: definitionsPath.child(name), member: false, root: false, definition: name });
                    }
                }
            }
        }
        this.unused();
        this.circular();
        return this.problems;
    }

    private walk(first: WalkTask): void {
        const stack: WalkTask[] = [first];
        while (stack.length > 0) {
            const task = stack.pop()!;
            if (task.definition !== undefined) {
                if (this.walked.has(task.definition)) {
                    continue;
                }
                this.walked.add(task.definition);
            }
            const problem = this.check(task);
            if (problem !== undefined) {
                this.problems.push(problem);
            }
            const children: WalkTask[] = [];
            const { node, path } = task;
            const keys = mapMember(node, "keys");
            if (keys !== undefined && typeOf(node) === "map") {
                for (const [name, child] of keys) {
                    if (child instanceof RiffleMap) {
                        children.push({ node: child, path: path.child("keys").child(name), member: true, root: false, definition: undefined });
                    }
                }
            }
            const otherKeys = mapMember(node, "otherKeys");
            if (otherKeys !== undefined) {
                children.push({ node: otherKeys, path: path.child("otherKeys"), member: false, root: false, definition: undefined });
            }
            const items = mapMember(node, "items");
            if (items !== undefined) {
                children.push({ node: items, path: path.child("items"), member: false, root: false, definition: undefined });
            }
            const cases = mapMember(node, "cases");
            if (cases !== undefined && typeOf(node) === "taggedUnion") {
                for (const [name, child] of cases) {
                    if (child instanceof RiffleMap) {
                        children.push({ node: child, path: path.child("cases").child(name), member: false, root: false, definition: undefined });
                    }
                }
            }
            if (typeOf(node) === "kindUnion") {
                for (const alternative of ALTERNATIVES) {
                    const child = mapMember(node, alternative);
                    if (child !== undefined) {
                        children.push({ node: child, path: path.child(alternative), member: false, root: false, definition: undefined });
                    }
                }
            }
            if (typeOf(node) === "ref") {
                const name = text(node, "definition");
                const target = name === undefined ? undefined : this.definitions?.member(name);
                if (name !== undefined && target instanceof RiffleMap && !this.walked.has(name)) {
                    children.push({ node: target, path: RifflePath.ROOT.child("definitions").child(name), member: false, root: false, definition: name });
                }
            }
            for (let i = children.length - 1; i >= 0; i--) {
                stack.push(children[i]!);
            }
        }
    }

    /** Runs checks 1 to 8 of §11 at one node and returns its first problem. */
    private check(task: WalkTask): Problem | undefined {
        const { node, path } = task;
        const type = typeOf(node);
        const at = (category: ProblemCategory, reason: string): Problem => new Problem(category, path, node.location, reason);
        // 1. keyword combinations and bounds
        const constraint = this.constraintProblem(node, type, task.member);
        if (constraint !== undefined) {
            return at("INVALID_CONSTRAINT", constraint);
        }
        // 2. patterns
        for (const key of ["pattern", "keyPattern"]) {
            const value = node.member(key);
            if (value instanceof RiffleString) {
                try {
                    CompiledPattern.compile(value.value);
                } catch (error) {
                    if (!(error instanceof PatternError)) {
                        throw error;
                    }
                    return new Problem("INVALID_PATTERN", path.child(key), value.location, `the ${key} is not a valid I-Regexp`);
                }
            }
        }
        // 3. taggedUnion cases
        if (type === "taggedUnion") {
            const discriminator = text(node, "discriminator")!;
            for (const [name, child] of mapMember(node, "cases") ?? new RiffleMap()) {
                if (!(child instanceof RiffleMap)) {
                    continue;
                }
                const resolved = this.resolve(child);
                if (resolved === undefined) {
                    continue;
                }
                let usable = typeOf(resolved) === "map";
                if (usable) {
                    const member = mapMember(mapMember(resolved, "keys") ?? new RiffleMap(), discriminator);
                    if (member === undefined || flag(member, "optional")) {
                        usable = false;
                    } else {
                        const memberNode = this.resolve(member);
                        usable = memberNode === undefined || typeOf(memberNode) === "string";
                    }
                }
                if (!usable) {
                    return new Problem("INVALID_CONSTRAINT", path.child("cases").child(name), child.location, `case ${name} must be a map that declares the discriminator ${discriminator} as a required string member`);
                }
            }
        }
        // 4. kindUnion alternatives
        if (type === "kindUnion") {
            const present = ALTERNATIVES.filter((a) => node.has(a));
            if (present.length < 2) {
                return at("INVALID_CONSTRAINT", "a kindUnion needs at least two alternatives");
            }
            for (const alternative of present) {
                const child = mapMember(node, alternative)!;
                const resolved = this.resolve(child);
                if (resolved !== undefined && !alternativeFits(alternative, typeOf(resolved))) {
                    return new Problem("INVALID_CONSTRAINT", path.child(alternative), child.location, `the ${alternative} alternative has the wrong node type`);
                }
            }
        }
        // 5. ref target exists
        if (type === "ref") {
            const name = text(node, "definition");
            if (name === undefined || !(this.definitions?.member(name) instanceof RiffleMap)) {
                return new Problem("UNKNOWN_DEFINITION", path.child("type"), node.member("type")?.location, `the definition ${name ?? ""} is not declared`);
            }
        }
        // 6. root kind
        if (task.root) {
            const resolved = this.resolve(node);
            if (resolved !== undefined && typeOf(resolved) !== "map" && typeOf(resolved) !== "taggedUnion") {
                return at("INVALID_ROOT", "the root must resolve to a map or taggedUnion node");
            }
        }
        // 7. default satisfies its member node
        const defaultValue = node.member("default");
        if (task.member && defaultValue !== undefined && this.defaultCheckable(node)) {
            const problems: Problem[] = [];
            this.validator.validate(defaultValue, node, path.child("default"), problems);
            if (problems.length > 0) {
                return new Problem("INVALID_DEFAULT", path.child("default"), defaultValue.location, "the default does not satisfy its node");
            }
        }
        // 8. rules
        if (type === "map") {
            const rules = node.member("rules");
            if (rules instanceof RiffleArray) {
                for (let i = 0; i < rules.items.length; i++) {
                    const rule = rules.items[i]!;
                    if (rule instanceof RiffleMap && !this.ruleWellFormed(node, rule)) {
                        return new Problem("INVALID_RULE", path.child("rules").index(i), rule.location, `rule ${text(rule, "rule") ?? ""} is not well-formed`);
                    }
                }
            }
        }
        return undefined;
    }

    private constraintProblem(node: RiffleMap, type: string, member: boolean): string | undefined {
        if (node.has("values") && CONSTRAINTS.some((k) => node.has(k))) {
            return "values cannot be combined with another constraint";
        }
        const count = (key: string): bigint | undefined => {
            const value = text(node, key);
            return value === undefined ? undefined : BigInt(value);
        };
        for (const [lo, hi] of [["minLength", "maxLength"], ["minKeys", "maxKeys"], ["minItems", "maxItems"]] as const) {
            const a = count(lo);
            const b = count(hi);
            if (a !== undefined && b !== undefined && a > b) {
                return `${lo} is greater than ${hi}`;
            }
        }
        const min = text(node, "min");
        const max = text(node, "max");
        if (type === "integer" && min !== undefined && max !== undefined && interpretInt64(min) > interpretInt64(max)) {
            return "min is greater than max";
        }
        if (type === "decimal") {
            if ((flag(node, "minExclusive") && min === undefined) || (flag(node, "maxExclusive") && max === undefined)) {
                return "an exclusive flag needs its bound";
            }
            if (min !== undefined && max !== undefined) {
                const c = interpretDecimal(min).compare(interpretDecimal(max));
                const exclusive = flag(node, "minExclusive") || flag(node, "maxExclusive");
                if (exclusive ? c >= 0 : c > 0) {
                    return "the bounds leave an empty range";
                }
            }
        }
        if (node.has("keyPattern") && !node.has("otherKeys")) {
            return "keyPattern requires otherKeys";
        }
        if (node.has("unique") && node.has("uniqueKey")) {
            return "unique and uniqueKey cannot both appear";
        }
        if (!member && (node.has("optional") || node.has("default"))) {
            return "optional and default belong only on a member node";
        }
        if (node.has("default") && !flag(node, "optional")) {
            return "default requires optional = true";
        }
        const values = node.member("values");
        if (values instanceof RiffleArray) {
            const seen = new Set<string>();
            for (const item of values.items) {
                const key = comparisonKey(item, type);
                if (seen.has(key)) {
                    return "values holds two equal entries";
                }
                seen.add(key);
            }
        }
        return undefined;
    }

    /** Whether the default of a member node can be checked (§11 check 7 exclusions). */
    private defaultCheckable(member: RiffleMap): boolean {
        const seen = new Set<RiffleMap>();
        const stack = [member];
        while (stack.length > 0) {
            const node = stack.pop()!;
            if (seen.has(node)) {
                continue;
            }
            seen.add(node);
            const type = typeOf(node);
            if (type === "ref") {
                const target = this.resolve(node);
                if (target === undefined) {
                    return false;
                }
                stack.push(target);
                continue;
            }
            if (type === "kindUnion") {
                for (const alternative of ALTERNATIVES) {
                    const child = mapMember(node, alternative);
                    if (child === undefined) {
                        continue;
                    }
                    const resolved = this.resolve(child);
                    if (resolved === undefined || !alternativeFits(alternative, typeOf(resolved))) {
                        return false;
                    }
                    stack.push(child);
                }
            }
            if (type === "taggedUnion") {
                for (const child of (mapMember(node, "cases") ?? new RiffleMap()).values()) {
                    if (!(child instanceof RiffleMap)) {
                        continue;
                    }
                    const resolved = this.resolve(child);
                    if (resolved === undefined || typeOf(resolved) !== "map") {
                        return false;
                    }
                    stack.push(child);
                }
            }
            const keys = mapMember(node, "keys");
            if (keys !== undefined && type === "map") {
                for (const child of keys.values()) {
                    if (child instanceof RiffleMap) {
                        stack.push(child);
                    }
                }
            }
            for (const key of ["otherKeys", "items"]) {
                const child = mapMember(node, key);
                if (child !== undefined) {
                    stack.push(child);
                }
            }
        }
        return true;
    }

    private ruleWellFormed(node: RiffleMap, rule: RiffleMap): boolean {
        const keys = mapMember(node, "keys") ?? new RiffleMap();
        const name = text(rule, "rule");
        const names = ruleKeys(rule);
        if (new Set(names).size !== names.length) {
            return false;
        }
        const declaredOptional = (key: string): boolean => {
            const member = mapMember(keys, key);
            return member !== undefined && flag(member, "optional");
        };
        switch (name) {
            case "exactlyOne":
            case "atMostOne":
            case "allOrNone":
                return names.length >= 2 && names.every(declaredOptional);
            case "requires": {
                const key = text(rule, "key");
                return key !== undefined && keys.has(key) && names.length >= 1 && names.every(declaredOptional);
            }
            case "memberOf": {
                const key = text(rule, "key");
                const arrayName = text(rule, "array");
                const keyMember = key === undefined ? undefined : mapMember(keys, key);
                const arrayMember = arrayName === undefined ? undefined : mapMember(keys, arrayName);
                if (keyMember === undefined || arrayMember === undefined) {
                    return false;
                }
                const keyNode = this.resolve(keyMember);
                const arrayNode = this.resolve(arrayMember);
                if (keyNode === undefined || arrayNode === undefined) {
                    return true; // the reference's own check reports it
                }
                if (!SCALAR_TYPES.has(typeOf(keyNode)) || typeOf(arrayNode) !== "array") {
                    return false;
                }
                const items = mapMember(arrayNode, "items");
                const itemNode = items === undefined ? undefined : this.resolve(items);
                if (itemNode === undefined) {
                    return true;
                }
                return typeOf(itemNode) === typeOf(keyNode);
            }
            default:
                return false;
        }
    }

    /** Names of the definitions that `node` refers to, at every position. */
    private references(start: RiffleMap, consumingToo: boolean): string[] {
        const out: string[] = [];
        // Document-order traversal of node positions.
        const stack: RiffleMap[] = [start];
        while (stack.length > 0) {
            const node = stack.pop()!;
            const type = typeOf(node);
            if (type === "ref") {
                const name = text(node, "definition");
                if (name !== undefined) {
                    out.push(name);
                }
                continue;
            }
            const children: RiffleMap[] = [];
            for (const [key, value] of node) {
                if (!(value instanceof RiffleMap)) {
                    continue;
                }
                if (type === "taggedUnion" && key === "cases") {
                    children.push(...[...value.values()].filter((v): v is RiffleMap => v instanceof RiffleMap));
                } else if (type === "kindUnion" && (ALTERNATIVES as readonly string[]).includes(key)) {
                    children.push(value);
                } else if (consumingToo && type === "map" && key === "keys") {
                    children.push(...[...value.values()].filter((v): v is RiffleMap => v instanceof RiffleMap));
                } else if (consumingToo && (key === "otherKeys" || key === "items")) {
                    children.push(value);
                }
            }
            for (let i = children.length - 1; i >= 0; i--) {
                stack.push(children[i]!);
            }
        }
        return out;
    }

    /** Pass 9: definitions not reachable from `root`. */
    private unused(): void {
        if (this.definitions === undefined) {
            return;
        }
        const reachable = new Set<string>();
        const root = mapMember(this.document, "root");
        const queue: RiffleMap[] = root === undefined ? [] : [root];
        while (queue.length > 0) {
            const node = queue.pop()!;
            for (const name of this.references(node, true)) {
                const target = this.definitions.member(name);
                if (!reachable.has(name) && target instanceof RiffleMap) {
                    reachable.add(name);
                    queue.push(target);
                }
            }
        }
        for (const [name, value] of this.definitions) {
            if (!reachable.has(name)) {
                this.problems.push(new Problem("UNUSED_DEFINITION", RifflePath.ROOT.child("definitions").child(name), value.location, `the definition ${name} is not reachable from root`));
            }
        }
    }

    /** Pass 10: one problem per strongly connected set of non-consuming references. */
    private circular(): void {
        const definitions = this.definitions;
        if (definitions === undefined) {
            return;
        }
        const names = [...definitions.keys()];
        const order = new Map(names.map((n, i) => [n, i]));
        const edges = new Map<string, string[]>();
        for (const [name, value] of definitions) {
            edges.set(name, value instanceof RiffleMap ? this.references(value, false).filter((t) => order.has(t)) : []);
        }
        // Tarjan's algorithm, iterative.
        const index = new Map<string, number>();
        const low = new Map<string, number>();
        const onStack = new Set<string>();
        const stack: string[] = [];
        const components: string[][] = [];
        let counter = 0;
        for (const start of names) {
            if (index.has(start)) {
                continue;
            }
            const work: [string, number][] = [[start, 0]];
            while (work.length > 0) {
                const frame = work[work.length - 1]!;
                const [v, i] = frame;
                if (i === 0) {
                    index.set(v, counter);
                    low.set(v, counter);
                    counter++;
                    stack.push(v);
                    onStack.add(v);
                }
                const targets = edges.get(v)!;
                if (i < targets.length) {
                    frame[1] = i + 1;
                    const w = targets[i]!;
                    if (!index.has(w)) {
                        work.push([w, 0]);
                    } else if (onStack.has(w)) {
                        low.set(v, Math.min(low.get(v)!, index.get(w)!));
                    }
                    continue;
                }
                work.pop();
                if (work.length > 0) {
                    const parent = work[work.length - 1]![0];
                    low.set(parent, Math.min(low.get(parent)!, low.get(v)!));
                }
                if (low.get(v) === index.get(v)) {
                    const component: string[] = [];
                    let w: string;
                    do {
                        w = stack.pop()!;
                        onStack.delete(w);
                        component.push(w);
                    } while (w !== v);
                    components.push(component);
                }
            }
        }
        const cycles = components
            .filter((c) => c.length > 1 || edges.get(c[0]!)!.includes(c[0]!))
            .map((c) => c.sort((a, b) => order.get(a)! - order.get(b)!))
            .sort((a, b) => order.get(a[0]!)! - order.get(b[0]!)!);
        for (const cycle of cycles) {
            const first = cycle[0]!;
            const members = new Set(cycle);
            const located = this.firstRefNaming(definitions.member(first) as RiffleMap, RifflePath.ROOT.child("definitions").child(first), members);
            const path = located?.path ?? RifflePath.ROOT.child("definitions").child(first);
            this.problems.push(new Problem("CIRCULAR_DEFINITION", path, located?.location, `the definitions ${cycle.join(", ")} form a reference cycle that consumes no data`));
        }
    }

    /** The `type` entry of the first ref node in document order under `start` that names one of `names`. */
    private firstRefNaming(start: RiffleMap, startPath: RifflePath, names: Set<string>): { path: RifflePath; location: Location | undefined } | undefined {
        const stack: [RiffleValue, RifflePath][] = [[start, startPath]];
        while (stack.length > 0) {
            const [value, path] = stack.pop()!;
            if (value instanceof RiffleMap) {
                if (typeOf(value) === "ref" && names.has(text(value, "definition") ?? "")) {
                    return { path: path.child("type"), location: value.member("type")?.location };
                }
                const children = [...value].filter(([key]) => key !== "default");
                for (let i = children.length - 1; i >= 0; i--) {
                    const [key, child] = children[i]!;
                    stack.push([child, path.child(key)]);
                }
            } else if (value instanceof RiffleArray) {
                for (let i = value.items.length - 1; i >= 0; i--) {
                    stack.push([value.items[i]!, path.index(i)]);
                }
            }
        }
        return undefined;
    }
}

function alternativeFits(alternative: string, type: string): boolean {
    switch (alternative) {
        case "string":
            return SCALAR_TYPES.has(type);
        case "map":
            return type === "map" || type === "taggedUnion";
        case "array":
            return type === "array";
        default:
            return type === "null";
    }
}

// ---------------------------------------------------------------------------------------- schema

/** Proves that a constructor call comes from `load` or `fromDocument` inside this module. */
const LOADED: unique symbol = Symbol("RiffleSchema.loaded");

/** A loaded, immutable schema. Validation never inserts or changes anything; it is safe to reuse. */
export class RiffleSchema {
    readonly #document: RiffleMap;
    readonly #root: RiffleMap;
    readonly #validator: Validator;
    readonly #maxDepth: number;

    static #meta: RiffleSchema | undefined;

    /** The meta-schema used by phase 2, trusted without its own phase 2 and 3 (see below). */
    static #metaSchema(): RiffleSchema {
        // A unit test shows that the meta-schema loads through all three phases and validates
        // itself, as SCHEMA_SPEC.md §15 requires.
        RiffleSchema.#meta ??= new RiffleSchema(LOADED, parseOne(META_SCHEMA_TEXT), 256);
        return RiffleSchema.#meta;
    }

    /** Only `load` and `fromDocument` construct a schema, after all three load phases pass. */
    private constructor(token: typeof LOADED, document: RiffleMap, maxDepth: number) {
        if (token !== LOADED) {
            throw new RiffleError("use RiffleSchema.load or RiffleSchema.fromDocument to obtain a schema");
        }
        this.#document = document;
        this.#root = mapMember(document, "root")!;
        const definitions = mapMember(document, "definitions");
        // Precompile every pattern so that a loaded schema is never mutated while validating.
        const patterns = new Map<RiffleMap, CompiledPattern | null>();
        const validator = new Validator(definitions, patterns);
        this.#validator = validator;
        this.#maxDepth = maxDepth;
        const stack: RiffleValue[] = [document];
        while (stack.length > 0) {
            const value = stack.pop()!;
            if (value instanceof RiffleMap) {
                for (const key of ["pattern", "keyPattern"]) {
                    const source = text(value, key);
                    if (source !== undefined && value.has("type")) {
                        try {
                            patterns.set(value, CompiledPattern.compile(source));
                        } catch {
                            patterns.set(value, null);
                        }
                    }
                }
                stack.push(...value.values());
            } else if (value instanceof RiffleArray) {
                stack.push(...value.items);
            }
        }
        Object.freeze(this);
    }

    /** Parses and loads a schema document (§11). Throws `RiffleSchemaError` with the ordered problems. */
    static load(input: string | Uint8Array, options?: RiffleOptions): RiffleSchema {
        const documents = parse(input, options);
        if (documents.length !== 1) {
            throw new RiffleDocumentCountError(documents.length);
        }
        return RiffleSchema.fromDocument(documents[0]!, options);
    }

    /** Loads a schema from a document that is already parsed or built in code (§11). */
    static fromDocument(document: RiffleMap, options?: RiffleOptions): RiffleSchema {
        const maxDepth = resolveMaxDepth(options);
        if (!(document instanceof RiffleMap)) {
            throw new RiffleError("a schema document must be a map");
        }
        if (treeDepth(document) > maxDepth) {
            throw new RiffleLimitError(`the schema document nests deeper than the limit ${maxDepth}`);
        }
        const rootPath = document.path ?? RifflePath.ROOT;
        // Phase 1: version.
        const version = document.member("riffleSchema");
        if (version === undefined) {
            throw new RiffleSchemaError([new Problem("MISSING", rootPath.child("riffleSchema"), document.location, "the schema has no riffleSchema key")]);
        }
        if (!(version instanceof RiffleString) || version.value !== "0.1.0") {
            throw new RiffleSchemaError([new Problem("UNSUPPORTED_VERSION", rootPath.child("riffleSchema"), version.location, "riffleSchema must be 0.1.0")]);
        }
        // Phase 2: structure against the meta-schema.
        const structural = RiffleSchema.#metaSchema().validate(document);
        if (structural.length > 0) {
            throw new RiffleSchemaError(structural);
        }
        // Phase 3: semantics.
        const semantic = new SemanticChecker(document).run();
        if (semantic.length > 0) {
            throw new RiffleSchemaError(semantic);
        }
        return new RiffleSchema(LOADED, document, maxDepth);
    }

    /** The schema document this schema was loaded from. */
    get document(): RiffleMap {
        return this.#document;
    }

    /**
     * Validates a value against the root node and returns every problem in the order of §12; an
     * empty list means the value is valid.
     */
    validate(value: RiffleValue): Problem[] {
        if (!(value instanceof RiffleValue)) {
            throw new RiffleError("validate needs a RiffleValue");
        }
        if (treeDepth(value) > this.#maxDepth) {
            throw new RiffleLimitError(`the value nests deeper than the limit ${this.#maxDepth}`);
        }
        const problems: Problem[] = [];
        this.#validator.validate(value, this.#root, value.path ?? RifflePath.ROOT, problems);
        return problems;
    }

    /**
     * Applies defaults (§13): validates first and throws `RiffleValidationError` on any problem;
     * otherwise returns a new tree with absent optional members that declare a default filled in.
     */
    applyDefaults(document: RiffleMap): RiffleMap {
        const problems = this.validate(document);
        if (problems.length > 0) {
            throw new RiffleValidationError(problems);
        }
        return this.fill(document, this.#root, document.path ?? RifflePath.ROOT, 0) as RiffleMap;
    }

    /** Fills defaults under `value`; the caller has already checked the depth of `value`. */
    private fill(value: RiffleValue, start: RiffleMap, path: RifflePath, depth: number): RiffleValue {
        if (value instanceof RiffleString || value instanceof RiffleNull) {
            return value;
        }
        const node = this.#validator.select(value, start, path, undefined);
        if (node === undefined || typeOf(node) === "any") {
            return value;
        }
        if (value instanceof RiffleArray) {
            const items = mapMember(node, "items");
            if (typeOf(node) !== "array" || items === undefined) {
                return value;
            }
            let changed = false;
            const filled = value.items.map((element, i) => {
                const result = this.fillChild(element, items, path.index(i), depth + 1);
                changed ||= result !== element;
                return result;
            });
            return changed ? new RiffleArray(filled, { location: value.location, path: value.path ?? path }) : value;
        }
        const map = value as RiffleMap;
        if (typeOf(node) !== "map") {
            return value;
        }
        const keys = mapMember(node, "keys");
        const otherKeys = mapMember(node, "otherKeys");
        let changed = false;
        const entries: [string, RiffleValue][] = [];
        for (const [key, member] of map) {
            const memberNode = mapMember(keys ?? new RiffleMap(), key) ?? otherKeys;
            const result = memberNode === undefined ? member : this.fillChild(member, memberNode, path.child(key), depth + 1);
            changed ||= result !== member;
            entries.push([key, result]);
        }
        if (keys !== undefined) {
            for (const [key, memberNode] of keys) {
                if (memberNode instanceof RiffleMap && !map.has(key) && memberNode.has("default")) {
                    const inserted = copyDefault(memberNode.member("default")!, path.child(key));
                    entries.push([key, this.fillChild(inserted, memberNode, path.child(key), depth + 1)]);
                    changed = true;
                }
            }
        }
        return changed ? new RiffleMap(entries, { location: map.location, path: map.path ?? path }) : value;
    }

    private fillChild(value: RiffleValue, node: RiffleMap, path: RifflePath, depth: number): RiffleValue {
        if ((value instanceof RiffleMap || value instanceof RiffleArray) && depth > this.#maxDepth) {
            throw new RiffleLimitError(`filling defaults would nest deeper than the limit ${this.#maxDepth}`);
        }
        return this.fill(value, node, path, depth);
    }
}

// --------------------------------------------------------------------------------------- streams

/** One schema for every document, one schema per document, or a host selector. */
export type SchemaSelection = RiffleSchema | readonly RiffleSchema[] | ((index: number, document: RiffleMap) => RiffleSchema | undefined);

function selectSchemas(documents: readonly RiffleMap[], selection: SchemaSelection): RiffleSchema[] {
    if (selection instanceof RiffleSchema) {
        return documents.map(() => selection);
    }
    if (Array.isArray(selection)) {
        if (selection.length !== documents.length) {
            throw new RiffleConfigurationError(`the schema list holds ${selection.length} schemas for ${documents.length} documents`);
        }
        return selection.map((schema, i) => {
            if (!(schema instanceof RiffleSchema)) {
                throw new RiffleConfigurationError(`no schema is selected for document ${i}`);
            }
            return schema;
        });
    }
    if (typeof selection === "function") {
        return documents.map((document, i) => {
            const schema = selection(i, document);
            if (!(schema instanceof RiffleSchema)) {
                throw new RiffleConfigurationError(`no schema is selected for document ${i}`);
            }
            return schema;
        });
    }
    throw new RiffleConfigurationError("a schema selection must be a schema, a list of schemas, or a selector");
}

/** Validates every document of a stream independently (§12 Streams). */
export function validateDocuments(documents: readonly RiffleMap[], selection: SchemaSelection): DocumentProblem[] {
    const schemas = selectSchemas(documents, selection);
    const problems: DocumentProblem[] = [];
    documents.forEach((document, i) => {
        for (const problem of schemas[i]!.validate(document)) {
            problems.push(new DocumentProblem(i, problem));
        }
    });
    return problems;
}

/** Applies defaults to every document atomically (§13 Streams). */
export function applyDefaultsDocuments(documents: readonly RiffleMap[], selection: SchemaSelection): RiffleMap[] {
    const schemas = selectSchemas(documents, selection);
    const problems = validateDocuments(documents, schemas);
    if (problems.length > 0) {
        throw new RiffleStreamValidationError(problems);
    }
    return documents.map((document, i) => schemas[i]!.applyDefaults(document));
}

/** Parses a single document and validates it; throws `RiffleValidationError` when it is invalid. */
export function parseWithSchema(input: string | Uint8Array, schema: RiffleSchema, options?: RiffleOptions): RiffleMap {
    const document = parseOne(input, options);
    const problems = schema.validate(document);
    if (problems.length > 0) {
        throw new RiffleValidationError(problems);
    }
    return document;
}
