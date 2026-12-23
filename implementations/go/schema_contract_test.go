package riffle

import (
	"errors"
	"fmt"
	"strings"
	"testing"
)

const serviceSchema = `riffleSchema = 0.1.0
root {
    type = map
    keys {
        name {
            type = string
            notBlank = true
        }
        port {
            type = integer
            min = 1
            max = 65535
            optional = true
            default = 8080
        }
        command {
            type = string
            optional = true
        }
        url {
            type = string
            pattern = https?://.+
            optional = true
        }
        env {
            type = map
            optional = true
            keyPattern = [A-Z_][A-Z0-9_]*
            otherKeys {
                type = string
            }
        }
    }
    rules [
        {
            rule = atMostOne
            keys [
                = command
                = url
            ]
        }
    ]
}
`

const badService = `port = 0
url = https://example.org
command = run
env {
    region = eu
    lower_key = x
}
extra = 1
`

func mustSchema(t *testing.T, text string) *Schema {
	t.Helper()
	s, err := LoadSchema([]byte(text))
	if err != nil {
		t.Fatalf("load schema: %v", err)
	}
	return s
}

func problemTriples(problems []Problem) []string {
	out := make([]string, 0, len(problems))
	for _, p := range problems {
		out = append(out, fmt.Sprintf("%s %s %d", p.Category, p.Path(), p.Line))
	}
	return out
}

func validationProblemsOf(t *testing.T, s *Schema, text string) []Problem {
	t.Helper()
	return s.Validate(mustParseOne(t, text))
}

func TestSchemaServiceExamplesAndDefaults(t *testing.T) {
	s := mustSchema(t, serviceSchema)
	doc := mustParseOne(t, "name = gateway\nport = 8443\nurl = https://example.org/gateway\nenv {\n    STAGE = prod\n}\n")
	if problems := s.Validate(doc); len(problems) != 0 {
		t.Fatalf("valid service should validate: %v", problems)
	}
	got := problemTriples(validationProblemsOf(t, s, badService))
	want := []string{
		"OUT_OF_RANGE /port 1",
		"PATTERN_MISMATCH /env/region 5",
		"PATTERN_MISMATCH /env/lower_key 6",
		"UNKNOWN_KEY /extra 8",
		"MISSING /name 1",
		"RULE_VIOLATION / 1",
	}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("bad service problems:\n got %v\nwant %v", got, want)
	}
	if p := validationProblemsOf(t, s, "name = gateway"); len(p) != 0 {
		t.Fatal("minimal valid service rejected")
	}
	if p := validationProblemsOf(t, s, "name = gateway\nport = 70000"); len(p) != 1 || p[0].Category != "OUT_OF_RANGE" || p[0].Path() != "/port" {
		t.Fatal("port range")
	}
	if p := validationProblemsOf(t, s, "name = gateway\ncommand = run\nurl = https://x"); len(p) != 1 || p[0].Category != "RULE_VIOLATION" || p[0].Path() != "/" {
		t.Fatal("rule violation")
	}
	if p := validationProblemsOf(t, s, "name = gateway\nunknown = 1"); len(p) != 1 || p[0].Category != "UNKNOWN_KEY" || p[0].Path() != "/unknown" {
		t.Fatal("unknown key")
	}
	if p := validationProblemsOf(t, s, "name ="); len(p) != 1 || p[0].Category != "BLANK" || p[0].Path() != "/name" {
		t.Fatal("blank name")
	}
	filled, err := s.ApplyDefaults(mustParseOne(t, "name = gateway\n"))
	if err != nil {
		t.Fatal(err)
	}
	out, err := WriteOne(filled)
	if err != nil {
		t.Fatal(err)
	}
	if string(out) != "name = gateway\nport = 8080\n" {
		t.Fatalf("defaults output: %q", out)
	}
	filled2, err := s.ApplyDefaults(mustParseOne(t, "port = 1\nname = gateway\n"))
	if err != nil {
		t.Fatal(err)
	}
	out2, _ := WriteOne(filled2)
	if string(out2) != "port = 1\nname = gateway\n" {
		t.Fatalf("defaults should not reorder: %q", out2)
	}
}

