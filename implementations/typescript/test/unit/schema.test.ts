// Schema loading, validation, defaults, and streams (SCHEMA_SPEC.md §§2–16).

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import {
    DocumentProblem,
    META_SCHEMA_TEXT,
    Problem,
    RiffleConfigurationError,
    RiffleDocumentCountError,
    RiffleLimitError,
    RiffleArray,
    RiffleMap,
    RiffleNull,
    RiffleParseError,
    RiffleSchema,
    RiffleSchemaError,
    RiffleStreamValidationError,
    RiffleString,
    RiffleValidationError,
    applyDefaultsDocuments,
    parse,
    parseOne,
    parseWithSchema,
    validateDocuments,
    write,
    writeOne,
} from "../../src/index.js";

const PACKAGE = join(dirname(fileURLToPath(import.meta.url)), "..", "..", "..");
const REPOSITORY = join(PACKAGE, "..", "..");

type Row = [string, string, number?];

function rows(problems: readonly Problem[], withLines = true): Row[] {
    return problems.map((p) => (withLines ? [p.category, p.path.toString(), p.location?.line] : [p.category, p.path.toString()]) as Row);
}

function loadProblems(text: string): Problem[] {
    try {
        RiffleSchema.load(text);
    } catch (error) {
        if (error instanceof RiffleSchemaError) {
            return [...error.problems];
        }
        throw error;
    }
    return [];
}

const SERVICE_SCHEMA = `riffleSchema = 0.1.0
root {
    type = map
    keys {
        name {
            type = string
            notBlank = true
        }
        port {
            type = integer
            min = 1
            max = 65535
            optional = true
            default = 8080
        }
        command {
            type = string
            optional = true
        }
        url {
            type = string
            pattern = https?://.+
            optional = true
        }
        env {
            type = map
            optional = true
            keyPattern = [A-Z_][A-Z0-9_]*
            otherKeys {
                type = string
            }
        }
    }
    rules [
        {
            rule = atMostOne
            keys [
                = command
                = url
            ]
        }
    ]
}
`;

/** Wraps a node body (lines of a map node) as the schema of one member `v`. */
function memberSchema(body: string, extra = ""): RiffleSchema {
    const indented = body
        .split("\n")
        .map((line) => (line.length > 0 ? "            " + line : line))
        .join("\n");
    return RiffleSchema.load(`riffleSchema = 0.1.0\n${extra}root {\n    type = map\n    keys {\n        v {\n${indented}\n        }\n    }\n}\n`);
}

test("§2 service example: the exact ordered problem list", () => {
    const schema = RiffleSchema.load(SERVICE_SCHEMA);
    assert.deepEqual(schema.validate(parseOne("name = gateway\nport = 8443\nurl = https://example.org/gateway\nenv {\n    STAGE = prod\n}\n")), []);
    const bad = parseOne("port = 0\nurl = https://example.org\ncommand = run\nenv {\n    region = eu\n    lower_key = x\n}\nextra = 1\n");
    assert.deepEqual(rows(schema.validate(bad)), [
        ["OUT_OF_RANGE", "/port", 1],
        ["PATTERN_MISMATCH", "/env/region", 5],
        ["PATTERN_MISMATCH", "/env/lower_key", 6],
        ["UNKNOWN_KEY", "/extra", 8],
        ["MISSING", "/name", 1],
        ["RULE_VIOLATION", "/", 1],
    ]);
    // The service pair in examples/ is the same contract.
    const examples = join(REPOSITORY, "examples");
    const fileSchema = RiffleSchema.load(new Uint8Array(readFileSync(join(examples, "service.schema.riffle"))));
    assert.equal(fileSchema.validate(parseOne(new Uint8Array(readFileSync(join(examples, "service.riffle"))))).length, 6);
});

test("§16.3 validation cases", () => {
    const schema = RiffleSchema.load(SERVICE_SCHEMA);
    const table: [string, Row[]][] = [
        ["name = gateway", []],
        ["name = gateway\nport = 70000", [["OUT_OF_RANGE", "/port"]]],
        ["name = gateway\ncommand = run\nurl = https://x", [["RULE_VIOLATION", "/"]]],
        ["name = gateway\nunknown = 1", [["UNKNOWN_KEY", "/unknown"]]],
        ["name =", [["BLANK", "/name"]]],
    ];
    for (const [text, expected] of table) {
        assert.deepEqual(rows(schema.validate(parseOne(text)), false), expected, text);
    }
    const union = memberSchema("type = kindUnion\nstring {\n    type = integer\n}\nmap {\n    type = map\n}\narray {\n    type = array\n    items {\n        type = any\n    }\n}\nnull {\n    type = null\n}");
    assert.deepEqual(rows(union.validate(parseOne("v = 3"))), []);
    assert.deepEqual(rows(union.validate(parseOne("v {\n}"))), []);
    assert.deepEqual(rows(union.validate(parseOne("v ~"))), []);
    assert.deepEqual(rows(union.validate(parseOne("v [\n    ~\n]"))), []);
    assert.deepEqual(rows(union.validate(parseOne("v = 1.5")), false), [["INVALID_FORMAT", "/v"]]);
    const unique = memberSchema("type = array\nunique = true\nitems {\n    type = decimal\n}");
    assert.deepEqual(rows(unique.validate(parseOne("v [\n    = 1\n    = 1.0\n]"))), [["DUPLICATE", "/v[1]", 3]]);
    assert.deepEqual(rows(unique.validate(parseOne("v [\n    = 1\n    = -0\n]"))), []);
});

test("§16.1 valid schemas and the meta-schema load", () => {
    const valid = [
        "riffleSchema = 0.1.0\nroot {\n    type = map\n    otherKeys {\n        type = any\n    }\n}",
        "riffleSchema = 0.1.0\ndefinitions {\n    tree {\n        type = map\n        keys {\n            name {\n                type = string\n            }\n            children {\n                type = array\n                optional = true\n                items {\n                    type = ref\n                    definition = tree\n                }\n            }\n        }\n    }\n}\nroot {\n    type = ref\n    definition = tree\n}",
        "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        note {\n            type = null\n            optional = true\n        }\n        fallback {\n            type = any\n            optional = true\n            default ~\n        }\n    }\n}",
        'riffleSchema = "0.1.0"\nroot {\n    type = map\n}',
        META_SCHEMA_TEXT,
        SERVICE_SCHEMA,
    ];
    for (const text of valid) {
        assert.doesNotThrow(() => RiffleSchema.load(text));
    }
});

