using System.Globalization;
using System.Text;

namespace Riffle;

/// <summary>The canonical serializer of LANGUAGE_SPEC.md §11, written without recursion (§12).</summary>
internal static class RiffleWriter
{
    private readonly struct WriteTask
    {
        internal WriteTask(RiffleValue value, string? key, int level)
        {
            Value = value;
            Key = key;
            Level = level;
            Close = '\0';
        }

        internal WriteTask(char close, int level)
        {
            Value = null;
            Key = null;
            Level = level;
            Close = close;
        }

        internal RiffleValue? Value { get; }

        internal string? Key { get; }

        internal int Level { get; }

        internal char Close { get; }

        internal bool IsClose => Close != '\0';
    }

    internal static string WriteAll(IReadOnlyList<RiffleValue> documents, RiffleOptions? options)
    {
        ArgumentNullException.ThrowIfNull(documents);
        int maxDepth = RiffleOptions.Resolve(options);
        if (documents.Count == 0)
        {
            throw new RiffleWriteException("a stream holds at least one document");
        }
        StringBuilder output = new();
        for (int i = 0; i < documents.Count; i++)
        {
            if (documents.Count > 1)
            {
                output.Append("---\n");
            }
            WriteDocument(documents[i], maxDepth, output);
        }
        return output.ToString();
    }

    private static void WriteDocument(RiffleValue root, int maxDepth, StringBuilder output)
    {
        if (root is null)
        {
            throw new RiffleWriteException("a value is not a Riffle value");
        }
        if (root is not RiffleMap rootMap)
        {
            throw new RiffleWriteException("the root of a document must be a map");
        }
        List<WriteTask> tasks = [];
        PushChildren(rootMap, 0, tasks);
        while (tasks.Count > 0)
        {
            WriteTask task = tasks[^1];
            tasks.RemoveAt(tasks.Count - 1);
            if (task.IsClose)
            {
                output.Append(Indent(task.Level)).Append(task.Close).Append('\n');
                continue;
            }
            RiffleValue value = task.Value!;
            string head = Indent(task.Level);
            if (task.Key is not null)
            {
                if (!RifflePath.IsValidKey(task.Key))
                {
                    throw new RiffleWriteException("a key is outside the key alphabet of LANGUAGE_SPEC.md §6.2");
                }
                head += task.Key + " ";
            }
            if (value is RiffleNull)
            {
                output.Append(head).Append("~\n");
            }
            else if (value is RiffleString text)
            {
                RenderString(head, text.Value, task.Level, task.Key is not null, output);
            }
            else if (value is RiffleMap or RiffleArray)
            {
                if (task.Level + 1 > maxDepth)
                {
                    throw new RiffleWriteException(
                        string.Create(CultureInfo.InvariantCulture, $"the tree nests deeper than the limit {maxDepth}"));
                }
                bool isMap = value is RiffleMap;
                output.Append(head).Append(isMap ? '{' : '[').Append('\n');
                tasks.Add(new WriteTask(isMap ? '}' : ']', task.Level));
                PushChildren(value, task.Level + 1, tasks);
            }
            else
            {
                throw new RiffleWriteException("a value is not a Riffle value");
            }
        }
    }

    private static void PushChildren(RiffleValue value, int level, List<WriteTask> tasks)
    {
        if (value is RiffleMap map)
        {
            for (int i = map.Count - 1; i >= 0; i--)
            {
                KeyValuePair<string, RiffleValue> entry = map.EntryAt(i);
                tasks.Add(new WriteTask(entry.Value, entry.Key, level));
            }
        }
        else if (value is RiffleArray array)
        {
            for (int i = array.Count - 1; i >= 0; i--)
            {
                tasks.Add(new WriteTask(array[i], null, level));
            }
        }
    }

    private static void RenderString(string head, string text, int level, bool named, StringBuilder output)
    {
        if (!RiffleString.IsRepresentable(text))
        {
            throw new RiffleWriteException("a string or key holds an unrepresentable character");
        }
        if (text.Length == 0)
        {
            output.Append(named ? head[..^1] + " =" : head + "=").Append('\n');
            return;
        }
        if (CanBeHeredoc(text))
        {
            string[] lines = text.Split('\n');
            string delimiter = ChooseDelimiter(lines);
            string pad = Indent(level + 1);
            output.Append(head).Append("< ").Append(delimiter).Append('\n');
            foreach (string line in lines)
            {
                if (line.Length > 0)
                {
                    output.Append(pad).Append(line);
                }
                output.Append('\n');
            }
            output.Append(pad).Append(delimiter).Append('\n');
            return;
        }
        if (!CanBeSingleLine(text))
        {
            throw new RiffleWriteException("a string holds a character that cannot be represented in Riffle 0.1.0");
        }
        if (NeedsQuotes(text))
        {
            output.Append(head).Append("= \"").Append(text).Append("\"\n");
            return;
        }
        output.Append(head).Append("= ").Append(text).Append('\n');
    }

    private static bool CanBeSingleLine(string text)
    {
        foreach (char c in text)
        {
            if (c == '\t')
            {
                continue;
            }
            if (c < 0x20 || c == 0x7f || c == '\uFEFF')
            {
                return false;
            }
        }
        return true;
    }

    private static bool NeedsQuotes(string text)
    {
        if (IsHws(text[0]) || IsHws(text[^1]))
        {
            return true;
        }
        return text.Length >= 2 && text[0] == '"' && text[^1] == '"';
    }

    private static bool CanBeHeredoc(string text)
    {
        if (!text.Contains('\n', StringComparison.Ordinal))
        {
            return false;
        }
        foreach (char c in text)
        {
            if (c == '\t' || c == '\n')
            {
                continue;
            }
            if (c < 0x20 || c == 0x7f || c == '\uFEFF')
            {
                return false;
            }
        }
        return true;
    }

    private static string ChooseDelimiter(string[] lines)
    {
        HashSet<int> used = [];
        foreach (string line in lines)
        {
            int s = 0;
            int e = line.Length;
            while (s < e && IsHws(line[s]))
            {
                s++;
            }
            while (e > s && IsHws(line[e - 1]))
            {
                e--;
            }
            if (e - s < 3 || !line.AsSpan(s, 3).SequenceEqual("EOF".AsSpan()))
            {
                continue;
            }
            string digits = line[(s + 3)..e];
            if (digits.Length == 0)
            {
                used.Add(0);
                continue;
            }
            if (digits[0] == '0' || digits.Length > 10)
            {
                continue;
            }
            long n = 0;
            bool ok = true;
            foreach (char d in digits)
            {
                int digit = d - '0';
                if (digit < 0 || digit > 9)
                {
                    ok = false;
                    break;
                }
                n = (n * 10) + digit;
            }
            if (ok && n <= lines.Length)
            {
                used.Add((int)n);
            }
        }
        int candidate = 0;
        while (used.Contains(candidate))
        {
            candidate++;
        }
        return candidate == 0 ? "EOF" : string.Create(CultureInfo.InvariantCulture, $"EOF{candidate}");
    }

    private static bool IsHws(char c) => c == ' ' || c == '\t';

    private static string Indent(int level) => new(' ', level * 4);
}
