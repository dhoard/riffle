using System.Globalization;
using System.Text;

namespace Riffle;

/// <summary>Shared schema node helpers and typed comparison keys.</summary>
internal static class SchemaNodes
{
    internal static readonly HashSet<string> ScalarTypes = new(StringComparer.Ordinal)
    {
        "string",
        "integer",
        "decimal",
        "boolean",
    };

    internal static readonly string[] Constraints =
    [
        "minLength", "maxLength", "notBlank", "pattern", "min", "max", "minExclusive", "maxExclusive",
    ];

    internal static readonly string[] Alternatives = ["string", "map", "array", "null"];

    internal static string? Text(RiffleMap node, string key) =>
        node.Member(key) is RiffleString text ? text.Value : null;

    internal static string TypeOf(RiffleMap node) => Text(node, "type") ?? string.Empty;

    internal static bool Flag(RiffleMap node, string key) =>
        string.Equals(Text(node, key), "true", StringComparison.Ordinal);

    internal static RiffleMap? MapMember(RiffleMap? node, string key) =>
        node is null ? null : node.Member(key) as RiffleMap;

    internal static string KindAlternative(RiffleValue value) => value.Kind switch
    {
        ValueKind.String => "string",
        ValueKind.Null => "null",
        ValueKind.Map => "map",
        ValueKind.Array => "array",
        _ => "value",
    };

    /// <summary>Iterative nesting depth, counting every explicit map or array block.</summary>
    internal static int TreeDepth(RiffleValue root)
    {
        int max = 0;
        List<(RiffleValue Value, int Depth)> stack = [(root, 0)];
        while (stack.Count > 0)
        {
            (RiffleValue value, int depth) = stack[^1];
            stack.RemoveAt(stack.Count - 1);
            if (value is RiffleMap map)
            {
                if (depth > max)
                {
                    max = depth;
                }
                foreach (RiffleValue child in map.Values)
                {
                    stack.Add((child, depth + 1));
                }
            }
            else if (value is RiffleArray array)
            {
                if (depth > max)
                {
                    max = depth;
                }
                for (int i = 0; i < array.Count; i++)
                {
                    stack.Add((array[i], depth + 1));
                }
            }
        }
        return max;
    }

    /// <summary>The value-model comparison key: equal keys exactly for semantically equal values.</summary>
    internal static string ValueKey(RiffleValue value) =>
        value is RiffleString text ? "t:" + text.Value : "v:" + StructureKey(value);

    /// <summary>A collision-free canonical encoding of a value tree, computed without recursion.</summary>
    internal static string StructureKey(RiffleValue value)
    {
        StringBuilder output = new();
        Stack<object> stack = [];
        stack.Push(value);
        while (stack.Count > 0)
        {
            object item = stack.Pop();
            if (item is string literal)
            {
                output.Append(literal);
                continue;
            }
            RiffleValue current = (RiffleValue)item;
            switch (current)
            {
                case RiffleString text:
                    output.Append('S')
                        .Append(text.Value.Length.ToString(CultureInfo.InvariantCulture))
                        .Append(':')
                        .Append(text.Value);
                    break;
                case RiffleNull:
                    output.Append('N');
                    break;
                case RiffleArray array:
                    output.Append('A').Append(array.Count.ToString(CultureInfo.InvariantCulture)).Append('[');
                    stack.Push("]");
                    for (int i = array.Count - 1; i >= 0; i--)
                    {
                        stack.Push(array[i]);
                        if (i > 0)
                        {
                            stack.Push(",");
                        }
                    }
                    break;
                case RiffleMap map:
                    output.Append('M').Append(map.Count.ToString(CultureInfo.InvariantCulture)).Append('{');
                    stack.Push("}");
                    List<KeyValuePair<string, RiffleValue>> sorted = [.. map.Entries];
                    sorted.Sort(static (left, right) => string.CompareOrdinal(left.Key, right.Key));
                    for (int i = sorted.Count - 1; i >= 0; i--)
                    {
                        stack.Push(sorted[i].Value);
                        stack.Push(KeyEncoding(sorted[i].Key));
                        if (i > 0)
                        {
                            stack.Push(",");
                        }
                    }
                    break;
            }
        }
        return output.ToString();
    }

    /// <summary>The comparison key of SCHEMA_SPEC.md §5 for a node type.</summary>
    internal static string ComparisonKey(RiffleValue value, string? type)
    {
        if (value is not RiffleString text)
        {
            return ValueKey(value);
        }
        if (string.Equals(type, "integer", StringComparison.Ordinal))
        {
            try
            {
                long number = RiffleInterpreter.InterpretInt64(text.Value);
                return "i:" + number.ToString(CultureInfo.InvariantCulture);
            }
            catch (RiffleAccessException)
            {
                return "t:" + text.Value;
            }
        }
        if (string.Equals(type, "decimal", StringComparison.Ordinal))
        {
            try
            {
                return "d:" + RiffleDecimal.Parse(text.Value).ToString();
            }
            catch (RiffleAccessException)
            {
                return "t:" + text.Value;
            }
        }
        return "t:" + text.Value;
    }

    /// <summary>Resolves a chain of <c>ref</c> nodes, or null when missing or circular.</summary>
    internal static RiffleMap? SafeResolve(RiffleMap node, RiffleMap? definitions)
    {
        HashSet<RiffleMap> seen = [];
        RiffleMap current = node;
        while (string.Equals(TypeOf(current), "ref", StringComparison.Ordinal))
        {
            if (!seen.Add(current))
            {
                return null;
            }
            string? name = Text(current, "definition");
            RiffleMap? target = name is null || definitions is null ? null : definitions.Member(name) as RiffleMap;
            if (target is null)
            {
                return null;
            }
            current = target;
        }
        return current;
    }

    internal static bool AlternativeFits(string alternative, string type) => alternative switch
    {
        "string" => ScalarTypes.Contains(type),
        "map" => string.Equals(type, "map", StringComparison.Ordinal) ||
            string.Equals(type, "taggedUnion", StringComparison.Ordinal),
        "array" => string.Equals(type, "array", StringComparison.Ordinal),
        _ => string.Equals(type, "null", StringComparison.Ordinal),
    };

    internal static long ParseCount(string text) => RiffleInterpreter.InterpretInt64(text);

    internal static bool HasNonBlank(string text)
    {
        foreach (char c in text)
        {
            if (c != '\t' && c != '\n' && c != '\r' && c != ' ')
            {
                return true;
            }
        }
        return false;
    }