test("the embedded meta-schema is the published copy and validates itself", () => {
    const local = readFileSync(join(PACKAGE, "src", "meta-schema.riffle"), "utf-8");
    const shared = readFileSync(join(REPOSITORY, "conformance", "schema", "meta-schema.riffle"), "utf-8");
    assert.equal(META_SCHEMA_TEXT, local);
    assert.equal(META_SCHEMA_TEXT, shared);
    const meta = RiffleSchema.load(META_SCHEMA_TEXT);
    assert.deepEqual(meta.validate(parseOne(META_SCHEMA_TEXT)), []);
    assert.deepEqual(meta.validate(parseOne(SERVICE_SCHEMA)), []);
    assert.ok(meta.document.equals(parseOne(META_SCHEMA_TEXT)));
});

test("§16.2 invalid schemas and the phases of §11", () => {
    const table: [string, string, string][] = [
        ["root {\n    type = any\n}", "MISSING", "/riffleSchema"],
        ["riffleSchema = 2\nroot {\n    type = any\n}", "UNSUPPORTED_VERSION", "/riffleSchema"],
        ["riffleSchema = 0.1.0\nroot {\n    type = any\n}\nversion = 1", "UNKNOWN_KEY", "/version"],
        ["riffleSchema = 0.1.0\nroot {\n    type = string\n    minLength = -1\n}", "OUT_OF_RANGE", "/root/minLength"],
        ["riffleSchema = 0.1.0\nroot {\n    type = null\n}", "INVALID_ROOT", "/root"],
        ["riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = kindUnion\n            string {\n                type = string\n            }\n            null {\n                type = string\n            }\n        }\n    }\n}", "INVALID_CONSTRAINT", "/root/keys/a/null"],
        ["riffleSchema = 0.1.0\nroot {\n    type = integer\n    minLength = 3\n}", "UNKNOWN_KEY", "/root/minLength"],
        ["riffleSchema = 0.1.0\nroot {\n    type = maps\n}", "NOT_ALLOWED", "/root/type"],
        ["riffleSchema = 0.1.0\nroot {\n    type = map\n    keyPattern = x\n}", "INVALID_CONSTRAINT", "/root"],
        ["riffleSchema = 0.1.0\nroot {\n    type = string\n    pattern = ([a-z]\n}", "INVALID_PATTERN", "/root/pattern"],
        ["riffleSchema = 0.1.0\ndefinitions {\n    unused {\n        type = any\n    }\n}\nroot {\n    type = map\n}", "UNUSED_DEFINITION", "/definitions/unused"],
        ["riffleSchema = 0.1.0\nroot {\n    type = integer\n    min = 1\n    max = 0\n}", "INVALID_CONSTRAINT", "/root"],
        ["riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = any\n            default = 1\n        }\n    }\n}", "INVALID_CONSTRAINT", "/root/keys/a"],
        ["riffleSchema = 0.1.0\nroot {\n    type = string\n}", "INVALID_ROOT", "/root"],
    ];
    for (const [text, category, path] of table) {
        assert.deepEqual(rows(loadProblems(text), false), [[category, path]], text);
    }
    // Phase 1 stops everything else; its problems sit on the root line and the value line.
    assert.deepEqual(rows(loadProblems("# c\n\nroot = x\nbogus = 1")), [["MISSING", "/riffleSchema", 1]]);
    for (const version of ['riffleSchema = ""0.1.0""', "riffleSchema = 01", "riffleSchema = 1.0", "riffleSchema ~", "riffleSchema {\n}"]) {
        assert.deepEqual(rows(loadProblems(`${version}\nbogus = 1`)), [["UNSUPPORTED_VERSION", "/riffleSchema", 1]], version);
    }
    // Phase 2 collects every structural problem; phase 3 does not run.
    assert.deepEqual(rows(loadProblems("riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = string\n            optional = false\n            bogus = 1\n        }\n    }\n    minKeys = 2\n    maxKeys = 1\n}\nextra = 1")), [
        ["NOT_ALLOWED", "/root/keys/a/optional", 7],
        ["UNKNOWN_KEY", "/root/keys/a/bogus", 8],
        ["UNKNOWN_KEY", "/extra", 14],
    ]);
});

test("phase 3 semantic checks", () => {
    const base = (node: string, defs = ""): string => `riffleSchema = 0.1.0\n${defs}root {\n    type = map\n    keys {\n${node}\n    }\n}`;
    const cases: [string, Row[]][] = [
        [base("        a {\n            type = string\n            values [\n                = x\n            ]\n            minLength = 1\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a"]]],
        [base("        a {\n            type = string\n            values [\n                = x\n                = x\n            ]\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a"]]],
        [base("        a {\n            type = integer\n            values [\n                = 1\n                = -0\n                = 0\n            ]\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a"]]],
        [base("        a {\n            type = decimal\n            values [\n                = 1\n                = 1.0\n            ]\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a"]]],
        [base("        a {\n            type = decimal\n            minExclusive = true\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a"]]],
        [base("        a {\n            type = decimal\n            min = 1\n            max = 1\n            maxExclusive = true\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a"]]],
        [base("        a {\n            type = string\n            minLength = 3\n            maxLength = 2\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a"]]],
        [base("        a {\n            type = array\n            items {\n                type = any\n            }\n            unique = true\n            uniqueKey = id\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a"]]],
        [base("        a {\n            type = string\n            default = x\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a"]]],
        [base("        a {\n            type = integer\n            optional = true\n            default = x\n        }"), [["INVALID_DEFAULT", "/root/keys/a/default"]]],
        [base("        a {\n            type = string\n            optional = true\n            default ~\n        }"), [["INVALID_DEFAULT", "/root/keys/a/default"]]],
        [base("        a {\n            type = ref\n            definition = nowhere\n        }"), [["UNKNOWN_DEFINITION", "/root/keys/a/type"]]],
        [base("        a {\n            type = kindUnion\n            string {\n                type = string\n            }\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a"]]],
        [base("        a {\n            type = taggedUnion\n            discriminator = kind\n            cases {\n                x {\n                    type = map\n                    keys {\n                        kind {\n                            type = string\n                            optional = true\n                        }\n                    }\n                }\n            }\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a/cases/x"]]],
        [base("        a {\n            type = taggedUnion\n            discriminator = kind\n            cases {\n                x {\n                    type = map\n                    keys {\n                        kind {\n                            type = integer\n                        }\n                    }\n                }\n            }\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a/cases/x"]]],
        [base("        a {\n            type = map\n            otherKeys {\n                type = any\n                optional = true\n            }\n        }"), [["INVALID_CONSTRAINT", "/root/keys/a/otherKeys"]]],
        [base("        a {\n            type = string\n            pattern = a{2,1}\n        }"), [["INVALID_PATTERN", "/root/keys/a/pattern"]]],
        [
            `riffleSchema = 0.1.0\ndefinitions {\n    a {\n        type = ref\n        definition = b\n    }\n    b {\n        type = ref\n        definition = a\n    }\n}\nroot {\n    type = map\n    keys {\n        x {\n            type = ref\n            definition = a\n        }\n    }\n}`,
            [["CIRCULAR_DEFINITION", "/definitions/a/type"]],
        ],
        [
            `riffleSchema = 0.1.0\ndefinitions {\n    self {\n        type = kindUnion\n        string {\n            type = string\n        }\n        map {\n            type = ref\n            definition = self\n        }\n    }\n}\nroot {\n    type = map\n}`,
            [["INVALID_CONSTRAINT", "/definitions/self/map"], ["UNUSED_DEFINITION", "/definitions/self"], ["CIRCULAR_DEFINITION", "/definitions/self/map/type"]],
        ],
    ];
    for (const [text, expected] of cases) {
        assert.deepEqual(rows(loadProblems(text), false), expected, text);
    }
    // A node stops after its first problem, but other nodes and children are still checked.
    assert.deepEqual(
        rows(loadProblems(base("        a {\n            type = string\n            minLength = 3\n            maxLength = 2\n            pattern = (\n        }\n        b {\n            type = string\n            pattern = )\n        }")), false),
        [["INVALID_CONSTRAINT", "/root/keys/a"], ["INVALID_PATTERN", "/root/keys/b/pattern"]],
    );
});

