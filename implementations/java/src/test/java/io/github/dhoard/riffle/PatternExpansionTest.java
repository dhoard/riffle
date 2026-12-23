package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.junit.jupiter.api.Assertions.assertTimeoutPreemptively;

import java.time.Duration;
import org.junit.jupiter.api.Test;

class PatternExpansionTest {
    @Test
    void nestedExactRepeatsOfAnEmptyExpressionCompileWithoutExpandingEveryCopy() {
        // ((a{0}){1000}){99}x has pattern size 99 * 1001 + 1 + 1 = 99102, within the portable limit;
        // the repeated expression emits no states, so the compiled matcher needs only 'x' and accept.
        assertTimeoutPreemptively(Duration.ofSeconds(2), () -> {
            IRegexp pattern = IRegexp.compile("((a{0}){1000}){99}x");
            assertThat(pattern.matches("x")).isTrue();
            assertThat(pattern.matches("ax")).isFalse();
        });
    }

    @Test
    void thePatternSizeCountsRepeatsOfAnEmptyExpressionLikeEveryOtherImplementation() {
        // Schema specification §14 measures the pattern, not this compiler's output, so a pattern whose
        // size exceeds 100,000 is rejected even though its matcher would be tiny.
        assertThatThrownBy(() -> IRegexp.compile("(((a{0}){1000}){1000}){1000}x"))
                .isInstanceOf(IllegalArgumentException.class)
                .hasMessageContaining("size");
    }
}
