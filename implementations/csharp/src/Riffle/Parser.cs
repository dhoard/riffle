using System.Globalization;
using System.Text;

namespace Riffle;

/// <summary>Host options shared by parsing, writing, schema loading, validation, and defaults.</summary>
public sealed class RiffleOptions
{
    /// <summary>The portable nesting limit of LANGUAGE_SPEC.md §12.</summary>
    public const int MaxDepthLimit = 256;

    /// <summary>A nesting limit from 0 to 256; the portable limit 256 applies by default.</summary>
    public int MaxDepth { get; init; } = MaxDepthLimit;

    /// <summary>Returns the nesting limit in effect for <paramref name="options"/>.</summary>
    internal static int Resolve(RiffleOptions? options)
    {
        int value = options?.MaxDepth ?? MaxDepthLimit;
        if (value < 0 || value > MaxDepthLimit)
        {
            throw new ArgumentOutOfRangeException(
                nameof(options),
                value,
                string.Create(
                    CultureInfo.InvariantCulture,
                    $"MaxDepth must be an integer from 0 to {MaxDepthLimit}"));
        }
        return value;
    }
}

/// <summary>
/// The line-oriented parser of LANGUAGE_SPEC.md §9: a three-mode scanner (normal, block comment,
/// heredoc) with a context stack.
/// </summary>
internal sealed class RiffleParser
{
    private sealed class Frame
    {
        internal Frame(bool isMap, int line, int column, RifflePath path, int depth, int slot)
        {
            IsMap = isMap;
            Line = line;
            Column = column;
            Path = path;
            Depth = depth;
            Slot = slot;
        }

        internal bool IsMap { get; }

        internal List<KeyValuePair<string, RiffleValue?>> Entries { get; } = [];

        internal List<RiffleValue?> Items { get; } = [];

        internal HashSet<string> Keys { get; } = new(StringComparer.Ordinal);

        internal int Line { get; }

        internal int Column { get; }

        internal RifflePath Path { get; }

        internal int Depth { get; }

        internal int Slot { get; }
    }

    private readonly List<string> _lines;
    private readonly int _maxDepth;
    private readonly List<RiffleMap> _documents = [];
    private List<Frame> _stack;
    private bool _explicitStarted;
    private int _index;

    internal RiffleParser(string text, int maxDepth)
    {
        string[] raw = text.Split('\n');
        List<string> lines = new(raw.Length);
        for (int i = 0; i < raw.Length; i++)
        {
            string line = raw[i];
            if (line.Length > 0 && line[^1] == '\r')
            {
                line = line[..^1];
            }
            lines.Add(line);
        }
        if (lines.Count > 1 && lines[^1].Length == 0)
        {
            lines.RemoveAt(lines.Count - 1);
        }
        _lines = lines;
        _maxDepth = maxDepth;
        _stack = [NewFrame(true, 1, 1, RifflePath.Root, 0, -1)];
    }

    internal IReadOnlyList<RiffleMap> Parse()
    {
        while (_index < _lines.Count)
        {
            int lineIndex = _index;
            string line = _lines[lineIndex];
            _index++;
            int start = 0;
            int end = line.Length;
            while (start < end && IsHws(line[start]))
            {
                start++;
            }
            while (end > start && IsHws(line[end - 1]))
            {
                end--;
            }
            if (start == end)
            {
                continue;
            }
            char c = line[start];
            if (c == '#')
            {
                continue;
            }
            if (c == '/' && start + 1 < line.Length && line[start + 1] == '#')
            {
                SkipBlockComment(lineIndex);
                continue;
            }
            if (end - start == 3 && line[start] == '-' && line[start + 1] == '-' && line[start + 2] == '-')
            {
                Separator(lineIndex, start);
                continue;
            }
            if (c == '}' || c == ']')
            {
                Closer(lineIndex, line, start, end);
                continue;
            }
            Frame top = _stack[^1];
            if (top.IsMap)
            {
                Entry(top, lineIndex, line, start, end);
            }
            else
            {
                if (!IsIntroducer(c))
                {
                    Fail(ParseErrorCategory.INVALID_VALUE, lineIndex, start, "an array element must start with a value introducer");
                }
                AddValue(top, null, lineIndex, line, start, end);
            }
        }
        if (_stack.Count > 1)
        {
            Frame innermost = _stack[^1];
            throw new RiffleParseException(
                ParseErrorCategory.UNCLOSED_COLLECTION,
                innermost.Line,
                innermost.Column,
                "the stream ended inside a collection");
        }
        _documents.Add((RiffleMap)FinishFrame(_stack[0]));
        return _documents.AsReadOnly();
    }

