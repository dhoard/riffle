package io.github.dhoard.riffle;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.List;

/**
 * Line-oriented parser for Riffle 0.1.0: one entry or element per line, collections on their
 * own lines, and every scalar a string. Package-private by design.
 *
 * <p>Lines are scanned in one pass with three modes (LANGUAGE_SPEC.md §9.1). In normal mode a line
 * is blank, a comment, an entry, an element, or a closer. In block-comment mode only comment
 * delimiters mean anything, and in raw-block mode only the closing {@code """} does. A {@code #}
 * after a value is part of that value, so no key, value, opener, or closer can contain a comment
 * (§8).</p>
 *
 * <p>Before any line is read, the whole document is checked once for the document-level faults of
 * §4 item 10 (§9.2). The line scanner therefore never meets malformed UTF-8, a lone carriage
 * return, or a misplaced byte-order mark.</p>
 */
final class RiffleParser {
    private final String source;
    private final RiffleOptions options;
    private final List<String> lines = new ArrayList<>();
    private int next;

    RiffleParser(String text, String source) {
        this(text, source, RiffleOptions.DEFAULT);
    }

    RiffleParser(String text, String source, RiffleOptions options) {
        this.source = source;
        this.options = options;
        String body = !text.isEmpty() && text.charAt(0) == Syntax.BYTE_ORDER_MARK ? text.substring(1) : text;
        splitLines(body);
    }

    RiffleObject parse() {
        checkDocument();
        next = 0;
        Deque<Frame> stack = new ArrayDeque<>();
        stack.push(Frame.root(at(0, 0)));
        while (!stack.isEmpty()) {
            Frame frame = stack.peek();
            int index = nextContentLine();
            if (index < 0) {
                if (frame.root) {
                    return (RiffleObject) frame.value();
                }
                throw new RiffleParseException(
                        RiffleError.UNCLOSED_COLLECTION, "unclosed collection; a closer is expected", frame.opener);
            }
            String raw = lines.get(index);
            int start = Syntax.firstNonWhitespace(raw, 0);
            char first = raw.charAt(start);
            char closer = frame.map ? '}' : ']';
            // The closer's kind is judged before any text after it (LANGUAGE_SPEC.md §9.2, §10).
            if (frame.root && (first == '}' || first == ']')) {
                throw error(RiffleError.UNEXPECTED_CLOSER, "unexpected '" + first + "'", index, start);
            }
            if (first == closer) {
                onlyWhitespace(raw, start + 1, index);
                stack.pop();
                attach(stack.peek(), frame.value());
                continue;
            }
            if (first == (frame.map ? ']' : '}')) {
                throw error(
                        RiffleError.MISMATCHED_CLOSER,
                        frame.map ? "expected '}' but found ']'" : "expected ']' but found '}'",
                        index,
                        start);
            }
            if (frame.map) {
                EntryDelimiter entry = readKey(raw, start, index, frame);
                RifflePath memberPath = frame.path.key(frame.key);
                if (entry.delimiter() == ':') {
                    int position = entry.position();
                    int valueStart = Syntax.firstNonWhitespace(raw, position);
                    if (valueStart >= raw.length()) {
                        attach(frame, new RiffleString("", memberPath, at(index, position)));
                    } else {
                        char valueFirst = raw.charAt(valueStart);
                        if (valueFirst == '{' || valueFirst == '[') {
                            throw error(
                                    RiffleError.INVALID_VALUE,
                                    "a map or array declaration omits the colon; a literal string starting with a brace"
                                            + " or bracket must be quoted",
                                    index,
                                    valueStart);
                        }
                        readValue(raw, valueStart, index, memberPath, frame, stack);
                    }
                } else {
                    readValue(raw, entry.position(), index, memberPath, frame, stack);
                }
            } else {
                RifflePath elementPath = frame.path.index(frame.values.size());
                readValue(raw, start, index, elementPath, frame, stack);
            }
        }
        throw new IllegalStateException("the parser's root frame was lost");
    }

    /** One entry delimiter and the start of the fragment it introduces. */
    private record EntryDelimiter(char delimiter, int position) {}

    private static boolean isEntryDelimiter(char c) {
        return c == ':' || c == '{' || c == '[';
    }

