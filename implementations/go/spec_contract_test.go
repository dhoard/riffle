package riffle

import (
	"errors"
	"strings"
	"testing"
)

func mustParseOne(t *testing.T, text string) Value {
	t.Helper()
	doc, err := ParseOne([]byte(text))
	if err != nil {
		t.Fatalf("parse failed: %v", err)
	}
	return doc
}

func expectParseError(t *testing.T, input []byte, category string, line int) {
	t.Helper()
	_, err := ParseOne(input)
	if err == nil {
		t.Fatalf("expected %s at line %d, document parsed", category, line)
	}
	var pe *ParseError
	if !errors.As(err, &pe) {
		t.Fatalf("expected ParseError, got %T: %v", err, err)
	}
	if pe.Category != category || pe.Line != line {
		t.Fatalf("expected %s at line %d, got %s at line %d (%s)", category, line, pe.Category, pe.Line, pe.Reason)
	}
}

func expectAccessError(t *testing.T, err error, category string) {
	t.Helper()
	if err == nil {
		t.Fatalf("expected access error %s, got nil", category)
	}
	var ae *AccessError
	if !errors.As(err, &ae) {
		t.Fatalf("expected AccessError, got %T: %v", err, err)
	}
	if ae.Category != category {
		t.Fatalf("expected %s, got %s (%s)", category, ae.Category, ae.Reason)
	}
}

func mustGet(t *testing.T, doc Value, path string) Value {
	t.Helper()
	v, err := Get(doc, path)
	if err != nil {
		t.Fatalf("get %s: %v", path, err)
	}
	return v
}

func mustString(t *testing.T, doc Value, path string) string {
	t.Helper()
	s, err := mustGet(t, doc, path).AsString()
	if err != nil {
		t.Fatalf("string %s: %v", path, err)
	}
	return s
}

const valid151 = `# blank string and literal strings
empty =
stringTrue = true
stringNull = null
stringTilde = ~
port = 8080
escapedPort = "8080"
quotedPort = ""8080""
literalAt = @scope/name

# key punctuation
# A quoted key is not valid: "dotted.key" = a=b is INVALID_KEY.
dotted.key = a=b
url = https://example.org/a#fragment
note = prod # primary

# explicit null and literal collections
nullable ~
emptyMap {
}
emptyArray [
]

# nested values and mixed array
complex {
    items [
        = text
        = 9000000000
        = 1.25
        ~
        {
            enabled = false
        }
        [
            = nested
        ]
    ]
}

# multiline heredoc
query < EOF
    SELECT *
      FROM users
    EOF

# block comment region: whole lines are ignored until the matching ` + "`#/`" + `
/#
disabled = 1
#/
`

