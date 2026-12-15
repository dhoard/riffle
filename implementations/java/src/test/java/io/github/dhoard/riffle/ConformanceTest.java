package io.github.dhoard.riffle;

import static io.github.dhoard.riffle.Json.array;
import static io.github.dhoard.riffle.Json.object;
import static io.github.dhoard.riffle.Json.string;
import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.math.BigDecimal;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.EnumSet;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import org.junit.jupiter.api.DynamicTest;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestFactory;

/**
 * Runs every manifest case of {@code conformance/manifest.json} against the Java parser, canonical
 * writer, path parser, and value interpretations.
 *
 * <p>The manifest is a strict contract: an unknown field, expectation, kind, or interpretation fails
 * the run, so the manifest cannot drift into a dialect that only this runner understands.</p>
 */
class ConformanceTest {
    private static final Path ROOT = RepositoryRoot.resolve("conformance");

    private static final Set<String> MANIFEST_FIELDS =
            Set.of("schemaVersion", "description", "defaultEncoding", "defaultLineEndings", "cases");

    private static final Map<String, Set<String>> REQUIRED = Map.of(
            "valid", Set.of("id", "expectation", "input", "expectedCanonical", "semantics"),
            "invalid", Set.of("id", "expectation", "input", "errorCategory", "errorLine"),
            "write", Set.of("id", "expectation", "tree", "expectedCanonical"),
            "write-invalid", Set.of("id", "expectation", "tree"),
            "path-valid", Set.of("id", "expectation", "path", "segments"),
            "path-invalid", Set.of("id", "expectation", "path", "error"));

    private static final Map<String, Set<String>> OPTIONAL = Map.of(
            "valid", Set.of("accessors", "options", "encoding"),
            "invalid", Set.of("options", "encoding"),
            "write", Set.of("options"),
            "write-invalid", Set.of("options"),
            "path-valid", Set.of(),
            "path-invalid", Set.of());

    private static final Set<String> ENCODINGS = Set.of("UTF-8 with BOM", "invalid UTF-8");

    @TestFactory
    Stream<DynamicTest> manifestCases() throws Exception {
        List<Object> cases = cases();
        return cases.stream().map(candidate -> {
            Map<String, Object> testCase = object(candidate);
            return DynamicTest.dynamicTest(string(testCase.get("id")), () -> run(testCase));
        });
    }

    /** Every parse error category of language-spec §10 is exercised by at least one invalid case. */
    @Test
    void everyParseErrorCategoryHasACase() throws Exception {
        Set<RiffleError> covered = EnumSet.noneOf(RiffleError.class);
        for (Object candidate : cases()) {
            Map<String, Object> testCase = object(candidate);
            if (string(testCase.get("expectation")).equals("invalid")) {
                covered.add(RiffleError.valueOf(string(testCase.get("errorCategory"))));
            }
        }
        assertThat(EnumSet.complementOf(EnumSet.copyOf(covered)))
                .as("parse error categories with no conformance case")
                .isEmpty();
    }

    /** Manifest identifiers are unique, so a case can be cited by its identifier. */
    @Test
    void caseIdentifiersAreUnique() throws Exception {
        List<String> ids = cases().stream()
                .map(candidate -> string(object(candidate).get("id")))
                .collect(Collectors.toList());
        assertThat(ids).doesNotHaveDuplicates();
    }

    private static List<Object> cases() throws Exception {
        Map<String, Object> manifest = object(Json.parse(read("manifest.json")));
        assertThat(manifest.keySet()).as("manifest fields").isSubsetOf(MANIFEST_FIELDS);
        assertThat(((BigDecimal) manifest.get("schemaVersion")).intValue())
                .as("manifest schemaVersion")
                .isEqualTo(1);
        List<Object> cases = array(manifest.get("cases"));
        assertThat(cases).as("manifest cases").isNotEmpty();
        return cases;
    }