    /** Returns the index of the first entry delimiter in {@code line} from {@code from}, or -1. */
    private static int firstEntryDelimiter(String line, int from) {
        for (int i = from; i < line.length(); i++) {
            if (isEntryDelimiter(line.charAt(i))) {
                return i;
            }
        }
        return -1;
    }

    /** Reads the key of one map entry and records where it was written. */
    private EntryDelimiter readKey(String raw, int start, int lineIndex, Frame frame) {
        int pos = start;
        String key;
        char delimiter;
        int fragmentStart;
        if (raw.charAt(start) == '"') {
            Quoted quoted = quotedKey(raw, pos, lineIndex);
            key = quoted.text;
            pos = Syntax.firstNonWhitespace(raw, quoted.end);
            if (pos >= raw.length() || !isEntryDelimiter(raw.charAt(pos))) {
                throw error(
                        RiffleError.MISSING_ENTRY_DELIMITER,
                        "expected ':', '{', or '[' after the key",
                        lineIndex,
                        Math.min(pos, raw.length()));
            }
            delimiter = raw.charAt(pos);
            fragmentStart = delimiter == ':' ? pos + 1 : pos;
        } else {
            int delimiterIndex = firstEntryDelimiter(raw, pos);
            if (delimiterIndex < 0) {
                throw error(
                        RiffleError.MISSING_ENTRY_DELIMITER,
                        "expected ':', '{', or '[' after the key",
                        lineIndex,
                        start);
            }
            key = Syntax.trim(raw.substring(pos, delimiterIndex));
            delimiter = raw.charAt(delimiterIndex);
            fragmentStart = delimiter == ':' ? delimiterIndex + 1 : delimiterIndex;
        }
        // There is one key alphabet, however a key is spelled (LANGUAGE_SPEC.md §6.2), so a quoted
        // key is validated after its escapes are decoded. The check follows the delimiter check so
        // that a misdelimited key keeps the error its surrounding syntax shows, such as
        // `""" : value` being MISSING_ENTRY_DELIMITER.
        if (!Syntax.isValidKey(key)) {
            throw error(
                    RiffleError.INVALID_KEY,
                    "invalid key; a key matches [A-Za-z0-9_][A-Za-z0-9_.-]*",
                    lineIndex,
                    start);
        }
        if (frame.entries.containsKey(key)) {
            throw error(RiffleError.DUPLICATE_KEY, "duplicate key", lineIndex, start);
        }
        frame.key = key;
        frame.keyLocations.put(key, at(lineIndex, start));
        return new EntryDelimiter(delimiter, fragmentStart);
    }

    /** Reads one value, either attaching it to {@code frame} or pushing a child collection frame. */
    private void readValue(String line, int from, int lineIndex, RifflePath path, Frame frame, Deque<Frame> stack) {
        char first = line.charAt(from);
        RiffleLocation location = at(lineIndex, from);
        switch (first) {
            case '"' -> {
                if (line.substring(from, Syntax.trimEnd(line, from)).equals(Syntax.RAW_BLOCK_DELIMITER)) {
                    attach(frame, rawBlock(lineIndex, from, path, location));
                    return;
                }
                Quoted quoted = quotedValue(line, from, lineIndex);
                onlyWhitespace(line, quoted.end, lineIndex);
                attach(frame, new RiffleString(quoted.text, path, location));
            }
            case '@' ->
                throw error(RiffleError.INVALID_VALUE, "a value starting with '@' must be quoted", lineIndex, from);
            case '{' -> {
                if (from + 1 < line.length() && line.charAt(from + 1) == '}') {
                    afterEmptyCollection(line, from + 2, lineIndex, "{}", "map");
                    attach(frame, new RiffleObject(new LinkedHashMap<>(), null, path, location));
                    return;
                }
                openerLast(line, from + 1, lineIndex, '{', '}', "a map", "entries");
                checkDepth(frame.depth + 1, location);
                stack.push(Frame.child(true, location, path, frame.depth + 1));
            }
            case '[' -> {
                if (from + 1 < line.length() && line.charAt(from + 1) == ']') {
                    afterEmptyCollection(line, from + 2, lineIndex, "[]", "array");
                    attach(frame, new RiffleArray(new ArrayList<>(), path, location));
                    return;
                }
                openerLast(line, from + 1, lineIndex, '[', ']', "an array", "elements");
                checkDepth(frame.depth + 1, location);
                stack.push(Frame.child(false, location, path, frame.depth + 1));
            }
            case '}', ']' ->
                throw error(
                        RiffleError.INVALID_VALUE,
                        "a bare value cannot start with '" + first + "'; quote it",
                        lineIndex,
                        from);
            default -> attach(frame, bareString(line, from, lineIndex, path, location));
        }
    }

