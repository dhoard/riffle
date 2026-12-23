using System.Text;
using Riffle.Conformance;
using Xunit;

namespace Riffle.Tests;

public sealed class RunnerTests
{
    private sealed class TempDir : IDisposable
    {
        internal TempDir()
        {
            Path = System.IO.Path.Combine(
                System.IO.Path.GetTempPath(),
                "riffle-runner-tests-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(Path);
        }

        internal string Path { get; }

        public void Dispose()
        {
            try
            {
                Directory.Delete(Path, true);
            }
            catch (IOException)
            {
            }
            catch (UnauthorizedAccessException)
            {
            }
        }
    }

    private static (int Code, string Output, string Error) Invoke(params string[] args)
    {
        using StringWriter output = new();
        using StringWriter error = new();
        int code = Cli.Run(args, output, error);
        return (code, output.ToString(), error.ToString());
    }

    private static string LanguageSuite(TempDir temp, string manifest, params (string Path, string Content)[] files)
    {
        string suite = Path.Combine(temp.Path, "lang");
        Directory.CreateDirectory(suite);
        foreach ((string relative, string content) in files)
        {
            string path = Path.Combine([suite, .. relative.Split('/')]);
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path, content, new UTF8Encoding(false));
        }
        File.WriteAllText(Path.Combine(suite, "manifest.json"), manifest, new UTF8Encoding(false));
        return suite;
    }

    private static string ValidLanguageManifest(string caseBody)
    {
        return $$"""
            {
              "schemaVersion": 1,
              "description": "runner test",
              "defaultEncoding": "UTF-8",
              "defaultLineEndings": "LF",
              "cases": [
                {"id": "selftest.case", {{caseBody}}}
              ]
            }
            """;
    }

    [Fact]
    public void RejectsMalformedManifestsAndCaseMetadata()
    {
        using TempDir temp = new();
        string validCase = "\"expectation\": \"valid\", \"input\": \"valid/a.riffle\", \"expectedCanonical\": \"canonical/a.riffle\", \"semantics\": []";

        string suite = LanguageSuite(
            temp,
            "{\"schemaVersion\": 1, \"cases\": [",
            ("valid/a.riffle", "a = x\n"),
            ("canonical/a.riffle", "a = x\n"));
        Assert.Equal(2, Invoke("language", suite).Code);

        string duplicate = LanguageSuite(
            temp,
            """
            {"schemaVersion": 1, "cases": [
              {"id": "same", "expectation": "valid", "input": "valid/a.riffle", "expectedCanonical": "canonical/a.riffle", "semantics": []},
              {"id": "same", "expectation": "valid", "input": "valid/a.riffle", "expectedCanonical": "canonical/a.riffile", "semantics": []}
            ]}
            """);
        Assert.Equal(2, Invoke("language", duplicate).Code);

        string badVersion = LanguageSuite(temp, "{\"schemaVersion\": 2, \"cases\": []}");
        Assert.Equal(2, Invoke("language", badVersion).Code);

        string badEncoding = LanguageSuite(
            temp,
            "{\"schemaVersion\": 1, \"defaultEncoding\": \"UTF-16\", \"cases\": []}");
        Assert.Equal(2, Invoke("language", badEncoding).Code);

        string emptyCases = LanguageSuite(temp, "{\"schemaVersion\": 1, \"cases\": []}");
        Assert.Equal(2, Invoke("language", emptyCases).Code);

        string unknownCaseField = LanguageSuite(
            temp,
            ValidLanguageManifest(validCase + ", \"extra\": true"),
            ("valid/a.riffile", "a = x\n"),
            ("canonical/a.riffile", "a = x\n"));
        (int code, string output, string _) = Invoke("language", unknownCaseField, "-v");
        Assert.Equal(1, code);
        Assert.Contains("undefined field extra", output, StringComparison.Ordinal);

        string missingField = LanguageSuite(
            temp,
            ValidLanguageManifest("\"expectation\": \"valid\", \"input\": \"valid/a.riffle\""),
            ("valid/a.riffle", "a = x\n"));
        Assert.Equal(1, Invoke("language", missingField).Code);
    }

