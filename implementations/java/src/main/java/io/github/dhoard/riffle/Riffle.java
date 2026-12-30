package io.github.dhoard.riffle;

import java.io.IOException;
import java.io.Reader;
import java.io.StringWriter;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.Objects;

/**
 * Entry point for parsing and writing Riffle streams.
 *
 * <p>A stream is one or more documents separated by standalone {@code ---} lines. Parsing returns
 * the list of root maps; {@link #parseOne} is the convenience for a stream that must hold exactly
 * one document. Writing takes a non-empty list of root maps; {@link #writeOne} writes one root.</p>
 *
 * <p>Each document has an implicit root map. Keys are strings and explicit null is a value.
 * Parsing reads the whole stream into memory and applies the nesting limit to each document.</p>
 */
public final class Riffle {
    private Riffle() {}

    /**
     * Parses a Riffle stream with the default options.
     *
     * @param text the stream text
     * @return the non-empty list of root maps
     * @throws RiffleParseException if the stream is not valid Riffle
     */
    public static List<RiffleObject> parse(String text) {
        return parse(text, RiffleOptions.DEFAULT);
    }

    /**
     * Parses a Riffle stream with caller-supplied resource options.
     *
     * @param text the stream text
     * @param options the resource options
     * @return the non-empty list of root maps
     * @throws RiffleParseException if the stream is not valid Riffle or exceeds a cap
     */
    public static List<RiffleObject> parse(String text, RiffleOptions options) {
        Objects.requireNonNull(text, "text");
        Objects.requireNonNull(options, "options");
        return new RiffleParser(text, null, options).parse();
    }

    /**
     * Reads all characters from {@code reader} and parses the stream. The reader is not closed.
     *
     * @param reader the source
     * @return the non-empty list of root maps
     * @throws IOException if reading fails
     * @throws RiffleParseException if the stream is not valid Riffle
     */
    public static List<RiffleObject> parse(Reader reader) throws IOException {
        return parse(reader, RiffleOptions.DEFAULT);
    }

    /**
     * Reads all characters from {@code reader} and parses the stream with caller-supplied options.
     * The reader is not closed.
     *
     * @param reader the source
     * @param options the resource options
     * @return the non-empty list of root maps
     * @throws IOException if reading fails
     * @throws RiffleParseException if the stream is not valid Riffle or exceeds a cap
     */
    public static List<RiffleObject> parse(Reader reader, RiffleOptions options) throws IOException {
        Objects.requireNonNull(reader, "reader");
        Objects.requireNonNull(options, "options");
        StringWriter text = new StringWriter();
        reader.transferTo(text);
        return new RiffleParser(text.toString(), null, options).parse();
    }

    /**
     * Reads a UTF-8 file and parses the stream. Diagnostics name the file.
     *
     * @param file the file
     * @return the non-empty list of root maps
     * @throws IOException if reading fails
     * @throws RiffleParseException if the file is not valid UTF-8 or not valid Riffle
     */
    public static List<RiffleObject> parse(Path file) throws IOException {
        return parse(file, RiffleOptions.DEFAULT);
    }

    /**
     * Reads a UTF-8 file and parses the stream with caller-supplied options. Diagnostics name the
     * file.
     *
     * @param file the file to read
     * @param options the resource options
     * @return the non-empty list of root maps
     * @throws IOException if the file cannot be read
     * @throws RiffleParseException if the stream is invalid or exceeds a cap
     */
    public static List<RiffleObject> parse(Path file, RiffleOptions options) throws IOException {
        Objects.requireNonNull(file, "file");
        Objects.requireNonNull(options, "options");
        byte[] bytes = Files.readAllBytes(file);
        return new RiffleParser(decode(bytes), file.toString(), options).parse();
    }