func TestSpecSection151MeaningsAndRoundTrip(t *testing.T) {
	doc := mustParseOne(t, valid151)
	if got := mustString(t, doc, "/stringTrue"); got != "true" {
		t.Fatal(got)
	}
	b, err := mustGet(t, doc, "/stringTrue").AsBoolean()
	if err != nil || !b {
		t.Fatalf("boolean: %v %v", b, err)
	}
	if got := mustString(t, doc, "/stringNull"); got != "null" {
		t.Fatal(got)
	}
	nullable := mustGet(t, doc, "/nullable")
	if !IsNull(nullable) {
		t.Fatal("nullable not null")
	}
	if err := nullable.AsNull(); err != nil {
		t.Fatal(err)
	}
	if ok, err := Exists(doc, "/nullable"); err != nil || !ok {
		t.Fatal("explicit null should exist")
	}
	if got := mustString(t, doc, "/empty"); got != "" {
		t.Fatal(got)
	}
	if mustString(t, doc, "/port") != "8080" || mustString(t, doc, "/escapedPort") != "8080" {
		t.Fatal("port mismatch")
	}
	if got := mustString(t, doc, "/quotedPort"); got != `"8080"` {
		t.Fatal(got)
	}
	if got := mustString(t, doc, "/literalAt"); got != "@scope/name" {
		t.Fatal(got)
	}
	if got := mustString(t, doc, "/dotted.key"); got != "a=b" {
		t.Fatal(got)
	}
	if got := mustString(t, doc, "/note"); got != "prod # primary" {
		t.Fatal(got)
	}
	if got := mustString(t, doc, "/query"); got != "SELECT *\n  FROM users" {
		t.Fatal(got)
	}
	if _, err := Get(doc, "/disabled"); err != nil {
		expectAccessError(t, err, "MISSING")
	} else {
		t.Fatal("commented entry should be missing")
	}
	if n, err := mustGet(t, doc, "/complex/items[1]").AsInt64(); err != nil || n != 9000000000 {
		t.Fatalf("int64: %d %v", n, err)
	}
	if _, err := mustGet(t, doc, "/complex/items[1]").AsInt32(); err != nil {
		expectAccessError(t, err, "OUT_OF_RANGE")
	} else {
		t.Fatal("int32 overflow expected")
	}
	if d, err := mustGet(t, doc, "/complex/items[2]").AsDecimal(); err != nil || d.String() != "125E-2" {
		t.Fatalf("decimal: %v %v", d, err)
	}
	if !IsNull(mustGet(t, doc, "/complex/items[3]")) {
		t.Fatal("array null expected")
	}
	if got := mustString(t, doc, "/complex/items[4]/enabled"); got != "false" {
		t.Fatal(got)
	}
	if got := mustString(t, doc, "/complex/items[5][0]"); got != "nested" {
		t.Fatal(got)
	}

	out, err := WriteOne(doc)
	if err != nil {
		t.Fatal(err)
	}
	again, err := ParseOne(out)
	if err != nil {
		t.Fatal(err)
	}
	if !SemanticEqual(doc, again) {
		t.Fatal("round trip not semantically equal")
	}
	out2, err := WriteOne(again)
	if err != nil {
		t.Fatal(err)
	}
	if !equalBytes(out, out2) {
		t.Fatal("write not byte-idempotent")
	}
	text := string(out)
	if strings.Contains(text, `"dotted.key"`) || !strings.Contains(text, "dotted.key = a=b\n") {
		t.Fatal("dotted key should be bare canonically")
	}
	for _, want := range []string{"empty =\n", "nullable ~\n", "emptyMap {\n}\n", "emptyArray [\n]\n"} {
		if !strings.Contains(text, want) {
			t.Fatalf("missing canonical fragment %q", want)
		}
	}
}

func TestCanonicalExampleSection2(t *testing.T) {
	text := `schemaVersion = 1
provider = chatgpt
model = gpt-6-sol
transport = chatgpt-oauth
capabilities {
    tools = true
    streaming = true
    contextWindow = 272000
    maxOutputTokens = 128000
    reasoning [
        = none
        = low
        = medium
        = high
        = xhigh
        = max
    ]
    defaultReasoning = high
    tokenizer = heuristic
    replayRequirements [
        = chatgpt-oauth
    ]
}
options {
    chatgpt-oauth {
    }
}
`
	out, err := WriteOne(mustParseOne(t, text))
	if err != nil {
		t.Fatal(err)
	}
	if string(out) != text {
		t.Fatalf("canonical output differs:\n%s", out)
	}
}

func TestDepthLimitExamples(t *testing.T) {
	if _, err := ParseOne([]byte("a {\nb {\n}\n}\n"), Options{MaxDepth: 1}); err == nil {
		t.Fatal("expected depth limit rejection")
	} else {
		var pe *ParseError
		if !errors.As(err, &pe) || pe.Category != "RESOURCE_LIMIT_EXCEEDED" || pe.Line != 2 {
			t.Fatalf("unexpected depth error: %v", err)
		}
	}
	if _, err := ParseOne([]byte("a {\nb {\n}\n}\n"), Options{MaxDepth: 1}); err == nil {
		t.Fatal("nested empty collection should consume depth")
	}
	if _, err := ParseOne([]byte("a {\nb = x\n}\n"), Options{MaxDepth: 1}); err != nil {
		t.Fatalf("nested scalar at depth limit should be valid: %v", err)
	}
	if _, err := ParseOne([]byte("a {\n}\n"), Options{MaxDepth: 1}); err != nil {
		t.Fatalf("top-level empty collection at depth limit should be valid: %v", err)
	}
	if _, err := ParseOne([]byte("a [\n    {\n    }\n]\n"), Options{MaxDepth: 2}); err != nil {
		t.Fatalf("nested empty collection at depth 2 should be valid: %v", err)
	}
}

