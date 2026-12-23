package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import org.junit.jupiter.api.Test;

/** Tests the public resource-options value and its portable nesting limit. */
class RiffleOptionsTest {

    @Test
    void theDefaultIsThePortableLimit() {
        assertThat(RiffleOptions.MAX_DEPTH).isEqualTo(256);
        assertThat(RiffleOptions.DEFAULT.maxDepth()).isEqualTo(256);
        assertThat(RiffleOptions.maxDepth(256)).isSameAs(RiffleOptions.DEFAULT);
    }

    @Test
    void aConfiguredLimitHasValueSemantics() {
        RiffleOptions first = RiffleOptions.maxDepth(128);
        RiffleOptions second = RiffleOptions.maxDepth(128);

        assertThat(first.maxDepth()).isEqualTo(128);
        assertThat(first).isEqualTo(second).hasSameHashCodeAs(second);
        assertThat(first.exceeds(128)).isFalse();
        assertThat(first.exceeds(129)).isTrue();
        assertThat(first.toString()).contains("128");
        assertThat(RiffleOptions.maxDepth(0).maxDepth()).isZero();
    }

    @Test
    void aLimitOutsideZeroTo256IsRejected() {
        for (int bad : new int[] {-1, 257, Integer.MAX_VALUE}) {
            assertThatThrownBy(() -> RiffleOptions.maxDepth(bad))
                    .isInstanceOf(IllegalArgumentException.class)
                    .hasMessageContaining("256");
        }
    }
}
