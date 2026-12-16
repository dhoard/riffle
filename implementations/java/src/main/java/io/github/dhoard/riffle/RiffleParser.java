package io.github.dhoard.riffle;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.LinkedHashMap;
import java.util.List;

/**
 * Line-oriented parser for Riffle: one entry or element per line, collections on their own lines,
 * and every value started by one of the six value introducers {@code = " ~ { [ <}.
 *
 * <p>Lines are scanned in one pass with three modes: normal mode, block-comment mode and heredoc
 * mode. In normal mode a line is blank, a comment, a map entry, an array element, or a closer. Map
 * entries and array elements share one value classifier that dispatches on the introducer.</p>
 *
 * <p>Before any line is read, the whole document is checked once for document-level faults. The line
 * scanner therefore never meets malformed UTF-8, a lone carriage return, or a misplaced
 * byte-order mark.</p>
 */
final class RiffleParser {
    private final String source;
    private final RiffleOptions options;
    private final List<String> lines = new ArrayList<>();
    private int next;

    RiffleParser(String text, String source, RiffleOptions options) {
        this.source = source;
        this.options = options;
        String body = !text.isEmpty() && text.charAt(0) == Syntax.BYTE_ORDER_MARK ? text.substring(1) : text;
        splitLines(body);
    }

    List<RiffleObject> parse() {
        checkDocument();
        next = 0;
        Deque<Frame> stack = new ArrayDeque<>();
        stack.push(Frame.root(at(0, 0)));
        List<RiffleObject> documents = new ArrayList<>();
        boolean explicitDocument = false;
        while (true) {
            Frame frame = stack.peek();
            int index = nextContentLine();
            if (index < 0) {
                if (frame.root) {
                    documents.add((RiffleObject) frame.value());
                    return documents;
                }
                throw new RiffleParseException(
                        RiffleError.UNCLOSED_COLLECTION, "unclosed collection; a closer is expected", frame.opener);
            }
            String raw = lines.get(index);
            int start = Syntax.firstNonWhitespace(raw, 0);
            if (Syntax.trim(raw).equals("---")) {
                if (!frame.root) {
                    throw error(
                            RiffleError.UNEXPECTED_SEPARATOR,
                            "a document separator cannot appear inside a collection",
                            index,
                            start);
                }
                if (explicitDocument || !frame.entries.isEmpty()) {
                    documents.add((RiffleObject) frame.value());
                }
                stack.clear();
                stack.push(Frame.root(at(index, 0)));
                explicitDocument = true;
                continue;
            }
            char first = raw.charAt(start);
            char closer = frame.map ? '}' : ']';
            // The closer's kind is judged before any text after it.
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
                int introducer = readKey(raw, start, index, frame);
                RifflePath memberPath = frame.path.key(frame.key);
                readValue(raw, introducer, index, memberPath, frame, stack);
            } else {
                RifflePath elementPath = frame.path.index(frame.values.size());
                readValue(raw, start, index, elementPath, frame, stack);
            }
        }
    }

    /**
     * Reads the key of one map entry and returns the index of its value introducer. The introducer
     * is the first of {@code = " ~ { [ <} on the line; it is located before the key alphabet and
     * duplicates are checked, and the required separator before it is checked after them.
     */
    private int readKey(String raw, int start, int lineIndex, Frame frame) {
        // Keys are never quoted: the line is scanned to the first value introducer and the text
        // before it, with trailing horizontal whitespace removed, is the key.
        int introducer = start;
        while (introducer < raw.length() && !Syntax.isValueIntroducer(raw.charAt(introducer))) {
            introducer++;
        }
        if (introducer >= raw.length()) {
            throw error(
                    RiffleError.MISSING_ENTRY_DELIMITER, "expected a value introducer after the key", lineIndex, start);
        }
        String rawKey = raw.substring(start, introducer);
        String key = Syntax.trim(rawKey);
        boolean separated = !rawKey.isEmpty() && Syntax.isHorizontalWhitespace(rawKey.charAt(rawKey.length() - 1));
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
        if (!separated) {
            throw error(
                    RiffleError.MISSING_ENTRY_DELIMITER,
                    "a space or tab is required between the key and its value introducer",
                    lineIndex,
                    introducer);
        }
        frame.key = key;
        frame.keyLocations.put(key, at(lineIndex, start));
        return introducer;
    }

    /** Classifies and reads the value whose introducer is at {@code at} (spec §9.2.2). */
    private void readValue(String line, int at, int lineIndex, RifflePath path, Frame frame, Deque<Frame> stack) {
        switch (line.charAt(at)) {
            case '=' -> literal(line, at, lineIndex, path, frame);
            case '"' -> {
                Quoted quoted = escapedValue(line, at, lineIndex);
                onlyWhitespace(line, quoted.end, lineIndex);
                attach(frame, new RiffleString(quoted.text, path, at(lineIndex, at)));
            }
            case '~' -> {
                onlyWhitespace(line, at + 1, lineIndex);
                attach(frame, new RiffleNull(path, at(lineIndex, at)));
            }
            case '{', '[' -> collection(line, at, lineIndex, path, frame, stack);
            case '<' -> heredocOpener(line, at, lineIndex, path, frame);
            default ->
                throw error(
                        RiffleError.INVALID_VALUE,
                        "a value starts with '=', '\"', '~', '{', '[', or '<'",
                        lineIndex,
                        at);
        }
    }

    /** Reads literal text: {@code =} alone, or {@code =}, a space or tab, and text to the end of the line. */
    private void literal(String line, int equals, int lineIndex, RifflePath path, Frame frame) {
        int length = line.length();
        int from = equals + 1;
        if (Syntax.firstNonWhitespace(line, from) >= length) {
            attach(frame, new RiffleString("", path, at(lineIndex, from)));
            return;
        }
        if (!Syntax.isHorizontalWhitespace(line.charAt(from))) {
            throw error(RiffleError.INVALID_VALUE, "literal text needs a space or tab after '='", lineIndex, from);
        }
        int valueStart = Syntax.firstNonWhitespace(line, from);
        attach(frame, literalText(line, valueStart, lineIndex, path, at(lineIndex, valueStart)));
    }

    private void collection(String line, int at, int lineIndex, RifflePath path, Frame frame, Deque<Frame> stack) {
        char open = line.charAt(at);
        RiffleLocation location = at(lineIndex, at);
        onlyWhitespace(line, at + 1, lineIndex);
        checkDepth(frame.depth + 1, location);
        stack.push(Frame.child(open == '{', location, path, frame.depth + 1));
    }

    private void heredocOpener(String line, int introducer, int lineIndex, RifflePath path, Frame frame) {
        int length = line.length();
        int from = introducer + 1;
        if (from >= length || !Syntax.isHorizontalWhitespace(line.charAt(from))) {
            throw error(
                    RiffleError.INVALID_VALUE,
                    "a heredoc needs a space or tab between '<' and its delimiter",
                    lineIndex,
                    from);
        }
        int start = Syntax.firstNonWhitespace(line, from);
        if (start >= length) {
            throw error(
                    RiffleError.INVALID_VALUE,
                    "a heredoc needs a delimiter matching [A-Za-z_][A-Za-z0-9_]*",
                    lineIndex,
                    start);
        }
        if (!Syntax.isDelimiterStart(line.charAt(start))) {
            throw error(
                    RiffleError.INVALID_VALUE, "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*", lineIndex, start);
        }
        int end = start + 1;
        while (end < length && Syntax.isDelimiterChar(line.charAt(end))) {
            end++;
        }
        if (end < length && !Syntax.isHorizontalWhitespace(line.charAt(end))) {
            throw error(
                    RiffleError.INVALID_VALUE, "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*", lineIndex, end);
        }
        String delimiter = line.substring(start, end);
        int trailing = Syntax.firstNonWhitespace(line, end);
        if (trailing < length) {
            throw error(
                    RiffleError.TRAILING_TOKENS, "unexpected text after the heredoc delimiter", lineIndex, trailing);
        }
        attach(frame, heredoc(lineIndex, introducer, delimiter, path));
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
     * Rejects a document that breaks a document-level rule before any line is read. The rules are
     * checked in three passes over the whole document, and each pass reports its first fault:
     * malformed UTF-8 (marked by {@link Riffle} as an unpaired surrogate) or an unpaired surrogate,
     * then a carriage return without its line feed, then a byte-order mark after the start of the
     * document. Line splitting has already removed the carriage return of every CRLF, so any
     * carriage return left in a line is a lone one.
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
     * delimiters that track nesting.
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

    /** Requires that only whitespace follows {@code from} on its line. */
    private void onlyWhitespace(String line, int from, int lineIndex) {
        int i = Syntax.firstNonWhitespace(line, from);
        if (i < line.length()) {
            throw error(RiffleError.TRAILING_TOKENS, "unexpected text after the value", lineIndex, i);
        }
    }

    /**
     * Reads a heredoc whose opener has just been read. The closer is found first, because its
     * indentation decides how every content line is read. Only the first line equal to the
     * delimiter after trimming ASCII horizontal whitespace closes it.
     */
    private RiffleString heredoc(int openerLine, int openerColumn, String delimiter, RifflePath path) {
        int closer = next;
        while (closer < lines.size() && !Syntax.isHeredocDelimiter(lines.get(closer), delimiter)) {
            closer++;
        }
        if (closer >= lines.size()) {
            throw error(
                    RiffleError.UNTERMINATED_STRING,
                    "unterminated heredoc; a line containing only '" + delimiter + "' is expected",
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
            text.append(rawContent(lines.get(index), indent, index, delimiter));
        }
        next = closer + 1;
        return new RiffleString(text.toString(), path, at(openerLine, openerColumn));
    }

    /** Validates one heredoc content line and removes the closer's indentation from it. */
    private String rawContent(String line, String indent, int lineIndex, String delimiter) {
        for (int i = 0; i < line.length(); i++) {
            char c = line.charAt(i);
            if (c != '\t' && Syntax.isControl(c)) {
                throw error(RiffleError.INVALID_CHARACTER, "control character in a heredoc", lineIndex, i);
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
                "a heredoc line must start with the indentation of the closing '" + delimiter + "'",
                lineIndex,
                column);
    }

    private RiffleString literalText(String line, int from, int lineIndex, RifflePath path, RiffleLocation location) {
        int end = Syntax.trimEnd(line, from);
        String text = line.substring(from, end);
        for (int i = 0; i < text.length(); i++) {
            if (Syntax.isControl(text.charAt(i))) {
                throw error(
                        RiffleError.INVALID_CHARACTER,
                        "control character in literal text; use an escaped string",
                        lineIndex,
                        from + i);
            }
        }
        return new RiffleString(text, path, location);
    }

    // ---------------------------------------------------------------- escaped strings

    private record Quoted(String text, int end) {}

    /**
     * Parses an explicit escaped string whose opening quote is at {@code start}. The closing
     * delimiter is the first unescaped quote on the line; it is located before the interior is
     * decoded, so a missing closer is reported before an invalid escape.
     */
    private Quoted escapedValue(String line, int start, int lineIndex) {
        int closing = closingQuote(line, start);
        if (closing < 0) {
            throw error(RiffleError.UNTERMINATED_STRING, "unterminated escaped string", lineIndex, start);
        }
        return new Quoted(decodeBody(line, start + 1, closing, lineIndex), closing + 1);
    }

    /**
     * Returns the first unescaped quote after {@code opening}, or {@code -1}. A backslash skips the
     * character after it without validating the escape, so runs of backslashes pair off.
     */
    private static int closingQuote(String line, int opening) {
        for (int i = opening + 1; i < line.length(); i++) {
            char c = line.charAt(i);
            if (c == '\\') {
                i++;
            } else if (c == '"') {
                return i;
            }
        }
        return -1;
    }

    /** Decodes the escape vocabulary of an escaped string in {@code [from, to)}. */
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
                        RiffleError.INVALID_CHARACTER,
                        "control character in an escaped string; escape it",
                        lineIndex,
                        i);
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
     * Returns the value of an ASCII hexadecimal digit, or {@code -1}. Only ASCII digits are legal.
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
