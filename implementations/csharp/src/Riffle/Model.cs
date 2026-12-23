using System.Collections;
using System.Globalization;

namespace Riffle;

/// <summary>The four Riffle value kinds.</summary>
public enum ValueKind
{
    /// <summary>A string of Unicode scalar values other than U+0000.</summary>
    String,

    /// <summary>Explicit null, distinct from absence and from text.</summary>
    Null,

    /// <summary>An ordered map from string keys to values.</summary>
    Map,

    /// <summary>An ordered sequence of values.</summary>
    Array,
}

/// <summary>The common base of the four value kinds. Values are immutable.</summary>
public abstract class RiffleValue
{
    /// <summary>Creates a value with optional source metadata.</summary>
    protected RiffleValue(ValueKind kind, SourceLocation? location, RifflePath? path)
    {
        Kind = kind;
        Location = location;
        Path = path;
    }

    /// <summary>The value kind.</summary>
    public ValueKind Kind { get; }

    /// <summary>Where the value was parsed, when it was parsed; values built in code have none.</summary>
    public SourceLocation? Location { get; }

    /// <summary>The absolute path of the value in its parsed document, when it was parsed.</summary>
    public RifflePath? Path { get; }

    /// <summary>Returns whether this value is explicit null.</summary>
    public bool IsNull() => Kind == ValueKind.Null;

    /// <summary>Returns the string, or throws <c>WRONG_KIND</c>.</summary>
    public virtual string AsString() => throw WrongKind("string");

    /// <summary>Returns this explicit null, or throws <c>WRONG_KIND</c>.</summary>
    public virtual RiffleNull AsNull() => throw WrongKind("null");

    /// <summary>Returns this map, or throws <c>WRONG_KIND</c>.</summary>
    public virtual RiffleMap AsMap() => throw WrongKind("map");

    /// <summary>Returns this array, or throws <c>WRONG_KIND</c>.</summary>
    public virtual RiffleArray AsArray() => throw WrongKind("array");

    /// <summary>Interprets the string as a signed 32-bit integer (LANGUAGE_SPEC.md §13.1).</summary>
    public int AsInt32() => Interpret(RiffleInterpreter.InterpretInt32);

    /// <summary>Interprets the string as a signed 64-bit integer (LANGUAGE_SPEC.md §13.1).</summary>
    public long AsInt64() => Interpret(RiffleInterpreter.InterpretInt64);

    /// <summary>Interprets the string as an exact decimal (LANGUAGE_SPEC.md §13.1, §13.2).</summary>
    public RiffleDecimal AsDecimal() => Interpret(RiffleDecimal.Parse);

    /// <summary>Interprets the string as a boolean (LANGUAGE_SPEC.md §13.1).</summary>
    public bool AsBoolean() => Interpret(RiffleInterpreter.InterpretBoolean);

    /// <summary>
    /// Resolves an absolute path (LANGUAGE_SPEC.md §10.1) against this value. Throws
    /// <see cref="RiffleAccessException"/> with <c>MISSING</c>, <c>WRONG_KIND</c>, <c>INVALID_PATH</c>,
    /// or <c>OUT_OF_RANGE</c> (LANGUAGE_SPEC.md §13.3).
    /// </summary>
    public RiffleValue Get(string path) => Get(RifflePath.Parse(path));

