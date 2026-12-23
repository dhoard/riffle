package riffle

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

func nestedArrayInput(depth int) []byte {
	var b strings.Builder
	b.WriteString("a [\n")
	for i := 1; i < depth; i++ {
		b.WriteString("[\n")
	}
	for i := 0; i < depth; i++ {
		b.WriteString("]\n")
	}
	return []byte(b.String())
}

func deepArrayTree(depth int) Value {
	v := NewString("x")
	for i := 0; i < depth; i++ {
		v = NewArray(v)
	}
	m, err := NewMap(Entry{Key: "a", Value: v})
	if err != nil {
		panic(err)
	}
	return m
}

func TestPortableDepthLimit(t *testing.T) {
	if MaxDepthLimit != 256 {
		t.Fatalf("MaxDepthLimit = %d", MaxDepthLimit)
	}
	doc, err := ParseOne(nestedArrayInput(256))
	if err != nil {
		t.Fatalf("parse document at the limit: %v", err)
	}
	var path strings.Builder
	path.WriteString("/a")
	for i := 0; i < 255; i++ {
		path.WriteString("[0]")
	}
	if v, err := Get(doc, path.String()); err != nil || v.Kind() != KindArray {
		t.Fatalf("deep access: %v %v", v.Kind(), err)
	}
	out, err := WriteOne(doc)
	if err != nil {
		t.Fatalf("write at the limit: %v", err)
	}
	if reparsed := mustParseBytes(t, out); !SemanticEqual(doc, reparsed) {
		t.Fatal("round trip at the limit")
	}
	_, err = ParseOne(nestedArrayInput(257))
	var pe *ParseError
	if !errors.As(err, &pe) || pe.Category != "RESOURCE_LIMIT_EXCEEDED" || pe.Line != 257 {
		t.Fatalf("expected RESOURCE_LIMIT_EXCEEDED at line 257, got %v", err)
	}
	if _, err := ParseOne(nestedArrayInput(50), Options{MaxDepth: 10}); !errors.As(err, &pe) || pe.Category != "RESOURCE_LIMIT_EXCEEDED" {
		t.Fatalf("expected RESOURCE_LIMIT_EXCEEDED, got %v", err)
	}
	var we *WriteError
	if _, err := WriteOne(deepArrayTree(256)); err != nil {
		t.Fatalf("write tree at the limit: %v", err)
	}
	if _, err := WriteOne(deepArrayTree(257)); !errors.As(err, &we) || we.Category != "RESOURCE_LIMIT_EXCEEDED" {
		t.Fatalf("expected writer RESOURCE_LIMIT_EXCEEDED, got %v", err)
	}
}

func TestDepthLimitMayOnlyBeLowered(t *testing.T) {
	if _, err := ParseOne([]byte("a {\n}\n"), Options{MaxDepth: 256}); err != nil {
		t.Fatal(err)
	}
	doc := mustParseBytes(t, []byte("a = x\n"))
	for _, bad := range []int{257, -1} {
		var ce *ConfigurationError
		if _, err := ParseOne([]byte("a = x\n"), Options{MaxDepth: bad}); !errors.As(err, &ce) {
			t.Fatalf("parse MaxDepth %d: expected ConfigurationError, got %v", bad, err)
		}
		if _, err := WriteOne(doc, Options{MaxDepth: bad}); !errors.As(err, &ce) {
			t.Fatalf("write MaxDepth %d: expected ConfigurationError, got %v", bad, err)
		}
	}
}

func TestTreesBuiltInCodeTraversedWithoutRecursion(t *testing.T) {
	deep := deepArrayTree(200000)
	if !SemanticEqual(deep, deepArrayTree(200000)) {
		t.Fatal("deep trees should be equal")
	}
	if TreeDepth(deep) != 200000 {
		t.Fatalf("TreeDepth = %d", TreeDepth(deep))
	}
	var we *WriteError
	if _, err := WriteOne(deep); !errors.As(err, &we) || we.Category != "RESOURCE_LIMIT_EXCEEDED" {
		t.Fatalf("expected writer RESOURCE_LIMIT_EXCEEDED, got %v", err)
	}
}