    internal static List<string> RuleKeys(RiffleMap rule)
    {
        List<string> names = [];
        if (rule.Member("keys") is RiffleArray keys)
        {
            foreach (RiffleValue value in keys.Items)
            {
                if (value is RiffleString text)
                {
                    names.Add(text.Value);
                }
            }
        }
        return names;
    }

    private static string KeyEncoding(string key) =>
        string.Create(CultureInfo.InvariantCulture, $"{key.Length}:{key}");
}

/// <summary>The validation traversal of SCHEMA_SPEC.md §12 over the nodes of a schema document.</summary>
internal sealed class SchemaValidator
{
    private readonly RiffleMap? _definitions;
    private readonly Dictionary<RiffleMap, CompiledPattern?> _patterns;
    private readonly Dictionary<RiffleMap, CompiledPattern?> _keyPatterns;
    private readonly bool _mutableCache;

    internal SchemaValidator(
        RiffleMap? definitions,
        Dictionary<RiffleMap, CompiledPattern?>? patterns = null,
        Dictionary<RiffleMap, CompiledPattern?>? keyPatterns = null,
        bool mutableCache = false)
    {
        _definitions = definitions;
        _patterns = patterns ?? [];
        _keyPatterns = keyPatterns ?? [];
        _mutableCache = mutableCache || patterns is null;
    }

    internal RiffleMap Resolve(RiffleMap node) =>
        SchemaNodes.SafeResolve(node, _definitions) ??
        throw new RiffleException("a schema reference does not resolve");

    private CompiledPattern? Pattern(RiffleMap node, string key)
    {
        Dictionary<RiffleMap, CompiledPattern?> cache = key == "pattern" ? _patterns : _keyPatterns;
        if (cache.TryGetValue(node, out CompiledPattern? compiled))
        {
            return compiled;
        }
        string? source = SchemaNodes.Text(node, key);
        try
        {
            compiled = source is null ? null : CompiledPattern.Compile(source);
        }
        catch (PatternException)
        {
            compiled = null;
        }
        if (_mutableCache)
        {
            cache[node] = compiled;
        }
        return compiled;
    }

    /// <summary>Selects the node for a value as §12 steps 1 to 3 do, reporting a selection problem.</summary>
    internal RiffleMap? Select(
        RiffleValue value,
        RiffleMap start,
        RifflePath path,
        List<Problem>? problems)
    {
        RiffleMap node = Resolve(start);
        if (string.Equals(SchemaNodes.TypeOf(node), "kindUnion", StringComparison.Ordinal))
        {
            string alternative = SchemaNodes.KindAlternative(value);
            RiffleMap? alternativeNode = SchemaNodes.MapMember(node, alternative);
            if (alternativeNode is null)
            {
                problems?.Add(new Problem(
                    ProblemCategory.WRONG_KIND,
                    path,
                    value.Location,
                    $"the union has no alternative for a {RiffleValue.KindText(value.Kind)}"));
                return null;
            }
            node = Resolve(alternativeNode);
        }
        if (string.Equals(SchemaNodes.TypeOf(node), "taggedUnion", StringComparison.Ordinal))
        {
            if (value is not RiffleMap map)
            {
                problems?.Add(new Problem(
                    ProblemCategory.WRONG_KIND,
                    path,
                    value.Location,
                    $"expected a map, found {RiffleValue.KindText(value.Kind)}"));
                return null;
            }
            string discriminator = SchemaNodes.Text(node, "discriminator")!;
            RiffleValue? tag = map.Member(discriminator);
            if (tag is null)
            {
                problems?.Add(new Problem(
                    ProblemCategory.MISSING,
                    path.Child(discriminator),
                    value.Location,
                    $"the discriminator {discriminator} is absent"));
                return null;
            }
            if (tag is not RiffleString tagText)
            {
                problems?.Add(new Problem(
                    ProblemCategory.WRONG_KIND,
                    path.Child(discriminator),
                    tag.Location,
                    $"the discriminator {discriminator} must be a string"));
                return null;
            }
            RiffleMap cases = SchemaNodes.MapMember(node, "cases")!;
            RiffleMap? selected = SchemaNodes.MapMember(cases, tagText.Value);
            if (selected is null)
            {
                problems?.Add(new Problem(
                    ProblemCategory.NOT_ALLOWED,
                    path.Child(discriminator),
                    tag.Location,
                    $"the discriminator {discriminator} matches no case"));
                return null;
            }
            node = Resolve(selected);
        }
        return node;
    }

    internal void Validate(RiffleValue value, RiffleMap start, RifflePath path, List<Problem> problems)
    {
        RiffleMap? node = Select(value, start, path, problems);
        if (node is null)
        {
            return;
        }
        string type = SchemaNodes.TypeOf(node);
        SourceLocation? location = value.Location;
        string? required = SchemaNodes.ScalarTypes.Contains(type) ? "string" : type == "any" ? null : type;
        if (required is not null && SchemaNodes.KindAlternative(value) != required)
        {
            string expected = required == "string" ? $"a string ({type})" : required;
            problems.Add(new Problem(
                ProblemCategory.WRONG_KIND,
                path,
                location,
                $"expected {expected}, found {RiffleValue.KindText(value.Kind)}"));
            return;
        }
        if (value is RiffleString text)
        {
            Scalar(text, node, type, path, problems);
        }
        else if (value is RiffleArray array && type == "array")
        {
            Array(array, node, path, problems);
        }
        else if (value is RiffleMap map && type == "map")
        {
            Map(map, node, path, problems);
        }
    }