test("rules are checked for well-formedness and against data", () => {
    const schema = (rule: string, members = "a,b,c"): string => {
        const keys = members
            .split(",")
            .map((k) => `        ${k} {\n            type = string\n            optional = true\n        }`)
            .join("\n");
        return `riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n${keys}\n        list {\n            type = array\n            optional = true\n            items {\n                type = string\n            }\n        }\n        n {\n            type = integer\n            optional = true\n        }\n        req {\n            type = string\n        }\n    }\n    rules [\n${rule}\n    ]\n}`;
    };
    const rule = (body: string): string => `        {\n${body.split("\n").map((l) => "            " + l).join("\n")}\n        }`;
    const invalid = [
        rule("rule = exactlyOne\nkeys [\n    = a\n]"),
        rule("rule = exactlyOne\nkeys [\n    = a\n    = a\n]"),
        rule("rule = atMostOne\nkeys [\n    = a\n    = zz\n]"),
        rule("rule = allOrNone\nkeys [\n    = a\n    = req\n]"),
        rule("rule = requires\nkey = zz\nkeys [\n    = a\n]"),
        rule("rule = requires\nkey = a\nkeys [\n    = req\n]"),
        rule("rule = memberOf\nkey = n\narray = list"),
        rule("rule = memberOf\nkey = a\narray = b"),
        rule("rule = memberOf\nkey = list\narray = list"),
    ];
    for (const body of invalid) {
        assert.deepEqual(rows(loadProblems(schema(body)), false), [["INVALID_RULE", "/root/rules[0]"]], body);
    }
    const allRules = RiffleSchema.load(
        schema(
            [
                rule("rule = exactlyOne\nkeys [\n    = a\n    = b\n]"),
                rule("rule = atMostOne\nkeys [\n    = b\n    = c\n]"),
                rule("rule = allOrNone\nkeys [\n    = a\n    = c\n]"),
                rule("rule = requires\nkey = req\nkeys [\n    = a\n]"),
                rule("rule = requires\nkey = a\nkeys [\n    = a\n    = c\n]"),
                rule("rule = memberOf\nkey = a\narray = list"),
            ].join("\n"),
        ),
    );
    assert.deepEqual(rows(allRules.validate(parseOne("req = x\na = 1\nc = 2\nlist [\n    = 1\n]"))), []);
    // exactlyOne(a, b) holds; atMostOne(b, c), allOrNone(a, c), and requires(req -> a) fail.
    assert.deepEqual(rows(allRules.validate(parseOne("req = x\nb = 1\nc = 2"))), [
        ["RULE_VIOLATION", "/", 1],
        ["RULE_VIOLATION", "/", 1],
        ["RULE_VIOLATION", "/", 1],
    ]);
    assert.deepEqual(rows(allRules.validate(parseOne("req = x\na = 1\nb = 1\nc = 1"))), [
        ["RULE_VIOLATION", "/", 1],
        ["RULE_VIOLATION", "/", 1],
    ]);
    assert.deepEqual(rows(allRules.validate(parseOne("req = x\na = 9\nc = 2\nlist [\n    = 1\n]"))), [["RULE_VIOLATION", "/a", 2]]);
    // An explicit null is present for every rule and compares by value-model equality in memberOf.
    // The string members still report the null as WRONG_KIND; memberOf itself never errs on it.
    assert.deepEqual(rows(allRules.validate(parseOne("req = x\na ~\nc ~\nlist [\n    ~\n]"))), [
        ["WRONG_KIND", "/a", 2],
        ["WRONG_KIND", "/c", 3],
        ["WRONG_KIND", "/list[0]", 5],
    ]);
    assert.deepEqual(rows(allRules.validate(parseOne("req = x\na ~\nc ~\nlist [\n    = null\n]"))), [
        ["WRONG_KIND", "/a", 2],
        ["WRONG_KIND", "/c", 3],
        ["RULE_VIOLATION", "/a", 2],
    ]);
    // memberOf is skipped when the array member is not an array; that value's WRONG_KIND reports it.
    assert.deepEqual(rows(allRules.validate(parseOne("req = x\na = 1\nc = 1\nlist = 1"))), [["WRONG_KIND", "/list", 4]]);
});

