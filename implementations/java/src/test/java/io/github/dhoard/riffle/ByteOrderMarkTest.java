package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.LinkedHashMap;
import java.util.Map;
import org.junit.jupiter.api.Test;

/**
 * U+FEFF is legal only as the document's leading byte-order mark. A literal U+FEFF elsewhere is
 * rejected at document level, and a value holding one cannot be written in Riffle 0.1.0.
 */
class ByteOrderMarkTest {

    private static final String BOM = "\uFEFF";

    private static RiffleObject object(String key, String text) {
        Map<String, RiffleValue> map = new LinkedHashMap<>();
        map.put(key, RiffleString.of(text));
        return RiffleObject.of(map);
    }

    @Test
    void aValueHoldingAByteOrderMarkCannotBeWritten() {
        for (String text : new String[] {"a" + BOM + "b", BOM + "abc", BOM}) {
            assertThatThrownBy(() -> Riffle.writeOne(object("k", text))).isInstanceOf(IllegalArgumentException.class);
        }
    }

    @Test
    void aByteOrderMarkInAKeyIsRejected() {
        assertThatThrownBy(() -> object("a" + BOM + "b", "v")).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> Riffle.parseOne("\"a\\uFEFFb\" = v\n"))
                .isInstanceOfSatisfying(
                        RiffleParseException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleError.INVALID_KEY));
        assertThatThrownBy(() -> Riffle.parseOne("a" + BOM + "b = v\n"))
                .isInstanceOfSatisfying(
                        RiffleParseException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleError.INVALID_CHARACTER));
    }

    @Test
    void aLeadingDocumentByteOrderMarkIsIgnoredButALaterOneIsRejected() {
        assertThat(Riffle.parseOne(BOM + "k = v\n")).isEqualTo(object("k", "v"));
        assertThatThrownBy(() -> Riffle.parseOne("k = a" + BOM + "b\n"))
                .isInstanceOfSatisfying(
                        RiffleParseException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleError.INVALID_CHARACTER));
    }
}