func TestPathTableAndFaults(t *testing.T) {
	valid := []struct {
		text     string
		segments []PathSegment
	}{
		{"/", nil},
		{"/server/host", []PathSegment{{Key: "server"}, {Key: "host"}}},
		{"/servers", []PathSegment{{Key: "servers"}}},
		{"/servers[0]", []PathSegment{{Key: "servers"}, {Index: 0, IsIndex: true}}},
		{"/servers[0]/host", []PathSegment{{Key: "servers"}, {Index: 0, IsIndex: true}, {Key: "host"}}},
		{"/matrix[0][1]", []PathSegment{{Key: "matrix"}, {Index: 0, IsIndex: true}, {Index: 1, IsIndex: true}}},
		{"/schema.version", []PathSegment{{Key: "schema.version"}}},
		{"/settings/0", []PathSegment{{Key: "settings"}, {Key: "0"}}},
		{"/settings[0]", []PathSegment{{Key: "settings"}, {Index: 0, IsIndex: true}}},
		{"/a..b", []PathSegment{{Key: "a..b"}}},
	}
	for _, tc := range valid {
		segs, err := ParsePath(tc.text)
		if err != nil {
			t.Fatalf("%s: %v", tc.text, err)
		}
		if len(segs) != len(tc.segments) {
			t.Fatalf("%s: segment count %d != %d", tc.text, len(segs), len(tc.segments))
		}
		for i := range segs {
			if segs[i] != tc.segments[i] {
				t.Fatalf("%s segment %d: %+v != %+v", tc.text, i, segs[i], tc.segments[i])
			}
		}
		if rendered := RenderPath(LinkedPath(segs)); rendered != tc.text {
			t.Fatalf("%s rendered as %s", tc.text, rendered)
		}
	}
	faults := map[string]string{
		"/a[2147483648]/b[01]": "OUT_OF_RANGE",
		"/a[01]/b[2147483648]": "INVALID_PATH",
		"":                     "INVALID_PATH",
		"/a/":                  "INVALID_PATH",
		"//a":                  "INVALID_PATH",
		"/a[-1]":               "INVALID_PATH",
		"/a[+1]":               "INVALID_PATH",
		"/a[1.0]":              "INVALID_PATH",
		"/a[ 0 ]":              "INVALID_PATH",
		"/server%20host":       "INVALID_PATH",
		"/server/host?x=1":     "INVALID_PATH",
		"/server/host#top":     "INVALID_PATH",
		"/servers/*":           "INVALID_PATH",
		"/.":                   "INVALID_PATH",
		"/..":                  "INVALID_PATH",
	}
	for text, category := range faults {
		_, err := ParsePath(text)
		expectAccessError(t, err, category)
	}
	if _, err := ParsePath("/a[2147483647]"); err != nil {
		t.Fatalf("max index should parse: %v", err)
	}
}

func TestWrongKindSegmentAndDiagnosticPaths(t *testing.T) {
	doc := mustParseOne(t, "servers [\n    = a\n]\n")
	_, err := Get(doc, "/servers/0")
	expectAccessError(t, err, "WRONG_KIND")
	_, err = Get(doc, "/servers[1]")
	expectAccessError(t, err, "MISSING")
	if got := RenderPath(&PathCell{Key: "display name"}); got != `/"display name"` {
		t.Fatal(got)
	}
	if got := RenderPath(&PathCell{Key: "a/b"}); got != `/"a/b"` {
		t.Fatal(got)
	}
	if got := RenderPath(&PathCell{Key: "a[b]"}); got != `/"a[b]"` {
		t.Fatal(got)
	}
	if got := RenderPath(&PathCell{Index: 0, IsIndex: true}); got != "/[0]" {
		t.Fatal(got)
	}
}

