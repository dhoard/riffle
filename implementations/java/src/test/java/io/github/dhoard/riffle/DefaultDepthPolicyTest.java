package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.io.StringReader;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Java's default cap is 100; explicit options can increase or remove it. */
class DefaultDepthPolicyTest {
    @TempDir
    Path directory;

    private static final RiffleSchema OPEN = RiffleSchema.parse("""
            riffleSchema = 0.1.0
            root {
                type = map
                otherKeys {
                    type = any
                }
            }
            """);

    private static RiffleObject tree(int depth) {
        RiffleValue value = RiffleString.of("leaf");
        for (int level = 0; level < depth; level++) {
            value = RiffleObject.of(Map.of("next", value));
        }
        return RiffleObject.of(Map.of("value", value));
    }

    @Test
    void parsingEnforcesTheDefaultForEverySourceWithOrWithoutASchema() throws Exception {
        RiffleObject boundary = tree(100);
        String accepted = Riffle.writeOne(boundary, RiffleOptions.UNBOUNDED);
        String rejected = Riffle.writeOne(tree(101), RiffleOptions.UNBOUNDED);
        Path file = directory.resolve("input.riffle");
        Files.writeString(file, accepted);
        assertThat(Riffle.parseOne(accepted)).isEqualTo(boundary);
        assertThat(Riffle.parseOne(new StringReader(accepted))).isEqualTo(boundary);
        assertThat(Riffle.parseOne(file)).isEqualTo(boundary);
        assertThat(Riffle.parseOne(accepted, OPEN)).isEqualTo(boundary);
        assertThat(Riffle.parseOne(new StringReader(accepted), OPEN)).isEqualTo(boundary);
        assertThat(Riffle.parseOne(file, OPEN)).isEqualTo(boundary);

        Files.writeString(file, rejected);
        assertThatThrownBy(() -> Riffle.parseOne(rejected)).isInstanceOf(RiffleParseException.class);
        assertThatThrownBy(() -> Riffle.parseOne(new StringReader(rejected))).isInstanceOf(RiffleParseException.class);
        assertThatThrownBy(() -> Riffle.parseOne(file)).isInstanceOfSatisfying(RiffleParseException.class, error -> {
            assertThat(error.category()).isEqualTo(RiffleError.RESOURCE_LIMIT_EXCEEDED);
            assertThat(error.reason()).contains("100");
        });
        assertThatThrownBy(() -> Riffle.parseOne(rejected, OPEN)).isInstanceOf(RiffleParseException.class);
        assertThatThrownBy(() -> Riffle.parseOne(new StringReader(rejected), OPEN))
                .isInstanceOf(RiffleParseException.class);
        assertThatThrownBy(() -> Riffle.parseOne(file, OPEN)).isInstanceOf(RiffleParseException.class);
        assertThat(Riffle.parseOne(rejected, RiffleOptions.UNBOUNDED)).isEqualTo(tree(101));
        assertThat(Riffle.parseOne(file, OPEN, RiffleOptions.maxDepth(101))).isEqualTo(tree(101));
    }

