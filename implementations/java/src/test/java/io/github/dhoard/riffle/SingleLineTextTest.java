package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.LinkedHashMap;
import java.util.Map;
import org.junit.jupiter.api.Test;

/** Single-line text after {@code =} and its canonical writing (LANGUAGE_SPEC.md §5.1, §11.2). */
class SingleLineTextTest {

    private static String read(String document) {
        return Riffle.parseOne(document).get("k").asString();
    }

    private static RiffleObject object(String text) {
        return RiffleObject.of(Map.of("k", RiffleString.of(text)));
    }

    private static String writeValue(String text) {
        LinkedHashMap<String, RiffleValue> entries = new LinkedHashMap<>();
        entries.put("k", RiffleString.of(text));
        return Riffle.writeOne(RiffleObject.of(entries));
    }

    private static void rejects(String document, RiffleError expected) {
        assertThatThrownBy(() -> Riffle.parseOne(document)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(expected);
            assertThat(e.location().line()).isEqualTo(document.startsWith("list [") ? 2 : 1);
        });
    }

    @Test
    void decodingFollowsTheSection5_1Rules() {
        String[][] table = {
            {"k = hello", "hello"},
            {"k =    hello   ", "hello"},
            {"k = hello   world", "hello   world"},
            {"k = \"  hello  \"", "  hello  "},
            {"k = \"hello\"", "hello"},
            {"k = \"\"hello\"\"", "\"hello\""},
            {"k = \"\"\"", "\""},
            {"k = \"", "\""},
            {"k = \"hello", "\"hello"},
            {"k = hello\"", "hello\""},
            {"k = \"say \"hello\"\"", "say \"hello\""},
            {"k =", ""},
            {"k = \"\"", ""},
            {"k = \"  \"", "  "},
            {"k = \\n", "\\n"},
            {"k = \"\\n\"", "\\n"},
            {"k = ~", "~"},
            {"k = {}", "{}"},
            {"k = []", "[]"},
            {"k = < EOF", "< EOF"},
            {"k = # comment", "# comment"},
            {"k = a\tb", "a\tb"},
            {"k = \"\ttab\t\"", "\ttab\t"},
        };
        for (String[] row : table) {
            assertThat(read(row[0])).as(row[0]).isEqualTo(row[1]);
            String element = row[0].substring(2);
            assertThat(Riffle.parseOne("k [\n    " + element + "\n]")
                            .get("k")
                            .asArray()
                            .get(0)
                            .asString())
                    .as("element " + row[0])
                    .isEqualTo(row[1]);
        }
        assertThat(Riffle.parseOne("k ~\n").get("k").isNull()).isTrue();
    }

    @Test
    void arrayElementsUseTheSameSingleLineRule() {
        RiffleObject root = Riffle.parseOne("""
                list [
                    = one "two"
                    = "  padded  "
                    = ""hello""
                    =
                    = a\tb
                    =
                    ~
                ]
                """);
        RiffleArray list = root.get("list").asArray();
        assertThat(list.get(0).asString()).isEqualTo("one \"two\"");
        assertThat(list.get(1).asString()).isEqualTo("  padded  ");
        assertThat(list.get(2).asString()).isEqualTo("\"hello\"");
        assertThat(list.get(3).asString()).isEmpty();
        assertThat(list.get(4).asString()).isEqualTo("a\tb");
        assertThat(list.get(5).asString()).isEmpty();
        assertThat(list.get(6).isNull()).isTrue();
    }

    @Test
    void invalidCharactersAndRetiredQuotedSyntaxAreRejected() {
        rejects("k = a\u0001b\n", RiffleError.INVALID_CHARACTER);
        rejects("k = a\u007fb\n", RiffleError.INVALID_CHARACTER);
        rejects("k = a\ufeffb\n", RiffleError.INVALID_CHARACTER);
        rejects("k = a\u000bb\n", RiffleError.INVALID_CHARACTER);
        rejects("k \"hello\"\n", RiffleError.MISSING_ENTRY_DELIMITER);
        rejects("\"hello\"\n", RiffleError.MISSING_ENTRY_DELIMITER);
        rejects("list [\n    \"hello\"\n]\n", RiffleError.INVALID_VALUE);
        rejects("k =\"hello\"\n", RiffleError.INVALID_VALUE);
        rejects("k =~x\n", RiffleError.INVALID_VALUE);
    }

    @Test
    void aLineThatStartsWithAQuoteHasNoIntroducerAndFailsAsEntry() {
        rejects("\"a\\\n", RiffleError.MISSING_ENTRY_DELIMITER);
        rejects("\"a\\  \n", RiffleError.MISSING_ENTRY_DELIMITER);
    }

    @Test
    void theCanonicalWriterUsesBareOrPairedSingleLineText() {
        String[][] table = {
            {"hello", "k = hello\n"},
            {"\"hello\"", "k = \"\"hello\"\"\n"},
            {"\"", "k = \"\n"},
            {"\"\"", "k = \"\"\"\"\n"},
            {"\"\"\"", "k = \"\"\"\"\"\n"},
            {"  hello  ", "k = \"  hello  \"\n"},
            {"\ttext\t", "k = \"\ttext\t\"\n"},
            {"a\tb", "k = a\tb\n"},
            {"a\\b", "k = a\\b\n"},
            {"a\"b", "k = a\"b\n"},
            {"\"hello", "k = \"hello\n"},
            {"hello\"", "k = hello\"\n"},
            {" ", "k = \" \"\n"},
            {"", "k =\n"},
        };
        for (String[] row : table) {
            RiffleObject value = object(row[0]);
            assertThat(Riffle.writeOne(value)).as(row[0]).isEqualTo(row[1]);
            assertThat(Riffle.parseOne(row[1])).as(row[1]).isEqualTo(value);
            assertThat(Riffle.writeOne(Riffle.parseOne(row[1]))).as(row[1]).isEqualTo(row[1]);
        }
    }

    @Test
    void theCanonicalWriterRefusesUnrepresentableStrings() {
        for (String text :
                new String[] {"a\rb", "a\ufeffb", "a\u0001b", "a\u007fb", "a\nb\rc", "a\nb\u0001c", "a\r\nb"}) {
            assertThatThrownBy(() -> writeValue(text)).isInstanceOf(IllegalArgumentException.class);
        }
    }

    @Test
    void unpairedSurrogatesAreRejectedAndSupplementaryCharactersRoundTrip() {
        assertThat(Syntax.hasUnpairedSurrogate("a\uD83D\uDE00b")).isFalse();
        assertThat(Syntax.hasUnpairedSurrogate("x\uD83D")).isTrue();
        assertThat(Syntax.hasUnpairedSurrogate("x\uD83Dy")).isTrue();
        assertThat(Syntax.hasUnpairedSurrogate("\uDE00x")).isTrue();
        assertThat(Syntax.hasUnpairedSurrogate("")).isFalse();
        rejects("k = x\uD83D\n", RiffleError.INVALID_UTF8);
        rejects("k = \uDCA1\n", RiffleError.INVALID_UTF8);
        RiffleObject value = object("a💡b");
        assertThat(Riffle.writeOne(value)).isEqualTo("k = a💡b\n");
        assertThat(Riffle.parseOne(Riffle.writeOne(value))).isEqualTo(value);
    }

    @Test
    void boundedRepresentableStringsRoundTripThroughTheCanonicalWriter() {
        char[] alphabet = {'"', '\\', '#', '/', ' ', '\t', '\n', 'a', '\u00A0', '\u2028', '=', '~', '{', '<'};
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

    @Test
    void anOpenerIsOnlyAnEmptyCollectionWhenItsCloserEndsTheLine() {
        assertThatThrownBy(() -> Riffle.parseOne("k [ ] x\n")).isInstanceOf(RiffleParseException.class);
        assertThatThrownBy(() -> Riffle.parseOne("k { } y\n")).isInstanceOf(RiffleParseException.class);
    }
}
