package riffle

import (
	"strings"
	"testing"
)

func TestPatternRejectedProfileTable(t *testing.T) {
	rejected := []string{
		`[\p{L}-z]`, "[a-c-e]", "[]", "[^]", "[z-a]", "a**", "a*?", "a{2}{3}", "*a", "(*)", "a|*",
		"a{1001}", "a{0,1001}", "a{1001,}", "a{00001001}", "a{3,2}", "a{,3}", "a{}", "a{1", "(a", "a)",
		`\d`, `\w`, `\s`, `\b`, `\A`, `\z`, "(?:a)", "(?=a)", "a+?", "a++", `\p{Cs}`, `\p{IsBasicLatin}`,
		`\p{L&}`, `\pL`, `\p{l}`, "[[]", "a]", "a}", "{", `\`, "[a", "[a-", `[\d]`,
	}
	for _, pattern := range rejected {
		if _, err := CompilePattern(pattern); err == nil {
			t.Fatalf("pattern %q should be rejected", pattern)
		} else if _, ok := err.(*PatternError); !ok {
			t.Fatalf("pattern %q: expected PatternError, got %T", pattern, err)
		}
	}
}

func TestPatternMatchingProfileTable(t *testing.T) {
	type row struct {
		pattern string
		matches []string
		non     []string
	}
	rows := []row{
		{"a{01}", []string{"a"}, []string{"", "aa"}},
		{"a{2,3}", []string{"aa", "aaa"}, []string{"a", "aaaa"}},
		{"a{2,}", []string{"aa", "aaaaa"}, []string{"a"}},
		{"a{0,1000}", []string{"", strings.Repeat("a", 1000)}, []string{strings.Repeat("a", 1001)}},
		{"https?://.+", []string{"http://x", "https://example.org"}, []string{"ftp://x", "http://"}},
		{"[A-Z_][A-Z0-9_]*", []string{"STAGE", "_X1"}, []string{"region", "lower_key", ""}},
		{".", []string{"a", "é", "\U0001F600"}, []string{"\n", "\r", "", "ab"}},
		{"[^a]", []string{"\n", "\r", "b"}, []string{"a", ""}},
		{"^abc$", []string{"abc"}, []string{"xabc", "abcx"}},
		{`\$`, []string{"$"}, []string{"", `\$`}},
		{"[$]", []string{"$"}, []string{"a"}},
		{"a|", []string{"a", ""}, []string{"b"}},
		{"()", []string{""}, []string{"a"}},
		{"[-]", []string{"-"}, []string{"a"}},
		{"[--]", []string{"-"}, []string{"a"}},
		{"[a-]", []string{"a", "-"}, []string{"b"}},
		{"[^-a]", []string{"b"}, []string{"-", "a"}},
		{"[\\-\\]\\[]", []string{"-", "]", "["}, []string{"a"}},
		{"[.]", []string{"."}, []string{"a"}},
		{"[a^]", []string{"a", "^"}, []string{"b"}},
		{`\p{Lu}+`, []string{"ABC", "É"}, []string{"aBC", ""}},
		{`\P{L}`, []string{"1", " "}, []string{"a"}},
		{`[\p{N}x]+`, []string{"12x3"}, []string{"y"}},
		{`\n\r\t`, []string{"\n\r\t"}, []string{"nrt"}},
		{"(a|b)*c", []string{"c", "ababc"}, []string{"abab", "abcx"}},
		{"a b", []string{"a b"}, []string{"ab"}},
		{"(a*)*", []string{"", "aaa"}, []string{"b"}},
		{"x(^a)?", []string{"x"}, []string{"xa"}},
		{"^*a", []string{"a"}, []string{"", "^a"}},
		{"a$+", []string{"a"}, []string{"", "a$"}},
	}
	for _, r := range rows {
		compiled, err := CompilePattern(r.pattern)
		if err != nil {
			t.Fatalf("pattern %q: %v", r.pattern, err)
		}
		for _, text := range r.matches {
			if !compiled.FullMatch(text) {
				t.Fatalf("pattern %q should match %q", r.pattern, text)
			}
		}
		for _, text := range r.non {
			if compiled.FullMatch(text) {
				t.Fatalf("pattern %q should not match %q", r.pattern, text)
			}
		}
	}
}

func TestPatternLimits(t *testing.T) {
	if _, err := CompilePattern("((a{1000}){1000}){1000}"); err == nil {
		t.Fatal("nested quantifier state limit should reject")
	}
	okPattern := strings.Repeat("(", 100) + "a" + strings.Repeat(")", 100)
	if _, err := CompilePattern(okPattern); err != nil {
		t.Fatalf("100 nested groups should compile: %v", err)
	}
	tooDeep := strings.Repeat("(", 101) + "a" + strings.Repeat(")", 101)
	if _, err := CompilePattern(tooDeep); err == nil {
		t.Fatal("101 nested groups should be rejected")
	}
}
