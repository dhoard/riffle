package io.github.dhoard.riffle;

import java.math.BigDecimal;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.function.Function;

/**
 * Reads values from a {@link RiffleObject} by absolute path, as defined by LANGUAGE_SPEC.md §10.1.
 *
 * <p>A path always starts at the accessor's root. {@code /} names that root, {@code /name} names a
 * map member, and {@code /servers[0]/host} names the {@code host} of the first element of an array.
 * A slash segment always selects a map key, even one that looks like a number, and brackets always
 * select a zero-based array index, so {@code /settings/0} and {@code /settings[0]} ask for
 * different things. A dot is an ordinary key character: {@code /schema.version} names one key.</p>
 *
 * <p>{@link #get(String)} and the typed getters report a missing value, a wrong kind, or a
 * malformed address as a {@link RiffleAccessException}; {@link #find(String)} and
 * {@link #exists(String)} treat only a missing value as empty or false and still report every other
 * error. A malformed address is rejected in full before anything is read, so an invalid suffix is
 * reported even when an earlier segment is missing. Indexes are supported from {@code 0} through
 * {@code 2147483647}; a larger index is {@link RiffleAccessError#OUT_OF_RANGE}, while a
 * representable index past the end of an array is {@link RiffleAccessError#MISSING}.</p>
 *
 * <p>A value the parser produced carries its path and location, so an error names the value at its
 * position in the original document even when the accessor starts from a subtree. A tree built in
 * code has no such metadata; errors then name the path relative to this accessor. Scalar
 * conversions are the existing {@link RiffleValue} interpretations, with their existing errors.</p>
 *
 * <p>The root is retained by reference and is never copied, flattened, or indexed. The accessor
 * holds no mutable state, so one instance is safe for concurrent use.</p>
 *
 * <p>Every method has a {@link String} overload and a {@link RifflePath} overload. A null literal
 * is ambiguous between them and must be cast to compile; no method accepts null.</p>
 */
public final class RiffleAccessor {

    /** The object every path starts from. */
    private final RiffleObject root;

    /**
     * Creates an accessor whose paths start at {@code root}.
     *
     * @param root the object to read, which may be a subtree of a larger parsed document
     * @throws NullPointerException if {@code root} is null
     */
    public RiffleAccessor(RiffleObject root) {
        this.root = Objects.requireNonNull(root, "root");
    }

    /**
     * Returns the value an absolute path names.
     *
     * @param path the absolute path text
     * @return the value, which may be a map, an array, a string, or explicit null
     * @throws NullPointerException if {@code path} is null
     * @throws RiffleAccessException with {@link RiffleAccessError#MISSING} for an absent member,
     *     {@link RiffleAccessError#INVALID_PATH} for a malformed path,
     *     {@link RiffleAccessError#OUT_OF_RANGE} for an index above 2147483647, or
     *     {@link RiffleAccessError#WRONG_KIND} when a key meets a non-map or an index meets a
     *     non-array
     */
    public RiffleValue get(String path) {
        return get(RifflePath.parse(path));
    }

    /**
     * Returns the value an absolute path names.
     *
     * @param path the absolute path
     * @return the value, which may be a map, an array, a string, or explicit null
     * @throws NullPointerException if {@code path} is null
     * @throws RiffleAccessException with {@link RiffleAccessError#MISSING} for an absent member,
     *     {@link RiffleAccessError#INVALID_PATH} for a path that is not addressable,
     *     {@link RiffleAccessError#OUT_OF_RANGE} for an index above 2147483647, or
     *     {@link RiffleAccessError#WRONG_KIND} when a key meets a non-map or an index meets a
     *     non-array
     */
    public RiffleValue get(RifflePath path) {
        return resolve(path);
    }

    /**
     * Returns the value an absolute path names, or empty when it is absent.
     *
     * <p>Only a missing member is empty. A malformed path, an out-of-range index, and a wrong kind
     * are errors, exactly as in {@link #get(String)}.</p>
     *
     * @param path the absolute path text
     * @return the value, or empty when no member is present at the path
     * @throws NullPointerException if {@code path} is null
     * @throws RiffleAccessException for a path error other than an absent member
     */
    public Optional<RiffleValue> find(String path) {
        return find(RifflePath.parse(path));
    }

    /**
     * Returns the value an absolute path names, or empty when it is absent.
     *
     * @param path the absolute path
     * @return the value, or empty when no member is present at the path
     * @throws NullPointerException if {@code path} is null
     * @throws RiffleAccessException for a path error other than an absent member
     */
    public Optional<RiffleValue> find(RifflePath path) {
        try {
            return Optional.of(resolve(path));
        } catch (RiffleAccessException e) {
            if (e.category() == RiffleAccessError.MISSING) {
                return Optional.empty();
            }
            throw e;
        }
    }