func TestSchemaKindUnionTaggedUnionAndNull(t *testing.T) {
	kindUnion := mustSchema(t, `riffleSchema = 0.1.0
root {
    type = map
    keys {
        mode {
            type = kindUnion
            string {
                type = integer
            }
            map {
                type = map
            }
            array {
                type = array
                items {
                    type = any
                }
            }
            null {
                type = null
            }
        }
    }
}
`)
	for _, okText := range []string{"mode = 3", "mode {\n}", "mode ~"} {
		if p := validationProblemsOf(t, kindUnion, okText); len(p) != 0 {
			t.Fatalf("%s: %v", okText, p)
		}
	}
	if p := validationProblemsOf(t, kindUnion, "mode = 1.5"); len(p) != 1 || p[0].Category != "INVALID_FORMAT" || p[0].Path() != "/mode" {
		t.Fatalf("mode float: %v", p)
	}
	withoutNull := mustSchema(t, `riffleSchema = 0.1.0
root {
    type = map
    keys {
        mode {
            type = kindUnion
            string {
                type = string
            }
            map {
                type = map
            }
        }
    }
}
`)
	if p := validationProblemsOf(t, withoutNull, "mode ~"); len(p) != 1 || p[0].Category != "WRONG_KIND" || p[0].Path() != "/mode" {
		t.Fatalf("null without alternative: %v", p)
	}
	tagged := mustSchema(t, `riffleSchema = 0.1.0
root {
    type = map
    keys {
        shape {
            type = taggedUnion
            discriminator = kind
            cases {
                circle {
                    type = map
                    keys {
                        kind {
                            type = string
                        }
                    }
                }
            }
        }
    }
}
`)
	if p := validationProblemsOf(t, tagged, "shape ~"); len(p) != 1 || p[0].Category != "WRONG_KIND" || p[0].Path() != "/shape" {
		t.Fatalf("tagged null: %v", p)
	}
}

func TestSchemaNullDefaultsUniqueAndUniqueKey(t *testing.T) {
	schemaText := `riffleSchema = 0.1.0
root {
    type = map
    keys {
        n {
            type = null
            optional = true
            default ~
        }
        a {
            type = any
            optional = true
            default ~
        }
        s {
            type = string
            optional = true
        }
        one {
            type = kindUnion
            string {
                type = string
            }
            null {
                type = null
            }
            optional = true
        }
        list {
            type = array
            optional = true
            items {
                type = null
            }
            unique = true
        }
        members {
            type = array
            optional = true
            items {
                type = map
                keys {
                    id {
                        type = null
                        optional = true
                    }
                }
            }
            uniqueKey = id
        }
    }
}
`
	s := mustSchema(t, schemaText)
	if p := validationProblemsOf(t, s, "n ~\na ~\none = x\ns = hi\n"); len(p) != 0 {
		t.Fatal(p)
	}
	if p := validationProblemsOf(t, s, "one ~\n"); len(p) != 0 {
		t.Fatal(p)
	}
	if p := validationProblemsOf(t, s, "s ~\n"); len(p) != 1 || p[0].Category != "WRONG_KIND" || p[0].Path() != "/s" {
		t.Fatal(p)
	}
	if p := validationProblemsOf(t, s, "list [\n    ~\n    ~\n]"); len(p) != 1 || p[0].Category != "DUPLICATE" || p[0].Path() != "/list[1]" {
		t.Fatal(p)
	}
	if p := validationProblemsOf(t, s, "members [\n    {\n        id ~\n    }\n    {\n    }\n]"); len(p) != 0 {
		t.Fatal(p)
	}
	if p := validationProblemsOf(t, s, "members [\n    {\n        id ~\n    }\n    {\n        id ~\n    }\n    {\n    }\n]"); len(p) != 1 || p[0].Category != "DUPLICATE" || p[0].Path() != "/members[1]" {
		t.Fatal(p)
	}
	present := mustParseOne(t, "n ~\n")
	filled, err := s.ApplyDefaults(present)
	if err != nil {
		t.Fatal(err)
	}
	if !IsNull(mustGet(t, filled, "/n")) {
		t.Fatal("present null preserved")
	}
	if mustGet(t, filled, "/n").Line() != 1 {
		t.Fatal("explicit null metadata preserved")
	}
	if !IsNull(mustGet(t, filled, "/a")) {
		t.Fatal("null default inserted")
	}
	if mustGet(t, filled, "/a").Line() != 0 {
		t.Fatal("inserted default should have no location")
	}
	out, _ := WriteOne(filled)
	if string(out) != "n ~\na ~\n" {
		t.Fatalf("defaults output %q", out)
	}
	if _, ok := present.Lookup("a"); ok {
		t.Fatal("input mutated")
	}
}

