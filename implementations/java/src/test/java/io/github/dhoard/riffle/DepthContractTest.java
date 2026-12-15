package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.List;
import java.util.Map;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

/** Public operations share the nesting-counting rule of RiffleOptions. */
class DepthContractTest {
    private static final RiffleSchema OPEN = RiffleSchema.parse("""
            riffleSchema = 0.1.0
            root ={
                type = map
                otherKeys ={
                    type = any
                }
            }
            """);

    @ParameterizedTest
    @ValueSource(ints = {0, 1, 2})
    void theRootMapDoesNotCountTowardAnyOperationsCap(int depth) {
        RiffleValue nested = RiffleString.of("leaf");
        for (int level = 0; level < depth; level++) {
            nested = RiffleArray.of(List.of(nested));
        }
        RiffleObject document = RiffleObject.of(Map.of("value", nested));
        RiffleOptions options = RiffleOptions.maxDepth(depth);
        String text = Riffle.write(document, options);

        assertThat(Riffle.parse(text, options)).isEqualTo(document);
        assertThat(OPEN.validate(document, options)).isEmpty();
        assertThat(Riffle.parse(text, OPEN, options)).isEqualTo(document);
        assertThat(OPEN.applyDefaults(document, options)).isEqualTo(document);
        Map<String, Object> java = RiffleJavaValues.toJava(document, options);
        assertThat(RiffleJavaValues.fromJava(java, options)).isEqualTo(document);
    }

    @ParameterizedTest
    @ValueSource(strings = {"any", "array", "map"})
    void insertedDefaultsCannotBypassTheResultCap(String type) {
        String value = type.equals("map") ? " ={\nk ={\nk = leaf\n}\n}\n" : " =[\n=[\n= leaf\n]\n]\n";
        String children = switch (type) {
            case "array" -> "items ={\ntype = any\n}\n";
            case "map" -> "otherKeys ={\ntype = any\n}\n";
            default -> "";
        };
        RiffleSchema schema = RiffleSchema.parse("riffleSchema = 0.1.0\nroot ={\ntype = map\nkeys ={\n"
                + "value ={\ntype = " + type + "\n" + children + "optional = true\ndefault " + value + "}\n}\n}\n");
        RiffleObject document = Riffle.parse("");

        assertThatThrownBy(() -> schema.applyDefaults(document, RiffleOptions.maxDepth(1)))
                .isInstanceOf(IllegalArgumentException.class);
        assertThat(document.entries()).isEmpty();
        assertThat(schema.applyDefaults(document, RiffleOptions.maxDepth(2))).isEqualTo(schema.applyDefaults(document));
    }

    @ParameterizedTest
    @ValueSource(ints = {0, 1, 2})
    void emptyJavaCollectionsDoNotAddDepth(int depth) {
        Object nested = Map.of("map", Map.of(), "list", List.of());
        for (int level = 0; level < depth; level++) {
            nested = List.of(nested);
        }
        RiffleOptions options = RiffleOptions.maxDepth(depth);
        RiffleValue converted = RiffleJavaValues.fromJava(nested, options);

        assertThat(RiffleJavaValues.toJava(converted, options)).isEqualTo(nested);
    }
}
