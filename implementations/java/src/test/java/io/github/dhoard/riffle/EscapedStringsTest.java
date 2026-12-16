package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * Literal text after {@code =} and explicit escaped strings introduced by {@code "}
 * (LANGUAGE_SPEC.md §5.1, §5.2).
 */
class EscapedStringsTest {

    /** Parses {@code k "..."}: the source is the escaped string, quotes included. */
    private static String escaped(String source) {
        return Riffle.parseOne("k " + source + "\n").get("k").asString();
    }

    /** Parses {@code k = ...}: the source is literal text. */
    private static String literal(String source) {
        return Riffle.parseOne("k = " + source + "\n").get("k").asString();
    }

    private static RiffleObject object(String text) {
        return RiffleObject.of(Map.of("k", RiffleString.of(text)));
    }

    private static void rejects(String document, RiffleError expected) {
        assertThatThrownBy(() -> Riffle.parseOne(document + "\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(expected);
                    assertThat(e.location().line()).isEqualTo(1);
                });
    }

    @Test
    void literalTextKeepsQuotesBackslashesAndHashes() {
        assertThat(literal("Hello world")).isEqualTo("Hello world");
        assertThat(literal("\"hello\"")).isEqualTo("\"hello\"");
        assertThat(literal("\"\"")).isEqualTo("\"\"");
        assertThat(literal("\"")).isEqualTo("\"");
        assertThat(literal("\"unterminated")).isEqualTo("\"unterminated");
        assertThat(literal("He said \"hello\" # not a comment")).isEqualTo("He said \"hello\" # not a comment");
        assertThat(literal("C:\\temp\\new")).isEqualTo("C:\\temp\\new");
        assertThat(literal("\\n")).isEqualTo("\\n");
        assertThat(literal("\"a\" garbage")).isEqualTo("\"a\" garbage");
    }

    @Test
    void escapedStringsDecodeTheirInterior() {
        assertThat(escaped("\"Hello world\"")).isEqualTo("Hello world");
        assertThat(escaped("\" Hello \"")).isEqualTo(" Hello ");
        assertThat(escaped("\"\"")).isEmpty();
        assertThat(escaped("\"\\\"\"")).isEqualTo("\"");
        assertThat(escaped("\"He said \\\"hello\\\"\"")).isEqualTo("He said \"hello\"");
        assertThat(escaped("\"a # b\"")).isEqualTo("a # b");
        assertThat(escaped("\"a \\n b\"")).isEqualTo("a \n b");
        assertThat(escaped("\"abc\\\"\"")).isEqualTo("abc\"");
        assertThat(escaped("\"a\\\\b\"")).isEqualTo("a\\b");
        assertThat(escaped("\"\\t\\b\\f\\r\"")).isEqualTo("\t\b\f\r");
        assertThat(escaped("\"\\u0041\\uD83D\\uDCA1\"")).isEqualTo("A💡");
        assertThat(escaped("\"a\\uFEFFb\"")).isEqualTo("a\uFEFFb");
    }

    @Test
    void literalAndEscapedSpellingsOfOneStringAreEqual() {
        RiffleObject root = Riffle.parseOne("a = hello\nb \"hello\"\n");
        assertThat(root.get("a")).isEqualTo(root.get("b"));
    }

    @Test
    void theFirstUnescapedQuoteEndsTheString() {
        assertThat(escaped("\"a\\\\\"")).isEqualTo("a\\");
        assertThat(escaped("\"a\\\\\\\\\"")).isEqualTo("a\\\\");
        assertThat(escaped("\"a\\\\\\\"b\"")).isEqualTo("a\\\"b");
        rejects("k \"a\" \"b\"", RiffleError.TRAILING_TOKENS);
        rejects("k \"He said \"hello\"\"", RiffleError.TRAILING_TOKENS);
        rejects("k \"\"\"x\"\"\"", RiffleError.TRAILING_TOKENS);
    }

    @Test
    void aMissingCloserIsReportedBeforeAnInvalidEscape() {
        rejects("k \"abc\\\"", RiffleError.UNTERMINATED_STRING);
        rejects("k \"abc\\\\\\\"", RiffleError.UNTERMINATED_STRING);
        rejects("k \"\\q", RiffleError.UNTERMINATED_STRING);
        rejects("k \"abc", RiffleError.UNTERMINATED_STRING);
        rejects("k \"", RiffleError.UNTERMINATED_STRING);
        rejects("k \"bad\\q\"", RiffleError.INVALID_ESCAPE);
        rejects("k \"\\w+\"", RiffleError.INVALID_ESCAPE);
        rejects("k \"\\u12\"", RiffleError.INVALID_ESCAPE);
        rejects("k \"\\uD83D\"", RiffleError.INVALID_ESCAPE);
        rejects("k \"\\q\" extra", RiffleError.INVALID_ESCAPE);
    }

    @Test
    void textAfterTheClosingQuoteIsRejected() {
        rejects("k \"a\" # text", RiffleError.TRAILING_TOKENS);
        rejects("k \"a\" garbage", RiffleError.TRAILING_TOKENS);
        rejects("k \"a\",", RiffleError.TRAILING_TOKENS);
    }

    @Test
    void arrayElementsUseTheSameValueRule() {
        RiffleObject root = Riffle.parseOne("""
                list [
                    "one \\"two\\""
                    = "a # b"
                    "a # b"
                ]
                """);
        assertThat(root.get("list").asArray().get(0).asString()).isEqualTo("one \"two\"");
        assertThat(root.get("list").asArray().get(1).asString()).isEqualTo("\"a # b\"");
        assertThat(root.get("list").asArray().get(2).asString()).isEqualTo("a # b");
    }

    @Test
    void quotedKeySyntaxIsRejected() {
        assertThatThrownBy(() -> Riffle.parseOne("\"a\\\"b\" = v\n"))
                .isInstanceOfSatisfying(
                        RiffleParseException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleError.INVALID_KEY));
        assertThatThrownBy(() -> Riffle.parseOne("\"a\"b\" = v\n"))
                .isInstanceOfSatisfying(
                        RiffleParseException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleError.INVALID_KEY));
    }

    @Test
    void theCanonicalWriterPrefersLiteralTextAndEscapesInteriorQuotes() {
        RiffleObject padded = object("  He said \"hello\"  ");
        String written = Riffle.writeOne(padded);
        assertThat(written).isEqualTo("k \"  He said \\\"hello\\\"  \"\n");
        assertThat(Riffle.parseOne(written)).isEqualTo(padded);
        assertThat(Riffle.writeOne(Riffle.parseOne(written))).isEqualTo(written);
        assertThat(Riffle.writeOne(object("He said \"hello\""))).isEqualTo("k = He said \"hello\"\n");
        assertThat(Riffle.writeOne(object("\"hello\""))).isEqualTo("k = \"hello\"\n");
        assertThat(Riffle.writeOne(object("\""))).isEqualTo("k = \"\n");
        assertThat(Riffle.writeOne(object(" \""))).isEqualTo("k \" \\\"\"\n");
    }

    @Test
    void interiorQuotesAndHashesRoundTripThroughTheCanonicalWriter() {
        for (String text : new String[] {"a\" # b", "a\" // b", "a\"\" # b", "a\"\t#b", "x # y"}) {
            RiffleObject document = object(text);
            String written = Riffle.writeOne(document);
            assertThat(Riffle.parseOne(written)).as(written).isEqualTo(document);
            assertThat(Riffle.writeOne(Riffle.parseOne(written))).as(written).isEqualTo(written);
        }
        assertThat(Riffle.writeOne(object("a\" # b"))).isEqualTo("k = a\" # b\n");
        assertThat(Riffle.writeOne(object("a\"\t#b"))).isEqualTo("k \"a\\\"\\t#b\"\n");
        assertThat(Riffle.writeOne(object("x # y"))).isEqualTo("k = x # y\n");
        assertThat(Riffle.writeOne(object("#x"))).isEqualTo("k = #x\n");
    }

    @Test
    void boundedStringsRoundTripThroughTheCanonicalWriter() {
        char[] alphabet = {'"', '\\', '#', '/', ' ', '\t', '\n', 'a', '\uFEFF', '=', '~', '{', '<'};
        for (int length = 0; length <= 4; length++) {
            int combinations = (int) Math.pow(alphabet.length, length);
            for (int number = 0; number < combinations; number++) {
                StringBuilder text = new StringBuilder();
                int digits = number;
                for (int i = 0; i < length; i++) {
                    text.append(alphabet[digits % alphabet.length]);
                    digits /= alphabet.length;
                }
                RiffleObject document = object(text.toString());
                String written = Riffle.writeOne(document);
                assertThat(Riffle.parseOne(written)).as("written = %s", written).isEqualTo(document);
                assertThat(Riffle.writeOne(Riffle.parseOne(written)))
                        .as("written = %s", written)
                        .isEqualTo(written);
            }
        }
    }
}
