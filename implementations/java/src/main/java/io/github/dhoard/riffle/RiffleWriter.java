package io.github.dhoard.riffle;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Writes the canonical document form of LANGUAGE_SPEC.md §11.2, in which every key is bare. */
final class RiffleWriter {

    private static final String INDENT = "    ";

    private final RiffleOptions options;
    private final StringBuilder out = new StringBuilder();

    private RiffleWriter(RiffleOptions options) {
        this.options = options;
    }

    /** Writes {@code root} with the default options. */
    static String write(RiffleObject root) {
        return write(root, RiffleOptions.DEFAULT);
    }

    /** Writes a non-empty stream of root maps to canonical text. */
    static String writeStream(List<? extends RiffleContainer> documents, RiffleOptions options) {
        if (documents.isEmpty()) {
            throw new IllegalArgumentException("a stream has at least one document");
        }
        List<RiffleObject> roots = new ArrayList<>(documents.size());
        for (RiffleContainer document : documents) {
            if (!(document instanceof RiffleObject root)) {
                throw new IllegalArgumentException("the root of a Riffle document is a map");
            }
            roots.add(root);
        }
        if (roots.size() == 1) {
            return write(roots.get(0), options);
        }
        StringBuilder text = new StringBuilder();
        for (RiffleObject root : roots) {
            text.append("---\n").append(write(root, options));
        }
        return text.toString();
    }

    /** Writes {@code root}, applying the nesting limit of {@code options}. */
    static String write(RiffleObject root, RiffleOptions options) {
        RiffleWriter writer = new RiffleWriter(options);
        writer.emit(root);
        return writer.out.toString();
    }

    private void emit(RiffleObject root) {
        Deque<Frame> stack = new ArrayDeque<>();
        stack.push(Frame.root(root));
        while (!stack.isEmpty()) {
            Frame frame = stack.peek();
            if (frame.index == (frame.map ? frame.entries.size() : frame.values.size())) {
                stack.pop();
                if (!frame.root) {
                    out.append(indent(frame.level - 1)).append(frame.close).append('\n');
                }
                continue;
            }
            if (frame.map) {
                Map.Entry<String, RiffleValue> entry = frame.entries.get(frame.index++);
                // A key is always written bare: the key alphabet of §6.2 is exactly the bare form, so
                // no key a value tree can hold needs quoting. Every value emitter writes its own value
                // introducer.
                out.append(indent(frame.level)).append(entry.getKey()).append(' ');
                emitValue(entry.getValue(), frame.level, stack);
            } else {
                RiffleValue element = frame.values.get(frame.index++);
                out.append(indent(frame.level));
                emitValue(element, frame.level, stack);
            }
        }
    }

    private void emitValue(RiffleValue value, int level, Deque<Frame> stack) {
        if (value instanceof RiffleNull) {
            out.append("~\n");
        } else if (value instanceof RiffleString string) {
            out.append(text(string.text(), level));
        } else if (value instanceof RiffleObject map) {
            checkDepth(level + 1);
            out.append("{\n");
            stack.push(Frame.map(map, level + 1));
        } else {
            RiffleArray array = (RiffleArray) value;
            checkDepth(level + 1);
            out.append("[\n");
            stack.push(Frame.array(array, level + 1));
        }
    }

    /** Writes a string empty, as a heredoc, or as single-line text in that order. */
    private static String text(String text, int level) {
        if (text.isEmpty()) {
            return "=\n";
        }
        if (Syntax.isHeredocText(text)) {
            return heredoc(text, level);
        }
        if (!isSingleLineText(text)) {
            throw new IllegalArgumentException("a string holds a character that cannot be represented in Riffle 0.1.0");
        }
        if (needsQuotes(text)) {
            return "= \"" + text + "\"\n";
        }
        return "= " + text + "\n";
    }

    private static boolean isSingleLineText(String text) {
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            if (c == '\t') {
                continue;
            }
            if (Syntax.isControl(c) || c == Syntax.BYTE_ORDER_MARK) {
                return false;
            }
        }
        return true;
    }

    private static boolean needsQuotes(String text) {
        if (Syntax.isHorizontalWhitespace(text.charAt(0))
                || Syntax.isHorizontalWhitespace(text.charAt(text.length() - 1))) {
            return true;
        }
        return text.length() >= 2 && text.charAt(0) == '"' && text.charAt(text.length() - 1) == '"';
    }

    /**
     * Writes a heredoc whose content and closer sit one level deeper than its opener. Empty lines
     * carry no indentation; every other line, even one of only whitespace, carries all of it. The
     * first delimiter in EOF, EOF1, EOF2, ... that no trimmed content line equals is chosen.
     */
    private static String heredoc(String text, int level) {
        String[] lines = text.split("\n", -1);
        Set<String> present = new HashSet<>();
        for (String line : lines) {
            present.add(Syntax.trim(line));
        }
        long number = 0;
        String delimiter;
        do {
            delimiter = number == 0 ? "EOF" : "EOF" + number;
            number++;
        } while (present.contains(delimiter));
        String indent = indent(level + 1);
        StringBuilder block = new StringBuilder("< ").append(delimiter).append('\n');
        for (String line : lines) {
            if (!line.isEmpty()) {
                block.append(indent).append(line);
            }
            block.append('\n');
        }
        block.append(indent).append(delimiter).append('\n');
        return block.toString();
    }

    private void checkDepth(int depth) {
        if (options.exceeds(depth)) {
            throw new IllegalArgumentException(
                    "value tree is deeper than the configured limit: " + depth + " > " + options.depthLimit());
        }
    }

    private static String indent(int level) {
        return INDENT.repeat(level);
    }

    /** One open collection in the output, used instead of recursion over tree depth. */
    private static final class Frame {
        private final boolean map;
        private final boolean root;
        private final int level;
        private final List<Map.Entry<String, RiffleValue>> entries;
        private final List<RiffleValue> values;
        private final char close;
        private int index;

        private Frame(
                boolean map,
                boolean root,
                int level,
                List<Map.Entry<String, RiffleValue>> entries,
                List<RiffleValue> values) {
            this.map = map;
            this.root = root;
            this.level = level;
            this.entries = entries;
            this.values = values;
            this.close = map ? '}' : ']';
        }

        private static Frame root(RiffleObject object) {
            return new Frame(true, true, 0, new ArrayList<>(object.entries().entrySet()), List.of());
        }

        private static Frame map(RiffleObject object, int level) {
            return new Frame(
                    true, false, level, new ArrayList<>(object.entries().entrySet()), List.of());
        }

        private static Frame array(RiffleArray array, int level) {
            return new Frame(false, false, level, List.of(), new ArrayList<>(array.values()));
        }
    }
}