test("explicit null: accepted only by null, any, and a kindUnion null alternative", () => {
    for (const type of ["string", "integer", "decimal", "boolean"]) {
        assert.deepEqual(rows(memberSchema(`type = ${type}`).validate(parseOne("v ~"))), [["WRONG_KIND", "/v", 1]], type);
    }
    assert.deepEqual(rows(memberSchema("type = map").validate(parseOne("v ~"))), [["WRONG_KIND", "/v", 1]]);
    assert.deepEqual(rows(memberSchema("type = array\nitems {\n    type = any\n}").validate(parseOne("v ~"))), [["WRONG_KIND", "/v", 1]]);
    assert.deepEqual(rows(memberSchema("type = taggedUnion\ndiscriminator = k\ncases {\n    x {\n        type = map\n        keys {\n            k {\n                type = string\n            }\n        }\n    }\n}").validate(parseOne("v ~"))), [["WRONG_KIND", "/v", 1]]);
    const nullNode = memberSchema("type = null");
    assert.deepEqual(rows(nullNode.validate(parseOne("v ~"))), []);
    for (const text of ["v = null", "v = ~", "v =", "v {\n}", "v [\n]"]) {
        assert.deepEqual(rows(nullNode.validate(parseOne(text))), [["WRONG_KIND", "/v", 1]], text);
    }
    assert.deepEqual(rows(memberSchema("type = any").validate(parseOne("v ~"))), []);
    assert.deepEqual(rows(memberSchema("type = kindUnion\nstring {\n    type = string\n}\nmap {\n    type = map\n}").validate(parseOne("v ~"))), [["WRONG_KIND", "/v", 1]]);
    // Present null satisfies a required member and counts for minKeys.
    const required = RiffleSchema.load("riffleSchema = 0.1.0\nroot {\n    type = map\n    minKeys = 1\n    keys {\n        v {\n            type = any\n        }\n    }\n}");
    assert.deepEqual(rows(required.validate(parseOne("v ~"))), []);
    assert.deepEqual(rows(required.validate(parseOne(""))), [["MISSING", "/v", 1], ["INVALID_SIZE", "/", 1]]);
});

test("taggedUnion selection: missing, non-string, and unknown discriminators", () => {
    const schema = memberSchema(
        "type = taggedUnion\ndiscriminator = shape\ncases {\n    circle {\n        type = map\n        keys {\n            shape {\n                type = string\n            }\n            radius {\n                type = decimal\n                min = 0\n            }\n        }\n    }\n}",
    );
    assert.deepEqual(rows(schema.validate(parseOne("v {\n    shape = circle\n    radius = 1\n}"))), []);
    assert.deepEqual(rows(schema.validate(parseOne("v {\n    radius = x\n}"))), [["MISSING", "/v/shape", 1]]);
    assert.deepEqual(rows(schema.validate(parseOne("v {\n    shape {\n    }\n}"))), [["WRONG_KIND", "/v/shape", 2]]);
    assert.deepEqual(rows(schema.validate(parseOne("v {\n    shape = square\n    radius = x\n}"))), [["NOT_ALLOWED", "/v/shape", 2]]);
    assert.deepEqual(rows(schema.validate(parseOne("v {\n    shape = circle\n    radius = -1\n    extra = 1\n}"))), [["OUT_OF_RANGE", "/v/radius", 3], ["UNKNOWN_KEY", "/v/extra", 4]]);
    assert.deepEqual(rows(schema.validate(parseOne("v = circle"))), [["WRONG_KIND", "/v", 1]]);
});

test("scalar constraints and their order", () => {
    const str = memberSchema("type = string\nminLength = 2\nmaxLength = 3\nnotBlank = true\npattern = [a-z ]*");
    assert.deepEqual(rows(str.validate(parseOne('v = " "'))), [["INVALID_LENGTH", "/v", 1], ["BLANK", "/v", 1]]);
    assert.deepEqual(rows(str.validate(parseOne("v = ABCD"))), [["INVALID_LENGTH", "/v", 1], ["PATTERN_MISMATCH", "/v", 1]]);
    assert.deepEqual(rows(str.validate(parseOne("v = 😀😀"))), [["PATTERN_MISMATCH", "/v", 1]], "length counts code points");
    assert.deepEqual(rows(str.validate(parseOne('v = "\t\t\t\t"'))), [["INVALID_LENGTH", "/v", 1], ["BLANK", "/v", 1], ["PATTERN_MISMATCH", "/v", 1]]);
    assert.deepEqual(rows(str.validate(parseOne('v = "\u00a0a"'))), [["PATTERN_MISMATCH", "/v", 1]], "only four characters are blank");
    const values = memberSchema("type = string\nvalues [\n    = a\n    = 1\n]");
    assert.deepEqual(rows(values.validate(parseOne("v = 1.0"))), [["NOT_ALLOWED", "/v", 1]]);
    const integer = memberSchema("type = integer\nmin = -5\nmax = 5");
    assert.deepEqual(rows(integer.validate(parseOne("v = 6"))), [["OUT_OF_RANGE", "/v", 1]]);
    assert.deepEqual(rows(integer.validate(parseOne("v = -6"))), [["OUT_OF_RANGE", "/v", 1]]);
    assert.deepEqual(rows(integer.validate(parseOne("v = 05"))), [["INVALID_FORMAT", "/v", 1]]);
    assert.deepEqual(rows(integer.validate(parseOne("v = 99999999999999999999"))), [["OUT_OF_RANGE", "/v", 1]]);
    const intValues = memberSchema("type = integer\nvalues [\n    = 0\n    = 7\n]");
    assert.deepEqual(rows(intValues.validate(parseOne("v = -0"))), []);
    assert.deepEqual(rows(intValues.validate(parseOne("v = 8"))), [["NOT_ALLOWED", "/v", 1]]);
    const decimal = memberSchema("type = decimal\nmin = 0\nmax = 1.5\nminExclusive = true");
    assert.deepEqual(rows(decimal.validate(parseOne("v = 0.0"))), [["OUT_OF_RANGE", "/v", 1]]);
    assert.deepEqual(rows(decimal.validate(parseOne("v = 1.50"))), []);
    assert.deepEqual(rows(decimal.validate(parseOne("v = 1.51"))), [["OUT_OF_RANGE", "/v", 1]]);
    assert.deepEqual(rows(decimal.validate(parseOne("v = 1e2147483649"))), [["OUT_OF_RANGE", "/v", 1]]);
    assert.deepEqual(rows(decimal.validate(parseOne("v = .5"))), [["INVALID_FORMAT", "/v", 1]]);
    const decValues = memberSchema("type = decimal\nvalues [\n    = 1\n]");
    assert.deepEqual(rows(decValues.validate(parseOne("v = 1.000"))), []);
    const boolean = memberSchema("type = boolean");
    assert.deepEqual(rows(boolean.validate(parseOne("v = True"))), [["INVALID_FORMAT", "/v", 1]]);
    assert.deepEqual(rows(boolean.validate(parseOne('v = "false"'))), []);
    assert.deepEqual(rows(boolean.validate(parseOne("v {\n}"))), [["WRONG_KIND", "/v", 1]]);
});

