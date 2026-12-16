package io.github.dhoard.riffle;

import java.util.List;
import java.util.Objects;

/** One or more documents in a stream failed schema validation, with document indexes. */
public final class RiffleStreamValidationException extends RiffleException {
    private static final long serialVersionUID = 1L;
    /** The document-indexed problems, in order. */
    private final RiffleDocumentProblem[] problems;

    RiffleStreamValidationException(List<RiffleDocumentProblem> problems) {
        super(message(problems), first(problems).problem().reason());
        this.problems = problems.toArray(RiffleDocumentProblem[]::new);
    }

    /**
     * Returns every document-indexed problem in deterministic order.
     *
     * @return an immutable list with at least one problem
     */
    public List<RiffleDocumentProblem> problems() {
        return List.of(problems);
    }

    private static RiffleDocumentProblem first(List<RiffleDocumentProblem> problems) {
        Objects.requireNonNull(problems, "problems");
        if (problems.isEmpty()) {
            throw new IllegalArgumentException("problems is empty");
        }
        return problems.get(0);
    }

    private static String message(List<RiffleDocumentProblem> problems) {
        RiffleDocumentProblem first = first(problems);
        return problems.size() == 1 ? first.toString() : first + " (and " + (problems.size() - 1) + " more problems)";
    }
}