    [Fact]
    public void RejectsBadFixturesOptionsTreesAndPaths()
    {
        using TempDir temp = new();
        string validCase = "\"expectation\": \"valid\", \"input\": \"valid/a.riffle\", \"expectedCanonical\": \"canonical/a.riffle\", \"semantics\": []";

        string missingFixture = LanguageSuite(
            temp,
            ValidLanguageManifest(validCase),
            ("canonical/a.riffle", "a = x\n"));
        (int code, string output, string _) = Invoke("language", missingFixture, "-v");
        Assert.Equal(1, code);
        Assert.Contains("cannot read fixture", output, StringComparison.Ordinal);

        string traversal = LanguageSuite(
            temp,
            ValidLanguageManifest("\"expectation\": \"valid\", \"input\": \"../escape.riffle\", \"expectedCanonical\": \"canonical/a.riffle\", \"semantics\": []"),
            ("canonical/a.riffle", "a = x\n"));
        Assert.Equal(1, Invoke("language", traversal).Code);

        string badOptions = LanguageSuite(
            temp,
            ValidLanguageManifest(validCase + ", \"options\": {\"maxDepth\": 257}"),
            ("valid/a.riffle", "a = x\n"),
            ("canonical/a.riffle", "a = x\n"));
        Assert.Equal(1, Invoke("language", badOptions).Code);

        string badOptionField = LanguageSuite(
            temp,
            ValidLanguageManifest(validCase + ", \"options\": {\"minDepth\": 1}"),
            ("valid/a.riffle", "a = x\n"),
            ("canonical/a.riffle", "a = x\n"));
        Assert.Equal(1, Invoke("language", badOptionField).Code);

        string badEncodingValue = LanguageSuite(
            temp,
            ValidLanguageManifest(validCase + ", \"encoding\": \"latin1\""),
            ("valid/a.riffle", "a = x\n"),
            ("canonical/a.riffle", "a = x\n"));
        Assert.Equal(1, Invoke("language", badEncodingValue).Code);

        string fakeBom = LanguageSuite(
            temp,
            ValidLanguageManifest(validCase + ", \"encoding\": \"UTF-8 with BOM\""),
            ("valid/a.riffle", "a = x\n"),
            ("canonical/a.riffle", "a = x\n"));
        Assert.Equal(1, Invoke("language", fakeBom).Code);

        foreach (string tree in new[]
        {
            "{}",
            "{\"null\": false}",
            "{\"map\": [[\"a\", \"1\"], [\"a\", \"2\"]]}",
            "{\"map\": [[\"a\"]]}",
            "{\"array\": \"not an array\"}",
            "{\"unknown\": []}",
            "42",
        })
        {
            string badTree = LanguageSuite(
                temp,
                ValidLanguageManifest("\"expectation\": \"write-invalid\", \"tree\": " + tree));
            Assert.Equal(1, Invoke("language", badTree).Code);
        }

        string badPathSegments = LanguageSuite(
            temp,
            ValidLanguageManifest("\"expectation\": \"path-valid\", \"path\": \"/a\", \"segments\": [{\"key\": \"b\"}]"));
        Assert.Equal(1, Invoke("language", badPathSegments).Code);

        string badPathError = LanguageSuite(
            temp,
            ValidLanguageManifest("\"expectation\": \"path-invalid\", \"path\": \"/a\", \"error\": \"WRONG_KIND\""));
        Assert.Equal(1, Invoke("language", badPathError).Code);

        string badAccessor = LanguageSuite(
            temp,
            ValidLanguageManifest("\"expectation\": \"valid\", \"input\": \"valid/a.riffle\", \"expectedCanonical\": \"canonical/a.riffle\", \"semantics\": [], \"accessors\": [{\"path\": \"/a\", \"as\": \"string\", \"value\": \"x\", \"error\": \"MISSING\"}]"),
            ("valid/a.riffle", "a = x\n"),
            ("canonical/a.riffle", "a = x\n"));
        Assert.Equal(1, Invoke("language", badAccessor).Code);

        string badSemantic = LanguageSuite(
            temp,
            ValidLanguageManifest("\"expectation\": \"valid\", \"input\": \"valid/a.riffle\", \"expectedCanonical\": \"canonical/a.riffle\", \"semantics\": [{\"path\": \"/a\", \"kind\": \"bogus\"}]"),
            ("valid/a.riffle", "a = x\n"),
            ("canonical/a.riffle", "a = x\n"));
        Assert.Equal(1, Invoke("language", badSemantic).Code);
    }

    [Fact]
    public void WritesJsonSummaryAndHandlesSchemaManifestFailures()
    {
        using TempDir temp = new();
        string suite = LanguageSuite(
            temp,
            ValidLanguageManifest("\"expectation\": \"write\", \"tree\": {\"map\": [[\"a\", \"x\"]]}, \"expectedCanonical\": \"canonical/a.riffle\""),
            ("canonical/a.riffle", "a = x\n"));
        string jsonPath = Path.Combine(temp.Path, "summary.json");
        (int code, string output, string _) = Invoke("language", suite, "--json", jsonPath);
        Assert.Equal(0, code);
        Assert.Contains("language conformance: 1/1 passed", output, StringComparison.Ordinal);
        string json = File.ReadAllText(jsonPath);
        Assert.Contains("\"suite\": \"language\"", json, StringComparison.Ordinal);
        Assert.Contains("\"passed\": 1", json, StringComparison.Ordinal);

        string badSchemaSuite = Path.Combine(temp.Path, "schema");
        Directory.CreateDirectory(Path.Combine(badSchemaSuite, "schemas"));
        File.WriteAllText(
            Path.Combine(badSchemaSuite, "schemas", "s.riffle"),
            "riffleSchema = 0.1.0\nroot {\n    type = map\n}\n");
        File.WriteAllText(
            Path.Combine(badSchemaSuite, "manifest.json"),
            """
            {"schemaVersion": 1, "cases": [
              {"id": "selftest.schema", "expectation": "schema-invalid", "schema": "schemas/s.riffle",
               "problems": [{"category": "INVALID_ROOT", "path": "/root", "line": 1, "extra": 1}]}
            ]}
            """);
        Assert.Equal(1, Invoke("schema", badSchemaSuite).Code);

        File.WriteAllText(
            Path.Combine(badSchemaSuite, "manifest.json"),
            """
            {"schemaVersion": 1, "cases": [
              {"id": "selftest.schema", "expectation": "schema-valid", "schema": "schemas/s.riffle", "extra": 1}
            ]}
            """);
        Assert.Equal(1, Invoke("schema", badSchemaSuite).Code);

        File.WriteAllText(Path.Combine(badSchemaSuite, "manifest.json"), "{\"schemaVersion\": 1}");
        Assert.Equal(2, Invoke("schema", badSchemaSuite).Code);

        Assert.Equal(0, Invoke("--help").Code);
        Assert.Equal(2, Invoke().Code);
    }
}