    private void Scalar(RiffleString value, RiffleMap node, string type, RifflePath path, List<Problem> problems)
    {
        SourceLocation? location = value.Location;
        RiffleValue? values = node.Member("values");
        if (type == "integer")
        {
            long number;
            try
            {
                number = RiffleInterpreter.InterpretInt64(value.Value);
            }
            catch (RiffleAccessException error)
            {
                ProblemCategory category = error.Category == AccessErrorCategory.OUT_OF_RANGE
                    ? ProblemCategory.OUT_OF_RANGE
                    : ProblemCategory.INVALID_FORMAT;
                problems.Add(new Problem(
                    category,
                    path,
                    location,
                    category == ProblemCategory.OUT_OF_RANGE ? "outside the 64-bit integer range" : "not an integer"));
                return;
            }
            string? min = SchemaNodes.Text(node, "min");
            string? max = SchemaNodes.Text(node, "max");
            if (min is not null && number < RiffleInterpreter.InterpretInt64(min))
            {
                problems.Add(new Problem(ProblemCategory.OUT_OF_RANGE, path, location, $"less than the minimum {min}"));
            }
            else if (max is not null && number > RiffleInterpreter.InterpretInt64(max))
            {
                problems.Add(new Problem(ProblemCategory.OUT_OF_RANGE, path, location, $"greater than the maximum {max}"));
            }
            Allowed(value, values, "integer", path, problems);
            return;
        }
        if (type == "decimal")
        {
            RiffleDecimal decimalValue;
            try
            {
                decimalValue = RiffleDecimal.Parse(value.Value);
            }
            catch (RiffleAccessException error)
            {
                ProblemCategory category = error.Category == AccessErrorCategory.OUT_OF_RANGE
                    ? ProblemCategory.OUT_OF_RANGE
                    : ProblemCategory.INVALID_FORMAT;
                problems.Add(new Problem(
                    category,
                    path,
                    location,
                    category == ProblemCategory.OUT_OF_RANGE
                        ? "outside the decimal exponent range"
                        : "not a decimal"));
                return;
            }
            string? min = SchemaNodes.Text(node, "min");
            string? max = SchemaNodes.Text(node, "max");
            if (min is not null)
            {
                int comparison = decimalValue.Compare(RiffleDecimal.Parse(min));
                if (SchemaNodes.Flag(node, "minExclusive") ? comparison <= 0 : comparison < 0)
                {
                    problems.Add(new Problem(ProblemCategory.OUT_OF_RANGE, path, location, $"below the minimum {min}"));
                    Allowed(value, values, "decimal", path, problems);
                    return;
                }
            }
            if (max is not null)
            {
                int comparison = decimalValue.Compare(RiffleDecimal.Parse(max));
                if (SchemaNodes.Flag(node, "maxExclusive") ? comparison >= 0 : comparison > 0)
                {
                    problems.Add(new Problem(ProblemCategory.OUT_OF_RANGE, path, location, $"above the maximum {max}"));
                }
            }
            Allowed(value, values, "decimal", path, problems);
            return;
        }
        if (type == "boolean")
        {
            try
            {
                RiffleInterpreter.InterpretBoolean(value.Value);
            }
            catch (RiffleAccessException)
            {
                problems.Add(new Problem(ProblemCategory.INVALID_FORMAT, path, location, "not a boolean"));
            }
            return;
        }
        if (values is not null)
        {
            Allowed(value, values, "string", path, problems);
            return;
        }
        string? minLength = SchemaNodes.Text(node, "minLength");
        string? maxLength = SchemaNodes.Text(node, "maxLength");
        if (minLength is not null || maxLength is not null)
        {
            long length = RiffleDecoder.CodePointCount(value.Value);
            if (minLength is not null && length < SchemaNodes.ParseCount(minLength))
            {
                problems.Add(new Problem(
                    ProblemCategory.INVALID_LENGTH,
                    path,
                    location,
                    $"shorter than minLength {minLength}"));
            }
            else if (maxLength is not null && length > SchemaNodes.ParseCount(maxLength))
            {
                problems.Add(new Problem(
                    ProblemCategory.INVALID_LENGTH,
                    path,
                    location,
                    $"longer than maxLength {maxLength}"));
            }
        }
        if (SchemaNodes.Flag(node, "notBlank") && !SchemaNodes.HasNonBlank(value.Value))
        {
            problems.Add(new Problem(ProblemCategory.BLANK, path, location, "the string is blank"));
        }
        if (node.ContainsKey("pattern"))
        {
            CompiledPattern? pattern = Pattern(node, "pattern");
            if (pattern is not null && !pattern.Matches(value.Value))
            {
                problems.Add(new Problem(
                    ProblemCategory.PATTERN_MISMATCH,
                    path,
                    location,
                    $"does not match the pattern {pattern.Source}"));
            }
        }
    }

    private static void Allowed(
        RiffleString value,
        RiffleValue? values,
        string type,
        RifflePath path,
        List<Problem> problems)
    {
        if (values is not RiffleArray array)
        {
            return;
        }
        string key = SchemaNodes.ComparisonKey(value, type);
        foreach (RiffleValue item in array.Items)
        {
            if (string.Equals(SchemaNodes.ComparisonKey(item, type), key, StringComparison.Ordinal))
            {
                return;
            }
        }
        problems.Add(new Problem(ProblemCategory.NOT_ALLOWED, path, value.Location, "not one of the allowed values"));
    }

    private void Array(RiffleArray value, RiffleMap node, RifflePath path, List<Problem> problems)
    {
        RiffleMap items = SchemaNodes.MapMember(node, "items")!;
        for (int i = 0; i < value.Count; i++)
        {
            Validate(value[i], items, path.Index(i), problems);
        }
        string? minItems = SchemaNodes.Text(node, "minItems");
        string? maxItems = SchemaNodes.Text(node, "maxItems");
        long count = value.Count;
        if (minItems is not null && count < SchemaNodes.ParseCount(minItems))
        {
            problems.Add(new Problem(
                ProblemCategory.INVALID_SIZE,
                path,
                value.Location,
                $"fewer than minItems {minItems}"));
        }
        else if (maxItems is not null && count > SchemaNodes.ParseCount(maxItems))
        {
            problems.Add(new Problem(
                ProblemCategory.INVALID_SIZE,
                path,
                value.Location,
                $"more than maxItems {maxItems}"));
        }
        if (SchemaNodes.Flag(node, "unique"))
        {
            string itemType = SchemaNodes.TypeOf(Resolve(items));
            string? scalar = SchemaNodes.ScalarTypes.Contains(itemType) ? itemType : null;
            HashSet<string> seen = new(StringComparer.Ordinal);
            for (int i = 0; i < value.Count; i++)
            {
                RiffleValue element = value[i];
                string key = scalar is null
                    ? SchemaNodes.ValueKey(element)
                    : SchemaNodes.ComparisonKey(element, scalar);
                if (!seen.Add(key))
                {
                    problems.Add(new Problem(
                        ProblemCategory.DUPLICATE,
                        path.Index(i),
                        element.Location,
                        "equals an earlier element"));
                }
            }
        }
        string? uniqueKey = SchemaNodes.Text(node, "uniqueKey");
        if (uniqueKey is not null)
        {
            HashSet<string> seen = new(StringComparer.Ordinal);
            for (int i = 0; i < value.Count; i++)
            {
                if (value[i] is not RiffleMap element)
                {
                    continue;
                }
                RiffleValue? member = element.Member(uniqueKey);
                if (member is null)
                {
                    continue;
                }
                RiffleMap? memberNode = UniqueKeyNode(element, items, uniqueKey);
                string? memberType = memberNode is null ? null : SchemaNodes.TypeOf(memberNode);
                string key = memberType is not null && SchemaNodes.ScalarTypes.Contains(memberType)
                    ? SchemaNodes.ComparisonKey(member, memberType)
                    : SchemaNodes.ValueKey(member);
                if (!seen.Add(key))
                {
                    problems.Add(new Problem(
                        ProblemCategory.DUPLICATE,
                        path.Index(i),
                        element.Location,
                        $"member {uniqueKey} equals that of an earlier element"));
                }
            }
        }
    }