func TestSchemaInvalidDocumentsTable(t *testing.T) {
	cases := []struct {
		text     string
		category string
		path     string
	}{
		{"root {\n    type = any\n}", "MISSING", "/riffleSchema"},
		{"riffleSchema = 2\nroot {\n    type = any\n}", "UNSUPPORTED_VERSION", "/riffleSchema"},
		{"riffleSchema = 0.1.0\nroot {\n    type = any\n}\nversion = 1", "UNKNOWN_KEY", "/version"},
		{"riffleSchema = 0.1.0\nroot {\n    type = string\n    minLength = -1\n}", "OUT_OF_RANGE", "/root/minLength"},
		{"riffleSchema = 0.1.0\nroot {\n    type = null\n}", "INVALID_ROOT", "/root"},
		{"riffleSchema = 0.1.0\nroot {\n    type = integer\n    minLength = 3\n}", "UNKNOWN_KEY", "/root/minLength"},
		{"riffleSchema = 0.1.0\nroot {\n    type = maps\n}", "NOT_ALLOWED", "/root/type"},
		{"riffleSchema = 0.1.0\nroot {\n    type = map\n    keyPattern = x\n}", "INVALID_CONSTRAINT", "/root"},
		{"riffleSchema = 0.1.0\nroot {\n    type = string\n    pattern = ([a-z]\n}", "INVALID_PATTERN", "/root/pattern"},
		{"riffleSchema = 0.1.0\ndefinitions {\n    unused {\n        type = any\n    }\n}\nroot {\n    type = map\n}", "UNUSED_DEFINITION", "/definitions/unused"},
		{"riffleSchema = 0.1.0\nroot {\n    type = integer\n    min = 1\n    max = 0\n}", "INVALID_CONSTRAINT", "/root"},
		{"riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = any\n            default = 1\n        }\n    }\n}", "INVALID_CONSTRAINT", "/root/keys/a"},
		{"riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = kindUnion\n            string {\n                type = string\n            }\n            null {\n                type = string\n            }\n        }\n    }\n}", "INVALID_CONSTRAINT", "/root/keys/a/null"},
		{"riffleSchema = 0.1.0\nroot {\n    type = string\n}", "INVALID_ROOT", "/root"},
		{"riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        s {\n            type = string\n            optional = true\n            default ~\n        }\n    }\n}", "INVALID_DEFAULT", "/root/keys/s/default"},
	}
	for _, tc := range cases {
		_, err := LoadSchema([]byte(tc.text))
		if err == nil {
			t.Fatalf("schema should fail: %s", tc.category)
		}
		var se *SchemaError
		if !errors.As(err, &se) {
			t.Fatalf("expected SchemaError, got %T: %v", err, err)
		}
		if len(se.Problems) != 1 || se.Problems[0].Category != tc.category || se.Problems[0].Path() != tc.path {
			t.Fatalf("%s: got %v, want single {%s %s}", tc.category, se.Problems, tc.category, tc.path)
		}
	}
}

func TestSchemaMemberOfNullRuleInvalid(t *testing.T) {
	_, err := LoadSchema([]byte(`riffleSchema = 0.1.0
root {
    type = map
    keys {
        k {
            type = null
        }
        arr {
            type = array
            items {
                type = null
            }
        }
    }
    rules [
        {
            rule = memberOf
            key = k
            array = arr
        }
    ]
}
`))
	var se *SchemaError
	if !errors.As(err, &se) || len(se.Problems) != 1 || se.Problems[0].Category != "INVALID_RULE" || se.Problems[0].Path() != "/root/rules[0]" {
		t.Fatalf("memberOf null rule: %v", err)
	}
	memberOf := mustSchema(t, `riffleSchema = 0.1.0
root {
    type = map
    keys {
        k {
            type = string
            optional = true
        }
        arr {
            type = array
            optional = true
            items {
                type = string
            }
        }
    }
    rules [
        {
            rule = memberOf
            key = k
            array = arr
        }
    ]
}
`)
	got := problemTriples(validationProblemsOf(t, memberOf, "k ~\narr [\n    = x\n]\n"))
	want := []string{"WRONG_KIND /k 1", "RULE_VIOLATION /k 1"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("got %v want %v", got, want)
	}
	got = problemTriples(validationProblemsOf(t, memberOf, "k ~\narr [\n    ~\n]\n"))
	want = []string{"WRONG_KIND /k 1", "WRONG_KIND /arr[0] 3"}
	if strings.Join(got, "|") != strings.Join(want, "|") {
		t.Fatalf("got %v want %v", got, want)
	}
}

func TestSchemaUniqueDecimalAndEmptyNullArrays(t *testing.T) {
	s := mustSchema(t, `riffleSchema = 0.1.0
root {
    type = map
    keys {
        values {
            type = array
            items {
                type = decimal
            }
            unique = true
        }
    }
}
`)
	if p := validationProblemsOf(t, s, "values [\n    = 1\n    = 1.0\n]"); len(p) != 1 || p[0].Category != "DUPLICATE" || p[0].Path() != "/values[1]" {
		t.Fatal(p)
	}
	if p := validationProblemsOf(t, s, "values [\n    = 1\n    = -0\n]"); len(p) != 0 {
		t.Fatal(p)
	}
	tree, err := NewMap(Entry{"list", NewArray(NewString(""), NewNull(), NewString("x"))})
	if err != nil {
		t.Fatal(err)
	}
	out, err := WriteOne(tree)
	if err != nil {
		t.Fatal(err)
	}
	if string(out) != "list [\n    =\n    ~\n    = x\n]\n" {
		t.Fatalf("output %q", out)
	}
	if !SemanticEqual(mustParseOne(t, string(out)), tree) {
		t.Fatal("round trip")
	}
}