func mustParseBytes(t *testing.T, data []byte) Value {
	t.Helper()
	v, err := ParseOne(data)
	if err != nil {
		t.Fatal(err)
	}
	return v
}

func TestPatternPathologicalNonBacktracking(t *testing.T) {
	p, err := CompilePattern("(a+)+b")
	if err != nil {
		t.Fatal(err)
	}
	subject := strings.Repeat("a", 100000)
	if p.FullMatch(subject) {
		t.Fatal("(a+)+b must not match a-only input")
	}
	if !p.FullMatch(subject + "b") {
		t.Fatal("(a+)+b should match with trailing b")
	}
}

func TestDecimalAndIntegerEdges(t *testing.T) {
	cases := []struct {
		text string
		want string
	}{
		{"1.50", "15E-1"},
		{"8080", "808E1"},
		{"1e3", "1E3"},
		{"-0.0", "0E0"},
		{"0e999999999999999999999999", "0E0"},
		{"1.0e2147483647", "1E2147483647"},
		{"1e2147483648", "1E2147483648"},
		{"1.000e-2147483647", "1E-2147483647"},
	}
	for _, tc := range cases {
		d, err := InterpretDecimal(tc.text)
		if err != nil {
			t.Fatalf("%s: %v", tc.text, err)
		}
		if d.String() != tc.want {
			t.Fatalf("%s normalized to %s, want %s", tc.text, d.String(), tc.want)
		}
	}
	if _, err := InterpretDecimal("1e2147483649"); err == nil {
		t.Fatal("exponent above range should fail")
	}
	if _, err := InterpretDecimal("1.0e-2147483648"); err == nil {
		t.Fatal("exponent below range should fail")
	}
	if _, err := InterpretDecimal("01"); err == nil {
		t.Fatal("leading zero decimal should be invalid")
	}
	if _, err := InterpretDecimal("1."); err == nil {
		t.Fatal("trailing dot decimal should be invalid")
	}
	a, _ := InterpretDecimal("1.0")
	b, _ := InterpretDecimal("1")
	if CompareDecimals(a, b) != 0 {
		t.Fatal("equivalent decimals should compare equal")
	}
	c, _ := InterpretDecimal("2")
	if CompareDecimals(a, c) >= 0 {
		t.Fatal("1 < 2 should hold")
	}
	// integer boundaries
	for _, txt := range []string{"0", "-0", "9223372036854775807", "-9223372036854775808"} {
		if _, err := InterpretInt64(txt); err != nil {
			t.Fatalf("valid int64 %s rejected: %v", txt, err)
		}
	}
	for _, txt := range []string{"+1", "01", "9223372036854775808", "-9223372036854775809", "1.0", "true"} {
		if _, err := InterpretInt64(txt); err == nil {
			t.Fatalf("invalid int64 %s accepted", txt)
		}
	}
	if _, err := InterpretInt32("2147483648"); err == nil {
		t.Fatal("int32 overflow should fail")
	}
}

func TestNullMissingAndTypedAccessors(t *testing.T) {
	doc, err := ParseOne([]byte("present ~\nvalue = 42\n"))
	if err != nil {
		t.Fatal(err)
	}
	v, err := Get(doc, "/present")
	if err != nil {
		t.Fatal(err)
	}
	if v.Kind() != KindNull {
		t.Fatal("present null should resolve as null")
	}
	if ok, err := Exists(doc, "/present"); err != nil || !ok {
		t.Fatal("explicit null exists")
	}
	if ok, err := Exists(doc, "/absent"); err != nil || ok {
		t.Fatal("absent member should not exist")
	}
	if _, ok, err := Find(doc, "/absent"); err != nil || ok {
		t.Fatal("find should suppress only missing")
	}
	if _, err := v.AsInt64(); err == nil {
		t.Fatal("null must not interpret as integer")
	} else {
		var ae *AccessError
		if !errors.As(err, &ae) || ae.Category != "WRONG_KIND" {
			t.Fatalf("expected WRONG_KIND, got %v", err)
		}
	}
	if _, err := Get(doc, "/present/x"); err == nil {
		t.Fatal("traversal through null should fail")
	} else {
		var ae *AccessError
		if !errors.As(err, &ae) || ae.Category != "WRONG_KIND" {
			t.Fatalf("expected WRONG_KIND, got %v", err)
		}
	}
	val, _ := Get(doc, "/value")
	if n, err := val.AsInt32(); err != nil || n != 42 {
		t.Fatalf("as int32: %d %v", n, err)
	}
}