    /**
     * Parses a stream that must contain exactly one document.
     *
     * @param text the stream text
     * @return the root map
     * @throws RiffleParseException if the stream is not valid Riffle
     * @throws IllegalArgumentException if the stream has a document count other than one
     */
    public static RiffleObject parseOne(String text) {
        return parseOne(text, RiffleOptions.DEFAULT);
    }

    /**
     * Parses a stream that must contain exactly one document with caller-supplied options.
     *
     * @param text the stream text
     * @param options the resource options
     * @return the root map
     * @throws RiffleParseException if the stream is not valid Riffle or exceeds a cap
     * @throws IllegalArgumentException if the stream has a document count other than one
     */
    public static RiffleObject parseOne(String text, RiffleOptions options) {
        return requireOne(parse(text, options));
    }

    /**
     * Parses a stream that must contain exactly one document. The reader is not closed.
     *
     * @param reader the source
     * @return the root map
     * @throws IOException if reading fails
     * @throws RiffleParseException if the stream is not valid Riffle
     * @throws IllegalArgumentException if the stream has a document count other than one
     */
    public static RiffleObject parseOne(Reader reader) throws IOException {
        return parseOne(reader, RiffleOptions.DEFAULT);
    }

    /**
     * Parses a stream that must contain exactly one document with caller-supplied options. The
     * reader is not closed.
     *
     * @param reader the source
     * @param options the resource options
     * @return the root map
     * @throws IOException if reading fails
     * @throws RiffleParseException if the stream is not valid Riffle or exceeds a cap
     * @throws IllegalArgumentException if the stream has a document count other than one
     */
    public static RiffleObject parseOne(Reader reader, RiffleOptions options) throws IOException {
        return requireOne(parse(reader, options));
    }

    /**
     * Reads a UTF-8 file containing exactly one document.
     *
     * @param file the file
     * @return the root map
     * @throws IOException if reading fails
     * @throws RiffleParseException if the file is not valid UTF-8 or not valid Riffle
     * @throws IllegalArgumentException if the stream has a document count other than one
     */
    public static RiffleObject parseOne(Path file) throws IOException {
        return parseOne(file, RiffleOptions.DEFAULT);
    }

    /**
     * Reads a UTF-8 file containing exactly one document with caller-supplied options.
     *
     * @param file the file to read
     * @param options the resource options
     * @return the root map
     * @throws IOException if the file cannot be read
     * @throws RiffleParseException if the stream is invalid or exceeds a cap
     * @throws IllegalArgumentException if the stream has a document count other than one
     */
    public static RiffleObject parseOne(Path file, RiffleOptions options) throws IOException {
        return requireOne(parse(file, options));
    }

    /**
     * Parses a stream and validates every document against one schema.
     *
     * @param text the stream text
     * @param schema the schema to apply to every document
     * @return the validated root maps
     * @throws RiffleParseException if the stream is not valid Riffle
     * @throws RiffleValidationException if a document violates the schema
     */
    public static List<RiffleObject> parse(String text, RiffleSchema schema) {
        return parse(text, schema, RiffleOptions.DEFAULT);
    }

    /**
     * Parses a stream and validates every document against one schema with caller-supplied options.
     *
     * @param text the stream text
     * @param schema the schema to apply to every document
     * @param options the resource options
     * @return the validated root maps
     * @throws RiffleParseException if the stream is not valid Riffle or exceeds a cap
     * @throws RiffleValidationException if a document violates the schema
     */
    public static List<RiffleObject> parse(String text, RiffleSchema schema, RiffleOptions options) {
        Objects.requireNonNull(schema, "schema");
        return validateAll(parse(text, options), schema, options);
    }

    /**
     * Reads a stream, parses it, and validates every document against one schema. The reader is not
     * closed.
     *
     * @param reader the source
     * @param schema the schema to apply to every document
     * @return the validated root maps
     * @throws IOException if reading fails
     * @throws RiffleParseException if the stream is not valid Riffle
     * @throws RiffleValidationException if a document violates the schema
     */
    public static List<RiffleObject> parse(Reader reader, RiffleSchema schema) throws IOException {
        return parse(reader, schema, RiffleOptions.DEFAULT);
    }

