namespace Riffle;

/// <summary>The stable parse error categories of LANGUAGE_SPEC.md §10.</summary>
public enum ParseErrorCategory
{
    /// <summary>The <c>INVALID_UTF8</c> category of the specification.</summary>
    INVALID_UTF8,
    /// <summary>The <c>INVALID_LINE_ENDING</c> category of the specification.</summary>
    INVALID_LINE_ENDING,
    /// <summary>The <c>INVALID_CHARACTER</c> category of the specification.</summary>
    INVALID_CHARACTER,
    /// <summary>The <c>INVALID_ESCAPE</c> category of the specification.</summary>
    INVALID_ESCAPE,
    /// <summary>The <c>UNTERMINATED_STRING</c> category of the specification.</summary>
    UNTERMINATED_STRING,
    /// <summary>The <c>INVALID_INDENTATION</c> category of the specification.</summary>
    INVALID_INDENTATION,
    /// <summary>The <c>INVALID_KEY</c> category of the specification.</summary>
    INVALID_KEY,
    /// <summary>The <c>MISSING_ENTRY_DELIMITER</c> category of the specification.</summary>
    MISSING_ENTRY_DELIMITER,
    /// <summary>The <c>TRAILING_TOKENS</c> category of the specification.</summary>
    TRAILING_TOKENS,
    /// <summary>The <c>INVALID_VALUE</c> category of the specification.</summary>
    INVALID_VALUE,
    /// <summary>The <c>DUPLICATE_KEY</c> category of the specification.</summary>
    DUPLICATE_KEY,
    /// <summary>The <c>UNEXPECTED_SEPARATOR</c> category of the specification.</summary>
    UNEXPECTED_SEPARATOR,
    /// <summary>The <c>UNEXPECTED_CLOSER</c> category of the specification.</summary>
    UNEXPECTED_CLOSER,
    /// <summary>The <c>MISMATCHED_CLOSER</c> category of the specification.</summary>
    MISMATCHED_CLOSER,
    /// <summary>The <c>UNCLOSED_COLLECTION</c> category of the specification.</summary>
    UNCLOSED_COLLECTION,
    /// <summary>The <c>UNCLOSED_COMMENT</c> category of the specification.</summary>
    UNCLOSED_COMMENT,
    /// <summary>The <c>RESOURCE_LIMIT_EXCEEDED</c> category of the specification.</summary>
    RESOURCE_LIMIT_EXCEEDED,
}

/// <summary>The access error categories of LANGUAGE_SPEC.md §13.3.</summary>
public enum AccessErrorCategory
{
    /// <summary>The <c>MISSING</c> category of the specification.</summary>
    MISSING,
    /// <summary>The <c>WRONG_KIND</c> category of the specification.</summary>
    WRONG_KIND,
    /// <summary>The <c>INVALID_FORMAT</c> category of the specification.</summary>
    INVALID_FORMAT,
    /// <summary>The <c>OUT_OF_RANGE</c> category of the specification.</summary>
    OUT_OF_RANGE,
    /// <summary>The <c>INVALID_VALUE</c> category of the specification.</summary>
    INVALID_VALUE,
    /// <summary>The <c>INVALID_PATH</c> category of the specification.</summary>
    INVALID_PATH,
}

/// <summary>A 1-based source position. Columns count Unicode scalar values.</summary>
public readonly struct SourceLocation : IEquatable<SourceLocation>
{
    /// <summary>Creates a 1-based source position.</summary>
    public SourceLocation(int line, int column)
    {
        Line = line;
        Column = column;
    }

    /// <summary>The 1-based line.</summary>
    public int Line { get; }

    /// <summary>The 1-based Unicode scalar column.</summary>
    public int Column { get; }

    /// <inheritdoc />
    public bool Equals(SourceLocation other) => Line == other.Line && Column == other.Column;

    /// <inheritdoc />
    public override bool Equals(object? obj) => obj is SourceLocation other && Equals(other);

    /// <inheritdoc />
    public override int GetHashCode() => HashCode.Combine(Line, Column);

    /// <inheritdoc />
    public override string ToString() =>
        string.Create(System.Globalization.CultureInfo.InvariantCulture, $"line {Line}, column {Column}");

    /// <summary>Compares two locations for equality.</summary>
    public static bool operator ==(SourceLocation left, SourceLocation right) => left.Equals(right);

    /// <summary>Compares two locations for inequality.</summary>
    public static bool operator !=(SourceLocation left, SourceLocation right) => !left.Equals(right);
}

