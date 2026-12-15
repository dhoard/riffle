package io.github.dhoard.riffle;

import java.nio.file.Files;
import java.nio.file.Path;

/** Resolves shared specifications, fixtures, and examples from the repository root. */
final class RepositoryRoot {
    private static final Path ROOT = find();

    private RepositoryRoot() {}

    private static Path find() {
        Path dir = Path.of("").toAbsolutePath().normalize();
        while (dir != null) {
            if (Files.isRegularFile(dir.resolve("LANGUAGE_SPEC.md"))
                    && Files.isRegularFile(dir.resolve("conformance/manifest.json"))) {
                return dir;
            }
            dir = dir.getParent();
        }
        throw new IllegalStateException(
                "cannot locate repository root (LANGUAGE_SPEC.md and conformance/manifest.json) from "
                        + Path.of("").toAbsolutePath());
    }

    static Path root() {
        return ROOT;
    }

    static Path resolve(String first, String... more) {
        return ROOT.resolve(Path.of(first, more));
    }
}
