package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.io.StringReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import org.junit.jupiter.api.Test;

class StreamTest {

    private static RiffleSchema schema(String key, String defaultValue) {
        StringBuilder text = new StringBuilder("riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        ")
                .append(key)
                .append(" {\n            type = string\n        }\n");
        if (defaultValue != null) {
            text.append(
                            "        label {\n            type = string\n            optional = true\n            default = ")
                    .append(defaultValue)
                    .append("\n        }\n");
        }
        text.append("    }\n}\n");
        return RiffleSchema.parse(text.toString());
    }

    @Test
    void markersAndCanonicalOutput() {
        assertThat(Riffle.parse("")).hasSize(1);
        List<RiffleObject> docs = Riffle.parse("a = 1\n---\nb = 2\n");
        assertThat(docs).hasSize(2);
        assertThat(Riffle.write(docs)).isEqualTo("---\na = 1\n---\nb = 2\n");
        docs = Riffle.parse("---\n---\na = 1\n");
        assertThat(docs).hasSize(2);
        assertThat(docs.get(0).entries()).isEmpty();
        docs = Riffle.parse("---\n---\n---\na = 1\n");
        assertThat(docs).hasSize(3);
        assertThat(Riffle.write(docs)).isEqualTo("---\n---\n---\na = 1\n");
        assertThat(Riffle.write(Riffle.parse("a = 1\n---\n"))).isEqualTo("---\na = 1\n---\n");
    }

    @Test
    void markersInContentAreNotSeparators() {
        List<RiffleObject> docs = Riffle.parse("t < EOF\n---\n    ---\nEOF\n/#\n---\n#/\n---\nx = 1\n");
        assertThat(docs).hasSize(2);
        assertThat(new RiffleAccessor(docs.get(0)).get("/t").asString()).isEqualTo("---\n    ---");
        assertThat(new RiffleAccessor(Riffle.parseOne("literal = ---\n"))
                        .get("/literal")
                        .asString())
                .isEqualTo("---");
    }

