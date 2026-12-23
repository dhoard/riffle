using System.Text;

namespace Riffle;

/// <summary>
/// The stream check of LANGUAGE_SPEC.md §9.2: strict UTF-8 (or unpaired surrogates in text), then a
/// lone CR, then a misplaced U+FEFF, each pass over the whole stream, before any line is read.
/// </summary>
internal static class RiffleDecoder
{
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);

    /// <summary>Counts the Unicode scalar values of <paramref name="text"/> between two UTF-16 indexes.</summary>
    internal static int CodePointCount(string text, int start = 0, int? end = null)
    {
        int limit = end ?? text.Length;
        int count = 0;
        for (int i = start; i < limit; i++)
        {
            char c = text[i];
            if (char.IsHighSurrogate(c) && i + 1 < limit && char.IsLowSurrogate(text[i + 1]))
            {
                i++;
            }
            count++;
        }
        return count;
    }

    /// <summary>Returns the 1-based line and scalar column of UTF-16 index <paramref name="index"/>.</summary>
    internal static SourceLocation PositionOf(string text, int index)
    {
        int line = 1;
        int lineStart = 0;
        for (int i = 0; i < index; i++)
        {
            if (text[i] == '\n')
            {
                line++;
                lineStart = i + 1;
            }
        }
        return new SourceLocation(line, CodePointCount(text, lineStart, index) + 1);
    }

    /// <summary>Decodes input bytes or text and applies the three document-level passes in order.</summary>
    internal static string DecodeAndCheck(ReadOnlySpan<byte> input)
    {
        CheckUtf8(input);
        string text = StrictUtf8.GetString(input);
        CheckLineEndingsAndBom(text);
        return text.Length > 0 && text[0] == '\uFEFF' ? text[1..] : text;
    }

    /// <summary>Validates host text and applies the three document-level passes in order.</summary>
    internal static string DecodeAndCheck(string input)
    {
        ArgumentNullException.ThrowIfNull(input);
        CheckSurrogates(input);
        CheckLineEndingsAndBom(input);
        return input.Length > 0 && input[0] == '\uFEFF' ? input[1..] : input;
    }

    private static void CheckUtf8(ReadOnlySpan<byte> bytes)
    {
        int line = 1;
        int column = 1;
        int i = 0;
        int n = bytes.Length;
        while (i < n)
        {
            byte b = bytes[i];
            if (b < 0x80)
            {
                if (b == 0x0a)
                {
                    line++;
                    column = 1;
                }
                else
                {
                    column++;
                }
                i++;
                continue;
            }
            int need;
            int lower = 0x80;
            int upper = 0xbf;
            if (b >= 0xc2 && b <= 0xdf)
            {
                need = 1;
            }
            else if (b >= 0xe0 && b <= 0xef)
            {
                need = 2;
                if (b == 0xe0)
                {
                    lower = 0xa0;
                }
                else if (b == 0xed)
                {
                    upper = 0x9f;
                }
            }
            else if (b >= 0xf0 && b <= 0xf4)
            {
                need = 3;
                if (b == 0xf0)
                {
                    lower = 0x90;
                }
                else if (b == 0xf4)
                {
                    upper = 0x8f;
                }
            }
            else
            {
                throw MalformedUtf8(line, column);
            }
            for (int k = 1; k <= need; k++)
            {
                if (i + k >= n)
                {
                    throw MalformedUtf8(line, column);
                }
                int c = bytes[i + k];
                int lo = k == 1 ? lower : 0x80;
                int hi = k == 1 ? upper : 0xbf;
                if (c < lo || c > hi)
                {
                    throw MalformedUtf8(line, column);
                }
            }
            i += need + 1;
            column++;
        }
    }

    private static RiffleParseException MalformedUtf8(int line, int column) =>
        new(ParseErrorCategory.INVALID_UTF8, line, column, "malformed UTF-8");

    private static void CheckSurrogates(string text)
    {
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (char.IsHighSurrogate(c))
            {
                char next = i + 1 < text.Length ? text[i + 1] : '\0';
                if (char.IsLowSurrogate(next))
                {
                    i++;
                    continue;
                }
            }
            else if (!char.IsLowSurrogate(c))
            {
                continue;
            }
            SourceLocation at = PositionOf(text, i);
            throw new RiffleParseException(ParseErrorCategory.INVALID_UTF8, at.Line, at.Column, "unpaired surrogate");
        }
    }

    private static void CheckLineEndingsAndBom(string text)
    {
        for (int i = text.IndexOf('\r'); i >= 0; i = text.IndexOf('\r', i + 1))
        {
            if (i + 1 >= text.Length || text[i + 1] != '\n')
            {
                SourceLocation at = PositionOf(text, i);
                throw new RiffleParseException(
                    ParseErrorCategory.INVALID_LINE_ENDING,
                    at.Line,
                    at.Column,
                    "a carriage return is not followed by a line feed");
            }
        }
        if (text.Length > 1)
        {
            int bom = text.IndexOf('\uFEFF', 1);
            if (bom >= 1)
            {
                SourceLocation at = PositionOf(text, bom);
                throw new RiffleParseException(
                    ParseErrorCategory.INVALID_CHARACTER,
                    at.Line,
                    at.Column,
                    "U+FEFF is allowed only as the first character");
            }
        }
    }
}