    private static void run(Map<String, Object> testCase) throws Exception {
        String expectation = string(testCase.get("expectation"));
        assertThat(REQUIRED).as("expectation of %s", testCase.get("id")).containsKey(expectation);
        assertThat(testCase.keySet()).as("fields of %s", testCase.get("id")).containsAll(REQUIRED.get(expectation));
        Set<String> allowed = new HashSet<>(REQUIRED.get(expectation));
        allowed.addAll(OPTIONAL.get(expectation));
        assertThat(testCase.keySet()).as("fields of %s", testCase.get("id")).isSubsetOf(allowed);
        if (testCase.containsKey("encoding")) {
            assertThat(ENCODINGS).as("encoding of %s", testCase.get("id")).contains(string(testCase.get("encoding")));
        }
        switch (expectation) {
            case "valid" -> runValid(testCase);
            case "invalid" -> runInvalid(testCase);
            case "write" -> runWrite(testCase);
            case "write-invalid" -> runWriteInvalid(testCase);
            case "path-valid" -> runPathValid(testCase);
            case "path-invalid" -> runPathInvalid(testCase);
            default -> throw new AssertionError("unknown expectation: " + expectation);
        }
    }

    private static void runValid(Map<String, Object> testCase) throws Exception {
        Path input = inputPath(testCase);
        RiffleOptions options = options(testCase);
        RiffleObject parsed = Riffle.parse(input, options);
        byte[] expected = Files.readAllBytes(ROOT.resolve(path(testCase.get("expectedCanonical"))));
        byte[] actual = Riffle.write(parsed, options).getBytes(StandardCharsets.UTF_8);

        assertThat(actual).as("canonical bytes for %s", testCase.get("id")).isEqualTo(expected);

        RiffleObject reparsed = Riffle.parse(new String(actual, StandardCharsets.UTF_8), options);
        assertThat(reparsed)
                .as("semantic round trip for %s", testCase.get("id"))
                .isEqualTo(parsed);
        assertThat(Riffle.write(reparsed, options).getBytes(StandardCharsets.UTF_8))
                .as("canonical idempotence for %s", testCase.get("id"))
                .isEqualTo(expected);

        for (Object candidate : array(testCase.get("semantics"))) {
            checkSemantics(parsed, object(candidate));
        }
        if (testCase.containsKey("accessors")) {
            for (Object candidate : array(testCase.get("accessors"))) {
                checkAccessor(parsed, object(candidate));
            }
        }
    }