    private static void attach(Frame parent, RiffleValue value) {
        if (parent == null) {
            return;
        }
        if (parent.map) {
            parent.entries.put(parent.key, value);
        } else {
            parent.values.add(value);
        }
    }

    /** One open collection. The stack of these replaces recursion over document depth. */
    private static final class Frame {
        private final boolean map;
        private final boolean root;
        private final RiffleLocation opener;
        private final RifflePath path;
        private final int depth;
        private final LinkedHashMap<String, RiffleValue> entries = new LinkedHashMap<>();
        private final LinkedHashMap<String, RiffleLocation> keyLocations = new LinkedHashMap<>();
        private final List<RiffleValue> values = new ArrayList<>();
        private String key;

        private Frame(boolean map, boolean root, RiffleLocation opener, RifflePath path, int depth) {
            this.map = map;
            this.root = root;
            this.opener = opener;
            this.path = path;
            this.depth = depth;
        }

        private static Frame root(RiffleLocation opener) {
            return new Frame(true, true, opener, RifflePath.root(), 0);
        }

        private static Frame child(boolean map, RiffleLocation opener, RifflePath path, int depth) {
            return new Frame(map, false, opener, path, depth);
        }

        private RiffleValue value() {
            return map ? new RiffleObject(entries, keyLocations, path, opener) : new RiffleArray(values, path, opener);
        }
    }

    // ---------------------------------------------------------------- lexical

    /**
     * Rejects a document that breaks a document-level rule (LANGUAGE_SPEC.md §4 item 10) before any
     * line is read (§9.2). The rules are checked in three passes over the whole document, and each
     * pass reports its first fault: malformed UTF-8 (marked by {@link Riffle} as an unpaired
     * surrogate) or an unpaired surrogate, then a carriage return without its line feed, then a
     * byte-order mark after the start of the document. Line splitting has already removed the
     * carriage return of every CRLF, so any carriage return left in a line is a lone one.
     */
    private void checkDocument() {
        for (int index = 0; index < lines.size(); index++) {
            String line = lines.get(index);
            for (int i = 0; i < line.length(); i++) {
                char c = line.charAt(i);
                if (!Character.isSurrogate(c)) {
                    continue;
                }
                if (i + 1 >= line.length() || !Character.isSurrogatePair(c, line.charAt(i + 1))) {
                    throw error(
                            RiffleError.INVALID_UTF8,
                            source == null ? "unpaired surrogate" : "malformed UTF-8",
                            index,
                            i);
                }
                i++;
            }
        }
        rejectFirst('\r', RiffleError.INVALID_LINE_ENDING, "a carriage return must be followed by a line feed");
        rejectFirst(
                Syntax.BYTE_ORDER_MARK,
                RiffleError.INVALID_CHARACTER,
                "byte-order mark outside the start of the document");
    }

    /** Reports the first occurrence of {@code c} in the document, if there is one. */
    private void rejectFirst(char c, RiffleError category, String reason) {
        for (int index = 0; index < lines.size(); index++) {
            int i = lines.get(index).indexOf(c);
            if (i >= 0) {
                throw error(category, reason, index, i);
            }
        }
    }

    private void splitLines(String text) {
        int start = 0;
        for (int i = 0; i < text.length(); i++) {
            if (text.charAt(i) == '\n') {
                int end = i > start && text.charAt(i - 1) == '\r' ? i - 1 : i;
                lines.add(text.substring(start, end));
                start = i + 1;
            }
        }
        lines.add(text.substring(start));
    }