    /**
     * Returns whether an absolute path names a value.
     *
     * <p>Only a missing member is false. A malformed path, an out-of-range index, and a wrong kind
     * are errors, exactly as in {@link #get(String)}.</p>
     *
     * @param path the absolute path text
     * @return true when a value is present at the path
     * @throws NullPointerException if {@code path} is null
     * @throws RiffleAccessException for a path error other than an absent member
     */
    public boolean exists(String path) {
        return exists(RifflePath.parse(path));
    }

    /**
     * Returns whether an absolute path names a value.
     *
     * @param path the absolute path
     * @return true when a value is present at the path
     * @throws NullPointerException if {@code path} is null
     * @throws RiffleAccessException for a path error other than an absent member
     */
    public boolean exists(RifflePath path) {
        return find(path).isPresent();
    }

    /**
     * Returns the string an absolute path names.
     *
     * @param path the absolute path text
     * @return the string
     * @throws RiffleAccessException as {@link #get(String)}, or with
     *     {@link RiffleAccessError#WRONG_KIND} when the value is not a string
     */
    public String getString(String path) {
        return getString(RifflePath.parse(path));
    }

    /**
     * Returns the string an absolute path names.
     *
     * @param path the absolute path
     * @return the string
     * @throws RiffleAccessException as {@link #get(RifflePath)}, or with
     *     {@link RiffleAccessError#WRONG_KIND} when the value is not a string
     */
    public String getString(RifflePath path) {
        return resolve(path, RiffleValue::asString);
    }

    /**
     * Reads the string an absolute path names as a boolean.
     *
     * @param path the absolute path text
     * @return the boolean
     * @throws RiffleAccessException as {@link #get(String)}, or when the value cannot be read as a
     *     boolean
     */
    public boolean getBoolean(String path) {
        return getBoolean(RifflePath.parse(path));
    }

    /**
     * Reads the string an absolute path names as a boolean.
     *
     * @param path the absolute path
     * @return the boolean
     * @throws RiffleAccessException as {@link #get(RifflePath)}, or when the value cannot be read
     *     as a boolean
     */
    public boolean getBoolean(RifflePath path) {
        return resolve(path, RiffleValue::asBoolean);
    }

    /**
     * Reads the string an absolute path names as a signed 32-bit integer.
     *
     * @param path the absolute path text
     * @return the int
     * @throws RiffleAccessException as {@link #get(String)}, or when the value cannot be read as an
     *     int
     */
    public int getInt(String path) {
        return getInt(RifflePath.parse(path));
    }

    /**
     * Reads the string an absolute path names as a signed 32-bit integer.
     *
     * @param path the absolute path
     * @return the int
     * @throws RiffleAccessException as {@link #get(RifflePath)}, or when the value cannot be read
     *     as an int
     */
    public int getInt(RifflePath path) {
        return resolve(path, RiffleValue::asInt);
    }

    /**
     * Reads the string an absolute path names as a signed 64-bit integer.
     *
     * @param path the absolute path text
     * @return the long
     * @throws RiffleAccessException as {@link #get(String)}, or when the value cannot be read as a
     *     long
     */
    public long getLong(String path) {
        return getLong(RifflePath.parse(path));
    }

    /**
     * Reads the string an absolute path names as a signed 64-bit integer.
     *
     * @param path the absolute path
     * @return the long
     * @throws RiffleAccessException as {@link #get(RifflePath)}, or when the value cannot be read
     *     as a long
     */
    public long getLong(RifflePath path) {
        return resolve(path, RiffleValue::asLong);
    }

    /**
     * Reads the string an absolute path names as an exact decimal.
     *
     * @param path the absolute path text
     * @return the decimal
     * @throws RiffleAccessException as {@link #get(String)}, or when the value cannot be read as a
     *     decimal
     */
    public BigDecimal getDecimal(String path) {
        return getDecimal(RifflePath.parse(path));
    }

    /**
     * Reads the string an absolute path names as an exact decimal.
     *
     * @param path the absolute path
     * @return the decimal
     * @throws RiffleAccessException as {@link #get(RifflePath)}, or when the value cannot be read
     *     as a decimal
     */
    public BigDecimal getDecimal(RifflePath path) {
        return resolve(path, RiffleValue::asDecimal);
    }

    /**
     * Returns the map an absolute path names.
     *
     * @param path the absolute path text
     * @return the map
     * @throws RiffleAccessException as {@link #get(String)}, or with
     *     {@link RiffleAccessError#WRONG_KIND} when the value is not a map
     */
    public RiffleObject getObject(String path) {
        return getObject(RifflePath.parse(path));
    }

    /**
     * Returns the map an absolute path names.
     *
     * @param path the absolute path
     * @return the map
     * @throws RiffleAccessException as {@link #get(RifflePath)}, or with
     *     {@link RiffleAccessError#WRONG_KIND} when the value is not a map
     */
    public RiffleObject getObject(RifflePath path) {
        return resolve(path, RiffleValue::asObject);
    }

