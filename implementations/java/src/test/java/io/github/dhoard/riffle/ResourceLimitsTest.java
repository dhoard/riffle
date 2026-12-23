package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * Explicitly unbounded nesting uses iterative traversal; configured caps are enforced by parsing
 * and writing. The default Java cap is covered by DefaultDepthPolicyTest.
 * Documents that are large only in width or line length are accepted, because time and memory stay
 * proportional to the input.
 */
class ResourceLimitsTest {

    /** A root map whose single member holds {@code blocks} nested maps around {@code leaf}. */
    private static RiffleObject mapChain(int blocks, RiffleValue leaf) {
        RiffleValue value = leaf;
        for (int i = 0; i < blocks; i++) {
            value = RiffleObject.of(Map.of("k" + i, value));
        }
        return RiffleObject.of(Map.of("root", value));
    }

    /** A root map whose single member holds {@code blocks} alternating maps and arrays. */
    private static RiffleObject mixedChain(int blocks) {
        RiffleValue value = RiffleString.of("leaf");
        for (int i = 0; i < blocks; i++) {
            value = i % 2 == 0 ? RiffleObject.of(Map.of("k" + i, value)) : RiffleArray.of(List.of(value));
        }
        return RiffleObject.of(Map.of("root", value));
    }

    @Test
    void aTreeAtThePortableLimitRoundTrips() {
        RiffleObject value = mapChain(RiffleOptions.MAX_DEPTH, RiffleString.of("leaf"));

        String written = Riffle.writeOne(value);
        RiffleObject parsed = Riffle.parseOne(written);

        assertThat(parsed).isEqualTo(value);
        assertThat(parsed.hashCode()).isEqualTo(value.hashCode());
        assertThat(parsed.toString()).isEqualTo(value.toString());
        assertThat(Riffle.writeOne(parsed)).isEqualTo(written);
    }

    @Test
    void aTreeBuiltInCodeBeyondTheLimitIsTraversedWithoutRecursion() {
        RiffleObject value = mapChain(10_000, RiffleString.of("leaf"));
        RiffleObject same = mapChain(10_000, RiffleString.of("leaf"));

        assertThat(value).isEqualTo(same);
        assertThat(value.hashCode()).isEqualTo(same.hashCode());
        assertThat(value.toString()).isEqualTo(same.toString());
        assertThatThrownBy(() -> Riffle.writeOne(value))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("256");
    }

    @Test
    void mixedMapsAndArraysRoundTripAtTheLimit() {
        RiffleObject value = mixedChain(RiffleOptions.MAX_DEPTH);
        assertThat(Riffle.parseOne(Riffle.writeOne(value))).isEqualTo(value);
    }

    @Test
    void aConfiguredCapIsEnforcedByTheParserAndTheWriter() {
        RiffleObject value = mapChain(128, RiffleString.of("leaf"));
        String written = Riffle.writeOne(value);

        assertThat(Riffle.parseOne(written, RiffleOptions.maxDepth(128))).isEqualTo(value);
        assertThatThrownBy(() -> Riffle.writeOne(mapChain(129, RiffleString.of("leaf")), RiffleOptions.maxDepth(128)))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("128");
        assertThatThrownBy(() -> Riffle.parseOne(
                        Riffle.writeOne(mapChain(129, RiffleString.of("leaf"))), RiffleOptions.maxDepth(128)))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.RESOURCE_LIMIT_EXCEEDED);
                    assertThat(e.location().line()).isEqualTo(129);
                });
    }

    @Test
    void anEmptyCollectionCountsTowardACap() {
        RiffleObject value = mapChain(128, RiffleObject.of(Map.of()));
        String written = Riffle.writeOne(value, RiffleOptions.maxDepth(129));
        assertThat(written).contains("k0 {\n");
        assertThat(Riffle.parseOne(written, RiffleOptions.maxDepth(129))).isEqualTo(value);
        assertThatThrownBy(() -> Riffle.writeOne(value, RiffleOptions.maxDepth(128)))
                .isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> Riffle.parseOne(written, RiffleOptions.maxDepth(128)))
                .isInstanceOf(RiffleParseException.class);
    }

    @Test
    void wideDocumentsAreAccepted() {
        StringBuilder document = new StringBuilder();
        for (int i = 0; i < 20_000; i++) {
            document.append('k').append(i).append(" = ").append(i).append('\n');
        }
        assertThat(Riffle.parseOne(document.toString()).entries()).hasSize(20_000);
    }

    @Test
    void longLinesAreAccepted() {
        String text = "x".repeat(100_000);
        RiffleObject parsed = Riffle.parseOne("long = " + text + "\n");
        assertThat(parsed.get("long").asString()).isEqualTo(text);
        assertThat(Riffle.writeOne(parsed)).isEqualTo("long = " + text + "\n");
    }

    @Test
    void manyArrayElementsAreAccepted() {
        StringBuilder document = new StringBuilder("a [\n");
        for (int i = 0; i < 20_000; i++) {
            document.append("    = ").append(i).append('\n');
        }
        document.append("]\n");
        assertThat(Riffle.parseOne(document.toString()).get("a").asArray().size())
                .isEqualTo(20_000);
    }
}
