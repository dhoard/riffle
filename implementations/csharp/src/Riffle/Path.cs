using System.Globalization;
using System.Text;

namespace Riffle;

/// <summary>One immutable path segment: a map key or a zero-based array index.</summary>
public sealed class RifflePathSegment : IEquatable<RifflePathSegment>
{
    private RifflePathSegment(string? key, int index, bool isKey)
    {
        Key = key;
        Index = index;
        IsKey = isKey;
    }

    /// <summary>Creates a key segment.</summary>
    public RifflePathSegment(string key)
        : this(key ?? throw new ArgumentNullException(nameof(key)), 0, true)
    {
    }

    /// <summary>Creates an index segment.</summary>
    public RifflePathSegment(int index)
        : this(null, index, false)
    {
    }

    /// <summary>Creates a key segment.</summary>
    public static RifflePathSegment ForKey(string key) => new(key);

    /// <summary>Creates an index segment.</summary>
    public static RifflePathSegment ForIndex(int index) => new(index);

    /// <summary>Whether this is a key segment.</summary>
    public bool IsKey { get; }

    /// <summary>Whether this is an index segment.</summary>
    public bool IsIndex => !IsKey;

    /// <summary>The key text when this is a key segment; otherwise null.</summary>
    public string? Key { get; }

    /// <summary>The index when this is an index segment; otherwise zero.</summary>
    public int Index { get; }

    /// <inheritdoc />
    public bool Equals(RifflePathSegment? other)
    {
        if (other is null)
        {
            return false;
        }
        if (IsKey != other.IsKey)
        {
            return false;
        }
        return IsKey ? string.Equals(Key, other.Key, StringComparison.Ordinal) : Index == other.Index;
    }

    /// <inheritdoc />
    public override bool Equals(object? obj) => Equals(obj as RifflePathSegment);

    /// <inheritdoc />
    public override int GetHashCode() => IsKey ? StringComparer.Ordinal.GetHashCode(Key!) : Index;

    /// <inheritdoc />
    public override string ToString() => IsKey ? Key! : $"[{Index.ToString(CultureInfo.InvariantCulture)}]";
}

/// <summary>An absolute path: an immutable sequence of key and index segments relative to some value.</summary>
public sealed class RifflePath : IEquatable<RifflePath>
{
    /// <summary>The largest addressable array index (LANGUAGE_SPEC.md §10.1).</summary>
    public const int MaxIndex = 2147483647;

    private const string MaxIndexText = "2147483647";

    /// <summary>The root path <c>/</c>.</summary>
    public static readonly RifflePath Root = new([]);

    private readonly RifflePathSegment[] _segments;

    private RifflePath(RifflePathSegment[] segments)
    {
        _segments = segments;
    }

    /// <summary>The segments in order.</summary>
    public IReadOnlyList<RifflePathSegment> Segments => _segments;