    /**
     * Reads a stream, parses it, and validates every document against one schema with options. The
     * reader is not closed.
     *
     * @param reader the source
     * @param schema the schema to apply to every document
     * @param options the resource options
     * @return the validated root maps
     * @throws IOException if reading fails
     * @throws RiffleParseException if the stream is invalid or exceeds a cap
     * @throws RiffleValidationException if a document violates the schema
     */
    public static List<RiffleObject> parse(Reader reader, RiffleSchema schema, RiffleOptions options)
            throws IOException {
        Objects.requireNonNull(schema, "schema");
        return validateAll(parse(reader, options), schema, options);
    }

    /**
     * Reads a UTF-8 file, parses it, and validates every document against one schema.
     *
     * @param file the file
     * @param schema the schema to apply to every document
     * @return the validated root maps
     * @throws IOException if reading fails
     * @throws RiffleParseException if the file is not valid UTF-8 or not valid Riffle
     * @throws RiffleValidationException if a document violates the schema
     */
    public static List<RiffleObject> parse(Path file, RiffleSchema schema) throws IOException {
        return parse(file, schema, RiffleOptions.DEFAULT);
    }

    /**
     * Reads a UTF-8 file, parses it, and validates every document against one schema with options.
     *
     * @param file the file
     * @param schema the schema to apply to every document
     * @param options the resource options
     * @return the validated root maps
     * @throws IOException if reading fails
     * @throws RiffleParseException if the stream is invalid or exceeds a cap
     * @throws RiffleValidationException if a document violates the schema
     */
    public static List<RiffleObject> parse(Path file, RiffleSchema schema, RiffleOptions options) throws IOException {
        Objects.requireNonNull(schema, "schema");
        return validateAll(parse(file, options), schema, options);
    }

    /**
     * Parses a stream containing exactly one document and validates it against a schema.
     *
     * @param text the stream text
     * @param schema the schema to validate against
     * @return the validated root map
     * @throws RiffleParseException if the stream is not valid Riffle
     * @throws IllegalArgumentException if the stream has a document count other than one
     * @throws RiffleValidationException if the document violates the schema
     */
    public static RiffleObject parseOne(String text, RiffleSchema schema) {
        return parseOne(text, schema, RiffleOptions.DEFAULT);
    }

    /**
     * Parses a stream containing exactly one document and validates it against a schema with
     * caller-supplied options.
     *
     * @param text the stream text
     * @param schema the schema to validate against
     * @param options the resource options
     * @return the validated root map
     * @throws RiffleParseException if the stream is invalid or exceeds a cap
     * @throws IllegalArgumentException if the stream has a document count other than one
     * @throws RiffleValidationException if the document violates the schema
     */
    public static RiffleObject parseOne(String text, RiffleSchema schema, RiffleOptions options) {
        Objects.requireNonNull(schema, "schema");
        return schema.validated(parseOne(text, options), options);
    }

    /**
     * Parses a reader containing exactly one document and validates it against a schema. The reader
     * is not closed.
     *
     * @param reader the source
     * @param schema the schema to validate against
     * @return the validated root map
     * @throws IOException if reading fails
     * @throws RiffleParseException if the stream is not valid Riffle
     * @throws IllegalArgumentException if the stream has a document count other than one
     * @throws RiffleValidationException if the document violates the schema
     */
    public static RiffleObject parseOne(Reader reader, RiffleSchema schema) throws IOException {
        return parseOne(reader, schema, RiffleOptions.DEFAULT);
    }

