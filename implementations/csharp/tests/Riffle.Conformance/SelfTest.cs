using System.Text;

namespace Riffle.Conformance;

/// <summary>Exercises the runners' three exit outcomes with owned temporary fixtures.</summary>
public static class SelfTest
{
    public static int Run(TextWriter output)
    {
        string root = Path.Combine(
            Path.GetTempPath(),
            "riffle-conformance-selftest-" + Guid.NewGuid().ToString("N"));
        try
        {
            Directory.CreateDirectory(root);
            LanguagePasses(root);
            LanguageFails(root);
            LanguageManifestRejected(root);
            SchemaPasses(root);
            SchemaFails(root);
            SchemaManifestRejected(root);
            BadInvocation(output);
            MissingManifest(root);
            output.WriteLine("conformance runner self-test passed");
            return 0;
        }
        catch (Exception error)
        {
            output.WriteLine($"conformance runner self-test failed: {error.GetType().Name}: {error.Message}");
            return 1;
        }
        finally
        {
            try
            {
                Directory.Delete(root, true);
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

    private static void Expect(bool condition, string message)
    {
        if (!condition)
        {
            throw new InvalidOperationException(message);
        }
    }

    private static string MakeLanguageSuite(string root, string name, string expectationFields)
    {
        string suite = Path.Combine(root, name);
        Directory.CreateDirectory(Path.Combine(suite, "valid"));
        Directory.CreateDirectory(Path.Combine(suite, "canonical"));
        File.WriteAllBytes(Path.Combine(suite, "valid", "a.riffle"), Encoding.UTF8.GetBytes("a = x\n"));
        File.WriteAllBytes(Path.Combine(suite, "canonical", "a.riffle"), Encoding.UTF8.GetBytes("a = x\n"));
        File.WriteAllText(
            Path.Combine(suite, "manifest.json"),
            $$"""
            {
              "schemaVersion": 1,
              "description": "self-test",
              "defaultEncoding": "UTF-8",
              "defaultLineEndings": "LF",
              "cases": [
                {"id": "selftest.case", {{expectationFields}}}
              ]
            }
            """);
        return suite;
    }

    private static void LanguagePasses(string root)
    {
        string suite = MakeLanguageSuite(
            root,
            "lang-pass",
            "\"expectation\": \"valid\", \"input\": \"valid/a.riffle\", \"expectedCanonical\": \"canonical/a.riffle\", \"semantics\": []");
        (int code, string output, string error) = Invoke("language", suite);
        Expect(code == 0, $"language pass exited {code}: {output} {error}");
        Expect(output.Contains("language conformance: 1/1 passed", StringComparison.Ordinal), "missing summary");
    }

    private static void LanguageFails(string root)
    {
        string suite = MakeLanguageSuite(
            root,
            "lang-fail",
            "\"expectation\": \"invalid\", \"input\": \"valid/a.riffle\", \"errorCategory\": \"INVALID_VALUE\", \"errorLine\": 1");
        (int code, string output, string _) = Invoke("language", suite);
        Expect(code == 1, $"language failure exited {code}");
        Expect(output.Contains("language conformance: 0/1 passed", StringComparison.Ordinal), "missing failure summary");
    }

    private static void LanguageManifestRejected(string root)
    {
        string suite = Path.Combine(root, "lang-reject");
        Directory.CreateDirectory(suite);
        File.WriteAllText(
            Path.Combine(suite, "manifest.json"),
            """{"schemaVersion": 1, "unknown": true, "cases": []}""");
        (int code, string _, string _) = Invoke("language", suite);
        Expect(code == 2, $"language manifest rejection exited {code}");
    }

    private static string MakeSchemaSuite(string root, string name, string expectationFields)
    {
        string suite = Path.Combine(root, name);
        Directory.CreateDirectory(Path.Combine(suite, "schemas"));
        File.WriteAllText(
            Path.Combine(suite, "schemas", "s.riffle"),
            "riffleSchema = 0.1.0\nroot {\n    type = map\n}\n");
        File.WriteAllText(
            Path.Combine(suite, "manifest.json"),
            $$"""
            {
              "schemaVersion": 1,
              "cases": [
                {"id": "selftest.schema", {{expectationFields}}}
              ]
            }
            """);
        return suite;
    }

    private static void SchemaPasses(string root)
    {
        string suite = MakeSchemaSuite(
            root,
            "schema-pass",
            "\"expectation\": \"schema-valid\", \"schema\": \"schemas/s.riffle\"");
        (int code, string output, string error) = Invoke("schema", suite);
        Expect(code == 0, $"schema pass exited {code}: {output} {error}");
        Expect(output.Contains("schema conformance: 1/1 passed", StringComparison.Ordinal), "missing summary");
    }

    private static void SchemaFails(string root)
    {
        string suite = MakeSchemaSuite(
            root,
            "schema-fail",
            "\"expectation\": \"schema-invalid\", \"schema\": \"schemas/s.riffle\", \"problems\": [{\"category\": \"INVALID_ROOT\", \"path\": \"/root\", \"line\": 1}]");
        (int code, string output, string _) = Invoke("schema", suite);
        Expect(code == 1, $"schema failure exited {code}");
        Expect(output.Contains("schema conformance: 0/1 passed", StringComparison.Ordinal), "missing failure summary");
    }

    private static void SchemaManifestRejected(string root)
    {
        string suite = Path.Combine(root, "schema-reject");
        Directory.CreateDirectory(suite);
        File.WriteAllText(
            Path.Combine(suite, "manifest.json"),
            """{"schemaVersion": 1, "description": "not allowed", "cases": []}""");
        (int code, string _, string _) = Invoke("schema", suite);
        Expect(code == 2, $"schema manifest rejection exited {code}");
    }

    private static void BadInvocation(TextWriter output)
    {
        (int code, string _, string error) = Invoke("bogus");
        Expect(code == 2, $"bad invocation exited {code}");
        Expect(error.Length > 0, "bad invocation printed no message");
        output.WriteLine("conformance runner self-test checked bad invocation");
    }

    private static void MissingManifest(string root)
    {
        string suite = Path.Combine(root, "missing-suite");
        Directory.CreateDirectory(suite);
        (int code, string _, string _) = Invoke("language", suite);
        Expect(code == 2, $"missing manifest exited {code}");
    }
}