    /// <summary>Returns whether <paramref name="text"/> matches the key alphabet of LANGUAGE_SPEC.md §6.2.</summary>
    public static bool IsValidKey(string text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return false;
        }
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            bool first = (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';
            if (first)
            {
                continue;
            }
            if (i > 0 && (c == '.' || c == '-'))
            {
                continue;
            }
            return false;
        }
        return true;
    }

    /// <summary>Builds a path from segments. Keys are not checked here; rendering quotes invalid keys.</summary>
    public static RifflePath Of(IEnumerable<RifflePathSegment> segments)
    {
        ArgumentNullException.ThrowIfNull(segments);
        List<RifflePathSegment> list = [];
        foreach (RifflePathSegment segment in segments)
        {
            if (segment is null)
            {
                throw new RiffleAccessException(AccessErrorCategory.INVALID_PATH, "a path segment cannot be null");
            }
            if (segment.IsIndex)
            {
                ValidateIndex(segment.Index);
            }
            list.Add(segment);
        }
        return list.Count == 0 ? Root : new RifflePath([.. list]);
    }

    /// <summary>
    /// Parses the textual absolute path syntax of LANGUAGE_SPEC.md §10.1. The whole text is validated
    /// before it is used; the leftmost fault decides between <c>INVALID_PATH</c> and <c>OUT_OF_RANGE</c>.
    /// </summary>
    public static RifflePath Parse(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        if (text.Length == 0 || text[0] != '/')
        {
            throw Invalid();
        }
        if (text == "/")
        {
            return Root;
        }
        List<RifflePathSegment> segments = [];
        int i = 1;
        int n = text.Length;
        while (true)
        {
            int keyStart = i;
            while (i < n && text[i] != '/' && text[i] != '[')
            {
                i++;
            }
            string key = text[keyStart..i];
            if (!IsValidKey(key))
            {
                throw Invalid();
            }
            segments.Add(RifflePathSegment.ForKey(key));
            while (i < n && text[i] == '[')
            {
                int close = text.IndexOf(']', i + 1);
                if (close < 0)
                {
                    throw Invalid();
                }
                string digits = text[(i + 1)..close];
                if (!IsIndexText(digits))
                {
                    throw Invalid();
                }
                if (digits.Length > MaxIndexText.Length ||
                    (digits.Length == MaxIndexText.Length && string.CompareOrdinal(digits, MaxIndexText) > 0))
                {
                    throw new RiffleAccessException(AccessErrorCategory.OUT_OF_RANGE, "a path index exceeds 2147483647");
                }
                segments.Add(RifflePathSegment.ForIndex(int.Parse(digits, CultureInfo.InvariantCulture)));
                i = close + 1;
            }
            if (i == n)
            {
                break;
            }
            if (text[i] != '/')
            {
                throw Invalid();
            }
            i++;
            if (i == n)
            {
                throw Invalid();
            }
        }
        return new RifflePath([.. segments]);
    }

    /// <summary>Returns this path extended with a key segment.</summary>
    public RifflePath Child(string key) => new([.. _segments, RifflePathSegment.ForKey(key)]);

    /// <summary>Returns this path extended with an index segment.</summary>
    public RifflePath Index(int index)
    {
        ValidateIndex(index);
        return new([.. _segments, RifflePathSegment.ForIndex(index)]);
    }

    /// <summary>Returns this path followed by every segment of <paramref name="other"/>.</summary>
    public RifflePath Concat(RifflePath other)
    {
        ArgumentNullException.ThrowIfNull(other);
        if (other._segments.Length == 0)
        {
            return this;
        }
        if (_segments.Length == 0)
        {
            return other;
        }
        RifflePathSegment[] combined = new RifflePathSegment[_segments.Length + other._segments.Length];
        Array.Copy(_segments, combined, _segments.Length);
        Array.Copy(other._segments, 0, combined, _segments.Length, other._segments.Length);
        return new RifflePath(combined);
    }

    /// <inheritdoc />
    public bool Equals(RifflePath? other)
    {
        if (other is null || _segments.Length != other._segments.Length)
        {
            return false;
        }
        for (int i = 0; i < _segments.Length; i++)
        {
            if (!_segments[i].Equals(other._segments[i]))
            {
                return false;
            }
        }
        return true;
    }

    /// <inheritdoc />
    public override bool Equals(object? obj) => Equals(obj as RifflePath);

    /// <inheritdoc />
    public override int GetHashCode()
    {
        HashCode hash = default;
        foreach (RifflePathSegment segment in _segments)
        {
            hash.Add(segment);
        }
        return hash.ToHashCode();
    }

    /// <summary>
    /// Renders the canonical text. A key outside the alphabet is rendered quoted, which is
    /// diagnostic-only display syntax; a path that starts with an index renders as <c>/[0]</c>.
    /// </summary>
    public override string ToString()
    {
        if (_segments.Length == 0)
        {
            return "/";
        }
        StringBuilder output = new();
        bool first = true;
        foreach (RifflePathSegment segment in _segments)
        {
            if (segment.IsKey)
            {
                output.Append('/').Append(IsValidKey(segment.Key!) ? segment.Key! : QuoteKey(segment.Key!));
            }
            else
            {
                if (first)
                {
                    output.Append('/');
                }
                output.Append('[').Append(segment.Index.ToString(CultureInfo.InvariantCulture)).Append(']');
            }
            first = false;
        }
        return output.ToString();
    }

    /// <summary>Renders a key in the diagnostic quoted form of spec §10.1 for display.</summary>
    internal static string QuoteKey(string key) => "\"" + EscapeString(key) + "\"";

    /// <summary>Applies the diagnostic escape table of LANGUAGE_SPEC.md §10.1.</summary>
    internal static string EscapeString(string text)
    {
        StringBuilder output = new(text.Length);
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            switch (c)
            {
                case '\\':
                    output.Append("\\\\");
                    break;
                case '"':
                    output.Append("\\\"");
                    break;
                case '\n':
                    output.Append("\\n");
                    break;
                case '\r':
                    output.Append("\\r");
                    break;
                case '\t':
                    output.Append("\\t");
                    break;
                case '\b':
                    output.Append("\\b");
                    break;
                case '\f':
                    output.Append("\\f");
                    break;
                default:
                    if (c < 0x20 || c == 0x7f || c == '\uFEFF')
                    {
                        output.Append("\\u").Append(((int)c).ToString("X4", CultureInfo.InvariantCulture));
                    }
                    else
                    {
                        output.Append(c);
                    }
                    break;
            }
        }
        return output.ToString();
    }

    private static RiffleAccessException Invalid() =>
        new(AccessErrorCategory.INVALID_PATH, "not an addressable absolute path");

    private static void ValidateIndex(int index)
    {
        if (index < 0)
        {
            throw new RiffleAccessException(AccessErrorCategory.INVALID_PATH, "an index segment must be a nonnegative integer");
        }
        if (index > MaxIndex)
        {
            throw new RiffleAccessException(AccessErrorCategory.OUT_OF_RANGE, "an index segment exceeds 2147483647");
        }
    }

    private static bool IsIndexText(string digits)
    {
        if (digits.Length == 0)
        {
            return false;
        }
        if (digits == "0")
        {
            return true;
        }
        if (digits[0] < '1' || digits[0] > '9')
        {
            return false;
        }
        for (int i = 1; i < digits.Length; i++)
        {
            if (digits[i] < '0' || digits[i] > '9')
            {
                return false;
            }
        }
        return true;
    }
}
