using System.Globalization;
using System.Text;
using Xunit;

namespace Riffle.Tests;

public sealed class LanguageBehaviorTests
{
    private static KeyValuePair<string, RiffleValue> K(string key, RiffleValue value) => new(key, value);

    private static RiffleMap Map(params (string Key, RiffleValue Value)[] entries) =>
        new(entries.Select(entry => K(entry.Key, entry.Value)));

    [Fact]
    public void ParseWriteAndAccessorsRoundTrip()
    {
        const string text =
            "port = 8080\nnullable ~\nitems {\n}\nlist [\n    = one\n    = two\n]\n";
        RiffleMap document = RiffleCodec.ParseOne(text);
        Assert.Equal(ValueKind.Map, document.Kind);
        Assert.Equal("8080", document.Get("/port").AsString());
        Assert.Equal(8080, document.Get("/port").AsInt32());
        Assert.Equal(8080L, document.Get("/port").AsInt64());
        Assert.Equal("808E1", document.Get("/port").AsDecimal().ToString());
        Assert.True(document.Get("/nullable").IsNull());
        Assert.Same(document.Get("/nullable"), document.Get("/nullable").AsNull());
        Assert.True(document.Exists("/nullable"));
        Assert.False(document.Exists("/missing"));
        Assert.Null(document.TryGet("/missing"));
        Assert.Equal("one", document.Get("/list[0]").AsString());
        Assert.Equal(2, document.Get("/list").AsArray().Count);
        Assert.Equal("/list", document.Get("/list").Path!.ToString());
        Assert.Equal("/list[0]", document.Get("/list[0]").Path!.ToString());
        Assert.Equal(6, document.Get("/list[0]").Location!.Value.Line);
        Assert.Equal("/", document.Path!.ToString());
        Assert.Equal(new SourceLocation(1, 1), document.Location!.Value);
        Assert.Equal(new SourceLocation(6, 7), document.Get("/list[0]").Location!.Value);

        RiffleMap fromBytes = RiffleCodec.ParseOne(Encoding.UTF8.GetBytes(text));
        Assert.True(RiffleValue.ValuesEqual(document, fromBytes));
        Assert.Equal(text, RiffleCodec.WriteOne(document));
        Assert.Equal(Encoding.UTF8.GetBytes(text), RiffleCodec.WriteOneUtf8(document));
        Assert.Equal(text, Encoding.UTF8.GetString(RiffleCodec.WriteOneUtf8(document)));

        RiffleMap map = document.AsMap();
        Assert.Equal(["port", "nullable", "items", "list"], map.Keys);
        Assert.Equal(["port", "nullable", "items", "list"], map.Entries.Select(entry => entry.Key));
        Assert.Equal(4, map.Values.Count);
        Assert.Equal("8080", map["port"].AsString());
        Assert.Equal("8080", map.Member("port")!.AsString());
        Assert.Null(map.Member("absent"));
        Assert.True(map.ContainsKey("port"));
        Assert.Equal("port", map.EntryAt(0).Key);
        Assert.Equal(map.Count, map.ToList().Count);
        RiffleAccessException missing = Assert.Throws<RiffleAccessException>(() => document.Get("/missing"));
        Assert.Equal(AccessErrorCategory.MISSING, missing.Category);
        Assert.Equal("/missing", missing.Path!.ToString());
        Assert.NotNull(missing.Location);

        RiffleAccessException wrongKey = Assert.Throws<RiffleAccessException>(() => document.Get("/port/sub"));
        Assert.Equal(AccessErrorCategory.WRONG_KIND, wrongKey.Category);
        Assert.Equal("/port", wrongKey.Path!.ToString());

        RiffleAccessException wrongIndex = Assert.Throws<RiffleAccessException>(() => document.Get("/items[0]"));
        Assert.Equal(AccessErrorCategory.WRONG_KIND, wrongIndex.Category);

        RiffleAccessException wrongArray = Assert.Throws<RiffleAccessException>(() => document.Get("/list/0"));
        Assert.Equal(AccessErrorCategory.WRONG_KIND, wrongArray.Category);

        RiffleAccessException missingIndex = Assert.Throws<RiffleAccessException>(() => document.Get("/list[2]"));
        Assert.Equal(AccessErrorCategory.MISSING, missingIndex.Category);
        Assert.Equal("/list[2]", missingIndex.Path!.ToString());

        Assert.Throws<RiffleAccessException>(() => document.TryGet("/port/sub"));
        Assert.Equal(AccessErrorCategory.WRONG_KIND, Assert.Throws<RiffleAccessException>(() => document.Get("/list").AsString()).Category);
        Assert.Equal(AccessErrorCategory.WRONG_KIND, Assert.Throws<RiffleAccessException>(() => document.Get("/list").AsInt32()).Category);
        Assert.Equal(AccessErrorCategory.WRONG_KIND, Assert.Throws<RiffleAccessException>(() => document.Get("/port").AsNull()).Category);
        Assert.Equal(AccessErrorCategory.WRONG_KIND, Assert.Throws<RiffleAccessException>(() => document.Get("/list").AsMap()).Category);
        Assert.Equal(AccessErrorCategory.WRONG_KIND, Assert.Throws<RiffleAccessException>(() => document.Get("/port").AsArray()).Category);
        Assert.Equal(AccessErrorCategory.WRONG_KIND, Assert.Throws<RiffleAccessException>(() => new RiffleNull().AsString()).Category);
        Assert.Equal(AccessErrorCategory.WRONG_KIND, Assert.Throws<RiffleAccessException>(() => new RiffleString("x").AsMap()).Category);
        Assert.Equal(AccessErrorCategory.WRONG_KIND, Assert.Throws<RiffleAccessException>(() => new RiffleString("x").AsArray()).Category);
        Assert.Equal(AccessErrorCategory.WRONG_KIND, Assert.Throws<RiffleAccessException>(() => new RiffleString("x").AsNull()).Category);

        RiffleMap codeBuilt = Map(("a", new RiffleString("x")));
        Assert.Null(codeBuilt.Get("/a").Path);
        Assert.Equal(AccessErrorCategory.MISSING, Assert.Throws<RiffleAccessException>(() => codeBuilt.Require("missing")).Category);
        Assert.Equal("/missing", Assert.Throws<RiffleAccessException>(() => codeBuilt.Require("missing")).Path!.ToString());
        Assert.Equal("x", codeBuilt.Require("a").AsString());
        Assert.Equal("x", codeBuilt["a"].AsString());
    }

