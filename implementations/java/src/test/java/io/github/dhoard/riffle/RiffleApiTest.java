package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.assertj.core.api.Assertions.catchThrowableOfType;

import java.io.IOException;
import java.io.StringReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * Every way of supplying a document, a schema, and resource options reaches the same parse and
 * validate, whichever overload a caller starts from.
 */
class RiffleApiTest {

    private static final String SCHEMA = """
            riffleSchema = 0.1.0
            root {
                type = map
                keys {
                    name {
                        type = string
                        notBlank = true
                    }
                }
            }
            """;

    private static final String DOCUMENT = """
            name = widget
            """;

    @TempDir
    Path directory;

    private RiffleObject writeAndRead(RiffleObject document, RiffleOptions options) throws IOException {
        Path file = directory.resolve("document.riffle");
        Riffle.writeOne(file, document, options);
        return Riffle.parseOne(file, options);
    }

    @Test
    void aReaderAndASchemaComeTogetherInOneCall() throws IOException {
        RiffleSchema schema = RiffleSchema.parse(SCHEMA);

        assertThat(Riffle.parseOne(new StringReader(DOCUMENT), schema).entries())
                .containsOnlyKeys("name");
        assertThat(Riffle.parseOne(new StringReader(DOCUMENT), schema, RiffleOptions.maxDepth(4))
                        .entries())
                .containsOnlyKeys("name");
    }

    @Test
    void aFileAndASchemaComeTogetherInOneCall() throws IOException {
        RiffleSchema schema = RiffleSchema.parse(SCHEMA);
        Path file = directory.resolve("document.riffle");
        Files.writeString(file, DOCUMENT, StandardCharsets.UTF_8);

        assertThat(Riffle.parseOne(file, schema).entries()).containsOnlyKeys("name");
        assertThat(Riffle.parseOne(file, schema, RiffleOptions.maxDepth(4)).entries())
                .containsOnlyKeys("name");
    }

    @Test
    void aReaderAndASchemaThatTheDocumentViolatesReportTheViolation() {
        RiffleSchema schema = RiffleSchema.parse(SCHEMA);

        RiffleValidationException failure = catchThrowableOfType(
                RiffleValidationException.class, () -> Riffle.parseOne(new StringReader("name =\n"), schema));

        assertThat(failure.problems()).extracting(RiffleProblem::category).containsExactly(RiffleValidationError.BLANK);
    }

    @Test
    void aSchemaRejectsADocumentBeyondTheConfiguredDepth() {
        RiffleSchema schema = RiffleSchema.parse("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    keys {
                        outer {
                            type = map
                            keys {
                                inner {
                                    type = string
                                }
                            }
                        }
                    }
                }
                """);

        RiffleObject document = Riffle.parseOne("""
                outer {
                    inner {
                        deeper {
                            x = 1
                        }
                    }
                }
                """);

        assertThatThrownBy(() -> schema.validate(document, RiffleOptions.maxDepth(2)))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("document tree is deeper than the configured limit: 3 > 2");
    }

    @Test
    void writingWithoutOptionsUsesTheDefaultLimits() throws IOException {
        RiffleObject document = Riffle.parseOne(DOCUMENT);

        assertThat(Riffle.writeOne(document)).isEqualTo(DOCUMENT);
        assertThat(writeAndRead(document, RiffleOptions.maxDepth(4))).isEqualTo(document);
    }

    @Test
    void writingAFileRoundTripsThroughTheSameValue() throws IOException {
        RiffleObject document = Riffle.parseOne("""
                name = widget
                list [
                    = a
                    = b
                ]
                """);
        Path file = directory.resolve("written.riffle");

        Riffle.writeOne(file, document);

        assertThat(Riffle.parseOne(file)).isEqualTo(document);
    }

    @Test
    void anOperationWithoutItsArgumentsSaysWhichOneIsMissing() {
        RiffleSchema schema = RiffleSchema.parse(SCHEMA);

        assertThatThrownBy(() -> Riffle.parseOne(DOCUMENT, (RiffleSchema) null))
                .isInstanceOf(NullPointerException.class)
                .hasMessage("schema");
        assertThatThrownBy(() -> Riffle.parseOne(DOCUMENT, schema, null))
                .isInstanceOf(NullPointerException.class)
                .hasMessage("options");
        assertThatThrownBy(() -> Riffle.parseOne(new StringReader(DOCUMENT), (RiffleSchema) null))
                .isInstanceOf(NullPointerException.class)
                .hasMessage("schema");
        assertThatThrownBy(() -> Riffle.parseOne(new StringReader(DOCUMENT), schema, null))
                .isInstanceOf(NullPointerException.class)
                .hasMessage("options");
        assertThatThrownBy(() -> Riffle.parseOne(directory.resolve("absent.riffle"), (RiffleSchema) null))
                .isInstanceOf(NullPointerException.class)
                .hasMessage("schema");
        assertThatThrownBy(() -> Riffle.parseOne(directory.resolve("absent.riffle"), schema, null))
                .isInstanceOf(NullPointerException.class)
                .hasMessage("options");
    }

    @Test
    void validatingADocumentReturnsItOnlyWhenItIsUsable() {
        RiffleSchema schema = RiffleSchema.parse(SCHEMA);
        RiffleObject document = Riffle.parseOne(DOCUMENT);

        assertThat(schema.validated(document)).isSameAs(document);
        assertThat(schema.validate(document)).isEmpty();
        assertThatThrownBy(() -> schema.validated(Riffle.parseOne("name =\n")))
                .isInstanceOf(RiffleValidationException.class);
    }

    @Test
    void aSchemaSaysWhichKindItsRootDeclares() {
        assertThat(RiffleSchema.parse(SCHEMA)).hasToString("RiffleSchema[root=map]");
    }

    @Test
    void aProblemListIsNeverEmpty() {
        assertThatThrownBy(() -> new RiffleValidationException(List.of()))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("problems is empty");
        assertThatThrownBy(() -> new RiffleSchemaException(List.of()))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessage("problems is empty");
        assertThatThrownBy(() -> new RiffleValidationException(null)).isInstanceOf(NullPointerException.class);
        assertThatThrownBy(() -> new RiffleSchemaException(null)).isInstanceOf(NullPointerException.class);
    }

    @Test
    void theShippedMetaSchemaIsLoadedFromTheJar() {
        assertThat(MetaSchema.text()).startsWith("riffleSchema = 0.1.0");
        assertThat(MetaSchema.schema()).isNotNull();
        assertThat(MetaSchema.root().kind()).isEqualTo(SchemaNode.Kind.MAP);
    }
}
