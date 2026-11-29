package io.github.dhoard.riffle;

/** Stable error categories reported by {@link RiffleAccessException}. */
public enum RiffleAccessError {
    /** A required key or index is absent. */
    MISSING,
    /** A requested value or path segment requires a different value kind. */
    WRONG_KIND,
    /** The string does not match the grammar of the requested interpretation. */
    INVALID_FORMAT,
    /** A string matches its grammar but is outside the requested range, or a path index exceeds 2147483647. */
    OUT_OF_RANGE,
    /** An application-defined conversion failed. */
    INVALID_VALUE,
    /** An access path is not an addressable absolute path. */
    INVALID_PATH
}
