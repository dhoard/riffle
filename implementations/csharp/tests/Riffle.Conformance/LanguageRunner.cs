using System.Globalization;
using System.Text.Json;

namespace Riffle.Conformance;

/// <summary>Runs the shared language conformance suite (conformance/manifest.json).</summary>
public static class LanguageRunner
{
    private static readonly string[] Encodings = ["UTF-8 with BOM", "invalid UTF-8"];
    private static readonly string[] Kinds = ["string", "null", "map", "array", "missing"];
    private static readonly string[] Accessors = ["string", "integer32", "integer64", "decimal", "boolean", "map", "array", "null"];
    private static readonly string[] AccessErrors = ["MISSING", "WRONG_KIND", "INVALID_FORMAT", "OUT_OF_RANGE", "INVALID_VALUE"];
    private static readonly string[] TopLevel = ["schemaVersion", "description", "defaultEncoding", "defaultLineEndings", "cases"];

    private sealed record CaseFields(string[] Required, string[] Optional);

    private static readonly Dictionary<string, CaseFields> Fields = new(StringComparer.Ordinal)
    {
        ["valid"] = new(["input", "expectedCanonical", "semantics"], ["accessors", "options", "encoding"]),
        ["invalid"] = new(["input", "errorCategory", "errorLine"], ["options", "encoding"]),
        ["write"] = new(["tree", "expectedCanonical"], ["options"]),
        ["write-invalid"] = new(["tree"], ["options"]),
        ["path-valid"] = new(["path", "segments"], []),
        ["path-invalid"] = new(["path", "error"], []),
        ["stream-valid"] = new(["input", "expectedCanonical", "documents"], ["options", "encoding"]),
        ["stream-invalid"] = new(["input", "errorCategory", "errorLine"], ["options", "encoding"]),
        ["stream-write"] = new(["trees", "expectedCanonical"], ["options"]),
        ["stream-write-invalid"] = new(["trees"], ["options"]),
    };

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
            "language",
            suite,
            cases,
            configuration,
            testCase => RunCase(suite, testCase),
            output);
    }

    private static byte[] ReadInput(string suite, JsonElement testCase)
    {
        byte[] bytes = JsonSupport.ReadFixture(suite, JsonSupport.RequireString(testCase, "input", "case"));
        if (testCase.TryGetProperty("encoding", out JsonElement encodingProperty))
        {
            if (encodingProperty.ValueKind != JsonValueKind.String)
            {
                throw new CaseFailure("undefined encoding");
            }
            string encoding = encodingProperty.GetString()!;
            if (!Encodings.Contains(encoding, StringComparer.Ordinal))
            {
                throw new CaseFailure("undefined encoding");
            }
            bool hasBom = bytes.Length >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf;
            if (encoding == "UTF-8 with BOM" && !hasBom)
            {
                throw new CaseFailure("the input is marked as starting with a BOM but does not");
            }
        }
        return bytes;
    }

    private static string KindText(ValueKind kind) => kind switch
    {
        ValueKind.String => "string",
        ValueKind.Null => "null",
        ValueKind.Map => "map",
        ValueKind.Array => "array",
        _ => "value",
    };

    private static void CheckSemantics(RiffleValue document, IReadOnlyList<JsonElement> assertions)
    {
        foreach (JsonElement assertion in assertions)
        {
            if (!JsonSupport.IsObject(assertion))
            {
                throw new CaseFailure("a semantic assertion must be an object");
            }
            string kind = JsonSupport.RequireString(assertion, "kind", "semantic assertion");
            if (!Kinds.Contains(kind, StringComparer.Ordinal))
            {
                throw new CaseFailure($"undefined semantic kind {kind}");
            }
            JsonSupport.CheckFields(
                assertion,
                ["path", "kind"],
                kind == "string" ? ["value"] : [],
                "semantic assertion");
            string path = JsonSupport.RequireString(assertion, "path", "semantic assertion");
            if (kind == "missing")
            {
                try
                {
                    document.Get(path);
                }
                catch (RiffleAccessException error) when (error.Category == AccessErrorCategory.MISSING)
                {
                    continue;
                }
                catch (RiffleAccessException error)
                {
                    throw new CaseFailure($"{path}: expected MISSING, got {error}");
                }
                throw new CaseFailure($"{path}: expected MISSING, but a value exists");
            }
            RiffleValue value = document.Get(path);
            if (KindText(value.Kind) != kind)
            {
                throw new CaseFailure($"{path}: expected kind {kind}, got {KindText(value.Kind)}");
            }
            if (kind == "string")
            {
                string expected = JsonSupport.RequireString(assertion, "value", "semantic assertion");
                if (!string.Equals(value.AsString(), expected, StringComparison.Ordinal))
                {
                    throw new CaseFailure($"{path}: string value differs");
                }
            }
        }
    }

    private static string? ReadAs(RiffleValue value, string accessor)
    {
        return accessor switch
        {
            "string" => value.AsString(),
            "integer32" => value.AsInt32().ToString(CultureInfo.InvariantCulture),
            "integer64" => value.AsInt64().ToString(CultureInfo.InvariantCulture),
            "decimal" => value.AsDecimal().ToString(),
            "boolean" => value.AsBoolean() ? "true" : "false",
            "map" => AccessMap(value),
            "array" => AccessArray(value),
            _ => AccessNull(value),
        };
    }

    private static string? AccessMap(RiffleValue value)
    {
        value.AsMap();
        return null;
    }

    private static string? AccessArray(RiffleValue value)
    {
        value.AsArray();
        return null;
    }

    private static string? AccessNull(RiffleValue value)
    {
        value.AsNull();
        return null;
    }

    private static void CheckAccessors(RiffleValue document, IReadOnlyList<JsonElement> assertions)
    {
        foreach (JsonElement assertion in assertions)
        {
            if (!JsonSupport.IsObject(assertion))
            {
                throw new CaseFailure("an accessor assertion must be an object");
            }
            JsonSupport.CheckFields(assertion, ["path", "as"], ["value", "error"], "accessor assertion");
            string path = JsonSupport.RequireString(assertion, "path", "accessor assertion");
            string accessor = JsonSupport.RequireString(assertion, "as", "accessor assertion");
            if (!Accessors.Contains(accessor, StringComparer.Ordinal))
            {
                throw new CaseFailure($"undefined accessor {accessor}");
            }
            bool hasValue = assertion.TryGetProperty("value", out _);
            bool hasError = assertion.TryGetProperty("error", out _);
            if (hasValue && hasError)
            {
                throw new CaseFailure("an accessor assertion has both value and error");
            }
            if (hasError)
            {
                string expected = JsonSupport.RequireString(assertion, "error", "accessor assertion");
                if (!AccessErrors.Contains(expected, StringComparer.Ordinal))
                {
                    throw new CaseFailure($"undefined access category {expected}");
                }
                try
                {
                    ReadAs(document.Get(path), accessor);
                }
                catch (RiffleAccessException error) when (error.Category.ToString() == expected)
                {
                    continue;
                }
                catch (RiffleAccessException error)
                {
                    throw new CaseFailure($"{path} as {accessor}: expected {expected}, got {error}");
                }
                throw new CaseFailure($"{path} as {accessor}: expected {expected}, but the read succeeded");
            }
            string? actual = ReadAs(document.Get(path), accessor);
            if (hasValue)
            {
                string expected = JsonSupport.RequireString(assertion, "value", "accessor assertion");
                if (!string.Equals(actual, expected, StringComparison.Ordinal))
                {
                    throw new CaseFailure($"{path} as {accessor}: expected {expected}, got {actual ?? "nothing"}");
                }
            }
            else if (actual is not null && accessor is not ("map" or "array" or "null"))
            {
                throw new CaseFailure($"{path} as {accessor}: an assertion needs a value or an error");
            }
        }
    }

    private static void CheckCanonical(
        string suite,
        JsonElement testCase,
        IReadOnlyList<RiffleMap> documents,
        RiffleOptions? options)
    {
        byte[] expected = JsonSupport.ReadFixture(
            suite,
            JsonSupport.RequireString(testCase, "expectedCanonical", "case"));
        byte[] written = RiffleCodec.WriteUtf8(documents, options);
        if (!JsonSupport.BytesEqual(written, expected))
        {
            throw new CaseFailure("canonical bytes differ");
        }
        IReadOnlyList<RiffleMap> reparsed = RiffleCodec.Parse(written, options);
        if (reparsed.Count != documents.Count)
        {
            throw new CaseFailure("the canonical output reparses to a different number of documents");
        }
        for (int i = 0; i < documents.Count; i++)
        {
            if (!RiffleValue.ValuesEqual(reparsed[i], documents[i]))
            {
                throw new CaseFailure("the canonical output reparses to a different value");
            }
        }
        if (!JsonSupport.BytesEqual(RiffleCodec.WriteUtf8(reparsed, options), written))
        {
            throw new CaseFailure("canonical output is not byte-idempotent");
        }
    }

    private static void ExpectParseError(string suite, JsonElement testCase, RiffleOptions? options)
    {
        string category = JsonSupport.RequireString(testCase, "errorCategory", "case");
        int line = JsonSupport.RequireInteger(testCase, "errorLine", "case");
        byte[] input = ReadInput(suite, testCase);
        try
        {
            RiffleCodec.Parse(input, options);
        }
        catch (RiffleParseException error)
        {
            if (error.Category.ToString() != category || error.Line != line)
            {
                throw new CaseFailure(
                    $"expected {category} at line {line}, got {error.Category} at line {error.Line}");
            }
            return;
        }
        throw new CaseFailure($"expected {category} at line {line}, but the input parsed");
    }

    private static void ExpectRefusal(Func<IReadOnlyList<RiffleValue>> build, RiffleOptions? options)
    {
        try
        {
            IReadOnlyList<RiffleValue> documents = build();
            string output = RiffleCodec.Write(documents, options);
            throw new CaseFailure($"expected the tree to be refused, but it was written ({output.Length} characters)");
        }
        catch (RiffleException)
        {
        }
        catch (ArgumentException)
        {
        }
    }

    private static void RunCase(string suite, JsonElement testCase)
    {
        string expectation = JsonSupport.RequireString(testCase, "expectation", "case");
        if (!Fields.TryGetValue(expectation, out CaseFields? fields))
        {
            throw new CaseFailure($"undefined expectation {expectation}");
        }
        List<string> required = ["id", "expectation", .. fields.Required];
        JsonSupport.CheckFields(testCase, required, fields.Optional, "case");
        RiffleOptions? options = JsonSupport.ReadOptions(testCase);
        switch (expectation)
        {
            case "valid":
                {
                    IReadOnlyList<RiffleMap> documents = RiffleCodec.Parse(ReadInput(suite, testCase), options);
                    if (documents.Count != 1)
                    {
                        throw new CaseFailure($"expected one document, got {documents.Count}");
                    }
                    CheckCanonical(suite, testCase, documents, options);
                    IReadOnlyList<JsonElement> semantics = JsonSupport.RequireArray(testCase, "semantics", "case");
                    CheckSemantics(documents[0], semantics);
                    if (testCase.TryGetProperty("accessors", out _))
                    {
                        CheckAccessors(
                            documents[0],
                            JsonSupport.RequireArray(testCase, "accessors", "case"));
                    }
                    return;
                }
            case "invalid":
            case "stream-invalid":
                ExpectParseError(suite, testCase, options);
                return;
            case "write":
            case "stream-write":
                {
                    IReadOnlyList<RiffleValue> trees = expectation == "write"
                        ? [JsonSupport.BuildTree(testCase.GetProperty("tree"))]
                        : [.. JsonSupport.RequireArray(testCase, "trees", "case").Select(JsonSupport.BuildTree)];
                    byte[] expected = JsonSupport.ReadFixture(
                        suite,
                        JsonSupport.RequireString(testCase, "expectedCanonical", "case"));
                    byte[] written = RiffleCodec.WriteUtf8(trees, options);
                    if (!JsonSupport.BytesEqual(written, expected))
                    {
                        throw new CaseFailure("canonical bytes differ");
                    }
                    IReadOnlyList<RiffleMap> reparsed = RiffleCodec.Parse(written, options);
                    if (reparsed.Count != trees.Count)
                    {
                        throw new CaseFailure("the written bytes reparse to a different number of documents");
                    }
                    for (int i = 0; i < trees.Count; i++)
                    {
                        if (!RiffleValue.ValuesEqual(reparsed[i], trees[i]))
                        {
                            throw new CaseFailure("the written bytes reparse to a different value");
                        }
                    }
                    return;
                }
            case "write-invalid":
                ExpectRefusal(() => [JsonSupport.BuildTree(testCase.GetProperty("tree"))], options);
                return;
            case "stream-write-invalid":
                ExpectRefusal(
                    () => [.. JsonSupport.RequireArray(testCase, "trees", "case").Select(JsonSupport.BuildTree)],
                    options);
                return;
            case "path-valid":
                {
                    string text = JsonSupport.RequireString(testCase, "path", "case");
                    RifflePath path = RifflePath.Parse(text);
                    IReadOnlyList<JsonElement> segments = JsonSupport.RequireArray(testCase, "segments", "case");
                    if (segments.Count != path.Segments.Count)
                    {
                        throw new CaseFailure("segment count differs");
                    }
                    for (int i = 0; i < segments.Count; i++)
                    {
                        JsonElement segment = segments[i];
                        if (!JsonSupport.IsObject(segment))
                        {
                            throw new CaseFailure("a segment must be an object");
                        }
                        RifflePathSegment actual = path.Segments[i];
                        if (segment.TryGetProperty("key", out _))
                        {
                            JsonSupport.CheckFields(segment, ["key"], [], "segment");
                            string key = JsonSupport.RequireString(segment, "key", "segment");
                            if (!actual.IsKey || !string.Equals(actual.Key, key, StringComparison.Ordinal))
                            {
                                throw new CaseFailure($"segment {i} differs");
                            }
                        }
                        else
                        {
                            JsonSupport.CheckFields(segment, ["index"], [], "segment");
                            string index = JsonSupport.RequireString(segment, "index", "segment");
                            if (!actual.IsIndex ||
                                !string.Equals(
                                    actual.Index.ToString(CultureInfo.InvariantCulture),
                                    index,
                                    StringComparison.Ordinal))
                            {
                                throw new CaseFailure($"segment {i} differs");
                            }
                        }
                    }
                    if (!string.Equals(path.ToString(), text, StringComparison.Ordinal))
                    {
                        throw new CaseFailure("the path does not render back to the same text");
                    }
                    return;
                }
            case "path-invalid":
                {
                    string expected = JsonSupport.RequireString(testCase, "error", "case");
                    if (expected is not ("INVALID_PATH" or "OUT_OF_RANGE"))
                    {
                        throw new CaseFailure($"undefined path error {expected}");
                    }
                    string text = JsonSupport.RequireString(testCase, "path", "case");
                    try
                    {
                        RifflePath.Parse(text);
                    }
                    catch (RiffleAccessException error) when (error.Category.ToString() == expected)
                    {
                        return;
                    }
                    catch (RiffleAccessException error)
                    {
                        throw new CaseFailure($"expected {expected}, got {error}");
                    }
                    throw new CaseFailure($"expected {expected}, but the path parsed");
                }
            case "stream-valid":
                {
                    IReadOnlyList<RiffleMap> documents = RiffleCodec.Parse(ReadInput(suite, testCase), options);
                    IReadOnlyList<JsonElement> expectations = JsonSupport.RequireArray(testCase, "documents", "case");
                    if (expectations.Count == 0)
                    {
                        throw new CaseFailure("documents must be non-empty");
                    }
                    if (documents.Count != expectations.Count)
                    {
                        throw new CaseFailure($"expected {expectations.Count} documents, got {documents.Count}");
                    }
                    CheckCanonical(suite, testCase, documents, options);
                    for (int i = 0; i < expectations.Count; i++)
                    {
                        JsonElement entry = expectations[i];
                        if (!JsonSupport.IsObject(entry))
                        {
                            throw new CaseFailure("a document expectation must be an object");
                        }
                        JsonSupport.CheckFields(entry, [], ["semantics", "accessors"], "document expectation");
                        if (entry.TryGetProperty("semantics", out _))
                        {
                            CheckSemantics(
                                documents[i],
                                JsonSupport.RequireArray(entry, "semantics", "document expectation"));
                        }
                        if (entry.TryGetProperty("accessors", out _))
                        {
                            CheckAccessors(
                                documents[i],
                                JsonSupport.RequireArray(entry, "accessors", "document expectation"));
                        }
                    }
                    return;
                }
            default:
                throw new CaseFailure($"undefined expectation {expectation}");
        }
    }
}