    /**
     * Advances to the next line that holds an entry, element, or closer, and returns its index, or
     * {@code -1} at the end of the document. Blank lines, line comments, and block comments are
     * consumed here.
     */
    private int nextContentLine() {
        while (next < lines.size()) {
            int index = next++;
            String raw = lines.get(index);
            int start = Syntax.firstNonWhitespace(raw, 0);
            if (start >= raw.length()) {
                continue;
            }
            if (raw.charAt(start) != '#' && !isBlockCommentOpener(raw, start)) {
                return index;
            }
            if (isBlockCommentOpener(raw, start)) {
                skipBlockComment(index, start);
            }
        }
        return -1;
    }

    /**
     * Consumes a block comment whose opener has just been read. Every line is ignored except the
     * delimiters that track nesting (LANGUAGE_SPEC.md §8.2).
     */
    private void skipBlockComment(int openerLine, int openerColumn) {
        int depth = 1;
        while (next < lines.size()) {
            String raw = lines.get(next++);
            int start = Syntax.firstNonWhitespace(raw, 0);
            if (isBlockCommentOpener(raw, start)) {
                depth++;
            } else if (isBlockCommentCloser(raw, start) && --depth == 0) {
                return;
            }
        }
        throw error(
                RiffleError.UNCLOSED_COMMENT,
                "unclosed block comment; a line containing only '#/' is expected",
                openerLine,
                openerColumn);
    }

    /** Returns whether a line opens a block comment: {@code /#} followed by anything. */
    private static boolean isBlockCommentOpener(String line, int start) {
        return start + 1 < line.length() && line.charAt(start) == '/' && line.charAt(start + 1) == '#';
    }

    /** Returns whether a line closes a block comment: {@code #/} and nothing after it but whitespace. */
    private static boolean isBlockCommentCloser(String line, int start) {
        return start + 1 < line.length()
                && line.charAt(start) == '#'
                && line.charAt(start + 1) == '/'
                && Syntax.firstNonWhitespace(line, start + 2) >= line.length();
    }

    /** Requires that an opener is the last syntactic token on its line. */
    private void openerLast(
            String line, int from, int lineIndex, char open, char close, String collection, String contents) {
        int i = Syntax.firstNonWhitespace(line, from);
        if (i >= line.length()) {
            return;
        }
        if (line.charAt(i) == close && Syntax.firstNonWhitespace(line, i + 1) >= line.length()) {
            throw error(
                    RiffleError.UNSUPPORTED_INLINE_COLLECTION,
                    "an empty collection is written '" + open + close + "' with no spaces, or '" + open + "' and '"
                            + close + "' on separate lines",
                    lineIndex,
                    i);
        }
        throw error(
                RiffleError.UNSUPPORTED_INLINE_COLLECTION,
                "a value starting with '" + open + "' must be quoted; to write " + collection + ", put '" + open
                        + "' at the end of the line, the " + contents + " on the following lines, and '" + close
                        + "' on its own line",
                lineIndex,
                i);
    }

    /** Requires that an empty collection is the whole value; other text means an unquoted value. */
    private void afterEmptyCollection(String line, int from, int lineIndex, String empty, String kind) {
        int i = Syntax.firstNonWhitespace(line, from);
        if (i < line.length()) {
            throw error(
                    RiffleError.TRAILING_TOKENS,
                    "a value starting with '" + empty.charAt(0) + "' must be quoted; an empty " + kind + " is written '"
                            + empty + "' alone after the key",
                    lineIndex,
                    i);
        }
    }

    /** Requires that only whitespace follows {@code from} on its line. */
    private void onlyWhitespace(String line, int from, int lineIndex) {
        int i = Syntax.firstNonWhitespace(line, from);
        if (i < line.length()) {
            throw error(RiffleError.TRAILING_TOKENS, "unexpected text after the value", lineIndex, i);
        }
    }

    /**
     * Reads a raw block whose opener has just been read (LANGUAGE_SPEC.md §5.3). The closer is found
     * first, because its indentation decides how every content line is read.
     */
    private RiffleString rawBlock(int openerLine, int openerColumn, RifflePath path, RiffleLocation location) {
        int closer = next;
        while (closer < lines.size() && !Syntax.isRawBlockDelimiter(lines.get(closer))) {
            closer++;
        }
        if (closer >= lines.size()) {
            throw error(
                    RiffleError.UNTERMINATED_STRING,
                    "unterminated multiline string; a line containing only '"
                            + Syntax.RAW_BLOCK_DELIMITER
                            + "' is expected",
                    openerLine,
                    openerColumn);
        }
        String closerLine = lines.get(closer);
        String indent = closerLine.substring(0, Syntax.firstNonWhitespace(closerLine, 0));
        StringBuilder text = new StringBuilder();
        for (int index = next; index < closer; index++) {
            if (index > next) {
                text.append('\n');
            }
            text.append(rawContent(lines.get(index), indent, index));
        }
        next = closer + 1;
        return new RiffleString(text.toString(), path, location);
    }

