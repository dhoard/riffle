// Error types of the Riffle TypeScript implementation. Messages never contain scalar values from a
// document (LANGUAGE_SPEC.md §10, SCHEMA_SPEC.md §10); they may name keys, paths, and categories.

import type { RifflePath } from "./path.js";

/** The stable parse error categories of LANGUAGE_SPEC.md §10. */
export type ParseErrorCategory =
    | "INVALID_UTF8"
    | "INVALID_LINE_ENDING"
    | "INVALID_CHARACTER"
    | "INVALID_ESCAPE"
    | "UNTERMINATED_STRING"
    | "INVALID_INDENTATION"
    | "INVALID_KEY"
    | "MISSING_ENTRY_DELIMITER"
    | "TRAILING_TOKENS"
    | "INVALID_VALUE"
    | "DUPLICATE_KEY"
    | "UNEXPECTED_SEPARATOR"
    | "UNEXPECTED_CLOSER"
    | "MISMATCHED_CLOSER"
    | "UNCLOSED_COLLECTION"
    | "UNCLOSED_COMMENT"
    | "RESOURCE_LIMIT_EXCEEDED";

/** The access error categories of LANGUAGE_SPEC.md §13.3. */
export type AccessErrorCategory =
    | "MISSING"
    | "WRONG_KIND"
    | "INVALID_FORMAT"
    | "OUT_OF_RANGE"
    | "INVALID_VALUE"
    | "INVALID_PATH";

/** A 1-based source position. Columns count Unicode code points. */
export interface Location {
    readonly line: number;
    readonly column: number;
}

/** The base class of every error this library throws. */
export class RiffleError extends Error {
    constructor(message: string) {
        super(message);
        this.name = new.target.name;
    }
}

/** A document or stream was rejected by the parser. */
export class RiffleParseError extends RiffleError {
    readonly category: ParseErrorCategory;
    readonly line: number;
    readonly column: number;

    constructor(category: ParseErrorCategory, line: number, column: number, detail: string) {
        super(`${category} at line ${line}, column ${column}: ${detail}`);
        this.category = category;
        this.line = line;
        this.column = column;
    }
}

/** Reading a value failed (LANGUAGE_SPEC.md §13.3). */
export class RiffleAccessError extends RiffleError {
    readonly category: AccessErrorCategory;
    /** The path of the value the read was about, when known. */
    readonly path: RifflePath | undefined;
    /** The source location of that value, when it was parsed. */
    readonly location: Location | undefined;

    constructor(category: AccessErrorCategory, detail: string, path?: RifflePath, location?: Location) {
        let message = `${category}: ${detail}`;
        if (path !== undefined) {
            message += ` at ${path.toString()}`;
        }
        if (location !== undefined) {
            message += ` (line ${location.line}, column ${location.column})`;
        }
        super(message);
        this.category = category;
        this.path = path;
        this.location = location;
    }
}

/** A value tree cannot be written canonically (LANGUAGE_SPEC.md §11.2, §12). */
export class RiffleWriteError extends RiffleError {}

/** A host configuration is invalid, such as a nesting limit above 256 or a mismatched schema list. */
export class RiffleConfigurationError extends RiffleError {}

/** A single-document operation was given a stream that does not hold exactly one document. */
export class RiffleDocumentCountError extends RiffleError {
    readonly count: number;

    constructor(count: number) {
        super(`expected exactly one document, found ${count}`);
        this.count = count;
    }
}
