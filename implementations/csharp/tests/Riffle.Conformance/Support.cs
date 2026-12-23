using System.Globalization;
using System.Text.Json;

namespace Riffle.Conformance;

/// <summary>A manifest that a runner must reject as a whole (exit status 2).</summary>
public sealed class ManifestError : Exception
{
    public ManifestError(string message)
        : base(message)
    {
    }
}

/// <summary>A case failure with a human-readable reason.</summary>
public sealed class CaseFailure : Exception
{
    public CaseFailure(string message)
        : base(message)
    {
    }
}

public sealed record ExpectedProblem(
    string Category,
    string Path,
    int? Line,
    int? Document);

public sealed class RunnerConfiguration
{
    public bool Verbose { get; init; }

    public string? JsonOutput { get; init; }
}

public static class JsonSupport
{
    public static bool IsObject(JsonElement value) => value.ValueKind == JsonValueKind.Object;

    public static void CheckFields(
        JsonElement value,
        IReadOnlyList<string> required,
        IReadOnlyList<string> optional,
        string what)
    {
        if (!IsObject(value))
        {
            throw new CaseFailure($"{what} must be an object");
        }
        HashSet<string> seen = new(StringComparer.Ordinal);
        foreach (JsonProperty property in value.EnumerateObject())
        {
            if (!seen.Add(property.Name))
            {
                throw new CaseFailure($"{what} repeats field {property.Name}");
            }
            if (!required.Contains(property.Name, StringComparer.Ordinal) &&
                !optional.Contains(property.Name, StringComparer.Ordinal))
            {
                throw new CaseFailure($"{what} has undefined field {property.Name}");
            }
        }
        foreach (string field in required)
        {
            if (!seen.Contains(field))
            {
                throw new CaseFailure($"{what} is missing field {field}");
            }
        }
    }

    public static string RequireString(JsonElement value, string field, string what)
    {
        if (!IsObject(value) ||
            !value.TryGetProperty(field, out JsonElement property) ||
            property.ValueKind != JsonValueKind.String)
        {
            throw new CaseFailure($"{what} field {field} must be a string");
        }
        return property.GetString()!;
    }

    public static IReadOnlyList<JsonElement> RequireArray(JsonElement value, string field, string what)
    {
        if (!IsObject(value) ||
            !value.TryGetProperty(field, out JsonElement property) ||
            property.ValueKind != JsonValueKind.Array)
        {
            throw new CaseFailure($"{what} field {field} must be an array");
        }
        List<JsonElement> items = [];
        foreach (JsonElement item in property.EnumerateArray())
        {
            items.Add(item);
        }
        return items;
    }

    public static int RequireInteger(JsonElement value, string field, string what)
    {
        if (!IsObject(value) ||
            !value.TryGetProperty(field, out JsonElement property) ||
            property.ValueKind != JsonValueKind.Number ||
            !property.TryGetInt32(out int result))
        {
            throw new CaseFailure($"{what} field {field} must be an integer");
        }
        return result;
    }

    public static RiffleOptions? ReadOptions(JsonElement testCase)
    {
        if (!IsObject(testCase) || !testCase.TryGetProperty("options", out JsonElement options))
        {
            return null;
        }
        if (!IsObject(options))
        {
            throw new CaseFailure("options must be an object");
        }
        CheckFields(options, [], ["maxDepth"], "options");
        if (!options.TryGetProperty("maxDepth", out _))
        {
            return new RiffleOptions();
        }
        int maxDepth = RequireInteger(options, "maxDepth", "options");
        if (maxDepth < 0 || maxDepth > RiffleOptions.MaxDepthLimit)
        {
            throw new CaseFailure("options.maxDepth must be from 0 to 256");
        }
        return new RiffleOptions { MaxDepth = maxDepth };
    }