    @Test
    void writingEnforcesTheDefaultBeforeTouchingTheDestination() throws Exception {
        Path file = directory.resolve("output.riffle");
        RiffleObject boundary = tree(100);
        String text = Riffle.writeOne(boundary);
        Riffle.writeOne(file, boundary);
        assertThat(Files.readString(file)).isEqualTo(text);
        assertThatThrownBy(() -> Riffle.writeOne(tree(101))).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> Riffle.writeOne(file, tree(101))).isInstanceOf(IllegalArgumentException.class);
        assertThat(Files.readString(file)).isEqualTo(text);
        Riffle.writeOne(file, tree(101), RiffleOptions.UNBOUNDED);
        assertThat(Riffle.parseOne(file, RiffleOptions.UNBOUNDED)).isEqualTo(tree(101));
    }

    @Test
    void javaConversionEnforcesTheDefaultInBothDirectionsAndAllOverloads() {
        RiffleObject boundary = tree(100);
        Map<String, Object> nativeBoundary = RiffleJavaValues.toJava(boundary);
        assertThat(RiffleJavaValues.toJava((RiffleValue) boundary)).isEqualTo(nativeBoundary);
        assertThat(RiffleJavaValues.fromJava(nativeBoundary)).isEqualTo(boundary);
        assertThat(RiffleJavaValues.fromJava((Object) nativeBoundary)).isEqualTo(boundary);

        RiffleObject deeper = tree(101);
        Map<String, Object> nativeDeeper = RiffleJavaValues.toJava(deeper, RiffleOptions.UNBOUNDED);
        assertThatThrownBy(() -> RiffleJavaValues.toJava(deeper)).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> RiffleJavaValues.toJava((RiffleValue) deeper))
                .isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> RiffleJavaValues.fromJava(nativeDeeper)).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> RiffleJavaValues.fromJava((Object) nativeDeeper))
                .isInstanceOf(IllegalArgumentException.class);
        assertThat(RiffleJavaValues.fromJava(nativeDeeper, RiffleOptions.UNBOUNDED))
                .isEqualTo(deeper);
    }

    @Test
    void validationAndDefaultsEnforceTheDefaultOnExistingAndInsertedValues() {
        assertThat(OPEN.validate(tree(100))).isEmpty();
        assertThat(OPEN.applyDefaults(tree(100))).isEqualTo(tree(100));
        assertThatThrownBy(() -> OPEN.validate(tree(101))).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> OPEN.applyDefaults(tree(101))).isInstanceOf(IllegalArgumentException.class);
        assertThat(OPEN.validate(tree(101), RiffleOptions.UNBOUNDED)).isEmpty();
        assertThat(OPEN.applyDefaults(tree(101), RiffleOptions.UNBOUNDED)).isEqualTo(tree(101));

        RiffleSchema defaults = RiffleSchema.parse(schemaText(101), RiffleOptions.UNBOUNDED);
        assertThatThrownBy(() -> defaults.applyDefaults(Riffle.parseOne("")))
                .isInstanceOf(IllegalArgumentException.class);
        assertThat(defaults.applyDefaults(Riffle.parseOne(""), RiffleOptions.UNBOUNDED)
                        .get("value"))
                .isEqualTo(tree(101).get("value"));
    }

    @Test
    void schemaLoadingEnforcesTheDefaultOnTheSchemaDocumentForEverySource() throws Exception {
        String accepted = schemaText(97);
        String rejected = schemaText(98);
        Path file = directory.resolve("schema.riffle");
        Files.writeString(file, accepted);
        assertThat(RiffleSchema.parse(accepted)).isNotNull();
        assertThat(RiffleSchema.parse(new StringReader(accepted))).isNotNull();
        assertThat(RiffleSchema.parse(file)).isNotNull();
        Files.writeString(file, rejected);
        assertThatThrownBy(() -> RiffleSchema.parse(rejected)).isInstanceOf(RiffleParseException.class);
        assertThatThrownBy(() -> RiffleSchema.parse(new StringReader(rejected)))
                .isInstanceOf(RiffleParseException.class);
        assertThatThrownBy(() -> RiffleSchema.parse(file)).isInstanceOf(RiffleParseException.class);
        assertThat(RiffleSchema.parse(rejected, RiffleOptions.UNBOUNDED)).isNotNull();
        assertThat(RiffleSchema.parse(file, RiffleOptions.maxDepth(101))).isNotNull();
    }

    private static String schemaText(int defaultDepth) {
        String document = Riffle.writeOne(tree(defaultDepth), RiffleOptions.UNBOUNDED);
        return "riffleSchema = 0.1.0\nroot {\ntype = map\nkeys {\nvalue {\ntype = any\noptional = true\n" + "default "
                + document.substring("value ".length()) + "}\n}\n}\n";
    }
}