    /**
     * Parses a reader containing exactly one document and validates it against a schema with
     * caller-supplied options. The reader is not closed.
     *
     * @param reader the source
     * @param schema the schema to validate against
     * @param options the resource options
     * @return the validated root map
     * @throws IOException if reading fails
     * @throws RiffleParseException if the stream is invalid or exceeds a cap
     * @throws IllegalArgumentException if the stream has a document count other than one
     * @throws RiffleValidationException if the document violates the schema
     */
    public static RiffleObject parseOne(Reader reader, RiffleSchema schema, RiffleOptions options) throws IOException {
        Objects.requireNonNull(schema, "schema");
        return schema.validated(parseOne(reader, options), options);
    }

    /**
     * Reads a UTF-8 file containing exactly one document and validates it against a schema.
     *
     * @param file the file
     * @param schema the schema to validate against
     * @return the validated root map
     * @throws IOException if reading fails
     * @throws RiffleParseException if the file is not valid UTF-8 or not valid Riffle
     * @throws IllegalArgumentException if the stream has a document count other than one
     * @throws RiffleValidationException if the document violates the schema
     */
    public static RiffleObject parseOne(Path file, RiffleSchema schema) throws IOException {
        return parseOne(file, schema, RiffleOptions.DEFAULT);
    }

    /**
     * Reads a UTF-8 file containing exactly one document and validates it against a schema with
     * caller-supplied options.
     *
     * @param file the file
     * @param schema the schema to validate against
     * @param options the resource options
     * @return the validated root map
     * @throws IOException if reading fails
     * @throws RiffleParseException if the stream is invalid or exceeds a cap
     * @throws IllegalArgumentException if the stream has a document count other than one
     * @throws RiffleValidationException if the document violates the schema
     */
    public static RiffleObject parseOne(Path file, RiffleSchema schema, RiffleOptions options) throws IOException {
        Objects.requireNonNull(schema, "schema");
        return schema.validated(parseOne(file, options), options);
    }

    /**
     * Writes a non-empty stream of root maps in canonical form.
     *
     * @param documents the document roots
     * @return the canonical stream text
     * @throws IllegalArgumentException if the list is empty, a root is an array, or the nesting limit is exceeded
     */
    public static String write(List<? extends RiffleContainer> documents) {
        return write(documents, RiffleOptions.DEFAULT);
    }

    /**
     * Writes a non-empty stream of root maps in canonical form with caller-supplied options.
     *
     * @param documents the document roots
     * @param options the resource options
     * @return the canonical stream text
     * @throws IllegalArgumentException if the list is empty, a root is an array, or the nesting limit is exceeded
     */
    public static String write(List<? extends RiffleContainer> documents, RiffleOptions options) {
        Objects.requireNonNull(documents, "documents");
        Objects.requireNonNull(options, "options");
        return RiffleWriter.writeStream(documents, options);
    }

    /**
     * Writes one root map as a canonical document.
     *
     * @param container the root map
     * @return the canonical document text
     * @throws IllegalArgumentException if the root is an array or the nesting limit is exceeded
     */
    public static String writeOne(RiffleContainer container) {
        Objects.requireNonNull(container, "container");
        if (!(container instanceof RiffleObject root)) {
            throw new IllegalArgumentException("the root of a Riffle document is a map");
        }
        return RiffleWriter.write(root);
    }

    /**
     * Writes one root map as a canonical document with caller-supplied options.
     *
     * @param container the root map
     * @param options the resource options
     * @return the canonical document text
     * @throws IllegalArgumentException if the root is an array or the nesting limit is exceeded
     */
    public static String writeOne(RiffleContainer container, RiffleOptions options) {
        Objects.requireNonNull(container, "container");
        Objects.requireNonNull(options, "options");
        if (!(container instanceof RiffleObject root)) {
            throw new IllegalArgumentException("the root of a Riffle document is a map");
        }
        return RiffleWriter.write(root, options);
    }

