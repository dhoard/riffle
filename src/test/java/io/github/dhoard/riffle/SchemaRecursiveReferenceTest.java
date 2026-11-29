package io.github.dhoard.riffle;

import static org.assertj.core.api.Assertions.assertThat;

import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

/** A cycle is productive when any position on its path consumes data (SCHEMA_SPEC §9). */
class SchemaRecursiveReferenceTest {
    @ParameterizedTest
    @ValueSource(strings = {"keys", "otherKeys", "items"})
    void aReferenceInsideAUnionRetainsItsAncestorsDataConsumption(String position) {
        boolean array = position.equals("items");
        String union = "type : kindUnion\nstring : {\ntype : string\n}\n" + (array ? "array" : "map")
                + " : {\ntype : ref\ndefinition : node\n}\n";
        String body = switch (position) {
            case "keys" -> "type : map\nkeys : {\nnext : {\noptional : true\n" + union + "}\n}\n";
            case "otherKeys" -> "type : map\notherKeys : {\n" + union + "}\n";
            default -> "type : array\nitems : {\n" + union + "}\n";
        };
        String reference = "type : ref\ndefinition : node\n";
        String root = array ? "type : map\nkeys : {\nvalue : {\n" + reference + "}\n}\n" : reference;
        RiffleSchema schema = RiffleSchema.parse(
                "riffleSchema : 1\ndefinitions : {\nnode : {\n" + body + "}\n}\nroot : {\n" + root + "}\n");
        RiffleObject document = Riffle.parse(array ? "value : [\n[\nleaf\n]\n]\n" : "next : {\nnext : leaf\n}\n");

        assertThat(schema.validate(document)).isEmpty();
        assertThat(schema.applyDefaults(document)).isEqualTo(document);
    }
}