    /// <summary>Resolves a prepared absolute path against this value.</summary>
    public RiffleValue Get(RifflePath path)
    {
        ArgumentNullException.ThrowIfNull(path);
        RiffleValue current = this;
        RifflePath relative = RifflePath.Root;
        foreach (RifflePathSegment segment in path.Segments)
        {
            RifflePath here = current.Path ?? relative;
            if (segment.IsKey)
            {
                string key = segment.Key!;
                if (current is not RiffleMap map)
                {
                    throw new RiffleAccessException(
                        AccessErrorCategory.WRONG_KIND,
                        $"a key segment needs a map, found {KindText(current.Kind)}",
                        here,
                        current.Location);
                }
                RiffleValue? next = map.Member(key);
                relative = relative.Child(key);
                if (next is null)
                {
                    throw new RiffleAccessException(
                        AccessErrorCategory.MISSING,
                        "no such key",
                        here.Child(key),
                        current.Location);
                }
                current = next;
            }
            else
            {
                if (current is not RiffleArray array)
                {
                    throw new RiffleAccessException(
                        AccessErrorCategory.WRONG_KIND,
                        $"an index segment needs an array, found {KindText(current.Kind)}",
                        here,
                        current.Location);
                }
                relative = relative.Index(segment.Index);
                if (segment.Index >= array.Count)
                {
                    throw new RiffleAccessException(
                        AccessErrorCategory.MISSING,
                        "no such index",
                        here.Index(segment.Index),
                        current.Location);
                }
                current = array[segment.Index];
            }
        }
        return current;
    }

    /// <summary>Like <see cref="Get(RifflePath)"/>, but returns null for <c>MISSING</c> only.</summary>
    public RiffleValue? TryGet(string path) => TryGet(RifflePath.Parse(path));

    /// <summary>Like <see cref="Get(RifflePath)"/>, but returns null for <c>MISSING</c> only.</summary>
    public RiffleValue? TryGet(RifflePath path)
    {
        try
        {
            return Get(path);
        }
        catch (RiffleAccessException error) when (error.Category == AccessErrorCategory.MISSING)
        {
            return null;
        }
    }

    /// <summary>Returns whether a value exists at the path; only <c>MISSING</c> is suppressed.</summary>
    public bool Exists(string path) => TryGet(path) is not null;

    /// <summary>Semantic equality (LANGUAGE_SPEC.md §3.2): metadata and map entry order are ignored.</summary>
    public bool Equals(RiffleValue? other) => ValuesEqual(this, other);

    /// <summary>Semantic equality of two value trees, computed without recursion.</summary>
    public static bool ValuesEqual(RiffleValue? left, RiffleValue? right)
    {
        if (ReferenceEquals(left, right))
        {
            return true;
        }
        if (left is null || right is null)
        {
            return false;
        }
        List<(RiffleValue Left, RiffleValue Right)> stack = [(left, right)];
        while (stack.Count > 0)
        {
            (RiffleValue x, RiffleValue y) = stack[^1];
            stack.RemoveAt(stack.Count - 1);
            if (ReferenceEquals(x, y))
            {
                continue;
            }
            if (x.Kind != y.Kind)
            {
                return false;
            }
            switch (x)
            {
                case RiffleString xs:
                    if (!string.Equals(xs.Value, ((RiffleString)y).Value, StringComparison.Ordinal))
                    {
                        return false;
                    }
                    break;
                case RiffleMap xm:
                    RiffleMap ym = (RiffleMap)y;
                    if (xm.Count != ym.Count)
                    {
                        return false;
                    }
                    foreach (KeyValuePair<string, RiffleValue> entry in xm.Entries)
                    {
                        RiffleValue? match = ym.Member(entry.Key);
                        if (match is null)
                        {
                            return false;
                        }
                        stack.Add((entry.Value, match));
                    }
                    break;
                case RiffleArray xa:
                    RiffleArray ya = (RiffleArray)y;
                    if (xa.Count != ya.Count)
                    {
                        return false;
                    }
                    for (int i = 0; i < xa.Count; i++)
                    {
                        stack.Add((xa[i], ya[i]));
                    }
                    break;
                default:
                    break;
            }
        }
        return true;
    }

    /// <summary>The lowercase kind name used by the language specifications.</summary>
    internal static string KindText(ValueKind kind) => kind switch
    {
        ValueKind.String => "string",
        ValueKind.Null => "null",
        ValueKind.Map => "map",
        ValueKind.Array => "array",
        _ => "value",
    };

    /// <summary>Returns a <c>WRONG_KIND</c> failure for this value.</summary>
    internal RiffleAccessException WrongKind(string wanted) =>
        new(AccessErrorCategory.WRONG_KIND, $"expected {wanted}, found {KindText(Kind)}", Path, Location);