/// <summary>The base class of every exception this library throws.</summary>
public class RiffleException : Exception
{
    /// <summary>Creates an exception with a message.</summary>
    public RiffleException(string message)
        : base(message)
    {
    }

    /// <summary>Creates an exception with a message and an inner exception.</summary>
    public RiffleException(string message, Exception innerException)
        : base(message, innerException)
    {
    }
}

/// <summary>A document or stream was rejected by the parser.</summary>
public sealed class RiffleParseException : RiffleException
{
    /// <summary>Creates a parse failure with its stable category and position.</summary>
    public RiffleParseException(ParseErrorCategory category, int line, int column, string detail, RifflePath? path = null)
        : base(string.Create(
            System.Globalization.CultureInfo.InvariantCulture,
            $"{category} at line {line}, column {column}: {detail}"))
    {
        Category = category;
        Line = line;
        Column = column;
        Path = path;
    }

    /// <summary>The stable parse error category.</summary>
    public ParseErrorCategory Category { get; }

    /// <summary>The 1-based line of the fault.</summary>
    public int Line { get; }

    /// <summary>The 1-based Unicode scalar column of the fault.</summary>
    public int Column { get; }

    /// <summary>The path of the value being parsed, when known.</summary>
    public RifflePath? Path { get; }
}

/// <summary>Reading or interpreting a value failed (LANGUAGE_SPEC.md §13.3).</summary>
public sealed class RiffleAccessException : RiffleException
{
    /// <summary>Creates an access failure.</summary>
    public RiffleAccessException(
        AccessErrorCategory category,
        string detail,
        RifflePath? path = null,
        SourceLocation? location = null)
        : base(FormatMessage(category, detail, path, location))
    {
        Category = category;
        Path = path;
        Location = location;
    }

    /// <summary>The stable access error category.</summary>
    public AccessErrorCategory Category { get; }

    /// <summary>The path of the value the read was about, when known.</summary>
    public RifflePath? Path { get; }

    /// <summary>The source location of that value, when it was parsed.</summary>
    public SourceLocation? Location { get; }

    private static string FormatMessage(
        AccessErrorCategory category,
        string detail,
        RifflePath? path,
        SourceLocation? location)
    {
        string message = $"{category}: {detail}";
        if (path is not null)
        {
            message += $" at {path}";
        }
        if (location is { } at)
        {
            message += string.Create(
                System.Globalization.CultureInfo.InvariantCulture,
                $" (line {at.Line}, column {at.Column})");
        }
        return message;
    }
}

/// <summary>A value tree cannot be written canonically (LANGUAGE_SPEC.md §11.2, §12).</summary>
public sealed class RiffleWriteException : RiffleException
{
    /// <summary>Creates a write failure.</summary>
    public RiffleWriteException(string message)
        : base(message)
    {
    }
}

/// <summary>A host configuration is invalid, such as a mismatched schema list.</summary>
public sealed class RiffleConfigurationException : ArgumentException
{
    /// <summary>Creates a configuration failure.</summary>
    public RiffleConfigurationException(string message)
        : base(message)
    {
    }
}

/// <summary>A single-document operation was given a stream that does not hold exactly one document.</summary>
public sealed class RiffleDocumentCountException : RiffleException
{
    /// <summary>Creates a document-count failure for the observed count.</summary>
    public RiffleDocumentCountException(int count)
        : base(string.Create(System.Globalization.CultureInfo.InvariantCulture, $"expected exactly one document, found {count}"))
    {
        Count = count;
    }

    /// <summary>The number of documents that were present.</summary>
    public int Count { get; }
}

/// <summary>An operation would exceed the nesting limit in effect (LANGUAGE_SPEC.md §12, SCHEMA_SPEC.md §14).</summary>
public class RiffleLimitException : RiffleException
{
    /// <summary>Creates a nesting-limit failure.</summary>
    public RiffleLimitException(string message)
        : base(message)
    {
    }

    /// <summary>Creates a nesting-limit failure for one stream document.</summary>
    public RiffleLimitException(string message, int documentIndex)
        : base(message)
    {
        DocumentIndex = documentIndex;
    }

    /// <summary>Creates a nesting-limit failure with an inner exception.</summary>
    public RiffleLimitException(string message, Exception innerException)
        : base(message, innerException)
    {
    }

    /// <summary>The zero-based document index for a stream operation, when known.</summary>
    public int? DocumentIndex { get; }
}

/// <summary>A pattern does not conform to the I-Regexp profile or exceeds a pattern limit.</summary>
public sealed class PatternException : RiffleException
{
    /// <summary>Creates a pattern failure.</summary>
    public PatternException(string message)
        : base(message)
    {
    }
}
