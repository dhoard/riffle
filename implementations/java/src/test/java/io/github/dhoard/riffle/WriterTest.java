package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.io.IOException;
import java.io.StringReader;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.stream.IntStream;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;

/** Canonical output, quoting, round-tripping, and file and reader I/O. */
class WriterTest {

    private static RiffleString s(String text) {
        return RiffleString.of(text);
    }

    private static RiffleObject object(Object... keysAndValues) {
        Map<String, RiffleValue> map = new LinkedHashMap<>();
        for (int i = 0; i < keysAndValues.length; i += 2) {
            map.put((String) keysAndValues[i], (RiffleValue) keysAndValues[i + 1]);
        }
        return RiffleObject.of(map);
    }

    private static RiffleArray array(RiffleValue... values) {
        return RiffleArray.of(List.of(values));
    }

    @Test
    void writesTheCanonicalSpelling() {
        RiffleObject document = object(
                "name", s("Amanda"),
                "url", s("https://example.com:8080/a?b=1#c"),
                "empty", s(""),
                "padded", s("  x  "),
                "nullText", s("null"),
                "marker", s("@int 1"),
                "brace", s("}"),
                "hash", s("# x"),
                "commentish", s("a # b"),
                "newline", s("a\nb"),
                "tab", s("a\tb"),
                "number", s("42"),
                "flag", s("true"),
                "emptyMap", object(),
                "emptyArray", array(),
                "map", object("a", s("b")),
                "list", array(s("a"), s("1")),
                "dashed-key", s("v"),
                "a.b", s("dotted"));
        assertThat(Riffle.writeOne(document)).isEqualTo("""
                name = Amanda
                url = https://example.com:8080/a?b=1#c
                empty =
                padded = "  x  "
                nullText = null
                marker = @int 1
                brace = }
                hash = # x
                commentish = a # b
                newline < EOF
                    a
                    b
                    EOF
                tab = a\tb
                number = 42
                flag = true
                emptyMap {
                }
                emptyArray [
                ]
                map {
                    a = b
                }
                list [
                    = a
                    = 1
                ]
                dashed-key = v
                a.b = dotted
                """);
    }

    @Test
    void canonicalSeparatorHasOneSpaceOnEachSide() {
        RiffleObject parsed = Riffle.parseOne("a = b\n   c   =   d\ne.f = g\nmessage = Hello: world\n");
        assertThat(Riffle.writeOne(parsed)).isEqualTo("a = b\nc = d\ne.f = g\nmessage = Hello: world\n");
    }

    @ParameterizedTest(name = "[{index}] {0}")
    @MethodSource("stringSpellings")
    void stringsAreQuotedOnlyWhenRequired(String text, String expected) {
        String written = Riffle.writeOne(object("k", s(text)));
        assertThat(written).isEqualTo("k " + expected + "\n");
        assertThat(Riffle.parseOne(written)).isEqualTo(object("k", s(text)));
    }

    static Stream<Arguments> stringSpellings() {
        return Stream.of(
                Arguments.of("text", "= text"),
                Arguments.of("null", "= null"),
                Arguments.of("true", "= true"),
                Arguments.of("123", "= 123"),
                Arguments.of("~", "= ~"),
                Arguments.of("a=b", "= a=b"),
                Arguments.of("https://x/y#frag", "= https://x/y#frag"),
                Arguments.of("a//b", "= a//b"),
                Arguments.of("", "="),
                Arguments.of(" x", "= \" x\""),
                Arguments.of("x ", "= \"x \""),
                Arguments.of("  x  ", "= \"  x  \""),
                Arguments.of("@int 1", "= @int 1"),
                Arguments.of("@scope/name", "= @scope/name"),
                Arguments.of("#x", "= #x"),
                Arguments.of("//x", "= //x"),
                Arguments.of("# x", "= # x"),
                Arguments.of("a # b", "= a # b"),
                Arguments.of("a // b", "= a // b"),
                Arguments.of("{", "= {"),
                Arguments.of("}", "= }"),
                Arguments.of("[", "= ["),
                Arguments.of("]", "= ]"),
                Arguments.of("\"quoted\"", "= \"\"quoted\"\""),
                Arguments.of(" \"quoted\"", "= \" \"quoted\"\""),
                Arguments.of("\"unterminated", "= \"unterminated"),
                Arguments.of("\"", "= \""),
                Arguments.of("\"\"", "= \"\"\"\""),
                Arguments.of("\"\"\"", "= \"\"\"\"\""),
                Arguments.of("=~", "= =~"),
                Arguments.of("< EOF", "= < EOF"),
                Arguments.of("back\\slash", "= back\\slash"),
                Arguments.of("line1\nline2", "< EOF\n    line1\n    line2\n    EOF"),
                Arguments.of("tab\there", "= tab\there"),
                Arguments.of("\ttab\t", "= \"\ttab\t\""),
                Arguments.of("é", "= é"),
                Arguments.of("\u00A0x\u2028", "= \u00A0x\u2028"),
                Arguments.of("line\nEOF\nline", "< EOF1\n    line\n    EOF\n    line\n    EOF1"));
    }

