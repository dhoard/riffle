using System.Globalization;

namespace Riffle;

/// <summary>Hand-written interpretations of LANGUAGE_SPEC.md §13 without host number parsing.</summary>
public static class RiffleInterpreter
{
    /// <summary>Interprets a string as a signed 64-bit integer.</summary>
    public static long InterpretInt64(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        if (!IsIntegerText(text))
        {
            throw new RiffleAccessException(AccessErrorCategory.INVALID_FORMAT, "not an integer");
        }
        bool negative = text[0] == '-';
        int start = negative ? 1 : 0;
        ulong limit = negative ? 9223372036854775808UL : 9223372036854775807UL;
        ulong magnitude = 0;
        for (int i = start; i < text.Length; i++)
        {
            int digit = text[i] - '0';
            if (magnitude > (limit - (ulong)digit) / 10UL)
            {
                throw new RiffleAccessException(
                    AccessErrorCategory.OUT_OF_RANGE,
                    "outside the signed 64-bit integer range");
            }
            magnitude = (magnitude * 10UL) + (ulong)digit;
        }
        if (negative)
        {
            return magnitude == 9223372036854775808UL ? long.MinValue : -(long)magnitude;
        }
        return (long)magnitude;
    }

    /// <summary>Interprets a string as a signed 32-bit integer.</summary>
    public static int InterpretInt32(string text)
    {
        long value = InterpretInt64(text);
        if (value < int.MinValue || value > int.MaxValue)
        {
            throw new RiffleAccessException(
                AccessErrorCategory.OUT_OF_RANGE,
                "outside the signed 32-bit integer range");
        }
        return (int)value;
    }

    /// <summary>Interprets a string as a boolean: exactly <c>true</c> or <c>false</c>.</summary>
    public static bool InterpretBoolean(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        if (string.Equals(text, "true", StringComparison.Ordinal))
        {
            return true;
        }
        if (string.Equals(text, "false", StringComparison.Ordinal))
        {
            return false;
        }
        throw new RiffleAccessException(AccessErrorCategory.INVALID_FORMAT, "not a boolean");
    }

    /// <summary>Returns whether <paramref name="text"/> matches the integer grammar.</summary>
    internal static bool IsIntegerText(string text) => ScanInteger(text) == text.Length && text.Length > 0;

    /// <summary>Returns the index after <c>-?(0|[1-9][0-9]*)</c> starting at 0, or -1.</summary>
    internal static int ScanInteger(string text)
    {
        int i = 0;
        if (text.Length > 0 && text[0] == '-')
        {
            i = 1;
        }
        if (i >= text.Length)
        {
            return -1;
        }
        char c = text[i];
        if (c == '0')
        {
            return i + 1;
        }
        if (c < '1' || c > '9')
        {
            return -1;
        }
        i++;
        while (i < text.Length && IsDigit(text[i]))
        {
            i++;
        }
        return i;
    }

    /// <summary>Returns whether <paramref name="c"/> is an ASCII decimal digit.</summary>
    internal static bool IsDigit(char c) => c >= '0' && c <= '9';
}

/// <summary>
/// An exact decimal (LANGUAGE_SPEC.md §13.2): <c>(-1)^sign * coefficient * 10^exponent</c>, normalized so
/// that the coefficient has no leading or trailing zeros, and zero is <c>0E0</c> with no sign.
/// </summary>
public sealed class RiffleDecimal : IEquatable<RiffleDecimal>, IComparable<RiffleDecimal>
{
    private const long ExponentMin = -2147483647L;
    private const long ExponentMax = 2147483648L;
    private const long Saturation = 10000000000L;

    /// <summary>The canonical zero, <c>0E0</c>.</summary>
    public static readonly RiffleDecimal Zero = new(false, "0", 0);

    private RiffleDecimal(bool negative, string coefficient, long exponent)
    {
        Negative = negative;
        CoefficientText = coefficient;
        Exponent = exponent;
    }

    /// <summary>Whether the value is negative; zero is never negative.</summary>
    public bool Negative { get; }

    /// <summary>The coefficient digits, without leading or trailing zeros; <c>0</c> for zero.</summary>
    public string Coefficient => CoefficientText;

    /// <summary>The normalized exponent.</summary>
    public long Exponent { get; }

    private string CoefficientText { get; }