func TestDecimalNormalFormAndRejections(t *testing.T) {
	valid := map[string]string{
		"1.50": "15E-1", "8080": "808E1", "1e3": "1E3", "0": "0E0", "-0": "0E0",
		"0.000e99": "0E0", "12.5e-3": "125E-4", "10e2147483647": "1E2147483648",
		"1e-2147483647": "1E-2147483647", "0e99999999999999999999": "0E0",
	}
	for text, want := range valid {
		d, err := InterpretDecimal(text)
		if err != nil {
			t.Fatalf("%s: %v", text, err)
		}
		if d.String() != want {
			t.Fatalf("%s -> %s, want %s", text, d.String(), want)
		}
	}
	for _, text := range []string{"+5", "1_000", ".5", "1.", "01", "NaN", "Infinity", " 1", "1 ", "0x10", "1e", "1e+"} {
		_, err := InterpretDecimal(text)
		expectAccessError(t, err, "INVALID_FORMAT")
	}
	_, err := InterpretDecimal("1e2147483649")
	expectAccessError(t, err, "OUT_OF_RANGE")
	_, err = InterpretDecimal("1e-2147483648")
	expectAccessError(t, err, "OUT_OF_RANGE")
	_, err = InterpretDecimal("1e" + strings.Repeat("9", 10000))
	expectAccessError(t, err, "OUT_OF_RANGE")
}

func TestIntegerBoundsAndFormats(t *testing.T) {
	if n, err := InterpretInt64("-9223372036854775808"); err != nil || n != -9223372036854775808 {
		t.Fatalf("min int64: %d %v", n, err)
	}
	if n, err := InterpretInt64("9223372036854775807"); err != nil || n != 9223372036854775807 {
		t.Fatalf("max int64: %d %v", n, err)
	}
	for _, text := range []string{"9223372036854775808", "-9223372036854775809", strings.Repeat("1", 50)} {
		_, err := InterpretInt64(text)
		expectAccessError(t, err, "OUT_OF_RANGE")
	}
	if n, err := InterpretInt32("-2147483648"); err != nil || n != -2147483648 {
		t.Fatalf("min int32: %d %v", n, err)
	}
	for _, text := range []string{"12.0", "+1", "01", "", "-", "1_0", "\u0661"} {
		_, err := InterpretInt64(text)
		expectAccessError(t, err, "INVALID_FORMAT")
	}
	if b, err := InterpretBoolean("false"); err != nil || b {
		t.Fatal("false boolean")
	}
	for _, text := range []string{"True", "yes", "1", "TRUE"} {
		_, err := InterpretBoolean(text)
		expectAccessError(t, err, "INVALID_FORMAT")
	}
}