func TestDiagnosticsSecrecy(t *testing.T) {
	schemaText := []byte("riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        secret {\n            type = string\n            maxLength = 3\n        }\n    }\n}\n")
	schema, err := LoadSchema(schemaText)
	if err != nil {
		t.Fatal(err)
	}
	secret := "SUPER_SECRET_VALUE_123"
	doc, err := ParseOne([]byte("secret = " + secret + "\n"))
	if err != nil {
		t.Fatal(err)
	}
	problems := schema.Validate(doc)
	if len(problems) != 1 || problems[0].Category != "INVALID_LENGTH" {
		t.Fatalf("unexpected problems: %v", problems)
	}
	if strings.Contains(problems[0].String(), secret) || strings.Contains(problems[0].Reason, secret) {
		t.Fatal("problem leaks scalar data")
	}
}

func TestConcurrentValidationAndImmutableDefaults(t *testing.T) {
	schemaText := []byte("riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        name {\n            type = string\n            optional = true\n            default = fallback\n        }\n        port {\n            type = integer\n            min = 1\n            max = 65535\n        }\n    }\n}\n")
	schema, err := LoadSchema(schemaText)
	if err != nil {
		t.Fatal(err)
	}
	input, err := ParseOne([]byte("port = 8080\n"))
	if err != nil {
		t.Fatal(err)
	}
	filled, err := schema.ApplyDefaults(input)
	if err != nil {
		t.Fatal(err)
	}
	nameVal, err := Get(filled, "/name")
	if err != nil || nameVal.String() != "fallback" {
		t.Fatalf("default not inserted: %v %v", nameVal, err)
	}
	if nameVal.Line() != 0 {
		t.Fatal("inserted default should have no source metadata")
	}
	if _, ok := input.Lookup("name"); ok {
		t.Fatal("input document was mutated by defaults")
	}
	filledAgain, err := schema.ApplyDefaults(filled)
	if err != nil {
		t.Fatal(err)
	}
	if !SemanticEqual(filled, filledAgain) {
		t.Fatal("applying defaults twice should be idempotent")
	}
	var wg sync.WaitGroup
	errs := make(chan error, 16)
	for i := 0; i < 16; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			bad, _ := ParseOne([]byte("port = 70000\n"))
			for j := 0; j < 50; j++ {
				if len(schema.Validate(bad)) != 1 {
					errs <- fmt.Errorf("unexpected validation result")
					return
				}
				if _, err := schema.ApplyDefaults(input); err != nil {
					errs <- err
					return
				}
			}
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Fatal(err)
	}
}

func TestManifestStrictHelpers(t *testing.T) {
	if err := checkFields(map[string]any{"id": "x"}, []string{"id"}, nil, "ctx"); err != nil {
		t.Fatal(err)
	}
	if err := checkFields(map[string]any{"unknown": 1}, []string{"id"}, nil, "ctx"); err == nil {
		t.Fatal("unknown field accepted")
	}
	if err := checkFields(map[string]any{}, []string{"id"}, nil, "ctx"); err == nil {
		t.Fatal("missing field accepted")
	}
	if _, err := safeJoin("/tmp", "../escape"); err == nil {
		t.Fatal("path traversal accepted")
	}
	if _, err := safeJoin("/tmp", "a/./b"); err == nil {
		t.Fatal("dot segment accepted")
	}
	if _, err := readJSONObject([]byte("not json"), "ctx"); err == nil {
		t.Fatal("bad JSON accepted")
	}
	if _, err := readJSONObject([]byte("[]"), "ctx"); err == nil {
		t.Fatal("non-object JSON accepted")
	}
}

