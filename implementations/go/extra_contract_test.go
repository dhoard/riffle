package riffle

import (
	"errors"
	"fmt"
	"strings"
	"testing"
)

func TestUnicodeValuesBomAndLineEndings(t *testing.T) {
	doc := mustParseOne(t, "emoji = \U0001F600 é\nbackslash = \\n\\t\\u0041\ntab = a\tb\n")
	if got, want := mustString(t, doc, "/emoji"), "\U0001F600 é"; got != want {
		t.Fatalf("unicode text %q want %q", got, want)
	}
	if got, want := mustString(t, doc, "/backslash"), `\n\t\u0041`; got != want {
		t.Fatalf("backslash text %q want %q", got, want)
	}
	if got, want := mustString(t, doc, "/tab"), "a\tb"; got != want {
		t.Fatalf("tab text %q want %q", got, want)
	}
	expectParseError(t, []byte("x = a\ufeffb\n"), "INVALID_CHARACTER", 1)
	expectParseError(t, []byte("x = a\x01b\n"), "INVALID_CHARACTER", 1)
	// Initial BOM ignored and CRLF normalized to LF.
	crlf := mustParseOne(t, "\ufeffa = x\r\nb [\r\n    = y\r\n]\r\n")
	lf := mustParseOne(t, "a = x\nb [\n    = y\n]\n")
	if !SemanticEqual(crlf, lf) {
		t.Fatal("CRLF + BOM document should equal LF document")
	}
	expectParseError(t, []byte("a = x\rb = y\n"), "INVALID_LINE_ENDING", 1)
}

func TestCommentsWhitespaceQuotedValuesAndHeredocIndent(t *testing.T) {
	doc := mustParseOne(t, "/#\nouter\n/#\ninner\n#/\n#/ text after closer keeps it open\n#/\na = 1\n# a comment line\nb = x # data\nc = // not a comment\nd = /* not a comment */\n")
	if mustString(t, doc, "/b") != "x # data" || mustString(t, doc, "/c") != "// not a comment" || mustString(t, doc, "/d") != "/* not a comment */" {
		t.Fatal("comment-like data mismatch")
	}
	expectParseError(t, []byte("/#\n/#\n#/\n"), "UNCLOSED_COMMENT", 1)
	if got := mustString(t, mustParseOne(t, "q = x\tb\n"), "/q"); got != "x\tb" {
		t.Fatalf("tab is data %q", got)
	}
	// Paired outer quotation marks are delimiters; interior quotation marks are literal.
	if got := mustString(t, mustParseOne(t, "q = \"He said \"hello\"\"\n"), "/q"); got != `He said "hello"` {
		t.Fatalf("paired value %q", got)
	}
	expectParseError(t, []byte("q \"abc\" trailing\n"), "MISSING_ENTRY_DELIMITER", 1)
	// Leading/trailing horizontal whitespace is stripped from bare single-line text.
	if got := mustString(t, mustParseOne(t, "spaced = \t  padded value\t \n"), "/spaced"); got != "padded value" {
		t.Fatalf("trimmed value %q", got)
	}

	heredocDoc := mustParseOne(t, "a < EOF\n    EOF1\n      deeper\n    EOF\nb <\tTab\n\ttabbed body\n\tTab\nc < EOF\n    line with trailing   \n\n    EOF\n")
	if got := mustString(t, heredocDoc, "/a"); got != "EOF1\n  deeper" {
		t.Fatalf("heredoc a %q", got)
	}
	if got := mustString(t, heredocDoc, "/b"); got != "tabbed body" {
		t.Fatalf("heredoc b %q", got)
	}
	if got := mustString(t, heredocDoc, "/c"); got != "line with trailing   \n" {
		t.Fatalf("heredoc c %q", got)
	}
	expectParseError(t, []byte("a < EOF\n  short\n    EOF\n"), "INVALID_INDENTATION", 2)
	expectParseError(t, []byte("a < EOF\n    body\n    EOF extra\n"), "UNTERMINATED_STRING", 1)
	expectParseError(t, []byte("a < EOF\n    body\x01\n    EOF\n"), "INVALID_CHARACTER", 2)
	expectParseError(t, []byte("a =<<EOF\n"), "INVALID_VALUE", 1)
	expectParseError(t, []byte("a =<< EOF\n    body\n    EOF\n"), "INVALID_VALUE", 1)
	expectParseError(t, []byte("a =< EOF\n    body\n    EOF\n"), "INVALID_VALUE", 1)
	expectParseError(t, []byte("a <EOF\n    body\n    EOF\n"), "INVALID_VALUE", 1)
	expectParseError(t, []byte("a << EOF\n    body\n    EOF\n"), "INVALID_VALUE", 1)
}

