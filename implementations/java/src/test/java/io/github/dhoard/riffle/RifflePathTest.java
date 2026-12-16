package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.assertj.core.api.Assertions.catchThrowableOfType;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.ObjectInputStream;
import java.io.ObjectOutputStream;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

/**
 * A path names the text a diagnostic is about, in the absolute syntax of LANGUAGE_SPEC.md §10.1,
 * and a host that stores a problem keeps that path.
 */
class RifflePathTest {

    @Test
    void displaysTheRootAsTheAbsoluteRoot() {
        assertThat(RifflePath.root()).isEqualTo(RifflePath.ROOT);
        assertThat(RifflePath.root().isRoot()).isTrue();
        assertThat(RifflePath.root().depth()).isZero();
        assertThat(RifflePath.root().segments()).isEmpty();
        assertThat(RifflePath.root()).hasToString("/");
        assertThat(RifflePath.parse("/")).isSameAs(RifflePath.root());
    }

    @Test
    void rendersAbsoluteKeysAndIndexes() {
        assertThat(RifflePath.root().key("port")).hasToString("/port");
        assertThat(RifflePath.root().key("servers").index(3).key("port")).hasToString("/servers[3]/port");
        assertThat(RifflePath.root().key("a_b-c")).hasToString("/a_b-c");
        assertThat(RifflePath.root().key("env").key("region")).hasToString("/env/region");
        assertThat(RifflePath.root().key("a").index(0).index(1)).hasToString("/a[0][1]");
    }

    @Test
    void rendersDottedKeysLiterally() {
        assertThat(RifflePath.root().key("a.b")).hasToString("/a.b");
        assertThat(RifflePath.root().key("a").index(0).key("a.b")).hasToString("/a[0]/a.b");
        assertThat(RifflePath.root().key("schema.version")).hasToString("/schema.version");
    }

    @Test
    void quotesOnlyADiagnosticOnlyKey() {
        // A path segment is not a key. A caller may name a key Riffle cannot spell, and the path
        // still prints quoted so a diagnostic can show what was asked for.
        assertThat(RifflePath.root().key("display name")).hasToString("/\"display name\"");
        assertThat(RifflePath.root().key("")).hasToString("/\"\"");
        assertThat(RifflePath.root().key("a/b")).hasToString("/\"a/b\"");
        assertThat(RifflePath.root().key("a[b]")).hasToString("/\"a[b]\"");
    }

    @Test
    void escapesADiagnosticOnlyKeyWithTheQuotedKeyRules() {
        assertThat(RifflePath.root().key("a\\")).hasToString("/\"a\\\\\"");
        assertThat(RifflePath.root().key("say \"hi\"")).hasToString("/\"say \\\"hi\\\"\"");
        assertThat(RifflePath.root().key("a\nb")).hasToString("/\"a\\nb\"");
        assertThat(RifflePath.root().key("a\tb")).hasToString("/\"a\\tb\"");
        assertThat(RifflePath.root().key("\uFEFF")).hasToString("/\"\\uFEFF\"");
    }

