package io.github.dhoard.riffle;

/** Selects the schema for one document of a stream from its zero-based index and parsed root. */
@FunctionalInterface
public interface RiffleSchemaSelector {
    /**
     * Returns the schema for the document.
     *
     * @param documentIndex the zero-based document index
     * @param document the parsed document root
     * @return the schema, or {@code null} when none applies
     */
    RiffleSchema select(int documentIndex, RiffleObject document);
}