test("arrays and maps: sizes, unique, uniqueKey, keyPattern", () => {
    const sized = memberSchema("type = array\nminItems = 2\nmaxItems = 3\nitems {\n    type = integer\n}");
    assert.deepEqual(rows(sized.validate(parseOne("v [\n    = x\n]"))), [["INVALID_FORMAT", "/v[0]", 2], ["INVALID_SIZE", "/v", 1]]);
    assert.deepEqual(rows(sized.validate(parseOne("v [\n    = 1\n    = 2\n    = 3\n    = 4\n]"))), [["INVALID_SIZE", "/v", 1]]);
    const nulls = memberSchema("type = array\nunique = true\nitems {\n    type = any\n}");
    assert.deepEqual(rows(nulls.validate(parseOne("v [\n    ~\n    ~\n    ~\n    = x\n    = \"x\"\n]"))), [
        ["DUPLICATE", "/v[1]", 3],
        ["DUPLICATE", "/v[2]", 4],
        ["DUPLICATE", "/v[4]", 6],
    ]);
    const nestedMaps = memberSchema("type = array\nunique = true\nitems {\n    type = map\n    otherKeys {\n        type = any\n    }\n}");
    assert.deepEqual(rows(nestedMaps.validate(parseOne("v [\n    {\n        a = 1\n        b = 2\n    }\n    {\n        b = 2\n        a = 1\n    }\n]"))), [["DUPLICATE", "/v[1]", 6]]);
    const keyed = memberSchema("type = array\nuniqueKey = id\nitems {\n    type = map\n    keys {\n        id {\n            type = integer\n            optional = true\n        }\n    }\n    otherKeys {\n        type = any\n    }\n}");
    assert.deepEqual(
        rows(keyed.validate(parseOne("v [\n    {\n        id = 1\n    }\n    {\n        id = -0\n    }\n    {\n        id = 01\n    }\n    {\n        x = 1\n    }\n    {\n        id = 0\n    }\n    = scalar\n]"))),
        [
            ["INVALID_FORMAT", "/v[2]/id", 9],
            ["WRONG_KIND", "/v[5]", 17],
            ["DUPLICATE", "/v[4]", 14],
        ],
    );
    const keyedProblems = rows(keyed.validate(parseOne("v [\n    {\n        id = 1\n    }\n    {\n        id = -0\n    }\n    {\n        x = 1\n    }\n    {\n        id = 0\n    }\n]")));
    assert.deepEqual(keyedProblems, [["DUPLICATE", "/v[3]", 11]]);
    const anyKey = memberSchema("type = array\nuniqueKey = id\nitems {\n    type = map\n    otherKeys {\n        type = any\n    }\n}");
    assert.deepEqual(rows(anyKey.validate(parseOne("v [\n    {\n        id = 1\n    }\n    {\n        id = \"1\"\n    }\n    {\n        id ~\n    }\n    {\n        id ~\n    }\n]"))), [
        ["DUPLICATE", "/v[1]", 5],
        ["DUPLICATE", "/v[3]", 11],
    ]);
    const maps = memberSchema("type = map\nminKeys = 1\nmaxKeys = 2\nkeyPattern = [a-z]+\nkeys {\n    ID {\n        type = string\n        optional = true\n    }\n}\notherKeys {\n    type = integer\n}");
    assert.deepEqual(rows(maps.validate(parseOne("v {\n    ID = x\n    ok = 1\n    BAD = y\n}"))), [
        ["PATTERN_MISMATCH", "/v/BAD", 4],
        ["INVALID_FORMAT", "/v/BAD", 4],
        ["INVALID_SIZE", "/v", 1],
    ]);
    assert.deepEqual(rows(maps.validate(parseOne("v {\n}"))), [["INVALID_SIZE", "/v", 1]]);
});

test("references, recursion, and deep documents", () => {
    const tree = RiffleSchema.load(
        "riffleSchema = 0.1.0\ndefinitions {\n    node {\n        type = map\n        keys {\n            name {\n                type = string\n            }\n            children {\n                type = array\n                optional = true\n                items {\n                    type = ref\n                    definition = node\n                }\n            }\n        }\n    }\n}\nroot {\n    type = ref\n    definition = node\n}",
    );
    let text = "name = root\n";
    let indent = "";
    for (let i = 0; i < 120; i++) {
        text += `${indent}children [\n${indent}    {\n${indent}        name = n${i}\n`;
        indent += "        ";
    }
    for (let i = 119; i >= 0; i--) {
        indent = indent.slice(8);
        text += `${indent}    }\n${indent}]\n`;
    }
    const deep = parseOne(text);
    assert.deepEqual(tree.validate(deep), []);
    assert.deepEqual(rows(tree.validate(parseOne("children [\n    {\n    }\n]"))), [["MISSING", "/children[0]/name", 2], ["MISSING", "/name", 1]]);
    // A code-built tree deeper than the limit is an ordinary error, not a stack overflow.
    let chain: RiffleMap = new RiffleMap([["name", new RiffleString("leaf")]]);
    for (let i = 0; i < 50000; i++) {
        chain = new RiffleMap([["name", new RiffleString("x")], ["children", new RiffleArray([chain])]]);
    }
    assert.throws(() => tree.validate(chain), RiffleLimitError);
});

test("defaults: explicit operation only, insertion order, recursion, and null", () => {
    const schema = RiffleSchema.load(
        "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        name {\n            type = string\n        }\n        port {\n            type = integer\n            optional = true\n            default = 8080\n        }\n        tls {\n            type = map\n            optional = true\n            keys {\n                enabled {\n                    type = boolean\n                    optional = true\n                    default = false\n                }\n                ca {\n                    type = any\n                    optional = true\n                    default ~\n                }\n            }\n            default {\n            }\n        }\n        tags {\n            type = array\n            optional = true\n            items {\n                type = map\n                keys {\n                    weight {\n                        type = integer\n                        optional = true\n                        default = 1\n                    }\n                }\n            }\n        }\n    }\n}",
    );
    const input = parseOne("name = x\ntags [\n    {\n    }\n    {\n        weight = 5\n    }\n]");
    const before = writeOne(input);
    assert.deepEqual(schema.validate(input), []);
    assert.equal(writeOne(input), before, "validation inserts nothing");
    const filled = schema.applyDefaults(input);
    assert.equal(writeOne(input), before, "the input is not modified");
    assert.equal(
        writeOne(filled),
        "name = x\ntags [\n    {\n        weight = 1\n    }\n    {\n        weight = 5\n    }\n]\nport = 8080\ntls {\n    enabled = false\n    ca ~\n}\n",
    );
    assert.equal(filled.get("/port").location, undefined);
    assert.equal(filled.get("/port").path?.toString(), "/port");
    assert.equal(filled.get("/tls/ca").path?.toString(), "/tls/ca");
    assert.deepEqual(filled.get("/name").location, { line: 1, column: 8 });
    // Present values, including explicit null, are kept.
    const present = schema.applyDefaults(parseOne("name = x\nport = 1\ntls {\n    ca ~\n}"));
    assert.equal(writeOne(present), "name = x\nport = 1\ntls {\n    ca ~\n    enabled = false\n}\n");
    // Applying defaults again inserts nothing and gives an equal tree.
    assert.ok(schema.applyDefaults(filled).equals(filled));
    // A failing document gets problems and no tree.
    assert.throws(
        () => schema.applyDefaults(parseOne("port = x")),
        (error: unknown) => error instanceof RiffleValidationError && rows(error.problems).length === 2,
    );
    // Loading inserts nothing either.
    assert.ok(RiffleSchema.load(SERVICE_SCHEMA).document.equals(parseOne(SERVICE_SCHEMA)));
});

