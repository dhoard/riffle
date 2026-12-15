package io.github.dhoard.riffle;

import java.util.Optional;

/**
 * An immutable explicit null value, written {@code =~}. Null is a value of its own kind and is
 * distinct from an absent member and from every string, map, and array.
 */
public final class RiffleNull implements RiffleValue {
    private static final RiffleNull SIMPLE = new RiffleNull(null, null);

    private final RifflePath path;
    private final RiffleLocation location;

    RiffleNull(RifflePath path, RiffleLocation location) {
        this.path = path;
        this.location = location;
    }

    /**
     * Creates a metadata-free null value.
     *
     * @return the null value
     */
    public static RiffleNull of() {
        return SIMPLE;
    }

    @Override
    public Optional<RiffleLocation> location() {
        return Optional.ofNullable(location);
    }

    @Override
    public Optional<RifflePath> path() {
        return Optional.ofNullable(path);
    }

    /** All null values are equal regardless of source metadata. */
    @Override
    public boolean equals(Object other) {
        return other instanceof RiffleNull;
    }

    @Override
    public int hashCode() {
        return RiffleNull.class.hashCode();
    }

    @Override
    public String toString() {
        return "RiffleNull";
    }
}
