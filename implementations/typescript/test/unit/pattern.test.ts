// The I-Regexp profile (SCHEMA_SPEC.md §6, Appendix C), its limits (§14), and linear-time matching.

import assert from "node:assert/strict";
import { test } from "node:test";
import { CompiledPattern, MAX_GROUP_DEPTH, MAX_PATTERN_SIZE, MAX_QUANTIFIER_COUNT, PatternError, UNICODE_VERSION } from "../../src/index.js";
import { categoryOf } from "../../src/unicode-categories.js";

function rejected(source: string): boolean {
    try {
        CompiledPattern.compile(source);
        return false;
    } catch (error) {
        assert.ok(error instanceof PatternError, `expected PatternError for ${source}, got ${String(error)}`);
        return true;
    }
}

test("patterns outside the profile are rejected", () => {
    const table = [
        "(", ")", "a)", "(a", "[", "]", "[]", "[^]", "{", "}", "a{", "a{1", "a{,1}", "a{1,2", "a{x}", "*", "+a", "?",
        "a**", "a*?", "a+?", "a?*", "a{2}{3}", "a{2,1}", "\\d", "\\w", "\\s", "\\D", "\\b", "\\A", "\\z", "\\x41",
        "\\u0041", "\\0", "\\/", "\\", "a\\", "\\p", "\\p{", "\\p{L", "\\p{Lx}", "\\p{IsLatin}", "\\p{Greek}", "\\p{Cs}",
        "\\p{l}", "\\p{LC}", "\\P{}", "[z-a]", "[a-c-e]", "[\\p{L}-z]", "[a-\\p{L}]", "[[]", "[a[]", "[\\d]", "(?:a)",
        "(?=a)", "(?<n>a)", "(?i)a", "a|*", "(*)", "a{1001}", "a{0,1001}", "a{99999999999999999999}", "x{1,99999}",
        "[--a]", "[a--]", "a{-1}", "\ud800",
    ];
    for (const source of table) {
        assert.ok(rejected(source), `expected ${JSON.stringify(source)} to be rejected`);
    }
});

test("patterns inside the profile match whole strings", () => {
    const table: [string, string[], string[]][] = [
        ["abc", ["abc"], ["ab", "abcd", "xabc", ""]],
        ["a|b|", ["a", "b", ""], ["ab"]],
        ["()", [""], ["a"]],
        ["(|)", [""], ["a"]],
        ["a*", ["", "a", "aaaa"], ["b"]],
        ["a+", ["a", "aa"], [""]],
        ["a?", ["", "a"], ["aa"]],
        ["a{3}", ["aaa"], ["aa", "aaaa"]],
        ["a{01}", ["a"], ["", "aa"]],
        ["a{2,}", ["aa", "aaaaa"], ["a"]],
        ["a{1,3}", ["a", "aaa"], ["", "aaaa"]],
        ["a{0,0}b", ["b"], ["ab"]],
        [".", ["x", "é", "😀", "\t", "\u2028"], ["\n", "\r", "", "ab"]],
        ["[^a]", ["b", "\n", "\r", "😀"], ["a", ""]],
        ["[a-cx]", ["a", "b", "c", "x"], ["d", "-"]],
        ["[-a]", ["-", "a"], ["b"]],
        ["[a-]", ["-", "a"], ["b"]],
        ["[^-]", ["a"], ["-"]],
        ["[^^]", ["a"], ["^"]],
        ["[a^]", ["a", "^"], ["b"]],
        ["[\\-\\[\\]\\\\]", ["-", "[", "]", "\\"], ["a"]],
        ["[\\n\\t]", ["\n", "\t"], ["n", "t"]],
        ["\\(\\)\\*\\+\\-\\.\\?\\[\\]\\\\\\^\\{\\|\\}\\$", ["()*+-.?[]\\^{|}$"], ["x"]],
        ["\\n\\r\\t", ["\n\r\t"], ["nrt"]],
        ["[$]", ["$"], ["a"]],
        ["^a$", ["a"], ["^a$", ""]],
        ["^*a", ["a"], ["^a"]],
        ["^{2}a", ["a"], ["aa"]],
        ["a$+", ["a"], ["a$"]],
        ["a^b", [], ["ab", "a^b"]],
        ["\\p{L}+", ["abcÉ", "日本"], ["a1", ""]],
        ["\\p{Lu}", ["A", "É"], ["a"]],
        ["\\P{L}", ["1", " "], ["a"]],
        ["[\\p{N}_]+", ["12_٣"], ["a"]],
        ["[^\\p{Zs}]", ["a"], [" ", "\u3000"]],
        ["\\p{Cn}", ["\u0378", "\u{10ffff}"], ["a"]],
        ["\\p{C}", ["\u00ad", "\ue000", "\u0378"], ["a"]],
        ["\\p{Nd}{2}", ["12", "٣٤"], ["1"]],
        ["https?://.+", ["https://example.org", "http://x"], ["ftp://x", "https://"]],
        ["(a|ab)(c|bcd)(d*)", ["abcd", "acd"], ["ab"]],
        ["((a)|b)+", ["abab"], ["c"]],
        ["😀+", ["😀😀"], ["\ud83d"]],
        ["a,b-c", ["a,b-c"], ["abc"]],
    ];
    for (const [source, matches, nonMatches] of table) {
        const pattern = CompiledPattern.compile(source);
        assert.equal(pattern.source, source);
        for (const text of matches) {
            assert.ok(pattern.matches(text), `${source} should match ${JSON.stringify(text)}`);
        }
        for (const text of nonMatches) {
            assert.ok(!pattern.matches(text), `${source} should not match ${JSON.stringify(text)}`);
        }
    }
});

