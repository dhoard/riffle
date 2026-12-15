package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

/** Focused regression tests for explicit null and heredoc behavior across the public surface. */
class NullAndHeredocTest {

    @Test
    void explicitNullIsAPresentValueOfItsOwnKind() {
        RiffleObject root = Riffle.parse("present =~\nstring = null\nlist =[\n    =~\n]\n");
        RiffleValue present = root.get("present");

        assertThat(present).isInstanceOf(RiffleNull.class);
        assertThat(present.isNull()).isTrue();
        assertThat(present.asNull()).isEqualTo(RiffleNull.of());
        assertThat(root.find("present")).contains(RiffleNull.of());
        assertThat(root.entries()).containsKey("present");
        assertThat(root.getNull("present")).isEqualTo(RiffleNull.of());
        assertThat(root.get("string").isNull()).isFalse();
        assertThat(root.get("string").asString()).isEqualTo("null");
        assertThat(root.get("list").asArray().get(0).isNull()).isTrue();
        assertThat(root.get("list").asArray().getNull(0)).isEqualTo(RiffleNull.of());

        RiffleNull first = RiffleNull.of();
        RiffleNull second = RiffleNull.of();
        assertThat(first).isEqualTo(second).hasSameHashCodeAs(second);
        assertThat(first.toString()).isEqualTo("RiffleNull");
        assertThat(first.path()).isEmpty();
        assertThat(first.location()).isEmpty();
        assertThat(first).isNotEqualTo(RiffleString.of("null"));
        assertThat(first).isNotEqualTo(RiffleString.of(""));
    }