    private T Interpret<T>(Func<string, T> interpret)
    {
        if (this is not RiffleString text)
        {
            throw WrongKind("string");
        }
        try
        {
            return interpret(text.Value);
        }
        catch (RiffleAccessException error)
        {
            string detail = error.Category switch
            {
                AccessErrorCategory.INVALID_FORMAT => "the string does not match the requested interpretation",
                AccessErrorCategory.OUT_OF_RANGE => "the value is outside the range of the requested interpretation",
                _ => "the value cannot be read as requested",
            };
            throw new RiffleAccessException(error.Category, detail, Path, Location);
        }
    }
}

/// <summary>A string: a sequence of Unicode scalar values other than U+0000 (LANGUAGE_SPEC.md §3.1).</summary>
public sealed class RiffleString : RiffleValue
{
    /// <summary>Creates a Riffle string and rejects U+0000 and unpaired surrogates.</summary>
    public RiffleString(string value, SourceLocation? location = null, RifflePath? path = null)
        : base(ValueKind.String, location, path)
    {
        ArgumentNullException.ThrowIfNull(value);
        ValidateText(value);
        Value = value;
    }

    /// <summary>The exact text.</summary>
    public string Value { get; }

    /// <inheritdoc />
    public override string AsString() => Value;

    /// <summary>Returns whether <paramref name="text"/> can occur in a Riffle string.</summary>
    internal static bool IsRepresentable(string text)
    {
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (c == '\0')
            {
                return false;
            }
            if (char.IsHighSurrogate(c))
            {
                if (i + 1 >= text.Length || !char.IsLowSurrogate(text[i + 1]))
                {
                    return false;
                }
                i++;
            }
            else if (char.IsLowSurrogate(c))
            {
                return false;
            }
        }
        return true;
    }

    private static void ValidateText(string text)
    {
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (c == '\0')
            {
                throw new ArgumentException("U+0000 cannot occur in a Riffle string", nameof(text));
            }
            if (char.IsHighSurrogate(c))
            {
                if (i + 1 >= text.Length || !char.IsLowSurrogate(text[i + 1]))
                {
                    throw new ArgumentException("a Riffle string must hold Unicode scalar values", nameof(text));
                }
                i++;
            }
            else if (char.IsLowSurrogate(c))
            {
                throw new ArgumentException("a Riffle string must hold Unicode scalar values", nameof(text));
            }
        }
    }
}

/// <summary>Explicit null (LANGUAGE_SPEC.md §3): a present value distinct from absence and from text.</summary>
public sealed class RiffleNull : RiffleValue
{
    /// <summary>Creates an explicit null, optionally with source metadata.</summary>
    public RiffleNull(SourceLocation? location = null, RifflePath? path = null)
        : base(ValueKind.Null, location, path)
    {
    }

    /// <inheritdoc />
    public override RiffleNull AsNull() => this;
}

/// <summary>An insertion-ordered map from string keys to values (LANGUAGE_SPEC.md §3.2).</summary>
public sealed class RiffleMap : RiffleValue, IEnumerable<KeyValuePair<string, RiffleValue>>
{
    private readonly KeyValuePair<string, RiffleValue>[] _entries;
    private readonly string[] _keys;
    private readonly RiffleValue[] _values;
    private readonly Dictionary<string, int> _index;

    /// <summary>Creates a map from entries in order. A repeated key is refused.</summary>
    public RiffleMap(
        IEnumerable<KeyValuePair<string, RiffleValue>>? entries = null,
        SourceLocation? location = null,
        RifflePath? path = null)
        : base(ValueKind.Map, location, path)
    {
        List<KeyValuePair<string, RiffleValue>> list = [];
        Dictionary<string, int> index = new(StringComparer.Ordinal);
        if (entries is not null)
        {
            foreach (KeyValuePair<string, RiffleValue> entry in entries)
            {
                if (entry.Key is null)
                {
                    throw new ArgumentException("a map key cannot be null", nameof(entries));
                }
                if (entry.Value is null)
                {
                    throw new ArgumentException("a map value cannot be null", nameof(entries));
                }
                if (index.ContainsKey(entry.Key))
                {
                    throw new ArgumentException("a map cannot hold the same key twice", nameof(entries));
                }
                index.Add(entry.Key, list.Count);
                list.Add(entry);
            }
        }
        _entries = [.. list];
        _keys = new string[_entries.Length];
        _values = new RiffleValue[_entries.Length];
        for (int i = 0; i < _entries.Length; i++)
        {
            _keys[i] = _entries[i].Key;
            _values[i] = _entries[i].Value;
        }
        _index = index;
    }