test("pattern limits are exact", () => {
    assert.equal(MAX_QUANTIFIER_COUNT, 1000);
    assert.equal(MAX_GROUP_DEPTH, 100);
    assert.equal(MAX_PATTERN_SIZE, 100000);
    assert.ok(!rejected("a{1000}"));
    assert.ok(!rejected("a{0001000}"));
    assert.ok(!rejected("a{0,1000}"));
    assert.ok(rejected("a{1001}"));
    assert.ok(!rejected("(".repeat(100) + "a" + ")".repeat(100)));
    assert.ok(rejected("(".repeat(101) + "a" + ")".repeat(101)));
    // (a{0,135}){369} has size 369 * 271 + 1 = 100,000.
    assert.ok(!rejected("(a{0,135}){369}"));
    assert.ok(rejected("(a{0,135}){370}"));
    assert.ok(rejected("(".repeat(20) + "a" + "){1000}".repeat(20)));
    assert.ok(!rejected("a".repeat(100000)));
    assert.ok(rejected("a".repeat(100001)));
    // Alternation adds 2k: "a|b" is 1 + 1 + 4 = 6, so 16,666 such alternations exceed the limit.
    assert.ok(!rejected(Array.from({ length: 33333 }, () => "a").join("|")));
    assert.ok(rejected(Array.from({ length: 33334 }, () => "a").join("|")));
    assert.ok(!rejected("[a-z]{1000}"));
    const big = CompiledPattern.compile("(a{0,135}){369}");
    assert.ok(big.matches("a".repeat(500)));
});

test("matching never backtracks: pathological patterns run in linear time", () => {
    const input = "a".repeat(100000);
    for (const source of ["(a+)+b", "(a*)*b", "(a|a)*b", "(a|aa)+b", "(.*a){20}b"]) {
        const pattern = CompiledPattern.compile(source);
        const start = Date.now();
        assert.equal(pattern.matches(input), false);
        assert.ok(Date.now() - start < 10000, `${source} took too long`);
    }
    assert.ok(CompiledPattern.compile("(a+)+").matches(input));
});

test("compiled patterns are immutable and reusable", () => {
    const pattern = CompiledPattern.compile("[a-c]+");
    assert.ok(Object.isFrozen(pattern));
    for (let i = 0; i < 100; i++) {
        assert.equal(pattern.matches("abc"), true);
        assert.equal(pattern.matches("abd"), false);
    }
});

test("Unicode 17.0.0 general categories come from the generated table", () => {
    assert.equal(UNICODE_VERSION, "17.0.0");
    assert.equal(categoryOf(0x41), "Lu");
    assert.equal(categoryOf(0x61), "Ll");
    assert.equal(categoryOf(0x30), "Nd");
    assert.equal(categoryOf(0x20), "Zs");
    assert.equal(categoryOf(0x0), "Cc");
    assert.equal(categoryOf(0xad), "Cf");
    assert.equal(categoryOf(0xe000), "Co");
    assert.equal(categoryOf(0x378), "Cn");
    assert.equal(categoryOf(0x10940), "Lo"); // SIDETIC LETTER N01, new in Unicode 17.0.0
    assert.equal(categoryOf(0xd800), "Cn"); // surrogates are omitted from the table
    assert.equal(categoryOf(0x10ffff), "Cn");
    assert.ok(CompiledPattern.compile("\\p{Lo}").matches("\u{10940}"));
    assert.ok(!CompiledPattern.compile("\\p{Cn}").matches("\u{10940}"));
});
