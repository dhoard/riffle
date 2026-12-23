using System.Diagnostics;
using System.Globalization;
using System.Text;
using Xunit;

namespace Riffle.Tests;

public sealed class SchemaBehaviorTests
{
    private const string SimpleMapSchema = """
        riffleSchema = 0.1.0
        root {
            type = map
        }
        """;

    private const string DefaultsSchema = """
        riffleSchema = 0.1.0
        root {
            type = map
            keys {
                name {
                    type = string
                }
                count {
                    type = integer
                    optional = true
                    default = 5
                }
                tags {
                    type = array
                    optional = true
                    default [
                        = a
                        = b
                    ]
                    items {
                        type = string
                    }
                }
                nested {
                    type = map
                    optional = true
                    default {
                        inner = x
                    }
                    keys {
                        inner {
                            type = string
                            optional = true
                            default = y
                        }
                    }
                }
                missing {
                    type = string
                    optional = true
                }
            }
        }
        """;

    private const string RecursiveDefaultSchema = """
        riffleSchema = 0.1.0
        definitions {
            node {
                type = map
                keys {
                    next {
                        type = ref
                        definition = node
                        optional = true
                        default {
                        }
                    }
                }
            }
        }
        root {
            type = map
            keys {
                next {
                    type = ref
                    definition = node
                    optional = true
                    default {
                    }
                }
            }
        }
        """;

    private static KeyValuePair<string, RiffleValue> K(string key, RiffleValue value) => new(key, value);

    private static RiffleMap HarnessSchema(string pattern)
    {
        RiffleMap value = new(
        [
            K("type", new RiffleString("string")),
            K("pattern", new RiffleString(pattern)),
        ]);
        RiffleMap root = new(
        [
            K("type", new RiffleString("map")),
            K("keys", new RiffleMap([K("value", value)])),
        ]);
        return new RiffleMap(
        [
            K("riffleSchema", new RiffleString("0.1.0")),
            K("root", root),
        ]);
    }

    [Fact]
    public void SchemaLoadingPhasesAndValidation()
    {
        RiffleSchema fromText = RiffleSchema.Load(SimpleMapSchema);
        RiffleSchema fromBytes = RiffleSchema.Load(Encoding.UTF8.GetBytes(SimpleMapSchema));
        Assert.True(RiffleValue.ValuesEqual(fromText.Document, fromBytes.Document));
        Assert.True(RiffleValue.ValuesEqual(
            fromText.Document,
            RiffleSchema.FromDocument(RiffleCodec.ParseOne(SimpleMapSchema)).Document));

        Assert.Throws<ArgumentNullException>(() => RiffleSchema.Load((string)null!));
        Assert.Throws<ArgumentNullException>(() => RiffleSchema.FromDocument(null!));
        RiffleDocumentCountException countError = Assert.Throws<RiffleDocumentCountException>(() =>
            RiffleSchema.Load(SimpleMapSchema + "\n---\n" + SimpleMapSchema));
        Assert.Equal(2, countError.Count);
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            RiffleSchema.Load(SimpleMapSchema, new RiffleOptions { MaxDepth = 300 }));

