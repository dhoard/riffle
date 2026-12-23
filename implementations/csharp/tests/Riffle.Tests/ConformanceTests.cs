using System.Text;
using System.Text.RegularExpressions;
using Riffle.Conformance;
using Xunit;

namespace Riffle.Tests;

public sealed class ConformanceTests
{
    [Fact]
    public void LanguageSuitePassesThroughPublicSurface()
    {
        using StringWriter output = new();
        int code = LanguageRunner.Run(TestPaths.LanguageSuite, new RunnerConfiguration(), output);
        Assert.Equal(0, code);
        Match match = Regex.Match(output.ToString(), @"language conformance: (\d+)/(\d+) passed");
        Assert.True(match.Success, output.ToString());
        Assert.True(int.Parse(match.Groups[1].Value, System.Globalization.CultureInfo.InvariantCulture) > 0);
        Assert.Equal(match.Groups[1].Value, match.Groups[2].Value);
    }

    [Fact]
    public void SchemaSuitePassesThroughPublicSurface()
    {
        using StringWriter output = new();
        int code = SchemaRunner.Run(TestPaths.SchemaSuite, new RunnerConfiguration(), output);
        Assert.Equal(0, code);
        Match match = Regex.Match(output.ToString(), @"schema conformance: (\d+)/(\d+) passed");
        Assert.True(match.Success, output.ToString());
        Assert.True(int.Parse(match.Groups[1].Value, System.Globalization.CultureInfo.InvariantCulture) > 0);
        Assert.Equal(match.Groups[1].Value, match.Groups[2].Value);
    }

    [Fact]
    public void RunnerSelfTestPasses()
    {
        using StringWriter output = new();
        Assert.Equal(0, SelfTest.Run(output));
        Assert.Contains("conformance runner self-test passed", output.ToString(), StringComparison.Ordinal);
    }

    [Fact]
    public void EmbeddedMetaSchemaMatchesCorpusCopyAndValidatesItself()
    {
        string fixture = Encoding.UTF8.GetString(File.ReadAllBytes(TestPaths.MetaSchemaFixture));
        Assert.Equal(fixture, RiffleSchema.MetaSchemaText);
        RiffleSchema meta = RiffleSchema.Load(RiffleSchema.MetaSchemaText);
        RiffleMap document = RiffleCodec.ParseOne(RiffleSchema.MetaSchemaText);
        Assert.Empty(meta.Validate(document));
        Assert.Equal(UnicodeCategories.UnicodeVersion, "17.0.0");
    }
}