func TestRunnerSelfTests(t *testing.T) {
	tmp := t.TempDir()
	write := func(rel, content string) {
		p := filepath.Join(tmp, rel)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("valid/a.riffle", "x = 1\n")
	write("canonical/a.riffle", "x = 2\n")
	write("invalid/a.riffle", "x = 1\n")
	write("schema/valid.riffle", "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = integer\n        }\n    }\n}\n")
	write("schema/bad.riffle", "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = integer\n        }\n        unknown = 1\n    }\n}\n")
	write("schema/document.riffle", "a = not-integer\nb = extra\n")

	langCaseObj := func(obj map[string]any) langCase {
		return langCase{id: "self", expect: obj["expectation"].(string), obj: obj, context: "self"}
	}
	if err := runLanguageCase(tmp, langCaseObj(map[string]any{
		"expectation": "valid", "input": "valid/a.riffle", "expectedCanonical": "canonical/a.riffle", "semantics": []any{},
	})); err == nil {
		t.Fatal("wrong canonical bytes were accepted")
	}
	if err := runLanguageCase(tmp, langCaseObj(map[string]any{
		"expectation": "invalid", "input": "invalid/a.riffle", "errorCategory": "DUPLICATE_KEY", "errorLine": float64(1),
	})); err == nil {
		t.Fatal("wrong invalid expectation was accepted")
	}
	if err := runLanguageCase(tmp, langCaseObj(map[string]any{
		"expectation": "path-valid", "path": "/a", "segments": []any{map[string]any{"key": "a"}},
	})); err != nil {
		t.Fatalf("valid path case rejected: %v", err)
	}
	if err := runLanguageCase(tmp, langCaseObj(map[string]any{
		"expectation": "path-invalid", "path": "/a", "error": "INVALID_PATH",
	})); err == nil {
		t.Fatal("valid path accepted as path-invalid")
	}

	// Schema runner: wrong problem ordering must fail.
	schemaCaseObj := func(obj map[string]any) schemaCase {
		return schemaCase{id: "self", expect: obj["expectation"].(string), obj: obj, context: "self"}
	}
	suiteRoot := filepath.Join(tmp, "schema")
	valid := map[string]any{"expectation": "schema-valid", "schema": "bad.riffle"}
	if err := runSchemaCase(t, suiteRoot, schemaCaseObj(valid)); err == nil {
		t.Fatal("invalid schema accepted as schema-valid")
	}
	docCase := map[string]any{
		"expectation": "document", "schema": "valid.riffle", "input": "document.riffle",
		"problems": []any{
			map[string]any{"category": "UNKNOWN_KEY", "path": "/b", "line": 2},
			map[string]any{"category": "INVALID_FORMAT", "path": "/a", "line": 1},
		},
	}
	_ = docCase
	mismatch := map[string]any{
		"expectation": "document", "schema": "valid.riffle", "input": "document.riffle",
		"problems": []any{
			map[string]any{"category": "UNKNOWN_KEY", "path": "/b", "line": 2},
		},
	}
	if err := runSchemaCase(t, suiteRoot, schemaCaseObj(mismatch)); err == nil {
		t.Fatal("wrong problem list was accepted")
	}
	if err := runSchemaCase(t, suiteRoot, schemaCaseObj(map[string]any{
		"expectation": "document", "schema": "valid.riffle", "input": "document.riffle",
		"problems": []any{
			map[string]any{"category": "INVALID_FORMAT", "path": "/a", "line": 1},
			map[string]any{"category": "UNKNOWN_KEY", "path": "/b", "line": 2},
		},
	})); err != nil {
		t.Fatalf("expected document problems rejected: %v", err)
	}
	// Reversed problem order must be rejected.
	if err := runSchemaCase(t, suiteRoot, schemaCaseObj(map[string]any{
		"expectation": "document", "schema": "valid.riffle", "input": "document.riffle",
		"problems": []any{
			map[string]any{"category": "UNKNOWN_KEY", "path": "/b", "line": 2},
			map[string]any{"category": "INVALID_FORMAT", "path": "/a", "line": 1},
		},
	})); err == nil {
		t.Fatal("reversed problem order accepted")
	}
}