    private static Frame NewFrame(bool isMap, int line, int column, RifflePath path, int depth, int slot) =>
        new(isMap, line, column, path, depth, slot);

    private static RiffleValue FinishFrame(Frame frame)
    {
        SourceLocation location = new(frame.Line, frame.Column);
        if (frame.IsMap)
        {
            List<KeyValuePair<string, RiffleValue>> entries = new(frame.Entries.Count);
            foreach (KeyValuePair<string, RiffleValue?> entry in frame.Entries)
            {
                entries.Add(new KeyValuePair<string, RiffleValue>(entry.Key, entry.Value!));
            }
            return new RiffleMap(entries, location, frame.Path);
        }
        List<RiffleValue> items = new(frame.Items.Count);
        foreach (RiffleValue? item in frame.Items)
        {
            items.Add(item!);
        }
        return new RiffleArray(items, location, frame.Path);
    }

    private void Fail(ParseErrorCategory category, int lineIndex, int at, string detail)
    {
        string line = lineIndex >= 0 && lineIndex < _lines.Count ? _lines[lineIndex] : string.Empty;
        int column = RiffleDecoder.CodePointCount(line, 0, Math.Min(at, line.Length)) + 1;
        throw new RiffleParseException(category, lineIndex + 1, column, detail);
    }

    private void SkipBlockComment(int openerIndex)
    {
        int depth = 1;
        while (_index < _lines.Count)
        {
            string line = _lines[_index];
            _index++;
            int start = 0;
            int end = line.Length;
            while (start < end && IsHws(line[start]))
            {
                start++;
            }
            while (end > start && IsHws(line[end - 1]))
            {
                end--;
            }
            if (start + 1 < line.Length && line[start] == '/' && line[start + 1] == '#')
            {
                depth++;
            }
            else if (end - start == 2 && line[start] == '#' && line[start + 1] == '/')
            {
                depth--;
                if (depth == 0)
                {
                    return;
                }
            }
        }
        string opener = _lines[openerIndex];
        int column = 0;
        while (column < opener.Length && IsHws(opener[column]))
        {
            column++;
        }
        Fail(ParseErrorCategory.UNCLOSED_COMMENT, openerIndex, column, "the stream ended inside a block comment");
    }

    private void Separator(int lineIndex, int start)
    {
        if (_stack.Count > 1)
        {
            Fail(ParseErrorCategory.UNEXPECTED_SEPARATOR, lineIndex, start, "a document separator cannot appear inside a collection");
        }
        Frame root = _stack[0];
        if (_explicitStarted || root.Entries.Count > 0)
        {
            _documents.Add((RiffleMap)FinishFrame(root));
        }
        _explicitStarted = true;
        _stack = [NewFrame(true, lineIndex + 1, 1, RifflePath.Root, 0, -1)];
    }

    private void Closer(int lineIndex, string line, int start, int end)
    {
        if (_stack.Count == 1)
        {
            Fail(ParseErrorCategory.UNEXPECTED_CLOSER, lineIndex, start, "a closing delimiter has no open collection");
        }
        Frame top = _stack[^1];
        char wanted = top.IsMap ? '}' : ']';
        if (line[start] != wanted)
        {
            Fail(ParseErrorCategory.MISMATCHED_CLOSER, lineIndex, start, "the closing delimiter does not match the open collection");
        }
        if (end - start > 1)
        {
            Fail(ParseErrorCategory.TRAILING_TOKENS, lineIndex, SkipHws(line, start + 1, end), "text follows a closing delimiter");
        }
        _stack.RemoveAt(_stack.Count - 1);
        Frame parent = _stack[^1];
        RiffleValue value = FinishFrame(top);
        if (parent.IsMap)
        {
            KeyValuePair<string, RiffleValue?> entry = parent.Entries[top.Slot];
            parent.Entries[top.Slot] = new KeyValuePair<string, RiffleValue?>(entry.Key, value);
        }
        else
        {
            parent.Items[top.Slot] = value;
        }
    }

