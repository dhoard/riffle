package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;

import org.junit.jupiter.api.Test;

/** Where a parsed value is located: at its introducer, or at the first character of single-line text. */
class ValueLocationTest {

    private static RiffleLocation at(int line, int column) {
        return new RiffleLocation(null, line, column);
    }

    @Test
    void eachValueIsLocatedAtItsIntroducerOrLiteralText() {
        RiffleObject root = Riffle.parseOne(
                "lit =   text\nempty =\nesc = \"x\"\nnil ~\nm {\n}\na [\n    ~\n]\nh < EOF\n" + "    body\n    EOF\n");
        assertThat(root.get("lit").location()).contains(at(1, 9));
        assertThat(root.get("empty").location()).contains(at(2, 8));
        assertThat(root.get("esc").location()).contains(at(3, 7));
        assertThat(root.get("nil").location()).contains(at(4, 5));
        assertThat(root.get("m").location()).contains(at(5, 3));
        assertThat(root.get("a").location()).contains(at(7, 3));
        assertThat(root.get("a").asArray().get(0).location()).contains(at(8, 5));
        assertThat(root.get("h").location()).contains(at(10, 3));
    }
}
