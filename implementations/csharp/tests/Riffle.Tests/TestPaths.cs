namespace Riffle.Tests;

internal static class TestPaths
{
    static TestPaths()
    {
        DirectoryInfo? directory = new(AppContext.BaseDirectory);
        while (directory is not null)
        {
            if (File.Exists(Path.Combine(directory.FullName, "conformance", "manifest.json")))
            {
                Root = directory.FullName;
                break;
            }
            directory = directory.Parent;
        }
        if (Root is null)
        {
            throw new InvalidOperationException("cannot find the repository root from the test binary");
        }
    }

    internal static string Root { get; }

    internal static string LanguageSuite => Path.Combine(Root, "conformance");

    internal static string SchemaSuite => Path.Combine(Root, "conformance", "schema");

    internal static string MetaSchemaFixture => Path.Combine(SchemaSuite, "meta-schema.riffle");
}