func TestTreeDepthAndMapOrderSemantics(t *testing.T) {
	cases := []struct {
		text  string
		depth int
	}{
		{"", 0},
		{"a {\n}\n", 1},
		{"a [\n]\n", 1},
		{"a {\nb = 1\n}\n", 1},
		{"a {\nb {\nc = 1\n}\n}\n", 2},
		{"a {\n    b {\n    }\n}\n", 2},
		{"a [\n    {\n    }\n]\n", 2},
		{"a [\n    {\n        b [\n            = x\n        ]\n    }\n]\n", 3},
	}
	for _, tc := range cases {
		if got := TreeDepth(mustParseOne(t, tc.text)); got != tc.depth {
			t.Fatalf("depth of %q: got %d want %d", tc.text, got, tc.depth)
		}
	}
	a, _ := NewMap(Entry{"a", NewString("1")}, Entry{"b", NewString("2")})
	b, _ := NewMap(Entry{"b", NewString("2")}, Entry{"a", NewString("1")})
	if !SemanticEqual(a, b) {
		t.Fatal("map equality ignores insertion order")
	}
	outA, _ := WriteOne(a)
	outB, _ := WriteOne(b)
	if string(outA) == string(outB) {
		t.Fatal("canonical output should preserve insertion order")
	}
	oa, _ := ParseOne(outA)
	ob, _ := ParseOne(outB)
	if !SemanticEqual(oa, ob) {
		t.Fatal("round-tripped order-differing maps should be equal")
	}
}