    @Test
    void accessAndNativeConversionTreatNullAsPresentNotMissing() {
        RiffleObject root = Riffle.parse("n =~\ns = text\nm ={\n    x = y\n}\n");
        RiffleAccessor accessor = new RiffleAccessor(root);

        assertThat(accessor.getNull("/n")).isEqualTo(RiffleNull.of());
        assertThat(accessor.find("/n")).contains(RiffleNull.of());
        assertThat(accessor.exists("/n")).isTrue();
        assertThatThrownBy(() -> accessor.getString("/n"))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.WRONG_KIND));
        assertThatThrownBy(() -> accessor.getNull("/s"))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.WRONG_KIND));
        assertThatThrownBy(() -> accessor.get("/n/x"))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.WRONG_KIND));
        assertThatThrownBy(() -> root.getNull("s"))
                .isInstanceOfSatisfying(
                        RiffleAccessException.class,
                        e -> assertThat(e.category()).isEqualTo(RiffleAccessError.WRONG_KIND));

        assertThat(RiffleJavaValues.fromJava((Object) null)).isEqualTo(RiffleNull.of());
        assertThat(RiffleJavaValues.toJava(RiffleNull.of())).isNull();
        RiffleObject parsed = Riffle.parse("n =~\nmap ={\n    n =~\n}\nlist =[\n    =~\n    = text\n]\n");
        @SuppressWarnings("unchecked")
        Map<String, Object> nativeMap = (Map<String, Object>) RiffleJavaValues.toJava(parsed);
        assertThat(nativeMap).containsKey("n");
        assertThat(nativeMap.get("n")).isNull();
        @SuppressWarnings("unchecked")
        Map<String, Object> nativeNested = (Map<String, Object>) nativeMap.get("map");
        assertThat(nativeNested).containsKey("n");
        assertThat(nativeNested.get("n")).isNull();
        List<?> nativeList = (List<?>) nativeMap.get("list");
        assertThat(nativeList).hasSize(2);
        assertThat(nativeList.get(0)).isNull();
        assertThat(nativeList.get(1)).isEqualTo("text");
        RiffleObject back = RiffleJavaValues.fromJava(nativeMap);
        assertThat(back.find("n")).contains(RiffleNull.of());
        assertThat(back.get("map").asObject().find("n")).contains(RiffleNull.of());
        assertThat(back.get("list").asArray().get(0).isNull()).isTrue();
    }

    @Test
    void writerAndParserHandleNullEmptyAndHeredocDelimiterCollisions() {
        Map<String, RiffleValue> entries = new LinkedHashMap<>();
        entries.put("n", RiffleNull.of());
        entries.put("empty", RiffleString.of(""));
        entries.put("quote", RiffleString.of("\""));
        entries.put("content", RiffleString.of("EOF\nEOF1\n"));
        entries.put("trailing", RiffleString.of("end\n"));
        RiffleObject tree = RiffleObject.of(entries);

        String written = Riffle.write(tree);
        assertThat(written)
                .isEqualTo("n =~\n"
                        + "empty =\n"
                        + "quote = \"\"\"\n"
                        + "content =<< EOF2\n"
                        + "    EOF\n"
                        + "    EOF1\n"
                        + "\n"
                        + "    EOF2\n"
                        + "trailing =<< EOF\n"
                        + "    end\n"
                        + "\n"
                        + "    EOF\n");
        assertThat(Riffle.parse(written)).isEqualTo(tree);
        assertThat(Riffle.write(Riffle.parse(written))).isEqualTo(written);

        RiffleObject parsed =
                Riffle.parse("a =<< EOF\n    EOF1\n    body\n    EOF\nb =<<\tTab\n    text\n    Tab\nc =~\n");
        assertThat(parsed.get("a").asString()).isEqualTo("EOF1\nbody");
        assertThat(parsed.get("b").asString()).isEqualTo("text");
        assertThat(parsed.get("c").isNull()).isTrue();
    }

    private static final String NULL_SCHEMA = """
            riffleSchema = 0.1.0
            root ={
                type = map
                keys ={
                    n ={
                        type = null
                        optional = true
                        default =~
                    }
                    a ={
                        type = any
                        optional = true
                        default =~
                    }
                    s ={
                        type = string
                        optional = true
                    }
                    one ={
                        type = kindUnion
                        string ={
                            type = string
                        }
                        null ={
                            type = null
                        }
                        optional = true
                    }
                    list ={
                        type = array
                        optional = true
                        items ={
                            type = null
                        }
                        unique = true
                    }
                    members ={
                        type = array
                        optional = true
                        items ={
                            type = map
                            keys ={
                                id ={
                                    type = null
                                    optional = true
                                }
                            }
                        }
                        uniqueKey = id
                    }
                }
            }
            """;

    @Test
    void schemaNullAcceptsDefaultsPresenceAndDuplicateRules() {
        RiffleSchema schema = RiffleSchema.parse(NULL_SCHEMA);

        assertThat(schema.validate(Riffle.parse("n =~\na =~\none = x\ns = hi\n")))
                .isEmpty();
        assertThat(schema.validate(Riffle.parse("one =~\n"))).isEmpty();
        assertThat(schema.validate(Riffle.parse("s =~\n"))).singleElement().satisfies(problem -> {
            assertThat(problem.category()).isEqualTo(RiffleValidationError.WRONG_KIND);
            assertThat(problem.path()).isEqualTo(RifflePath.root().key("s"));
        });
        assertThat(schema.validate(Riffle.parse("list =[\n    =~\n    =~\n]")))
                .singleElement()
                .satisfies(problem -> {
                    assertThat(problem.category()).isEqualTo(RiffleValidationError.DUPLICATE);
                    assertThat(problem.path())
                            .isEqualTo(RifflePath.root().key("list").index(1));
                });
        assertThat(schema.validate(Riffle.parse("members =[\n    ={\n        id =~\n    }\n    ={\n    }\n]")))
                .isEmpty();
        assertThat(schema.validate(Riffle.parse(
                        "members =[\n    ={\n        id =~\n    }\n    ={\n        id =~\n    }\n    ={\n    }\n]")))
                .singleElement()
                .satisfies(problem -> {
                    assertThat(problem.category()).isEqualTo(RiffleValidationError.DUPLICATE);
                    assertThat(problem.path())
                            .isEqualTo(RifflePath.root().key("members").index(1));
                });

        RiffleObject withPresentNull = Riffle.parse("n =~\n");
        RiffleObject filled = schema.applyDefaults(withPresentNull);
        assertThat(filled.get("n").isNull()).isTrue();
        assertThat(filled.get("n").location()).isPresent();
        assertThat(filled.get("a").isNull()).isTrue();
        assertThat(filled.get("a").location()).isEmpty();
        assertThat(filled.get("a").path()).contains(RifflePath.root().key("a"));
        assertThat(Riffle.write(filled)).isEqualTo("n =~\na =~\n");
    }

    @Test
    void schemaKindUnionTaggedUnionAndMemberOfHandleNull() {
        RiffleSchema withNull = RiffleSchema.parse(NULL_SCHEMA);
        assertThat(withNull.validate(Riffle.parse("one =~\n"))).isEmpty();

        RiffleSchema withoutNull = RiffleSchema.parse("""
                        riffleSchema = 0.1.0
                        root ={
                            type = map
                            keys ={
                                mode ={
                                    type = kindUnion
                                    string ={
                                        type = string
                                    }
                                    map ={
                                        type = map
                                    }
                                }
                            }
                        }
                        """);
        assertThat(withoutNull.validate(Riffle.parse("mode =~\n")))
                .singleElement()
                .satisfies(problem -> {
                    assertThat(problem.category()).isEqualTo(RiffleValidationError.WRONG_KIND);
                    assertThat(problem.path()).isEqualTo(RifflePath.root().key("mode"));
                });

        RiffleSchema tagged = RiffleSchema.parse("""
                        riffleSchema = 0.1.0
                        root ={
                            type = map
                            keys ={
                                shape ={
                                    type = taggedUnion
                                    discriminator = kind
                                    cases ={
                                        circle ={
                                            type = map
                                            keys ={
                                                kind ={
                                                    type = string
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        """);
        assertThat(tagged.validate(Riffle.parse("shape =~\n"))).singleElement().satisfies(problem -> {
            assertThat(problem.category()).isEqualTo(RiffleValidationError.WRONG_KIND);
            assertThat(problem.path()).isEqualTo(RifflePath.root().key("shape"));
        });

        assertThatThrownBy(() -> RiffleSchema.parse("""
                                        riffleSchema = 0.1.0
                                        root ={
                                            type = map
                                            keys ={
                                                k ={
                                                    type = null
                                                }
                                                arr ={
                                                    type = array
                                                    items ={
                                                        type = null
                                                    }
                                                }
                                            }
                                            rules =[
                                                ={
                                                    rule = memberOf
                                                    key = k
                                                    array = arr
                                                }
                                            ]
                                        }
                                        """))
                .isInstanceOf(RiffleSchemaException.class)
                .satisfies(exception -> assertThat(((RiffleSchemaException) exception).problems())
                        .singleElement()
                        .satisfies(problem -> {
                            assertThat(problem.category()).isEqualTo(RiffleValidationError.INVALID_RULE);
                            assertThat(problem.path())
                                    .isEqualTo(RifflePath.root()
                                            .key("root")
                                            .key("rules")
                                            .index(0));
                        }));

        RiffleSchema memberOf = RiffleSchema.parse("""
                        riffleSchema = 0.1.0
                        root ={
                            type = map
                            keys ={
                                k ={
                                    type = string
                                    optional = true
                                }
                                arr ={
                                    type = array
                                    optional = true
                                    items ={
                                        type = string
                                    }
                                }
                            }
                            rules =[
                                ={
                                    rule = memberOf
                                    key = k
                                    array = arr
                                }
                            ]
                        }
                        """);
        assertThat(memberOf.validate(Riffle.parse("k =~\narr =[\n    = x\n]\n")))
                .extracting(RiffleProblem::category)
                .containsExactly(RiffleValidationError.WRONG_KIND, RiffleValidationError.RULE_VIOLATION);
        assertThat(memberOf.validate(Riffle.parse("k =~\narr =[\n    =~\n]\n")))
                .extracting(RiffleProblem::category)
                .containsExactly(RiffleValidationError.WRONG_KIND, RiffleValidationError.WRONG_KIND);
    }

    @Test
    void nullDefaultOnNonNullNodeIsInvalidDefault() {
        RiffleSchemaException failure = org.assertj.core.api.Assertions.catchThrowableOfType(
                RiffleSchemaException.class, () -> RiffleSchema.parse("""
                                        riffleSchema = 0.1.0
                                        root ={
                                            type = map
                                            keys ={
                                                s ={
                                                    type = string
                                                    optional = true
                                                    default =~
                                                }
                                            }
                                        }
                                        """));
        assertThat(failure.problems()).singleElement().satisfies(problem -> {
            assertThat(problem.category()).isEqualTo(RiffleValidationError.INVALID_DEFAULT);
            assertThat(problem.path())
                    .isEqualTo(
                            RifflePath.root().key("root").key("keys").key("s").key("default"));
        });
    }
}