func TestWriterFormsRefusalsAndEmptyDocument(t *testing.T) {
	tree, err := NewMap(
		Entry{"a", NewString("")},
		Entry{"b", NewString(`"`)},
		Entry{"c", NewString("x\ny")},
		Entry{"d", NewString("#x")},
		Entry{"e", NewString("/#x")},
		Entry{"f", NewString(" lead")},
		Entry{"g", NewString("tab\there")},
		Entry{"h", NewString(" padded ")},
		Entry{"i", NewString(`"quoted"`)},
		Entry{"j", NewString("end\n")},
		Entry{"k", NewString("a\n\"\"\"\nb")},
		Entry{"l", NewString("  ")},
		Entry{"m", NewArray(NewString("#c"), mustMap(t, nil), NewArray(), NewString("plain"))},
		Entry{"n", NewString("\u2028\u0085")},
		Entry{"o", NewNull()},
	)
	if err != nil {
		t.Fatal(err)
	}
	expected := "a =\n" +
		"b = \"\n" +
		"c < EOF\n    x\n    y\n    EOF\n" +
		"d = #x\n" +
		"e = /#x\n" +
		"f = \" lead\"\n" +
		"g = tab\there\n" +
		"h = \" padded \"\n" +
		"i = \"\"quoted\"\"\n" +
		"j < EOF\n    end\n\n    EOF\n" +
		"k < EOF\n    a\n    \"\"\"\n    b\n    EOF\n" +
		"l = \"  \"\n" +
		"m [\n    = #c\n    {\n    }\n    [\n    ]\n    = plain\n]\n" +
		"n = \u2028\u0085\n" +
		"o ~\n"
	out, err := WriteOneText(tree)
	if err != nil {
		t.Fatal(err)
	}
	if out != expected {
		t.Fatalf("writer output differs:\n%q\n%q", out, expected)
	}
	again, err := ParseOne([]byte(out))
	if err != nil {
		t.Fatal(err)
	}
	if !SemanticEqual(again, tree) {
		t.Fatal("parsed output does not equal tree")
	}

	if _, err := WriteOne(NewArray(NewString("x"))); err == nil {
		t.Fatal("array root should be refused")
	}
	if bad, _ := NewMap(Entry{"bad key", NewString("x")}); func() bool { _, e := WriteOne(bad); return e == nil }() {
		t.Fatal("invalid key should be refused")
	}
	if bad, _ := NewMap(Entry{"a", NewString("x\x00y")}); func() bool { _, e := WriteOne(bad); return e == nil }() {
		t.Fatal("NUL should be refused")
	}
	for _, text := range []string{"a\rb", "a\x01b", "a\x7fb", "a\ufeffb", "a\nb\rc", "a\nb\x01c"} {
		if bad, _ := NewMap(Entry{"a", NewString(text)}); func() bool { _, e := WriteOne(bad); return e == nil }() {
			t.Fatalf("unrepresentable string %q should be refused", text)
		}
	}
	if _, err := NewMap(Entry{"a", NewString("1")}, Entry{"a", NewString("2")}); err == nil {
		t.Fatal("duplicate key should be refused")
	}
	deep, _ := NewMap(Entry{"a", mustMap(t, []Entry{{"b", mustMap(t, []Entry{{"c", NewString("x")}})}})})
	if _, err := WriteOne(deep, Options{MaxDepth: 2}); err != nil {
		t.Fatalf("depth 2 should be writable: %v", err)
	}
	if _, err := WriteOne(deep, Options{MaxDepth: 1}); err == nil {
		t.Fatal("depth 1 should refuse")
	}
	if _, err := WriteOne(mustMap(t, []Entry{{"a", mustMap(t, nil)}}), Options{MaxDepth: 1}); err != nil {
		t.Fatalf("top-level empty collection at depth limit should be writable: %v", err)
	}
	nestedEmpty, _ := NewMap(Entry{"a", mustMap(t, []Entry{{"b", mustMap(t, nil)}})})
	if _, err := WriteOne(nestedEmpty, Options{MaxDepth: 2}); err != nil {
		t.Fatalf("nested empty collection at depth 2 should be writable: %v", err)
	}
	if _, err := WriteOne(nestedEmpty, Options{MaxDepth: 1}); err == nil {
		t.Fatal("nested empty collection should count toward writer depth")
	}
	for _, text := range []string{"", "# only a comment\n\n"} {
		out, err := WriteOne(mustParseOne(t, text))
		if err != nil || len(out) != 0 {
			t.Fatalf("empty doc should write zero bytes: %v %q", err, out)
		}
	}
}

func mustMap(t *testing.T, entries []Entry) Value {
	t.Helper()
	if entries == nil {
		entries = []Entry{}
	}
	m, err := NewMap(entries...)
	if err != nil {
		t.Fatal(err)
	}
	return m
}