func TestSchemaRulesAndDisabledCombinations(t *testing.T) {
	base := `riffleSchema = 0.1.0
root {
    type = map
    keys {
        a {
            type = string
            optional = true
        }
        b {
            type = string
            optional = true
        }
        c {
            type = string
            optional = true
        }
    }
%s
}
`
	rules := []struct {
		rule    string
		valid   []string
		invalid []string
	}{
		{"rule = exactlyOne\nkeys [\n = a\n = b\n]", []string{"a = 1"}, []string{"", "a = 1\nb = 2"}},
		{"rule = atMostOne\nkeys [\n = a\n = b\n]", []string{"", "a = 1"}, []string{"a = 1\nb = 2"}},
		{"rule = allOrNone\nkeys [\n = a\n = b\n]", []string{"", "a = 1\nb = 2"}, []string{"a = 1"}},
		{"rule = requires\nkey = a\nkeys [\n = b\n = c\n]", []string{"", "a = 1\nb = 2\nc = 3"}, []string{"a = 1\nb = 2"}},
	}
	for _, tc := range rules {
		ruleMap := mustMap(t, []Entry{{"rule", NewString(tc.rule)}})
		_ = ruleMap
		// Build the schema text directly because the rule block indentation is fixed.
		text := fmt.Sprintf(base, "    rules [\n        {\n"+strings.ReplaceAll(tc.rule, "\n", "\n            ")+"\n        }\n    ]")
		s, err := LoadSchema([]byte(text))
		if err != nil {
			t.Fatalf("rule schema load: %v", err)
		}
		for _, input := range tc.valid {
			if p := s.Validate(mustParseOne(t, input)); len(p) != 0 {
				t.Fatalf("rule %q valid input %q got %v", tc.rule, input, p)
			}
		}
		for _, input := range tc.invalid {
			p := s.Validate(mustParseOne(t, input))
			if len(p) != 1 || p[0].Category != "RULE_VIOLATION" || p[0].Path() != "/" {
				t.Fatalf("rule %q invalid input %q got %v", tc.rule, input, p)
			}
		}
	}
	invalidSchemas := []struct {
		text string
		cat  string
		path string
	}{
		{fmt.Sprintf(base, "    rules [\n        {\n            rule = exactlyOne\n            keys [\n                = a\n            ]\n        }\n    ]"), "INVALID_RULE", "/root/rules[0]"},
		{fmt.Sprintf(base, "    rules [\n        {\n            rule = atMostOne\n            keys [\n                = a\n            ]\n        }\n    ]"), "INVALID_RULE", "/root/rules[0]"},
		{fmt.Sprintf(base, "    rules [\n        {\n            rule = requires\n            key = a\n            keys [\n                = z\n            ]\n        }\n    ]"), "INVALID_RULE", "/root/rules[0]"},
		{`riffleSchema = 0.1.0
root {
    type = map
    keys {
        a {
            type = string
            values [
                = x
            ]
            notBlank = true
        }
    }
}
`, "INVALID_CONSTRAINT", "/root/keys/a"},
		{`riffleSchema = 0.1.0
root {
    type = map
    keys {
        a {
            type = string
            values [
                = x
                = x
            ]
        }
    }
}
`, "INVALID_CONSTRAINT", "/root/keys/a"},
		{`riffleSchema = 0.1.0
root {
    type = integer
    minExclusive = true
}
`, "UNKNOWN_KEY", "/root/minExclusive"},
		{`riffleSchema = 0.1.0
root {
    type = decimal
    min = 1
    max = 1
    minExclusive = true
}
`, "INVALID_CONSTRAINT", "/root"},
		{`riffleSchema = 0.1.0
root {
    type = array
    unique = true
    uniqueKey = x
    items {
        type = any
    }
}
`, "INVALID_CONSTRAINT", "/root"},
		{`riffleSchema = 0.1.0
root {
    type = map
    keys {
        a {
            type = string
            optional = true
            default = x
        }
    }
}
root2 = 1
`, "UNKNOWN_KEY", "/root2"},
	}
	for _, tc := range invalidSchemas {
		_, err := LoadSchema([]byte(tc.text))
		var se *SchemaError
		if !errors.As(err, &se) {
			t.Fatalf("expected SchemaError %s, got %v", tc.cat, err)
		}
		found := false
		for _, p := range se.Problems {
			if p.Category == tc.cat && p.Path() == tc.path {
				found = true
			}
		}
		if !found {
			t.Fatalf("expected problem %s at %s, got %v", tc.cat, tc.path, se.Problems)
		}
	}
}

func TestSchemaReferencesCyclesAndDefaultsThroughRefs(t *testing.T) {
	// Non-consuming circular reference is rejected at the first ref site in document order.
	_, err := LoadSchema([]byte(`riffleSchema = 0.1.0
definitions {
    a {
        type = ref
        definition = b
    }
    b {
        type = ref
        definition = a
    }
}
root {
    type = map
    keys {
        loop {
            type = ref
            definition = a
            optional = true
        }
    }
}
`))
	var se *SchemaError
	if !errors.As(err, &se) || len(se.Problems) == 0 || se.Problems[0].Category != "CIRCULAR_DEFINITION" {
		t.Fatalf("circular reference: %v", err)
	}
	// Unknown definition target.
	_, err = LoadSchema([]byte("riffleSchema = 0.1.0\nroot {\n    type = ref\n    definition = missing\n}\n"))
	if !errors.As(err, &se) || se.Problems[0].Category != "UNKNOWN_DEFINITION" || se.Problems[0].Path() != "/root/type" {
		t.Fatalf("unknown definition: %v", err)
	}
	// Defaults travel through refs and kind unions.
	s := mustSchema(t, `riffleSchema = 0.1.0
definitions {
    item {
        type = map
        keys {
            name {
                type = string
            }
            tags {
                type = array
                optional = true
                default [
                    = default-tag
                ]
                items {
                    type = string
                }
            }
        }
    }
}
root {
    type = map
    keys {
        item {
            type = ref
            definition = item
            optional = true
            default {
                name = fallback
            }
        }
        choice {
            type = kindUnion
            string {
                type = string
            }
            null {
                type = null
            }
            optional = true
            default = text-default
        }
    }
}
`)
	input := mustParseOne(t, "choice ~\n")
	filled, err := s.ApplyDefaults(input)
	if err != nil {
		t.Fatal(err)
	}
	out, err := WriteOne(filled)
	if err != nil {
		t.Fatal(err)
	}
	want := "choice ~\nitem {\n    name = fallback\n    tags [\n        = default-tag\n    ]\n}\n"
	if string(out) != want {
		t.Fatalf("ref/union defaults:\ngot  %q\nwant %q", out, want)
	}
	if _, ok := input.Lookup("item"); ok {
		t.Fatal("input mutated")
	}
	// Invalid input yields problems and no filled tree.
	invalidInput := mustParseOne(t, "item {\n    name = x\n    tags [\n        ~\n    ]\n}\n")
	if _, err := s.ApplyDefaults(invalidInput); err == nil {
		t.Fatal("defaults should reject invalid input")
	} else {
		var ve *ValidationError
		if !errors.As(err, &ve) || len(ve.Problems) == 0 {
			t.Fatalf("expected ValidationError, got %v", err)
		}
	}
}

