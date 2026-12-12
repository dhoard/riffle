package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.junit.jupiter.api.Assertions.assertTimeoutPreemptively;

import java.time.Duration;
import org.junit.jupiter.api.Test;

class PatternExpansionTest {
    @Test
    void nestedExactRepeatsOfAnEmptyExpressionCompileWithoutExpandingEveryCopy() {
        // The repeated expression emits no states, so the compiled matcher needs only 'x' and accept.
        assertTimeoutPreemptively(Duration.ofSeconds(2), () -> {
            IRegexp pattern = IRegexp.compile("(((a{0}){1000}){1000}){1000}x");
            assertThat(pattern.matches("x")).isTrue();
            assertThat(pattern.matches("ax")).isFalse();
        });
    }
}