func TestSchemaDeepRecursiveValidationAndDefaults(t *testing.T) {
	schemaText := `riffleSchema = 0.1.0
definitions {
    tree {
        type = map
        keys {
            name {
                type = string
            }
            tag {
                type = string
                optional = true
                default = leaf
            }
            children {
                type = array
                optional = true
                items {
                    type = ref
                    definition = tree
                }
            }
        }
    }
}
root {
    type = ref
    definition = tree
}
`
	s := mustSchema(t, schemaText)
	// Each level adds a map and an array; 1 + 2*127 = 255 stays within the portable limit.
	depth := 127
	var b strings.Builder
	b.WriteString("name = n\nchildren [\n")
	for i := 0; i < depth; i++ {
		b.WriteString("{\nname = n\nchildren [\n")
	}
	for i := 0; i < depth; i++ {
		b.WriteString("]\n}\n")
	}
	b.WriteString("]\n")
	doc := mustParseOne(t, b.String())
	if problems := s.Validate(doc); len(problems) != 0 {
		t.Fatalf("deep tree validation: %v", problems)
	}
	filled, err := s.ApplyDefaults(doc)
	if err != nil {
		t.Fatalf("deep defaults: %v", err)
	}
	node := filled
	for i := 0; i < depth; i++ {
		tag, ok := node.Lookup("tag")
		if !ok || mustStringValue(t, tag) != "leaf" {
			t.Fatalf("depth %d tag default missing", i)
		}
		children, _ := node.Lookup("children")
		items := children.Items()
		if len(items) != 1 {
			t.Fatalf("depth %d children", i)
		}
		node = items[0]
	}
	bad := mustParseOne(t, b.String()+"extra = 1\n")
	problems := s.Validate(bad)
	if len(problems) != 1 || problems[0].Category != "UNKNOWN_KEY" {
		t.Fatalf("deep extra: %v", problems)
	}

	// A tree built in code may be far deeper: validation still finishes without recursion, and a
	// filled result deeper than the limit is refused rather than returned.
	leaf, err := NewMap(Entry{Key: "name", Value: NewString("n")}, Entry{Key: "children", Value: NewArray()})
	if err != nil {
		t.Fatal(err)
	}
	deep := leaf
	for i := 0; i < 5000; i++ {
		deep, err = NewMap(Entry{Key: "name", Value: NewString("n")}, Entry{Key: "children", Value: NewArray(deep)})
		if err != nil {
			t.Fatal(err)
		}
	}
	if problems := s.Validate(deep); len(problems) != 0 {
		t.Fatalf("deep code-built validation: %v", problems)
	}
	var we *WriteError
	if _, err := s.ApplyDefaults(deep); !errors.As(err, &we) || we.Category != "RESOURCE_LIMIT_EXCEEDED" {
		t.Fatalf("expected RESOURCE_LIMIT_EXCEEDED, got %v", err)
	}
	var ce *ConfigurationError
	if _, err := s.ApplyDefaults(leaf, Options{MaxDepth: 257}); !errors.As(err, &ce) {
		t.Fatalf("expected ConfigurationError, got %v", err)
	}
}

func mustStringValue(t *testing.T, v Value) string {
	t.Helper()
	s, err := v.AsString()
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func TestSchemaDefaultsOnlyByExplicitOperation(t *testing.T) {
	s := mustSchema(t, serviceSchema)
	doc := mustParseOne(t, "name = gateway\n")
	if p := s.Validate(doc); len(p) != 0 {
		t.Fatal(p)
	}
	if _, ok := doc.Lookup("port"); ok {
		t.Fatal("validation inserted nothing")
	}
	filled, err := s.ApplyDefaults(doc)
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := doc.Lookup("port"); ok {
		t.Fatal("input unchanged")
	}
	out, _ := WriteOne(filled)
	if string(out) != "name = gateway\nport = 8080\n" {
		t.Fatalf("output %q", out)
	}
}

func TestSchemaDiagnosticsSecrecyService(t *testing.T) {
	s := mustSchema(t, serviceSchema)
	secret := "s3cr3t-value"
	doc := mustParseOne(t, "name = "+secret+"\nport = "+secret+"\nurl = "+secret+"\nenv {\n    lower"+strings.ReplaceAll(secret, "-", "_")+" = "+secret+"\n}\n")
	problems := s.Validate(doc)
	if len(problems) == 0 {
		t.Fatal("expected problems")
	}
	for _, p := range problems {
		if strings.Contains(p.Reason, secret) || strings.Contains(p.Category, secret) || strings.Contains(p.String(), secret) {
			t.Fatalf("problem leaks secret: %v", p)
		}
	}
}
