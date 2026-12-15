package io.github.dhoard.riffle;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Random;

/** Generates values that exercise every kind, quoting rule and multiline spelling. */
final class RiffleRandom {
    private static final String[] PIECES = {
        "a", "b", "Z", "0", " ", "\t", "\"", "#", "/", "//", "|", "!", "@", ":", "=", " {", "}", " [", "]", " ={",
        " =[", "\n", "é", "💡", "null", "true", "int", "\\", ";", ",", "\uFEFF", "\u0001", "\u001f", "\u007F", "~",
        "\"\"\"", "/#", "#/", "    ", "\n\n", "\r", "{", "[", "<", "< EOF", "=~", "={", "=< EOF", "\"x\"", "\\\"", "EOF"
    };
    private static final String[] SPECIAL = {
        "",
        " ",
        "null",
        "true",
        "123",
        "~",
        "@reserved",
        "@int 1",
        "a # b",
        "a // b",
        "#x",
        "//x",
        " {",
        "}",
        " [",
        "]",
        " ={",
        " =[",
        "\"",
        "\"\"",
        "\"hello\"",
        "\"unterminated",
        "= x",
        "=~",
        "< EOF",
        "\\\"",
        "\\",
        "\n",
        "a\nb",
        "\tb",
        "é",
        "💡",
        "\uFEFF",
        "\uFEFFx",
        "x\uFEFFy",
        "\u0001",
        "\u007F",
        "a\n",
        "\na",
        "\n\n",
        "a\n\nb",
        "  a\n\tb  \n   \n",
        "# c\n// d\n/#\n#/",
        "\"\"\"\n",
        "x\n  \"\"\"  \ny",
        "x\n\"\"\"y\n\"\"\" y",
        "a\r\nb",
        "a\n\u0001",
        "a\n\uFEFF",
        "https = //x:1/y?a=b#c",
        "EOF\n",
        "EOF1\nEOF\n",
        "  EOF  \n\tEOF1\t",
        "a\nEOF\nb",
        "a\n    EOF1\n    EOF\nb",
        "{",
        "[",
        "}",
        "]",
        "~",
        "< EOF",
        "=~",
        "=< EOF",
        "~x",
        "<x",
        "=x",
        "@reserved"
    };
    private static final String[] KEY_PIECES = {"a", "b", "Z", "0", "1", ".", "-", "_"};
    private static final String[] KEY_STARTS = {"a", "Z", "0", "1", "_"};

    private final Random random;
    private boolean singleLine;

    RiffleRandom(Random random) {
        this.random = random;
    }

    RiffleObject object() {
        return objectValue(3);
    }

    /** A tree with no heredocs in its canonical form, so every line can be reindented freely. */
    RiffleObject singleLineObject() {
        singleLine = true;
        return objectValue(3);
    }

    private RiffleValue value(int depth) {
        int choice = random.nextInt(depth <= 0 ? 3 : 5);
        return switch (choice) {
            case 0, 1 -> RiffleString.of(text());
            case 2 -> RiffleNull.of();
            case 3 -> objectValue(depth - 1);
            default -> arrayValue(depth - 1);
        };
    }

    private RiffleObject objectValue(int depth) {
        Map<String, RiffleValue> map = new LinkedHashMap<>();
        int size = random.nextInt(4);
        for (int i = 0; i < size; i++) {
            map.put(key(), value(depth));
        }
        return RiffleObject.of(map);
    }

    private RiffleArray arrayValue(int depth) {
        List<RiffleValue> values = new ArrayList<>();
        int size = random.nextInt(4);
        for (int i = 0; i < size; i++) {
            values.add(value(depth));
        }
        return RiffleArray.of(values);
    }

    private String text() {
        String text = anyText();
        return singleLine ? text.replace("\n", "") : text;
    }

    private String anyText() {
        if (random.nextInt(4) == 0) {
            return SPECIAL[random.nextInt(SPECIAL.length)];
        }
        StringBuilder text = new StringBuilder();
        int pieces = random.nextInt(6);
        for (int i = 0; i < pieces; i++) {
            text.append(PIECES[random.nextInt(PIECES.length)]);
        }
        return text.toString();
    }

    /**
     * A key of the one key alphabet (LANGUAGE_SPEC.md §6.2): every key a value tree can hold must
     * also be writable, or a round trip cannot mean anything. The pieces keep the whole legal
     * alphabet in play, including the dot, which is what makes a path segment need quoting.
     */
    private String key() {
        StringBuilder key = new StringBuilder();
        key.append(KEY_STARTS[random.nextInt(KEY_STARTS.length)]);
        int pieces = random.nextInt(4);
        for (int i = 0; i < pieces; i++) {
            key.append(KEY_PIECES[random.nextInt(KEY_PIECES.length)]);
        }
        return key.toString();
    }
}