    private static void runInvalid(Map<String, Object> testCase) {
        Path input = inputPath(testCase);
        RiffleOptions options = options(testCase);
        String expectedCategory = string(testCase.get("errorCategory"));
        int expectedLine = ((BigDecimal) testCase.get("errorLine")).intValueExact();
        assertThatThrownBy(() -> Riffle.parse(input, options))
                .as("rejection of %s", testCase.get("id"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category().name())
                            .as("category of %s", testCase.get("id"))
                            .isEqualTo(expectedCategory);
                    assertThat(e.location().line())
                            .as("line of %s", testCase.get("id"))
                            .isEqualTo(expectedLine);
                });
    }

    private static void runWrite(Map<String, Object> testCase) throws Exception {
        RiffleOptions options = options(testCase);
        RiffleValue tree = tree(testCase.get("tree"));
        assertThat(tree).as("root of %s", testCase.get("id")).isInstanceOf(RiffleObject.class);
        byte[] expected = Files.readAllBytes(ROOT.resolve(path(testCase.get("expectedCanonical"))));
        String written = Riffle.write((RiffleObject) tree, options);
        assertThat(written.getBytes(StandardCharsets.UTF_8))
                .as("canonical bytes for %s", testCase.get("id"))
                .isEqualTo(expected);
        assertThat(Riffle.parse(written, options))
                .as("semantic round trip for %s", testCase.get("id"))
                .isEqualTo(tree);
    }

    private static void runWriteInvalid(Map<String, Object> testCase) {
        RiffleOptions options = options(testCase);
        assertThatThrownBy(() -> {
                    RiffleValue tree = tree(testCase.get("tree"));
                    assertThat(tree).isInstanceOf(RiffleContainer.class);
                    Riffle.write((RiffleContainer) tree, options);
                })
                .as("refusal of %s", testCase.get("id"))
                .isInstanceOf(IllegalArgumentException.class);
    }

    private static void runPathValid(Map<String, Object> testCase) {
        String text = string(testCase.get("path"));
        RifflePath path = RifflePath.parse(text);
        List<RifflePath.Segment> expected = new ArrayList<>();
        for (Object candidate : array(testCase.get("segments"))) {
            Map<String, Object> segment = object(candidate);
            assertThat(segment).as("segment of %s", testCase.get("id")).hasSize(1);
            if (segment.containsKey("key")) {
                expected.add(new RifflePath.Key(string(segment.get("key"))));
            } else if (segment.containsKey("index")) {
                expected.add(new RifflePath.Index(Integer.parseInt(string(segment.get("index")))));
            } else {
                throw new AssertionError("unknown segment: " + segment);
            }
        }
        assertThat(path.segments()).as("segments of %s", testCase.get("id")).isEqualTo(expected);
        assertThat(path.toString()).as("rendering of %s", testCase.get("id")).isEqualTo(text);
    }

    private static void runPathInvalid(Map<String, Object> testCase) {
        String text = string(testCase.get("path"));
        String expected = string(testCase.get("error"));
        assertThatThrownBy(() -> RifflePath.parse(text))
                .as("rejection of %s", testCase.get("id"))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category().name()).isEqualTo(expected));
    }

    /** Builds a value tree from the manifest's tree notation: a string, {"map": [[k, v]...]}, or {"array": [...]}. */
    private static RiffleValue tree(Object node) {
        if (node instanceof String text) {
            return RiffleString.of(text);
        }
        Map<String, Object> container = object(node);
        assertThat(container).as("tree node").hasSize(1);
        if (container.containsKey("null")) {
            assertThat(container.get("null")).as("null tree node").isEqualTo(Boolean.TRUE);
            return RiffleNull.of();
        }
        if (container.containsKey("map")) {
            Map<String, RiffleValue> entries = new LinkedHashMap<>();
            for (Object candidate : array(container.get("map"))) {
                List<Object> pair = array(candidate);
                assertThat(pair).as("map entry").hasSize(2);
                String key = string(pair.get(0));
                assertThat(entries).as("tree keys").doesNotContainKey(key);
                entries.put(key, tree(pair.get(1)));
            }
            return RiffleObject.of(entries);
        }
        if (container.containsKey("array")) {
            List<RiffleValue> values = new ArrayList<>();
            for (Object candidate : array(container.get("array"))) {
                values.add(tree(candidate));
            }
            return RiffleArray.of(values);
        }
        throw new AssertionError("unknown tree node: " + container.keySet());
    }

    /** Reads the optional host options of a case; without them there is no nesting limit (spec §12). */
    private static RiffleOptions options(Map<String, Object> testCase) {
        if (!testCase.containsKey("options")) {
            return RiffleOptions.UNBOUNDED;
        }
        Map<String, Object> options = object(testCase.get("options"));
        assertThat(options.keySet()).as("options of %s", testCase.get("id")).isEqualTo(Set.of("maxDepth"));
        return RiffleOptions.maxDepth(((BigDecimal) options.get("maxDepth")).intValueExact());
    }

    private static void checkSemantics(RiffleObject root, Map<String, Object> assertion) {
        String path = string(assertion.get("path"));
        String kind = string(assertion.get("kind"));
        assertThat(assertion.keySet())
                .as("semantic assertion fields at %s", path)
                .isSubsetOf(kind.equals("string") ? Set.of("path", "kind", "value") : Set.of("path", "kind"));
        assertCanonicalPath(path);
        Optional<RiffleValue> found = find(root, path);

        if (kind.equals("missing")) {
            assertThat(found).as(path).isEmpty();
            return;
        }
        RiffleValue value = found.orElseThrow(() -> new AssertionError("missing path " + path));
        switch (kind) {
            case "string" -> {
                assertThat(value.isString()).as(path).isTrue();
                assertThat(value.asString()).as(path).isEqualTo(string(assertion.get("value")));
            }
            case "null" -> assertThat(value.isNull()).as(path).isTrue();
            case "map" -> assertThat(value.isObject()).as(path).isTrue();
            case "array" -> assertThat(value.isArray()).as(path).isTrue();
            default -> throw new AssertionError("unknown semantic kind: " + kind);
        }
    }

    /** Reads a path as the requested interpretation and checks the value or the error category. */
    private static void checkAccessor(RiffleObject root, Map<String, Object> assertion) {
        String path = string(assertion.get("path"));
        String as = string(assertion.get("as"));
        assertThat(assertion.keySet())
                .as("accessor assertion fields at %s", path)
                .isSubsetOf(Set.of("path", "as", "value", "error"));
        assertThat(assertion.containsKey("value") && assertion.containsKey("error"))
                .as("accessor at %s has both value and error", path)
                .isFalse();
        assertCanonicalPath(path);
        String description = path + " as " + as;
        if (assertion.containsKey("error")) {
            String expected = string(assertion.get("error"));
            assertThatThrownBy(() -> read(root, path, as))
                    .as(description)
                    .isInstanceOfSatisfying(
                            RiffleAccessException.class,
                            e -> assertThat(e.category().name()).isEqualTo(expected));
            return;
        }
        String actual = read(root, path, as);
        if (assertion.containsKey("value")) {
            assertThat(actual).as(description).isEqualTo(string(assertion.get("value")));
        }
    }

    /** Checks that a manifest path is written in the canonical form of language-spec §10.1. */
    private static void assertCanonicalPath(String path) {
        assertThat(parsePath(path).toString())
                .as("manifest path %s uses the path syntax of language-spec §10.1", path)
                .isEqualTo(path);
    }

    /** Returns the interpreted value in the manifest's text form; collections return their kind. */
    private static String read(RiffleObject root, String path, String as) {
        RiffleValue value = new RiffleAccessor(root).get(path);
        return switch (as) {
            case "string" -> value.asString();
            case "integer32" -> Integer.toString(value.asInt());
            case "integer64" -> Long.toString(value.asLong());
            case "decimal" -> {
                BigDecimal decimal = value.asDecimal();
                yield decimal.unscaledValue() + "E" + -(long) decimal.scale();
            }
            case "boolean" -> Boolean.toString(value.asBoolean());
            case "map" -> value.asObject().getClass().getSimpleName();
            case "array" -> value.asArray().getClass().getSimpleName();
            case "null" -> {
                value.asNull();
                yield "null";
            }
            default -> throw new AssertionError("unknown interpretation: " + as);
        };
    }

    /** Resolves a path of language-spec §10.1 against a parsed value tree. */
    private static Optional<RiffleValue> find(RiffleObject root, String path) {
        return new RiffleAccessor(root).find(path);
    }

    /** Parses the normative absolute path syntax of language-spec §10.1. */
    static RifflePath parsePath(String path) {
        return RifflePath.parse(path);
    }

    private static Path inputPath(Map<String, Object> testCase) {
        return ROOT.resolve(path(testCase.get("input")));
    }

    private static Path path(Object value) {
        Path result = Path.of("");
        for (String part : string(value).split("/")) {
            result = result.resolve(part);
        }
        return result;
    }

    private static String read(String file) throws Exception {
        return Files.readString(ROOT.resolve(file), StandardCharsets.UTF_8);
    }
}
