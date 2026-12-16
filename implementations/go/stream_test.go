package riffle

import (
	"errors"
	"testing"
)

func mustStream(t *testing.T, text string, opts ...Options) []Value {
	t.Helper()
	docs, err := Parse([]byte(text), opts...)
	if err != nil {
		t.Fatalf("parse failed: %v", err)
	}
	return docs
}

func TestStreamMarkersAndCanonicalOutput(t *testing.T) {
	if len(mustStream(t, "")) != 1 {
		t.Fatal("empty input must be one empty document")
	}
	docs := mustStream(t, "a = 1\n---\nb = 2\n")
	if len(docs) != 2 {
		t.Fatalf("expected 2 documents, got %d", len(docs))
	}
	out, err := Write(docs)
	if err != nil {
		t.Fatal(err)
	}
	if string(out) != "---\na = 1\n---\nb = 2\n" {
		t.Fatalf("unexpected canonical output %q", out)
	}
	docs = mustStream(t, "---\n---\na = 1\n")
	if len(docs) != 2 || len(docs[0].entries) != 0 || len(docs[1].entries) != 1 {
		t.Fatalf("unexpected leading empty documents")
	}
	docs = mustStream(t, "---\n---\n---\na = 1\n")
	if len(docs) != 3 {
		t.Fatalf("expected 3 documents, got %d", len(docs))
	}
	out, err = Write(docs)
	if err != nil {
		t.Fatal(err)
	}
	if string(out) != "---\n---\n---\na = 1\n" {
		t.Fatalf("unexpected canonical output %q", out)
	}
}

func TestStreamMarkersInContentAreNotSeparators(t *testing.T) {
	docs := mustStream(t, "t < EOF\n---\n    ---\nEOF\n/#\n---\n#/\n---\nx = 1\n")
	if len(docs) != 2 {
		t.Fatalf("expected 2 documents, got %d", len(docs))
	}
	text, _ := docs[0].Lookup("t")
	if text.str != "---\n    ---" {
		t.Fatalf("heredoc changed: %q", text.str)
	}
	literal := mustStream(t, "literal = ---\n")
	value, _ := literal[0].Lookup("literal")
	if value.str != "---" {
		t.Fatalf("literal changed: %q", value.str)
	}
}

func TestStreamUnexpectedSeparatorAndOrdering(t *testing.T) {
	for _, tc := range []struct {
		input    string
		category string
		line     int
	}{
		{"m {\n    ---\n}\n", "UNEXPECTED_SEPARATOR", 2},
		{"a [\n    ---\n]\n", "UNEXPECTED_SEPARATOR", 2},
		{"bad line\n---\na = 1\n", "MISSING_ENTRY_DELIMITER", 1},
		{"---\n\ufeffa = 1\n", "INVALID_CHARACTER", 2},
		{"---\na = 1\n---\nb = \xff\n", "INVALID_UTF8", 4},
	} {
		_, err := Parse([]byte(tc.input))
		var pe *ParseError
		if !errors.As(err, &pe) {
			t.Fatalf("%q: expected ParseError, got %v", tc.input, err)
		}
		if pe.Category != tc.category || pe.Line != tc.line {
			t.Fatalf("%q: got %s at line %d, want %s at line %d", tc.input, pe.Category, pe.Line, tc.category, tc.line)
		}
	}
}

func TestStreamStateIsPerDocument(t *testing.T) {
	docs := mustStream(t, "m {\n}\n---\nn {\n}\n", Options{MaxDepth: 1})
	if len(docs) != 2 {
		t.Fatal("depth must reset per document")
	}
	if _, err := Parse([]byte("m {\n    n {\n    }\n}\n---\na = 1\n"), Options{MaxDepth: 1}); err == nil {
		t.Fatal("depth limit must apply to each document")
	}
	if docs := mustStream(t, "a = 1\n---\na = 2\n"); len(docs) != 2 {
		t.Fatal("duplicate-key state must reset per document")
	}
}

func TestParseOneAndEmptyWrite(t *testing.T) {
	doc, err := ParseOne([]byte("a = 1\n"))
	if err != nil || len(doc.entries) != 1 {
		t.Fatalf("ParseOne failed: %v", err)
	}
	if _, err := ParseOne([]byte("a = 1\n---\nb = 2\n")); err == nil {
		t.Fatal("ParseOne must reject multiple documents")
	} else {
		var ce *DocumentCountError
		if !errors.As(err, &ce) || ce.Actual != 2 {
			t.Fatalf("expected DocumentCountError, got %v", err)
		}
	}
	if out, err := Write(nil); err == nil || len(out) != 0 {
		t.Fatal("writing an empty stream must be refused")
	}
}

func schemaFor(key, defaultValue string) *Schema {
	text := "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        " + key + " {\n            type = string\n        }\n"
	if defaultValue != "" {
		text += "        label {\n            type = string\n            optional = true\n            default = " + defaultValue + "\n        }\n"
	}
	text += "    }\n}\n"
	schema, err := LoadSchema([]byte(text))
	if err != nil {
		panic(err)
	}
	return schema
}

func TestStreamSchemaHelpers(t *testing.T) {
	a := schemaFor("a", "")
	b := schemaFor("b", "")
	docs := mustStream(t, "a = 1\n---\nb = 2\n")
	problems, err := ValidateDocuments(docs, []*Schema{a, b})
	if err != nil || len(problems) != 0 {
		t.Fatalf("positional validation failed: %v %v", problems, err)
	}
	problems, err = ValidateDocumentsWithSchema(docs, a)
	if err != nil || len(problems) == 0 {
		t.Fatal("uniform validation should report document 2")
	}
	for _, p := range problems {
		if p.Document != 1 {
			t.Fatalf("unexpected document index %d", p.Document)
		}
	}
	if _, err := ValidateDocuments(docs, []*Schema{a}); err == nil {
		t.Fatal("schema count mismatch must be a configuration error")
	}
	filled, err := ApplyDefaultsDocumentsWithSchema(mustStream(t, "a = 1\n---\na = 2\n"), schemaFor("a", "x"))
	if err != nil {
		t.Fatal(err)
	}
	for i, doc := range filled {
		label, ok := doc.Lookup("label")
		if !ok || label.str != "x" {
			t.Fatalf("document %d missing default", i)
		}
	}
	selector := func(index int, _ Value) *Schema {
		if index == 0 {
			return a
		}
		return b
	}
	problems, err = ValidateDocumentsWithSelector(docs, selector)
	if err != nil || len(problems) != 0 {
		t.Fatalf("selector validation failed: %v %v", problems, err)
	}
	filled, err = ApplyDefaultsDocumentsWithSelector(mustStream(t, "a = 1\n---\na = 2\n"), func(int, Value) *Schema { return schemaFor("a", "x") })
	if err != nil || len(filled) != 2 {
		t.Fatalf("selector defaults failed: %v", err)
	}
	if _, err := ValidateDocumentsWithSelector(docs, func(int, Value) *Schema { return nil }); err == nil {
		t.Fatal("a selector returning nil must be a configuration error")
	}
	_, err = ApplyDefaultsDocuments(mustStream(t, "a = 1\n---\nb = 2\n"), []*Schema{schemaFor("a", "x"), schemaFor("a", "x")})
	var se *StreamValidationError
	if !errors.As(err, &se) || len(se.Problems) == 0 || se.Problems[0].Document != 1 {
		t.Fatalf("expected document-indexed validation error, got %v", err)
	}
}
