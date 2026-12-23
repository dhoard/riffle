using System.Text;

namespace Riffle;

/// <summary>Parsing and canonical writing entry points for Riffle 0.1.0.</summary>
public static class RiffleCodec
{
    /// <summary>The portable nesting limit of LANGUAGE_SPEC.md §12.</summary>
    public const int MaxDepth = RiffleOptions.MaxDepthLimit;

    private static readonly UTF8Encoding Utf8NoBom = new(false);

    /// <summary>
    /// Parses a stream (LANGUAGE_SPEC.md §9.2) into a non-empty read-only list of root maps.
    /// Accepts UTF-8 bytes; throws <see cref="RiffleParseException"/> for any invalid input.
    /// </summary>
    public static IReadOnlyList<RiffleMap> Parse(ReadOnlySpan<byte> input, RiffleOptions? options = null)
    {
        int maxDepth = RiffleOptions.Resolve(options);
        string text = RiffleDecoder.DecodeAndCheck(input);
        return new RiffleParser(text, maxDepth).Parse();
    }

    /// <summary>Parses host text into a non-empty read-only list of root maps.</summary>
    public static IReadOnlyList<RiffleMap> Parse(string input, RiffleOptions? options = null)
    {
        ArgumentNullException.ThrowIfNull(input);
        int maxDepth = RiffleOptions.Resolve(options);
        string text = RiffleDecoder.DecodeAndCheck(input);
        return new RiffleParser(text, maxDepth).Parse();
    }

    /// <summary>Parses input that must hold exactly one document.</summary>
    public static RiffleMap ParseOne(ReadOnlySpan<byte> input, RiffleOptions? options = null)
    {
        IReadOnlyList<RiffleMap> documents = Parse(input, options);
        if (documents.Count != 1)
        {
            throw new RiffleDocumentCountException(documents.Count);
        }
        return documents[0];
    }

    /// <summary>Parses host text that must hold exactly one document.</summary>
    public static RiffleMap ParseOne(string input, RiffleOptions? options = null)
    {
        IReadOnlyList<RiffleMap> documents = Parse(input, options);
        if (documents.Count != 1)
        {
            throw new RiffleDocumentCountException(documents.Count);
        }
        return documents[0];
    }

    /// <summary>Writes a non-empty list of documents as a canonical stream (LANGUAGE_SPEC.md §11.1).</summary>
    public static string Write(IReadOnlyList<RiffleValue> documents, RiffleOptions? options = null) =>
        RiffleWriter.WriteAll(documents, options);

    /// <summary>Writes one document canonically.</summary>
    public static string WriteOne(RiffleValue document, RiffleOptions? options = null)
    {
        ArgumentNullException.ThrowIfNull(document);
        return RiffleWriter.WriteAll([document], options);
    }

    /// <summary>Writes a non-empty list of documents as canonical UTF-8 bytes.</summary>
    public static byte[] WriteUtf8(IReadOnlyList<RiffleValue> documents, RiffleOptions? options = null) =>
        Utf8NoBom.GetBytes(Write(documents, options));

    /// <summary>Writes one document as canonical UTF-8 bytes.</summary>
    public static byte[] WriteOneUtf8(RiffleValue document, RiffleOptions? options = null) =>
        Utf8NoBom.GetBytes(WriteOne(document, options));
}
