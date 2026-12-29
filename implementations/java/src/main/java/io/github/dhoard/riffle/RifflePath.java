package io.github.dhoard.riffle;

import java.io.Serializable;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Objects;

/**
 * The location of a value inside a parsed document, as the absolute path syntax of
 * LANGUAGE_SPEC.md §10.1.
 *
 * <p>A path is a key sequence and index sequence applied to an implicit root: {@code
 * /servers[0]/host}. It has no value semantics of its own, and the segments it holds need not
 * exist in any document; a path that names a missing member simply fails to access. A path is
 * relative to the value it is taken from in the sense that {@code /} names that value, not
 * necessarily the root of the document the value was parsed from.</p>
 *
 * <p>A key segment is written bare when it matches the document key alphabet of §6.2, and quoted
 * with the diagnostic escaping of §10.1 otherwise. Only {@link #parse(String)} accepts a path; the quoted form
 * exists so a diagnostic can name a key that no conforming document could hold, such as the empty
 * key a caller passed to a direct object getter. Such a diagnostic-only path is not an
 * addressable path and does not parse.</p>
 *
 * <p>Segments are linked to their parent, so extending a path is constant time even at great depth.
 * The rendered text and segment list are cached after first use.</p>
 *
 * <p>Instances are immutable and safe for concurrent use.</p>
 *
 * @see <a href="https://github.com/dhoard/riffle/blob/main/LANGUAGE_SPEC.md#101-path-syntax">LANGUAGE_SPEC.md §10.1</a>
 */
public final class RifflePath implements Serializable {

    private static final long serialVersionUID = 2L;

    /** The path of the value a parse produced, which has no segments. */
    public static final RifflePath ROOT = new RifflePath(null, null, 0);

    /** The path one segment shorter, or null at the root. */
    private final RifflePath parent;
    /** The final segment, or null at the root. */
    private final Segment segment;
    /** The number of segments. */
    private final int depth;

    private transient List<Segment> segments;
    private transient String rendered;

    private RifflePath(RifflePath parent, Segment segment, int depth) {
        this.parent = parent;
        this.segment = segment;
        this.depth = depth;
    }

    /**
     * Returns the root path, the path of the value a parse produced.
     *
     * @return the root path, which has no segments and renders as {@code /}
     */
    public static RifflePath root() {
        return ROOT;
    }

    /**
     * Parses an absolute path in the syntax of LANGUAGE_SPEC.md §10.1, such as {@code /} or
     * {@code /servers[0]/host}.
     *
     * <p>The whole text is validated before any value is read, so a malformed index at the end of a
     * path is reported even when an earlier segment names something absent. A key segment is
     * always a map key and an index segment always an array element: {@code /servers/0} is the key
     * {@code 0} under {@code servers}, and {@code /servers[0]} is the first element of an array
     * named {@code servers}. Dots are literal key characters.</p>
     *
     * @param path the absolute path text
     * @return the parsed path, which is {@link #root()} for {@code /}
     * @throws NullPointerException if {@code path} is null
     * @throws RiffleAccessException with {@link RiffleAccessError#INVALID_PATH} when the text is not
     *     an addressable absolute path, or with {@link RiffleAccessError#OUT_OF_RANGE} when an
     *     index is larger than 2147483647
     */
    public static RifflePath parse(String path) {
        Objects.requireNonNull(path, "path");
        if (path.isEmpty() || path.charAt(0) != '/') {
            throw invalidPath();
        }
        if (path.length() == 1) {
            return ROOT;
        }
        RifflePath result = ROOT;
        int at = 1;
        while (true) {
            if (!Syntax.isKeyStart(path.charAt(at))) {
                throw invalidPath();
            }
            int keyEnd = at + 1;
            while (keyEnd < path.length() && Syntax.isKeyChar(path.charAt(keyEnd))) {
                keyEnd++;
            }
            result = result.key(path.substring(at, keyEnd));
            at = keyEnd;
            while (at < path.length() && path.charAt(at) == '[') {
                int close = path.indexOf(']', at + 1);
                if (close < 0) {
                    throw invalidPath();
                }
                result = result.index(parseIndex(path, at + 1, close));
                at = close + 1;
            }
            if (at == path.length()) {
                return result;
            }
            if (path.charAt(at) != '/') {
                throw invalidPath();
            }
            at++;
            if (at == path.length()) {
                throw invalidPath();
            }
        }
    }

    /** Parses a decimal index of the path grammar, rejecting leading zeros and overflow. */
    private static int parseIndex(String path, int from, int to) {
        char first = path.charAt(from);
        if (first < '0' || first > '9' || (first == '0' && to - from > 1)) {
            throw invalidPath();
        }
        for (int i = from; i < to; i++) {
            char c = path.charAt(i);
            if (c < '0' || c > '9') {
                throw invalidPath();
            }
        }
        int value = 0;
        for (int i = from; i < to; i++) {
            int digit = path.charAt(i) - '0';
            if (value > (Integer.MAX_VALUE - digit) / 10) {
                throw new RiffleAccessException(
                        RiffleAccessError.OUT_OF_RANGE,
                        "path index is outside the supported range 0 through 2147483647",
                        null,
                        null);
            }
            value = value * 10 + digit;
        }
        return value;
    }