func TestParserErrorContractTable(t *testing.T) {
	cases := []struct {
		text     string
		category string
		line     int
	}{
		{"k", "MISSING_ENTRY_DELIMITER", 1},
		{"k value", "MISSING_ENTRY_DELIMITER", 1},
		{`k """`, "MISSING_ENTRY_DELIMITER", 1},
		{`"k" text = c`, "INVALID_KEY", 1},
		{`""" : x`, "MISSING_ENTRY_DELIMITER", 1},
		{"a b = c", "INVALID_KEY", 1},
		{"a b {", "INVALID_KEY", 1},
		{`"a b" []`, "INVALID_KEY", 1},
		{"= text", "INVALID_KEY", 1},
		{"{}", "INVALID_KEY", 1},
		{"[]", "INVALID_KEY", 1},
		{"@int 1 = a", "INVALID_KEY", 1},
		{"a.b = x\n\"a.b\" = y", "INVALID_KEY", 2},
		{"k= value", "MISSING_ENTRY_DELIMITER", 1},
		{"k=~", "MISSING_ENTRY_DELIMITER", 1},
		{"k~", "MISSING_ENTRY_DELIMITER", 1},
		{"k{", "MISSING_ENTRY_DELIMITER", 1},
		{"k[", "MISSING_ENTRY_DELIMITER", 1},
		{"k< EOF", "MISSING_ENTRY_DELIMITER", 1},
		{`k"text"`, "MISSING_ENTRY_DELIMITER", 1},
		{`"text"`, "MISSING_ENTRY_DELIMITER", 1},
		{"< EOF", "INVALID_KEY", 1},
		{"~", "INVALID_KEY", 1},
		{"x =~", "INVALID_VALUE", 1},
		{"x ={\n}", "INVALID_VALUE", 1},
		{"x =[\n]", "INVALID_VALUE", 1},
		{"x =< EOF\n    a\n    EOF", "INVALID_VALUE", 1},
		{"x <EOF\n    a\n    EOF", "INVALID_VALUE", 1},
		{"x << EOF\n    a\n    EOF", "INVALID_VALUE", 1},
		{"x [\n    =~\n]", "INVALID_VALUE", 2},
		{"x [\n    foo\n]", "INVALID_VALUE", 2},
		{"x [\n    name = value\n]", "INVALID_VALUE", 2},
		{`x "He said "hi""`, "MISSING_ENTRY_DELIMITER", 1},
		{`x "a" "b"`, "MISSING_ENTRY_DELIMITER", 1},
		{`x "abc\"`, "MISSING_ENTRY_DELIMITER", 1},
		{"x ~~", "TRAILING_TOKENS", 1},
		{`"key"= value`, "INVALID_KEY", 1},
		{"x =foo", "INVALID_VALUE", 1},
		{"x =+", "INVALID_VALUE", 1},
		{"x =<<EOF", "INVALID_VALUE", 1},
		{"x =<< EOF\n    body\n    EOF", "INVALID_VALUE", 1},
		{"x ==", "INVALID_VALUE", 1},
		{`x ="text"`, "INVALID_VALUE", 1},
		{"x =}", "INVALID_VALUE", 1},
		{"x =]", "INVALID_VALUE", 1},
		{"x { a = b }", "TRAILING_TOKENS", 1},
		{"x [ = a ]", "TRAILING_TOKENS", 1},
		{"x { }", "TRAILING_TOKENS", 1},
		{"x [ ]", "TRAILING_TOKENS", 1},
		{"x {}", "TRAILING_TOKENS", 1},
		{"x []", "TRAILING_TOKENS", 1},
		{"x {} y = 2", "TRAILING_TOKENS", 1},
		{"x {} # comment", "TRAILING_TOKENS", 1},
		{"x [\n    {}\n]\n", "TRAILING_TOKENS", 2},
		{`x "a" # comment`, "MISSING_ENTRY_DELIMITER", 1},
		{"x ~ # note", "TRAILING_TOKENS", 1},
		{"x ~x", "TRAILING_TOKENS", 1},
		{"x {} extra", "TRAILING_TOKENS", 1},
		{"x []x", "TRAILING_TOKENS", 1},
		{"x <", "INVALID_VALUE", 1},
		{"x < 1EOF", "INVALID_VALUE", 1},
		{`x < "EOF"`, "INVALID_VALUE", 1},
		{"x < A-B", "INVALID_VALUE", 1},
		{"x < -EOF", "INVALID_VALUE", 1},
		{"x < EOF extra", "TRAILING_TOKENS", 1},
		{"x < EOF # note", "TRAILING_TOKENS", 1},
		{"x < EOF\n  text", "UNTERMINATED_STRING", 1},
		{"x < EOF\ntext\n  EOF", "INVALID_INDENTATION", 2},
		{"x < EOF\n  a\n  EOF\u00a0", "UNTERMINATED_STRING", 1},
		{"x : value", "MISSING_ENTRY_DELIMITER", 1},
		{"x : {", "INVALID_KEY", 1},
		{"x : [", "INVALID_KEY", 1},
		{"x : value = y", "INVALID_KEY", 1},
		{"x [\n  = 1\n}", "MISMATCHED_CLOSER", 3},
		{"}", "UNEXPECTED_CLOSER", 1},
		{"} x", "UNEXPECTED_CLOSER", 1},
		{"x [\n  } x\n]", "MISMATCHED_CLOSER", 2},
		{"x {\n  y [\n", "UNCLOSED_COLLECTION", 2},
		{"x {", "UNCLOSED_COLLECTION", 1},
		{"x = a\nx = b", "DUPLICATE_KEY", 2},
		{"x = first\nx {", "DUPLICATE_KEY", 2},
		{"foo bar", "MISSING_ENTRY_DELIMITER", 1},
		{`"display name" = a`, "INVALID_KEY", 1},
		{`"" = a`, "INVALID_KEY", 1},
		{`".hidden" = a`, "INVALID_KEY", 1},
		{`x "abc`, "MISSING_ENTRY_DELIMITER", 1},
		{`x "bad\q"`, "MISSING_ENTRY_DELIMITER", 1},
		{`x "\u0000"`, "MISSING_ENTRY_DELIMITER", 1},
		{"x {\n y = z", "UNCLOSED_COLLECTION", 1},
		{"/#\n x = y", "UNCLOSED_COMMENT", 1},
		{"/#\n/#\n#/", "UNCLOSED_COMMENT", 1},
		{"x = a\x01b", "INVALID_CHARACTER", 1},
		{`x "a\q" junk`, "MISSING_ENTRY_DELIMITER", 1},
		{"x [\n    \"hello\"\n]", "INVALID_VALUE", 2},
		{"x = a\nx =@bad", "DUPLICATE_KEY", 2},
		{"# a\ufeffb", "INVALID_CHARACTER", 1},
		{"// comment", "MISSING_ENTRY_DELIMITER", 1},
		{"/* comment */", "MISSING_ENTRY_DELIMITER", 1},
	}
	for _, tc := range cases {
		expectParseError(t, []byte(tc.text), tc.category, tc.line)
	}
	// Host invalid UTF-8 is checked before syntax.
	expectParseError(t, []byte("k {\nserver {\n\xff\n"), "INVALID_UTF8", 3)
	// Lone carriage return and misplaced BOM precedence.
	expectParseError(t, []byte("x = 1\ry = 2\n"), "INVALID_LINE_ENDING", 1)
	expectParseError(t, []byte("x = 1\n\ufeffy = 2\n"), "INVALID_CHARACTER", 2)
}