    /**
     * Returns the array an absolute path names.
     *
     * @param path the absolute path text
     * @return the array
     * @throws RiffleAccessException as {@link #get(String)}, or with
     *     {@link RiffleAccessError#WRONG_KIND} when the value is not an array
     */
    public RiffleArray getArray(String path) {
        return getArray(RifflePath.parse(path));
    }

    /**
     * Returns the array an absolute path names.
     *
     * @param path the absolute path
     * @return the array
     * @throws RiffleAccessException as {@link #get(RifflePath)}, or with
     *     {@link RiffleAccessError#WRONG_KIND} when the value is not an array
     */
    public RiffleArray getArray(RifflePath path) {
        return resolve(path, RiffleValue::asArray);
    }

    /**
     * Returns the explicit null an absolute path names.
     *
     * @param path the absolute path text
     * @return the null value
     * @throws RiffleAccessException as {@link #get(String)}, or with
     *     {@link RiffleAccessError#WRONG_KIND} when the value is not explicit null
     */
    public RiffleNull getNull(String path) {
        return getNull(RifflePath.parse(path));
    }

    /**
     * Returns the explicit null an absolute path names.
     *
     * @param path the absolute path
     * @return the null value
     * @throws RiffleAccessException as {@link #get(RifflePath)}, or with
     *     {@link RiffleAccessError#WRONG_KIND} when the value is not explicit null
     */
    public RiffleNull getNull(RifflePath path) {
        return resolve(path, RiffleValue::asNull);
    }

    /**
     * Traverses one addressable path, reporting the first absent member or wrong kind.
     *
     * <p>The traversal is iterative, and the path is validated before it starts. Where a parsed
     * value has a document path, errors use it; otherwise the path built so far from this accessor's
     * root is used.</p>
     */
    private RiffleValue resolve(RifflePath path) {
        return resolve(path, Function.identity());
    }

    private <T> T resolve(RifflePath path, Function<RiffleValue, T> conversion) {
        Objects.requireNonNull(path, "path");
        List<RifflePath.Segment> segments = path.segments();
        requireAddressable(segments);

        RiffleValue current = root;
        RifflePath diagnostic = root.path().orElse(RifflePath.root());
        for (RifflePath.Segment segment : segments) {
            RifflePath currentPath = current.path().orElse(diagnostic);
            if (segment instanceof RifflePath.Key key) {
                if (!(current instanceof RiffleObject object)) {
                    throw Conversions.wrongKind(current, "map", currentPath);
                }
                RiffleValue next = object.find(key.key()).orElse(null);
                if (next == null) {
                    throw new RiffleAccessException(
                            RiffleAccessError.MISSING,
                            "missing",
                            currentPath.key(key.key()),
                            object.location().orElse(null));
                }
                current = next;
                diagnostic = current.path().orElse(currentPath.key(key.key()));
            } else {
                RifflePath.Index index = (RifflePath.Index) segment;
                if (!(current instanceof RiffleArray array)) {
                    throw Conversions.wrongKind(current, "array", currentPath);
                }
                if (index.index() >= array.size()) {
                    throw new RiffleAccessException(
                            RiffleAccessError.MISSING,
                            "index out of range for an array of size " + array.size(),
                            currentPath.index(index.index()),
                            array.location().orElse(null));
                }
                current = array.get(index.index());
                diagnostic = current.path().orElse(currentPath.index(index.index()));
            }
        }
        try {
            return conversion.apply(current);
        } catch (RiffleAccessException error) {
            if (error.path().isPresent()) {
                throw error;
            }
            throw new RiffleAccessException(
                    error.category(),
                    error.reason(),
                    diagnostic,
                    error.location().orElse(null));
        }
    }

    /**
     * Rejects a structured path that the textual grammar could not express: an index before any
     * key, a key outside the document key alphabet, or a negative index.
     */
    private static void requireAddressable(List<RifflePath.Segment> segments) {
        if (segments.isEmpty()) {
            return;
        }
        if (!(segments.get(0) instanceof RifflePath.Key)) {
            throw invalidStructuredPath();
        }
        for (RifflePath.Segment segment : segments) {
            if (segment instanceof RifflePath.Key key) {
                if (!Syntax.isValidKey(key.key())) {
                    throw invalidStructuredPath();
                }
            } else if (((RifflePath.Index) segment).index() < 0) {
                throw invalidStructuredPath();
            }
        }
    }

    /** Reports a structured path that is not an addressable absolute path. */
    private static RiffleAccessException invalidStructuredPath() {
        return new RiffleAccessException(
                RiffleAccessError.INVALID_PATH,
                "path is not addressable: a path starts with a key and holds keys of"
                        + " [A-Za-z0-9_][A-Za-z0-9_.-]* and non-negative indexes",
                null,
                null);
    }
}
