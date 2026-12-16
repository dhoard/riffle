package io.github.dhoard.riffle;

/** Stable error categories reported by {@link RiffleParseException}. */
public enum RiffleError {
    /** The input is not valid UTF-8. */
    INVALID_UTF8,
    /** A carriage return was not followed by a line feed. */
    INVALID_LINE_ENDING,
    /** A control character or a stray byte-order mark appeared where it is not allowed. */
    INVALID_CHARACTER,
    /** An escaped string contains an invalid escape sequence. */
    INVALID_ESCAPE,
    /** An escaped string is not closed on its line, or a heredoc is never closed. */
    UNTERMINATED_STRING,
    /** A heredoc line does not start with the indentation of the closing delimiter. */
    INVALID_INDENTATION,
    /** A map key is empty or holds a character outside the key alphabet of LANGUAGE_SPEC.md §6.2. */
    INVALID_KEY,
    /**
     * A map entry has no value introducer, or there is no required space or tab between the key and
     * its value introducer.
     */
    MISSING_ENTRY_DELIMITER,
    /** Characters remain after a complete value. */
    TRAILING_TOKENS,
    /**
     * A value does not start with a valid introducer, literal text lacks the space after {@code =}, or
     * a heredoc opener is malformed.
     */
    INVALID_VALUE,
    /** The same key appears twice in one map. */
    DUPLICATE_KEY,
    /** A closing delimiter has no open collection. */
    UNEXPECTED_CLOSER,
    /** A closing delimiter does not match the open collection. */
    MISMATCHED_CLOSER,
    /** A document separator appeared inside an open collection. */
    UNEXPECTED_SEPARATOR,
    /** The document ended inside a collection. */
    UNCLOSED_COLLECTION,
    /** The document ended inside a block comment. */
    UNCLOSED_COMMENT,
    /** A documented resource limit, such as nesting depth, was exceeded. */
    RESOURCE_LIMIT_EXCEEDED
}