func TestDiagnosticsDoNotEchoLegacyFragments(t *testing.T) {
	if got := mustString(t, mustParseOne(t, `k = ""{}""`), "/k"); got != `"{}"` {
		t.Fatal(got)
	}
	if got := mustString(t, mustParseOne(t, `k = "{}"`), "/k"); got != "{}" {
		t.Fatal(got)
	}
	for _, tc := range []struct {
		text     string
		category string
	}{
		{"k {secret}", "TRAILING_TOKENS"},
		{"k =xsecret", "INVALID_VALUE"},
		{`k "secret`, "MISSING_ENTRY_DELIMITER"},
		{`k "s\qsecret"`, "MISSING_ENTRY_DELIMITER"},
		{`k "a" secret`, "MISSING_ENTRY_DELIMITER"},
		{"k ~secret", "TRAILING_TOKENS"},
		{"k < secret-x", "INVALID_VALUE"},
		{"k =< secret", "INVALID_VALUE"},
		{"k = se\x01cret", "INVALID_CHARACTER"},
	} {
		_, err := ParseOne([]byte(tc.text))
		var pe *ParseError
		if !errors.As(err, &pe) || pe.Category != tc.category {
			t.Fatalf("unexpected error: %v", err)
		}
		if strings.Contains(pe.Reason, "secret") {
			t.Fatalf("diagnostic leaks input: %s", pe.Reason)
		}
	}
}

