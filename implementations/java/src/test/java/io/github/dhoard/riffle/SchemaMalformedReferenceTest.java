package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.junit.jupiter.api.Assertions.assertTimeoutPreemptively;

import java.time.Duration;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

/** Invalid references are schema problems even when rules or defaults depend on them. */
class SchemaMalformedReferenceTest {
    private static String prefix(boolean cycle) {
        return "riffleSchema = 0.1.0\n"
                + (cycle ? "definitions ={\nbroken ={\ntype = ref\ndefinition = broken\n}\n}\n" : "");
    }

    @ParameterizedTest
    @ValueSource(booleans = {false, true})
    void memberOfDoesNotDereferenceAnUnresolvedArrayNode(boolean cycle) {
        String schema = prefix(cycle) + """
                root ={
                    type = map
                    keys ={
                        selected ={
                            type = string
                        }
                        allowed ={
                            type = ref
                            definition = broken
                        }
                    }
                    rules =[
                        ={
                            rule = memberOf
                            key = selected
                            array = allowed
                        }
                    ]
                }
                """;
        assertReferenceProblem(schema, cycle);
    }

    @ParameterizedTest
    @ValueSource(booleans = {false, true})
    void aDefaultDoesNotValidateThroughAnUnresolvedChild(boolean cycle) {
        String schema = prefix(cycle) + """
                root ={
                    type = map
                    keys ={
                        value ={
                            type = map
                            optional = true
                            default ={
                                child = text
                            }
                            keys ={
                                child ={
                                    type = ref
                                    definition = broken
                                }
                            }
                        }
                    }
                }
                """;
        assertReferenceProblem(schema, cycle);
    }

    private static void assertReferenceProblem(String schema, boolean cycle) {
        assertThatThrownBy(() -> RiffleSchema.parse(schema))
                .isInstanceOfSatisfying(RiffleSchemaException.class, error -> {
                    assertThat(error.problems())
                            .extracting(RiffleProblem::category)
                            .contains(
                                    cycle
                                            ? RiffleValidationError.CIRCULAR_DEFINITION
                                            : RiffleValidationError.UNKNOWN_DEFINITION);
                });
    }

    @Test
    void aDefaultCannotEnterANonConsumingUnionCycleWhileTheSchemaIsLoading() {
        String schema = """
                riffleSchema = 0.1.0
                definitions ={
                    broken ={
                        type = kindUnion
                        string ={
                            type = string
                        }
                        map ={
                            type = ref
                            definition = broken
                        }
                    }
                }
                root ={
                    type = map
                    keys ={
                        value ={
                            type = ref
                            definition = broken
                            optional = true
                            default ={
                            }
                        }
                    }
                }
                """;
        assertTimeoutPreemptively(Duration.ofSeconds(5), () -> assertReferenceProblem(schema, true));
    }
}