    private RiffleMap? UniqueKeyNode(RiffleMap element, RiffleMap items, string name)
    {
        RiffleMap node = Resolve(items);
        while (true)
        {
            string type = SchemaNodes.TypeOf(node);
            if (type == "kindUnion")
            {
                RiffleMap? alternative = SchemaNodes.MapMember(node, "map");
                if (alternative is null)
                {
                    return null;
                }
                node = Resolve(alternative);
            }
            else if (type == "taggedUnion")
            {
                RiffleValue? tag = element.Member(SchemaNodes.Text(node, "discriminator")!);
                RiffleMap? selected = tag is RiffleString tagText
                    ? SchemaNodes.MapMember(SchemaNodes.MapMember(node, "cases")!, tagText.Value)
                    : null;
                if (selected is null)
                {
                    return null;
                }
                node = Resolve(selected);
            }
            else
            {
                break;
            }
        }
        if (SchemaNodes.TypeOf(node) != "map")
        {
            return null;
        }
        RiffleMap? keys = SchemaNodes.MapMember(node, "keys");
        RiffleMap? member = SchemaNodes.MapMember(keys, name) ?? SchemaNodes.MapMember(node, "otherKeys");
        return member is null ? null : Resolve(member);
    }

    private void Map(RiffleMap value, RiffleMap node, RifflePath path, List<Problem> problems)
    {
        RiffleMap? keys = SchemaNodes.MapMember(node, "keys");
        RiffleMap? otherKeys = SchemaNodes.MapMember(node, "otherKeys");
        foreach (KeyValuePair<string, RiffleValue> entry in value.Entries)
        {
            RiffleValue? declared = keys?.Member(entry.Key);
            if (declared is RiffleMap declaredMap)
            {
                Validate(entry.Value, declaredMap, path.Child(entry.Key), problems);
            }
            else if (otherKeys is not null)
            {
                if (node.ContainsKey("keyPattern"))
                {
                    CompiledPattern? pattern = Pattern(node, "keyPattern");
                    if (pattern is not null && !pattern.Matches(entry.Key))
                    {
                        problems.Add(new Problem(
                            ProblemCategory.PATTERN_MISMATCH,
                            path.Child(entry.Key),
                            entry.Value.Location,
                            $"the key does not match the keyPattern {pattern.Source}"));
                    }
                }
                Validate(entry.Value, otherKeys, path.Child(entry.Key), problems);
            }
            else
            {
                problems.Add(new Problem(
                    ProblemCategory.UNKNOWN_KEY,
                    path.Child(entry.Key),
                    entry.Value.Location,
                    "the key is not declared"));
            }
        }
        if (keys is not null)
        {
            foreach (KeyValuePair<string, RiffleValue> entry in keys.Entries)
            {
                if (entry.Value is RiffleMap member &&
                    !SchemaNodes.Flag(member, "optional") &&
                    !value.ContainsKey(entry.Key))
                {
                    problems.Add(new Problem(
                        ProblemCategory.MISSING,
                        path.Child(entry.Key),
                        value.Location,
                        $"the required member {entry.Key} is absent"));
                }
            }
        }
        string? minKeys = SchemaNodes.Text(node, "minKeys");
        string? maxKeys = SchemaNodes.Text(node, "maxKeys");
        long count = value.Count;
        if (minKeys is not null && count < SchemaNodes.ParseCount(minKeys))
        {
            problems.Add(new Problem(
                ProblemCategory.INVALID_SIZE,
                path,
                value.Location,
                $"fewer than minKeys {minKeys}"));
        }
        else if (maxKeys is not null && count > SchemaNodes.ParseCount(maxKeys))
        {
            problems.Add(new Problem(
                ProblemCategory.INVALID_SIZE,
                path,
                value.Location,
                $"more than maxKeys {maxKeys}"));
        }
        if (node.Member("rules") is RiffleArray rules)
        {
            foreach (RiffleValue ruleValue in rules.Items)
            {
                if (ruleValue is RiffleMap rule)
                {
                    Rule(value, node, rule, path, problems);
                }
            }
        }
    }

    private void Rule(
        RiffleMap value,
        RiffleMap node,
        RiffleMap rule,
        RifflePath path,
        List<Problem> problems)
    {
        string? name = SchemaNodes.Text(rule, "rule");
        List<string> names = SchemaNodes.RuleKeys(rule);
        int present = 0;
        foreach (string key in names)
        {
            if (value.ContainsKey(key))
            {
                present++;
            }
        }
        string describe = string.Join(", ", names);
        bool ok = true;
        switch (name)
        {
            case "exactlyOne":
                ok = present == 1;
                break;
            case "atMostOne":
                ok = present <= 1;
                break;
            case "allOrNone":
                ok = present == 0 || present == names.Count;
                break;
            case "requires":
                {
                    string key = SchemaNodes.Text(rule, "key")!;
                    ok = !value.ContainsKey(key) || present == names.Count;
                    break;
                }
            case "memberOf":
                {
                    string key = SchemaNodes.Text(rule, "key")!;
                    string arrayName = SchemaNodes.Text(rule, "array")!;
                    RiffleValue? keyValue = value.Member(key);
                    RiffleValue? arrayValue = value.Member(arrayName);
                    if (keyValue is null || arrayValue is not RiffleArray array)
                    {
                        return;
                    }
                    RiffleMap keys = SchemaNodes.MapMember(node, "keys")!;
                    string keyType = SchemaNodes.TypeOf(Resolve(SchemaNodes.MapMember(keys, key)!));
                    RiffleMap arrayNode = Resolve(SchemaNodes.MapMember(keys, arrayName)!);
                    string itemType = SchemaNodes.TypeOf(Resolve(SchemaNodes.MapMember(arrayNode, "items")!));
                    string wanted = SchemaNodes.ComparisonKey(keyValue, keyType);
                    bool found = false;
                    foreach (RiffleValue item in array.Items)
                    {
                        if (string.Equals(SchemaNodes.ComparisonKey(item, itemType), wanted, StringComparison.Ordinal))
                        {
                            found = true;
                            break;
                        }
                    }
                    if (!found)
                    {
                        problems.Add(new Problem(
                            ProblemCategory.RULE_VIOLATION,
                            path.Child(key),
                            keyValue.Location,
                            $"memberOf: {key} is not an element of {arrayName}"));
                    }
                    return;
                }
            default:
                break;
        }
        if (!ok)
        {
            problems.Add(new Problem(
                ProblemCategory.RULE_VIOLATION,
                path,
                value.Location,
                $"{name ?? "rule"}: {describe}"));
        }
    }
}