    /**
     * Writes a non-empty stream of root maps as UTF-8, creating or replacing {@code file}.
     *
     * @param file the file
     * @param documents the document roots
     * @throws IOException if writing fails
     * @throws IllegalArgumentException if the list is empty, a root is an array, or the nesting limit is exceeded
     */
    public static void write(Path file, List<? extends RiffleContainer> documents) throws IOException {
        write(file, documents, RiffleOptions.DEFAULT);
    }

    /**
     * Writes a non-empty stream of root maps as UTF-8 with caller-supplied options.
     *
     * @param file the file to write
     * @param documents the document roots
     * @param options the resource options
     * @throws IOException if writing fails
     * @throws IllegalArgumentException if the list is empty, a root is an array, or the nesting limit is exceeded
     */
    public static void write(Path file, List<? extends RiffleContainer> documents, RiffleOptions options)
            throws IOException {
        Objects.requireNonNull(file, "file");
        Files.writeString(file, write(documents, options), StandardCharsets.UTF_8);
    }

    /**
     * Writes one root map as UTF-8, creating or replacing {@code file}.
     *
     * @param file the file
     * @param container the root map
     * @throws IOException if writing fails
     * @throws IllegalArgumentException if the root is an array or the nesting limit is exceeded
     */
    public static void writeOne(Path file, RiffleContainer container) throws IOException {
        writeOne(file, container, RiffleOptions.DEFAULT);
    }

    /**
     * Writes one root map as UTF-8 with caller-supplied options.
     *
     * @param file the file to write
     * @param container the root map
     * @param options the resource options
     * @throws IOException if writing fails
     * @throws IllegalArgumentException if the root is an array or the nesting limit is exceeded
     */
    public static void writeOne(Path file, RiffleContainer container, RiffleOptions options) throws IOException {
        Objects.requireNonNull(file, "file");
        Files.writeString(file, writeOne(container, options), StandardCharsets.UTF_8);
    }

    /**
     * Validates every document against one schema.
     *
     * @param documents the parsed document roots
     * @param schema the schema to apply to every document
     * @return every document-indexed problem in deterministic order, or an empty list
     * @throws IllegalArgumentException if the document list is empty
     */
    public static List<RiffleDocumentProblem> validateDocuments(List<RiffleObject> documents, RiffleSchema schema) {
        return validateDocuments(documents, schema, RiffleOptions.DEFAULT);
    }

    /**
     * Validates every document against one schema with caller-supplied options.
     *
     * @param documents the parsed document roots
     * @param schema the schema to apply to every document
     * @param options the resource options
     * @return every document-indexed problem in deterministic order, or an empty list
     * @throws IllegalArgumentException if the document list is empty
     */
    public static List<RiffleDocumentProblem> validateDocuments(
            List<RiffleObject> documents, RiffleSchema schema, RiffleOptions options) {
        Objects.requireNonNull(schema, "schema");
        Objects.requireNonNull(options, "options");
        List<RiffleSchema> schemas = new ArrayList<>();
        for (int i = 0; i < documents.size(); i++) {
            schemas.add(schema);
        }
        return validateDocuments(documents, schemas, options);
    }

    /**
     * Validates each document against its positional schema.
     *
     * @param documents the parsed document roots
     * @param schemas one schema per document, in document order
     * @return every document-indexed problem in deterministic order, or an empty list
     * @throws IllegalArgumentException if the lists are empty or have different sizes
     */
    public static List<RiffleDocumentProblem> validateDocuments(
            List<RiffleObject> documents, List<RiffleSchema> schemas) {
        return validateDocuments(documents, schemas, RiffleOptions.DEFAULT);
    }

