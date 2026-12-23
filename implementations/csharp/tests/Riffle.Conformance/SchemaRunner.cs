using System.Globalization;
using System.Text.Json;

namespace Riffle.Conformance;

/// <summary>Runs the shared schema conformance suite (conformance/schema/manifest.json).</summary>
public static class SchemaRunner
{
    private static readonly string[] TopLevel = ["schemaVersion", "cases"];

    private sealed record CaseFields(string[] Required, string[] Optional);

    private static readonly Dictionary<string, CaseFields> Fields = new(StringComparer.Ordinal)
    {
        ["schema-valid"] = new(["schema"], []),
        ["schema-invalid"] = new(["schema", "problems"], []),
        ["document"] = new(["schema", "input", "problems"], []),
        ["defaults"] = new(["schema", "input"], ["expectedCanonical", "problems"]),
        ["pattern-valid"] = new(["pattern", "matches", "nonMatches"], []),
        ["pattern-invalid"] = new(["pattern"], []),
        ["stream-document"] = new(["input", "problems"], ["schema", "schemas"]),
        ["stream-defaults"] = new(["input"], ["schema", "schemas", "expectedCanonical", "problems"]),
        ["stream-misconfigured"] = new(["schemas", "input"], []),
    };

    private sealed record Selection(RiffleSchema? Single, IReadOnlyList<RiffleSchema>? Many);

    public static int Run(string suite, RunnerConfiguration configuration, TextWriter output)
    {
        IReadOnlyList<JsonElement> cases;
        try
        {
            cases = Manifest.Load(suite, TopLevel);
        }
        catch (ManifestError error)
        {
            output.WriteLine($"manifest rejected: {error.Message}");
            return 2;
        }
        return RunnerCore.RunCases(
            "schema",
            suite,
            cases,
            configuration,
            testCase => RunCase(suite, testCase),
            output);
    }

    private static KeyValuePair<string, RiffleValue> Pair(string key, RiffleValue value) => new(key, value);

    private static IReadOnlyList<ExpectedProblem> ReadExpected(
        JsonElement testCase,
        bool stream,
        bool compareLine = true)
    {
        List<ExpectedProblem> expected = [];
        foreach (JsonElement entry in JsonSupport.RequireArray(testCase, "problems", "case"))
        {
            if (!JsonSupport.IsObject(entry))
            {
                throw new CaseFailure("a problem must be an object");
            }
            JsonSupport.CheckFields(
                entry,
                stream ? ["category", "path", "line", "document"] : ["category", "path", "line"],
                [],
                "problem");
            int line = JsonSupport.RequireInteger(entry, "line", "problem");
            int? document = stream ? JsonSupport.RequireInteger(entry, "document", "problem") : null;
            expected.Add(new ExpectedProblem(
                JsonSupport.RequireString(entry, "category", "problem"),
                JsonSupport.RequireString(entry, "path", "problem"),
                compareLine ? line : null,
                document));
        }
        return expected;
    }

