package io.github.dhoard.riffle;

/** Lexical rules shared by the parser and the writer. */
final class Syntax {
    /**
     * The byte-order mark. It is legal only as the document's first character, so it is escaped
     * wherever the writer would otherwise emit it inside a value or key.
     */
    static final char BYTE_ORDER_MARK = '\uFEFF';

    private Syntax() {}

    /** Riffle horizontal whitespace is space and tab. */
    static boolean isHorizontalWhitespace(char c) {
        return c == ' ' || c == '\t';
    }

    /** Control characters other than a horizontal tab are invalid in single-line text. */
    static boolean isControl(char c) {
        return c < 0x20 || c == 0x7F;
    }

    /**
     * Returns whether {@code c} is one of the five value introducers {@code = ~ { [ <}. None of them
     * is legal in a key, so the first one on a map line ends the key.
     */
    static boolean isValueIntroducer(char c) {
        return c == '=' || c == '~' || c == '{' || c == '[' || c == '<';
    }

    /** Returns the index of the first non-whitespace character, or {@code length}. */
    static int firstNonWhitespace(String s, int from) {
        int i = from;
        while (i < s.length() && isHorizontalWhitespace(s.charAt(i))) {
            i++;
        }
        return i;
    }

    /** Returns the end index of {@code s} after removing trailing whitespace. */
    static int trimEnd(String s, int from) {
        int end = s.length();
        while (end > from && isHorizontalWhitespace(s.charAt(end - 1))) {
            end--;
        }
        return end;
    }

    /** Removes leading and trailing horizontal whitespace. */
    static String trim(String s) {
        int start = firstNonWhitespace(s, 0);
        return s.substring(start, trimEnd(s, start));
    }

    /**
     * Returns whether {@code key} is a Riffle key at all (LANGUAGE_SPEC.md §6.2). The alphabet is
     * the only key syntax, so a key cannot be quoted or escaped, and every key a parser or a caller
     * accepts can be written literally.
     */
    static boolean isValidKey(String key) {
        if (key.isEmpty() || !isKeyStart(key.charAt(0))) {
            return false;
        }
        for (int i = 1; i < key.length(); i++) {
            if (!isKeyChar(key.charAt(i))) {
                return false;
            }
        }
        return true;
    }

    /** Returns whether {@code c} may begin a key of LANGUAGE_SPEC.md §6.2 or §10.1. */
    static boolean isKeyStart(char c) {
        return isAsciiLetter(c) || isAsciiDigit(c) || c == '_';
    }

    /** Returns whether {@code c} may follow the first character of a key of §6.2 or §10.1. */
    static boolean isKeyChar(char c) {
        return isKeyStart(c) || c == '-' || c == '.';
    }

    /**
     * Returns whether {@code text} can be written in the canonical bare single-line form
     * {@code = text} without changing meaning.
     */
    static boolean isBareValue(String text) {
        if (text.isEmpty() || text.indexOf('\n') >= 0) {
            return false;
        }
        if (isHorizontalWhitespace(text.charAt(0)) || isHorizontalWhitespace(text.charAt(text.length() - 1))) {
            return false;
        }
        if (text.length() >= 2 && text.charAt(0) == '"' && text.charAt(text.length() - 1) == '"') {
            return false;
        }
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            if ((isControl(c) && c != '\t') || c == BYTE_ORDER_MARK) {
                return false;
            }
        }
        return true;
    }

    /**
     * Returns whether {@code text} can be written as a heredoc: it spans lines, and every character
     * can appear literally inside one (LANGUAGE_SPEC.md §11.2).
     */
    static boolean isHeredocText(String text) {
        if (text.indexOf('\n') < 0) {
            return false;
        }
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            if (c != '\n' && c != '\t' && (isControl(c) || c == BYTE_ORDER_MARK)) {
                return false;
            }
        }
        return true;
    }

    /** Returns whether {@code c} may start a heredoc delimiter token. */
    static boolean isDelimiterStart(char c) {
        return isAsciiLetter(c) || c == '_';
    }

    /** Returns whether {@code c} may continue a heredoc delimiter token. */
    static boolean isDelimiterChar(char c) {
        return isDelimiterStart(c) || isAsciiDigit(c);
    }

    /** Returns whether {@code line} is the closer for {@code delimiter}, trimming only ASCII HWS. */
    static boolean isHeredocDelimiter(String line, String delimiter) {
        return trim(line).equals(delimiter);
    }

    /**
     * Returns {@code text} as a quoted path segment (LANGUAGE_SPEC.md §10.1). A path segment is not a
     * map key, so it may hold text a key cannot; the quoted form is for a diagnostic that names such
     * a segment, because an accepted path never needs quoting. The quoted form is display syntax
     * only and is never parsed as a document key.
     */
    static String quotePathSegment(String text) {
        return quote(text);
    }

    /** Returns {@code text} in a diagnostic quoted form using the escape table of §10.1. */
    static String quoteValue(String text) {
        return quote(text);
    }

    /**
     * Returns {@code text} in the diagnostic-only quoted form of LANGUAGE_SPEC.md §10.1. Quotes,
     * backslashes, control characters, and byte-order marks are escaped; this form is for
     * diagnostics only and is never emitted as a value string or parsed as a key.
     */
    private static String quote(String text) {
        StringBuilder out = new StringBuilder(text.length() + 2);
        out.append('"');
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            switch (c) {
                case '"' -> out.append("\\\"");
                case '\\' -> out.append("\\\\");
                case '\n' -> out.append("\\n");
                case '\r' -> out.append("\\r");
                case '\t' -> out.append("\\t");
                case '\b' -> out.append("\\b");
                case '\f' -> out.append("\\f");
                default -> {
                    if (isControl(c) || c == BYTE_ORDER_MARK) {
                        out.append(String.format("\\u%04X", (int) c));
                    } else {
                        out.append(c);
                    }
                }
            }
        }
        return out.append('"').toString();
    }

    /** Returns whether {@code text} contains an unpaired surrogate. */
    static boolean hasUnpairedSurrogate(String text) {
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            if (Character.isHighSurrogate(c)) {
                if (i + 1 >= text.length() || !Character.isLowSurrogate(text.charAt(i + 1))) {
                    return true;
                }
                i++;
            } else if (Character.isLowSurrogate(c)) {
                return true;
            }
        }
        return false;
    }

    private static boolean isAsciiLetter(char c) {
        return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
    }

    private static boolean isAsciiDigit(char c) {
        return c >= '0' && c <= '9';
    }
}
