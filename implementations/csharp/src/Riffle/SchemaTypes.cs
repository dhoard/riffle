using System.Collections.ObjectModel;
using System.Globalization;

namespace Riffle;

/// <summary>The problem categories of SCHEMA_SPEC.md §10.</summary>
public enum ProblemCategory
{
    /// <summary>The <c>MISSING</c> category of the specification.</summary>
    MISSING,
    /// <summary>The <c>WRONG_KIND</c> category of the specification.</summary>
    WRONG_KIND,
    /// <summary>The <c>INVALID_FORMAT</c> category of the specification.</summary>
    INVALID_FORMAT,
    /// <summary>The <c>OUT_OF_RANGE</c> category of the specification.</summary>
    OUT_OF_RANGE,
    /// <summary>The <c>NOT_ALLOWED</c> category of the specification.</summary>
    NOT_ALLOWED,
    /// <summary>The <c>PATTERN_MISMATCH</c> category of the specification.</summary>
    PATTERN_MISMATCH,
    /// <summary>The <c>INVALID_LENGTH</c> category of the specification.</summary>
    INVALID_LENGTH,
    /// <summary>The <c>BLANK</c> category of the specification.</summary>
    BLANK,
    /// <summary>The <c>INVALID_SIZE</c> category of the specification.</summary>
    INVALID_SIZE,
    /// <summary>The <c>DUPLICATE</c> category of the specification.</summary>
    DUPLICATE,
    /// <summary>The <c>UNKNOWN_KEY</c> category of the specification.</summary>
    UNKNOWN_KEY,
    /// <summary>The <c>RULE_VIOLATION</c> category of the specification.</summary>
    RULE_VIOLATION,
    /// <summary>The <c>UNSUPPORTED_VERSION</c> category of the specification.</summary>
    UNSUPPORTED_VERSION,
    /// <summary>The <c>INVALID_PATTERN</c> category of the specification.</summary>
    INVALID_PATTERN,
    /// <summary>The <c>INVALID_CONSTRAINT</c> category of the specification.</summary>
    INVALID_CONSTRAINT,
    /// <summary>The <c>INVALID_DEFAULT</c> category of the specification.</summary>
    INVALID_DEFAULT,
    /// <summary>The <c>INVALID_RULE</c> category of the specification.</summary>
    INVALID_RULE,
    /// <summary>The <c>UNKNOWN_DEFINITION</c> category of the specification.</summary>
    UNKNOWN_DEFINITION,
    /// <summary>The <c>UNUSED_DEFINITION</c> category of the specification.</summary>
    UNUSED_DEFINITION,
    /// <summary>The <c>CIRCULAR_DEFINITION</c> category of the specification.</summary>
    CIRCULAR_DEFINITION,
    /// <summary>The <c>INVALID_ROOT</c> category of the specification.</summary>
    INVALID_ROOT,
}

/// <summary>One schema or validation problem (§10). The reason never contains data values.</summary>
public class Problem
{
    /// <summary>Creates a problem with its category, path, optional location, and safe reason.</summary>
    public Problem(ProblemCategory category, RifflePath path, SourceLocation? location, string reason)
    {
        ArgumentNullException.ThrowIfNull(path);
        ArgumentNullException.ThrowIfNull(reason);
        Category = category;
        Path = path;
        Location = location;
        Reason = reason;
    }

    /// <summary>The stable problem category.</summary>
    public ProblemCategory Category { get; }

    /// <summary>The path of the value, key, or missing member the problem is about.</summary>
    public RifflePath Path { get; }

    /// <summary>The location of the offending text; absent for values built in code or inserted by defaults.</summary>
    public SourceLocation? Location { get; }

    /// <summary>A human-readable reason that never holds data from a data document.</summary>
    public string Reason { get; }

    /// <inheritdoc />
    public override string ToString()
    {
        string where = Location is { } at
            ? string.Create(CultureInfo.InvariantCulture, $" (line {at.Line}, column {at.Column})")
            : string.Empty;
        return $"{Category} at {Path}{where}: {Reason}";
    }
}

/// <summary>A problem of one document in a stream, with the document's zero-based index.</summary>
public sealed class DocumentProblem : Problem
{
    /// <summary>Creates a document-indexed copy of <paramref name="problem"/>.</summary>
    public DocumentProblem(int document, Problem problem)
        : base(
            (problem ?? throw new ArgumentNullException(nameof(problem))).Category,
            problem.Path,
            problem.Location,
            problem.Reason)
    {
        Document = document;
    }

    /// <summary>The zero-based document index.</summary>
    public int Document { get; }

    /// <inheritdoc />
    public override string ToString() =>
        string.Create(CultureInfo.InvariantCulture, $"document {Document}: {base.ToString()}");
}

/// <summary>A schema document failed to load (§11).</summary>
public sealed class RiffleSchemaException : RiffleException
{
    /// <summary>Creates a schema-load failure with its ordered problem list.</summary>
    public RiffleSchemaException(IEnumerable<Problem> problems)
        : base(Summarize(problems))
    {
        Problems = new ReadOnlyCollection<Problem>([.. problems]);
    }

    /// <summary>The ordered load problems.</summary>
    public IReadOnlyList<Problem> Problems { get; }

    internal static string Summarize(IReadOnlyList<Problem> problems)
    {
        ArgumentNullException.ThrowIfNull(problems);
        if (problems.Count == 0)
        {
            return "no problems";
        }
        string more = problems.Count > 1
            ? string.Create(CultureInfo.InvariantCulture, $" (and {problems.Count - 1} more problems)")
            : string.Empty;
        return problems[0].ToString() + more;
    }

    private static string Summarize(IEnumerable<Problem> problems)
    {
        ArgumentNullException.ThrowIfNull(problems);
        return Summarize(new ReadOnlyCollection<Problem>([.. problems]));
    }
}

/// <summary>A document failed validation (§12).</summary>
public sealed class RiffleValidationException : RiffleException
{
    /// <summary>Creates a validation failure with its ordered problem list.</summary>
    public RiffleValidationException(IEnumerable<Problem> problems)
        : base(RiffleSchemaException.Summarize(new ReadOnlyCollection<Problem>([.. problems])))
    {
        Problems = new ReadOnlyCollection<Problem>([.. problems]);
    }

    /// <summary>The ordered validation problems.</summary>
    public IReadOnlyList<Problem> Problems { get; }
}

/// <summary>A stream failed validation; no document is returned (§13 Streams).</summary>
public sealed class RiffleStreamValidationException : RiffleException
{
    /// <summary>Creates a stream validation failure with its ordered document-indexed problems.</summary>
    public RiffleStreamValidationException(IEnumerable<DocumentProblem> problems)
        : base(Summarize(new ReadOnlyCollection<DocumentProblem>([.. problems])))
    {
        Problems = new ReadOnlyCollection<DocumentProblem>([.. problems]);
    }

    /// <summary>The ordered document-indexed problems.</summary>
    public IReadOnlyList<DocumentProblem> Problems { get; }

    private static string Summarize(IReadOnlyList<DocumentProblem> problems)
    {
        if (problems.Count == 0)
        {
            return "no problems";
        }
        string more = problems.Count > 1
            ? string.Create(CultureInfo.InvariantCulture, $" (and {problems.Count - 1} more problems)")
            : string.Empty;
        return problems[0].ToString() + more;
    }
}
