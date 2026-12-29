package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;

import java.util.List;
import org.junit.jupiter.api.Test;

/**
 * Leading and trailing horizontal whitespace on a line has no syntactic significance outside a raw
 * block (LANGUAGE_SPEC.md §4.3), and the two combine freely. {@link IndentationTest} covers leading
 * whitespace on its own, including randomized reindentation; this class covers both ends together,
 * and the heredoc, the one line kind whose trailing whitespace is data (§5.2).
 */
class WhitespaceTest {

    private static final List<String> INDENTS = List.of("", " ", "\t", "  \t", "\t \t ");

    private static final List<String> TRAILING = List.of("", " ", "\t", " \t ", "\t  \t");

    /** One line of each normal-mode kind, none of them heredoc content. */
    private static final String DOCUMENT = """
            # a line comment
            empty =
            bare = text
            padded = "  padded  "
            emptyMap {
            }
            emptyArray [
            ]
            map {
                inner = value
            }
            array [
                = one
                = two
            ]
            /#
            commented : 1
            #/
            """;

    /** Surrounds every line, including the empty one after the last LF, with both decorations. */
    private static String padded(String document, String indent, String suffix) {
        StringBuilder out = new StringBuilder();
        for (String line : document.split("\n", -1)) {
            out.append(indent).append(line).append(suffix).append('\n');
        }
        return out.toString();
    }

    private static String visible(String whitespace) {
        return "\"" + whitespace.replace("\t", "\\t") + "\"";
    }

    @Test
    void everyCombinationOfLeadingAndTrailingWhitespaceParsesAlike() {
        RiffleObject expected = Riffle.parseOne(DOCUMENT);

        // The unchanged document holds what the assertions below assume, so equality with it means
        // something: the outer whitespace was dropped and the interior whitespace was kept.
        assertThat(expected.get("bare").asString()).isEqualTo("text");
        assertThat(expected.get("empty").asString()).isEmpty();
        assertThat(expected.get("padded").asString()).isEqualTo("  padded  ");
        assertThat(expected.entries()).doesNotContainKey("commented");

        for (String indent : INDENTS) {
            for (String suffix : TRAILING) {
                assertThat(Riffle.parseOne(padded(DOCUMENT, indent, suffix)))
                        .as("leading %s with trailing %s", visible(indent), visible(suffix))
                        .isEqualTo(expected);
            }
        }
    }

    @Test
    void onlyWhitespaceInsideTheValueIsKept() {
        RiffleObject root =
                Riffle.parseOne("\t a = \t interior  spaces \t \n\t b = \t \"  padded  \" \t \n\t c = \t \n");

        assertThat(root.get("a").asString()).isEqualTo("interior  spaces");
        assertThat(root.get("b").asString()).isEqualTo("  padded  ");
        assertThat(root.get("c").asString()).isEmpty();
    }

    @Test
    void aWhitespaceOnlyLineIsBlank() {
        assertThat(Riffle.parseOne(" \t  \n\t\nbare = text\n")).isEqualTo(Riffle.parseOne("bare = text\n"));
    }

    @Test
    void rawBlockDelimitersTolerateWhitespaceAtBothEnds() {
        RiffleObject expected = Riffle.parseOne("k < EOF\n    one\n    two\n    EOF\n");

        for (String indent : INDENTS) {
            for (String suffix : TRAILING) {
                // Content lines take the indentation but no trailing whitespace: theirs is data.
                String document = indent + "k < EOF" + suffix + "\n"
                        + indent + "    one\n"
                        + indent + "    two\n"
                        + indent + "    EOF" + suffix + "\n";

                assertThat(Riffle.parseOne(document))
                        .as("leading %s with trailing %s", visible(indent), visible(suffix))
                        .isEqualTo(expected);
            }
        }
        assertThat(expected.get("k").asString()).isEqualTo("one\ntwo");
    }

    @Test
    void rawBlockContentKeepsItsTrailingWhitespace() {
        assertThat(Riffle.parseOne("k < EOF\n    text  \n    EOF\n").get("k").asString())
                .isEqualTo("text  ");
    }
}
