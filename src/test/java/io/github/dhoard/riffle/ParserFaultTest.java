package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

/** Error categories and fault precedence (LANGUAGE_SPEC.md §10). */
class ParserFaultTest {
    @Test
    void anArrayCloserWithoutAnOpenCollectionIsUnexpected() {
        assertThatThrownBy(() -> Riffle.parse("x : []\n  ]\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.UNEXPECTED_CLOSER);
                    assertThat(e.location()).isEqualTo(new RiffleLocation(null, 2, 3));
                });
    }

    @ParameterizedTest
    @ValueSource(strings = {"# \uFEFF", "k : x\r", "y : \uD800"})
    void laterCharacterFaultsDoNotMaskEarlierSyntaxErrors(String later) {
        assertThatThrownBy(() -> Riffle.parse("x : @bad\n" + later))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_VALUE);
                    assertThat(e.location().line()).isOne();
                });
    }

    @ParameterizedTest
    @ValueSource(strings = {"\uFEFF", "a\rb"})
    void anUnterminatedRawBlockPrecedesContentFaults(String content) {
        assertThatThrownBy(() -> Riffle.parse("x : \"\"\"\n" + content + "\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.UNTERMINATED_STRING);
                    assertThat(e.location().line()).isOne();
                });
    }

    @Test
    void duplicateKeyPrecedesStrayBomInValue() {
        assertThatThrownBy(() -> Riffle.parse("x : a\nx : b\uFEFF"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.DUPLICATE_KEY);
                    assertThat(e.location().line()).isEqualTo(2);
                });
    }

    @Test
    void quotedInteriorPrecedesStrayBomInTrailingText() {
        assertThatThrownBy(() -> Riffle.parse("x : \"\\q\" \uFEFF"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_ESCAPE);
                });
    }

    @Test
    void malformedBytesDoNotMaskEarlierErrors(@TempDir Path directory) throws IOException {
        Path input = directory.resolve("broken.riffle");
        Files.write(input, new byte[] {'x', '\n', (byte) 0xff});
        assertThatThrownBy(() -> Riffle.parse(input)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(RiffleError.MISSING_COLON);
            assertThat(e.location()).isEqualTo(new RiffleLocation(input.toString(), 1, 1));
        });
    }

    @Test
    void malformedByteColumnExcludesTheIgnoredBom(@TempDir Path directory) throws IOException {
        Path input = directory.resolve("broken.riffle");
        Files.write(input, new byte[] {(byte) 0xef, (byte) 0xbb, (byte) 0xbf, '#', (byte) 0xff});
        assertThatThrownBy(() -> Riffle.parse(input)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(RiffleError.INVALID_UTF8);
            assertThat(e.location()).isEqualTo(new RiffleLocation(input.toString(), 1, 2));
        });
    }

    @ParameterizedTest
    @ValueSource(strings = {"/#\n# \uD800\n#/", "x : \"\"\"\n\uDC00\n\"\"\"", "x : [\n\"\uD800\"\n]"})
    void unpairedSurrogatesAreRejectedInEveryScannerMode(String document) {
        assertThatThrownBy(() -> Riffle.parse(document)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(RiffleError.INVALID_UTF8);
            assertThat(e.location().line()).isEqualTo(2);
        });
    }
}
