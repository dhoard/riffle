package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;
import org.junit.jupiter.params.provider.ValueSource;

/** Error categories and fault precedence (LANGUAGE_SPEC.md §9.2, §10). */
class ParserFaultTest {
    @Test
    void anArrayCloserWithoutAnOpenCollectionIsUnexpected() {
        assertThatThrownBy(() -> Riffle.parseOne("x = 1\n  ]\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.UNEXPECTED_CLOSER);
                    assertThat(e.location()).isEqualTo(new RiffleLocation(null, 2, 3));
                });
    }

    /** The closer's kind is judged before any text after it (§9.2, §10 rule 5). */
    @Test
    void aRootCloserWithTrailingTextIsUnexpected() {
        assertThatThrownBy(() -> Riffle.parseOne("a = 1\n} x\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.UNEXPECTED_CLOSER);
                    assertThat(e.location()).isEqualTo(new RiffleLocation(null, 2, 1));
                });
    }

    /** A line that starts with a quote has no value introducer unless a later introducer follows (§9.2.1). */
    @ParameterizedTest
    @ValueSource(strings = {"\"a\\", "\"a\\  ", "\"a\\\t", "\"a\\ \t "})
    void aLineThatStartsWithOnlyAQuoteHasNoIntroducer(String line) {
        assertThatThrownBy(() -> Riffle.parseOne(line + "\n")).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(RiffleError.MISSING_ENTRY_DELIMITER);
            assertThat(e.location().line()).isOne();
        });
    }

    static Stream<Arguments> documentLevelFaults() {
        return Stream.of(
                Arguments.of("# \uFEFF", RiffleError.INVALID_CHARACTER),
                Arguments.of("k = x\r", RiffleError.INVALID_LINE_ENDING),
                Arguments.of("y = \uD800", RiffleError.INVALID_UTF8));
    }

    /** The document check runs before any line is read (§9.2), so it wins over an earlier line. */
    @ParameterizedTest
    @MethodSource("documentLevelFaults")
    void documentLevelFaultsPrecedeEarlierSyntaxErrors(String later, RiffleError category) {
        assertThatThrownBy(() -> Riffle.parseOne("x = @bad\n" + later))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(category);
                    assertThat(e.location().line()).isEqualTo(2);
                });
    }

    static Stream<Arguments> rawContentFaults() {
        return Stream.of(
                Arguments.of("\uFEFF", RiffleError.INVALID_CHARACTER),
                Arguments.of("a\rb", RiffleError.INVALID_LINE_ENDING));
    }

    @ParameterizedTest
    @MethodSource("rawContentFaults")
    void documentLevelFaultsPrecedeAnUnterminatedRawBlock(String content, RiffleError category) {
        assertThatThrownBy(() -> Riffle.parseOne("x : \"\"\"\n" + content + "\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(category);
                    assertThat(e.location().line()).isEqualTo(2);
                });
    }

    /**
     * Token-level faults still follow the scan order of §9.2 (§10 rules 2, 3, 4 and 6): an earlier
     * line, the key, a quoted interior, and an unterminated heredoc each come before a control
     * character met later.
     */
    static Stream<Arguments> tokenLevelPrecedence() {
        return Stream.of(
                Arguments.of("x =@bad\ny = a\tb", RiffleError.INVALID_VALUE, 1),
                Arguments.of("x = a\nx = b\u0001", RiffleError.DUPLICATE_KEY, 2),
                Arguments.of("x = a\u0001b", RiffleError.INVALID_CHARACTER, 1),
                Arguments.of("x < EOF\n  a\u0001\n", RiffleError.UNTERMINATED_STRING, 1));
    }

    @ParameterizedTest
    @MethodSource("tokenLevelPrecedence")
    void tokenLevelFaultsFollowScanOrder(String document, RiffleError category, int line) {
        assertThatThrownBy(() -> Riffle.parseOne(document)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(category);
            assertThat(e.location().line()).isEqualTo(line);
        });
    }

    @Test
    void strayBomPrecedesAnEarlierDuplicateKey() {
        assertThatThrownBy(() -> Riffle.parseOne("x = a\nx = b\uFEFF"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_CHARACTER);
                    assertThat(e.location()).isEqualTo(new RiffleLocation(null, 2, 6));
                });
    }

    @Test
    void strayBomInSingleLineTextPrecedesSyntaxFaults() {
        assertThatThrownBy(() -> Riffle.parseOne("x \"\\q\" \uFEFF"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_CHARACTER);
                    assertThat(e.location()).isEqualTo(new RiffleLocation(null, 1, 8));
                });
    }

    @Test
    void malformedBytesPrecedeEarlierErrors(@TempDir Path directory) throws IOException {
        Path input = directory.resolve("broken.riffle");
        Files.write(input, new byte[] {'x', '\n', (byte) 0xff});
        assertThatThrownBy(() -> Riffle.parseOne(input)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(RiffleError.INVALID_UTF8);
            assertThat(e.location()).isEqualTo(new RiffleLocation(input.toString(), 2, 1));
        });
    }

    /**
     * The three document-level rules are checked in passes, not by position (§9.2): an unpaired
     * surrogate anywhere precedes a lone carriage return, which precedes a stray byte-order mark.
     */
    @Test
    void anUnpairedSurrogatePrecedesAnEarlierLoneCarriageReturnAndBom() {
        assertThatThrownBy(() -> Riffle.parseOne("a = \uFEFF\nb = x\ry\nc = \uDC00"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_UTF8);
                    assertThat(e.location()).isEqualTo(new RiffleLocation(null, 3, 5));
                });
    }

    @Test
    void aLoneCarriageReturnPrecedesAnEarlierBom() {
        assertThatThrownBy(() -> Riffle.parseOne("a = \uFEFF\nb = x\ry"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_LINE_ENDING);
                    assertThat(e.location()).isEqualTo(new RiffleLocation(null, 2, 6));
                });
    }

    @Test
    void malformedByteColumnExcludesTheIgnoredBom(@TempDir Path directory) throws IOException {
        Path input = directory.resolve("broken.riffle");
        Files.write(input, new byte[] {(byte) 0xef, (byte) 0xbb, (byte) 0xbf, '#', (byte) 0xff});
        assertThatThrownBy(() -> Riffle.parseOne(input)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(RiffleError.INVALID_UTF8);
            assertThat(e.location()).isEqualTo(new RiffleLocation(input.toString(), 1, 2));
        });
    }

    @ParameterizedTest
    @ValueSource(strings = {"/#\n# \uD800\n#/", "x < EOF\n\uDC00\nEOF", "x [\n= \"\uD800\"\n]"})
    void unpairedSurrogatesAreRejectedInEveryScannerMode(String document) {
        assertThatThrownBy(() -> Riffle.parseOne(document)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(RiffleError.INVALID_UTF8);
            assertThat(e.location().line()).isEqualTo(2);
        });
    }

    @Test
    void duplicateKeysPrecedeLegacyAndMalformedCollectionSyntax() {
        for (String document :
                new String[] {"k = first\nk = {}\n", "k = first\nk = []\n", "k = first\nk { x : y }\n"}) {
            assertThatThrownBy(() -> Riffle.parseOne(document))
                    .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                        assertThat(e.category()).isEqualTo(RiffleError.DUPLICATE_KEY);
                        assertThat(e.location().line()).isEqualTo(2);
                    });
        }
    }

    @Test
    void missingDelimiterPrecedesKeyValidationAndFirstDelimiterWins() {
        assertThatThrownBy(() -> Riffle.parseOne("a b\n")).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(RiffleError.MISSING_ENTRY_DELIMITER);
            assertThat(e.location().line()).isOne();
        });
        assertThatThrownBy(() -> Riffle.parseOne("a b { x = y }\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_KEY);
                    assertThat(e.location().line()).isOne();
                });
        assertThatThrownBy(() -> Riffle.parseOne("\"\\q\" x = y\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_KEY);
                    assertThat(e.location().line()).isOne();
                });
    }

    @Test
    void documentLevelFaultsPrecedeNewSyntaxFaults() {
        assertThatThrownBy(() -> Riffle.parseOne("server {\n\uFEFF\n}\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_CHARACTER);
                    assertThat(e.location().line()).isEqualTo(2);
                });
        assertThatThrownBy(() -> Riffle.parseOne("k = {\nserver {\n\uDC00\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_UTF8);
                    assertThat(e.location().line()).isEqualTo(3);
                });
    }
}