/// <summary>The semantic checks of SCHEMA_SPEC.md §11 phase 3.</summary>
internal sealed class SemanticChecker
{
    private sealed class WalkTask
    {
        internal WalkTask(RiffleMap node, RifflePath path, bool member, bool root, string? definition)
        {
            Node = node;
            Path = path;
            Member = member;
            Root = root;
            Definition = definition;
        }

        internal RiffleMap Node { get; }

        internal RifflePath Path { get; }

        internal bool Member { get; }

        internal bool Root { get; }

        internal string? Definition { get; }
    }

    private readonly struct LocatedRef
    {
        internal LocatedRef(RifflePath path, SourceLocation? location)
        {
            Path = path;
            Location = location;
        }

        internal RifflePath Path { get; }

        internal SourceLocation? Location { get; }
    }

    private readonly RiffleMap _document;
    private readonly RiffleMap? _definitions;
    private readonly List<Problem> _problems = [];
    private readonly HashSet<string> _walked = new(StringComparer.Ordinal);
    private readonly SchemaValidator _validator;

    internal SemanticChecker(RiffleMap document)
    {
        _document = document;
        _definitions = SchemaNodes.MapMember(document, "definitions");
        _validator = new SchemaValidator(_definitions, null, null, true);
    }

    internal IReadOnlyList<Problem> Run()
    {
        RifflePath definitionsPath = RifflePath.Root.Child("definitions");
        foreach (string top in _document.Keys)
        {
            if (top == "root")
            {
                Walk(new WalkTask(
                    SchemaNodes.MapMember(_document, "root")!,
                    RifflePath.Root.Child("root"),
                    false,
                    true,
                    null));
            }
            else if (top == "definitions" && _definitions is not null)
            {
                foreach (KeyValuePair<string, RiffleValue> entry in _definitions.Entries)
                {
                    if (entry.Value is RiffleMap node && !_walked.Contains(entry.Key))
                    {
                        Walk(new WalkTask(node, definitionsPath.Child(entry.Key), false, false, entry.Key));
                    }
                }
            }
        }
        Unused();
        Circular();
        return _problems.AsReadOnly();
    }

    private RiffleMap? Resolve(RiffleMap node) => SchemaNodes.SafeResolve(node, _definitions);

    private void Walk(WalkTask first)
    {
        List<WalkTask> stack = [first];
        while (stack.Count > 0)
        {
            WalkTask task = stack[^1];
            stack.RemoveAt(stack.Count - 1);
            if (task.Definition is not null && !_walked.Add(task.Definition))
            {
                continue;
            }
            Problem? problem = Check(task);
            if (problem is not null)
            {
                _problems.Add(problem);
            }
            List<WalkTask> children = [];
            RiffleMap node = task.Node;
            RifflePath path = task.Path;
            RiffleMap? keys = SchemaNodes.MapMember(node, "keys");
            if (keys is not null && SchemaNodes.TypeOf(node) == "map")
            {
                foreach (KeyValuePair<string, RiffleValue> entry in keys.Entries)
                {
                    if (entry.Value is RiffleMap child)
                    {
                        children.Add(new WalkTask(
                            child,
                            path.Child("keys").Child(entry.Key),
                            true,
                            false,
                            null));
                    }
                }
            }
            RiffleMap? otherKeys = SchemaNodes.MapMember(node, "otherKeys");
            if (otherKeys is not null)
            {
                children.Add(new WalkTask(otherKeys, path.Child("otherKeys"), false, false, null));
            }
            RiffleMap? items = SchemaNodes.MapMember(node, "items");
            if (items is not null)
            {
                children.Add(new WalkTask(items, path.Child("items"), false, false, null));
            }
            RiffleMap? cases = SchemaNodes.MapMember(node, "cases");
            if (cases is not null && SchemaNodes.TypeOf(node) == "taggedUnion")
            {
                foreach (KeyValuePair<string, RiffleValue> entry in cases.Entries)
                {
                    if (entry.Value is RiffleMap child)
                    {
                        children.Add(new WalkTask(
                            child,
                            path.Child("cases").Child(entry.Key),
                            false,
                            false,
                            null));
                    }
                }
            }
            if (SchemaNodes.TypeOf(node) == "kindUnion")
            {
                foreach (string alternative in SchemaNodes.Alternatives)
                {
                    RiffleMap? child = SchemaNodes.MapMember(node, alternative);
                    if (child is not null)
                    {
                        children.Add(new WalkTask(child, path.Child(alternative), false, false, null));
                    }
                }
            }
            if (SchemaNodes.TypeOf(node) == "ref")
            {
                string? name = SchemaNodes.Text(node, "definition");
                RiffleMap? target = name is not null ? _definitions?.Member(name) as RiffleMap : null;
                if (name is not null && target is not null && !_walked.Contains(name))
                {
                    children.Add(new WalkTask(
                        target,
                        RifflePath.Root.Child("definitions").Child(name),
                        false,
                        false,
                        name));
                }
            }
            for (int i = children.Count - 1; i >= 0; i--)
            {
                stack.Add(children[i]);
            }
        }
    }

