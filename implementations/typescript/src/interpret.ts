// Value interpretations of LANGUAGE_SPEC.md §13. Every grammar is matched by hand against the
// whole string; no host number or boolean parser decides what is accepted.

import { RiffleAccessError } from "./errors.js";

const INT64_MIN = -(2n ** 63n);
const INT64_MAX = 2n ** 63n - 1n;
const INT32_MIN = -(2n ** 31n);
const INT32_MAX = 2n ** 31n - 1n;
const EXPONENT_MIN = -2147483647n;
const EXPONENT_MAX = 2147483648n;

function isDigit(c: number): boolean {
    return c >= 0x30 && c <= 0x39;
}

/** Returns the index after `-?(0|[1-9][0-9]*)` starting at 0, or -1 when it does not match. */
function scanInteger(text: string): number {
    let i = 0;
    if (text.charCodeAt(0) === 0x2d) {
        i = 1;
    }
    if (i >= text.length) {
        return -1;
    }
    const c = text.charCodeAt(i);
    if (c === 0x30) {
        return i + 1;
    }
    if (c < 0x31 || c > 0x39) {
        return -1;
    }
    i++;
    while (i < text.length && isDigit(text.charCodeAt(i))) {
        i++;
    }
    return i;
}

/** Returns whether `text` matches the integer grammar `-?(0|[1-9][0-9]*)`. */
export function isIntegerText(text: string): boolean {
    return scanInteger(text) === text.length && text.length > 0;
}

/** Interprets a string as a signed 64-bit integer (§13.1). */
export function interpretInt64(text: string): bigint {
    if (!isIntegerText(text)) {
        throw new RiffleAccessError("INVALID_FORMAT", "not an integer");
    }
    const value = BigInt(text);
    if (value < INT64_MIN || value > INT64_MAX) {
        throw new RiffleAccessError("OUT_OF_RANGE", "outside the signed 64-bit integer range");
    }
    return value;
}

/** Interprets a string as a signed 32-bit integer (§13.1). */
export function interpretInt32(text: string): number {
    if (!isIntegerText(text)) {
        throw new RiffleAccessError("INVALID_FORMAT", "not an integer");
    }
    const value = BigInt(text);
    if (value < INT32_MIN || value > INT32_MAX) {
        throw new RiffleAccessError("OUT_OF_RANGE", "outside the signed 32-bit integer range");
    }
    return Number(value);
}

/** Interprets a string as a boolean: exactly `true` or `false` (§13.1). */
export function interpretBoolean(text: string): boolean {
    if (text === "true") {
        return true;
    }
    if (text === "false") {
        return false;
    }
    throw new RiffleAccessError("INVALID_FORMAT", "not a boolean");
}

/**
 * An exact decimal (§13.2): `(-1)^sign * coefficient * 10^exponent`, normalized so that the
 * coefficient has no leading or trailing zeros, and zero is `0E0` with no sign.
 */
export class RiffleDecimal {
    /** Whether the value is negative; zero is never negative. */
    readonly negative: boolean;
    /** The coefficient digits, without leading or trailing zeros; `"0"` for zero. */
    readonly coefficient: string;
    /** The normalized exponent. */
    readonly exponent: bigint;

    private constructor(negative: boolean, coefficient: string, exponent: bigint) {
        this.negative = negative;
        this.coefficient = coefficient;
        this.exponent = exponent;
        Object.freeze(this);
    }