func TestNamedCollectionsAndLocations(t *testing.T) {
	text := "server {\n    host = localhost\n    tls {\n    }\n    protocols [\n        = http\n        = https\n    ]\n}\noptions {\n}\nplugins [\n]\nquoted.items [\n]\nvalues [\n    = name = value\n    = server {\n    = items []\n    = \"\"{}\"\"\n    = \"{}\"\n    {\n    }\n]\n"
	doc := mustParseOne(t, text)
	if got := mustString(t, doc, "/server/host"); got != "localhost" {
		t.Fatal(got)
	}
	if got := mustString(t, doc, "/server/protocols[1]"); got != "https" {
		t.Fatal(got)
	}
	if len(mustGet(t, doc, "/server/tls").Entries()) != 0 || len(mustGet(t, doc, "/options").Entries()) != 0 {
		t.Fatal("empty maps")
	}
	if len(mustGet(t, doc, "/plugins").Items()) != 0 || len(mustGet(t, doc, "/quoted.items").Items()) != 0 {
		t.Fatal("empty arrays")
	}
	for path, want := range map[string]string{
		"/values[0]": "name = value",
		"/values[1]": "server {",
		"/values[2]": "items []",
		"/values[3]": `"{}"`,
		"/values[4]": "{}",
	} {
		if got := mustString(t, doc, path); got != want {
			t.Fatalf("%s: %q", path, got)
		}
	}
	if len(mustGet(t, doc, "/values[5]").Entries()) != 0 {
		t.Fatal("empty map element")
	}
	out, err := WriteOne(doc)
	if err != nil {
		t.Fatal(err)
	}
	reparsed, err := ParseOne(out)
	if err != nil || !SemanticEqual(reparsed, doc) {
		t.Fatal("named collection round trip")
	}
	if strings.Contains(string(out), " : {") || strings.Contains(string(out), " : [") {
		t.Fatal("legacy syntax emitted")
	}

	located := mustParseOne(t, "server {\n    host = localhost\n}\nitems [\n]\nscalar = prefix { x = y }\n")
	server := mustGet(t, located, "/server")
	if server.Line() != 1 || server.Column() != 8 {
		t.Fatalf("server location %d:%d", server.Line(), server.Column())
	}
	host := mustGet(t, located, "/server/host")
	if host.Line() != 2 || host.Column() != 12 {
		t.Fatalf("host location %d:%d", host.Line(), host.Column())
	}
	items := mustGet(t, located, "/items")
	if items.Line() != 4 || items.Column() != 7 {
		t.Fatalf("items location %d:%d", items.Line(), items.Column())
	}
	if got := mustString(t, located, "/scalar"); got != "prefix { x = y }" {
		t.Fatal(got)
	}
}

func TestWriterCanonicalNamedCollections(t *testing.T) {
	tree, err := NewMap(
		Entry{"m", mustMap(t, []Entry{{"k", NewString("v")}})},
		Entry{"a", NewArray(NewString("x"))},
		Entry{"em", mustMap(t, nil)},
		Entry{"ea", NewArray()},
	)
	if err != nil {
		t.Fatal(err)
	}
	out, err := WriteOne(tree)
	if err != nil {
		t.Fatal(err)
	}
	want := "m {\n    k = v\n}\na [\n    = x\n]\nem {\n}\nea [\n]\n"
	if string(out) != want {
		t.Fatalf("got %q want %q", out, want)
	}
	reparsed, err := ParseOne(out)
	if err != nil || !SemanticEqual(reparsed, tree) {
		t.Fatal("round trip")
	}
}