test("defaults respect the nesting limit and never recurse forever", () => {
    const recursive = RiffleSchema.load(
        "riffleSchema = 0.1.0\ndefinitions {\n    box {\n        type = map\n        keys {\n            inner {\n                type = ref\n                definition = box\n                optional = true\n                default {\n                }\n            }\n        }\n    }\n}\nroot {\n    type = ref\n    definition = box\n}",
    );
    assert.throws(() => recursive.applyDefaults(parseOne("")), RiffleLimitError);
    const shallow = RiffleSchema.load(
        "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = map\n            optional = true\n            default {\n            }\n        }\n    }\n}",
        { maxDepth: 4 },
    );
    assert.equal(writeOne(shallow.applyDefaults(parseOne(""))), "a {\n}\n");
    assert.throws(() => shallow.validate(parseOne("a {\n    b {\n        c {\n            d {\n                e {\n                }\n            }\n        }\n    }\n}")), RiffleLimitError);
    assert.throws(() => RiffleSchema.load(SERVICE_SCHEMA, { maxDepth: 2 }), RiffleParseError);
    assert.throws(() => RiffleSchema.fromDocument(parseOne(SERVICE_SCHEMA), { maxDepth: 2 }), RiffleLimitError);
    assert.throws(() => RiffleSchema.load(SERVICE_SCHEMA, { maxDepth: 999 }), RiffleConfigurationError);
});

test("kindUnion and taggedUnion selection during defaults", () => {
    const schema = memberSchema(
        "type = kindUnion\nmap {\n    type = taggedUnion\n    discriminator = kind\n    cases {\n        a {\n            type = map\n            keys {\n                kind {\n                    type = string\n                }\n                x {\n                    type = string\n                    optional = true\n                    default = fromA\n                }\n            }\n        }\n    }\n}\nnull {\n    type = null\n}\narray {\n    type = array\n    items {\n        type = map\n        keys {\n            y {\n                type = string\n                optional = true\n                default = fromArray\n            }\n        }\n    }\n}",
    );
    assert.equal(writeOne(schema.applyDefaults(parseOne("v {\n    kind = a\n}"))), "v {\n    kind = a\n    x = fromA\n}\n");
    assert.equal(writeOne(schema.applyDefaults(parseOne("v [\n    {\n    }\n]"))), "v [\n    {\n        y = fromArray\n    }\n]\n");
    assert.equal(writeOne(schema.applyDefaults(parseOne("v ~"))), "v ~\n");
});

test("problems never contain data values", () => {
    const secret = "TOPSECRET";
    const schema = RiffleSchema.load(SERVICE_SCHEMA);
    const problems = schema.validate(parseOne(`port = ${secret}\nurl = ${secret}\ncommand = ${secret}\nenv {\n    lower = ${secret}\n}\nextra = ${secret}\n`));
    assert.ok(problems.length > 0);
    for (const problem of problems) {
        assert.ok(!problem.reason.includes(secret) && !problem.toString().includes(secret), problem.toString());
    }
    const allowed = memberSchema("type = string\nvalues [\n    = a\n]");
    for (const problem of allowed.validate(parseOne(`v = ${secret}`))) {
        assert.ok(!problem.toString().includes(secret));
    }
    try {
        parseWithSchema(`port = ${secret}`, schema);
        assert.fail("expected a validation error");
    } catch (error) {
        assert.ok(error instanceof RiffleValidationError);
        assert.ok(!error.message.includes(secret));
        assert.match(error.message, /\(and 1 more problems\)$/);
    }
});

test("validation is repeatable and never mutates the schema or the document", () => {
    const schema = RiffleSchema.load(SERVICE_SCHEMA);
    assert.ok(Object.isFrozen(schema));
    const document = parseOne("port = 0\nenv {\n    bad = 1\n}\n");
    const first = schema.validate(document).map(String);
    const results = Array.from({ length: 50 }, () => schema.validate(document).map(String));
    for (const result of results) {
        assert.deepEqual(result, first);
    }
    assert.ok(Object.isFrozen(schema.validate(document)[0]));
    assert.equal(writeOne(document), "port = 0\nenv {\n    bad = 1\n}\n");
    // Interleaved use of two schemas gives the same results as separate use.
    const other = RiffleSchema.load(META_SCHEMA_TEXT);
    for (let i = 0; i < 10; i++) {
        assert.deepEqual(schema.validate(document).map(String), first);
        assert.deepEqual(other.validate(parseOne(SERVICE_SCHEMA)), []);
    }
});

test("pathological patterns inside a schema validate in linear time", () => {
    const schema = memberSchema("type = string\npattern = (a+)+b");
    const start = Date.now();
    const problems = schema.validate(new RiffleMap([["v", new RiffleString("a".repeat(100000))]]));
    assert.deepEqual(rows(problems), [["PATTERN_MISMATCH", "/v", undefined]]);
    assert.ok(Date.now() - start < 10000);
});

test("validating values built in code: paths without locations", () => {
    const schema = RiffleSchema.load(SERVICE_SCHEMA);
    const built = new RiffleMap([["port", new RiffleString("0")], ["env", new RiffleMap([["x", new RiffleNull()]])]]);
    assert.deepEqual(rows(schema.validate(built)), [
        ["OUT_OF_RANGE", "/port", undefined],
        ["PATTERN_MISMATCH", "/env/x", undefined],
        ["WRONG_KIND", "/env/x", undefined],
        ["MISSING", "/name", undefined],
    ]);
    // A parsed subtree reports paths from where it begins.
    const env = memberSchema("type = map\notherKeys {\n    type = integer\n}");
    const doc = parseOne("outer {\n    v {\n        a = x\n    }\n}");
    assert.deepEqual(rows(env.validate(doc.get("/outer").asMap())), [["INVALID_FORMAT", "/outer/v/a", 3]]);
    assert.throws(() => schema.validate("x" as unknown as RiffleMap));
});

