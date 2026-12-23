package io.github.dhoard.riffle;

import java.util.Objects;

/**
 * Optional resource controls for operations that read or build a Riffle value tree.
 *
 * <p>Riffle has a portable nesting limit of {@value #MAX_DEPTH} (language specification §12), and
 * every operation without options uses it through {@link #DEFAULT}. A caller can pass
 * {@link #maxDepth(int)} to choose a <em>lower</em> limit; a limit above {@value #MAX_DEPTH} is
 * refused, so a document written here is never rejected by another conforming implementation.
 * Traversal is iterative. The same option applies to writing, validation, defaults, and Java-value
 * conversion, so a tree built after parsing cannot evade the limit.</p>
 *
 * <p>The limit counts every explicit map or array block between the root map and a value,
 * including empty and comment-only blocks. The implicit root map, a string, a heredoc, comments,
 * and explicit null do not count, matching the counting rule of the language specification (§12).
 * Instances are immutable and safe to share between threads.</p>
 */
public final class RiffleOptions {

    /** The portable nesting limit of the language specification (§12). */
    public static final int MAX_DEPTH = 256;

    /** The portable policy: at most {@value #MAX_DEPTH} nesting levels. */
    public static final RiffleOptions DEFAULT = new RiffleOptions(MAX_DEPTH);

    /** Internal sentinel for measuring depth without a limit; never exposed to callers. */
    static final RiffleOptions UNLIMITED = new RiffleOptions(Integer.MAX_VALUE);

    private final int maxDepth;

    private RiffleOptions(int maxDepth) {
        this.maxDepth = maxDepth;
    }

    /**
     * Returns options with a lower maximum nesting depth.
     *
     * @param maxDepth the largest number of explicit collections between the root map and a value,
     *     from zero to {@value #MAX_DEPTH}; zero permits only scalar members in the root map
     * @return the options
     * @throws IllegalArgumentException if {@code maxDepth} is negative or above {@value #MAX_DEPTH}
     */
    public static RiffleOptions maxDepth(int maxDepth) {
        if (maxDepth < 0 || maxDepth > MAX_DEPTH) {
            throw new IllegalArgumentException("maxDepth must be from 0 to " + MAX_DEPTH);
        }
        return maxDepth == MAX_DEPTH ? DEFAULT : new RiffleOptions(maxDepth);
    }

    /**
     * Returns the configured nesting limit.
     *
     * @return the limit, from zero to {@value #MAX_DEPTH}
     */
    public int maxDepth() {
        return maxDepth;
    }

    /** Returns whether {@code depth} exceeds the configured limit. */
    boolean exceeds(int depth) {
        return depth > maxDepth;
    }

    /** Returns the limit as an int; {@link Integer#MAX_VALUE} only for the internal sentinel. */
    int depthLimit() {
        return maxDepth;
    }

    @Override
    public boolean equals(Object other) {
        return other instanceof RiffleOptions that && maxDepth == that.maxDepth;
    }

    @Override
    public int hashCode() {
        return Objects.hash(maxDepth);
    }

    @Override
    public String toString() {
        return "RiffleOptions[maxDepth=" + maxDepth + "]";
    }
}