    private void Entry(Frame frame, int lineIndex, string line, int start, int end)
    {
        int intro = start;
        while (intro < end && !IsIntroducer(line[intro]))
        {
            intro++;
        }
        if (intro == end)
        {
            Fail(ParseErrorCategory.MISSING_ENTRY_DELIMITER, lineIndex, start, "the entry has no value introducer");
        }
        int keyEnd = intro;
        while (keyEnd > start && IsHws(line[keyEnd - 1]))
        {
            keyEnd--;
        }
        string key = line[start..keyEnd];
        if (!RifflePath.IsValidKey(key))
        {
            Fail(ParseErrorCategory.INVALID_KEY, lineIndex, start, "the key is empty or holds a character outside the key alphabet");
        }
        if (frame.Keys.Contains(key))
        {
            Fail(ParseErrorCategory.DUPLICATE_KEY, lineIndex, start, $"duplicate key {key}");
        }
        if (keyEnd == intro)
        {
            Fail(ParseErrorCategory.MISSING_ENTRY_DELIMITER, lineIndex, intro, $"a space or tab must separate key {key} from its value");
        }
        AddValue(frame, key, lineIndex, line, intro, end);
    }

    private void AddValue(Frame frame, string? key, int lineIndex, string line, int pos, int end)
    {
        RifflePath path = key is null ? frame.Path.Index(frame.Items.Count) : frame.Path.Child(key);
        int lineNo = lineIndex + 1;
        int Column(int at) => RiffleDecoder.CodePointCount(line, 0, at) + 1;
        char c = line[pos];
        switch (c)
        {
            case '=':
                if (pos + 1 == end)
                {
                    Add(frame, key, new RiffleString(string.Empty, new SourceLocation(lineNo, Column(pos + 1)), path));
                    return;
                }
                if (!IsHws(line[pos + 1]))
                {
                    Fail(ParseErrorCategory.INVALID_VALUE, lineIndex, pos + 1, "'=' must be followed by a space or tab");
                }
                int textStart = SkipHws(line, pos + 1, end);
                for (int i = textStart; i < end; i++)
                {
                    if (IsControl(line[i]))
                    {
                        Fail(ParseErrorCategory.INVALID_CHARACTER, lineIndex, i, "literal text cannot hold a control character");
                    }
                }
                Add(frame, key, new RiffleString(line[textStart..end], new SourceLocation(lineNo, Column(textStart)), path));
                return;
            case '"':
                string text = Escaped(lineIndex, line, pos, end);
                Add(frame, key, new RiffleString(text, new SourceLocation(lineNo, Column(pos)), path));
                return;
            case '~':
                if (pos + 1 < end)
                {
                    Fail(ParseErrorCategory.TRAILING_TOKENS, lineIndex, SkipHws(line, pos + 1, end), "text follows an explicit null");
                }
                Add(frame, key, new RiffleNull(new SourceLocation(lineNo, Column(pos)), path));
                return;
            case '{':
            case '[':
                if (pos + 1 < end)
                {
                    Fail(ParseErrorCategory.TRAILING_TOKENS, lineIndex, SkipHws(line, pos + 1, end), "text follows a collection opener");
                }
                int depth = frame.Depth + 1;
                if (depth > _maxDepth)
                {
                    Fail(
                        ParseErrorCategory.RESOURCE_LIMIT_EXCEEDED,
                        lineIndex,
                        pos,
                        string.Create(CultureInfo.InvariantCulture, $"collections nest deeper than the limit {_maxDepth}"));
                }
                int slot;
                if (key is null)
                {
                    slot = frame.Items.Count;
                    frame.Items.Add(null);
                }
                else
                {
                    slot = frame.Entries.Count;
                    frame.Entries.Add(new KeyValuePair<string, RiffleValue?>(key, null));
                    frame.Keys.Add(key);
                }
                _stack.Add(NewFrame(c == '{', lineNo, Column(pos), path, depth, slot));
                return;
            case '<':
                string heredoc = Heredoc(lineIndex, line, pos, end);
                Add(frame, key, new RiffleString(heredoc, new SourceLocation(lineNo, Column(pos)), path));
                return;
            default:
                Fail(ParseErrorCategory.INVALID_VALUE, lineIndex, pos, "a value must start with a value introducer");
                return;
        }
    }

