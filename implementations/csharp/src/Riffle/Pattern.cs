using System.Globalization;
using System.Text;

namespace Riffle;

/// <summary>
/// The I-Regexp profile of SCHEMA_SPEC.md §6 and Appendix C, with the exact pattern limits of §14,
/// matched by a Thompson NFA: matching never backtracks and is linear in the input length.
/// </summary>
internal sealed class CompiledPattern
{
    internal const int MaxQuantifierCount = 1000;
    internal const int MaxGroupDepth = 100;
    internal const int MaxPatternSize = 100000;

    private static readonly HashSet<string> Categories = new(StringComparer.Ordinal)
    {
        "L", "Ll", "Lm", "Lo", "Lt", "Lu", "M", "Mc", "Me", "Mn", "N", "Nd", "Nl", "No",
        "P", "Pc", "Pd", "Pe", "Pf", "Pi", "Po", "Ps", "S", "Sc", "Sk", "Sm", "So",
        "Z", "Zl", "Zp", "Zs", "C", "Cc", "Cf", "Cn", "Co",
    };

    private static readonly Dictionary<int, int> SingleEscapes = new()
    {
        [0x28] = 0x28,
        [0x29] = 0x29,
        [0x2a] = 0x2a,
        [0x2b] = 0x2b,
        [0x2d] = 0x2d,
        [0x2e] = 0x2e,
        [0x3f] = 0x3f,
        [0x5b] = 0x5b,
        [0x5c] = 0x5c,
        [0x5d] = 0x5d,
        [0x5e] = 0x5e,
        [0x6e] = 0x0a,
        [0x72] = 0x0d,
        [0x74] = 0x09,
        [0x7b] = 0x7b,
        [0x7c] = 0x7c,
        [0x7d] = 0x7d,
        [0x24] = 0x24,
    };

    private const int CharState = 0;
    private const int SplitState = 1;
    private const int StartState = 2;
    private const int EndState = 3;
    private const int MatchState = 4;
    private const int EpsilonState = 5;
    private const long Cap = MaxPatternSize + 1;

    private readonly State[] _states;
    private readonly int _start;

    private CompiledPattern(string source, State[] states, int start)
    {
        Source = source;
        _states = states;
        _start = start;
    }

    /// <summary>The source text of the pattern.</summary>
    internal string Source { get; }

    /// <summary>Checks <paramref name="source"/> against the profile and limits, and compiles it.</summary>
    internal static CompiledPattern Compile(string source)
    {
        ArgumentNullException.ThrowIfNull(source);
        for (int i = 0; i < source.Length; i++)
        {
            char c = source[i];
            if (char.IsHighSurrogate(c) && i + 1 < source.Length && char.IsLowSurrogate(source[i + 1]))
            {
                i++;
                continue;
            }
            if (char.IsHighSurrogate(c) || char.IsLowSurrogate(c))
            {
                throw new PatternException("invalid pattern: an unpaired surrogate is not a scalar value");
            }
        }
        (Node node, long size) = new PatternParser(source).Parse();
        if (size > MaxPatternSize)
        {
            throw new PatternException(
                string.Create(CultureInfo.InvariantCulture, $"invalid pattern: the pattern size exceeds {MaxPatternSize}"));
        }
        Compiler compiler = new();
        int start = compiler.Finish(compiler.Compile(node));
        return new CompiledPattern(source, [.. compiler.States], start);
    }

