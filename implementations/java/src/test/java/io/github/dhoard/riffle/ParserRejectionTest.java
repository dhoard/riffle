package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;

/** Rejected input: every case fails with a stable category, a location and a message. */
class ParserRejectionTest {

    static Stream<Arguments> rejected() {
        return Stream.of(
                Arguments.of("missing space after equals", "k =@home\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("missing space before scoped name", "pkg =@scope/name\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("missing space before former type marker", "k =@int 1\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("missing space before former null marker", "k =@null\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of(
                        "missing space before former typed array", "k =@int [\n  1\n]\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of(
                        "missing space before former empty typed array", "k =@int []\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("reserved array element without space", "k [\n  =@x\n]\n", RiffleError.INVALID_VALUE, 2),
                Arguments.of("quoted key is not key syntax", "\"a\\u0000b\" = v\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("literal nul in a value", "k = a\u0000b\n", RiffleError.INVALID_CHARACTER, 1),
                Arguments.of("inline map", "x { a = b }\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("inline array", "x [ one ]\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("unquoted pattern", "re [a-z]+\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("unquoted template", "t {name}\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("empty map with spaces", "x { }\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("empty array with spaces", "x [ ]\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("inline empty map", "x {}\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("inline empty array", "x []\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("text after an empty array", "x []y\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("trailing tokens after empty map", "x {} y = 2\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("inline map comment", "x { # note\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("anonymous inline map element", "x [\n    {}\n]\n", RiffleError.TRAILING_TOKENS, 2),
                Arguments.of("legacy colon value", "k : value\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("legacy colon before map", "k : {\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("legacy colon before array", "k : [\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("legacy colon before empty map", "k : {}\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("legacy colon before empty array", "k : []\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("legacy colon before malformed array", "k : [a-z]+\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("legacy colon before malformed map", "k : { a : b }\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("legacy colon with a later equals", "k : value = x\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("missing entry delimiter", "k\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("value after key without delimiter", "k value\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("former raw opener", "k \"\"\"\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("quoted key then text", "\"k\" text {\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("missing separator before null", "k~\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("missing separator before map", "k{\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("missing separator before array", "k[\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("missing separator before heredoc", "k< EOF\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("missing separator before escaped", "k\"x\"\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("first introducer is not retried", "k\"x\" = y\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("legacy null", "k =~\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("legacy map", "k ={\n}\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("legacy array", "k =[\n]\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("legacy heredoc", "k =< EOF\n    x\n    EOF\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("adjacent heredoc delimiter", "k <EOF\n    x\n    EOF\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("shell heredoc", "k << EOF\n    x\n    EOF\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("legacy null element", "a [\n    =~\n]\n", RiffleError.INVALID_VALUE, 2),
                Arguments.of("dash element", "a [\n    - x\n]\n", RiffleError.INVALID_VALUE, 2),
                Arguments.of("duplicate before collection", "k = first\nk {\n", RiffleError.DUPLICATE_KEY, 2),
                Arguments.of(
                        "quoted key is not a duplicate before collection",
                        "k = first\n\"k\" [\n]\n",
                        RiffleError.INVALID_KEY,
                        2),
                Arguments.of(
                        "duplicate before collection body", "k = first\nk { invalid\n", RiffleError.DUPLICATE_KEY, 2),
                Arguments.of("first delimiter wins", "a b : x = y\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("root map opener has empty key", "{\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("root array opener has empty key", "[]\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("root array has empty key", "[\n  = a\n]\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("standalone quoted value", "x \"a\" b\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("standalone quoted array element", "x [\n    \"a\"\n]\n", RiffleError.INVALID_VALUE, 2),
                Arguments.of("mismatched closer", "x [\n  = 1\n}\n", RiffleError.MISMATCHED_CLOSER, 3),
                Arguments.of("duplicate key", "x = a\nx = b\n", RiffleError.DUPLICATE_KEY, 2),
                Arguments.of("duplicate key before bad value", "x = a\nx =@b\n", RiffleError.DUPLICATE_KEY, 2),
                Arguments.of(
                        "duplicate key before an unterminated heredoc",
                        "x = a\nx < EOF\n    text\n",
                        RiffleError.DUPLICATE_KEY,
                        2),
                Arguments.of(
                        "standalone quoted value with backslash",
                        "x \"a\\q\" junk\n",
                        RiffleError.MISSING_ENTRY_DELIMITER,
                        1),
                Arguments.of(
                        "control character in single-line text",
                        "x = \"a\u0001\" junk\n",
                        RiffleError.INVALID_CHARACTER,
                        1),
                Arguments.of("quoted key is not a duplicate", "a.b = 1\n\"a.b\" = 2\n", RiffleError.INVALID_KEY, 2),
                Arguments.of("typed key", "@int 1 = a\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("empty quoted key", "\"\" = a\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("quoted key with a space", "\"display name\" = a\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("quoted key with a quote", "\"a\\\"b\" = a\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("quoted key holding a non-ascii letter", "\"\\u00e9\" = a\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("key starting with a dot", ".hidden = a\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("quoted key starting with a dot", "\".hidden\" = a\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("key starting with a dash", "-x = a\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("quoted key starting with a dash", "\"-x\" = a\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("quoted key holding a slash", "\"a/b\" = a\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("standalone quoted value", "x \"abc\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of(
                        "standalone quoted value with backslash",
                        "x \"bad\\q\"\n",
                        RiffleError.MISSING_ENTRY_DELIMITER,
                        1),
                Arguments.of(
                        "standalone quoted value ending in quote",
                        "x \"abc\\\"\n",
                        RiffleError.MISSING_ENTRY_DELIMITER,
                        1),
                Arguments.of("standalone quoted root", "\"text\"\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of(
                        "standalone quoted array element", "x [\n    \"hello\"\n]\n", RiffleError.INVALID_VALUE, 2),
                Arguments.of("unclosed map", "x {\n y = z\n", RiffleError.UNCLOSED_COLLECTION, 1),
                Arguments.of("unclosed array", "x [\n = y\n", RiffleError.UNCLOSED_COLLECTION, 1),
                Arguments.of("stray closer", "}\n", RiffleError.UNEXPECTED_CLOSER, 1),
                Arguments.of("missing equals", "x\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("missing separator before equals", "key= value\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("missing separator before null", "key=~\n", RiffleError.MISSING_ENTRY_DELIMITER, 1),
                Arguments.of("missing separator after quoted key", "\"key\"= value\n", RiffleError.INVALID_KEY, 1),
                Arguments.of("missing space after equals brace", "x =}\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("missing space after equals marker", "x =@\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("missing space after equals equals", "x ==\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("legacy heredoc operator", "x =<<EOF\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of(
                        "legacy heredoc operator with a body",
                        "x =<< EOF\n    body\n    EOF\n",
                        RiffleError.INVALID_VALUE,
                        1),
                Arguments.of("null trailing text", "x ~ extra\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("null adjacent text", "x ~x\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("heredoc missing delimiter", "x =<\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("heredoc numeric delimiter", "x =< 1EOF\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("heredoc quoted delimiter", "x =< \"EOF\"\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("heredoc punctuation delimiter", "x < A-B\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("heredoc non-ascii delimiter", "x =< \u00c9OF\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("heredoc dash mode", "x =<-EOF\n", RiffleError.INVALID_VALUE, 1),
                Arguments.of("heredoc trailing text", "x < EOF extra\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("heredoc trailing comment", "x < EOF # note\n", RiffleError.TRAILING_TOKENS, 1),
                Arguments.of("control character", "x = a\u0001b\n", RiffleError.INVALID_CHARACTER, 1),
                Arguments.of("lone carriage return", "x = a\r y = b\n", RiffleError.INVALID_LINE_ENDING, 1),
                Arguments.of("carriage return at end of input", "x = a\r", RiffleError.INVALID_LINE_ENDING, 1),
                Arguments.of("bom in the middle", "x = a\n\uFEFFy = b\n", RiffleError.INVALID_CHARACTER, 2),
                Arguments.of("unpaired surrogate", "x = a\uD83Db\n", RiffleError.INVALID_UTF8, 1));
    }

    @ParameterizedTest(name = "{0}")
    @MethodSource("rejected")
    void eachRejectedDocumentReportsItsCategory(String description, String document, RiffleError category, int line) {
        assertThatThrownBy(() -> Riffle.parseOne(document)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).as(description).isEqualTo(category);
            assertThat(e.location().line()).as(description).isEqualTo(line);
        });
    }

    @Test
    void inlineCollectionFormsReportTrailingTokens() {
        assertThatThrownBy(() -> Riffle.parseOne("chatgpt-oauth { key = Test value }\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.TRAILING_TOKENS);
                    assertThat(e.reason()).contains("unexpected text");
                    assertThat(e.location().column()).isEqualTo(17);
                });
        assertThatThrownBy(() -> Riffle.parseOne("re [a-z]+\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.TRAILING_TOKENS);
                    assertThat(e.reason()).contains("unexpected text");
                    assertThat(e.getMessage()).doesNotContain("a-z");
                });
        for (String inline : new String[] {"x {}\n", "x []\n"}) {
            assertThatThrownBy(() -> Riffle.parseOne(inline)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
                assertThat(e.category()).isEqualTo(RiffleError.TRAILING_TOKENS);
                assertThat(e.reason()).contains("unexpected text");
                assertThat(e.location().column()).isEqualTo(4);
            });
        }
        for (String inline : new String[] {"x { }\n", "x [ ]\n"}) {
            assertThatThrownBy(() -> Riffle.parseOne(inline)).isInstanceOfSatisfying(RiffleParseException.class, e -> {
                assertThat(e.category()).isEqualTo(RiffleError.TRAILING_TOKENS);
                assertThat(e.reason()).contains("unexpected text");
                assertThat(e.location().column()).isEqualTo(5);
            });
        }
        assertThatThrownBy(() -> Riffle.parseOne("x []y\n")).isInstanceOfSatisfying(RiffleParseException.class, e -> {
            assertThat(e.category()).isEqualTo(RiffleError.TRAILING_TOKENS);
            assertThat(e.reason()).contains("unexpected text");
        });
    }

    @Test
    void aLegacyColonBeforeACollectionIsRejectedWithoutEchoingTheFragment() {
        for (String line : new String[] {"k : {", "k : [", "k : {}", "k : []", "k : [a-z]+", "k : {secret}"}) {
            assertThatThrownBy(() -> Riffle.parseOne(line + "\n"))
                    .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                        assertThat(e.category()).isEqualTo(RiffleError.INVALID_KEY);
                        assertThat(e.getMessage()).doesNotContain("[a-z]+").doesNotContain("secret");
                    });
        }
        // A line without a value introducer is still missing its delimiter.
        assertThatThrownBy(() -> Riffle.parseOne("k : secret\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.MISSING_ENTRY_DELIMITER);
                    assertThat(e.getMessage()).doesNotContain("secret");
                });
        // After the equals and one separating space, those fragments are single-line text.
        assertThat(Riffle.parseOne("k = {\n").get("k").asString()).isEqualTo("{");
        assertThat(Riffle.parseOne("k = [a-z]+\n").get("k").asString()).isEqualTo("[a-z]+");
    }

    @Test
    void aFormerReservedPrefixIsLiteralAfterTheSeparatingSpace() {
        assertThat(Riffle.parseOne("pkg = @scope/name\n").get("pkg").asString()).isEqualTo("@scope/name");
        assertThatThrownBy(() -> Riffle.parseOne("pkg =@scope/name\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_VALUE);
                    assertThat(e.getMessage()).doesNotContain("scope");
                });
    }

    @Test
    void anInvalidKeyNamesTheKeyAlphabetAndNotTheKeyItself() {
        assertThatThrownBy(() -> Riffle.parseOne("portKey = 1\n\"secret token\" = 2\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.INVALID_KEY);
                    assertThat(e.reason()).contains("[A-Za-z0-9_][A-Za-z0-9_.-]*");
                    assertThat(e.getMessage()).doesNotContain("secret");
                    assertThat(e.location().line()).isEqualTo(2);
                    assertThat(e.location().column()).isEqualTo(1);
                });
    }

    @Test
    void errorsCarryAColumnAndAMessage() {
        assertThatThrownBy(() -> Riffle.parseOne("a {\n    port =@80\n}\n"))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.location().line()).isEqualTo(2);
                    assertThat(e.location().column()).isEqualTo(11);
                    assertThat(e.getMessage()).startsWith("line 2, column 11: ");
                });
    }

    @Test
    void nestingBeyondAConfiguredCapIsReportedAtTheOpener() {
        StringBuilder document = new StringBuilder();
        for (int i = 0; i < 129; i++) {
            document.append("k").append(i).append("  {\n");
        }
        document.append("}\n".repeat(129));
        assertThatThrownBy(() -> Riffle.parseOne(document.toString(), RiffleOptions.maxDepth(128)))
                .isInstanceOfSatisfying(RiffleParseException.class, e -> {
                    assertThat(e.category()).isEqualTo(RiffleError.RESOURCE_LIMIT_EXCEEDED);
                    assertThat(e.location().line()).isEqualTo(129);
                });
    }

    @Test
    void theConfiguredCapItselfIsAccepted() {
        StringBuilder document = new StringBuilder();
        for (int i = 0; i < 128; i++) {
            document.append("k").append(i).append("  {\n");
        }
        document.append("}\n".repeat(128));
        assertThat(Riffle.parseOne(document.toString(), RiffleOptions.maxDepth(128))
                        .entries())
                .hasSize(1);
        assertThat(Riffle.parseOne(document.toString(), RiffleOptions.DEFAULT).entries())
                .hasSize(1);
    }

    @Test
    void parseExceptionsAreRiffleExceptions() {
        assertThatThrownBy(() -> Riffle.parseOne("bad line\n")).isInstanceOf(RiffleException.class);
    }
}
