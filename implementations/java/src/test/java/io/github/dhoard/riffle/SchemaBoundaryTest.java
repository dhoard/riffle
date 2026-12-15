package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import org.junit.jupiter.api.Test;

class SchemaBoundaryTest {
    @Test
    void repeatedRequiresOperandsAreAnInvalidRule() {
        String schema = """
                riffleSchema = 0.1.0
                root ={
                    type = map
                    keys ={
                        source ={
                            type = string
                        }
                        target ={
                            type = string
                            optional = true
                        }
                    }
                    rules =[
                        ={
                            rule = requires
                            key = source
                            keys =[
                                = target
                                = target
                            ]
                        }
                    ]
                }
                """;
        assertThatThrownBy(() -> RiffleSchema.parse(schema)).isInstanceOfSatisfying(RiffleSchemaException.class, e -> {
            assertThat(e.problems()).singleElement().satisfies(problem -> {
                assertThat(problem.category()).isEqualTo(RiffleValidationError.INVALID_RULE);
                assertThat(problem.path().toString()).isEqualTo("/root/rules[0]");
            });
        });
    }

    @Test
    void defaultsOnAParsedSubtreeKeepTheOriginalDocumentPath() {
        RiffleSchema schema = RiffleSchema.parse("""
                riffleSchema = 0.1.0
                root ={
                    type = map
                    keys ={
                        retries ={
                            type = integer
                            optional = true
                            default = 3
                        }
                    }
                }
                """);
        RiffleObject service = Riffle.parse("service ={\n}\n").getObject("service");
        RiffleValue retries = schema.applyDefaults(service).get("retries");
        assertThat(retries.path()).contains(RifflePath.parse("/service/retries"));
        assertThat(retries.location()).isEmpty();
    }
}