    private Problem? Check(WalkTask task)
    {
        RiffleMap node = task.Node;
        RifflePath path = task.Path;
        string type = SchemaNodes.TypeOf(node);
        Problem At(ProblemCategory category, string reason) => new(category, path, node.Location, reason);

        // 1. keyword combinations and bounds
        string? constraint = ConstraintProblem(node, type, task.Member);
        if (constraint is not null)
        {
            return At(ProblemCategory.INVALID_CONSTRAINT, constraint);
        }

        // 2. patterns
        foreach (string key in new[] { "pattern", "keyPattern" })
        {
            if (node.Member(key) is RiffleString value)
            {
                try
                {
                    CompiledPattern.Compile(value.Value);
                }
                catch (PatternException)
                {
                    return new Problem(
                        ProblemCategory.INVALID_PATTERN,
                        path.Child(key),
                        value.Location,
                        $"the {key} is not a valid I-Regexp");
                }
            }
        }

        // 3. taggedUnion cases
        if (type == "taggedUnion")
        {
            string discriminator = SchemaNodes.Text(node, "discriminator")!;
            RiffleMap cases = SchemaNodes.MapMember(node, "cases") ?? new RiffleMap();
            foreach (KeyValuePair<string, RiffleValue> entry in cases.Entries)
            {
                if (entry.Value is not RiffleMap child)
                {
                    continue;
                }
                RiffleMap? resolved = Resolve(child);
                if (resolved is null)
                {
                    continue;
                }
                bool usable = SchemaNodes.TypeOf(resolved) == "map";
                if (usable)
                {
                    RiffleMap resolvedKeys = SchemaNodes.MapMember(resolved, "keys") ?? new RiffleMap();
                    RiffleMap? member = SchemaNodes.MapMember(resolvedKeys, discriminator);
                    if (member is null || SchemaNodes.Flag(member, "optional"))
                    {
                        usable = false;
                    }
                    else
                    {
                        RiffleMap? memberNode = Resolve(member);
                        usable = memberNode is null || SchemaNodes.TypeOf(memberNode) == "string";
                    }
                }
                if (!usable)
                {
                    return new Problem(
                        ProblemCategory.INVALID_CONSTRAINT,
                        path.Child("cases").Child(entry.Key),
                        child.Location,
                        $"case {entry.Key} must be a map that declares the discriminator {discriminator} as a required string member");
                }
            }
        }

        // 4. kindUnion alternatives
        if (type == "kindUnion")
        {
            List<string> present = [];
            foreach (string alternative in SchemaNodes.Alternatives)
            {
                if (node.ContainsKey(alternative))
                {
                    present.Add(alternative);
                }
            }
            if (present.Count < 2)
            {
                return At(ProblemCategory.INVALID_CONSTRAINT, "a kindUnion needs at least two alternatives");
            }
            foreach (string alternative in present)
            {
                RiffleMap child = SchemaNodes.MapMember(node, alternative)!;
                RiffleMap? resolved = Resolve(child);
                if (resolved is not null && !SchemaNodes.AlternativeFits(alternative, SchemaNodes.TypeOf(resolved)))
                {
                    return new Problem(
                        ProblemCategory.INVALID_CONSTRAINT,
                        path.Child(alternative),
                        child.Location,
                        $"the {alternative} alternative has the wrong node type");
                }
            }
        }

        // 5. ref target exists
        if (type == "ref")
        {
            string? name = SchemaNodes.Text(node, "definition");
            if (name is null || _definitions?.Member(name) is not RiffleMap)
            {
                return new Problem(
                    ProblemCategory.UNKNOWN_DEFINITION,
                    path.Child("type"),
                    node.Member("type")?.Location,
                    $"the definition {name ?? string.Empty} is not declared");
            }
        }

        // 6. root kind
        if (task.Root)
        {
            RiffleMap? resolved = Resolve(node);
            if (resolved is not null &&
                SchemaNodes.TypeOf(resolved) != "map" &&
                SchemaNodes.TypeOf(resolved) != "taggedUnion")
            {
                return At(ProblemCategory.INVALID_ROOT, "the root must resolve to a map or taggedUnion node");
            }
        }

        // 7. default satisfies its member node
        RiffleValue? defaultValue = node.Member("default");
        if (task.Member && defaultValue is not null && DefaultCheckable(node))
        {
            List<Problem> defaultProblems = [];
            _validator.Validate(defaultValue, node, path.Child("default"), defaultProblems);
            if (defaultProblems.Count > 0)
            {
                return new Problem(
                    ProblemCategory.INVALID_DEFAULT,
                    path.Child("default"),
                    defaultValue.Location,
                    "the default does not satisfy its node");
            }
        }

        // 8. rules
        if (type == "map" && node.Member("rules") is RiffleArray rules)
        {
            for (int i = 0; i < rules.Count; i++)
            {
                if (rules[i] is RiffleMap rule && !RuleWellFormed(node, rule))
                {
                    return new Problem(
                        ProblemCategory.INVALID_RULE,
                        path.Child("rules").Index(i),
                        rule.Location,
                        $"rule {SchemaNodes.Text(rule, "rule") ?? string.Empty} is not well-formed");
                }
            }
        }
        return null;
    }

    private static string? ConstraintProblem(RiffleMap node, string type, bool member)
    {
        if (node.ContainsKey("values") && SchemaNodes.Constraints.Any(node.ContainsKey))
        {
            return "values cannot be combined with another constraint";
        }
        long? Count(string key)
        {
            string? value = SchemaNodes.Text(node, key);
            return value is null ? null : SchemaNodes.ParseCount(value);
        }
        foreach ((string lo, string hi) in new[]
        {
            ("minLength", "maxLength"),
            ("minKeys", "maxKeys"),
            ("minItems", "maxItems"),
        })
        {
            long? a = Count(lo);
            long? b = Count(hi);
            if (a is not null && b is not null && a > b)
            {
                return $"{lo} is greater than {hi}";
            }
        }
        string? min = SchemaNodes.Text(node, "min");
        string? max = SchemaNodes.Text(node, "max");
        if (type == "integer" &&
            min is not null &&
            max is not null &&
            RiffleInterpreter.InterpretInt64(min) > RiffleInterpreter.InterpretInt64(max))
        {
            return "min is greater than max";
        }
        if (type == "decimal")
        {
            if ((SchemaNodes.Flag(node, "minExclusive") && min is null) ||
                (SchemaNodes.Flag(node, "maxExclusive") && max is null))
            {
                return "an exclusive flag needs its bound";
            }
            if (min is not null && max is not null)
            {
                int comparison = RiffleDecimal.Parse(min).Compare(RiffleDecimal.Parse(max));
                bool exclusive = SchemaNodes.Flag(node, "minExclusive") || SchemaNodes.Flag(node, "maxExclusive");
                if (exclusive ? comparison >= 0 : comparison > 0)
                {
                    return "the bounds leave an empty range";
                }
            }
        }
        if (node.ContainsKey("keyPattern") && !node.ContainsKey("otherKeys"))
        {
            return "keyPattern requires otherKeys";
        }
        if (node.ContainsKey("unique") && node.ContainsKey("uniqueKey"))
        {
            return "unique and uniqueKey cannot both appear";
        }
        if (!member && (node.ContainsKey("optional") || node.ContainsKey("default")))
        {
            return "optional and default belong only on a member node";
        }
        if (node.ContainsKey("default") && !SchemaNodes.Flag(node, "optional"))
        {
            return "default requires optional = true";
        }
        if (node.Member("values") is RiffleArray values)
        {
            HashSet<string> seen = new(StringComparer.Ordinal);
            foreach (RiffleValue item in values.Items)
            {
                string key = SchemaNodes.ComparisonKey(item, type);
                if (!seen.Add(key))
                {
                    return "values holds two equal entries";
                }
            }
        }
        return null;
    }