    @Test
    void rendersAPathThatStartsWithAnIndexForDiagnosticsOnly() {
        // The grammar requires a key before an index, so such a path is not an address.
        assertThat(RifflePath.root().index(0).index(1)).hasToString("/[0][1]");
        assertThatThrownBy(() -> RifflePath.parse("/[0][1]"))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.INVALID_PATH));
    }

    @ParameterizedTest
    @ValueSource(
            strings = {
                "/",
                "/server/host",
                "/servers",
                "/servers[0]",
                "/servers[0]/host",
                "/matrix[0][1]",
                "/schema.version",
                "/settings/0",
                "/a..b",
                "/0",
                "/_private",
                "/v2",
                "/servers[2147483647]",
            })
    void roundTripsEveryAddressableForm(String text) {
        RifflePath path = RifflePath.parse(text);

        assertThat(path).hasToString(text);
        assertThat(RifflePath.parse(path.toString())).isEqualTo(path);
    }

    @Test
    void parsesTheDocumentedExamples() {
        assertThat(RifflePath.parse("/")).isEqualTo(RifflePath.root());
        assertThat(RifflePath.parse("/server/host"))
                .isEqualTo(RifflePath.root().key("server").key("host"));
        assertThat(RifflePath.parse("/servers")).isEqualTo(RifflePath.root().key("servers"));
        assertThat(RifflePath.parse("/servers[0]"))
                .isEqualTo(RifflePath.root().key("servers").index(0));
        assertThat(RifflePath.parse("/servers[0]/host"))
                .isEqualTo(RifflePath.root().key("servers").index(0).key("host"));
        assertThat(RifflePath.parse("/matrix[0][1]"))
                .isEqualTo(RifflePath.root().key("matrix").index(0).index(1));
        assertThat(RifflePath.parse("/schema.version"))
                .isEqualTo(RifflePath.root().key("schema.version"));
        assertThat(RifflePath.parse("/settings/0"))
                .isEqualTo(RifflePath.root().key("settings").key("0"));
        assertThat(RifflePath.parse("/a..b")).isEqualTo(RifflePath.root().key("a..b"));
    }

    @ParameterizedTest
    @ValueSource(
            strings = {
                "",
                "servers",
                "/servers/",
                "//",
                "/.",
                "/..",
                "/servers/[0]",
                "/[0]",
                "/servers[]",
                "/servers[-1]",
                "/servers[+1]",
                "/servers[01]",
                "/servers[1.0]",
                "/servers[ 0 ]",
                "/servers[0]host",
                "/servers[0",
                "/servers[0]]",
                "/servers[0]/[1]",
                "/servers//host",
                "/server host",
                "/server%20host",
                "/server/host*",
                "/server/host[?]",
                "/server/host#fragment",
                "/server/host?query=1",
                "//server",
                "/\u0660",
                "/servers[٠]",
                "/schema.version/",
                "/\"schema.version\"",
                "/display name",
                "/a:b",
                "/a,b",
                "/a=b",
            })
    void rejectsAMalformedAddress(String text) {
        assertThatThrownBy(() -> RifflePath.parse(text))
                .as(text)
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.INVALID_PATH));
    }

    @ParameterizedTest
    @ValueSource(
            strings = {
                "[2147483648]",
                "[999999999999999999999999999999999999]",
                "[99999999999999999999999999999999999999999999999999999999999999999999999999999999]"
            })
    void reportsAnIndexBeyondTheSupportedRange(String index) {
        assertThatThrownBy(() -> RifflePath.parse("/servers" + index))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.OUT_OF_RANGE));
    }

    @Test
    void rejectsNull() {
        assertThatThrownBy(() -> RifflePath.parse(null))
                .isInstanceOf(NullPointerException.class)
                .hasMessageContaining("path");
    }

    @ParameterizedTest
    @ValueSource(strings = {"port", "a.b", "a-b", "_x", "1", "schema.version", "a.b.c"})
    void rendersAKeySoThatTheSameTextParsesBackToIt(String key) {
        RifflePath path = RifflePath.root().key(key);
        RiffleObject document = Riffle.parseOne(key + " = value\n");

        assertThat(document.entries().keySet()).containsExactly(key);
        assertThat(document.get(key).path()).contains(path);
        assertThat(RifflePath.parse(path.toString())).isEqualTo(path);
    }

    @Test
    void reportsThePathOfEveryParsedValue() {
        RiffleObject document = Riffle.parseOne("servers [\n    {\n        port = 1\n    }\n]\n");

        assertThat(document.path()).contains(RifflePath.root());
        assertThat(document.get("servers").path()).contains(RifflePath.root().key("servers"));
        assertThat(document.getArray("servers").get(0).path())
                .contains(RifflePath.root().key("servers").index(0));
        assertThat(document.getArray("servers").getObject(0).get("port").path())
                .contains(RifflePath.root().key("servers").index(0).key("port"));
        assertThat(document.getArray("servers").getObject(0).get("port").path().orElseThrow())
                .hasToString("/servers[0]/port");
    }

    @Test
    void walksSegmentsAndParents() {
        RifflePath path = RifflePath.root().key("servers").index(2);

        assertThat(path.depth()).isEqualTo(2);
        assertThat(path.isRoot()).isFalse();
        assertThat(path.parent()).isEqualTo(RifflePath.root().key("servers"));
        assertThat(path.parent().parent()).isEqualTo(RifflePath.root());
        assertThat(path.segments()).containsExactly(new RifflePath.Key("servers"), new RifflePath.Index(2));
        assertThat(catchThrowableOfType(
                        IllegalStateException.class, () -> RifflePath.root().parent()))
                .isNotNull();
    }

    @Test
    void comparesTheSegmentsItHolds() {
        assertThat(RifflePath.root().key("a")).isEqualTo(RifflePath.root().key("a"));
        assertThat(RifflePath.root().key("a")).isNotEqualTo(RifflePath.root().key("b"));
        assertThat(RifflePath.root().key("a"))
                .isNotEqualTo(RifflePath.root().key("a").index(0));
        assertThat(RifflePath.root().index(1)).isNotEqualTo(RifflePath.root().key("1"));

        Set<RifflePath> paths = new HashSet<>();
        paths.add(RifflePath.root().key("a").index(1));
        paths.add(RifflePath.root().key("a").index(1));
        assertThat(paths).hasSize(1);
        assertThat(paths.iterator().next().hashCode())
                .isEqualTo(RifflePath.root().key("a").index(1).hashCode());
    }

    @Test
    void acceptsANullPathWhereTheRootIsMeant() {
        assertThat(RifflePath.orRoot(null)).isEqualTo(RifflePath.root());
        RifflePath path = RifflePath.root().key("a");
        assertThat(RifflePath.orRoot(path)).isSameAs(path);
    }

    @Test
    void survivesJavaSerialization() throws IOException {
        RifflePath path = RifflePath.root().key("servers").index(2).key("display name");
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        try (ObjectOutputStream out = new ObjectOutputStream(bytes)) {
            out.writeObject(path);
        }

        Object restored;
        try (ObjectInputStream in = new ObjectInputStream(new ByteArrayInputStream(bytes.toByteArray()))) {
            restored = in.readObject();
        } catch (ClassNotFoundException impossible) {
            throw new AssertionError("the path type disappeared", impossible);
        }
        assertThat(restored).isEqualTo(path).isInstanceOf(RifflePath.class);
    }

    @Test
    void buildsADeepPathWithoutRecursion() {
        RifflePath path = RifflePath.root();
        for (int i = 0; i < 10_000; i++) {
            path = path.key("k");
        }

        assertThat(path.depth()).isEqualTo(10_000);
        assertThat(path.segments()).hasSize(10_000);
        assertThat(path.toString()).startsWith("/k/k/k").endsWith("/k");
        assertThat(path.parent().depth()).isEqualTo(9_999);
        assertThat(RifflePath.parse(path.toString())).isEqualTo(path);
    }

    @Test
    void parsesADeepPathWithoutRecursion() {
        String text = "/" + String.join("/", List.of("a", "b", "c")) + "[0]".repeat(2_000);

        RifflePath path = RifflePath.parse(text);

        assertThat(path.depth()).isEqualTo(2_003);
        assertThat(path).hasToString(text);
    }

    @Test
    void describesASegmentOnItsOwn() {
        assertThat(new RifflePath.Key("display name")).hasToString("\"display name\"");
        assertThat(new RifflePath.Index(-1)).hasToString("[-1]");
    }
}