    private static void Add(Frame frame, string? key, RiffleValue value)
    {
        if (key is null)
        {
            frame.Items.Add(value);
        }
        else
        {
            frame.Entries.Add(new KeyValuePair<string, RiffleValue?>(key, value));
            frame.Keys.Add(key);
        }
    }

    private string Escaped(int lineIndex, string line, int pos, int end)
    {
        int close = -1;
        for (int i = pos + 1; i < line.Length; i++)
        {
            char c = line[i];
            if (c == '\\')
            {
                i++;
            }
            else if (c == '"')
            {
                close = i;
                break;
            }
        }
        if (close < 0)
        {
            Fail(ParseErrorCategory.UNTERMINATED_STRING, lineIndex, pos, "the escaped string has no closing quotation mark");
        }
        StringBuilder output = new();
        int j = pos + 1;
        while (j < close)
        {
            char c = line[j];
            if (c != '\\')
            {
                if (IsControl(c))
                {
                    Fail(ParseErrorCategory.INVALID_CHARACTER, lineIndex, j, "an escaped string cannot hold a literal control character");
                }
                output.Append(c);
                j++;
                continue;
            }
            char e = line[j + 1];
            switch (e)
            {
                case '"':
                    output.Append('"');
                    break;
                case '\\':
                    output.Append('\\');
                    break;
                case 'n':
                    output.Append('\n');
                    break;
                case 'r':
                    output.Append('\r');
                    break;
                case 't':
                    output.Append('\t');
                    break;
                case 'b':
                    output.Append('\b');
                    break;
                case 'f':
                    output.Append('\f');
                    break;
                case 'u':
                    int unit = Hex4(line, j + 2, close);
                    if (unit < 0 || unit == 0 || (unit >= 0xdc00 && unit <= 0xdfff))
                    {
                        Fail(ParseErrorCategory.INVALID_ESCAPE, lineIndex, j, "invalid \\u escape");
                    }
                    if (unit >= 0xd800 && unit <= 0xdbff)
                    {
                        int low = j + 7 < line.Length && line[j + 6] == '\\' && line[j + 7] == 'u'
                            ? Hex4(line, j + 8, close)
                            : -1;
                        if (low < 0xdc00 || low > 0xdfff)
                        {
                            Fail(
                                ParseErrorCategory.INVALID_ESCAPE,
                                lineIndex,
                                j,
                                "a high surrogate escape must be followed by a low surrogate escape");
                        }
                        output.Append((char)unit).Append((char)low);
                        j += 12;
                        continue;
                    }
                    output.Append((char)unit);
                    j += 6;
                    continue;
                default:
                    Fail(ParseErrorCategory.INVALID_ESCAPE, lineIndex, j, "unsupported escape");
                    break;
            }
            j += 2;
        }
        if (close + 1 < end)
        {
            Fail(ParseErrorCategory.TRAILING_TOKENS, lineIndex, SkipHws(line, close + 1, end), "text follows an escaped string");
        }
        return output.ToString();
    }

    private static int Hex4(string line, int at, int limit)
    {
        if (at + 4 > limit)
        {
            return -1;
        }
        int value = 0;
        for (int k = 0; k < 4; k++)
        {
            int h = HexValue(line[at + k]);
            if (h < 0)
            {
                return -1;
            }
            value = (value * 16) + h;
        }
        return value;
    }

