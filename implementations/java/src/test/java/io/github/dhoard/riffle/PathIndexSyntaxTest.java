package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class PathIndexSyntaxTest {
    @ParameterizedTest
    @ValueSource(strings = {"2147483648x", "999999999999.0", "999999999999 ", "2147483647x"})
    void aNonDecimalIndexIsInvalidEvenWhenItsPrefixIsTooLarge(String index) {
        assertThatThrownBy(() -> RifflePath.parse("/a[" + index + "]"))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.INVALID_PATH));
    }
}