func TestEmptySchemaDefaultsCountTowardDepth(t *testing.T) {
	schemaText := "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        value {\n            type = map\n            optional = true\n            otherKeys {\n                type = map\n            }\n            default {\n                inner {\n                }\n            }\n        }\n    }\n}\n"
	schema, err := LoadSchema([]byte(schemaText))
	if err != nil {
		t.Fatal(err)
	}
	input := mustParseOne(t, "")
	filled, err := schema.ApplyDefaults(input, Options{MaxDepth: 2})
	if err != nil {
		t.Fatalf("nested empty default at depth 2 should fill: %v", err)
	}
	if TreeDepth(filled) != 2 {
		t.Fatalf("filled depth: got %d want 2", TreeDepth(filled))
	}
	if _, err := schema.ApplyDefaults(input, Options{MaxDepth: 1}); err == nil {
		t.Fatal("nested empty default should exceed depth 1")
	}
}

func TestParserDeterministicFuzzRoundTrip(t *testing.T) {
	seeds := []string{
		"a = value\nlist [\n    = one\n    {\n        k = v\n    }\n]\ntext < EOF\n    body\n    EOF\n",
		"# comment\n/##/\nx \"a\\nb\"\ny ~\nz {\n}\n",
	}
	alphabet := []byte("abcxyz0123 ~{}[]<>\"'#/\\\n\r\t\x00\x01\x7f\xff.:-+@")
	state := uint64(0x9E3779B97F4A7C15)
	next := func() uint64 {
		state ^= state << 7
		state ^= state >> 9
		state ^= state << 8
		return state
	}
	for iteration := 0; iteration < 300; iteration++ {
		data := []byte(seeds[iteration%len(seeds)])
		for m := 0; m < 3; m++ {
			op := next() % 5
			if len(data) == 0 {
				data = append(data, 'a')
			}
			pos := int(next() % uint64(len(data)))
			switch op {
			case 0:
				data = append(data[:pos], data[pos+1:]...)
			case 1:
				data = append(data[:pos], append([]byte{alphabet[next()%uint64(len(alphabet))]}, data[pos:]...)...)
			case 2:
				data[pos] = alphabet[next()%uint64(len(alphabet))]
			case 3:
				data = data[:pos]
			default:
				if len(data) > 1 {
					j := int(next() % uint64(len(data)))
					data[pos], data[j] = data[j], data[pos]
				}
			}
		}
		doc, err := ParseOne(data)
		if err != nil {
			var pe *ParseError
			if !errors.As(err, &pe) {
				t.Fatalf("non-ParseError: %T %v", err, err)
			}
			if pe.Category == "" || pe.Line < 1 {
				t.Fatalf("invalid error metadata: %+v", pe)
			}
			continue
		}
		out, err := WriteOne(doc)
		if err != nil {
			t.Fatalf("parsed document failed to write: %v", err)
		}
		reparsed, err := ParseOne(out)
		if err != nil || !SemanticEqual(doc, reparsed) {
			t.Fatalf("round trip failed for generated input %q", data)
		}
		again, err := WriteOne(reparsed)
		if err != nil || !equalBytes(out, again) {
			t.Fatalf("write not idempotent for %q", data)
		}
	}
}
