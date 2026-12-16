package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.List;
import java.util.Map;
import java.util.Random;
import java.util.stream.IntStream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.MethodSource;
import org.junit.jupiter.params.provider.ValueSource;

/** Literal heredocs: every content rule of LANGUAGE_SPEC.md §4 and their canonical form. */
class RawBlockTest {

    private static String text(String document) {
        return Riffle.parseOne(document).get("k").asString();
    }

    private static String block(String... lines) {
        return "k < EOF\n" + String.join("\n", lines) + "\n";
    }

    private static void rejects(String document, RiffleError category, int line) {
        assertThatThrownBy(() -> Riffle.parseOne(document)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(category);
            assertThat(e.location().line()).isEqualTo(line);
        });
    }

    private static RiffleObject document(String value) {
        return RiffleObject.of(Map.of("k", RiffleString.of(value)));
    }

    private static String written(String value) {
        return Riffle.writeOne(document(value));
    }

    @Test
    void theOpenerTakesSpacedAndTabbedDelimitersAndOnlyTrailingWhitespace() {
        assertThat(text("k < EOF \t\n    a\n    EOF\n")).isEqualTo("a");
        assertThat(text("k < EOF\n    a\n    EOF")).isEqualTo("a");
        assertThat(text("k <\tEOF\n    a\n    EOF")).isEqualTo("a");
        assertThat(text("k <  \t EOF\n    a\n    EOF")).isEqualTo("a");
        assertThat(text("k < _D2\n    a\n    _D2")).isEqualTo("a");
        rejects("k < EOF text\n", RiffleError.TRAILING_TOKENS, 1);
        rejects("k <\n", RiffleError.INVALID_VALUE, 1);
        rejects("k < \n", RiffleError.INVALID_VALUE, 1);
        rejects("k <EOF\n    a\n    EOF\n", RiffleError.INVALID_VALUE, 1);
        rejects("k < 1EOF\n", RiffleError.INVALID_VALUE, 1);
        rejects("k < \"EOF\"\n", RiffleError.INVALID_VALUE, 1);
        rejects("k < A-B\n", RiffleError.INVALID_VALUE, 1);
        rejects("k < A#\n", RiffleError.INVALID_VALUE, 1);
        rejects("k < A.1\n", RiffleError.INVALID_VALUE, 1);
        rejects("k < \u00c9OF\n", RiffleError.INVALID_VALUE, 1);
        rejects("k < -EOF\n", RiffleError.INVALID_VALUE, 1);
        rejects("k < EOF # note\n", RiffleError.TRAILING_TOKENS, 1);
        rejects("k =<<EOF\n", RiffleError.INVALID_VALUE, 1);
        rejects("k =<< EOF\n    a\n    EOF\n", RiffleError.INVALID_VALUE, 1);
        rejects("k =< EOF\n    a\n    EOF\n", RiffleError.INVALID_VALUE, 1);
        rejects("k << EOF\n    a\n    EOF\n", RiffleError.INVALID_VALUE, 1);
    }

    @Test
    void tripleQuotesAreNeitherARawBlockNorOneString() {
        assertThat(text("k = \"\"\"\n")).isEqualTo("\"\"\"");
        assertThat(text("k \"\\\"\"\n")).isEqualTo("\"");
        rejects("k \"\"\"\n", RiffleError.TRAILING_TOKENS, 1);
        rejects("k \"\"\"\"\n", RiffleError.TRAILING_TOKENS, 1);
        assertThat(written("\"")).isEqualTo("k = \"\n");
    }

    @Test
    void aTripleQuoteOpenerIsNeverAKey() {
        rejects("\"\"\"\n", RiffleError.INVALID_KEY, 1);
        rejects("\"\"\"\n    a\n\"\"\"\n", RiffleError.INVALID_KEY, 1);
    }

    @Test
    void arrayElementsMayBeHeredocs() {
        RiffleArray array = Riffle.parseOne("k [\n    < EOF\n    a\n    b\n    EOF\n    = c\n]\n")
                .getArray("k");
        assertThat(array.values()).extracting(RiffleValue::asString).containsExactly("a\nb", "c");
    }

    @Test
    void theFirstLineThatTrimsToTheDelimiterCloses() {
        RiffleObject root = Riffle.parseOne(block("  \ta", "  \tEOF \t", "after = 1"));
        assertThat(root.getString("k")).isEqualTo("a");
        assertThat(root.getInt("after")).isEqualTo(1);
    }

    @Test
    void linesThatOnlyContainTheDelimiterWithOtherTextAreContent() {
        assertThat(text(block("    EOFx", "    xEOF", "    EOF y", "    EOF"))).isEqualTo("EOFx\nxEOF\nEOF y");
    }

    @Test
    void contentIsRawIncludingNestedLookingSyntaxAndCommentMarkers() {
        String content = String.join(
                "\n",
                "# c",
                "// d",
                "/#",
                "#/",
                "{",
                "[",
                "}",
                "]",
                "@int 1",
                "a : b",
                "\\n \\q \\u0000",
                "\"quoted\"",
                "\"\"\"",
                "inner < EOF",
                "    payload",
                "    EOF");
        StringBuilder document = new StringBuilder("k < RIFFLE\n");
        for (String line : content.split("\n")) {
            document.append("  ").append(line).append('\n');
        }
        assertThat(text(document.append("  RIFFLE\n").toString())).isEqualTo(content);
    }

    @Test
    void theClosersIndentationIsRemovedFromEveryLine() {
        assertThat(text(block("    a", "      b", "    c", "    EOF"))).isEqualTo("a\n  b\nc");
        assertThat(text(block("a", "  b", "EOF"))).isEqualTo("a\n  b");
        assertThat(text(block("\t\ta", "\t\t\tb", "\t\tEOF"))).isEqualTo("a\n\tb");
    }

    @Test
    void shortWhitespaceOnlyLinesBecomeEmpty() {
        assertThat(text(block("    a", "", "  ", "\t", "    b", "    EOF"))).isEqualTo("a\n\n\n\nb");
    }

    @Test
    void whitespaceOnlyLinesKeepWhatFollowsTheIndentation() {
        assertThat(text(block("    a", "    ", "      ", "    \t", "    EOF"))).isEqualTo("a\n\n  \n\t");
    }

    @ParameterizedTest
    @ValueSource(strings = {"  a", "\ta", "   \ta", "a", "\t\t\t\t\t"})
    void aLineWithoutTheIndentationIsRejectedAtThatLine(String line) {
        rejects(block("    ok", line, "    EOF"), RiffleError.INVALID_INDENTATION, 3);
    }

    @Test
    void tabsAndSpacesAreNotInterchangeable() {
        rejects(block("\ta", "    EOF"), RiffleError.INVALID_INDENTATION, 2);
        rejects(block("    a", "\tEOF"), RiffleError.INVALID_INDENTATION, 2);
        rejects(block(" \ta", "\t EOF"), RiffleError.INVALID_INDENTATION, 2);
    }

    @Test
    void trailingWhitespaceIsPreserved() {
        assertThat(text(block("    a  ", "    b\t", "    EOF"))).isEqualTo("a  \nb\t");
    }

    @Test
    void linesJoinWithLfAndTheLastLineHasNoNewline() {
        assertThat(text("k < EOF\r\n    a\r\n\r\n    b\r\n    EOF\r\n")).isEqualTo("a\n\nb");
        assertThat(text(block("    a", "", "    EOF"))).isEqualTo("a\n");
        assertThat(text(block("", "    a", "    EOF"))).isEqualTo("\na");
    }

    @Test
    void anEmptyBodyAndOneBlankLineAreEmptyStrings() {
        assertThat(text("k < EOF\nEOF\n")).isEmpty();
        assertThat(text("k < EOF\n    EOF")).isEmpty();
        assertThat(text(block("", "EOF"))).isEmpty();
        assertThat(text("k < EOF\n\n    EOF\n")).isEmpty();
    }

    @Test
    void onlySpaceAndTabMaySurroundADelimiterLine() {
        String content = "\u00a0EOF\nEOF\u00a0\nEOF\"x\nEOF\u3000";
        String source = block("    \u00a0EOF", "    EOF\u00a0", "    EOF\"x", "    EOF\u3000", "    EOF");

        assertThat(text(source)).isEqualTo(content);
        assertThat(Riffle.parseOne(written(content)).getString("k")).isEqualTo(content);
    }

    @Test
    void aDelimiterFlankedByOtherCharactersDoesNotClose() {
        rejects("k < EOF\n    a\n    EOF\u00a0\n", RiffleError.UNTERMINATED_STRING, 1);
    }

    @Test
    void aDelimiterLineWithAControlCharacterIsContentAndIsRejected() {
        rejects(block("    a", "    EOF\u000b", "    b", "    EOF"), RiffleError.INVALID_CHARACTER, 3);
    }

    @Test
    void tabsAreAllowedAndOtherControlCharactersAreNot() {
        assertThat(text(block("    a\tb", "    EOF"))).isEqualTo("a\tb");
        rejects(block("    a\u0001b", "    EOF"), RiffleError.INVALID_CHARACTER, 2);
        rejects(block("    a\u0000b", "    EOF"), RiffleError.INVALID_CHARACTER, 2);
        rejects(block("    a\u007Fb", "    EOF"), RiffleError.INVALID_CHARACTER, 2);
        rejects(block("    a\uFEFFb", "    EOF"), RiffleError.INVALID_CHARACTER, 2);
        rejects(block("    a\rb", "    EOF"), RiffleError.INVALID_LINE_ENDING, 2);
    }

    @Test
    void anUnterminatedHeredocIsReportedAtTheOpener() {
        rejects("a = 1\nk < EOF\n    text\n", RiffleError.UNTERMINATED_STRING, 2);
        rejects("k < EOF", RiffleError.UNTERMINATED_STRING, 1);
        rejects("k < EOF\nbad indentation\n    \u0001\n", RiffleError.UNTERMINATED_STRING, 1);
        rejects("k < EOF\n\u0001a\n    EOF\n", RiffleError.INVALID_CHARACTER, 2);
    }

    @Test
    void aHeredocDoesNotCountTowardTheNestingLimit() {
        StringBuilder document = new StringBuilder();
        for (int i = 0; i < 128; i++) {
            document.append("k").append(i).append("  {\n");
        }
        document.append("k < EOF\na\nEOF\n");
        document.append("}\n".repeat(128));
        assertThat(Riffle.parseOne(document.toString(), RiffleOptions.maxDepth(128))
                        .entries())
                .hasSize(1);
    }

    @Test
    void anOpenerInsideABlockCommentIsCommentedOutText() {
        RiffleObject root = Riffle.parseOne("/#\nk < EOF\n#/\nafter = value\n");
        assertThat(root.entries()).containsOnlyKeys("after");
        assertThat(Riffle.parseOne("/#\nEOF\n/#\nEOF\n#/\n#/\nafter = 1\n").entries())
                .containsOnlyKeys("after");
    }

    @Test
    void blockCommentDelimitersInsideAHeredocAreContent() {
        assertThat(text(block("    /#", "    #/", "    /# open", "    EOF"))).isEqualTo("/#\n#/\n/# open");
        assertThat(Riffle.parseOne(block("/#", "EOF") + "after = 1\n").entries())
                .containsOnlyKeys("k", "after");
    }

    @Test
    void theWriterUsesAHeredocForRepresentableMultilineStrings() {
        assertThat(written("a\n\n  b\n")).isEqualTo("k < EOF\n    a\n\n      b\n\n    EOF\n");
        assertThat(written("   \nx")).isEqualTo("k < EOF\n       \n    x\n    EOF\n");
    }

    @Test
    void theWriterIndentsContentOneLevelDeeperThanItsEntryOrElement() {
        RiffleObject value = RiffleObject.of(Map.of(
                "m",
                RiffleObject.of(Map.of("k", RiffleString.of("a\nb"))),
                "l",
                RiffleArray.of(List.of(RiffleString.of("c\nd")))));
        String written = Riffle.writeOne(value);
        assertThat(written).contains("    k < EOF\n        a\n        b\n        EOF\n");
        assertThat(written).contains("    < EOF\n        c\n        d\n        EOF\n");
        assertThat(Riffle.parseOne(written)).isEqualTo(value);
    }

    @Test
    void theWriterChoosesTheFirstNoncollidingDelimiter() {
        assertThat(written("EOF\n")).startsWith("k < EOF1\n");
        assertThat(written("EOF\nEOF1\nEOF2\n")).startsWith("k < EOF3\n");
        assertThat(written("  EOF  \n\tEOF1\t\n")).startsWith("k < EOF2\n");
        assertThat(written("EOF\nEOF2\n")).startsWith("k < EOF1\n");
        assertThat(written("eof\nEOFx\n")).startsWith("k < EOF\n");
        assertThat(written("\"\"\"\nx\n\"\"\"\n")).startsWith("k < EOF\n");
        assertThat(written("EOF\n")).isEqualTo("k < EOF1\n    EOF\n\n    EOF1\n");

        StringBuilder lines = new StringBuilder("EOF\n");
        for (int i = 1; i < 200; i++) {
            lines.append("EOF").append(i).append('\n');
        }
        String text = lines.toString();
        assertThat(written(text)).startsWith("k < EOF200\n");
        assertThat(Riffle.parseOne(written(text))).isEqualTo(document(text));
    }

    @ParameterizedTest
    @ValueSource(strings = {"a\r\nb", "a\nb\u0001", "a\n\u007F", "a\n\uFEFF"})
    void unrepresentableMultilineStringsAreQuotedOnOneLine(String value) {
        String written = written(value);
        assertThat(written.lines()).hasSize(1);
        assertThat(Riffle.parseOne(written)).isEqualTo(document(value));
    }

    @ParameterizedTest
    @ValueSource(
            strings = {
                "\n",
                "\n\n",
                "a\n",
                "\na",
                "\n\na\n\n",
                "   \n\t\n  x  \n",
                "\ta\n\tb",
                "# c\n// d\n/#\n#/\n {\n [\n= @int 1",
                "\"\"\"x\nx\"\"\"\n\"\"\" y",
                "a\n\"\"\"\nb",
                "\"\nb",
                "a\\n\nb\\",
            })
    void multilineStringsRoundTrip(String value) {
        String written = written(value);
        assertThat(written).startsWith("k < ");
        assertThat(Riffle.parseOne(written)).as(written).isEqualTo(document(value));
        assertThat(Riffle.writeOne(Riffle.parseOne(written))).isEqualTo(written);
    }

    static IntStream seeds() {
        return IntStream.range(0, 200);
    }

    @ParameterizedTest
    @MethodSource("seeds")
    void shiftingAWholeDocumentByOneIndentNeverChangesTheValue(int seed) {
        RiffleObject value = new RiffleRandom(new Random(seed)).object();
        StringBuilder shifted = new StringBuilder();
        for (String line : Riffle.writeOne(value).split("\n", -1)) {
            shifted.append(line.isEmpty() ? "" : "\t ").append(line).append('\n');
        }
        assertThat(Riffle.parseOne(shifted.toString())).as(shifted.toString()).isEqualTo(value);
    }
}
