package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.stream.Stream;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.Arguments;
import org.junit.jupiter.params.provider.MethodSource;

/** The examples of `LANGUAGE_SPEC.md` §15, used directly as conformance tests. */
class SpecConformanceTest {

    private static final String VALID = """
            # blank string and literal strings
            empty =
            stringTrue = true
            stringNull = null
            stringTilde = ~
            port = 8080
            escapedPort = "8080"
            quotedPort = ""8080""
            literalAt = @scope/name

            # key punctuation
            # A quoted key is not valid: "dotted.key" = a=b is INVALID_KEY.
            dotted.key = a=b
            url = https://example.org/a#fragment
            note = prod # primary

            # explicit null and literal collections
            nullable ~
            emptyMap {
            }
            emptyArray [
            ]

            # nested values and mixed array
            complex {
                items [
                    = text
                    = 9000000000
                    = 1.25
                    ~
                    {
                        enabled = false
                    }
                    [
                        = nested
                    ]
                ]
            }

            # multiline heredoc
            query < EOF
                SELECT *
                  FROM users
                EOF

            # block comment region: whole lines are ignored until the matching `#/`
            /#
            disabled = 1
            #/
            """;

    @Test
    void theSpecificationValidExampleParsesToTheDocumentedMeaning() {
        RiffleObject root = Riffle.parseOne(VALID);
        assertThat(root.get("empty").asString()).isEmpty();
        assertThat(root.get("stringTrue").asString()).isEqualTo("true");
        assertThat(root.get("stringTrue").asBoolean()).isTrue();
        assertThat(root.get("stringNull").asString()).isEqualTo("null");
        assertThat(root.get("stringTilde").asString()).isEqualTo("~");
        assertThat(root.get("nullable").isNull()).isTrue();
        assertThat(root.get("nullable").asNull()).isEqualTo(RiffleNull.of());
        assertThat(root.find("nullable")).contains(RiffleNull.of());
        assertThat(root.get("nullable")).isNotEqualTo(root.get("stringNull"));
        assertThat(root.get("port").asInt()).isEqualTo(8080);
        assertThat(root.get("escapedPort").asInt()).isEqualTo(8080);
        assertThat(root.get("quotedPort").asString()).isEqualTo("\"8080\"");
        assertThat(root.get("literalAt").asString()).isEqualTo("@scope/name");
        assertThat(root.get("dotted.key").asString()).isEqualTo("a=b");
        assertThat(root.get("url").asString()).isEqualTo("https://example.org/a#fragment");
        assertThat(root.get("note").asString()).isEqualTo("prod # primary");
        assertThat(root.get("emptyMap").asObject().entries()).isEmpty();
        assertThat(root.get("emptyArray").asArray().values()).isEmpty();

        RiffleArray items = root.get("complex").asObject().get("items").asArray();
        assertThat(items.size()).isEqualTo(6);
        assertThat(items.get(1).asLong()).isEqualTo(9000000000L);
        assertThat(items.get(2).asDecimal()).isEqualByComparingTo("1.25");
        assertThat(items.get(3).isNull()).isTrue();
        assertThat(items.get(4).asObject().get("enabled").asBoolean()).isFalse();
        assertThat(items.get(5).asArray().get(0).asString()).isEqualTo("nested");
        assertThat(root.get("query").asString()).isEqualTo("SELECT *\n  FROM users");
        assertThat(root.entries()).doesNotContainKey("disabled");
    }

    @Test
    void theValidExampleIsCanonicalApartFromComments() {
        String written = Riffle.writeOne(Riffle.parseOne(VALID));
        assertThat(written).doesNotContain("blank string");
        assertThat(Riffle.parseOne(written)).isEqualTo(Riffle.parseOne(VALID));
        assertThat(Riffle.writeOne(Riffle.parseOne(written))).isEqualTo(written);
    }