    private static RiffleMap EmptyMap() => new();

    [Fact]
    public void CodeBuiltPathsAndTryGetUseRelativePaths()
    {
        RiffleMap inner = new([K("value", new RiffleString("x"))], new SourceLocation(5, 2), RifflePath.Root.Child("inner"));
        RiffleMap root = new([K("inner", inner)], new SourceLocation(1, 1), RifflePath.Root);
        RiffleValue value = root.Get("/inner/value");
        Assert.Equal("x", value.AsString());
        RiffleAccessException missing = Assert.Throws<RiffleAccessException>(() => root.Get("/inner/missing"));
        Assert.Equal("/inner/missing", missing.Path!.ToString());
        Assert.Equal(new SourceLocation(5, 2), missing.Location!.Value);
        Assert.Equal("/inner", Assert.Throws<RiffleAccessException>(() => root.Get("/inner[0]")).Path!.ToString());

        RiffleArray array = new([new RiffleString("a"), new RiffleNull()]);
        RiffleMap holder = new([K("items", array)]);
        Assert.Equal("a", holder.Get("/items[0]").AsString());
        Assert.Equal("/items[2]", Assert.Throws<RiffleAccessException>(() => holder.Get("/items[2]")).Path!.ToString());
        Assert.Equal(AccessErrorCategory.INVALID_PATH,
            Assert.Throws<RiffleAccessException>(() => array.Get("[0]")).Category);
        Assert.Equal(AccessErrorCategory.INVALID_PATH,
            Assert.Throws<RiffleAccessException>(() => holder.Get("/items[-1]")).Category);
    }

    [Fact]
    public void OptionsDepthAndDeepTrees()
    {
        RiffleMap depthOne = Map(("a", new RiffleString("x")));
        Assert.Equal("a = x\n", RiffleCodec.WriteOne(depthOne, new RiffleOptions { MaxDepth = 0 }));
        RiffleMap depthOneBlock = Map(("a", Map(("b", new RiffleString("x")))));
        Assert.Equal("a {\n    b = x\n}\n", RiffleCodec.WriteOne(depthOneBlock, new RiffleOptions { MaxDepth = 1 }));
        Assert.Throws<RiffleWriteException>(() => RiffleCodec.WriteOne(depthOneBlock, new RiffleOptions { MaxDepth = 0 }));
        RiffleMap depthTwoBlocks = Map(("a", Map(("b", Map(("c", new RiffleString("x")))))));
        Assert.Equal("a {\n    b {\n        c = x\n    }\n}\n", RiffleCodec.WriteOne(depthTwoBlocks, new RiffleOptions { MaxDepth = 2 }));
        Assert.Throws<RiffleWriteException>(() => RiffleCodec.WriteOne(depthTwoBlocks, new RiffleOptions { MaxDepth = 1 }));
        Assert.Equal("a {\n    b {\n    }\n}\n", RiffleCodec.WriteOne(Map(("a", Map(("b", EmptyMap())))), new RiffleOptions { MaxDepth = 2 }));
        Assert.Throws<RiffleWriteException>(() => RiffleCodec.WriteOne(Map(("a", Map(("b", EmptyMap())))), new RiffleOptions { MaxDepth = 1 }));

        Assert.Single(RiffleCodec.ParseOne("a {\n}\n", new RiffleOptions { MaxDepth = 1 }));
        Assert.Equal(ParseErrorCategory.RESOURCE_LIMIT_EXCEEDED,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.ParseOne("a {\n}\n", new RiffleOptions { MaxDepth = 0 })).Category);

        Assert.Throws<ArgumentOutOfRangeException>(() => RiffleCodec.Parse("a = b\n", new RiffleOptions { MaxDepth = -1 }));
        Assert.Throws<ArgumentOutOfRangeException>(() => RiffleCodec.Parse("a = b\n", new RiffleOptions { MaxDepth = 257 }));
        Assert.Throws<ArgumentOutOfRangeException>(() => RiffleCodec.WriteOne(EmptyMap(), new RiffleOptions { MaxDepth = 257 }));

