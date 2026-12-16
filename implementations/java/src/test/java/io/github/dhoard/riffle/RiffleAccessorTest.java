package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.math.BigDecimal;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.stream.IntStream;
import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;
import org.junit.jupiter.params.provider.ValueSource;

/** Reading parsed and constructed values through {@link RiffleAccessor}. */
class RiffleAccessorTest {

    private static final String DOCUMENT = """
            servers [
                {
                    host = server1.local
                    port = 8080
                }
                {
                    host = server2.local
                    port = 9090
                }
            ]
            matrix [
                [
                    = 10
                    = 20
                ]
            ]
            settings {
                0 = numeric-key
            }
            schema.version = 1
            a..b = double-dot
            emptyMap {
            }
            emptyArray [
            ]
            scalar = text
            flag = true
            amount = 1.25
            big = 2147483648
            badInt = 12.0
            secret = s3cr3t
            """;

    private static RiffleObject document() {
        return Riffle.parseOne(DOCUMENT);
    }

    private static RiffleAccessor accessor() {
        return new RiffleAccessor(document());
    }

    private static void assertCategory(RiffleAccessError category, Runnable read) {
        assertThatThrownBy(read::run)
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(category));
    }

    @Test
    void rootIsTheSuppliedInstance() {
        RiffleObject root = document();
        RiffleAccessor accessor = new RiffleAccessor(root);

        assertThat(accessor.get("/")).isSameAs(root);
        assertThat(accessor.get(RifflePath.root())).isSameAs(root);
        assertThat(accessor.getObject("/")).isSameAs(root);
        assertThat(accessor.find("/").orElseThrow()).isSameAs(root);
        assertThat(accessor.exists("/")).isTrue();
        assertThat(accessor.exists(RifflePath.root())).isTrue();
    }

    static Stream<Arguments> readablePaths() {
        return Stream.of(
                Arguments.of("/servers[0]/host", "server1.local"),
                Arguments.of("/servers[1]/host", "server2.local"),
                Arguments.of("/servers[0]/port", "8080"),
                Arguments.of("/servers[1]/port", "9090"),
                Arguments.of("/matrix[0][0]", "10"),
                Arguments.of("/matrix[0][1]", "20"),
                Arguments.of("/settings/0", "numeric-key"),
                Arguments.of("/schema.version", "1"),
                Arguments.of("/a..b", "double-dot"),
                Arguments.of("/scalar", "text"),
                Arguments.of("/secret", "s3cr3t"));
    }

    @ParameterizedTest
    @MethodSource("readablePaths")
    void readsTheStringAtAPath(String path, String expected) {
        assertThat(accessor().getString(path)).isEqualTo(expected);
        assertThat(accessor().get(path).asString()).isEqualTo(expected);
    }

    @Test
    void readsCollectionsAndEmptyCollections() {
        RiffleObject root = document();
        RiffleAccessor accessor = new RiffleAccessor(root);

        assertThat(accessor.getArray("/servers").size()).isEqualTo(2);
        assertThat(accessor.getObject("/servers[0]").getString("host")).isEqualTo("server1.local");
        assertThat(accessor.getArray("/matrix[0]").size()).isEqualTo(2);
        assertThat(accessor.getObject("/settings").getString("0")).isEqualTo("numeric-key");
        assertThat(accessor.getObject("/emptyMap").entries()).isEmpty();
        assertThat(accessor.getArray("/emptyArray").values()).isEmpty();
        assertThat(accessor.getObject("/servers[1]"))
                .isSameAs(root.getArray("servers").getObject(1));
    }

    @Test
    void readsTheTypedConversions() {
        RiffleAccessor accessor = accessor();

        assertThat(accessor.getInt("/servers[0]/port")).isEqualTo(8080);
        assertThat(accessor.getLong("/servers[1]/port")).isEqualTo(9090L);
        assertThat(accessor.getDecimal("/amount")).isEqualByComparingTo(new BigDecimal("1.25"));
        assertThat(accessor.getBoolean("/flag")).isTrue();
        assertThat(accessor.getString("/badInt")).isEqualTo("12.0");
        assertThat(accessor.getObject("/servers[0]")).isInstanceOf(RiffleObject.class);
        assertThat(accessor.getArray("/matrix[0]")).isInstanceOf(RiffleArray.class);
    }

    @Test
    void distinguishesMapKeysFromArrayIndexes() {
        RiffleAccessor accessor = accessor();

        assertThat(accessor.getString("/settings/0")).isEqualTo("numeric-key");
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getString("/settings[0]"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getString("/servers/0"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getString("/servers/0/host"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getObject("/settings/0"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getArray("/settings"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getObject("/matrix"));
    }

    @Test
    void reportsMissingMembersAtEveryPosition() {
        RiffleAccessor accessor = accessor();

        assertCategory(RiffleAccessError.MISSING, () -> accessor.get("/absent"));
        assertCategory(RiffleAccessError.MISSING, () -> accessor.get("/servers[0]/absent"));
        assertCategory(RiffleAccessError.MISSING, () -> accessor.get("/servers[2]"));
        assertCategory(RiffleAccessError.MISSING, () -> accessor.get("/absent/child"));
        assertCategory(RiffleAccessError.MISSING, () -> accessor.get("/servers[9]/host"));
        assertCategory(RiffleAccessError.MISSING, () -> accessor.get("/emptyArray[0]"));
        assertCategory(RiffleAccessError.MISSING, () -> accessor.get("/servers[2147483647]"));
        assertCategory(RiffleAccessError.MISSING, () -> accessor.get("/absent[0]"));
    }

    @Test
    void rejectsAMalformedSuffixEvenWhenAnEarlierSegmentIsMissing() {
        RiffleAccessor accessor = accessor();

        assertCategory(RiffleAccessError.INVALID_PATH, () -> accessor.get("/absent[]"));
        assertCategory(RiffleAccessError.INVALID_PATH, () -> accessor.get("/absent/"));
        assertCategory(RiffleAccessError.OUT_OF_RANGE, () -> accessor.get("/absent[2147483648]"));
        assertCategory(
                RiffleAccessError.OUT_OF_RANGE, () -> accessor.get("/absent[999999999999999999999999999999999999]"));
    }

    @Test
    void keysAreCaseSensitiveAndAreNotDecoded() {
        RiffleAccessor accessor = accessor();

        assertCategory(RiffleAccessError.MISSING, () -> accessor.get("/Servers[0]/host"));
        assertCategory(RiffleAccessError.MISSING, () -> accessor.get("/schema.Version"));
        assertCategory(RiffleAccessError.INVALID_PATH, () -> accessor.get("/servers%5B0%5D"));
        assertThat(accessor.getString("/schema.version")).isEqualTo("1");
    }

    @Test
    void reportsScalarTraversalAsAWrongKind() {
        RiffleAccessor accessor = accessor();

        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.get("/scalar/child"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.get("/scalar[0]"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.get("/servers[0]/host[0]"));
    }

    @Test
    void reportsACollectionsWrongKind() {
        RiffleAccessor accessor = accessor();

        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getString("/servers"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getString("/servers[0]"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getString("/emptyMap"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getString("/emptyArray"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getObject("/scalar"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.getArray("/scalar"));
    }

    @Test
    void reportsConversionErrors() {
        RiffleAccessor accessor = accessor();

        assertCategory(RiffleAccessError.INVALID_FORMAT, () -> accessor.getInt("/badInt"));
        assertCategory(RiffleAccessError.INVALID_FORMAT, () -> accessor.getBoolean("/scalar"));
        assertCategory(RiffleAccessError.OUT_OF_RANGE, () -> accessor.getInt("/big"));
        assertCategory(RiffleAccessError.INVALID_FORMAT, () -> accessor.getDecimal("/secret"));
    }

    @Test
    void findAndExistsSuppressOnlyMissingMembers() {
        RiffleAccessor accessor = accessor();

        assertThat(accessor.find("/servers[0]/host")).isPresent();
        assertThat(accessor.exists("/servers[0]/host")).isTrue();
        assertThat(accessor.find("/absent")).isEmpty();
        assertThat(accessor.find("/absent/child")).isEmpty();
        assertThat(accessor.find("/servers[9]")).isEmpty();
        assertThat(accessor.find("/servers[0]/absent")).isEmpty();
        assertThat(accessor.find("/servers[2147483647]")).isEmpty();
        assertThat(accessor.exists("/absent")).isFalse();
        assertThat(accessor.exists("/servers[9]")).isFalse();

        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.find("/servers/0"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.exists("/settings[0]"));
        assertCategory(RiffleAccessError.WRONG_KIND, () -> accessor.find("/servers[0]/host[0]"));
        assertCategory(RiffleAccessError.INVALID_PATH, () -> accessor.find("/absent[]"));
        assertCategory(RiffleAccessError.INVALID_PATH, () -> accessor.exists("servers[0]"));
        assertCategory(RiffleAccessError.OUT_OF_RANGE, () -> accessor.find("/servers[2147483648]"));
        assertCategory(RiffleAccessError.OUT_OF_RANGE, () -> accessor.exists("/absent[2147483648]"));
    }

    @Test
    void reportsTheDocumentPathOfASubtreeRoot() {
        RiffleObject root = document();
        RiffleObject subtree = root.getArray("servers").getObject(0);
        RiffleAccessor accessor = new RiffleAccessor(subtree);

        assertThat(accessor.getString("/host")).isEqualTo("server1.local");
        assertThat(accessor.getObject("/")).isSameAs(subtree);

        RiffleAccessException missing =
                (RiffleAccessException) org.assertj.core.api.Assertions.catchThrowable(() -> accessor.get("/absent"));
        assertThat(missing.category()).isEqualTo(RiffleAccessError.MISSING);
        assertThat(missing.path())
                .contains(RifflePath.root().key("servers").index(0).key("absent"));
        assertThat(missing.path().orElseThrow()).hasToString("/servers[0]/absent");
        assertThat(missing.location()).isPresent();
        assertThat(missing.location().orElseThrow().line()).isEqualTo(2);

        RiffleAccessException wrongKind =
                (RiffleAccessException) org.assertj.core.api.Assertions.catchThrowable(() -> accessor.get("/host[0]"));
        assertThat(wrongKind.category()).isEqualTo(RiffleAccessError.WRONG_KIND);
        assertThat(wrongKind.path())
                .contains(RifflePath.root().key("servers").index(0).key("host"));
        assertThat(wrongKind.location().orElseThrow().line()).isEqualTo(3);
    }

    @Test
    void reportsARelativePathForAConstructedTree() {
        LinkedHashMap<String, RiffleValue> nested = new LinkedHashMap<>();
        nested.put("b", RiffleString.of("x"));
        LinkedHashMap<String, RiffleValue> entries = new LinkedHashMap<>();
        entries.put("a", RiffleObject.of(nested));
        RiffleObject root = RiffleObject.of(entries);
        RiffleAccessor accessor = new RiffleAccessor(root);

        assertThat(accessor.getString("/a/b")).isEqualTo("x");
        assertThat(accessor.getString(RifflePath.root().key("a").key("b"))).isEqualTo("x");

        RiffleAccessException missing =
                (RiffleAccessException) org.assertj.core.api.Assertions.catchThrowable(() -> accessor.get("/a/c"));
        assertThat(missing.category()).isEqualTo(RiffleAccessError.MISSING);
        assertThat(missing.path()).contains(RifflePath.root().key("a").key("c"));
        assertThat(missing.location()).isEmpty();

        RiffleAccessException wrongKind =
                (RiffleAccessException) org.assertj.core.api.Assertions.catchThrowable(() -> accessor.get("/a/b[0]"));
        assertThat(wrongKind.category()).isEqualTo(RiffleAccessError.WRONG_KIND);
        assertThat(wrongKind.path()).contains(RifflePath.root().key("a").key("b"));
    }

    @Test
    void acceptsTheStringAndStructuredFormsOfOnePath() {
        RiffleAccessor accessor = accessor();
        RifflePath structured = RifflePath.root().key("servers").index(0).key("host");

        assertThat(accessor.getString(structured)).isEqualTo(accessor.getString("/servers[0]/host"));
        assertThat(accessor.getString(RifflePath.parse("/servers[0]/host"))).isEqualTo("server1.local");
        assertThat(accessor.getString(RifflePath.root().key("settings").key("0")))
                .isEqualTo("numeric-key");
        assertThat(accessor.get(RifflePath.root().key("schema.version")).asString())
                .isEqualTo("1");
    }

    @ParameterizedTest
    @ValueSource(strings = {"string", "int", "long", "decimal", "boolean", "object", "array"})
    void typedErrorsRetainTheRelativePathOfConstructedValues(String type) {
        RiffleValue value = type.equals("string") ? RiffleObject.of(Map.of()) : RiffleString.of("secret");
        RiffleAccessor accessor =
                new RiffleAccessor(RiffleObject.of(Map.of("nested", RiffleObject.of(Map.of("value", value)))));
        RifflePath path = RifflePath.root().key("nested").key("value");

        assertThatThrownBy(() -> {
                    switch (type) {
                        case "string" -> accessor.getString(path);
                        case "int" -> accessor.getInt(path);
                        case "long" -> accessor.getLong(path);
                        case "decimal" -> accessor.getDecimal(path);
                        case "boolean" -> accessor.getBoolean(path);
                        case "object" -> accessor.getObject(path);
                        default -> accessor.getArray(path);
                    }
                })
                .isInstanceOfSatisfying(RiffleAccessException.class, error -> {
                    assertThat(error.path()).contains(path);
                    assertThat(error.location()).isEmpty();
                    assertThat(error.getMessage()).doesNotContain("secret");
                });
    }

    static Stream<Arguments> nonAddressableStructuredPaths() {
        return Stream.of(
                Arguments.of(RifflePath.root().key("")),
                Arguments.of(RifflePath.root().key("display name")),
                Arguments.of(RifflePath.root().key("a/b")),
                Arguments.of(RifflePath.root().key("a[b]")),
                Arguments.of(RifflePath.root().index(0)),
                Arguments.of(RifflePath.root().key("a").index(-1)),
                Arguments.of(RifflePath.root().key("a").index(0).key("b").index(-2)));
    }

    @ParameterizedTest
    @MethodSource("nonAddressableStructuredPaths")
    void rejectsAStructuredPathThatTheTextGrammarCannotExpress(RifflePath path) {
        RiffleAccessor accessor = accessor();

        assertThatThrownBy(() -> accessor.get(path))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.INVALID_PATH));
        assertThatThrownBy(() -> accessor.find(path))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.INVALID_PATH));
        assertThatThrownBy(() -> accessor.exists(path))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.INVALID_PATH));
    }

    @Test
    void keepsDiagnosticOnlyKeysOutOfTheAddressGrammar() {
        RiffleObject root = document();

        assertThat(RifflePath.root().key("a/b")).hasToString("/\"a/b\"");
        assertThat(RifflePath.root().key("a[b]")).hasToString("/\"a[b]\"");
        assertThat(RifflePath.root().key("display name")).hasToString("/\"display name\"");
        assertCategory(RiffleAccessError.INVALID_PATH, () -> RifflePath.parse("/\"a/b\""));

        RiffleAccessException missing =
                (RiffleAccessException) org.assertj.core.api.Assertions.catchThrowable(() -> root.get("a/b"));
        assertThat(missing.category()).isEqualTo(RiffleAccessError.MISSING);
        assertThat(missing.path().orElseThrow()).hasToString("/\"a/b\"");
        assertThat(missing.getMessage()).contains("/\"a/b\": missing");

        assertThat(root.getString("schema.version")).isEqualTo("1");
        assertThat(root.getObject("settings").getString("0")).isEqualTo("numeric-key");
    }

    @ParameterizedTest
    @ValueSource(
            strings = {
                "",
                "servers",
                "/servers/",
                "//",
                "/servers//host",
                "/servers/[0]",
                "/[0]",
                "/servers[]",
                "/servers[-1]",
                "/servers[01]",
                "/servers[1.0]",
                "/servers[0]host",
                "/servers[0",
                "/servers%5B0%5D",
                "/servers/*",
                "/display name"
            })
    void rejectsMalformedTextBeforeTouchingTheDocument(String text) {
        RiffleAccessor accessor = accessor();

        assertCategory(RiffleAccessError.INVALID_PATH, () -> accessor.get(text));
        assertCategory(RiffleAccessError.INVALID_PATH, () -> accessor.find(text));
        assertCategory(RiffleAccessError.INVALID_PATH, () -> accessor.exists(text));
    }

    @Test
    void rejectsNullRootsAndPaths() {
        assertThatThrownBy(() -> new RiffleAccessor(null))
                .isInstanceOf(NullPointerException.class)
                .hasMessageContaining("root");

        RiffleAccessor accessor = accessor();
        assertThatThrownBy(() -> accessor.get((String) null)).isInstanceOf(NullPointerException.class);
        assertThatThrownBy(() -> accessor.get((RifflePath) null)).isInstanceOf(NullPointerException.class);
        assertThatThrownBy(() -> accessor.find((String) null)).isInstanceOf(NullPointerException.class);
        assertThatThrownBy(() -> accessor.exists((RifflePath) null)).isInstanceOf(NullPointerException.class);
        assertThatThrownBy(() -> accessor.getString((String) null)).isInstanceOf(NullPointerException.class);
    }

    @Test
    void neverDisclosesAScalarValue() {
        RiffleAccessor accessor = accessor();

        assertThatThrownBy(() -> accessor.getInt("/secret")).isInstanceOfSatisfying(RiffleAccessException.class, e -> {
            assertThat(e.category()).isEqualTo(RiffleAccessError.INVALID_FORMAT);
            assertThat(e.getMessage()).doesNotContain("s3cr3t");
        });
        assertThatThrownBy(() -> accessor.getString("/servers"))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.getMessage()).doesNotContain("server1.local"));
        assertThatThrownBy(() -> accessor.get("/absent"))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.getMessage()).doesNotContain("s3cr3t"));
    }

    @Test
    void doesNotMutateOrReplaceTheTree() {
        RiffleObject root = document();
        RiffleAccessor accessor = new RiffleAccessor(root);
        String before = Riffle.writeOne(root);
        int entries = root.entries().size();

        assertThat(accessor.getString("/servers[0]/host")).isEqualTo("server1.local");
        assertThat(accessor.get("/servers")).isSameAs(root.get("servers"));
        assertThat(accessor.getObject("/settings")).isSameAs(root.getObject("settings"));
        assertThat(root.entries()).hasSize(entries);
        assertThat(Riffle.writeOne(root)).isEqualTo(before);
    }

    @Test
    void resolvesADeepPathWithoutRecursion() {
        int depth = 10_000;
        RiffleValue value = RiffleString.of("leaf");
        for (int i = depth - 1; i >= 0; i--) {
            value = RiffleObject.of(Map.of("k" + i, value));
        }
        RiffleObject root = (RiffleObject) value;
        RifflePath path = RifflePath.root();
        StringBuilder text = new StringBuilder("/");
        for (int i = 0; i < depth; i++) {
            path = path.key("k" + i);
            if (i > 0) {
                text.append('/');
            }
            text.append('k').append(i);
        }

        assertThat(new RiffleAccessor(root).getString(path)).isEqualTo("leaf");
        assertThat(new RiffleAccessor(root).getString(text.toString())).isEqualTo("leaf");
        assertThatThrownBy(() -> new RiffleAccessor(root).get("/k0/k1/absent"))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.MISSING));
    }

    @Test
    void servesConcurrentReaders() throws Exception {
        RiffleAccessor accessor = accessor();
        List<Callable<String>> tasks = new ArrayList<>();
        IntStream.range(0, 1_000).forEach(i -> tasks.add(() -> accessor.getString("/servers[" + (i % 2) + "]/host")));

        ExecutorService pool = Executors.newFixedThreadPool(8);
        try {
            for (Future<String> result : pool.invokeAll(tasks)) {
                assertThat(result.get()).startsWith("server");
            }
        } finally {
            pool.shutdownNow();
        }
    }
}