    @Test
    void keysAreAlwaysWrittenBare() {
        RiffleObject document = object(
                "provider", s("v"),
                "a.b", s("v"),
                "chatgpt-oauth", s("v"),
                "1", s("v"),
                "_x", s("v"));
        assertThat(Riffle.writeOne(document)).isEqualTo("""
                provider = v
                a.b = v
                chatgpt-oauth = v
                1 = v
                _x = v
                """);
        assertThat(Riffle.parseOne(Riffle.writeOne(document))).isEqualTo(document);
    }

    @Test
    void aQuotedKeyIsNotAccepted() {
        assertThatThrownBy(() -> Riffle.parseOne("\"a.b\" = v\n"))
                .isInstanceOfSatisfying(
                        RiffleParseException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleError.INVALID_KEY));
    }

    @Test
    void commentsAreNotPreserved() {
        String withComments = "# header\nk = v\n\n# footer\n";
        assertThat(Riffle.writeOne(Riffle.parseOne(withComments))).isEqualTo("k = v\n");
    }

    @Test
    void emptyDocumentWritesNothing() {
        assertThat(Riffle.writeOne(RiffleObject.of(Map.of()))).isEmpty();
    }

    @Test
    void rootArraysCannotBeWritten() {
        assertThatThrownBy(() -> Riffle.writeOne(array(s("a"))))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("root");
    }

    @Test
    void writingIsIdempotentAndRoundTrips() {
        RiffleObject document = object(
                "a", s("text # not a comment"),
                "b", s("-1"),
                "c", array(s("false"), s("@reserved")));
        String written = Riffle.writeOne(document);
        assertThat(Riffle.parseOne(written)).isEqualTo(document);
        assertThat(Riffle.writeOne(Riffle.parseOne(written))).isEqualTo(written);
    }

    static IntStream seeds() {
        return IntStream.range(0, 300);
    }

    @ParameterizedTest
    @MethodSource("seeds")
    void randomValuesRoundTripAndWritingIsIdempotent(int seed) {
        RiffleObject value = new RiffleRandom(new Random(seed)).object();
        String written = Riffle.writeOne(value);
        RiffleObject parsed = Riffle.parseOne(written);
        assertThat(parsed).as(written).isEqualTo(value);
        assertThat(Riffle.writeOne(parsed)).isEqualTo(written);
    }

    @ParameterizedTest
    @MethodSource("seeds")
    void reindentingNeverChangesTheValue(int seed) {
        Random random = new Random(seed);
        RiffleObject value = new RiffleRandom(random).singleLineObject();
        StringBuilder reindented = new StringBuilder();
        for (String line : Riffle.writeOne(value).split("\n", -1)) {
            String stripped = line.replaceFirst("^[ \t]+", "");
            reindented.append(randomIndent(random)).append(stripped).append(random.nextBoolean() ? "\n" : "\r\n");
        }
        assertThat(Riffle.parseOne(reindented.toString())).isEqualTo(value);
    }

    @Test
    void writesAndReadsFilesWithTheSourceNameInDiagnostics(@TempDir Path directory) throws IOException {
        Path file = directory.resolve("config.riffle");
        RiffleObject value = object("port", s("80"));
        Riffle.writeOne(file, value);
        assertThat(Files.readString(file, StandardCharsets.UTF_8)).isEqualTo("port = 80\n");
        RiffleObject parsed = Riffle.parseOne(file);
        assertThat(parsed).isEqualTo(value);
        assertThat(parsed.get("port").location().flatMap(RiffleLocation::source))
                .contains(file.toString());
        assertThatThrownBy(() -> parsed.get("port").asObject())
                .isInstanceOf(RiffleAccessException.class)
                .hasMessage(file + ":1:8: /port: expected map but was string");
    }

    @Test
    void parseErrorsInFilesNameTheFile(@TempDir Path directory) throws IOException {
        Path file = directory.resolve("bad.riffle");
        Files.writeString(file, "a = 1\nb =@int\n", StandardCharsets.UTF_8);
        assertThatThrownBy(() -> Riffle.parseOne(file)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.location().source()).contains(file.toString());
            assertThat(e.getMessage()).startsWith(file + ":2:");
        });
    }

    @Test
    void unicodeSurvivesFiles(@TempDir Path directory) throws IOException {
        Path file = directory.resolve("unicode.riffle");
        RiffleObject value = object("text", s("💡 naïve"), "escaped", s("a\nb"));
        Riffle.writeOne(file, value);
        assertThat(Riffle.parseOne(file)).isEqualTo(value);
    }

    @Test
    void malformedUtf8IsAReportedError(@TempDir Path directory) throws IOException {
        Path file = directory.resolve("latin1.riffle");
        Files.write(file, new byte[] {'k', ' ', '=', ' ', (byte) 0xE9});
        assertThatThrownBy(() -> Riffle.parseOne(file))
                .isInstanceOfSatisfying(
                        RiffleParseException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleError.INVALID_UTF8));
    }

    @Test
    void missingFileIsAnIoError(@TempDir Path directory) {
        assertThatThrownBy(() -> Riffle.parseOne(directory.resolve("absent.riffle")))
                .isInstanceOf(IOException.class);
    }

    @Test
    void readerIsFullyConsumedAndLeftOpen() throws IOException {
        TrackingReader reader = new TrackingReader("a = text\nb < EOF\n    x\n    y\n    EOF\n");
        RiffleObject parsed = Riffle.parseOne(reader);
        assertThat(parsed.get("b").asString()).isEqualTo("x\ny");
        assertThat(parsed.get("a").location().flatMap(RiffleLocation::source)).isEmpty();
        assertThat(reader.closed).isFalse();
    }

    @Test
    void nullArgumentsAreRejected(@TempDir Path directory) {
        assertThatThrownBy(() -> Riffle.writeOne((RiffleContainer) null)).isInstanceOf(NullPointerException.class);
        assertThatThrownBy(() -> Riffle.writeOne(directory.resolve("x"), null))
                .isInstanceOf(NullPointerException.class);
        assertThatThrownBy(() -> Riffle.writeOne(null, object())).isInstanceOf(NullPointerException.class);
        assertThatThrownBy(() -> Riffle.parseOne((String) null)).isInstanceOf(NullPointerException.class);
        assertThatThrownBy(() -> Riffle.parseOne((StringReader) null)).isInstanceOf(NullPointerException.class);
        assertThatThrownBy(() -> Riffle.parseOne((Path) null)).isInstanceOf(NullPointerException.class);
    }

    private static String randomIndent(Random random) {
        StringBuilder indent = new StringBuilder();
        int width = random.nextInt(6);
        for (int i = 0; i < width; i++) {
            indent.append(random.nextBoolean() ? ' ' : '\t');
        }
        return indent.toString();
    }

    private static final class TrackingReader extends StringReader {
        private boolean closed;

        TrackingReader(String text) {
            super(text);
        }

        @Override
        public void close() {
            closed = true;
            super.close();
        }
    }

    @Test
    void namedCollectionsUseOneSpaceAndNoColon() {
        RiffleObject document = object(
                "m", object("k", s("v")),
                "a", array(s("x")),
                "em", object(),
                "ea", array());
        String written = Riffle.writeOne(document);
        assertThat(written).isEqualTo("m {\n    k = v\n}\na [\n    = x\n]\nem {\n}\nea [\n]\n");
        assertThat(Riffle.parseOne(written)).isEqualTo(document);
        assertThat(Riffle.writeOne(Riffle.parseOne(written))).isEqualTo(written);
    }
}
