package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.io.StringReader;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/** Every operation defaults to the portable nesting limit of 256; options can only lower it. */
class DefaultDepthPolicyTest {
    @TempDir
    Path directory;

    private static final int LIMIT = RiffleOptions.MAX_DEPTH;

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

    /** Text for {@code tree(depth)} built by hand, so it can exceed what the writer emits. */
    private static String text(int depth) {
        return "value {\n" + "next {\n".repeat(depth - 1) + "next = leaf\n" + "}\n".repeat(depth);
    }

    @Test
    void theDefaultIsThePortableLimit() {
        assertThat(LIMIT).isEqualTo(256);
        assertThat(RiffleOptions.DEFAULT.maxDepth()).isEqualTo(LIMIT);
        assertThatThrownBy(() -> RiffleOptions.maxDepth(LIMIT + 1)).isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void parsingEnforcesTheDefaultForEverySourceWithOrWithoutASchema() throws Exception {
        RiffleObject boundary = tree(LIMIT);
        String accepted = text(LIMIT);
        String rejected = text(LIMIT + 1);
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
            assertThat(error.location().line()).isEqualTo(LIMIT + 1);
            assertThat(error.reason()).contains("256");
        });
        assertThatThrownBy(() -> Riffle.parseOne(rejected, OPEN)).isInstanceOf(RiffleParseException.class);
        assertThatThrownBy(() -> Riffle.parseOne(new StringReader(rejected), OPEN))
                .isInstanceOf(RiffleParseException.class);
        assertThatThrownBy(() -> Riffle.parseOne(file, OPEN)).isInstanceOf(RiffleParseException.class);
        assertThatThrownBy(() -> Riffle.parseOne(accepted, RiffleOptions.maxDepth(LIMIT - 1)))
                .isInstanceOf(RiffleParseException.class);
    }

    @Test
    void writingEnforcesTheDefaultBeforeTouchingTheDestination() throws Exception {
        Path file = directory.resolve("output.riffle");
        RiffleObject boundary = tree(LIMIT);
        String written = Riffle.writeOne(boundary);
        Riffle.writeOne(file, boundary);
        assertThat(Files.readString(file)).isEqualTo(written);
        assertThat(Riffle.parseOne(written)).isEqualTo(boundary);
        assertThatThrownBy(() -> Riffle.writeOne(tree(LIMIT + 1))).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> Riffle.writeOne(file, tree(LIMIT + 1))).isInstanceOf(IllegalArgumentException.class);
        assertThat(Files.readString(file)).isEqualTo(written);
    }

    @Test
    void javaConversionEnforcesTheDefaultInBothDirectionsAndAllOverloads() {
        RiffleObject boundary = tree(LIMIT);
        Map<String, Object> nativeBoundary = RiffleJavaValues.toJava(boundary);
        assertThat(RiffleJavaValues.toJava((RiffleValue) boundary)).isEqualTo(nativeBoundary);
        assertThat(RiffleJavaValues.fromJava(nativeBoundary)).isEqualTo(boundary);
        assertThat(RiffleJavaValues.fromJava((Object) nativeBoundary)).isEqualTo(boundary);

        RiffleObject deeper = tree(LIMIT + 1);
        Map<String, Object> nativeDeeper = Map.of("value", Map.of("next", nativeBoundary.get("value")));
        assertThatThrownBy(() -> RiffleJavaValues.toJava(deeper)).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> RiffleJavaValues.toJava((RiffleValue) deeper))
                .isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> RiffleJavaValues.fromJava(nativeDeeper)).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> RiffleJavaValues.fromJava((Object) nativeDeeper))
                .isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void validationAndDefaultsEnforceTheLimitOnExistingAndInsertedValues() {
        assertThat(OPEN.validate(tree(LIMIT))).isEmpty();
        assertThat(OPEN.applyDefaults(tree(LIMIT))).isEqualTo(tree(LIMIT));
        assertThatThrownBy(() -> OPEN.validate(tree(LIMIT + 1))).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> OPEN.applyDefaults(tree(LIMIT + 1))).isInstanceOf(IllegalArgumentException.class);

        RiffleSchema defaults = RiffleSchema.parse(schemaText(101));
        assertThat(defaults.applyDefaults(Riffle.parseOne("")).get("value"))
                .isEqualTo(tree(101).get("value"));
        assertThatThrownBy(() -> defaults.applyDefaults(Riffle.parseOne(""), RiffleOptions.maxDepth(100)))
                .isInstanceOf(IllegalArgumentException.class);
    }

    @Test
    void schemaLoadingEnforcesTheDefaultOnTheSchemaDocumentForEverySource() throws Exception {
        // The default sits three blocks deep (root, keys, value), so a default of depth n gives a
        // schema document of depth n + 3.
        String accepted = schemaText(LIMIT - 3);
        String rejected = schemaText(LIMIT - 2);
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
    }

    private static String schemaText(int defaultDepth) {
        String document = Riffle.writeOne(tree(defaultDepth));
        return "riffleSchema = 0.1.0\nroot {\ntype = map\nkeys {\nvalue {\ntype = any\noptional = true\n" + "default "
                + document.substring("value ".length()) + "}\n}\n}\n";
    }
}