    /// <summary>Returns whether the pattern matches the whole of <paramref name="text"/>.</summary>
    internal bool Matches(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        List<int> cps = new(text.Length);
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (char.IsHighSurrogate(c) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1]))
            {
                cps.Add(char.ConvertToUtf32(c, text[i + 1]));
                i++;
            }
            else
            {
                cps.Add(c);
            }
        }
        int length = cps.Count;
        int[] marks = new int[_states.Length];
        Array.Fill(marks, -1);
        List<int> current = [];
        List<int> next = [];
        List<int> stack = [];
        int generation = 0;

        void AddClosure(int from, int position, List<int> list, int gen)
        {
            stack.Add(from);
            while (stack.Count > 0)
            {
                int s = stack[^1];
                stack.RemoveAt(stack.Count - 1);
                if (s < 0 || marks[s] == gen)
                {
                    continue;
                }
                marks[s] = gen;
                State state = _states[s];
                switch (state.Kind)
                {
                    case SplitState:
                        stack.Add(state.Out2);
                        stack.Add(state.Out);
                        break;
                    case EpsilonState:
                        stack.Add(state.Out);
                        break;
                    case StartState:
                        if (position == 0)
                        {
                            stack.Add(state.Out);
                        }
                        break;
                    case EndState:
                        if (position == length)
                        {
                            stack.Add(state.Out);
                        }
                        break;
                    default:
                        list.Add(s);
                        break;
                }
            }
        }

        AddClosure(_start, 0, current, generation);
        for (int i = 0; i < length; i++)
        {
            if (current.Count == 0)
            {
                return false;
            }
            int cp = cps[i];
            generation++;
            next.Clear();
            foreach (int s in current)
            {
                State state = _states[s];
                if (state.Kind == CharState && TestMatches(state.Test!, cp))
                {
                    AddClosure(state.Out, i + 1, next, generation);
                }
            }
            (current, next) = (next, current);
        }
        foreach (int s in current)
        {
            if (_states[s].Kind == MatchState)
            {
                return true;
            }
        }
        return false;
    }

    private static bool PropertyMatches(PropertyTest property, int cp)
    {
        string category = UnicodeCategories.CategoryOf(cp);
        bool hit = property.Category.Length == 1
            ? category[0] == property.Category[0]
            : string.Equals(category, property.Category, StringComparison.Ordinal);
        return hit != property.Negated;
    }

    private static bool TestMatches(CharTest test, int cp)
    {
        if (cp >= 0xd800 && cp <= 0xdfff)
        {
            return false;
        }
        switch (test)
        {
            case LiteralTest literal:
                return cp == literal.CodePoint;
            case AnyTest:
                return cp != 0x0a && cp != 0x0d;
            case PropertyNodeTest property:
                return PropertyMatches(property.Property, cp);
            case ClassTest charClass:
                bool inside = false;
                foreach ((int lo, int hi) in charClass.Ranges)
                {
                    if (cp >= lo && cp <= hi)
                    {
                        inside = true;
                        break;
                    }
                }
                if (!inside)
                {
                    foreach (PropertyTest propertyTest in charClass.Properties)
                    {
                        if (PropertyMatches(propertyTest, cp))
                        {
                            inside = true;
                            break;
                        }
                    }
                }
                return inside != charClass.Negated;
            default:
                return false;
        }
    }

    private static long AddSize(long a, long b)
    {
        long sum = a + b;
        return sum >= Cap ? Cap : sum;
    }

    private static long MulSize(long a, long b)
    {
        if (a == 0 || b == 0)
        {
            return 0;
        }
        if (a >= Cap || b >= Cap || a > Cap / b)
        {
            return Cap;
        }
        long product = a * b;
        return product >= Cap ? Cap : product;
    }

    private static bool IsLiteral(int cp) =>
        cp != 0x28 && cp != 0x29 && cp != 0x2a && cp != 0x2b && cp != 0x2e && cp != 0x3f &&
        cp != 0x5b && cp != 0x5c && cp != 0x5d && cp != 0x7b && cp != 0x7c && cp != 0x7d &&
        !(cp >= 0xd800 && cp <= 0xdfff);

    private static bool IsClassChar(int cp) =>
        cp != 0x2d && cp != 0x5b && cp != 0x5c && cp != 0x5d && !(cp >= 0xd800 && cp <= 0xdfff);

    private sealed class PropertyTest
    {
        internal PropertyTest(string category, bool negated)
        {
            Category = category;
            Negated = negated;
        }

        internal string Category { get; }

        internal bool Negated { get; }
    }

    private abstract class CharTest
    {
    }

    private sealed class LiteralTest : CharTest
    {
        internal LiteralTest(int codePoint)
        {
            CodePoint = codePoint;
        }

        internal int CodePoint { get; }
    }

    private sealed class AnyTest : CharTest
    {
    }

    private sealed class PropertyNodeTest : CharTest
    {
        internal PropertyNodeTest(PropertyTest property)
        {
            Property = property;
        }

        internal PropertyTest Property { get; }
    }

    private sealed class ClassTest : CharTest
    {
        internal ClassTest(bool negated, List<(int Lo, int Hi)> ranges, List<PropertyTest> properties)
        {
            Negated = negated;
            Ranges = ranges;
            Properties = properties;
        }

        internal bool Negated { get; }

        internal List<(int Lo, int Hi)> Ranges { get; }

        internal List<PropertyTest> Properties { get; }
    }

    private abstract class Node
    {
    }

    private sealed class CharNode : Node
    {
        internal CharNode(CharTest test)
        {
            Test = test;
        }

        internal CharTest Test { get; }
    }

    private sealed class StartNode : Node
    {
    }

    private sealed class EndNode : Node
    {
    }

    private sealed class ConcatNode : Node
    {
        internal ConcatNode(List<Node> items)
        {
            Items = items;
        }

        internal List<Node> Items { get; }
    }

    private sealed class AltNode : Node
    {
        internal AltNode(List<Node> branches)
        {
            Branches = branches;
        }

        internal List<Node> Branches { get; }
    }

    private sealed class RepeatNode : Node
    {
        internal RepeatNode(Node inner, int min, int? max)
        {
            Inner = inner;
            Min = min;
            Max = max;
        }

        internal Node Inner { get; }

        internal int Min { get; }

        internal int? Max { get; }
    }

    private sealed class PatternParser
    {
        private readonly List<int> _cps;
        private int _pos;
        private int _depth;

        internal PatternParser(string text)
        {
            _cps = [];
            for (int i = 0; i < text.Length; i++)
            {
                char c = text[i];
                if (char.IsHighSurrogate(c) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1]))
                {
                    _cps.Add(char.ConvertToUtf32(c, text[i + 1]));
                    i++;
                }
                else
                {
                    _cps.Add(c);
                }
            }
        }

        internal (Node Node, long Size) Parse()
        {
            (Node node, long size) = Alternation();
            if (_pos != _cps.Count)
            {
                Fail("unexpected character");
            }
            return (node, size);
        }

        private void Fail(string reason) => throw new PatternException($"invalid pattern: {reason}");

        private int Peek(int offset = 0)
        {
            int i = _pos + offset;
            return i < _cps.Count ? _cps[i] : -1;
        }

        private (Node Node, long Size) Alternation()
        {
            List<Node> branches = [];
            List<long> sizes = [];
            while (true)
            {
                (Node node, long branchSize) = Branch();
                branches.Add(node);
                sizes.Add(branchSize);
                if (Peek() != 0x7c)
                {
                    break;
                }
                _pos++;
            }
            if (branches.Count == 1)
            {
                return (branches[0], sizes[0]);
            }
            long size = MulSize(2, branches.Count);
            foreach (long branchSize in sizes)
            {
                size = AddSize(size, branchSize);
            }
            return (new AltNode(branches), size);
        }

        private (Node Node, long Size) Branch()
        {
            List<Node> items = [];
            long size = 0;
            while (_pos < _cps.Count)
            {
                int c = Peek();
                if (c == 0x7c || c == 0x29)
                {
                    break;
                }
                (Node atomNode, long atomSize) = Atom();
                (Node pieceNode, long pieceSize) = Quantifier(atomNode, atomSize);
                items.Add(pieceNode);
                size = AddSize(size, pieceSize);
            }
            if (items.Count == 0)
            {
                return (new ConcatNode(items), 1);
            }
            return (items.Count == 1 ? items[0] : new ConcatNode(items), size);
        }

        private (Node Node, long Size) Atom()
        {
            int c = Peek();
            if (c == 0x28)
            {
                _pos++;
                _depth++;
                if (_depth > MaxGroupDepth)
                {
                    Fail(string.Create(CultureInfo.InvariantCulture, $"groups nest deeper than {MaxGroupDepth}"));
                }
                (Node inner, long innerSize) = Alternation();
                if (Peek() != 0x29)
                {
                    Fail("a group is not closed");
                }
                _pos++;
                _depth--;
                return (inner, innerSize);
            }
            if (c == 0x2e)
            {
                _pos++;
                return (new CharNode(new AnyTest()), 1);
            }
            if (c == 0x5b)
            {
                return (new CharNode(CharClass()), 1);
            }
            if (c == 0x5c)
            {
                int next = Peek(1);
                if (next == 0x70 || next == 0x50)
                {
                    return (new CharNode(new PropertyNodeTest(Property())), 1);
                }
                return (new CharNode(new LiteralTest(Escape())), 1);
            }
            if (c == 0x5e)
            {
                _pos++;
                return (new StartNode(), 1);
            }
            if (c == 0x24)
            {
                _pos++;
                return (new EndNode(), 1);
            }
            if (c < 0 || !IsLiteral(c))
            {
                Fail("a quantifier or metacharacter has no atom to apply to");
            }
            _pos++;
            return (new CharNode(new LiteralTest(c)), 1);
        }

        private int Escape()
        {
            int next = Peek(1);
            if (!SingleEscapes.TryGetValue(next, out int value))
            {
                Fail("unsupported escape");
            }
            _pos += 2;
            return value;
        }

        private PropertyTest Property()
        {
            bool negated = Peek(1) == 0x50;
            if (Peek(2) != 0x7b)
            {
                Fail("a property escape needs braces");
            }
            int i = _pos + 3;
            StringBuilder name = new();
            while (i < _cps.Count && _cps[i] != 0x7d)
            {
                name.Append((char)_cps[i]);
                i++;
                if (name.Length > 2)
                {
                    break;
                }
            }
            if (i >= _cps.Count || _cps[i] != 0x7d || !Categories.Contains(name.ToString()))
            {
                Fail("unsupported character property");
            }
            _pos = i + 1;
            return new PropertyTest(name.ToString(), negated);
        }

        private CharTest CharClass()
        {
            _pos++;
            bool negated = false;
            if (Peek() == 0x5e)
            {
                negated = true;
                _pos++;
            }
            List<(int Lo, int Hi)> ranges = [];
            List<PropertyTest> properties = [];
            int count = 0;
            if (Peek() == 0x2d)
            {
                ranges.Add((0x2d, 0x2d));
                _pos++;
                count++;
            }
            while (true)
            {
                int c = Peek();
                if (c == 0x5d)
                {
                    break;
                }
                if (c == 0x2d)
                {
                    if (Peek(1) != 0x5d || count == 0)
                    {
                        Fail("a '-' in a class must be first, last, or a range");
                    }
                    ranges.Add((0x2d, 0x2d));
                    _pos++;
                    count++;
                    continue;
                }
                if (c < 0)
                {
                    Fail("a class is not closed");
                }
                if (c == 0x5c && (Peek(1) == 0x70 || Peek(1) == 0x50))
                {
                    properties.Add(Property());
                    count++;
                    continue;
                }
                int lo = ClassChar();
                if (Peek() == 0x2d && Peek(1) != 0x5d && Peek(1) >= 0)
                {
                    _pos++;
                    if (Peek() == 0x5c && (Peek(1) == 0x70 || Peek(1) == 0x50))
                    {
                        Fail("a property cannot end a range");
                    }
                    int hi = ClassChar();
                    if (lo > hi)
                    {
                        Fail("a class range runs backwards");
                    }
                    ranges.Add((lo, hi));
                }
                else
                {
                    ranges.Add((lo, lo));
                }
                count++;
            }
            if (count == 0)
            {
                Fail("an empty class is not a pattern");
            }
            _pos++;
            return new ClassTest(negated, ranges, properties);
        }

        private int ClassChar()
        {
            int c = Peek();
            if (c == 0x5c)
            {
                return Escape();
            }
            if (c < 0 || !IsClassChar(c))
            {
                Fail("invalid character in a class");
            }
            _pos++;
            return c;
        }

        private int Count()
        {
            int start = _pos;
            while (Peek() >= 0x30 && Peek() <= 0x39)
            {
                _pos++;
            }
            if (_pos == start)
            {
                Fail("a range quantifier needs a count");
            }
            int first = start;
            while (first < _pos - 1 && _cps[first] == 0x30)
            {
                first++;
            }
            if (_pos - first > 4)
            {
                Fail(string.Create(CultureInfo.InvariantCulture, $"a range quantifier count exceeds {MaxQuantifierCount}"));
            }
            int value = 0;
            for (int i = first; i < _pos; i++)
            {
                value = (value * 10) + (_cps[i] - 0x30);
            }
            if (value > MaxQuantifierCount)
            {
                Fail(string.Create(CultureInfo.InvariantCulture, $"a range quantifier count exceeds {MaxQuantifierCount}"));
            }
            return value;
        }

        private (Node Node, long Size) Quantifier(Node node, long size)
        {
            int c = Peek();
            int min;
            int? max;
            if (c == 0x2a)
            {
                _pos++;
                min = 0;
                max = null;
            }
            else if (c == 0x2b)
            {
                _pos++;
                min = 1;
                max = null;
            }
            else if (c == 0x3f)
            {
                _pos++;
                min = 0;
                max = 1;
            }
            else if (c == 0x7b)
            {
                _pos++;
                min = Count();
                if (Peek() == 0x2c)
                {
                    _pos++;
                    max = Peek() == 0x7d ? null : Count();
                }
                else
                {
                    max = min;
                }
                if (Peek() != 0x7d)
                {
                    Fail("a range quantifier is not closed");
                }
                _pos++;
                if (max is not null && max < min)
                {
                    Fail("a range quantifier's maximum is smaller than its minimum");
                }
            }
            else
            {
                return (node, size);
            }
            long resultSize = max is null
                ? AddSize(AddSize(MulSize(min, size), size), 2)
                : AddSize(AddSize(MulSize(min, size), MulSize(max.Value - min, size + 1)), 1);
            return (new RepeatNode(node, min, max), resultSize);
        }
    }

    private sealed class State
    {
        internal int Kind { get; init; }

        internal CharTest? Test { get; init; }

        internal int Out { get; set; } = -1;

        internal int Out2 { get; set; } = -1;
    }

    private readonly struct Hole
    {
        internal Hole(int state, bool second)
        {
            StateIndex = state;
            Second = second;
        }

        internal int StateIndex { get; }

        internal bool Second { get; }
    }

    private sealed class Fragment
    {
        internal Fragment(int start, List<Hole> holes)
        {
            Start = start;
            Holes = holes;
        }

        internal int Start { get; }

        internal List<Hole> Holes { get; }
    }

    private sealed class Compiler
    {
        private readonly List<State> _states = [];

        internal IReadOnlyList<State> States => _states;

        internal Fragment Compile(Node node)
        {
            switch (node)
            {
                case CharNode charNode:
                    {
                        int s = StateOf(CharState, charNode.Test);
                        return new Fragment(s, [new Hole(s, false)]);
                    }
                case StartNode:
                    {
                        int s = StateOf(StartState, null);
                        return new Fragment(s, [new Hole(s, false)]);
                    }
                case EndNode:
                    {
                        int s = StateOf(EndState, null);
                        return new Fragment(s, [new Hole(s, false)]);
                    }
                case ConcatNode concat:
                    {
                        if (concat.Items.Count == 0)
                        {
                            int s = StateOf(EpsilonState, null);
                            return new Fragment(s, [new Hole(s, false)]);
                        }
                        Fragment? first = null;
                        List<Hole> holes = [];
                        foreach (Node item in concat.Items)
                        {
                            Fragment fragment = Compile(item);
                            if (first is null)
                            {
                                first = fragment;
                            }
                            else
                            {
                                Patch(holes, fragment.Start);
                            }
                            holes = fragment.Holes;
                        }
                        return new Fragment(first!.Start, holes);
                    }
                case AltNode alt:
                    {
                        int start = -1;
                        int previousSplit = -1;
                        List<Hole> holes = [];
                        for (int i = 0; i < alt.Branches.Count; i++)
                        {
                            Fragment fragment = Compile(alt.Branches[i]);
                            holes.AddRange(fragment.Holes);
                            if (i < alt.Branches.Count - 1)
                            {
                                int split = StateOf(SplitState, null);
                                _states[split].Out = fragment.Start;
                                if (previousSplit < 0)
                                {
                                    start = split;
                                }
                                else
                                {
                                    _states[previousSplit].Out2 = split;
                                }
                                previousSplit = split;
                            }
                            else if (previousSplit < 0)
                            {
                                start = fragment.Start;
                            }
                            else
                            {
                                _states[previousSplit].Out2 = fragment.Start;
                            }
                        }
                        return new Fragment(start, holes);
                    }
                case RepeatNode repeat:
                    return Repeat(repeat.Inner, repeat.Min, repeat.Max);
                default:
                    throw new PatternException("invalid pattern: unsupported node");
            }
        }

        internal int Finish(Fragment fragment)
        {
            int match = StateOf(MatchState, null);
            Patch(fragment.Holes, match);
            return fragment.Start;
        }

        private int StateOf(int kind, CharTest? test)
        {
            _states.Add(new State { Kind = kind, Test = test });
            return _states.Count - 1;
        }

        private void Patch(List<Hole> holes, int target)
        {
            foreach (Hole hole in holes)
            {
                if (hole.Second)
                {
                    _states[hole.StateIndex].Out2 = target;
                }
                else
                {
                    _states[hole.StateIndex].Out = target;
                }
            }
        }

        private Fragment Repeat(Node node, int min, int? max)
        {
            List<Fragment> parts = [];
            for (int i = 0; i < min; i++)
            {
                parts.Add(Compile(node));
            }
            Fragment? tail = null;
            if (max is null)
            {
                int split = StateOf(SplitState, null);
                Fragment body = Compile(node);
                _states[split].Out = body.Start;
                Patch(body.Holes, split);
                tail = new Fragment(split, [new Hole(split, true)]);
            }
            else if (max > min)
            {
                Fragment? inner = null;
                for (int i = 0; i < max.Value - min; i++)
                {
                    int split = StateOf(SplitState, null);
                    Fragment body = Compile(node);
                    _states[split].Out = body.Start;
                    List<Hole> holes = [new Hole(split, true)];
                    if (inner is null)
                    {
                        holes.AddRange(body.Holes);
                    }
                    else
                    {
                        Patch(body.Holes, inner.Start);
                        holes.AddRange(inner.Holes);
                    }
                    inner = new Fragment(split, holes);
                }
                tail = inner;
            }
            if (tail is not null)
            {
                parts.Add(tail);
            }
            if (parts.Count == 0)
            {
                int s = StateOf(EpsilonState, null);
                return new Fragment(s, [new Hole(s, false)]);
            }
            for (int i = 1; i < parts.Count; i++)
            {
                Patch(parts[i - 1].Holes, parts[i].Start);
            }
            return new Fragment(parts[0].Start, parts[^1].Holes);
        }
    }
}