    /** Parses the decimal grammar of §13.1 and normalizes it as §13.2 requires. */
    static parse(text: string): RiffleDecimal {
        const intEnd = scanInteger(text);
        if (intEnd < 0 || text.length === 0) {
            throw new RiffleAccessError("INVALID_FORMAT", "not a decimal");
        }
        const negative = text.charCodeAt(0) === 0x2d;
        let i = intEnd;
        const intDigits = text.slice(negative ? 1 : 0, intEnd);
        let fracDigits = "";
        if (i < text.length && text.charCodeAt(i) === 0x2e) {
            const start = i + 1;
            i = start;
            while (i < text.length && isDigit(text.charCodeAt(i))) {
                i++;
            }
            if (i === start) {
                throw new RiffleAccessError("INVALID_FORMAT", "not a decimal");
            }
            fracDigits = text.slice(start, i);
        }
        let exponentValue = 0n;
        if (i < text.length && (text.charCodeAt(i) === 0x65 || text.charCodeAt(i) === 0x45)) {
            i++;
            let expNegative = false;
            if (i < text.length && (text.charCodeAt(i) === 0x2b || text.charCodeAt(i) === 0x2d)) {
                expNegative = text.charCodeAt(i) === 0x2d;
                i++;
            }
            const start = i;
            while (i < text.length && isDigit(text.charCodeAt(i))) {
                i++;
            }
            if (i === start) {
                throw new RiffleAccessError("INVALID_FORMAT", "not a decimal");
            }
            exponentValue = BigInt(text.slice(start, i));
            if (expNegative) {
                exponentValue = -exponentValue;
            }
        }
        if (i !== text.length) {
            throw new RiffleAccessError("INVALID_FORMAT", "not a decimal");
        }
        const digits = intDigits + fracDigits;
        let first = 0;
        while (first < digits.length && digits.charCodeAt(first) === 0x30) {
            first++;
        }
        if (first === digits.length) {
            return RiffleDecimal.ZERO;
        }
        let last = digits.length;
        while (digits.charCodeAt(last - 1) === 0x30) {
            last--;
        }
        const trailing = digits.length - last;
        const exponent = exponentValue - BigInt(fracDigits.length) + BigInt(trailing);
        if (exponent < EXPONENT_MIN || exponent > EXPONENT_MAX) {
            throw new RiffleAccessError("OUT_OF_RANGE", "the decimal exponent is outside the supported range");
        }
        return new RiffleDecimal(negative, digits.slice(first, last), exponent);
    }

    static readonly ZERO: RiffleDecimal = new RiffleDecimal(false, "0", 0n);

    /** Returns whether this decimal is zero. */
    isZero(): boolean {
        return this.coefficient === "0";
    }

    /** Mathematical equality. */
    equals(other: RiffleDecimal): boolean {
        return this.negative === other.negative && this.coefficient === other.coefficient && this.exponent === other.exponent;
    }

    /** Returns a negative number, zero, or a positive number as this is less than, equal to, or greater than `other`. */
    compare(other: RiffleDecimal): number {
        if (this.isZero() || other.isZero()) {
            const a = this.isZero() ? 0 : this.negative ? -1 : 1;
            const b = other.isZero() ? 0 : other.negative ? -1 : 1;
            return a - b;
        }
        if (this.negative !== other.negative) {
            return this.negative ? -1 : 1;
        }
        const magnitude = compareMagnitude(this, other);
        return this.negative ? -magnitude : magnitude;
    }

    /** Renders the normalized form `[-]<coefficient>E<exponent>`, such as `15E-1` or `0E0`. */
    toString(): string {
        return `${this.negative ? "-" : ""}${this.coefficient}E${this.exponent.toString()}`;
    }
}

function compareMagnitude(a: RiffleDecimal, b: RiffleDecimal): number {
    // The position of the most significant digit is (digits - 1 + exponent).
    const aTop = BigInt(a.coefficient.length - 1) + a.exponent;
    const bTop = BigInt(b.coefficient.length - 1) + b.exponent;
    if (aTop !== bTop) {
        return aTop < bTop ? -1 : 1;
    }
    // Same magnitude: compare digit by digit from the most significant digit.
    const n = Math.max(a.coefficient.length, b.coefficient.length);
    for (let i = 0; i < n; i++) {
        const da = i < a.coefficient.length ? a.coefficient.charCodeAt(i) : 0x30;
        const db = i < b.coefficient.length ? b.coefficient.charCodeAt(i) : 0x30;
        if (da !== db) {
            return da < db ? -1 : 1;
        }
    }
    return 0;
}

/** Interprets a string as an exact decimal (§13.1, §13.2). */
export function interpretDecimal(text: string): RiffleDecimal {
    return RiffleDecimal.parse(text);
}