    @Test
    void unexpectedSeparatorAndOrdering() {
        for (String input : new String[] {"m {\n    ---\n}\n", "a [\n    ---\n]\n"}) {
            assertThatThrownBy(() -> Riffle.parse(input)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
                assertThat(e.category()).isEqualTo(RiffleError.UNEXPECTED_SEPARATOR);
                assertThat(e.location().line()).isEqualTo(2);
            });
        }
        assertThatThrownBy(() -> Riffle.parse("bad line\n---\na = 1\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.MISSING_ENTRY_DELIMITER);
                    assertThat(e.location().line()).isEqualTo(1);
                });
        assertThatThrownBy(() -> Riffle.parse("---\n\uFEFFa = 1\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_CHARACTER);
                    assertThat(e.location().line()).isEqualTo(2);
                });
    }

    @Test
    void stateIsPerDocumentAndSingleHelpers() {
        assertThat(Riffle.parse("a = 1\n---\na = 2\n")).hasSize(2);
        assertThat(Riffle.parse("m {\n}\n---\nn {\n}\n", RiffleOptions.maxDepth(1)))
                .hasSize(2);
        assertThatThrownBy(() -> Riffle.parse("m {\n    n {\n    }\n}\n---\na = 1\n", RiffleOptions.maxDepth(1)))
                .isInstanceOfSatisfying(
                        RiffleParseException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleError.RESOURCE_LIMIT_EXCEEDED));
        assertThat(Riffle.parseOne("---\na = 1\n")).isEqualTo(Riffle.parseOne("a = 1\n"));
        assertThatThrownBy(() -> Riffle.parseOne("a = 1\n---\nb = 2\n")).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> Riffle.write(List.of())).isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void schemaHelpersArePerDocument() {
        RiffleSchema a = schema("a", null);
        RiffleSchema b = schema("b", null);
        List<RiffleObject> docs = Riffle.parse("a = 1\n---\nb = 2\n");
        assertThat(Riffle.validateDocuments(docs, List.of(a, b))).isEmpty();
        List<RiffleDocumentProblem> problems = Riffle.validateDocuments(docs, a);
        assertThat(problems).isNotEmpty();
        assertThat(problems).allSatisfy(p -> assertThat(p.document()).isEqualTo(1));
        assertThatThrownBy(() -> Riffle.validateDocuments(docs, List.of(a)))
                .isInstanceOf(IllegalArgumentException.class);

        RiffleSchema withDefault = schema("a", "x");
        List<RiffleObject> filled = Riffle.applyDefaultsDocuments(Riffle.parse("a = 1\n---\na = 2\n"), withDefault);
        assertThat(filled).hasSize(2);
        for (RiffleObject doc : filled) {
            assertThat(new RiffleAccessor(doc).get("/label").asString()).isEqualTo("x");
        }
        assertThatThrownBy(() -> Riffle.applyDefaultsDocuments(
                        Riffle.parse("a = 1\n---\nb = 2\n"), List.of(withDefault, withDefault)))
                .isInstanceOfSatisfying(RiffleStreamValidationException.class, e -> {
                    assertThat(e.problems()).isNotEmpty();
                    assertThat(e.problems())
                            .allSatisfy(p -> assertThat(p.document()).isEqualTo(1));
                });
    }

    @Test
    void streamOverloadsAndDocumentProblems() throws Exception {
        RiffleSchema a = schema("a", null);
        RiffleSchema withDefault = schema("a", "x");
        String two = "a = 1\n---\na = 2\n";
        Path file = Files.createTempFile("riffle-stream", ".riffle");
        try {
            Files.writeString(file, two, StandardCharsets.UTF_8);
            assertThat(Riffle.parse(file)).hasSize(2);
            assertThat(Riffle.parse(file, RiffleOptions.maxDepth(2))).hasSize(2);
            assertThat(Riffle.parse(new StringReader(two))).hasSize(2);
            assertThat(Riffle.parse(new StringReader(two), RiffleOptions.maxDepth(2)))
                    .hasSize(2);
            assertThat(Riffle.parse(two, a)).hasSize(2);
            assertThat(Riffle.parse(two, a, RiffleOptions.maxDepth(2))).hasSize(2);
            assertThat(Riffle.parse(new StringReader(two), a)).hasSize(2);
            assertThat(Riffle.parse(new StringReader(two), a, RiffleOptions.maxDepth(2)))
                    .hasSize(2);
            assertThat(Riffle.parse(file, a)).hasSize(2);
            assertThat(Riffle.parse(file, a, RiffleOptions.maxDepth(2))).hasSize(2);

            Riffle.write(file, Riffle.parse(two));
            assertThat(Files.readString(file, StandardCharsets.UTF_8)).isEqualTo("---\na = 1\n---\na = 2\n");
            Riffle.write(file, Riffle.parse(two), RiffleOptions.maxDepth(2));
            assertThat(Files.readString(file, StandardCharsets.UTF_8)).isEqualTo("---\na = 1\n---\na = 2\n");
        } finally {
            Files.deleteIfExists(file);
        }

        List<RiffleObject> docs = Riffle.parse(two);
        assertThat(Riffle.validateDocuments(docs, List.of(a, a), RiffleOptions.maxDepth(2)))
                .isEmpty();
        assertThat(Riffle.applyDefaultsDocuments(docs, List.of(withDefault, withDefault)))
                .hasSize(2);
        List<RiffleDocumentProblem> problems = Riffle.validateDocuments(Riffle.parse("a = 1\n---\nb = 2\n"), a);
        RiffleDocumentProblem problem = problems.get(0);
        assertThat(problem).isEqualTo(new RiffleDocumentProblem(problem.document(), problem.problem()));
        assertThat(problem).isNotEqualTo("other");
        assertThat(problem.hashCode())
                .isEqualTo(new RiffleDocumentProblem(problem.document(), problem.problem()).hashCode());
        assertThatThrownBy(() -> new RiffleStreamValidationException(List.of()))
                .isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void schemaSelectorOverloads() {
        RiffleSchema a = schema("a", null);
        RiffleSchema b = schema("b", null);
        List<RiffleObject> docs = Riffle.parse("a = 1\n---\nb = 2\n");
        RiffleSchemaSelector selector = (index, document) -> index == 0 ? a : b;
        assertThat(Riffle.validateDocuments(docs, selector)).isEmpty();
        assertThat(Riffle.validateDocuments(docs, selector, RiffleOptions.maxDepth(2)))
                .isEmpty();
        assertThat(Riffle.applyDefaultsDocuments(docs, selector)).hasSize(2);
        assertThat(Riffle.applyDefaultsDocuments(docs, selector, RiffleOptions.maxDepth(2)))
                .hasSize(2);
        assertThatThrownBy(() -> Riffle.validateDocuments(docs, (index, document) -> null))
                .isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> Riffle.validateDocuments(List.of(), selector))
                .isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void canonicalUtf8BytesRemainStreamGlobal() {
        assertThat(Riffle.write(Riffle.parse("a = 1\n")).getBytes(StandardCharsets.UTF_8))
                .isEqualTo("a = 1\n".getBytes(StandardCharsets.UTF_8));
    }
}