    /// <summary>The number of entries.</summary>
    public int Count => _entries.Length;

    /// <summary>The keys in insertion order.</summary>
    public IReadOnlyList<string> Keys => _keys;

    /// <summary>The values in insertion order.</summary>
    public IReadOnlyList<RiffleValue> Values => _values;

    /// <summary>The entries in insertion order.</summary>
    public IReadOnlyList<KeyValuePair<string, RiffleValue>> Entries => _entries;

    /// <summary>Returns the entry at a zero-based insertion position.</summary>
    public KeyValuePair<string, RiffleValue> EntryAt(int index) => _entries[index];

    /// <summary>Returns the value of <paramref name="key"/>, or null when absent.</summary>
    public RiffleValue? Member(string key)
    {
        ArgumentNullException.ThrowIfNull(key);
        return _index.TryGetValue(key, out int at) ? _values[at] : null;
    }

    /// <summary>Returns whether the map holds <paramref name="key"/>.</summary>
    public bool ContainsKey(string key)
    {
        ArgumentNullException.ThrowIfNull(key);
        return _index.ContainsKey(key);
    }

    /// <summary>Returns the value of <paramref name="key"/>, or throws <c>MISSING</c>.</summary>
    public RiffleValue Require(string key)
    {
        RiffleValue? value = Member(key);
        if (value is null)
        {
            throw new RiffleAccessException(
                AccessErrorCategory.MISSING,
                "no such key",
                (Path ?? RifflePath.Root).Child(key),
                Location);
        }
        return value;
    }

    /// <summary>Returns the value of <paramref name="key"/>, or throws <c>MISSING</c>.</summary>
    public RiffleValue this[string key] => Require(key);

    /// <inheritdoc />
    public override RiffleMap AsMap() => this;

    /// <inheritdoc />
    public IEnumerator<KeyValuePair<string, RiffleValue>> GetEnumerator() =>
        ((IEnumerable<KeyValuePair<string, RiffleValue>>)_entries).GetEnumerator();

    IEnumerator IEnumerable.GetEnumerator() => _entries.GetEnumerator();
}

/// <summary>An ordered sequence of values (LANGUAGE_SPEC.md §3.2).</summary>
public sealed class RiffleArray : RiffleValue, IReadOnlyList<RiffleValue>
{
    private readonly RiffleValue[] _items;

    /// <summary>Creates an array from values in order.</summary>
    public RiffleArray(
        IEnumerable<RiffleValue>? items = null,
        SourceLocation? location = null,
        RifflePath? path = null)
        : base(ValueKind.Array, location, path)
    {
        List<RiffleValue> list = [];
        if (items is not null)
        {
            foreach (RiffleValue item in items)
            {
                if (item is null)
                {
                    throw new ArgumentException("an array element cannot be null", nameof(items));
                }
                list.Add(item);
            }
        }
        _items = [.. list];
    }

    /// <summary>The number of elements.</summary>
    public int Count => _items.Length;

    /// <summary>The elements in order.</summary>
    public IReadOnlyList<RiffleValue> Items => _items;

    /// <summary>Returns the element at a zero-based index.</summary>
    public RiffleValue this[int index] => _items[index];

    /// <inheritdoc />
    public override RiffleArray AsArray() => this;

    /// <inheritdoc />
    public IEnumerator<RiffleValue> GetEnumerator() =>
        ((IEnumerable<RiffleValue>)_items).GetEnumerator();

    IEnumerator IEnumerable.GetEnumerator() => _items.GetEnumerator();
}