    /** Validates one raw-block content line and removes the closer's indentation from it. */
    private String rawContent(String line, String indent, int lineIndex) {
        for (int i = 0; i < line.length(); i++) {
            char c = line.charAt(i);
            if (c != '\t' && Syntax.isControl(c)) {
                throw error(RiffleError.INVALID_CHARACTER, "control character in a multiline string", lineIndex, i);
            }
        }
        if (line.startsWith(indent)) {
            return line.substring(indent.length());
        }
        if (line.length() < indent.length() && Syntax.firstNonWhitespace(line, 0) >= line.length()) {
            return "";
        }
        int column = 0;
        while (column < line.length() && line.charAt(column) == indent.charAt(column)) {
            column++;
        }
        throw error(
                RiffleError.INVALID_INDENTATION,
                "a line of a multiline string must start with the indentation of the closing '"
                        + Syntax.RAW_BLOCK_DELIMITER
                        + "'",
                lineIndex,
                column);
    }

    private RiffleString bareString(String line, int from, int lineIndex, RifflePath path, RiffleLocation location) {
        int end = Syntax.trimEnd(line, from);
        String text = line.substring(from, end);
        for (int i = 0; i < text.length(); i++) {
            if (Syntax.isControl(text.charAt(i))) {
                throw error(
                        RiffleError.INVALID_CHARACTER,
                        "control character in a bare string; quote and escape it",
                        lineIndex,
                        from + i);
            }
        }
        return new RiffleString(text, path, location);
    }

    // ---------------------------------------------------------------- quoted strings

    private record Quoted(String text, int end) {}

    /**
     * Parses a quoted key. A key ends at {@code :}, so the first unescaped quote closes it;
     * values use {@link #quotedValue}, whose delimiter is EOL-relative. Escape sequences never
     * contain a literal quote outside of {@code \"}, so skipping one character after a backslash
     * is sufficient to find the key's delimiter. Any malformed escape is then reported by
     * {@link #decodeBody} at its original position. The scan covers the line's content, so trailing
     * whitespace never decides the outcome (LANGUAGE_SPEC.md §4 item 3, §9.2.1).
     */
    private Quoted quotedKey(String line, int start, int lineIndex) {
        int end = Syntax.trimEnd(line, start);
        int i = start + 1;
        while (i < end) {
            char c = line.charAt(i);
            if (c == '"') {
                return new Quoted(decodeBody(line, start + 1, i, lineIndex), i + 1);
            }
            if (c == '\\') {
                if (i + 1 >= end) {
                    throw error(RiffleError.INVALID_ESCAPE, "unterminated escape", lineIndex, i);
                }
                i++;
            }
            i++;
        }
        throw error(RiffleError.UNTERMINATED_STRING, "unterminated quoted string", lineIndex, start);
    }

    /**
     * Parses an EOL-delimited quoted value. The closing delimiter is the last quote on the line, so
     * interior quotes are literal data (LANGUAGE_SPEC.md §5.2). Nothing may follow the closing
     * quote but whitespace, because a comment occupies a whole line (§8.1).
     */
    private Quoted quotedValue(String line, int start, int lineIndex) {
        int closing = lastQuote(line, start + 1, line.length());
        if (closing < 0) {
            throw error(RiffleError.UNTERMINATED_STRING, "unterminated quoted string", lineIndex, start);
        }
        return new Quoted(decodeBody(line, start + 1, closing, lineIndex), closing + 1);
    }

    /** Returns the last quote in {@code [from, to)}, or {@code -1}. */
    private static int lastQuote(String line, int from, int to) {
        int index = line.lastIndexOf('"', to - 1);
        return index >= from ? index : -1;
    }