    private bool DefaultCheckable(RiffleMap member)
    {
        HashSet<RiffleMap> seen = [];
        List<RiffleMap> stack = [member];
        while (stack.Count > 0)
        {
            RiffleMap node = stack[^1];
            stack.RemoveAt(stack.Count - 1);
            if (!seen.Add(node))
            {
                continue;
            }
            string type = SchemaNodes.TypeOf(node);
            if (type == "ref")
            {
                RiffleMap? target = Resolve(node);
                if (target is null)
                {
                    return false;
                }
                stack.Add(target);
                continue;
            }
            if (type == "kindUnion")
            {
                foreach (string alternative in SchemaNodes.Alternatives)
                {
                    RiffleMap? child = SchemaNodes.MapMember(node, alternative);
                    if (child is null)
                    {
                        continue;
                    }
                    RiffleMap? resolved = Resolve(child);
                    if (resolved is null || !SchemaNodes.AlternativeFits(alternative, SchemaNodes.TypeOf(resolved)))
                    {
                        return false;
                    }
                    stack.Add(child);
                }
            }
            if (type == "taggedUnion")
            {
                RiffleMap cases = SchemaNodes.MapMember(node, "cases") ?? new RiffleMap();
                foreach (RiffleValue value in cases.Values)
                {
                    if (value is not RiffleMap child)
                    {
                        continue;
                    }
                    RiffleMap? resolved = Resolve(child);
                    if (resolved is null || SchemaNodes.TypeOf(resolved) != "map")
                    {
                        return false;
                    }
                    stack.Add(child);
                }
            }
            RiffleMap? keys = SchemaNodes.MapMember(node, "keys");
            if (keys is not null && type == "map")
            {
                foreach (RiffleValue value in keys.Values)
                {
                    if (value is RiffleMap child)
                    {
                        stack.Add(child);
                    }
                }
            }
            foreach (string key in new[] { "otherKeys", "items" })
            {
                RiffleMap? child = SchemaNodes.MapMember(node, key);
                if (child is not null)
                {
                    stack.Add(child);
                }
            }
        }
        return true;
    }

    private bool RuleWellFormed(RiffleMap node, RiffleMap rule)
    {
        RiffleMap keys = SchemaNodes.MapMember(node, "keys") ?? new RiffleMap();
        string? name = SchemaNodes.Text(rule, "rule");
        List<string> names = SchemaNodes.RuleKeys(rule);
        if (new HashSet<string>(names, StringComparer.Ordinal).Count != names.Count)
        {
            return false;
        }
        bool DeclaredOptional(string key)
        {
            RiffleMap? member = SchemaNodes.MapMember(keys, key);
            return member is not null && SchemaNodes.Flag(member, "optional");
        }
        switch (name)
        {
            case "exactlyOne":
            case "atMostOne":
            case "allOrNone":
                return names.Count >= 2 && names.All(DeclaredOptional);
            case "requires":
                {
                    string? key = SchemaNodes.Text(rule, "key");
                    return key is not null && keys.ContainsKey(key) && names.Count >= 1 && names.All(DeclaredOptional);
                }
            case "memberOf":
                {
                    string? key = SchemaNodes.Text(rule, "key");
                    string? arrayName = SchemaNodes.Text(rule, "array");
                    RiffleMap? keyMember = key is null ? null : SchemaNodes.MapMember(keys, key);
                    RiffleMap? arrayMember = arrayName is null ? null : SchemaNodes.MapMember(keys, arrayName);
                    if (keyMember is null || arrayMember is null)
                    {
                        return false;
                    }
                    RiffleMap? keyNode = Resolve(keyMember);
                    RiffleMap? arrayNode = Resolve(arrayMember);
                    if (keyNode is null || arrayNode is null)
                    {
                        return true;
                    }
                    if (!SchemaNodes.ScalarTypes.Contains(SchemaNodes.TypeOf(keyNode)) ||
                        SchemaNodes.TypeOf(arrayNode) != "array")
                    {
                        return false;
                    }
                    RiffleMap? items = SchemaNodes.MapMember(arrayNode, "items");
                    RiffleMap? itemNode = items is null ? null : Resolve(items);
                    if (itemNode is null)
                    {
                        return true;
                    }
                    return SchemaNodes.TypeOf(itemNode) == SchemaNodes.TypeOf(keyNode);
                }
            default:
                return false;
        }
    }

    private List<string> References(RiffleMap start, bool consumingToo)
    {
        List<string> output = [];
        List<RiffleMap> stack = [start];
        while (stack.Count > 0)
        {
            RiffleMap node = stack[^1];
            stack.RemoveAt(stack.Count - 1);
            string type = SchemaNodes.TypeOf(node);
            if (type == "ref")
            {
                string? name = SchemaNodes.Text(node, "definition");
                if (name is not null)
                {
                    output.Add(name);
                }
                continue;
            }
            List<RiffleMap> children = [];
            foreach (KeyValuePair<string, RiffleValue> entry in node.Entries)
            {
                if (entry.Value is not RiffleMap value)
                {
                    continue;
                }
                string key = entry.Key;
                if (type == "taggedUnion" && key == "cases")
                {
                    foreach (RiffleValue child in value.Values)
                    {
                        if (child is RiffleMap childMap)
                        {
                            children.Add(childMap);
                        }
                    }
                }
                else if (type == "kindUnion" && Array.IndexOf(SchemaNodes.Alternatives, key) >= 0)
                {
                    children.Add(value);
                }
                else if (consumingToo && type == "map" && key == "keys")
                {
                    foreach (RiffleValue child in value.Values)
                    {
                        if (child is RiffleMap childMap)
                        {
                            children.Add(childMap);
                        }
                    }
                }
                else if (consumingToo && (key == "otherKeys" || key == "items"))
                {
                    children.Add(value);
                }
            }
            for (int i = children.Count - 1; i >= 0; i--)
            {
                stack.Add(children[i]);
            }
        }
        return output;
    }