test("loading entry points and their failures", () => {
    assert.throws(() => RiffleSchema.load("riffleSchema = 0.1.0\n---\nroot {\n}"), RiffleDocumentCountError);
    assert.throws(() => RiffleSchema.load("riffleSchema = 0.1.0\nroot {"), RiffleParseError);
    assert.throws(() => RiffleSchema.fromDocument("x" as unknown as RiffleMap));
    // The constructor cannot be used to skip the three load phases, even from plain JavaScript.
    const Unchecked = RiffleSchema as unknown as new (...args: unknown[]) => RiffleSchema;
    assert.throws(() => new Unchecked(parseOne("root {\n    type = string\n}"), 256), /RiffleSchema\.load/);
    const fromBytes = RiffleSchema.load(new TextEncoder().encode(SERVICE_SCHEMA));
    assert.deepEqual(fromBytes.validate(parseOne("name = x")), []);
    try {
        RiffleSchema.load("riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = nope\n        }\n        b {\n            type = string\n            bogus = 1\n        }\n    }\n}");
        assert.fail("expected a schema error");
    } catch (error) {
        assert.ok(error instanceof RiffleSchemaError);
        assert.equal(error.problems.length, 2);
        assert.match(error.message, /^NOT_ALLOWED at \/root\/keys\/a\/type .* \(and 1 more problems\)$/);
        assert.ok(Object.isFrozen(error.problems));
    }
    assert.equal(parseWithSchema("name = x", RiffleSchema.load(SERVICE_SCHEMA)).get("/name").asString(), "x");
});

test("stream validation and stream defaults", () => {
    const service = RiffleSchema.load(SERVICE_SCHEMA);
    const open = RiffleSchema.load("riffleSchema = 0.1.0\nroot {\n    type = map\n    otherKeys {\n        type = any\n    }\n}");
    const documents = parse("name = a\n---\nport = 0\n---\nanything = 1");
    const problems = validateDocuments(documents, [service, service, open]);
    assert.deepEqual(
        problems.map((p) => [p.document, p.category, p.path.toString(), p.location?.line]),
        [
            [1, "OUT_OF_RANGE", "/port", 3],
            [1, "MISSING", "/name", 2],
        ],
    );
    assert.ok(problems[0] instanceof DocumentProblem);
    assert.match(problems[0]!.toString(), /^document 1: OUT_OF_RANGE at \/port/);
    assert.equal(validateDocuments(documents, (i) => (i === 1 ? open : i === 0 ? service : open)).length, 0);
    assert.equal(validateDocuments(documents, service).length, 4);
    assert.throws(() => validateDocuments(documents, [service]), RiffleConfigurationError);
    assert.throws(() => validateDocuments(documents, [service, service, undefined as unknown as RiffleSchema]), RiffleConfigurationError);
    assert.throws(() => validateDocuments(documents, () => undefined), RiffleConfigurationError);
    assert.throws(() => validateDocuments(documents, "x" as unknown as RiffleSchema), RiffleConfigurationError);
    // Stream defaults are atomic.
    assert.throws(
        () => applyDefaultsDocuments(documents, service),
        (error: unknown) => error instanceof RiffleStreamValidationError && error.problems.length === 4,
    );
    const filled = applyDefaultsDocuments(parse("name = a\n---\nname = b\nport = 1"), service);
    assert.equal(write(filled), "---\nname = a\nport = 8080\n---\nname = b\nport = 1\n");
});

test("schema edge paths: unresolved references are reported once and skipped elsewhere", () => {
    const cases: [string, Row[]][] = [
        // A root that is an unresolved ref: only UNKNOWN_DEFINITION, no INVALID_ROOT.
        ["riffleSchema = 0.1.0\nroot {\n    type = ref\n    definition = nowhere\n}", [["UNKNOWN_DEFINITION", "/root/type"]]],
        // A pure ref cycle at the root: INVALID_ROOT is skipped; the cycle is reported once.
        [
            "riffleSchema = 0.1.0\ndefinitions {\n    a {\n        type = ref\n        definition = b\n    }\n    b {\n        type = ref\n        definition = a\n    }\n}\nroot {\n    type = ref\n    definition = a\n}",
            [["CIRCULAR_DEFINITION", "/definitions/a/type"]],
        ],
        // A taggedUnion case and a kindUnion alternative that reference nothing.
        [
            "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        t {\n            type = taggedUnion\n            discriminator = k\n            cases {\n                x {\n                    type = ref\n                    definition = nowhere\n                }\n            }\n        }\n        u {\n            type = kindUnion\n            string {\n                type = string\n            }\n            map {\n                type = ref\n                definition = nowhere\n            }\n        }\n    }\n}",
            [["UNKNOWN_DEFINITION", "/root/keys/t/cases/x/type"], ["UNKNOWN_DEFINITION", "/root/keys/u/map/type"]],
        ],
        // memberOf operands that reference nothing are left to the ref check.
        [
            "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = ref\n            definition = nowhere\n            optional = true\n        }\n        b {\n            type = array\n            optional = true\n            items {\n                type = ref\n                definition = alsoNowhere\n            }\n        }\n    }\n    rules [\n        {\n            rule = memberOf\n            key = a\n            array = b\n        }\n    ]\n}",
            [["UNKNOWN_DEFINITION", "/root/keys/a/type"], ["UNKNOWN_DEFINITION", "/root/keys/b/items/type"]],
        ],
        // A default is not checked when its node reaches an unusable union alternative or case.
        [
            "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = kindUnion\n            string {\n                type = string\n            }\n            null {\n                type = string\n            }\n            optional = true\n            default = 1\n        }\n        b {\n            type = taggedUnion\n            discriminator = k\n            cases {\n                x {\n                    type = string\n                }\n            }\n            optional = true\n            default = 1\n        }\n    }\n}",
            [["INVALID_CONSTRAINT", "/root/keys/a/null"], ["INVALID_CONSTRAINT", "/root/keys/b/cases/x"]],
        ],
        // The first ref naming a cycle member may sit at a consuming position, even inside arrays' siblings.
        [
            "riffleSchema = 0.1.0\ndefinitions {\n    a {\n        type = taggedUnion\n        discriminator = k\n        description = first\n        cases {\n            x {\n                type = map\n                keys {\n                    k {\n                        type = string\n                        values [\n                            = x\n                        ]\n                    }\n                    deep {\n                        type = ref\n                        definition = a\n                        optional = true\n                    }\n                }\n            }\n            y {\n                type = ref\n                definition = a\n            }\n        }\n    }\n}\nroot {\n    type = ref\n    definition = a\n}",
            [["INVALID_CONSTRAINT", "/definitions/a/cases/y"], ["CIRCULAR_DEFINITION", "/definitions/a/cases/x/keys/deep/type"]],
        ],
    ];
    for (const [text, expected] of cases) {
        assert.deepEqual(rows(loadProblems(text), false), expected, text);
    }
});