    /** Decodes the shared escape vocabulary in {@code [from, to)}; quotes in the span are literal. */
    private String decodeBody(String line, int from, int to, int lineIndex) {
        StringBuilder out = new StringBuilder();
        int i = from;
        while (i < to) {
            char c = line.charAt(i);
            if (c == '\\') {
                if (i + 1 >= to) {
                    throw error(RiffleError.INVALID_ESCAPE, "unterminated escape", lineIndex, i);
                }
                char escape = line.charAt(i + 1);
                switch (escape) {
                    case '"' -> out.append('"');
                    case '\\' -> out.append('\\');
                    case 'n' -> out.append('\n');
                    case 'r' -> out.append('\r');
                    case 't' -> out.append('\t');
                    case 'b' -> out.append('\b');
                    case 'f' -> out.append('\f');
                    case 'u' -> {
                        i = unicodeEscape(line, i, to, lineIndex, out);
                        continue;
                    }
                    default -> throw error(RiffleError.INVALID_ESCAPE, "unsupported escape sequence", lineIndex, i);
                }
                i += 2;
                continue;
            }
            if (Syntax.isControl(c)) {
                throw error(
                        RiffleError.INVALID_CHARACTER, "control character in a quoted string; escape it", lineIndex, i);
            }
            out.append(c);
            i++;
        }
        return out.toString();
    }

    private int unicodeEscape(String line, int backslash, int to, int lineIndex, StringBuilder out) {
        int i = backslash + 2;
        int codePoint = hex4(line, i, to, lineIndex, backslash);
        i += 4;
        if (Character.isHighSurrogate((char) codePoint)) {
            if (i + 6 <= to && line.charAt(i) == '\\' && line.charAt(i + 1) == 'u') {
                int low = hex4(line, i + 2, to, lineIndex, backslash);
                if (Character.isLowSurrogate((char) low)) {
                    out.appendCodePoint(Character.toCodePoint((char) codePoint, (char) low));
                    return i + 6;
                }
            }
            throw error(RiffleError.INVALID_ESCAPE, "isolated surrogate in a \\u escape", lineIndex, backslash);
        }
        if (Character.isLowSurrogate((char) codePoint)) {
            throw error(RiffleError.INVALID_ESCAPE, "isolated surrogate in a \\u escape", lineIndex, backslash);
        }
        if (codePoint == 0) {
            throw error(RiffleError.INVALID_ESCAPE, "U+0000 is not allowed in a string", lineIndex, backslash);
        }
        out.append((char) codePoint);
        return i;
    }

    private int hex4(String line, int from, int to, int lineIndex, int reportAt) {
        if (from + 4 > to) {
            throw error(RiffleError.INVALID_ESCAPE, "expected four hexadecimal digits", lineIndex, reportAt);
        }
        int value = 0;
        for (int k = 0; k < 4; k++) {
            int digit = hexDigit(line.charAt(from + k));
            if (digit < 0) {
                throw error(RiffleError.INVALID_ESCAPE, "expected four hexadecimal digits", lineIndex, reportAt);
            }
            value = value * 16 + digit;
        }
        return value;
    }

    /**
     * Returns the value of an ASCII hexadecimal digit, or {@code -1}. Only ASCII digits are legal:
     * {@link Character#digit(char, int)} would also accept non-ASCII numerals such as U+0660.
     */
    private static int hexDigit(char c) {
        if (c >= '0' && c <= '9') {
            return c - '0';
        }
        if (c >= 'a' && c <= 'f') {
            return c - 'a' + 10;
        }
        if (c >= 'A' && c <= 'F') {
            return c - 'A' + 10;
        }
        return -1;
    }

    // ---------------------------------------------------------------- helpers

    private void checkDepth(int depth, RiffleLocation location) {
        if (options.exceeds(depth)) {
            throw new RiffleParseException(
                    RiffleError.RESOURCE_LIMIT_EXCEEDED,
                    "maximum nesting depth of " + options.depthLimit() + " exceeded",
                    location);
        }
    }

    private RiffleLocation at(int lineIndex, int column) {
        return new RiffleLocation(source, lineIndex + 1, column + 1);
    }

    private RiffleParseException error(RiffleError category, String reason, int lineIndex, int column) {
        return new RiffleParseException(category, reason, at(lineIndex, column));
    }
}