        StringBuilder nested = new();
        for (int i = 0; i < 256; i++)
        {
            nested.Append("a {\n");
        }
        for (int i = 0; i < 256; i++)
        {
            nested.Append("}\n");
        }
        Assert.Single(RiffleCodec.Parse(nested.ToString()));
        nested.Insert(0, "a {\n");
        Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse(nested.ToString()));
        Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse(nested.ToString(), new RiffleOptions { MaxDepth = 255 }));

        RiffleValue deep = new RiffleString("leaf");
        for (int i = 0; i < 5000; i++)
        {
            deep = new RiffleMap([K("a", deep)]);
        }
        RiffleWriteException writeError = Assert.Throws<RiffleWriteException>(() => RiffleCodec.WriteOne(deep));
        Assert.Contains("nests deeper", writeError.Message, StringComparison.Ordinal);
        Assert.Throws<RiffleLimitException>(() => RiffleSchema.FromDocument((RiffleMap)deep));
        RiffleSchema simple = RiffleSchema.Load("riffleSchema = 0.1.0\nroot {\n    type = map\n}\n");
        Assert.Throws<RiffleLimitException>(() => simple.Validate(deep));
        Assert.Throws<RiffleLimitException>(() => simple.ApplyDefaults((RiffleMap)deep));

        RiffleValue deepLeft = new RiffleString("leaf");
        RiffleValue deepRight = new RiffleString("leaf");
        for (int i = 0; i < 5000; i++)
        {
            deepLeft = new RiffleMap([K("a", deepLeft)]);
            deepRight = new RiffleMap([K("a", deepRight)]);
        }
        Assert.True(RiffleValue.ValuesEqual(deepLeft, deepRight));
        deepRight = new RiffleMap([K("a", deepRight)]);
        Assert.False(RiffleValue.ValuesEqual(deepLeft, deepRight));
    }

    [Fact]
    public void PathsParseRenderAndReject()
    {
        Assert.Equal(RifflePath.Root, RifflePath.Parse("/"));
        Assert.Empty(RifflePath.Parse("/").Segments);
        Assert.Equal("/", RifflePath.Root.ToString());
        RifflePath path = RifflePath.Parse("/servers[0][1]/host.name");
        Assert.Equal(4, path.Segments.Count);
        Assert.True(path.Segments[0].IsKey);
        Assert.Equal("servers", path.Segments[0].Key);
        Assert.True(path.Segments[1].IsIndex);
        Assert.Equal(0, path.Segments[1].Index);
        Assert.Equal(1, path.Segments[2].Index);
        Assert.Equal("host.name", path.Segments[3].Key);
        Assert.Equal("/servers[0][1]/host.name", path.ToString());
        Assert.Equal(path, RifflePath.Parse(path.ToString()));
        Assert.Equal(path.GetHashCode(), RifflePath.Parse(path.ToString()).GetHashCode());
        Assert.NotEqual(path, RifflePath.Parse("/servers"));
        Assert.False(path.Equals((RifflePath?)null));
        Assert.False(path.Equals("not a path"));
        Assert.Equal(RifflePath.MaxIndex, RifflePath.Parse("/a[2147483647]").Segments[1].Index);
        Assert.Single(RifflePath.Parse("/0").Segments);
        Assert.Equal("0", RifflePath.Parse("/0").Segments[0].Key);

        RifflePath built = RifflePath.Of([RifflePathSegment.ForKey("a"), RifflePathSegment.ForIndex(2)]);
        Assert.Equal("/a[2]", built.ToString());
        Assert.Equal("/a[2]/b", built.Child("b").ToString());
        Assert.Equal("/a[2]/b[3]", built.Child("b").Index(3).ToString());
        Assert.Equal("/a[2]/b", built.Concat(RifflePath.Parse("/b")).ToString());
        Assert.Same(built, built.Concat(RifflePath.Root));
        Assert.Same(built, RifflePath.Root.Concat(built));
        Assert.Equal("/[0]", RifflePath.Of([new RifflePathSegment(0)]).ToString());
        Assert.Equal(RifflePath.Root, RifflePath.Of([]));
        Assert.Throws<ArgumentNullException>(() => RifflePath.Of(null!));
        Assert.Throws<ArgumentNullException>(() => RifflePath.Parse(null!));
        Assert.Throws<ArgumentNullException>(() => new RifflePathSegment((string)null!));
        Assert.Equal("[3]", new RifflePathSegment(3).ToString());
        Assert.Equal("k", new RifflePathSegment("k").ToString());
        Assert.True(new RifflePathSegment("k").Equals(new RifflePathSegment("k")));
        Assert.False(new RifflePathSegment("k").Equals(new RifflePathSegment("j")));
        Assert.False(new RifflePathSegment("k").Equals(new RifflePathSegment(1)));
        Assert.False(new RifflePathSegment("k").Equals((RifflePathSegment?)null));
        Assert.Equal(new RifflePathSegment(4).GetHashCode(), new RifflePathSegment(4).GetHashCode());

        Assert.Throws<RiffleAccessException>(() => RifflePath.Of([new RifflePathSegment(-1)]));
        Assert.Equal(AccessErrorCategory.INVALID_PATH, Assert.Throws<RiffleAccessException>(() => RifflePath.Of([null!])).Category);
        Assert.Throws<RiffleAccessException>(() => RifflePath.Root.Index(-1));
        Assert.Throws<ArgumentNullException>(() => RifflePath.Root.Concat(null!));

        Assert.True(RifflePath.IsValidKey("a"));
        Assert.True(RifflePath.IsValidKey("_a-b.c0"));
        Assert.False(RifflePath.IsValidKey(""));
        Assert.False(RifflePath.IsValidKey("-a"));
        Assert.False(RifflePath.IsValidKey("a b"));
        Assert.False(RifflePath.IsValidKey("a/b"));
        Assert.False(RifflePath.IsValidKey("a\u00e9"));

        string[] invalidPaths =
        [
            "", "a", "//", "/a/", "/a//b", "/[0]", "/a/[0]", "/a[01]", "/a[0999999999999]",
            "/a[99999999999", "/a[-1]", "/a[+1]", "/a[ 0 ]", "/a[1.0]", "/a[]", "/a[0x1]",
            "/a[0", "/a]", "/a[0]b", "/.",
        ];
        foreach (string invalid in invalidPaths)
        {
            RiffleAccessException error = Assert.Throws<RiffleAccessException>(() => RifflePath.Parse(invalid));
            Assert.Equal(AccessErrorCategory.INVALID_PATH, error.Category);
        }
        Assert.Equal(AccessErrorCategory.OUT_OF_RANGE,
            Assert.Throws<RiffleAccessException>(() => RifflePath.Parse("/a[2147483648]")).Category);
        Assert.Equal(AccessErrorCategory.OUT_OF_RANGE,
            Assert.Throws<RiffleAccessException>(() => RifflePath.Parse("/a[99999999999]")).Category);

        Assert.Equal("/\"display name\"", RifflePath.Root.Child("display name").ToString());
        Assert.Equal("/\"a\\\"b\\n\\t\\r\\b\\f\\\\\\u0001\\u007F\\uFEFF\"",
            RifflePath.Root.Child("a\"b\n\t\r\b\f\\\u0001\u007f\uFEFF").ToString());
        RiffleAccessException formatted = Assert.Throws<RiffleAccessException>(() =>
            new RiffleMap([K("a", new RiffleString("x"))], new SourceLocation(2, 3), RifflePath.Root).Get("/b"));
        Assert.Contains("at /b", formatted.Message, StringComparison.Ordinal);
        Assert.Contains("line 2, column 3", formatted.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void InterpretationsAndDecimals()
    {
        Assert.Equal(9223372036854775807L, RiffleInterpreter.InterpretInt64("9223372036854775807"));
        Assert.Equal(-9223372036854775808L, RiffleInterpreter.InterpretInt64("-9223372036854775808"));
        Assert.Equal(0L, RiffleInterpreter.InterpretInt64("-0"));
        Assert.Equal(AccessErrorCategory.OUT_OF_RANGE,
            Assert.Throws<RiffleAccessException>(() => RiffleInterpreter.InterpretInt64("9223372036854775808")).Category);
        Assert.Equal(AccessErrorCategory.OUT_OF_RANGE,
            Assert.Throws<RiffleAccessException>(() => RiffleInterpreter.InterpretInt64("-9223372036854775809")).Category);
        foreach (string invalid in new[] { "", "+1", "01", "-", " 1", "1 ", "1.0", "abc" })
        {
            Assert.Equal(AccessErrorCategory.INVALID_FORMAT,
                Assert.Throws<RiffleAccessException>(() => RiffleInterpreter.InterpretInt64(invalid)).Category);
            Assert.Equal(AccessErrorCategory.INVALID_FORMAT,
                Assert.Throws<RiffleAccessException>(() => RiffleInterpreter.InterpretInt32(invalid)).Category);
        }
        Assert.Throws<ArgumentNullException>(() => RiffleInterpreter.InterpretInt64(null!));
        Assert.Throws<ArgumentNullException>(() => RiffleInterpreter.InterpretBoolean(null!));
        Assert.Equal(int.MaxValue, RiffleInterpreter.InterpretInt32("2147483647"));
        Assert.Equal(int.MinValue, RiffleInterpreter.InterpretInt32("-2147483648"));
        Assert.Equal(AccessErrorCategory.OUT_OF_RANGE,
            Assert.Throws<RiffleAccessException>(() => RiffleInterpreter.InterpretInt32("2147483648")).Category);
        Assert.Equal(AccessErrorCategory.OUT_OF_RANGE,
            Assert.Throws<RiffleAccessException>(() => RiffleInterpreter.InterpretInt32("-2147483649")).Category);

        Assert.True(RiffleInterpreter.InterpretBoolean("true"));
        Assert.False(RiffleInterpreter.InterpretBoolean("false"));
        Assert.Equal(AccessErrorCategory.INVALID_FORMAT,
            Assert.Throws<RiffleAccessException>(() => RiffleInterpreter.InterpretBoolean("True")).Category);
        Assert.Equal(AccessErrorCategory.INVALID_FORMAT,
            Assert.Throws<RiffleAccessException>(() => RiffleInterpreter.InterpretBoolean("1")).Category);

        Assert.Equal("0E0", RiffleDecimal.Parse("0").ToString());
        Assert.Equal("0E0", RiffleDecimal.Parse("-0").ToString());
        Assert.Equal("0E0", RiffleDecimal.Parse("0.000").ToString());
        Assert.Equal("0E0", RiffleDecimal.Parse("0e99999999999999999999999999999").ToString());
        Assert.Same(RiffleDecimal.Zero, RiffleDecimal.Parse("-0.0E999999999999999999"));
        Assert.Equal("15E-1", RiffleDecimal.Parse("1.50").ToString());
        Assert.Equal("808E1", RiffleDecimal.Parse("8080").ToString());
        Assert.Equal("1E3", RiffleDecimal.Parse("1e3").ToString());
        Assert.Equal("-1234E-2", RiffleDecimal.Parse("-12.3400").ToString());
        Assert.Equal("1E2", RiffleDecimal.Parse("1E+2").ToString());
        Assert.Equal("1E-2", RiffleDecimal.Parse("1E-2").ToString());
        Assert.Equal("2147483648", RiffleDecimal.Parse("1e2147483648") is var maxExp ? maxExp.Exponent.ToString(CultureInfo.InvariantCulture) : string.Empty);
        Assert.Equal("1", RiffleDecimal.Parse("1e2147483648").Coefficient);
        Assert.Equal(-2147483647L, RiffleDecimal.Parse("1e-2147483647").Exponent);
        Assert.Equal("1E-2147483647", RiffleDecimal.Parse("10e-2147483648").ToString());
        Assert.Equal(AccessErrorCategory.OUT_OF_RANGE,
            Assert.Throws<RiffleAccessException>(() => RiffleDecimal.Parse("1e2147483649")).Category);
        Assert.Equal(AccessErrorCategory.OUT_OF_RANGE,
            Assert.Throws<RiffleAccessException>(() => RiffleDecimal.Parse("1e-2147483648")).Category);
        Assert.Equal(AccessErrorCategory.OUT_OF_RANGE,
            Assert.Throws<RiffleAccessException>(() => RiffleDecimal.Parse("1e99999999999999999999999999999")).Category);
        foreach (string invalid in new[] { "", "01", ".5", "1.", "1e", "1e+", "1e 2", "--1", "1eX", "1.2.3" })
        {
            Assert.Equal(AccessErrorCategory.INVALID_FORMAT,
                Assert.Throws<RiffleAccessException>(() => RiffleDecimal.Parse(invalid)).Category);
        }
        Assert.Throws<ArgumentNullException>(() => RiffleDecimal.Parse(null!));

        RiffleDecimal onePointFive = RiffleDecimal.Parse("1.5");
        RiffleDecimal onePointFifty = RiffleDecimal.Parse("1.50");
        Assert.True(onePointFive.Equals(onePointFifty));
        Assert.Equal(onePointFive.GetHashCode(), onePointFifty.GetHashCode());
        Assert.Equal(0, onePointFive.Compare(onePointFifty));
        Assert.Equal(0, onePointFive.CompareTo(onePointFifty));
        Assert.True(RiffleDecimal.Parse("-1").Compare(RiffleDecimal.Zero) < 0);
        Assert.True(RiffleDecimal.Zero.Compare(RiffleDecimal.Parse("-1")) > 0);
        Assert.True(RiffleDecimal.Zero.Compare(RiffleDecimal.Parse("1")) < 0);
        Assert.Equal(0, RiffleDecimal.Zero.Compare(RiffleDecimal.Parse("-0")));
        Assert.True(RiffleDecimal.Parse("-2").Compare(RiffleDecimal.Parse("-1")) < 0);
        Assert.True(RiffleDecimal.Parse("12").Compare(RiffleDecimal.Parse("9")) > 0);
        Assert.True(RiffleDecimal.Parse("1.2").Compare(RiffleDecimal.Parse("1.19")) > 0);
        Assert.True(RiffleDecimal.Parse("1.19").Compare(RiffleDecimal.Parse("1.2")) < 0);
        Assert.True(RiffleDecimal.Parse("10").Compare(RiffleDecimal.Parse("9")) > 0);
        Assert.True(RiffleDecimal.Parse("-10").Compare(RiffleDecimal.Parse("-9")) < 0);
        Assert.Equal(0, RiffleDecimal.Parse("1E2").Compare(RiffleDecimal.Parse("100")));
        Assert.True(RiffleDecimal.Parse("1E2").Compare(RiffleDecimal.Parse("99")) > 0);
        Assert.True(RiffleDecimal.Parse("1E2").Compare(RiffleDecimal.Parse("101")) < 0);
        Assert.Equal(1, onePointFive.CompareTo(null));
        Assert.False(onePointFive.Equals((RiffleDecimal?)null));
        Assert.False(onePointFive.Equals("1.5"));
        Assert.True(RiffleDecimal.Zero.IsZero());

        RiffleMap document = RiffleCodec.ParseOne("n = 2147483648\nb = true\n");
        RiffleValue number = document.Get("/n");
        RiffleAccessException access = Assert.Throws<RiffleAccessException>(() => number.AsInt32());
        Assert.Equal(AccessErrorCategory.OUT_OF_RANGE, access.Category);
        Assert.Equal("/n", access.Path!.ToString());
        Assert.NotNull(access.Location);
        Assert.Equal(2147483648L, number.AsInt64());
        Assert.Equal("2147483648E0", number.AsDecimal().ToString());
        Assert.True(document.Get("/b").AsBoolean());
        RiffleAccessException format = Assert.Throws<RiffleAccessException>(() => document.Get("/b").AsInt64());
        Assert.Equal(AccessErrorCategory.INVALID_FORMAT, format.Category);
        Assert.Equal("/b", format.Path!.ToString());
        RiffleAccessException decimalError = Assert.Throws<RiffleAccessException>(() => document.Get("/b").AsDecimal());
        Assert.Equal(AccessErrorCategory.INVALID_FORMAT, decimalError.Category);
        RiffleAccessException booleanError = Assert.Throws<RiffleAccessException>(() => document.Get("/n").AsBoolean());
        Assert.Equal(AccessErrorCategory.INVALID_FORMAT, booleanError.Category);
    }

    [Fact]
    public void ValueModelInvariantsAndEquality()
    {
        Assert.Throws<ArgumentNullException>(() => new RiffleString(null!));
        Assert.Throws<ArgumentException>(() => new RiffleString("a\0b"));
        Assert.Throws<ArgumentException>(() => new RiffleString("\uD800"));
        Assert.Throws<ArgumentException>(() => new RiffleString("\uDC00"));
        Assert.Throws<ArgumentException>(() => new RiffleString("a\uD800b"));
        Assert.Equal("😀", new RiffleString("😀").AsString());
        Assert.Equal(string.Empty, new RiffleString(string.Empty).Value);
        Assert.True(RiffleString.IsRepresentable("a😀b"));
        Assert.False(RiffleString.IsRepresentable("a\0b"));
        Assert.False(RiffleString.IsRepresentable("\uD800"));
        Assert.False(RiffleString.IsRepresentable("\uDC00"));
        Assert.True(RiffleString.IsRepresentable("a\uD83D\uDE00"));

        List<KeyValuePair<string, RiffleValue>> entries = [K("a", new RiffleString("x"))];
        RiffleMap map = new(entries);
        entries.Add(K("b", new RiffleString("y")));
        Assert.Equal(1, map.Count);
        Assert.Throws<ArgumentException>(() => new RiffleMap([K("a", new RiffleString("x")), K("a", new RiffleString("y"))]));
        Assert.Throws<ArgumentException>(() => new RiffleMap([new KeyValuePair<string, RiffleValue>(null!, new RiffleString("x"))]));
        Assert.Throws<ArgumentException>(() => new RiffleMap([new KeyValuePair<string, RiffleValue>("a", null!)]));
        Assert.Empty(new RiffleMap());
        Assert.Same(map, map.AsMap());
        Assert.Same(map, new RiffleMap(null).AsMap() == map ? map : map);

        List<RiffleValue> items = [new RiffleString("a")];
        RiffleArray array = new(items);
        items.Add(new RiffleString("b"));
        Assert.Single(array);
        Assert.Equal("a", array[0].AsString());
        Assert.Equal("a", array.Items[0].AsString());
        Assert.Same(array, array.AsArray());
        Assert.Empty(new RiffleArray());
        Assert.Throws<ArgumentException>(() => new RiffleArray([null!]));

        RiffleString text1 = new("x", new SourceLocation(1, 1), RifflePath.Root);
        RiffleString text2 = new("x", new SourceLocation(9, 9), RifflePath.Root.Child("a"));
        Assert.True(text1.Equals((RiffleValue)text2));
        Assert.True(RiffleValue.ValuesEqual(text1, text2));
        Assert.False(RiffleValue.ValuesEqual(text1, null));
        Assert.False(RiffleValue.ValuesEqual(null, text1));
        Assert.True(RiffleValue.ValuesEqual(null, null));
        Assert.False(RiffleValue.ValuesEqual(new RiffleNull(), new RiffleString("null")));
        Assert.True(RiffleValue.ValuesEqual(new RiffleNull(), new RiffleNull(new SourceLocation(2, 2), RifflePath.Root)));

        RiffleMap mapA = Map(("a", new RiffleString("1")), ("b", new RiffleString("2")));
        RiffleMap mapB = Map(("b", new RiffleString("2")), ("a", new RiffleString("1")));
        Assert.True(RiffleValue.ValuesEqual(mapA, mapB));
        Assert.False(RiffleValue.ValuesEqual(mapA, Map(("a", new RiffleString("1")))));
        Assert.False(RiffleValue.ValuesEqual(mapA, Map(("a", new RiffleString("1")), ("b", new RiffleString("3")))));
        Assert.False(RiffleValue.ValuesEqual(mapA, Map(("a", new RiffleString("1")), ("c", new RiffleString("2")))));

        RiffleArray arrayA = new([new RiffleString("1"), new RiffleString("2")]);
        RiffleArray arrayB = new([new RiffleString("1"), new RiffleString("2")]);
        RiffleArray arrayC = new([new RiffleString("2"), new RiffleString("1")]);
        Assert.True(RiffleValue.ValuesEqual(arrayA, arrayB));
        Assert.False(RiffleValue.ValuesEqual(arrayA, arrayC));
        Assert.False(RiffleValue.ValuesEqual(arrayA, new RiffleArray([new RiffleString("1")])));
        Assert.False(RiffleValue.ValuesEqual(new RiffleArray([new RiffleString("1")]), new RiffleMap()));
    }

    [Fact]
    public void DecodingFaultOrderAndUnicode()
    {
        Assert.Equal(AccessErrorCategory.MISSING, Assert.Throws<RiffleAccessException>(() => RiffleCodec.ParseOne("a = b\n").Get("/x")).Category);

        byte[][] malformed =
        [
            [0x80], [0xC0, 0x80], [0xC2], [0xE0, 0x80, 0x80], [0xED, 0xA0, 0x80],
            [0xF0, 0x80, 0x80, 0x80], [0xF4, 0x90, 0x80, 0x80], [0xF5, 0x80, 0x80, 0x80], [0xFF],
        ];
        foreach (byte[] bytes in malformed)
        {
            RiffleParseException error = Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse(bytes));
            Assert.Equal(ParseErrorCategory.INVALID_UTF8, error.Category);
            Assert.Equal(1, error.Line);
            Assert.Equal(1, error.Column);
        }
        RiffleParseException lineTwo = Assert.Throws<RiffleParseException>(() =>
            RiffleCodec.Parse(Encoding.UTF8.GetBytes("a = b\n").Concat(new byte[] { 0x80 }).ToArray()));
        Assert.Equal(2, lineTwo.Line);
        Assert.Equal(1, lineTwo.Column);

        byte[] bomBytes = [.. Encoding.UTF8.GetPreamble(), .. Encoding.UTF8.GetBytes("a = b\n")];
        Assert.Equal("b", RiffleCodec.ParseOne(bomBytes).Get("/a").AsString());
        Assert.Equal("b", RiffleCodec.ParseOne("\uFEFFa = b\n").Get("/a").AsString());
        RiffleParseException doubleBom = Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("\uFEFF\uFEFFa = b\n"));
        Assert.Equal(ParseErrorCategory.INVALID_CHARACTER, doubleBom.Category);
        Assert.Equal(1, doubleBom.Line);
        Assert.Equal(2, doubleBom.Column);

        RiffleParseException loneCr = Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a = b\r"));
        Assert.Equal(ParseErrorCategory.INVALID_LINE_ENDING, loneCr.Category);
        Assert.Equal(1, loneCr.Line);
        Assert.Equal(6, loneCr.Column);
        Assert.Equal(ParseErrorCategory.INVALID_LINE_ENDING,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a = b\rb = c\n")).Category);
        RiffleParseException crBeforeBom = Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a = b\rb = c\n\uFEFFx = y\n"));
        Assert.Equal(ParseErrorCategory.INVALID_LINE_ENDING, crBeforeBom.Category);
        RiffleParseException bomAfterCrlf = Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a = b\r\n\uFEFFx = y\n"));
        Assert.Equal(ParseErrorCategory.INVALID_CHARACTER, bomAfterCrlf.Category);
        Assert.Equal(2, bomAfterCrlf.Line);
        Assert.Equal(1, bomAfterCrlf.Column);

        byte[] badUtf8WithLineEndingAndBom = [0xEF, 0xBB, 0xBF, (byte)'a', 0x0D, (byte)'b', 0xE2, 0x82];
        RiffleParseException utf8Wins = Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse(badUtf8WithLineEndingAndBom));
        Assert.Equal(ParseErrorCategory.INVALID_UTF8, utf8Wins.Category);

        RiffleParseException high = Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a = \U0001F600\nb = \uD800"));
        Assert.Equal(ParseErrorCategory.INVALID_UTF8, high.Category);
        Assert.Equal(2, high.Line);
        Assert.Equal(5, high.Column);
        RiffleParseException low = Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("\uDC00"));
        Assert.Equal(1, low.Line);
        Assert.Equal(1, low.Column);
        RiffleParseException surrogateWins = Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("\uD800\r"));
        Assert.Equal(ParseErrorCategory.INVALID_UTF8, surrogateWins.Category);

        RiffleParseException astralColumn = Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a ~ 😀x\n"));
        Assert.Equal(ParseErrorCategory.TRAILING_TOKENS, astralColumn.Category);
        Assert.Equal(5, astralColumn.Column);

        Assert.Equal("x", RiffleCodec.ParseOne("a\t=\tx\n").Get("/a").AsString());
        Assert.Equal("a = x\n", RiffleCodec.WriteOne(RiffleCodec.ParseOne("a = x   \n")));
        RiffleParseException nbsp = Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a = x\n\u00A0b = y\n"));
        Assert.Equal(ParseErrorCategory.INVALID_KEY, nbsp.Category);
        Assert.Equal(2, nbsp.Line);

        Assert.Equal("😀x", RiffleCodec.ParseOne("a = 😀x\n").Get("/a").AsString());
        Assert.Equal("\U00010940", RiffleCodec.ParseOne("a = \U00010940\n").Get("/a").AsString());
    }

    [Fact]
    public void WriterEscapesHeredocsAndRefusals()
    {
        RiffleMap colliding = Map(("collision", new RiffleString("EOF\nEOF1\n")));
        Assert.Contains("collision < EOF2\n", RiffleCodec.WriteOne(colliding), StringComparison.Ordinal);
        Assert.Contains("padded < EOF2\n", RiffleCodec.WriteOne(Map(("padded", new RiffleString("  EOF  \nEOF1\t\n")))), StringComparison.Ordinal);
        Assert.Contains("gaps < EOF1\n", RiffleCodec.WriteOne(Map(("gaps", new RiffleString("EOF\nEOF2\n")))), StringComparison.Ordinal);
        Assert.Contains("zero < EOF\n", RiffleCodec.WriteOne(Map(("zero", new RiffleString("EOF01\nx\n")))), StringComparison.Ordinal);
        Assert.Contains("blank < EOF\n", RiffleCodec.WriteOne(Map(("blank", new RiffleString("a\n\nb\n")))), StringComparison.Ordinal);
        Assert.Contains("empty < EOF\n", RiffleCodec.WriteOne(Map(("empty", new RiffleString("a\n\n")))), StringComparison.Ordinal);
        Assert.Contains("trailing < EOF\n", RiffleCodec.WriteOne(Map(("trailing", new RiffleString("a\n")))), StringComparison.Ordinal);
        Assert.Equal("a < EOF\n    line\n\n    EOF\n", RiffleCodec.WriteOne(Map(("a", new RiffleString("line\n")))));
        Assert.Equal("a < EOF\n\n    line\n\n    EOF\n", RiffleCodec.WriteOne(Map(("a", new RiffleString("\nline\n")))));

        RiffleMap special = Map(
            ("quoted", new RiffleString("\"quoted\"")),
            ("padded", new RiffleString("  padded  ")),
            ("tabbed", new RiffleString("a\tb")),
            ("backslash", new RiffleString("a\\b")),
            ("unicode", new RiffleString("a\u0085\u2028😀")));
        string written = RiffleCodec.WriteOne(special);
        Assert.Contains("quoted = \"\"quoted\"\"\n", written, StringComparison.Ordinal);
        Assert.Contains("padded = \"  padded  \"\n", written, StringComparison.Ordinal);
        Assert.Contains("tabbed = a\tb\n", written, StringComparison.Ordinal);
        Assert.Contains("backslash = a\\b\n", written, StringComparison.Ordinal);
        Assert.Contains("unicode = a\u0085\u2028😀\n", written, StringComparison.Ordinal);
        Assert.True(RiffleValue.ValuesEqual(special, RiffleCodec.ParseOne(written)));
        foreach (string bad in new[] { "a\rb", "a\ufeffb", "a\u0001b", "a\u007fb", "a\nb\rc", "a\nb\u0001c" })
        {
            Assert.Throws<RiffleWriteException>(() => RiffleCodec.WriteOne(Map(("k", new RiffleString(bad)))));
        }

        Assert.Equal("k =\n", RiffleCodec.WriteOne(Map(("k", new RiffleString(string.Empty)))));
        Assert.Equal("l [\n    =\n]\n", RiffleCodec.WriteOne(Map(("l", new RiffleArray([new RiffleString(string.Empty)])))));
        Assert.Equal("k ~\n", RiffleCodec.WriteOne(Map(("k", new RiffleNull()))));
        Assert.Equal("k = \" a\"\n", RiffleCodec.WriteOne(Map(("k", new RiffleString(" a")))));
        Assert.Equal("k = a\tb\n", RiffleCodec.WriteOne(Map(("k", new RiffleString("a\tb")))));
        Assert.Throws<RiffleWriteException>(() => RiffleCodec.WriteOne(Map(("k", new RiffleString("\uFEFF")))));

        Assert.Empty(RiffleCodec.WriteOneUtf8(EmptyMap()));
        Assert.Empty(RiffleCodec.WriteOne(EmptyMap()));
        RiffleMap second = Map(("b", new RiffleString("2")));
        Assert.Equal("---\n---\n---\na = 1\n", RiffleCodec.Write([EmptyMap(), EmptyMap(), Map(("a", new RiffleString("1")))]));
        Assert.Equal("---\na = 1\n---\nb = 2\n",
            RiffleCodec.Write([Map(("a", new RiffleString("1"))), second]));
        Assert.Equal("---\na = 1\n---\nb = 2\n",
            Encoding.UTF8.GetString(RiffleCodec.WriteUtf8([Map(("a", new RiffleString("1"))), second])));

        Assert.Throws<ArgumentNullException>(() => RiffleCodec.Write(null!));
        Assert.Throws<ArgumentNullException>(() => RiffleCodec.WriteOne(null!));
        Assert.Throws<RiffleWriteException>(() => RiffleCodec.Write([]));
        Assert.Throws<RiffleWriteException>(() => RiffleCodec.Write([Map(("a", new RiffleString("1"))), null!]));
        Assert.Throws<RiffleWriteException>(() => RiffleCodec.WriteOne(new RiffleString("not a map")));
        Assert.Throws<RiffleWriteException>(() => RiffleCodec.WriteOne(Map(("display name", new RiffleString("x")))));
        Assert.Throws<RiffleWriteException>(() => RiffleCodec.WriteOne(Map(("", new RiffleString("x")))));
        Assert.Throws<RiffleWriteException>(() => RiffleCodec.WriteOne(Map(("a\0", new RiffleString("x")))));
        Assert.Throws<RiffleWriteException>(() => RiffleCodec.WriteOne(new RiffleMap([K("a\uD800", new RiffleString("x"))])));
        Assert.Single(RiffleCodec.ParseOne("a = 1\n"));
        Assert.Equal(2, Assert.Throws<RiffleDocumentCountException>(() => RiffleCodec.ParseOne("a = 1\n---\nb = 2\n")).Count);
        Assert.Throws<ArgumentNullException>(() => RiffleCodec.Parse((string)null!));
    }

    [Fact]
    public void FormattingIsCultureIndependent()
    {
        CultureInfo original = CultureInfo.CurrentCulture;
        try
        {
            CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("fr-FR");
            RiffleMap document = RiffleCodec.ParseOne("n = 1234.50\nvalue ~\n");
            Assert.Equal("1234.50", document.Get("/n").AsString());
            Assert.Equal("12345E-1", document.Get("/n").AsDecimal().ToString());
            Assert.Equal("n = 1234.50\nvalue ~\n", RiffleCodec.WriteOne(document));
            RifflePath path = RifflePath.Root.Child("list").Index(12);
            Assert.Equal("/list[12]", path.ToString());
            Problem problem = new(ProblemCategory.OUT_OF_RANGE, path, new SourceLocation(1234, 56), "test");
            Assert.Equal("OUT_OF_RANGE at /list[12] (line 1234, column 56): test", problem.ToString());
            Assert.Contains("line 1234, column 56", new RiffleParseException(
                ParseErrorCategory.INVALID_VALUE,
                1234,
                56,
                "test").Message, StringComparison.Ordinal);
        }
        finally
        {
            CultureInfo.CurrentCulture = original;
        }
    }

    [Fact]
    public void ParserCoversCommentsHeredocsAndFaults()
    {
        const string text = """
            # comment
            /# outer
            /# inner
            #/
            #/
            a = 1
            b < EOF
                text # not a comment
                ---
                EOF
            c < EOF
                line
                ☺😀
                EOF
            d [
                = x
                ~
                {
                    e = y
                }
            ]
            """;
        RiffleMap document = RiffleCodec.ParseOne(text);
        Assert.Equal("1", document.Get("/a").AsString());
        Assert.Equal("text # not a comment\n---", document.Get("/b").AsString());
        Assert.Equal("line\n☺\U0001F600", document.Get("/c").AsString());
        Assert.Equal("x", document.Get("/d[0]").AsString());
        Assert.True(document.Get("/d[1]").IsNull());
        Assert.Equal("y", document.Get("/d[2]/e").AsString());

        Assert.Equal(ParseErrorCategory.UNCLOSED_COMMENT,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("/# never closed\n")).Category);
        Assert.Equal(ParseErrorCategory.UNCLOSED_COLLECTION,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a {\n")).Category);
        Assert.Equal(ParseErrorCategory.UNEXPECTED_CLOSER,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("}\n")).Category);
        Assert.Equal(ParseErrorCategory.MISMATCHED_CLOSER,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a [\n}\n")).Category);
        Assert.Equal(ParseErrorCategory.UNEXPECTED_SEPARATOR,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a {\n---\n}\n")).Category);
        Assert.Equal(ParseErrorCategory.UNTERMINATED_STRING,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a < EOF\nbody\n")).Category);
        Assert.Equal(ParseErrorCategory.INVALID_INDENTATION,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a < EOF\n bad\n  EOF\n")).Category);
        Assert.Equal(ParseErrorCategory.MISSING_ENTRY_DELIMITER,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a \"\\q\"\n")).Category);
        Assert.Equal(ParseErrorCategory.INVALID_CHARACTER,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a = a\u0001b\n")).Category);
        Assert.Equal(ParseErrorCategory.INVALID_VALUE,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a [\n    \"hello\"\n]\n")).Category);
        Assert.Equal(ParseErrorCategory.INVALID_KEY,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("bad key = x\n")).Category);
        Assert.Equal(ParseErrorCategory.MISSING_ENTRY_DELIMITER,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("key\n")).Category);
        Assert.Equal(ParseErrorCategory.MISSING_ENTRY_DELIMITER,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("key=x\n")).Category);
        Assert.Equal(ParseErrorCategory.DUPLICATE_KEY,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a = 1\na = 2\n")).Category);
        Assert.Equal(ParseErrorCategory.INVALID_VALUE,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a =x\n")).Category);
        Assert.Equal(ParseErrorCategory.INVALID_VALUE,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a < \n")).Category);
        Assert.Equal(ParseErrorCategory.TRAILING_TOKENS,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a ~ x\n")).Category);
        Assert.Equal(ParseErrorCategory.TRAILING_TOKENS,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a {\n} x\n")).Category);
        Assert.Equal(ParseErrorCategory.TRAILING_TOKENS,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a < EOF x\nEOF\n")).Category);
        Assert.Equal(ParseErrorCategory.INVALID_CHARACTER,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a = b\u0001c\n")).Category);
        Assert.Equal(ParseErrorCategory.INVALID_CHARACTER,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a < EOF\nbad\u0001\nEOF\n")).Category);
        Assert.Equal(ParseErrorCategory.INVALID_VALUE,
            Assert.Throws<RiffleParseException>(() => RiffleCodec.Parse("a [\nx\n")).Category);

        Assert.Equal(2, RiffleCodec.Parse("---\n---\n").Count);
        Assert.Equal(3, RiffleCodec.Parse("a = 1\n---\n---\nb = 2\n").Count);
        Assert.Equal(2, RiffleCodec.Parse("---\na = 1\n---\n").Count);
        Assert.Single(RiffleCodec.Parse("---\n"));
        RiffleMap crlf = RiffleCodec.ParseOne("a = 1\r\nb = 2\r\n");
        Assert.Equal("2", crlf.Get("/b").AsString());
        Assert.Single(RiffleCodec.Parse("\n"));
        Assert.Single(RiffleCodec.Parse(string.Empty));
        Assert.Equal(string.Empty, RiffleCodec.ParseOne("a =\n").Get("/a").AsString());
    }
}
