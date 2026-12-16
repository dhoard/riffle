package io.github.dhoard.riffle;

import java.io.Serializable;
import java.util.Objects;

/** One schema problem wrapped with its zero-based document index in a stream. */
public final class RiffleDocumentProblem implements Serializable {
    private static final long serialVersionUID = 1L;
    /** The zero-based document index. */
    private final int document;
    /** The underlying schema problem. */
    private final RiffleProblem problem;

    RiffleDocumentProblem(int document, RiffleProblem problem) {
        this.document = document;
        this.problem = Objects.requireNonNull(problem, "problem");
    }

    /**
     * Returns the zero-based document index.
     *
     * @return the document index
     */
    public int document() {
        return document;
    }

    /**
     * Returns the underlying schema problem.
     *
     * @return the problem
     */
    public RiffleProblem problem() {
        return problem;
    }

    @Override
    public boolean equals(Object other) {
        return other instanceof RiffleDocumentProblem that && document == that.document && problem.equals(that.problem);
    }

    @Override
    public int hashCode() {
        return Objects.hash(document, problem);
    }

    @Override
    public String toString() {
        return "document " + document + ": " + problem;
    }
}