        RiffleSchemaException missingVersion = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.FromDocument(new RiffleMap([K("root", new RiffleMap([K("type", new RiffleString("map"))]))])));
        Problem versionProblem = Assert.Single(missingVersion.Problems);
        Assert.Equal(ProblemCategory.MISSING, versionProblem.Category);
        Assert.Equal("/riffleSchema", versionProblem.Path.ToString());
        Assert.Contains("riffleSchema", missingVersion.Message, StringComparison.Ordinal);
        Assert.DoesNotContain("line ", versionProblem.ToString(), StringComparison.Ordinal);
        Assert.Equal("no problems", RiffleSchemaException.Summarize(Array.Empty<Problem>()));

        RiffleSchemaException wrongVersion = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("riffleSchema = 0.2.0\nroot {\n    type = map\n}\n"));
        Assert.Equal(ProblemCategory.UNSUPPORTED_VERSION, Assert.Single(wrongVersion.Problems).Category);
        Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("riffleSchema ~\nroot {\n    type = map\n}\n"));

        RiffleSchemaException missingFirst = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("root {\n    type = map\n    unknown = x\n}\n"));
        Assert.Equal(ProblemCategory.MISSING, Assert.Single(missingFirst.Problems).Category);

        RiffleSchemaException structural = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    frobnicate = yes
                }
                """));
        Assert.Contains(structural.Problems, problem =>
            problem.Category == ProblemCategory.UNKNOWN_KEY &&
            problem.Path.ToString() == "/root/frobnicate");
        Assert.Equal(ProblemCategory.UNKNOWN_KEY, structural.Problems[0].Category);

        RiffleSchemaException ordered = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    bogus = x
                    keys {
                        a {
                            type = string
                            bogus = x
                        }
                        b {
                            type = string
                            bogus = y
                        }
                    }
                }
                """));
        Assert.Equal(ProblemCategory.UNKNOWN_KEY, ordered.Problems[0].Category);
        Assert.Equal("/root/bogus", ordered.Problems[0].Path.ToString());
        Assert.Equal(ProblemCategory.UNKNOWN_KEY, ordered.Problems[1].Category);
        Assert.Equal("/root/keys/a/bogus", ordered.Problems[1].Path.ToString());
        Assert.Equal(ProblemCategory.UNKNOWN_KEY, ordered.Problems[2].Category);
        Assert.Equal("/root/keys/b/bogus", ordered.Problems[2].Path.ToString());

        RiffleSchemaException semantic = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    keys {
                        a {
                            type = string
                            default = x
                        }
                    }
                }
                """));
        Assert.Equal(ProblemCategory.INVALID_CONSTRAINT, semantic.Problems[0].Category);
        Assert.Equal("/root/keys/a", semantic.Problems[0].Path.ToString());

        Assert.Throws<ArgumentNullException>(() => fromText.Validate(null!));
        Assert.Throws<ArgumentNullException>(() => fromText.ApplyDefaults(null!));
        IReadOnlyList<Problem> unknown = fromText.Validate(RiffleCodec.ParseOne("a = x\n"));
        Assert.Equal(ProblemCategory.UNKNOWN_KEY, Assert.Single(unknown).Category);
        Assert.Equal("/a", unknown[0].Path.ToString());
    }

    [Fact]
    public void RecursionRulesUnionsAndNullBehavior()
    {
        const string recursive = """
            riffleSchema = 0.1.0
            definitions {
                node {
                    type = map
                    keys {
                        next {
                            type = ref
                            definition = node
                            optional = true
                        }
                        value {
                            type = string
                            optional = true
                        }
                    }
                }
            }
            root {
                type = ref
                definition = node
            }
            """;
        RiffleSchema tree = RiffleSchema.Load(recursive);
        Assert.Empty(tree.Validate(RiffleCodec.ParseOne("next {\n    next {\n        value = x\n    }\n}\n")));
        IReadOnlyList<Problem> wrongTree = tree.Validate(RiffleCodec.ParseOne("next ~\n"));
        Assert.Equal(ProblemCategory.WRONG_KIND, Assert.Single(wrongTree).Category);
        Assert.Equal("/next", wrongTree[0].Path.ToString());

        RiffleSchemaException unused = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("""
                riffleSchema = 0.1.0
                definitions {
                    used {
                        type = string
                    }
                    unused {
                        type = string
                    }
                }
                root {
                    type = map
                    keys {
                        a {
                            type = ref
                            definition = used
                        }
                    }
                }
                """));
        Problem unusedProblem = Assert.Single(unused.Problems);
        Assert.Equal(ProblemCategory.UNUSED_DEFINITION, unusedProblem.Category);
        Assert.Equal("/definitions/unused", unusedProblem.Path.ToString());
        Assert.Contains("unused", unusedProblem.Reason, StringComparison.Ordinal);

        RiffleSchemaException circular = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("""
                riffleSchema = 0.1.0
                definitions {
                    a {
                        type = ref
                        definition = b
                    }
                    b {
                        type = ref
                        definition = a
                    }
                }
                root {
                    type = map
                }
                """));
        Assert.Contains(circular.Problems, problem => problem.Category == ProblemCategory.CIRCULAR_DEFINITION);
        Assert.Contains(circular.Problems, problem => problem.Category == ProblemCategory.UNUSED_DEFINITION);

        const string kindUnionSchema = """
            riffleSchema = 0.1.0
            root {
                type = map
                keys {
                    value {
                        type = kindUnion
                        string {
                            type = string
                        }
                        null {
                            type = null
                        }
                    }
                    nullable {
                        type = null
                        optional = true
                    }
                    any {
                        type = any
                        optional = true
                    }
                }
            }
            """;
        RiffleSchema kindUnion = RiffleSchema.Load(kindUnionSchema);
        Assert.Empty(kindUnion.Validate(RiffleCodec.ParseOne("value = x\n")));
        Assert.Empty(kindUnion.Validate(RiffleCodec.ParseOne("value ~\n")));
        Assert.Empty(kindUnion.Validate(RiffleCodec.ParseOne("value = x\nnullable ~\nany {\n}\n")));
        Assert.Empty(kindUnion.Validate(RiffleCodec.ParseOne("value = x\nany [\n    ~\n]\n")));
        IReadOnlyList<Problem> noAlternative = kindUnion.Validate(RiffleCodec.ParseOne("value {\n}\n"));
        Assert.Equal(ProblemCategory.WRONG_KIND, Assert.Single(noAlternative).Category);
        Assert.Equal("/value", noAlternative[0].Path.ToString());
        IReadOnlyList<Problem> missingRequired = kindUnion.Validate(RiffleCodec.ParseOne("nullable ~\n"));
        Assert.Equal(ProblemCategory.MISSING, Assert.Single(missingRequired).Category);
        Assert.Equal("/value", missingRequired[0].Path.ToString());
        IReadOnlyList<Problem> nullForNull = kindUnion.Validate(RiffleCodec.ParseOne("value = x\nnullable = y\n"));
        Assert.Equal(ProblemCategory.WRONG_KIND, Assert.Single(nullForNull).Category);
        Assert.Equal("/nullable", nullForNull[0].Path.ToString());

        RiffleSchemaException badUnion = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    keys {
                        value {
                            type = kindUnion
                            string {
                                type = map
                            }
                            null {
                                type = null
                            }
                        }
                    }
                }
                """));
        Assert.Contains(badUnion.Problems, problem =>
            problem.Category == ProblemCategory.INVALID_CONSTRAINT &&
            problem.Path.ToString() == "/root/keys/value/string");

        const string taggedSchema = """
            riffleSchema = 0.1.0
            root {
                type = map
                keys {
                    payload {
                        type = taggedUnion
                        discriminator = kind
                        cases {
                            one {
                                type = map
                                keys {
                                    kind {
                                        type = string
                                        values [
                                            = one
                                        ]
                                    }
                                    n {
                                        type = integer
                                        optional = true
                                    }
                                }
                            }
                            two {
                                type = map
                                keys {
                                    kind {
                                        type = string
                                        values [
                                            = two
                                        ]
                                    }
                                    s {
                                        type = string
                                        optional = true
                                    }
                                }
                            }
                        }
                    }
                }
            }
            """;
        RiffleSchema tagged = RiffleSchema.Load(taggedSchema);
        Assert.Empty(tagged.Validate(RiffleCodec.ParseOne("payload {\n    kind = one\n    n = 5\n}\n")));
        IReadOnlyList<Problem> missingTag = tagged.Validate(RiffleCodec.ParseOne("payload {\n    n = 5\n}\n"));
        Assert.Equal(ProblemCategory.MISSING, Assert.Single(missingTag).Category);
        Assert.Equal("/payload/kind", missingTag[0].Path.ToString());
        IReadOnlyList<Problem> nullTag = tagged.Validate(RiffleCodec.ParseOne("payload {\n    kind ~\n}\n"));
        Assert.Equal(ProblemCategory.WRONG_KIND, Assert.Single(nullTag).Category);
        Assert.Equal("/payload/kind", nullTag[0].Path.ToString());
        IReadOnlyList<Problem> badTag = tagged.Validate(RiffleCodec.ParseOne("payload {\n    kind = three\n}\n"));
        Assert.Equal(ProblemCategory.NOT_ALLOWED, Assert.Single(badTag).Category);
        Assert.Equal("/payload/kind", badTag[0].Path.ToString());
        IReadOnlyList<Problem> wrongMember = tagged.Validate(RiffleCodec.ParseOne("payload {\n    kind = one\n    n = x\n}\n"));
        Assert.Equal(ProblemCategory.INVALID_FORMAT, Assert.Single(wrongMember).Category);
        Assert.Equal("/payload/n", wrongMember[0].Path.ToString());
        IReadOnlyList<Problem> notMap = tagged.Validate(RiffleCodec.ParseOne("payload = x\n"));
        Assert.Equal(ProblemCategory.WRONG_KIND, Assert.Single(notMap).Category);
        Assert.Equal("/payload", notMap[0].Path.ToString());

        RiffleSchemaException badTagged = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    keys {
                        payload {
                            type = taggedUnion
                            discriminator = kind
                            cases {
                                one {
                                    type = map
                                    keys {
                                        kind {
                                            type = string
                                            optional = true
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                """));
        Assert.Contains(badTagged.Problems, problem =>
            problem.Category == ProblemCategory.INVALID_CONSTRAINT &&
            problem.Path.ToString() == "/root/keys/payload/cases/one");
    }

    [Fact]
    public void ComparisonKeysRulesAndUniqueBehavior()
    {
        const string schemaText = """
            riffleSchema = 0.1.0
            root {
                type = map
                keys {
                    mode {
                        type = string
                        values [
                            = one
                            = two
                        ]
                    }
                    integers {
                        type = array
                        optional = true
                        unique = true
                        items {
                            type = integer
                        }
                    }
                    decimals {
                        type = array
                        optional = true
                        unique = true
                        items {
                            type = decimal
                        }
                    }
                    texts {
                        type = array
                        optional = true
                        unique = true
                        items {
                            type = string
                        }
                    }
                    code {
                        type = decimal
                        optional = true
                    }
                    codes {
                        type = array
                        optional = true
                        items {
                            type = decimal
                        }
                    }
                    elements {
                        type = array
                        optional = true
                        uniqueKey = key
                        items {
                            type = map
                            keys {
                                key {
                                    type = string
                                    optional = true
                                }
                            }
                        }
                    }
                    nulls {
                        type = array
                        optional = true
                        unique = true
                        items {
                            type = kindUnion
                            string {
                                type = string
                            }
                            null {
                                type = null
                            }
                        }
                    }
                }
                rules [
                    {
                        rule = memberOf
                        key = code
                        array = codes
                    }
                ]
            }
            """;
        RiffleSchema schema = RiffleSchema.Load(schemaText);
        Assert.Empty(schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            integers [
                = 1
            ]
            decimals [
                = 1.5
            ]
            """)));

        IReadOnlyList<Problem> duplicateDecimals = schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            decimals [
                = 1.5
                = 1.50
            ]
            """));
        Assert.Equal(ProblemCategory.DUPLICATE, Assert.Single(duplicateDecimals).Category);
        Assert.Equal("/decimals[1]", duplicateDecimals[0].Path.ToString());

        IReadOnlyList<Problem> duplicateIntegers = schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            integers [
                = 1
                = 1
            ]
            """));
        Assert.Equal(ProblemCategory.DUPLICATE, Assert.Single(duplicateIntegers).Category);
        Assert.Equal("/integers[1]", duplicateIntegers[0].Path.ToString());

        IReadOnlyList<Problem> rawFallback = schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            integers [
                = 01
                = 01
            ]
            """));
        Assert.Equal(2, rawFallback.Count(problem => problem.Category == ProblemCategory.INVALID_FORMAT));
        Assert.Equal(ProblemCategory.DUPLICATE, rawFallback[^1].Category);
        Assert.Equal("/integers[1]", rawFallback[^1].Path.ToString());

        IReadOnlyList<Problem> duplicateTexts = schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            texts [
                = a
                = a
            ]
            """));
        Assert.Equal(ProblemCategory.DUPLICATE, Assert.Single(duplicateTexts).Category);
        Assert.Equal("/texts[1]", duplicateTexts[0].Path.ToString());

        IReadOnlyList<Problem> caseSensitive = schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            texts [
                = a
                = A
            ]
            """));
        Assert.Empty(caseSensitive);

        IReadOnlyList<Problem> ruleOk = schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            code = 1.50
            codes [
                = 15e-1
            ]
            """));
        Assert.Empty(ruleOk);
        IReadOnlyList<Problem> ruleBad = schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            code = 1.50
            codes [
                = 1.49
            ]
            """));
        Assert.Equal(ProblemCategory.RULE_VIOLATION, Assert.Single(ruleBad).Category);
        Assert.Equal("/code", ruleBad[0].Path.ToString());

        IReadOnlyList<Problem> missingMemberRule = schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            code = 1.50
            """));
        Assert.Empty(missingMemberRule);

        IReadOnlyList<Problem> duplicateKeyMember = schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            elements [
                {
                    key = same
                }
                {
                    key = same
                }
            ]
            """));
        Assert.Equal(ProblemCategory.DUPLICATE, Assert.Single(duplicateKeyMember).Category);
        Assert.Equal("/elements[1]", duplicateKeyMember[0].Path.ToString());

        IReadOnlyList<Problem> nullDuplicates = schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            nulls [
                ~
                ~
            ]
            """));
        Assert.Equal(ProblemCategory.DUPLICATE, Assert.Single(nullDuplicates).Category);
        Assert.Equal("/nulls[1]", nullDuplicates[0].Path.ToString());

        IReadOnlyList<Problem> elementsNullKey = schema.Validate(RiffleCodec.ParseOne("""
            mode = one
            elements [
                {
                    key ~
                }
                {
                    key ~
                }
            ]
            """));
        Assert.Equal(2, elementsNullKey.Count(problem => problem.Category == ProblemCategory.WRONG_KIND));
        Assert.Equal(ProblemCategory.DUPLICATE, elementsNullKey[^1].Category);
        Assert.Equal("/elements[1]", elementsNullKey[^1].Path.ToString());

        IReadOnlyList<Problem> notAllowed = schema.Validate(RiffleCodec.ParseOne("mode = three\n"));
        Assert.Equal(ProblemCategory.NOT_ALLOWED, Assert.Single(notAllowed).Category);
        Assert.Equal("/mode", notAllowed[0].Path.ToString());

        foreach ((string candidateSchema, string expectedPath) in new[]
        {
            ("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    keys {
                        v {
                            type = integer
                            values [
                                = 1
                                = 1
                            ]
                        }
                    }
                }
                """, "/root/keys/v"),
            ("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    keys {
                        v {
                            type = decimal
                            values [
                                = 1.0
                                = 1.00
                            ]
                        }
                    }
                }
                """, "/root/keys/v"),
            ("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    keys {
                        v {
                            type = string
                            values [
                                = x
                                = x
                            ]
                        }
                    }
                }
                """, "/root/keys/v"),
        })
        {
            RiffleSchemaException error = Assert.Throws<RiffleSchemaException>(() => RiffleSchema.Load(candidateSchema));
            Assert.Contains(error.Problems, problem =>
                problem.Category == ProblemCategory.INVALID_CONSTRAINT &&
                problem.Path.ToString() == expectedPath);
        }
        RiffleSchemaException invalidValueType = Assert.Throws<RiffleSchemaException>(() => RiffleSchema.Load("""
            riffleSchema = 0.1.0
            root {
                type = map
                keys {
                    v {
                        type = integer
                        values [
                            = 01
                            = 01
                        ]
                    }
                }
            }
            """));
        Assert.Contains(invalidValueType.Problems, problem =>
            problem.Category == ProblemCategory.INVALID_FORMAT &&
            problem.Path.ToString() == "/root/keys/v/values[0]");

        const string rulesSchema = """
            riffleSchema = 0.1.0
            root {
                type = map
                keys {
                    a {
                        type = string
                        optional = true
                    }
                    b {
                        type = string
                        optional = true
                    }
                    c {
                        type = string
                        optional = true
                    }
                }
                rules [
                    {
                        rule = exactlyOne
                        keys [
                            = a
                            = b
                        ]
                    }
                    {
                        rule = atMostOne
                        keys [
                            = b
                            = c
                        ]
                    }
                    {
                        rule = allOrNone
                        keys [
                            = a
                            = c
                        ]
                    }
                ]
            }
            """;
        RiffleSchema rules = RiffleSchema.Load(rulesSchema);
        Assert.Empty(rules.Validate(RiffleCodec.ParseOne("a = x\nc = z\n")));
        IReadOnlyList<Problem> violations = rules.Validate(RiffleCodec.ParseOne("a = x\nb = y\n"));
        Assert.Equal(2, violations.Count);
        Assert.All(violations, problem => Assert.Equal(ProblemCategory.RULE_VIOLATION, problem.Category));
        Assert.All(violations, problem => Assert.Equal("/", problem.Path.ToString()));

        RiffleSchemaException badRule = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    keys {
                        a {
                            type = string
                            optional = true
                        }
                    }
                    rules [
                        {
                            rule = exactlyOne
                            keys [
                                = a
                                = a
                            ]
                        }
                    ]
                }
                """));
        Assert.Contains(badRule.Problems, problem => problem.Category == ProblemCategory.INVALID_RULE);
    }

    [Fact]
    public void DefaultsMetadataRecursionAndStreams()
    {
        RiffleSchema schema = RiffleSchema.Load(DefaultsSchema);
        RiffleMap document = RiffleCodec.ParseOne("name = app\n");
        RiffleMap filled = schema.ApplyDefaults(document);
        Assert.Equal(["name", "count", "tags", "nested"], filled.Keys);
        Assert.Same(document.Get("/name"), filled.Get("/name"));
        Assert.Equal(document.Get("/name").Location, filled.Get("/name").Location);
        Assert.Equal("/name", filled.Get("/name").Path!.ToString());
        Assert.Null(filled.Get("/count").Location);
        Assert.Equal("/count", filled.Get("/count").Path!.ToString());
        Assert.Equal("5", filled.Get("/count").AsString());
        Assert.IsType<RiffleMap>(filled.Get("/nested"));
        Assert.Null(filled.Get("/nested").Location);
        Assert.Equal("/nested", filled.Get("/nested").Path!.ToString());
        Assert.Null(filled.Get("/nested/inner").Location);
        Assert.Equal("/nested/inner", filled.Get("/nested/inner").Path!.ToString());
        Assert.Equal("x", filled.Get("/nested/inner").AsString());
        Assert.Equal("/tags[0]", filled.Get("/tags[0]").Path!.ToString());
        Assert.Equal("a", filled.Get("/tags[0]").AsString());
        Assert.Null(filled.Get("/tags[1]").Location);
        Assert.False(filled.ContainsKey("missing"));
        Assert.False(document.ContainsKey("count"));
        Assert.Same(filled, schema.ApplyDefaults(filled));
        Assert.True(RiffleValue.ValuesEqual(filled, schema.ApplyDefaults(RiffleCodec.ParseOne(RiffleCodec.WriteOne(filled)))));

        RiffleValidationException invalidDefaults = Assert.Throws<RiffleValidationException>(() =>
            schema.ApplyDefaults(RiffleCodec.ParseOne("count = not-an-integer\n")));
        Assert.Equal(ProblemCategory.INVALID_FORMAT, invalidDefaults.Problems[0].Category);
        Assert.Equal("/count", invalidDefaults.Problems[0].Path.ToString());
        Assert.Equal(ProblemCategory.MISSING, invalidDefaults.Problems[1].Category);
        Assert.Equal("/name", invalidDefaults.Problems[1].Path.ToString());
        Assert.Contains("more problems", invalidDefaults.Message, StringComparison.Ordinal);

        const string nullDefaultSchema = """
            riffleSchema = 0.1.0
            root {
                type = map
                keys {
                    nullable {
                        type = null
                        optional = true
                        default ~
                    }
                }
            }
            """;
        RiffleSchema nullable = RiffleSchema.Load(nullDefaultSchema);
        RiffleMap filledNull = nullable.ApplyDefaults(new RiffleMap());
        Assert.True(filledNull.Get("/nullable").IsNull());
        Assert.Null(filledNull.Get("/nullable").Location);
        Assert.Equal("/nullable", filledNull.Get("/nullable").Path!.ToString());
        RiffleMap presentNull = RiffleCodec.ParseOne("nullable ~\n");
        RiffleMap unchangedNull = nullable.ApplyDefaults(presentNull);
        Assert.Same(presentNull, unchangedNull);
        Assert.Equal(presentNull.Get("/nullable").Location, unchangedNull.Get("/nullable").Location);

        RiffleSchema recursive = RiffleSchema.Load(RecursiveDefaultSchema, new RiffleOptions { MaxDepth = 5 });
        RiffleLimitException depthError = Assert.Throws<RiffleLimitException>(() =>
            recursive.ApplyDefaults(RiffleCodec.ParseOne(string.Empty)));
        Assert.Contains("filling defaults", depthError.Message, StringComparison.Ordinal);

        RiffleSchema shared = RiffleSchema.Load(SimpleMapSchema);
        RiffleMap emptyDocument = RiffleCodec.ParseOne(string.Empty);
        IReadOnlyList<DocumentProblem> streamProblems = shared.ValidateDocuments([emptyDocument, emptyDocument]);
        Assert.Empty(streamProblems);
        IReadOnlyList<DocumentProblem> staticProblems = RiffleSchema.ValidateDocuments(
            [emptyDocument, emptyDocument],
            shared);
        Assert.Empty(staticProblems);
        Assert.Equal(2, shared.ApplyDefaultsDocuments([emptyDocument, emptyDocument]).Count);
        Assert.Equal(2, RiffleSchema.ApplyDefaultsDocuments([emptyDocument, emptyDocument], shared).Count);

        RiffleMap aDoc = RiffleCodec.ParseOne("a = 1\n");
        RiffleMap bDoc = RiffleCodec.ParseOne("b = 2\n");
        RiffleSchema needsA = RiffleSchema.Load("""
            riffleSchema = 0.1.0
            root {
                type = map
                keys {
                    a {
                        type = string
                    }
                }
            }
            """);
        RiffleSchema needsB = RiffleSchema.Load("""
            riffleSchema = 0.1.0
            root {
                type = map
                keys {
                    b {
                        type = string
                    }
                }
            }
            """);
        Assert.Empty(RiffleSchema.ValidateDocuments([aDoc, bDoc], [needsA, needsB]));
        IReadOnlyList<DocumentProblem> uniformProblems = needsA.ValidateDocuments([aDoc, bDoc]);
        Assert.Equal(2, uniformProblems.Count);
        Assert.All(uniformProblems, problem => Assert.Equal(1, problem.Document));
        Assert.Equal(ProblemCategory.UNKNOWN_KEY, uniformProblems[0].Category);
        Assert.Equal("/b", uniformProblems[0].Path.ToString());
        Assert.Equal(ProblemCategory.MISSING, uniformProblems[1].Category);
        Assert.Equal("/a", uniformProblems[1].Path.ToString());

        RiffleConfigurationException mismatch = Assert.Throws<RiffleConfigurationException>(() =>
            RiffleSchema.ValidateDocuments([aDoc], [needsA, needsB]));
        Assert.Contains("2 schemas for 1 documents", mismatch.Message, StringComparison.Ordinal);
        Assert.Throws<RiffleConfigurationException>(() =>
            RiffleSchema.ValidateDocuments([aDoc], new RiffleSchema[] { null! }));
        Assert.Throws<RiffleConfigurationException>(() =>
            RiffleSchema.ApplyDefaultsDocuments([aDoc], new RiffleSchema[] { null! }));
        Assert.Throws<ArgumentNullException>(() => RiffleSchema.ValidateDocuments(null!, shared));
        Assert.Throws<ArgumentNullException>(() => RiffleSchema.ValidateDocuments([aDoc], (RiffleSchema)null!));
        Assert.Throws<ArgumentNullException>(() => RiffleSchema.ValidateDocuments([aDoc], (IReadOnlyList<RiffleSchema>)null!));
        Assert.Throws<ArgumentNullException>(() => RiffleSchema.ApplyDefaultsDocuments(null!, shared));
        Assert.Throws<ArgumentNullException>(() => RiffleSchema.ApplyDefaultsDocuments([aDoc], (RiffleSchema)null!));
        Assert.Throws<ArgumentNullException>(() => RiffleSchema.ApplyDefaultsDocuments([aDoc], (IReadOnlyList<RiffleSchema>)null!));
        Assert.Throws<ArgumentNullException>(() => shared.ValidateDocuments(new RiffleMap[] { null! }));
        Assert.Throws<ArgumentNullException>(() => shared.ApplyDefaultsDocuments(new RiffleMap[] { null! }));

        RiffleStreamValidationException streamValidation = Assert.Throws<RiffleStreamValidationException>(() =>
            RiffleSchema.ApplyDefaultsDocuments([emptyDocument, emptyDocument], [shared, needsA]));
        DocumentProblem documentProblem = Assert.Single(streamValidation.Problems);
        Assert.Equal(1, documentProblem.Document);
        Assert.Equal(ProblemCategory.MISSING, documentProblem.Category);
        Assert.Equal("/a", documentProblem.Path.ToString());
        Assert.Contains("document 1:", documentProblem.ToString(), StringComparison.Ordinal);

        RiffleLimitException streamLimit = Assert.Throws<RiffleLimitException>(() =>
            RiffleSchema.ApplyDefaultsDocuments([emptyDocument, emptyDocument], [shared, recursive]));
        Assert.Equal(1, streamLimit.DocumentIndex);
        Assert.Contains("document 1", streamLimit.Message, StringComparison.Ordinal);
        Assert.Throws<ArgumentNullException>(() => RiffleSchemaException.Summarize((IReadOnlyList<Problem>)null!));
    }

    [Fact]
    public void ConcurrentValidationIsStable()
    {
        RiffleSchema schema = RiffleSchema.Load("""
            riffleSchema = 0.1.0
            root {
                type = map
                keys {
                    name {
                        type = string
                        pattern = [A-Z][a-z]+
                    }
                    count {
                        type = integer
                        min = 0
                    }
                }
            }
            """);
        RiffleMap valid = RiffleCodec.ParseOne("name = Alice\ncount = 4\n");
        RiffleMap invalid = RiffleCodec.ParseOne("name = alice\ncount = -1\n");
        int failures = 0;
        Parallel.For(0, 200, _ =>
        {
            if (schema.Validate(valid).Count != 0)
            {
                Interlocked.Increment(ref failures);
            }
            IReadOnlyList<Problem> problems = schema.Validate(invalid);
            if (problems.Count != 2 ||
                problems[0].Category != ProblemCategory.PATTERN_MISMATCH ||
                problems[1].Category != ProblemCategory.OUT_OF_RANGE)
            {
                Interlocked.Increment(ref failures);
            }
        });
        Assert.Equal(0, failures);
    }

    [Fact]
    public void PatternEngineLimitsAndPerformance()
    {
        Assert.True(CompiledPattern.Compile("a{1000}").Matches(new string('a', 1000)));
        Assert.False(CompiledPattern.Compile("a{1000}").Matches(new string('a', 999)));
        Assert.True(CompiledPattern.Compile("a{0001000}").Matches(new string('a', 1000)));
        Assert.True(CompiledPattern.Compile("a{0,1000}").Matches(string.Empty));
        Assert.True(CompiledPattern.Compile("a{0,1000}").Matches(new string('a', 1000)));
        Assert.Throws<PatternException>(() => CompiledPattern.Compile("a{1001}"));
        Assert.Throws<PatternException>(() => CompiledPattern.Compile("a{0,1001}"));
        Assert.Throws<PatternException>(() => CompiledPattern.Compile("a{99999999999999999999}"));

        string groups100 = new string('(', 100) + "a" + new string(')', 100);
        Assert.True(CompiledPattern.Compile(groups100).Matches("a"));
        string groups101 = new string('(', 101) + "a" + new string(')', 101);
        Assert.Throws<PatternException>(() => CompiledPattern.Compile(groups101));
        Assert.Throws<PatternException>(() => CompiledPattern.Compile("(a{0,135}){370}"));
        Assert.Throws<PatternException>(() => CompiledPattern.Compile("(a{99}){1000}"));
        Assert.Throws<PatternException>(() => CompiledPattern.Compile("a\uD800"));

        CompiledPattern dot = CompiledPattern.Compile(".");
        Assert.True(dot.Matches("x"));
        Assert.True(dot.Matches("\U0001F600"));
        Assert.False(dot.Matches("\n"));
        Assert.False(dot.Matches("\r"));
        Assert.True(dot.Matches("\u0085"));
        CompiledPattern negated = CompiledPattern.Compile("[^a]");
        Assert.True(negated.Matches("\n"));
        Assert.False(negated.Matches("a"));
        Assert.True(CompiledPattern.Compile("[😀-😂]").Matches("😁"));
        Assert.True(CompiledPattern.Compile("😀+").Matches("😀😀"));
        Assert.True(CompiledPattern.Compile(@"\p{L}").Matches("\U00010940"));
        Assert.True(CompiledPattern.Compile(@"\p{Lo}").Matches("\U00010940"));
        Assert.True(CompiledPattern.Compile(@"\p{Cn}").Matches("\U0002FFFF"));
        Assert.True(CompiledPattern.Compile(@"\P{L}").Matches("1"));
        Assert.False(CompiledPattern.Compile(@"\p{L}").Matches("1"));
        Assert.True(CompiledPattern.Compile(@"[\p{L}]+").Matches("A\U00010940"));
        Assert.True(CompiledPattern.Compile("a|b|c").Matches("b"));
        Assert.True(CompiledPattern.Compile("(ab){2,3}").Matches("ababab"));
        Assert.False(CompiledPattern.Compile("(ab){2,3}").Matches("ab"));
        Assert.True(CompiledPattern.Compile("^*a").Matches("a"));
        Assert.True(CompiledPattern.Compile("a$+").Matches("a"));
        Assert.True(CompiledPattern.Compile("^{2}a${0,3}").Matches("a"));
        Assert.True(CompiledPattern.Compile(@"\(\)\*\+\-\.\?\[\]\\\^\{\|\}\$").Matches("()*+-.?[]\\^{|}$"));
        Assert.True(CompiledPattern.Compile(@"\n\r\t").Matches("\n\r\t"));
        Assert.True(CompiledPattern.Compile("[-a]+").Matches("-a"));
        Assert.True(CompiledPattern.Compile("[a-]").Matches("-"));
        Assert.True(CompiledPattern.Compile("[a-]").Matches("a"));
        Assert.False(CompiledPattern.Compile("[a-]").Matches("b"));
        Assert.True(CompiledPattern.Compile("[a-cx]").Matches("b"));
        Assert.True(CompiledPattern.Compile("a{0,0}b").Matches("b"));
        Assert.True(CompiledPattern.Compile(string.Empty).Matches(string.Empty));
        foreach (string invalid in new[]
        {
            "(", ")", "[", "]", "{", "}", "*", "+", "?", "a**", "a*?", "a++", "a)", "[]", "[^]",
            "[z-a]", "[--a]", "[a--]", "[a-c-e]", @"\d", @"\1", @"\u0041", @"\x41", @"\pL", @"\p{}",
            @"\p{Cs}", @"\p{IsLatin}", "a{,3}", "a{3,2}", "a{1,2,3}", "a{1", "a{1,2", "a{x}", "(?:a)",
        })
        {
            Assert.Throws<PatternException>(() => CompiledPattern.Compile(invalid));
        }

        RiffleSchema slow = RiffleSchema.FromDocument(HarnessSchema("(a+)+b"));
        string longA = new('a', 100000);
        Stopwatch stopwatch = Stopwatch.StartNew();
        IReadOnlyList<Problem> mismatch = slow.Validate(new RiffleMap([K("value", new RiffleString(longA))]));
        stopwatch.Stop();
        Assert.Equal(ProblemCategory.PATTERN_MISMATCH, Assert.Single(mismatch).Category);
        Assert.True(stopwatch.Elapsed < TimeSpan.FromSeconds(10), $"matching took {stopwatch.Elapsed}");
        Assert.Empty(slow.Validate(new RiffleMap([K("value", new RiffleString(longA + "b"))])));
        Assert.Equal("17.0.0", UnicodeCategories.UnicodeVersion);
        Assert.Equal("Lo", UnicodeCategories.CategoryOf(0x10940));
        Assert.Equal("Cn", UnicodeCategories.CategoryOf(0x2FFFF));
        Assert.Equal("Cn", UnicodeCategories.CategoryOf(0xD800));
    }

    [Fact]
    public void DiagnosticsNeverLeakScalarValues()
    {
        const string sentinel = "SECRET-SENTINEL-XYZ-918273";
        RiffleSchema schema = RiffleSchema.Load("""
            riffleSchema = 0.1.0
            root {
                type = map
                keys {
                    text {
                        type = string
                        pattern = ok
                    }
                    number {
                        type = integer
                    }
                    decimal {
                        type = decimal
                    }
                    code {
                        type = string
                        optional = true
                    }
                    codes {
                        type = array
                        optional = true
                        items {
                            type = string
                        }
                    }
                }
                rules [
                    {
                        rule = memberOf
                        key = code
                        array = codes
                    }
                ]
            }
            """);
        RiffleMap document = RiffleCodec.ParseOne(
            $"text = {sentinel}\nnumber = {sentinel}\ndecimal = {sentinel}\ncode = {sentinel}\ncodes [\n    = other\n]\nextra = {sentinel}\n");
        IReadOnlyList<Problem> problems = schema.Validate(document);
        Assert.NotEmpty(problems);
        foreach (Problem problem in problems)
        {
            Assert.DoesNotContain(sentinel, problem.Reason, StringComparison.Ordinal);
            Assert.DoesNotContain(sentinel, problem.ToString(), StringComparison.Ordinal);
            Assert.DoesNotContain(sentinel, problem.Path.ToString(), StringComparison.Ordinal);
        }
        Assert.Contains(problems, problem => problem.Category == ProblemCategory.PATTERN_MISMATCH);
        Assert.Contains(problems, problem => problem.Category == ProblemCategory.INVALID_FORMAT);
        Assert.Contains(problems, problem => problem.Category == ProblemCategory.UNKNOWN_KEY);
        Assert.Contains(problems, problem => problem.Category == ProblemCategory.RULE_VIOLATION);

        RiffleValidationException defaultsError = Assert.Throws<RiffleValidationException>(() => schema.ApplyDefaults(document));
        Assert.DoesNotContain(sentinel, defaultsError.Message, StringComparison.Ordinal);
        RiffleAccessException access = Assert.Throws<RiffleAccessException>(() => document.Get("/text").AsInt64());
        Assert.DoesNotContain(sentinel, access.Message, StringComparison.Ordinal);
        RiffleAccessException decimalAccess = Assert.Throws<RiffleAccessException>(() => document.Get("/text").AsDecimal());
        Assert.DoesNotContain(sentinel, decimalAccess.Message, StringComparison.Ordinal);
        RiffleAccessException booleanAccess = Assert.Throws<RiffleAccessException>(() => document.Get("/text").AsBoolean());
        Assert.DoesNotContain(sentinel, booleanAccess.Message, StringComparison.Ordinal);
        RiffleParseException parseError = Assert.Throws<RiffleParseException>(() =>
            RiffleCodec.Parse($"a \"{sentinel}\\q\"\n"));
        Assert.DoesNotContain(sentinel, parseError.Message, StringComparison.Ordinal);

        RiffleSchemaException schemaError = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    keys {
                        v {
                            type = string
                            pattern = [A-Z
                        }
                    }
                }
                """));
        Assert.Equal(ProblemCategory.INVALID_PATTERN, Assert.Single(schemaError.Problems).Category);
        Assert.Equal("/root/keys/v/pattern", schemaError.Problems[0].Path.ToString());
        Assert.DoesNotContain("[A-Z", schemaError.Problems[0].Reason, StringComparison.Ordinal);

        RiffleSchemaException closedVocabulary = Assert.Throws<RiffleSchemaException>(() =>
            RiffleSchema.Load("""
                riffleSchema = 0.1.0
                root {
                    type = map
                    extension {
                        type = string
                    }
                }
                """));
        Assert.Contains(closedVocabulary.Problems, problem => problem.Category == ProblemCategory.UNKNOWN_KEY);
    }
}