    /** Reports text that is not an addressable absolute path. */
    private static RiffleAccessException invalidPath() {
        return new RiffleAccessException(
                RiffleAccessError.INVALID_PATH, "expected an absolute path such as /servers[0]/host", null, null);
    }

    /**
     * Returns a path with one more key segment.
     *
     * @param name the key name, which may be empty and may contain any character; a parsed document
     *        only ever holds keys of LANGUAGE_SPEC.md §6.2, and a path naming anything else simply
     *        fails to access
     * @return the extended path
     */
    public RifflePath key(String name) {
        Objects.requireNonNull(name, "name");
        return new RifflePath(this, new Key(name), depth + 1);
    }

    /**
     * Returns a path with one more index segment.
     *
     * @param index the element index, which may be negative when it names an out-of-range element
     * @return the extended path
     */
    public RifflePath index(int index) {
        return new RifflePath(this, new Index(index), depth + 1);
    }

    /**
     * Returns this path, used when a path is taken from a value that has none.
     *
     * @param path the path a value carries, or {@code null} for a value that has none
     * @return the given path, or the root path when it is {@code null}
     */
    public static RifflePath orRoot(RifflePath path) {
        return path == null ? ROOT : path;
    }

    /**
     * Returns the segments of this path, outermost first.
     *
     * @return an unmodifiable list of segments, empty for the root path
     */
    public List<Segment> segments() {
        List<Segment> result = segments;
        if (result == null) {
            RifflePath[] chain = new RifflePath[depth];
            RifflePath current = this;
            for (int i = depth - 1; i >= 0; i--) {
                chain[i] = current;
                current = current.parent;
            }
            List<Segment> built = new ArrayList<>(depth);
            for (RifflePath step : chain) {
                built.add(step.segment);
            }
            result = Collections.unmodifiableList(built);
            segments = result;
        }
        return result;
    }

    /**
     * Returns whether this is the root path, which has no segments.
     *
     * @return true when there are no segments
     */
    public boolean isRoot() {
        return depth == 0;
    }

    /**
     * Returns the number of segments.
     *
     * @return the depth of the path
     */
    public int depth() {
        return depth;
    }

    /**
     * Returns this path with its last segment removed.
     *
     * @return the parent path
     * @throws IllegalStateException if this is the root path
     */
    public RifflePath parent() {
        if (depth == 0) {
            throw new IllegalStateException("the root path has no parent");
        }
        return parent;
    }

    @Override
    public boolean equals(Object other) {
        if (this == other) {
            return true;
        }
        if (!(other instanceof RifflePath that) || depth != that.depth) {
            return false;
        }
        return segments().equals(that.segments());
    }

    @Override
    public int hashCode() {
        return segments().hashCode();
    }

    /**
     * Returns this path in the absolute path syntax of LANGUAGE_SPEC.md §10.1.
     *
     * <p>The root renders as {@code /}. A path whose first segment is an index cannot be written as
     * an address because the grammar requires a key first; it renders with the leading slash, as
     * in {@code /[0]}, for diagnostics only and does not parse back.</p>
     *
     * @return the path as text
     */
    @Override
    public String toString() {
        String result = rendered;
        if (result == null) {
            StringBuilder text = new StringBuilder();
            text.append('/');
            boolean first = true;
            for (Segment part : segments()) {
                if (part instanceof Key key) {
                    if (!first) {
                        text.append('/');
                    }
                    renderKey(key, text);
                } else {
                    Index index = (Index) part;
                    text.append('[').append(index.index()).append(']');
                }
                first = false;
            }
            result = text.toString();
            rendered = result;
        }
        return result;
    }

    /** Renders a key segment, quoting it when it is not a document key (§6.2). */
    private static void renderKey(Key key, StringBuilder text) {
        if (Syntax.isValidKey(key.key())) {
            text.append(key.key());
        } else {
            text.append(Syntax.quotePathSegment(key.key()));
        }
    }

    /**
     * One segment of a path: either a key name or an element index.
     *
     * @see <a href="https://github.com/dhoard/riffle/blob/main/LANGUAGE_SPEC.md#101-path-syntax">LANGUAGE_SPEC.md §10.1</a>
     */
    public sealed interface Segment extends Serializable permits Key, Index {}

    /**
     * A key segment.
     *
     * @param key the key name, which may be empty and may contain any character
     */
    public record Key(String key) implements Segment {

        private static final long serialVersionUID = 1L;

        /**
         * Returns this key segment as it appears in a path, without a leading slash or a previous
         * segment.
         *
         * @return the segment as text
         */
        @Override
        public String toString() {
            StringBuilder text = new StringBuilder();
            renderKey(this, text);
            return text.toString();
        }
    }

    /**
     * An element index segment.
     *
     * @param index the element index, which may be negative when it names an out-of-range element
     */
    public record Index(int index) implements Segment {

        private static final long serialVersionUID = 1L;

        /**
         * Returns this index segment as it appears in a path.
         *
         * @return the segment as text
         */
        @Override
        public String toString() {
            return "[" + index + "]";
        }
    }
}