    private static int HexValue(char c)
    {
        if (c >= '0' && c <= '9')
        {
            return c - '0';
        }
        if (c >= 'A' && c <= 'F')
        {
            return c - 'A' + 10;
        }
        if (c >= 'a' && c <= 'f')
        {
            return c - 'a' + 10;
        }
        return -1;
    }

    private string Heredoc(int lineIndex, string line, int pos, int end)
    {
        if (pos + 1 >= end || !IsHws(line[pos + 1]))
        {
            Fail(ParseErrorCategory.INVALID_VALUE, lineIndex, pos + 1, "'<' must be followed by a space or tab and a delimiter");
        }
        int tokenStart = SkipHws(line, pos + 1, end);
        if (tokenStart >= end || !IsDelimiterStart(line[tokenStart]))
        {
            Fail(ParseErrorCategory.INVALID_VALUE, lineIndex, tokenStart, "invalid heredoc delimiter");
        }
        int tokenEnd = tokenStart + 1;
        while (tokenEnd < end && IsDelimiterChar(line[tokenEnd]))
        {
            tokenEnd++;
        }
        if (tokenEnd < end)
        {
            if (!IsHws(line[tokenEnd]))
            {
                Fail(ParseErrorCategory.INVALID_VALUE, lineIndex, tokenEnd, "invalid heredoc delimiter");
            }
            Fail(ParseErrorCategory.TRAILING_TOKENS, lineIndex, SkipHws(line, tokenEnd, end), "text follows a heredoc delimiter");
        }
        string delimiter = line[tokenStart..tokenEnd];
        int closer = -1;
        for (int k = lineIndex + 1; k < _lines.Count; k++)
        {
            string candidate = _lines[k];
            int s = 0;
            int e = candidate.Length;
            while (s < e && IsHws(candidate[s]))
            {
                s++;
            }
            while (e > s && IsHws(candidate[e - 1]))
            {
                e--;
            }
            if (e - s == delimiter.Length &&
                candidate.AsSpan(s, delimiter.Length).SequenceEqual(delimiter.AsSpan()))
            {
                closer = k;
                break;
            }
        }
        if (closer < 0)
        {
            Fail(ParseErrorCategory.UNTERMINATED_STRING, lineIndex, pos, "the heredoc has no closing delimiter line");
        }
        string closerLine = _lines[closer];
        int p = 0;
        while (p < closerLine.Length && IsHws(closerLine[p]))
        {
            p++;
        }
        string prefix = closerLine[..p];
        List<string> content = [];
        for (int k = lineIndex + 1; k < closer; k++)
        {
            string text = _lines[k];
            bool blank = true;
            for (int i = 0; i < text.Length; i++)
            {
                char ch = text[i];
                if (ch != '\t' && IsControl(ch))
                {
                    Fail(
                        ParseErrorCategory.INVALID_CHARACTER,
                        k,
                        i,
                        "heredoc content cannot hold a control character other than tab");
                }
                if (!IsHws(ch))
                {
                    blank = false;
                }
            }
            if (text.Length == 0 || (blank && text.Length < prefix.Length))
            {
                content.Add(string.Empty);
            }
            else if (text.StartsWith(prefix, StringComparison.Ordinal))
            {
                content.Add(text[prefix.Length..]);
            }
            else
            {
                Fail(
                    ParseErrorCategory.INVALID_INDENTATION,
                    k,
                    0,
                    "the content line does not begin with the closer's indentation");
            }
        }
        _index = closer + 1;
        return string.Join('\n', content);
    }

    private static int SkipHws(string line, int from, int end)
    {
        int i = from;
        while (i < end && IsHws(line[i]))
        {
            i++;
        }
        return i;
    }

    private static bool IsHws(char c) => c == ' ' || c == '\t';

    private static bool IsControl(char c) => c < 0x20 || c == 0x7f;

    private static bool IsIntroducer(char c) =>
        c is '=' or '"' or '~' or '{' or '[' or '<';

    private static bool IsDelimiterStart(char c) =>
        (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';

    private static bool IsDelimiterChar(char c) =>
        IsDelimiterStart(c) || (c >= '0' && c <= '9');
}