    /// <summary>Parses the decimal grammar of LANGUAGE_SPEC.md §13.1 and normalizes it as §13.2 requires.</summary>
    public static RiffleDecimal Parse(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        int intEnd = RiffleInterpreter.ScanInteger(text);
        if (intEnd < 0 || text.Length == 0)
        {
            throw InvalidFormat();
        }
        bool negative = text[0] == '-';
        string intDigits = text[(negative ? 1 : 0)..intEnd];
        int i = intEnd;
        string fracDigits = string.Empty;
        if (i < text.Length && text[i] == '.')
        {
            int start = i + 1;
            i = start;
            while (i < text.Length && RiffleInterpreter.IsDigit(text[i]))
            {
                i++;
            }
            if (i == start)
            {
                throw InvalidFormat();
            }
            fracDigits = text[start..i];
        }
        long exponentValue = 0;
        if (i < text.Length && (text[i] == 'e' || text[i] == 'E'))
        {
            i++;
            bool exponentNegative = false;
            if (i < text.Length && (text[i] == '+' || text[i] == '-'))
            {
                exponentNegative = text[i] == '-';
                i++;
            }
            int start = i;
            while (i < text.Length && RiffleInterpreter.IsDigit(text[i]))
            {
                i++;
            }
            if (i == start)
            {
                throw InvalidFormat();
            }
            long magnitude = 0;
            for (int k = start; k < i; k++)
            {
                int digit = text[k] - '0';
                if (magnitude > (Saturation - digit) / 10L)
                {
                    magnitude = Saturation;
                }
                else
                {
                    magnitude = (magnitude * 10L) + digit;
                }
            }
            exponentValue = exponentNegative ? -magnitude : magnitude;
        }
        if (i != text.Length)
        {
            throw InvalidFormat();
        }
        string digits = intDigits + fracDigits;
        int first = 0;
        while (first < digits.Length && digits[first] == '0')
        {
            first++;
        }
        if (first == digits.Length)
        {
            return Zero;
        }
        int last = digits.Length;
        while (digits[last - 1] == '0')
        {
            last--;
        }
        int trailing = digits.Length - last;
        long exponent = (exponentValue - fracDigits.Length) + trailing;
        if (exponent < ExponentMin || exponent > ExponentMax)
        {
            throw new RiffleAccessException(
                AccessErrorCategory.OUT_OF_RANGE,
                "the decimal exponent is outside the supported range");
        }
        return new RiffleDecimal(negative, digits[first..last], exponent);
    }

    /// <summary>Returns whether this decimal is zero.</summary>
    public bool IsZero() => string.Equals(CoefficientText, "0", StringComparison.Ordinal);

    /// <inheritdoc />
    public bool Equals(RiffleDecimal? other) =>
        other is not null &&
        Negative == other.Negative &&
        string.Equals(CoefficientText, other.CoefficientText, StringComparison.Ordinal) &&
        Exponent == other.Exponent;

    /// <inheritdoc />
    public override bool Equals(object? obj) => Equals(obj as RiffleDecimal);

    /// <inheritdoc />
    public override int GetHashCode() => HashCode.Combine(Negative, CoefficientText, Exponent);

    /// <summary>Compares this decimal with another mathematically.</summary>
    public int CompareTo(RiffleDecimal? other)
    {
        if (other is null)
        {
            return 1;
        }
        return Compare(other);
    }

    /// <summary>
    /// Returns a negative number, zero, or a positive number as this is less than, equal to, or
    /// greater than <paramref name="other"/>.
    /// </summary>
    public int Compare(RiffleDecimal other)
    {
        ArgumentNullException.ThrowIfNull(other);
        if (IsZero() || other.IsZero())
        {
            int left = IsZero() ? 0 : (Negative ? -1 : 1);
            int right = other.IsZero() ? 0 : (other.Negative ? -1 : 1);
            return left - right;
        }
        if (Negative != other.Negative)
        {
            return Negative ? -1 : 1;
        }
        int magnitude = CompareMagnitude(this, other);
        return Negative ? -magnitude : magnitude;
    }

    /// <summary>Renders the normalized form <c>[-]coefficientEexponent</c>, such as <c>15E-1</c> or <c>0E0</c>.</summary>
    public override string ToString() =>
        string.Create(
            CultureInfo.InvariantCulture,
            $"{(Negative ? "-" : string.Empty)}{CoefficientText}E{Exponent}");

    private static RiffleAccessException InvalidFormat() =>
        new(AccessErrorCategory.INVALID_FORMAT, "not a decimal");

    private static int CompareMagnitude(RiffleDecimal left, RiffleDecimal right)
    {
        long leftTop = left.CoefficientText.Length - 1L + left.Exponent;
        long rightTop = right.CoefficientText.Length - 1L + right.Exponent;
        if (leftTop != rightTop)
        {
            return leftTop < rightTop ? -1 : 1;
        }
        int length = Math.Max(left.CoefficientText.Length, right.CoefficientText.Length);
        for (int i = 0; i < length; i++)
        {
            char a = i < left.CoefficientText.Length ? left.CoefficientText[i] : '0';
            char b = i < right.CoefficientText.Length ? right.CoefficientText[i] : '0';
            if (a != b)
            {
                return a < b ? -1 : 1;
            }
        }
        return 0;
    }
}