    private static void CompareProblems(
        IReadOnlyList<Problem> actual,
        IReadOnlyList<ExpectedProblem> expected)
    {
        List<(string Category, string Path, int? Line, int? Document)> got = [];
        foreach (Problem problem in actual)
        {
            int? document = problem is DocumentProblem documentProblem ? documentProblem.Document : null;
            got.Add((
                problem.Category.ToString(),
                problem.Path.ToString(),
                problem.Location?.Line,
                document));
        }
        bool same = got.Count == expected.Count;
        if (same)
        {
            for (int i = 0; i < got.Count; i++)
            {
                ExpectedProblem wanted = expected[i];
                (string category, string path, int? line, int? document) = got[i];
                if (category != wanted.Category ||
                    path != wanted.Path ||
                    (wanted.Line is not null && line != wanted.Line) ||
                    document != wanted.Document)
                {
                    same = false;
                    break;
                }
            }
        }
        if (!same)
        {
            string Render(string category, string path, int? line, int? document) =>
                string.Create(
                    CultureInfo.InvariantCulture,
                    $"{(document is null ? string.Empty : $"#{document} ")}{category} {path} line {(line is null ? "-" : line.Value.ToString(CultureInfo.InvariantCulture))}");
            string expectedText = string.Join(
                "; ",
                expected.Select(item => Render(item.Category, item.Path, item.Line, item.Document)));
            string actualText = string.Join(
                "; ",
                got.Select(item => Render(item.Category, item.Path, item.Line, item.Document)));
            throw new CaseFailure($"problems differ\n  expected: {expectedText}\n  actual:   {actualText}");
        }
    }

    private static RiffleSchema LoadSchema(string suite, string relative) =>
        RiffleSchema.Load(JsonSupport.ReadFixture(suite, relative));

    private static Selection SelectSchemas(string suite, JsonElement testCase)
    {
        bool hasOne = testCase.TryGetProperty("schema", out _);
        bool hasMany = testCase.TryGetProperty("schemas", out _);
        if (hasOne == hasMany)
        {
            throw new CaseFailure("a stream case needs exactly one of schema or schemas");
        }
        if (hasOne)
        {
            return new Selection(
                LoadSchema(suite, JsonSupport.RequireString(testCase, "schema", "case")),
                null);
        }
        List<RiffleSchema> schemas = [];
        foreach (JsonElement entry in JsonSupport.RequireArray(testCase, "schemas", "case"))
        {
            if (entry.ValueKind != JsonValueKind.String)
            {
                throw new CaseFailure("schemas must hold strings");
            }
            schemas.Add(LoadSchema(suite, entry.GetString()!));
        }
        return new Selection(null, schemas);
    }

    private static string ExactlyOneOutcome(JsonElement testCase)
    {
        bool canonical = testCase.TryGetProperty("expectedCanonical", out _);
        bool problems = testCase.TryGetProperty("problems", out _);
        if (canonical == problems)
        {
            throw new CaseFailure("a defaults case needs exactly one of expectedCanonical or problems");
        }
        return canonical ? "expectedCanonical" : "problems";
    }

    private static RiffleMap HarnessSchema(string pattern)
    {
        RiffleMap value = new(
        [
            Pair("type", new RiffleString("string")),
            Pair("pattern", new RiffleString(pattern)),
        ]);
        RiffleMap root = new(
        [
            Pair("type", new RiffleString("map")),
            Pair("keys", new RiffleMap([Pair("value", value)])),
        ]);
        return new RiffleMap(
        [
            Pair("riffleSchema", new RiffleString("0.1.0")),
            Pair("root", root),
        ]);
    }

    private static List<string> StringList(JsonElement testCase, string field)
    {
        List<string> strings = [];
        foreach (JsonElement entry in JsonSupport.RequireArray(testCase, field, "case"))
        {
            if (entry.ValueKind != JsonValueKind.String)
            {
                throw new CaseFailure($"{field} must hold strings");
            }
            strings.Add(entry.GetString()!);
        }
        return strings;
    }

    private static IReadOnlyList<DocumentProblem> ValidateStream(
        IReadOnlyList<RiffleMap> documents,
        Selection selection) =>
        selection.Single is not null
            ? RiffleSchema.ValidateDocuments(documents, selection.Single)
            : RiffleSchema.ValidateDocuments(documents, selection.Many!);

    private static IReadOnlyList<RiffleMap> ApplyStreamDefaults(
        IReadOnlyList<RiffleMap> documents,
        Selection selection) =>
        selection.Single is not null
            ? RiffleSchema.ApplyDefaultsDocuments(documents, selection.Single)
            : RiffleSchema.ApplyDefaultsDocuments(documents, selection.Many!);

    private static void RunCase(string suite, JsonElement testCase)
    {
        string expectation = JsonSupport.RequireString(testCase, "expectation", "case");
        if (!Fields.TryGetValue(expectation, out CaseFields? fields))
        {
            throw new CaseFailure($"undefined expectation {expectation}");
        }
        List<string> required = ["id", "expectation", .. fields.Required];
        JsonSupport.CheckFields(testCase, required, fields.Optional, "case");
        switch (expectation)
        {
            case "schema-valid":
                LoadSchema(suite, JsonSupport.RequireString(testCase, "schema", "case"));
                return;
            case "schema-invalid":
                {
                    IReadOnlyList<ExpectedProblem> expected = ReadExpected(testCase, false);
                    try
                    {
                        LoadSchema(suite, JsonSupport.RequireString(testCase, "schema", "case"));
                    }
                    catch (RiffleSchemaException error)
                    {
                        CompareProblems(error.Problems, expected);
                        return;
                    }
                    throw new CaseFailure("the schema loaded, but problems were expected");
                }
            case "document":
                {
                    RiffleSchema schema = LoadSchema(suite, JsonSupport.RequireString(testCase, "schema", "case"));
                    RiffleMap document = RiffleCodec.ParseOne(
                        JsonSupport.ReadFixture(suite, JsonSupport.RequireString(testCase, "input", "case")));
                    IReadOnlyList<ExpectedProblem> expected = ReadExpected(testCase, false);
                    CompareProblems(schema.Validate(document), expected);
                    CompareProblems(schema.Validate(document), expected);
                    return;
                }
            case "defaults":
                {
                    string outcome = ExactlyOneOutcome(testCase);
                    RiffleSchema schema = LoadSchema(suite, JsonSupport.RequireString(testCase, "schema", "case"));
                    RiffleMap document = RiffleCodec.ParseOne(
                        JsonSupport.ReadFixture(suite, JsonSupport.RequireString(testCase, "input", "case")));
                    if (outcome == "expectedCanonical")
                    {
                        RiffleMap filled = schema.ApplyDefaults(document);
                        byte[] expected = JsonSupport.ReadFixture(
                            suite,
                            JsonSupport.RequireString(testCase, "expectedCanonical", "case"));
                        if (!JsonSupport.BytesEqual(RiffleCodec.WriteOneUtf8(filled), expected))
                        {
                            throw new CaseFailure("canonical bytes after defaults differ");
                        }
                        return;
                    }
                    IReadOnlyList<ExpectedProblem> expectedProblems = ReadExpected(testCase, false);
                    try
                    {
                        schema.ApplyDefaults(document);
                    }
                    catch (RiffleValidationException error)
                    {
                        CompareProblems(error.Problems, expectedProblems);
                        return;
                    }
                    throw new CaseFailure("defaults were applied, but problems were expected");
                }
            case "pattern-valid":
                {
                    string pattern = JsonSupport.RequireString(testCase, "pattern", "case");
                    RiffleSchema schema = RiffleSchema.FromDocument(HarnessSchema(pattern));
                    foreach (string text in StringList(testCase, "matches"))
                    {
                        IReadOnlyList<Problem> problems = schema.Validate(
                            new RiffleMap([Pair("value", new RiffleString(text))]));
                        if (problems.Count != 0)
                        {
                            throw new CaseFailure(
                                $"a matching text was rejected: {string.Join("; ", problems)}");
                        }
                    }
                    ExpectedProblem mismatch = new("PATTERN_MISMATCH", "/value", null, null);
                    foreach (string text in StringList(testCase, "nonMatches"))
                    {
                        IReadOnlyList<Problem> problems = schema.Validate(
                            new RiffleMap([Pair("value", new RiffleString(text))]));
                        CompareProblems(problems, [mismatch]);
                    }
                    return;
                }
            case "pattern-invalid":
                {
                    string pattern = JsonSupport.RequireString(testCase, "pattern", "case");
                    try
                    {
                        RiffleSchema.FromDocument(HarnessSchema(pattern));
                    }
                    catch (RiffleSchemaException error)
                    {
                        CompareProblems(
                            error.Problems,
                            [new ExpectedProblem("INVALID_PATTERN", "/root/keys/value/pattern", null, null)]);
                        return;
                    }
                    throw new CaseFailure("the pattern loaded, but INVALID_PATTERN was expected");
                }
            case "stream-document":
                {
                    Selection selection = SelectSchemas(suite, testCase);
                    IReadOnlyList<RiffleMap> documents = RiffleCodec.Parse(
                        JsonSupport.ReadFixture(suite, JsonSupport.RequireString(testCase, "input", "case")));
                    CompareProblems(ValidateStream(documents, selection), ReadExpected(testCase, true));
                    return;
                }
            case "stream-defaults":
                {
                    string outcome = ExactlyOneOutcome(testCase);
                    Selection selection = SelectSchemas(suite, testCase);
                    IReadOnlyList<RiffleMap> documents = RiffleCodec.Parse(
                        JsonSupport.ReadFixture(suite, JsonSupport.RequireString(testCase, "input", "case")));
                    if (outcome == "expectedCanonical")
                    {
                        IReadOnlyList<RiffleMap> filled = ApplyStreamDefaults(documents, selection);
                        byte[] expected = JsonSupport.ReadFixture(
                            suite,
                            JsonSupport.RequireString(testCase, "expectedCanonical", "case"));
                        if (!JsonSupport.BytesEqual(RiffleCodec.WriteUtf8(filled), expected))
                        {
                            throw new CaseFailure("canonical stream bytes after defaults differ");
                        }
                        return;
                    }
                    IReadOnlyList<ExpectedProblem> expectedProblems = ReadExpected(testCase, true);
                    try
                    {
                        ApplyStreamDefaults(documents, selection);
                    }
                    catch (RiffleStreamValidationException error)
                    {
                        CompareProblems(error.Problems, expectedProblems);
                        return;
                    }
                    throw new CaseFailure("stream defaults were applied, but problems were expected");
                }
            case "stream-misconfigured":
                {
                    Selection selection = SelectSchemas(suite, testCase);
                    IReadOnlyList<RiffleMap> documents = RiffleCodec.Parse(
                        JsonSupport.ReadFixture(suite, JsonSupport.RequireString(testCase, "input", "case")));
                    try
                    {
                        ValidateStream(documents, selection);
                    }
                    catch (RiffleConfigurationException)
                    {
                        return;
                    }
                    throw new CaseFailure("the misconfigured schema list was accepted");
                }
            default:
                throw new CaseFailure($"undefined expectation {expectation}");
        }
    }
}