    /**
     * Validates each document against its positional schema with caller-supplied options.
     *
     * @param documents the parsed document roots
     * @param schemas one schema per document, in document order
     * @param options the resource options
     * @return every document-indexed problem in deterministic order, or an empty list
     * @throws IllegalArgumentException if the lists are empty or have different sizes
     */
    public static List<RiffleDocumentProblem> validateDocuments(
            List<RiffleObject> documents, List<RiffleSchema> schemas, RiffleOptions options) {
        Objects.requireNonNull(documents, "documents");
        Objects.requireNonNull(schemas, "schemas");
        Objects.requireNonNull(options, "options");
        if (documents.isEmpty()) {
            throw new IllegalArgumentException("a stream has at least one document");
        }
        if (documents.size() != schemas.size()) {
            throw new IllegalArgumentException(
                    "the schema sequence has " + schemas.size() + " entries for " + documents.size() + " documents");
        }
        List<RiffleDocumentProblem> problems = new ArrayList<>();
        for (int i = 0; i < documents.size(); i++) {
            RiffleSchema schema = Objects.requireNonNull(schemas.get(i), "schema");
            for (RiffleProblem problem : schema.validate(documents.get(i), options)) {
                problems.add(new RiffleDocumentProblem(i, problem));
            }
        }
        return List.copyOf(problems);
    }

    /**
     * Validates every document against one schema and applies defaults atomically.
     *
     * @param documents the parsed document roots
     * @param schema the schema to apply to every document
     * @return the filled documents, in order
     * @throws IllegalArgumentException if the document list is empty
     * @throws RiffleStreamValidationException if any document has a problem
     */
    public static List<RiffleObject> applyDefaultsDocuments(List<RiffleObject> documents, RiffleSchema schema) {
        return applyDefaultsDocuments(documents, schema, RiffleOptions.DEFAULT);
    }

    /**
     * Validates every document against one schema and applies defaults atomically with options.
     *
     * @param documents the parsed document roots
     * @param schema the schema to apply to every document
     * @param options the resource options
     * @return the filled documents, in order
     * @throws IllegalArgumentException if the document list is empty
     * @throws RiffleStreamValidationException if any document has a problem
     */
    public static List<RiffleObject> applyDefaultsDocuments(
            List<RiffleObject> documents, RiffleSchema schema, RiffleOptions options) {
        Objects.requireNonNull(schema, "schema");
        List<RiffleSchema> schemas = new ArrayList<>();
        for (int i = 0; i < documents.size(); i++) {
            schemas.add(schema);
        }
        return applyDefaultsDocuments(documents, schemas, options);
    }

    /**
     * Validates each document against its positional schema and applies defaults atomically.
     *
     * @param documents the parsed document roots
     * @param schemas one schema per document, in document order
     * @return the filled documents, in order
     * @throws IllegalArgumentException if the lists are empty or have different sizes
     * @throws RiffleStreamValidationException if any document has a problem
     */
    public static List<RiffleObject> applyDefaultsDocuments(List<RiffleObject> documents, List<RiffleSchema> schemas) {
        return applyDefaultsDocuments(documents, schemas, RiffleOptions.DEFAULT);
    }

    /**
     * Validates each document against its positional schema and applies defaults atomically with
     * caller-supplied options.
     *
     * @param documents the parsed document roots
     * @param schemas one schema per document, in document order
     * @param options the resource options
     * @return the filled documents, in order
     * @throws IllegalArgumentException if the lists are empty or have different sizes
     * @throws RiffleStreamValidationException if any document has a problem
     */
    public static List<RiffleObject> applyDefaultsDocuments(
            List<RiffleObject> documents, List<RiffleSchema> schemas, RiffleOptions options) {
        List<RiffleDocumentProblem> problems = validateDocuments(documents, schemas, options);
        if (!problems.isEmpty()) {
            throw new RiffleStreamValidationException(problems);
        }
        List<RiffleObject> result = new ArrayList<>(documents.size());
        for (int i = 0; i < documents.size(); i++) {
            result.add(schemas.get(i).applyDefaults(documents.get(i), options));
        }
        return List.copyOf(result);
    }