    public static byte[] ReadFixture(string suite, string relative)
    {
        if (relative.Contains('\\', StringComparison.Ordinal) ||
            relative.StartsWith('/') ||
            relative.Split('/').Contains("..", StringComparer.Ordinal))
        {
            throw new CaseFailure($"fixture path must be relative and use '/' separators: {relative}");
        }
        string suiteFull = Path.GetFullPath(suite);
        string path = Path.GetFullPath(Path.Combine([suiteFull, .. relative.Split('/')]));
        if (!path.StartsWith(suiteFull + Path.DirectorySeparatorChar, StringComparison.Ordinal) &&
            !string.Equals(path, suiteFull, StringComparison.Ordinal))
        {
            throw new CaseFailure($"fixture path leaves the suite directory: {relative}");
        }
        try
        {
            return File.ReadAllBytes(path);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            throw new CaseFailure($"cannot read fixture {relative}: {error.Message}");
        }
    }

    public static RiffleValue BuildTree(JsonElement node)
    {
        if (node.ValueKind == JsonValueKind.String)
        {
            return new RiffleString(node.GetString()!);
        }
        if (!IsObject(node))
        {
            throw new CaseFailure("a tree node must be a string or an object");
        }
        List<JsonProperty> fields = [.. node.EnumerateObject()];
        if (fields.Count != 1)
        {
            throw new CaseFailure("a tree object must have exactly one field");
        }
        string field = fields[0].Name;
        JsonElement body = fields[0].Value;
        switch (field)
        {
            case "null":
                if (body.ValueKind != JsonValueKind.True)
                {
                    throw new CaseFailure("a null tree node must be {\"null\": true}");
                }
                return new RiffleNull();
            case "map":
                {
                    if (body.ValueKind != JsonValueKind.Array)
                    {
                        throw new CaseFailure("a map tree node holds an array of pairs");
                    }
                    HashSet<string> seen = new(StringComparer.Ordinal);
                    List<KeyValuePair<string, RiffleValue>> entries = [];
                    foreach (JsonElement pair in body.EnumerateArray())
                    {
                        if (pair.ValueKind != JsonValueKind.Array)
                        {
                            throw new CaseFailure("a map tree entry must be a [key, value] pair");
                        }
                        List<JsonElement> parts = [.. pair.EnumerateArray()];
                        if (parts.Count != 2 || parts[0].ValueKind != JsonValueKind.String)
                        {
                            throw new CaseFailure("a map tree entry must be a [key, value] pair");
                        }
                        string key = parts[0].GetString()!;
                        if (!seen.Add(key))
                        {
                            throw new CaseFailure("a map tree repeats a key; the manifest is malformed");
                        }
                        entries.Add(new KeyValuePair<string, RiffleValue>(key, BuildTree(parts[1])));
                    }
                    return new RiffleMap(entries);
                }
            case "array":
                {
                    if (body.ValueKind != JsonValueKind.Array)
                    {
                        throw new CaseFailure("an array tree node holds an array");
                    }
                    List<RiffleValue> items = [];
                    foreach (JsonElement item in body.EnumerateArray())
                    {
                        items.Add(BuildTree(item));
                    }
                    return new RiffleArray(items);
                }
            default:
                throw new CaseFailure($"undefined tree field {field}");
        }
    }

    public static bool BytesEqual(byte[] left, byte[] right)
    {
        return left.AsSpan().SequenceEqual(right);
    }
}

