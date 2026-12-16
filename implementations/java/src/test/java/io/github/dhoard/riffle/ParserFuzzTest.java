package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;

import java.util.Random;
import org.junit.jupiter.api.Test;

/**
 * Random token soup only ever fails as {@link RiffleParseException}, and every document the
 * parser accepts is written back in canonical form, which parses to an equal value.
 */
class ParserFuzzTest {

    private static final String[] TOKENS = {
        "a",
        "k",
        "key",
        "=",
        ":",
        " ",
        "\t",
        "\n",
        "\r\n",
        "#",
        "//",
        "\"",
        "\\",
        "\\u0041",
        "\\uD83D",
        "\\uDCA1",
        " {",
        "}",
        " [",
        "]",
        "{}",
        "[]",
        "@",
        "@int",
        "@scope/name",
        "1",
        "-1",
        "0.5",
        "1e3",
        "true",
        "false",
        "null",
        "~",
        "é",
        "💡",
        "\uFEFF",
        "\u0001",
        "@int [",
        "/#",
        "#/",
        "\"\"\"",
        "k : \"\"\"\n",
        "\n    \"\"\"\n",
        "\n\t\"\"\"",
        "    text",
        "k = v",
        "k =",
        "k = {",
        "k = [",
        "k = {}",
        "k = []",
        "k {",
        "k [",
        "k {}",
        "k []",
        "\"k\" = v",
        "\"k\" {",
        "\"k\" []",
        "k \"v\"",
        " ~",
        "~",
        "x ~",
        "k ~",
        "\n~",
        " < EOF",
        "k < EOF",
        "k < EOF\n",
        "k < EOF\n    body\n    EOF",
        "k < EOF\n    EOF1\n    EOF",
        "k < EOF\n    EOF\n    EOF",
        " ={",
        " =[",
        "k ={",
        "k ={}",
        "k =[]",
        "\"k\" ={",
        "k = \"v\"",
        " =~",
        "=~",
        "k =~",
        "\n=~",
        " =< EOF",
        "k =< EOF\n    body\n    EOF",
        "k <EOF",
        "k << EOF",
        "\n    EOF",
        "\n    EOF1",
        "k =\"\"\"",
        "\"\"\"\"",
        "#x",
        "/#x",
        "@scope",
        "{x",
        "[x",
        "~x",
        "<x",
        "=x",
        "\"\"",
        "x = prefix { a = b }",
        "x = {}",
        "x = []",
        "x \"\""
    };

    @Test
    void randomTokenSoupFailsOnlyWithParseErrorsAndAcceptedDocumentsRoundTrip() {
        Random random = new Random(20260101);
        int accepted = 0;
        for (int i = 0; i < 5_000; i++) {
            String document = randomDocument(random);
            RiffleObject parsed;
            try {
                parsed = Riffle.parseOne(document);
            } catch (RiffleParseException expected) {
                continue;
            }
            accepted++;
            String written = Riffle.writeOne(parsed);
            assertThat(Riffle.parseOne(written)).as(document).isEqualTo(parsed);
            assertThat(Riffle.writeOne(Riffle.parseOne(written))).as(document).isEqualTo(written);
        }
        assertThat(accepted).as("the corpus must accept some documents").isPositive();
    }

    @Test
    void deepNestedDocumentsRoundTripWithUnboundedOptions() {
        int depth = 1000;
        String document = "root [\n" + "[\n".repeat(depth) + "= x\n" + "]\n".repeat(depth) + "]\n";
        RiffleObject parsed = Riffle.parseOne(document, RiffleOptions.UNBOUNDED);
        String written = Riffle.writeOne(parsed, RiffleOptions.UNBOUNDED);
        assertThat(Riffle.parseOne(written, RiffleOptions.UNBOUNDED)).isEqualTo(parsed);
        assertThat(Riffle.writeOne(Riffle.parseOne(written, RiffleOptions.UNBOUNDED), RiffleOptions.UNBOUNDED))
                .isEqualTo(written);
    }

    private static String randomDocument(Random random) {
        StringBuilder document = new StringBuilder();
        int tokens = 1 + random.nextInt(8);
        for (int i = 0; i < tokens; i++) {
            document.append(TOKENS[random.nextInt(TOKENS.length)]);
        }
        return document.toString();
    }
}