    /**
     * Validates each document against the schema chosen by the selector.
     *
     * @param documents the parsed document roots
     * @param selector chooses a schema from the document index and root
     * @return every document-indexed problem in deterministic order, or an empty list
     * @throws IllegalArgumentException if the list is empty or the selector returns null
     */
    public static List<RiffleDocumentProblem> validateDocuments(
            List<RiffleObject> documents, RiffleSchemaSelector selector) {
        return validateDocuments(documents, selector, RiffleOptions.DEFAULT);
    }

    /**
     * Validates each document against the schema chosen by the selector with caller-supplied
     * options.
     *
     * @param documents the parsed document roots
     * @param selector chooses a schema from the document index and root
     * @param options the resource options
     * @return every document-indexed problem in deterministic order, or an empty list
     * @throws IllegalArgumentException if the list is empty or the selector returns null
     */
    public static List<RiffleDocumentProblem> validateDocuments(
            List<RiffleObject> documents, RiffleSchemaSelector selector, RiffleOptions options) {
        return validateDocuments(documents, resolveSchemas(documents, selector), options);
    }

    /**
     * Validates each document against the selected schema and applies defaults atomically.
     *
     * @param documents the parsed document roots
     * @param selector chooses a schema from the document index and root
     * @return the filled documents, in order
     * @throws IllegalArgumentException if the list is empty or the selector returns null
     * @throws RiffleStreamValidationException if any document has a problem
     */
    public static List<RiffleObject> applyDefaultsDocuments(
            List<RiffleObject> documents, RiffleSchemaSelector selector) {
        return applyDefaultsDocuments(documents, selector, RiffleOptions.DEFAULT);
    }

    /**
     * Validates each document against the selected schema and applies defaults atomically with
     * caller-supplied options.
     *
     * @param documents the parsed document roots
     * @param selector chooses a schema from the document index and root
     * @param options the resource options
     * @return the filled documents, in order
     * @throws IllegalArgumentException if the list is empty or the selector returns null
     * @throws RiffleStreamValidationException if any document has a problem
     */
    public static List<RiffleObject> applyDefaultsDocuments(
            List<RiffleObject> documents, RiffleSchemaSelector selector, RiffleOptions options) {
        return applyDefaultsDocuments(documents, resolveSchemas(documents, selector), options);
    }

    private static List<RiffleSchema> resolveSchemas(List<RiffleObject> documents, RiffleSchemaSelector selector) {
        Objects.requireNonNull(documents, "documents");
        Objects.requireNonNull(selector, "selector");
        if (documents.isEmpty()) {
            throw new IllegalArgumentException("a stream has at least one document");
        }
        List<RiffleSchema> schemas = new ArrayList<>(documents.size());
        for (int i = 0; i < documents.size(); i++) {
            RiffleSchema schema = selector.select(i, documents.get(i));
            if (schema == null) {
                throw new IllegalArgumentException("document " + i + " has no schema");
            }
            schemas.add(schema);
        }
        return schemas;
    }

    private static List<RiffleObject> validateAll(
            List<RiffleObject> documents, RiffleSchema schema, RiffleOptions options) {
        List<RiffleObject> result = new ArrayList<>(documents.size());
        for (RiffleObject document : documents) {
            result.add(schema.validated(document, options));
        }
        return List.copyOf(result);
    }

    private static RiffleObject requireOne(List<RiffleObject> documents) {
        if (documents.size() != 1) {
            throw new IllegalArgumentException("expected 1 document, found " + documents.size());
        }
        return documents.get(0);
    }

    private static String decode(byte[] bytes) {
        try {
            return StandardCharsets.UTF_8
                    .newDecoder()
                    .onMalformedInput(CodingErrorAction.REPLACE)
                    .replaceWith("\uDC00")
                    .decode(ByteBuffer.wrap(bytes))
                    .toString();
        } catch (CharacterCodingException e) {
            throw new IllegalStateException("UTF-8 decoder failed with replacement enabled", e);
        }
    }
}
