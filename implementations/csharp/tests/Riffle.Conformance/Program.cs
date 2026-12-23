namespace Riffle.Conformance;

/// <summary>Command-line entry point for the language and schema conformance runners.</summary>
public static class Program
{
    public static int Main(string[] args) => Cli.Run(args, Console.Out, Console.Error);

    public static int RunForTests(string[] args, TextWriter output, TextWriter error) => Cli.Run(args, output, error);
}

public static class Cli
{
    public static int Run(string[] args, TextWriter output, TextWriter error)
    {
        if (args.Length == 0)
        {
            WriteUsage(error);
            return 2;
        }
        if (args[0] is "-h" or "--help")
        {
            WriteUsage(output);
            return 0;
        }
        if (args[0] == "selftest")
        {
            return SelfTest.Run(output);
        }
        if (args[0] is not ("language" or "schema"))
        {
            error.WriteLine($"unknown mode: {args[0]}");
            WriteUsage(error);
            return 2;
        }
        string mode = args[0];
        string defaultSuite = mode == "language" ? "../../conformance" : "../../conformance/schema";
        string? suite = null;
        string? json = null;
        bool verbose = false;
        for (int i = 1; i < args.Length; i++)
        {
            string arg = args[i];
            if (arg == "--suite" && i + 1 < args.Length)
            {
                suite = args[++i];
            }
            else if (arg == "--json" && i + 1 < args.Length)
            {
                json = args[++i];
            }
            else if (arg is "-v" or "--verbose")
            {
                verbose = true;
            }
            else if (arg.StartsWith('-'))
            {
                error.WriteLine($"unknown argument: {arg}");
                WriteUsage(error);
                return 2;
            }
            else if (suite is null)
            {
                suite = arg;
            }
            else
            {
                error.WriteLine($"unexpected argument: {arg}");
                WriteUsage(error);
                return 2;
            }
        }
        RunnerConfiguration configuration = new() { Verbose = verbose, JsonOutput = json };
        string selectedSuite = suite ?? defaultSuite;
        return mode == "language"
            ? LanguageRunner.Run(selectedSuite, configuration, output)
            : SchemaRunner.Run(selectedSuite, configuration, output);
    }

    private static void WriteUsage(TextWriter writer)
    {
        writer.WriteLine("usage: Riffle.Conformance language [SUITE] [--suite DIR] [--json OUT] [-v]");
        writer.WriteLine("       Riffle.Conformance schema [SUITE] [--suite DIR] [--json OUT] [-v]");
        writer.WriteLine("       Riffle.Conformance selftest");
    }
}
