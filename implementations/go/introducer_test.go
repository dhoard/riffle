package riffle

import (
	"fmt"
	"math/rand"
	"strings"
	"testing"
)

func TestValueLocationsFollowTheIntroducer(t *testing.T) {
	doc := mustParseOne(t, "lit =   text\nempty =\nesc = \"x\"\nnil ~\nm {\n}\na [\n    ~\n]\nh < EOF\n    body\n    EOF\n")
	for path, want := range map[string][2]int{
		"/lit":   {1, 9},
		"/empty": {2, 8},
		"/esc":   {3, 7},
		"/nil":   {4, 5},
		"/m":     {5, 3},
		"/a":     {7, 3},
		"/a[0]":  {8, 5},
		"/h":     {10, 3},
	} {
		v := mustGet(t, doc, path)
		if v.Line() != want[0] || v.Column() != want[1] {
			t.Fatalf("%s at %d:%d, want %d:%d", path, v.Line(), v.Column(), want[0], want[1])
		}
	}
}

func TestBareAndQuotedSingleLineForms(t *testing.T) {
	doc := mustParseOne(t, "a = hello\nb = \"hello\"\nc = \"\"hello\"\"\nd = hello\"\ne = \"hello\n")
	if !SemanticEqual(mustGet(t, doc, "/a"), mustGet(t, doc, "/b")) {
		t.Fatal("bare and paired hello differ")
	}
	if got := mustString(t, doc, "/c"); got != `"hello"` {
		t.Fatalf("literal quotes %q", got)
	}
	if got := mustString(t, doc, "/d"); got != `hello"` {
		t.Fatalf("trailing quote %q", got)
	}
	if got := mustString(t, doc, "/e"); got != `"hello` {
		t.Fatalf("leading quote %q", got)
	}
}

func TestPairedQuotesAndLiteralBackslashes(t *testing.T) {
	expectParseError(t, []byte(`k "abc\"`), "MISSING_ENTRY_DELIMITER", 1)
	expectParseError(t, []byte(`k "a\"b" x`), "MISSING_ENTRY_DELIMITER", 1)
	if got := mustString(t, mustParseOne(t, `k = "abc\"`), "/k"); got != `abc\` {
		t.Fatalf("backslash at end %q", got)
	}
	if got := mustString(t, mustParseOne(t, `k = "a\"b"`), "/k"); got != `a\"b` {
		t.Fatalf("interior backslash quote %q", got)
	}
	if got := mustString(t, mustParseOne(t, `k = "\\"`), "/k"); got != `\\` {
		t.Fatalf("two backslashes %q", got)
	}
}

var roundTripAlphabet = append(strings.Split(" \t\"\\=~{}[]<>#/,:;'`$@!?*+-_.abcXYZ019", ""),
	"\n", "\u00a0", "\u0085", "\u2028", "\u00e9", "\U0001F600")

func randomText(rng *rand.Rand) string {
	var b strings.Builder
	for n := rng.Intn(12); n > 0; n-- {
		b.WriteString(roundTripAlphabet[rng.Intn(len(roundTripAlphabet))])
	}
	return b.String()
}

func randomValue(t *testing.T, rng *rand.Rand, depth int) Value {
	if depth > 3 || rng.Intn(2) == 0 {
		if rng.Intn(10) == 0 {
			return NewNull()
		}
		return NewString(randomText(rng))
	}
	if rng.Intn(2) == 0 {
		items := make([]Value, rng.Intn(4))
		for i := range items {
			items[i] = randomValue(t, rng, depth+1)
		}
		return NewArray(items...)
	}
	return randomMap(t, rng, depth+1)
}

func randomMap(t *testing.T, rng *rand.Rand, depth int) Value {
	entries := make([]Entry, rng.Intn(4))
	for i := range entries {
		entries[i] = Entry{Key: fmt.Sprintf("k%d", i), Value: randomValue(t, rng, depth)}
	}
	return mustMap(t, entries)
}

func TestSeededRoundTripOfPunctuationHeavyTrees(t *testing.T) {
	rng := rand.New(rand.NewSource(20261215))
	for i := 0; i < 500; i++ {
		tree := randomMap(t, rng, 0)
		out, err := WriteOne(tree)
		if err != nil {
			t.Fatal(err)
		}
		reparsed, err := ParseOne(out)
		if err != nil {
			t.Fatalf("case %d: %v\n%s", i, err, out)
		}
		if !SemanticEqual(reparsed, tree) {
			t.Fatalf("case %d: round trip changed the tree\n%s", i, out)
		}
		again, err := WriteOne(reparsed)
		if err != nil || string(again) != string(out) {
			t.Fatalf("case %d: not byte-idempotent", i)
		}
	}
}

func TestWriterRefusesUnrepresentableStrings(t *testing.T) {
	for _, text := range []string{"a\rb", "a\x01b", "a\x7fb", "a\ufeffb", "a\nb\rc", "a\nb\x01c"} {
		tree, err := NewMap(Entry{"k", NewString(text)})
		if err != nil {
			continue
		}
		if out, err := WriteOne(tree); err == nil {
			t.Fatalf("unrepresentable string %q was written as %q", text, out)
		}
	}
}
