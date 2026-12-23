// Public API of the Riffle TypeScript implementation (Riffle 0.1.0, schema 0.1.0).

export {
    RiffleAccessError,
    RiffleConfigurationError,
    RiffleDocumentCountError,
    RiffleError,
    RiffleParseError,
    RiffleWriteError,
    type AccessErrorCategory,
    type Location,
    type ParseErrorCategory,
} from "./errors.js";
export { RiffleDecimal, interpretBoolean, interpretDecimal, interpretInt32, interpretInt64 } from "./interpret.js";
export { RiffleArray, RiffleMap, RiffleNull, RiffleString, RiffleValue, valuesEqual, type Kind, type ValueMetadata } from "./model.js";
export { MAX_DEPTH, parse, parseOne, type RiffleOptions } from "./parser.js";
export { MAX_PATH_INDEX, RifflePath, isValidKey, type PathSegment } from "./path.js";
export { write, writeBytes, writeOne, writeOneBytes } from "./writer.js";
export { CompiledPattern, MAX_GROUP_DEPTH, MAX_PATTERN_SIZE, MAX_QUANTIFIER_COUNT, PatternError } from "./pattern.js";
export {
    DocumentProblem,
    META_SCHEMA_TEXT,
    Problem,
    RiffleLimitError,
    RiffleSchema,
    RiffleSchemaError,
    RiffleStreamValidationError,
    RiffleValidationError,
    applyDefaultsDocuments,
    parseWithSchema,
    validateDocuments,
    type ProblemCategory,
    type SchemaSelection,
} from "./schema.js";
export { UNICODE_VERSION } from "./unicode-categories.js";