test("schema edge paths: defaults checked through patterns, unions, arrays, and refs", () => {
    const base = (member: string, defs = ""): string => `riffleSchema = 0.1.0\n${defs}root {\n    type = map\n    keys {\n        a {\n${member.split("\n").map((l) => "            " + l).join("\n")}\n            optional = true\n        }\n    }\n}`;
    assert.deepEqual(rows(loadProblems(base("type = string\npattern = [a-z]+\ndefault = abc"))), []);
    assert.deepEqual(rows(loadProblems(base("type = string\npattern = [a-z]+\ndefault = ABC")), false), [["INVALID_DEFAULT", "/root/keys/a/default"]]);
    // An invalid pattern is reported once and constrains nothing while the default is checked.
    assert.deepEqual(rows(loadProblems(base("type = string\npattern = (\ndefault = ABC")), false), [["INVALID_PATTERN", "/root/keys/a/pattern"]]);
    const union = base("type = kindUnion\nstring {\n    type = integer\n}\narray {\n    type = array\n    items {\n        type = ref\n        definition = item\n    }\n}\ndefault [\n    {\n        k = x\n    }\n]", "definitions {\n    item {\n        type = taggedUnion\n        discriminator = k\n        cases {\n            x {\n                type = map\n                keys {\n                    k {\n                        type = string\n                    }\n                    n {\n                        type = string\n                        optional = true\n                        default = filled\n                    }\n                }\n            }\n        }\n    }\n}\n");
    const schema = RiffleSchema.load(union);
    assert.equal(writeOne(schema.applyDefaults(parseOne(""))), "a [\n    {\n        k = x\n        n = filled\n    }\n]\n");
    assert.equal(schema.applyDefaults(parseOne("")).get("/a[0]/n").path?.toString(), "/a[0]/n");
    assert.deepEqual(rows(loadProblems(union.replace("        k = x\n", "        k = y\n")), false), [["INVALID_DEFAULT", "/root/keys/a/default"]]);
    assert.deepEqual(rows(loadProblems(base("type = map\notherKeys {\n    type = integer\n}\ndefault {\n    x = notInt\n}")), false), [["INVALID_DEFAULT", "/root/keys/a/default"]]);
    // Defaults are not filled below `any`, and a value of another kind is returned unchanged.
    const anyNode = RiffleSchema.load(base("type = any\ndefault {\n}"));
    assert.equal(writeOne(anyNode.applyDefaults(parseOne("a [\n]"))), "a [\n]\n");
});

test("schema edge paths: uniqueKey through unions and undeclared members", () => {
    const viaUnion = memberSchema(
        "type = array\nuniqueKey = id\nitems {\n    type = kindUnion\n    string {\n        type = string\n    }\n    map {\n        type = taggedUnion\n        discriminator = kind\n        cases {\n            num {\n                type = map\n                keys {\n                    kind {\n                        type = string\n                    }\n                    id {\n                        type = decimal\n                    }\n                }\n            }\n            text {\n                type = map\n                keys {\n                    kind {\n                        type = string\n                    }\n                    id {\n                        type = string\n                    }\n                }\n            }\n        }\n    }\n}",
    );
    const doc = (body: string): RiffleMap => parseOne(`v [\n${body}\n]`);
    // 1 and 1.0 are equal decimals; a text "1" never equals a decimal; a string element is skipped.
    assert.deepEqual(
        rows(viaUnion.validate(doc("    {\n        kind = num\n        id = 1\n    }\n    {\n        kind = num\n        id = 1.0\n    }\n    {\n        kind = text\n        id = 1\n    }\n    = plain"))),
        [["DUPLICATE", "/v[1]", 6]],
    );
    // An element whose discriminator selects no case is reported, and compares by value-model equality.
    assert.deepEqual(
        rows(viaUnion.validate(doc("    {\n        kind = other\n        id = 1\n    }\n    {\n        kind = other\n        id = 1\n    }"))),
        [["NOT_ALLOWED", "/v[0]/kind", 3], ["NOT_ALLOWED", "/v[1]/kind", 7], ["DUPLICATE", "/v[1]", 6]],
    );
    const noMapAlternative = memberSchema("type = array\nuniqueKey = id\nitems {\n    type = kindUnion\n    string {\n        type = string\n    }\n    array {\n        type = array\n        items {\n            type = any\n        }\n    }\n}");
    assert.deepEqual(rows(noMapAlternative.validate(doc("    = a\n    [\n    ]"))), []);
    const anyItems = memberSchema("type = array\nuniqueKey = id\nitems {\n    type = any\n}");
    assert.deepEqual(
        rows(anyItems.validate(doc("    {\n        id [\n            = 1\n        ]\n    }\n    {\n        id [\n            = 1\n        ]\n    }"))),
        [["DUPLICATE", "/v[1]", 7]],
    );
    const closed = memberSchema("type = array\nuniqueKey = id\nitems {\n    type = map\n    keys {\n        other {\n            type = string\n            optional = true\n        }\n    }\n}");
    assert.deepEqual(rows(closed.validate(doc("    {\n        id = 1\n    }\n    {\n        id = 1\n    }"))), [
        ["UNKNOWN_KEY", "/v[0]/id", 3],
        ["UNKNOWN_KEY", "/v[1]/id", 6],
        ["DUPLICATE", "/v[1]", 5],
    ]);
    // unique over arrays compares by value-model equality.
    const arrays = memberSchema("type = array\nunique = true\nitems {\n    type = array\n    items {\n        type = string\n    }\n}");
    assert.deepEqual(rows(arrays.validate(doc("    [\n        = a\n    ]\n    [\n        = a\n    ]\n    [\n        = b\n    ]"))), [["DUPLICATE", "/v[1]", 5]]);
});