public static class Manifest
{
    public static IReadOnlyList<JsonElement> Load(string suite, IReadOnlyList<string> allowedTopLevel)
    {
        byte[] bytes;
        try
        {
            bytes = File.ReadAllBytes(Path.Combine(suite, "manifest.json"));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            throw new ManifestError($"cannot read manifest: {error.Message}");
        }
        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(bytes);
        }
        catch (JsonException error)
        {
            throw new ManifestError($"cannot read manifest: {error.Message}");
        }
        using (document)
        {
            JsonElement root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                throw new ManifestError("the manifest must be a JSON object");
            }
            HashSet<string> seen = new(StringComparer.Ordinal);
            foreach (JsonProperty property in root.EnumerateObject())
            {
                if (!seen.Add(property.Name))
                {
                    throw new ManifestError($"the manifest repeats top-level field {property.Name}");
                }
                if (!allowedTopLevel.Contains(property.Name, StringComparer.Ordinal))
                {
                    throw new ManifestError($"the manifest has undefined top-level field {property.Name}");
                }
            }
            if (!root.TryGetProperty("schemaVersion", out JsonElement version) ||
                version.ValueKind != JsonValueKind.Number ||
                !version.TryGetInt32(out int versionValue) ||
                versionValue != 1)
            {
                throw new ManifestError("the manifest schemaVersion must be 1");
            }
            if (root.TryGetProperty("description", out JsonElement description) &&
                description.ValueKind != JsonValueKind.String)
            {
                throw new ManifestError("the manifest description must be a string");
            }
            if (root.TryGetProperty("defaultEncoding", out JsonElement encoding) &&
                (encoding.ValueKind != JsonValueKind.String ||
                 encoding.GetString() != "UTF-8"))
            {
                throw new ManifestError("the manifest defaultEncoding must be UTF-8");
            }
            if (root.TryGetProperty("defaultLineEndings", out JsonElement lineEndings) &&
                (lineEndings.ValueKind != JsonValueKind.String ||
                 lineEndings.GetString() != "LF"))
            {
                throw new ManifestError("the manifest defaultLineEndings must be LF");
            }
            if (!root.TryGetProperty("cases", out JsonElement casesElement) ||
                casesElement.ValueKind != JsonValueKind.Array)
            {
                throw new ManifestError("the manifest cases must be an array");
            }
            HashSet<string> ids = new(StringComparer.Ordinal);
            List<JsonElement> cases = [];
            foreach (JsonElement entry in casesElement.EnumerateArray())
            {
                if (entry.ValueKind != JsonValueKind.Object ||
                    !entry.TryGetProperty("id", out JsonElement id) ||
                    id.ValueKind != JsonValueKind.String ||
                    !entry.TryGetProperty("expectation", out JsonElement expectation) ||
                    expectation.ValueKind != JsonValueKind.String)
                {
                    throw new ManifestError("every case must be an object with a string id and expectation");
                }
                string idText = id.GetString()!;
                if (!ids.Add(idText))
                {
                    throw new ManifestError($"duplicate case id {idText}");
                }
                cases.Add(entry.Clone());
            }
            if (cases.Count == 0)
            {
                throw new ManifestError("the manifest holds no cases");
            }
            return cases;
        }
    }
}

public static class RunnerCore
{
    public static int RunCases(
        string label,
        string suite,
        IReadOnlyList<JsonElement> cases,
        RunnerConfiguration configuration,
        Action<JsonElement> runOne,
        TextWriter output)
    {
        List<(string Id, string Reason)> failures = [];
        foreach (JsonElement testCase in cases)
        {
            string id = JsonSupport.RequireString(testCase, "id", "case");
            try
            {
                runOne(testCase);
            }
            catch (Exception error)
            {
                failures.Add((id, $"{error.GetType().Name}: {error.Message}"));
            }
        }
        int passed = cases.Count - failures.Count;
        foreach ((string id, string reason) in failures)
        {
            output.WriteLine(configuration.Verbose ? $"FAIL {id}: {reason}" : $"FAIL {id}");
        }
        output.WriteLine($"{label} conformance: {passed}/{cases.Count} passed");
        if (configuration.JsonOutput is not null)
        {
            try
            {
                WriteJson(configuration.JsonOutput, label, cases.Count, passed, failures);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                output.WriteLine($"cannot write JSON summary: {error.Message}");
                return 2;
            }
        }
        return failures.Count == 0 ? 0 : 1;
    }

    private static void WriteJson(
        string path,
        string label,
        int total,
        int passed,
        IReadOnlyList<(string Id, string Reason)> failures)
    {
        using FileStream stream = File.Create(path);
        using Utf8JsonWriter writer = new(stream, new JsonWriterOptions { Indented = true });
        writer.WriteStartObject();
        writer.WriteString("suite", label);
        writer.WriteNumber("total", total);
        writer.WriteNumber("passed", passed);
        writer.WriteStartArray("failures");
        foreach ((string id, string reason) in failures)
        {
            writer.WriteStartObject();
            writer.WriteString("id", id);
            writer.WriteString("reason", reason);
            writer.WriteEndObject();
        }
        writer.WriteEndArray();
        writer.WriteEndObject();
        writer.Flush();
        stream.WriteByte((byte)'\n');
    }
}