    private void Unused()
    {
        if (_definitions is null)
        {
            return;
        }
        HashSet<string> reachable = new(StringComparer.Ordinal);
        RiffleMap? root = SchemaNodes.MapMember(_document, "root");
        List<RiffleMap> queue = [];
        if (root is not null)
        {
            queue.Add(root);
        }
        while (queue.Count > 0)
        {
            RiffleMap node = queue[^1];
            queue.RemoveAt(queue.Count - 1);
            foreach (string name in References(node, true))
            {
                RiffleValue? target = _definitions.Member(name);
                if (!reachable.Contains(name) && target is RiffleMap targetMap)
                {
                    reachable.Add(name);
                    queue.Add(targetMap);
                }
            }
        }
        foreach (KeyValuePair<string, RiffleValue> entry in _definitions.Entries)
        {
            if (!reachable.Contains(entry.Key))
            {
                _problems.Add(new Problem(
                    ProblemCategory.UNUSED_DEFINITION,
                    RifflePath.Root.Child("definitions").Child(entry.Key),
                    entry.Value.Location,
                    $"the definition {entry.Key} is not reachable from root"));
            }
        }
    }

    private void Circular()
    {
        RiffleMap? definitions = _definitions;
        if (definitions is null)
        {
            return;
        }
        List<string> names = [.. definitions.Keys];
        Dictionary<string, int> order = new(StringComparer.Ordinal);
        for (int i = 0; i < names.Count; i++)
        {
            order[names[i]] = i;
        }
        Dictionary<string, List<string>> edges = new(StringComparer.Ordinal);
        foreach (KeyValuePair<string, RiffleValue> entry in definitions.Entries)
        {
            List<string> targets = entry.Value is RiffleMap value
                ? References(value, false).Where(order.ContainsKey).ToList()
                : [];
            edges[entry.Key] = targets;
        }

        // Tarjan's algorithm, iterative.
        Dictionary<string, int> index = new(StringComparer.Ordinal);
        Dictionary<string, int> low = new(StringComparer.Ordinal);
        HashSet<string> onStack = new(StringComparer.Ordinal);
        List<string> stack = [];
        List<List<string>> components = [];
        int counter = 0;
        foreach (string start in names)
        {
            if (index.ContainsKey(start))
            {
                continue;
            }
            List<(string Vertex, int Next)> work = [(start, 0)];
            while (work.Count > 0)
            {
                (string v, int i) = work[^1];
                if (i == 0)
                {
                    index[v] = counter;
                    low[v] = counter;
                    counter++;
                    stack.Add(v);
                    onStack.Add(v);
                }
                List<string> targets = edges[v];
                if (i < targets.Count)
                {
                    work[^1] = (v, i + 1);
                    string w = targets[i];
                    if (!index.ContainsKey(w))
                    {
                        work.Add((w, 0));
                    }
                    else if (onStack.Contains(w))
                    {
                        low[v] = Math.Min(low[v], index[w]);
                    }
                    continue;
                }
                work.RemoveAt(work.Count - 1);
                if (work.Count > 0)
                {
                    string parent = work[^1].Vertex;
                    low[parent] = Math.Min(low[parent], low[v]);
                }
                if (low[v] == index[v])
                {
                    List<string> component = [];
                    string w;
                    do
                    {
                        w = stack[^1];
                        stack.RemoveAt(stack.Count - 1);
                        onStack.Remove(w);
                        component.Add(w);
                    }
                    while (!string.Equals(w, v, StringComparison.Ordinal));
                    components.Add(component);
                }
            }
        }
        List<List<string>> cycles = [];
        foreach (List<string> component in components)
        {
            if (component.Count > 1 || edges[component[0]].Contains(component[0]))
            {
                component.Sort((left, right) => order[left].CompareTo(order[right]));
                cycles.Add(component);
            }
        }
        cycles.Sort((left, right) => order[left[0]].CompareTo(order[right[0]]));
        foreach (List<string> cycle in cycles)
        {
            string first = cycle[0];
            HashSet<string> members = new(cycle, StringComparer.Ordinal);
            LocatedRef? located = definitions.Member(first) is RiffleMap firstNode
                ? FirstRefNaming(firstNode, RifflePath.Root.Child("definitions").Child(first), members)
                : null;
            RifflePath path = located?.Path ?? RifflePath.Root.Child("definitions").Child(first);
            _problems.Add(new Problem(
                ProblemCategory.CIRCULAR_DEFINITION,
                path,
                located?.Location,
                $"the definitions {string.Join(", ", cycle)} form a reference cycle that consumes no data"));
        }
    }

    private static LocatedRef? FirstRefNaming(RiffleMap start, RifflePath startPath, HashSet<string> names)
    {
        List<(RiffleValue Value, RifflePath Path)> stack = [(start, startPath)];
        while (stack.Count > 0)
        {
            (RiffleValue value, RifflePath path) = stack[^1];
            stack.RemoveAt(stack.Count - 1);
            if (value is RiffleMap map)
            {
                if (SchemaNodes.TypeOf(map) == "ref" &&
                    names.Contains(SchemaNodes.Text(map, "definition") ?? string.Empty))
                {
                    return new LocatedRef(path.Child("type"), map.Member("type")?.Location);
                }
                List<KeyValuePair<string, RiffleValue>> children = [];
                foreach (KeyValuePair<string, RiffleValue> entry in map.Entries)
                {
                    if (entry.Key != "default")
                    {
                        children.Add(entry);
                    }
                }
                for (int i = children.Count - 1; i >= 0; i--)
                {
                    stack.Add((children[i].Value, path.Child(children[i].Key)));
                }
            }
            else if (value is RiffleArray array)
            {
                for (int i = array.Count - 1; i >= 0; i--)
                {
                    stack.Add((array[i], path.Index(i)));
                }
            }
        }
        return null;
    }
}