    static Stream<Arguments> invalid() {
        return Stream.of(
                Arguments.of("x =foo", RiffleError.INVALID_VALUE),
                Arguments.of("x =+", RiffleError.INVALID_VALUE),
                Arguments.of("x =<<EOF", RiffleError.INVALID_VALUE),
                Arguments.of("x =<< EOF\n    body\n    EOF", RiffleError.INVALID_VALUE),
                Arguments.of("x ==", RiffleError.INVALID_VALUE),
                Arguments.of("x =\"text\"", RiffleError.INVALID_VALUE),
                Arguments.of("x =}", RiffleError.INVALID_VALUE),
                Arguments.of("x =]", RiffleError.INVALID_VALUE),
                Arguments.of("x =~", RiffleError.INVALID_VALUE),
                Arguments.of("x ={\n}", RiffleError.INVALID_VALUE),
                Arguments.of("x =[\n]", RiffleError.INVALID_VALUE),
                Arguments.of("x =< EOF\n    a\n    EOF", RiffleError.INVALID_VALUE),
                Arguments.of("x <EOF\n    a\n    EOF", RiffleError.INVALID_VALUE),
                Arguments.of("x << EOF\n    a\n    EOF", RiffleError.INVALID_VALUE),
                Arguments.of("x [\n    =~\n]", RiffleError.INVALID_VALUE),
                Arguments.of("x [\n    foo\n]", RiffleError.INVALID_VALUE),
                Arguments.of("x [\n    name = value\n]", RiffleError.INVALID_VALUE),
                Arguments.of("x \"He said \"hi\"\"", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("x \"a\" \"b\"", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("x \"abc\\\"", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("x ~~", RiffleError.TRAILING_TOKENS),
                Arguments.of("k~", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("k{", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("k[", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("k< EOF", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("k\"text\"", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("\"text\"", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("< EOF", RiffleError.INVALID_KEY),
                Arguments.of("~", RiffleError.INVALID_KEY),
                Arguments.of("x {} y = 2", RiffleError.TRAILING_TOKENS),
                Arguments.of("x {} # comment", RiffleError.TRAILING_TOKENS),
                Arguments.of("x \"a\" # comment", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("x ~ # note", RiffleError.TRAILING_TOKENS),
                Arguments.of("x ~x", RiffleError.TRAILING_TOKENS),
                Arguments.of("x { a = b }", RiffleError.TRAILING_TOKENS),
                Arguments.of("x [ = a ]", RiffleError.TRAILING_TOKENS),
                Arguments.of("x { }", RiffleError.TRAILING_TOKENS),
                Arguments.of("x [ ]", RiffleError.TRAILING_TOKENS),
                Arguments.of("x {}", RiffleError.TRAILING_TOKENS),
                Arguments.of("x []", RiffleError.TRAILING_TOKENS),
                Arguments.of("x [\n    {}\n]", RiffleError.TRAILING_TOKENS),
                Arguments.of("x {} extra", RiffleError.TRAILING_TOKENS),
                Arguments.of("x []x", RiffleError.TRAILING_TOKENS),
                Arguments.of("x <", RiffleError.INVALID_VALUE),
                Arguments.of("x < 1EOF", RiffleError.INVALID_VALUE),
                Arguments.of("x < \"EOF\"", RiffleError.INVALID_VALUE),
                Arguments.of("x < A-B", RiffleError.INVALID_VALUE),
                Arguments.of("x < -EOF", RiffleError.INVALID_VALUE),
                Arguments.of("x < EOF extra", RiffleError.TRAILING_TOKENS),
                Arguments.of("x < EOF # note", RiffleError.TRAILING_TOKENS),
                Arguments.of("x < EOF\n  text", RiffleError.UNTERMINATED_STRING),
                Arguments.of("x < EOF\ntext\n  EOF", RiffleError.INVALID_INDENTATION),
                Arguments.of("x < EOF\n  a\n  EOF ", RiffleError.UNTERMINATED_STRING),
                Arguments.of("x : value", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("x : {", RiffleError.INVALID_KEY),
                Arguments.of("x : [", RiffleError.INVALID_KEY),
                Arguments.of("x : {}", RiffleError.INVALID_KEY),
                Arguments.of("x : []", RiffleError.INVALID_KEY),
                Arguments.of("x : value = y", RiffleError.INVALID_KEY),
                Arguments.of("x [\n  = 1\n}", RiffleError.MISMATCHED_CLOSER),
                Arguments.of("}", RiffleError.UNEXPECTED_CLOSER),
                Arguments.of("} x", RiffleError.UNEXPECTED_CLOSER),
                Arguments.of("x [\n  } x\n]", RiffleError.MISMATCHED_CLOSER),
                Arguments.of("x {\n  y [\n", RiffleError.UNCLOSED_COLLECTION),
                Arguments.of("x {", RiffleError.UNCLOSED_COLLECTION),
                Arguments.of("x = a\nx = b", RiffleError.DUPLICATE_KEY),
                Arguments.of("x = first\nx {", RiffleError.DUPLICATE_KEY),
                Arguments.of("@int 1 = a", RiffleError.INVALID_KEY),
                Arguments.of("foo bar", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("k", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("k value", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("k \"\"\"", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("key= value", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("key=~", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("\"key\"= value", RiffleError.INVALID_KEY),
                Arguments.of("\"k\" text = c", RiffleError.INVALID_KEY),
                Arguments.of("a b = c", RiffleError.INVALID_KEY),
                Arguments.of("a b {", RiffleError.INVALID_KEY),
                Arguments.of("\"a b\" []", RiffleError.INVALID_KEY),
                Arguments.of("= text", RiffleError.INVALID_KEY),
                Arguments.of("{}", RiffleError.INVALID_KEY),
                Arguments.of("[]", RiffleError.INVALID_KEY),
                Arguments.of("\"display name\" = a", RiffleError.INVALID_KEY),
                Arguments.of("\"\" = a", RiffleError.INVALID_KEY),
                Arguments.of("\".hidden\" = a", RiffleError.INVALID_KEY),
                Arguments.of("a.b = x\n\"a.b\" = y", RiffleError.INVALID_KEY),
                Arguments.of("x \"abc", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("x \"bad\\q\"", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("x \"\\u0000\"", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("x {\n y = z", RiffleError.UNCLOSED_COLLECTION),
                Arguments.of("/#\n x = y", RiffleError.UNCLOSED_COMMENT),
                Arguments.of("/#\n/#\n#/", RiffleError.UNCLOSED_COMMENT),
                Arguments.of("x = a\u0001b", RiffleError.INVALID_CHARACTER),
                Arguments.of("x \"a\\q\" junk", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("x = a\nx =@bad", RiffleError.DUPLICATE_KEY),
                Arguments.of("# a\uFEFFb", RiffleError.INVALID_CHARACTER),
                Arguments.of("// comment", RiffleError.MISSING_ENTRY_DELIMITER),
                Arguments.of("/* comment */", RiffleError.MISSING_ENTRY_DELIMITER));
    }

    @ParameterizedTest(name = "{0}")
    @MethodSource("invalid")
    void theSpecificationInvalidExamplesFail(String document, RiffleError category) {
        assertThatThrownBy(() -> Riffle.parseOne(document))
                .isInstanceOfSatisfying(
                        RiffleParseException.class,
                        e -> assertThat(e.category()).isEqualTo(category));
    }

    @Test
    void singleLineTextExamplesFromSection5_1() {
        RiffleObject root = Riffle.parseOne("""
                normal = Hello world
                quotedLiteral = ""Hello world""
                explicit = "Hello world"
                padded = "  Hello world  "
                tabbed = Hello\tworld
                quotedTab = "\tHello world\t"
                newline < EOF
                    first
                    second
                    EOF
                quote = "
                backslash = \\
                emptyQuoted =
                message = He said "hello"
                endsWithQuote = hello"
                endsWithBackslash = hello\\
                bare = He said "hello" # not a comment
                """);
        assertThat(root.get("normal").asString()).isEqualTo("Hello world");
        assertThat(root.get("quotedLiteral").asString()).isEqualTo("\"Hello world\"");
        assertThat(root.get("explicit").asString()).isEqualTo("Hello world");
        assertThat(root.get("padded").asString()).isEqualTo("  Hello world  ");
        assertThat(root.get("tabbed").asString()).isEqualTo("Hello\tworld");
        assertThat(root.get("quotedTab").asString()).isEqualTo("\tHello world\t");
        assertThat(root.get("newline").asString()).isEqualTo("first\nsecond");
        assertThat(root.get("quote").asString()).isEqualTo("\"");
        assertThat(root.get("backslash").asString()).isEqualTo("\\");
        assertThat(root.get("emptyQuoted").asString()).isEmpty();
        assertThat(root.get("message").asString()).isEqualTo("He said \"hello\"");
        assertThat(root.get("endsWithQuote").asString()).isEqualTo("hello\"");
        assertThat(root.get("endsWithBackslash").asString()).isEqualTo("hello\\");
        assertThat(root.get("bare").asString()).isEqualTo("He said \"hello\" # not a comment");
        assertThat(Riffle.writeOne(root)).isEqualTo(Riffle.writeOne(Riffle.parseOne(Riffle.writeOne(root))));
    }

    @Test
    void standaloneQuotedValueIsRejectedButTextAfterEqualsIsData() {
        assertThatThrownBy(() -> Riffle.parseOne("k \"a\" # comment"))
                .isInstanceOfSatisfying(
                        RiffleParseException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleError.MISSING_ENTRY_DELIMITER));
        assertThat(Riffle.parseOne("k = \"a\" # comment").get("k").asString()).isEqualTo("\"a\" # comment");
    }

    @Test
    void twoEntriesOnOneLineAreOneStringValue() {
        assertThat(Riffle.parseOne("x = 1 y : 2").get("x").asString()).isEqualTo("1 y : 2");
    }
}
