package riffle

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

type langCase struct {
	id      string
	expect  string
	obj     map[string]any
	context string
}

func loadLanguageManifest(t *testing.T, suiteRoot string) []langCase {
	t.Helper()
	manifestPath := filepath.Join(suiteRoot, "manifest.json")
	data, err := os.ReadFile(manifestPath)
	if err != nil {
		t.Fatalf("missing language conformance manifest %s: %v", manifestPath, err)
	}
	root, err := readJSONObject(data, "language manifest")
	if err != nil {
		t.Fatal(err)
	}
	if err := checkFields(root, []string{"schemaVersion", "cases"}, []string{"description", "defaultEncoding", "defaultLineEndings"}, "language manifest"); err != nil {
		t.Fatal(err)
	}
	version, err := jsonInt(root["schemaVersion"], "schemaVersion")
	if err != nil || version != 1 {
		t.Fatalf("language manifest schemaVersion must be 1")
	}
	if enc, ok := root["defaultEncoding"]; ok && enc != "UTF-8" {
		t.Fatalf("language manifest defaultEncoding must be UTF-8")
	}
	if le, ok := root["defaultLineEndings"]; ok && le != "LF" {
		t.Fatalf("language manifest defaultLineEndings must be LF")
	}
	rawCases, err := jsonArray(root, "cases", "language manifest")
	if err != nil {
		t.Fatal(err)
	}
	if len(rawCases) == 0 {
		t.Fatal("language manifest has zero cases")
	}
	required := map[string][]string{
		"valid":                {"id", "expectation", "input", "expectedCanonical", "semantics"},
		"invalid":              {"id", "expectation", "input", "errorCategory", "errorLine"},
		"write":                {"id", "expectation", "tree", "expectedCanonical"},
		"write-invalid":        {"id", "expectation", "tree"},
		"path-valid":           {"id", "expectation", "path", "segments"},
		"path-invalid":         {"id", "expectation", "path", "error"},
		"stream-valid":         {"id", "expectation", "input", "expectedCanonical", "documents"},
		"stream-invalid":       {"id", "expectation", "input", "errorCategory", "errorLine"},
		"stream-write":         {"id", "expectation", "trees", "expectedCanonical"},
		"stream-write-invalid": {"id", "expectation", "trees"},
	}
	optional := map[string][]string{
		"valid":                {"accessors", "options", "encoding"},
		"invalid":              {"options", "encoding"},
		"write":                {"options"},
		"write-invalid":        {"options"},
		"path-valid":           {},
		"path-invalid":         {},
		"stream-valid":         {"options", "encoding"},
		"stream-invalid":       {"options", "encoding"},
		"stream-write":         {"options"},
		"stream-write-invalid": {"options"},
	}
	seen := map[string]bool{}
	var cases []langCase
	for i, raw := range rawCases {
		obj, ok := raw.(map[string]any)
		if !ok {
			t.Fatalf("language manifest case %d is not an object", i)
		}
		id, err := jsonString(obj, "id", fmt.Sprintf("case %d", i))
		if err != nil {
			t.Fatal(err)
		}
		if seen[id] {
			t.Fatalf("language manifest duplicates id %q", id)
		}
		seen[id] = true
		expect, err := jsonString(obj, "expectation", id)
		if err != nil {
			t.Fatal(err)
		}
		req, ok := required[expect]
		if !ok {
			t.Fatalf("%s: unknown expectation %q", id, expect)
		}
		if err := checkFields(obj, req, optional[expect], id); err != nil {
			t.Fatal(err)
		}
		if enc, ok := obj["encoding"]; ok {
			if enc != "UTF-8 with BOM" && enc != "invalid UTF-8" {
				t.Fatalf("%s: unknown encoding %v", id, enc)
			}
		}
		cases = append(cases, langCase{id: id, expect: expect, obj: obj, context: id})
	}
	return cases
}

// TestLanguageConformance runs every case of the shared language conformance manifest.
func TestLanguageConformance(t *testing.T) {
	root := repositoryRoot(t)
	suiteRoot := filepath.Join(root, "conformance")
	cases := loadLanguageManifest(t, suiteRoot)
	passed := 0
	counts := map[string]int{}
	var order []string
	for _, tc := range cases {
		tc := tc
		if _, seen := counts[tc.expect]; !seen {
			order = append(order, tc.expect)
		}
		counts[tc.expect]++
		if t.Run(tc.id, func(t *testing.T) {
			if err := runLanguageCase(suiteRoot, tc); err != nil {
				t.Fatal(err)
			}
		}) {
			passed++
		}
	}
	fmt.Printf("language conformance: %d/%d passed\n", passed, len(cases))
	for _, exp := range order {
		fmt.Printf("  %-16s %d\n", exp, counts[exp])
	}
	if len(cases) == 0 {
		t.Fatal("language conformance suite ran zero cases")
	}
}

func readInput(opts map[string]any, suiteRoot, rel string) ([]byte, error) {
	path, err := safeJoin(suiteRoot, rel)
	if err != nil {
		return nil, err
	}
	return os.ReadFile(path)
}

func parseOptionsFrom(tc langCase) (Options, error) {
	return parseCaseOptions(tc.obj)
}

func checkProblemList(got []Problem, raw any, context string) error {
	list, ok := raw.([]any)
	if !ok {
		return fmt.Errorf("%s: problems must be an array", context)
	}
	if len(got) != len(list) {
		return fmt.Errorf("%s: expected %d problems, got %d: %v", context, len(list), len(got), got)
	}
	for i, item := range list {
		obj, ok := item.(map[string]any)
		if !ok {
			return fmt.Errorf("%s: problem %d is not an object", context, i)
		}
		if err := checkFields(obj, []string{"category", "path", "line"}, nil, context); err != nil {
			return fmt.Errorf("%s: problem %d: %v", context, i, err)
		}
		category, _ := jsonString(obj, "category", context)
		path, _ := jsonString(obj, "path", context)
		line, err := jsonInt(obj["line"], context)
		if err != nil {
			return err
		}
		if got[i].Category != category || got[i].Path() != path || int64(got[i].Line) != line {
			return fmt.Errorf("%s: problem %d expected {%s %s %d}, got {%s %s %d}", context, i,
				category, path, line, got[i].Category, got[i].Path(), got[i].Line)
		}
	}
	return nil
}

func runLanguageCase(suiteRoot string, tc langCase) error {
	opts, err := parseOptionsFrom(tc)
	if err != nil {
		return err
	}
	switch tc.expect {
	case "valid":
		inputRel, err := jsonString(tc.obj, "input", tc.context)
		if err != nil {
			return err
		}
		input, err := readInput(tc.obj, suiteRoot, inputRel)
		if err != nil {
			return err
		}
		docs, err := Parse(input, opts)
		if err != nil {
			return fmt.Errorf("parse failed: %w", err)
		}
		if len(docs) != 1 {
			return fmt.Errorf("expected one document, got %d", len(docs))
		}
		doc := docs[0]
		expectedRel, err := jsonString(tc.obj, "expectedCanonical", tc.context)
		if err != nil {
			return err
		}
		expectedPath, err := safeJoin(suiteRoot, expectedRel)
		if err != nil {
			return err
		}
		expected, err := os.ReadFile(expectedPath)
		if err != nil {
			return err
		}
		actual, err := Write(docs, opts)
		if err != nil {
			return fmt.Errorf("write failed: %w", err)
		}
		if !equalBytes(actual, expected) {
			return fmt.Errorf("canonical bytes differ:\nexpected %q\ngot      %q", expected, actual)
		}
		reparsed, err := Parse(actual, opts)
		if err != nil {
			return fmt.Errorf("reparse failed: %w", err)
		}
		if len(reparsed) != 1 || !SemanticEqual(doc, reparsed[0]) {
			return fmt.Errorf("reparsed value is not semantically equal")
		}
		rewritten, err := Write(reparsed, opts)
		if err != nil {
			return fmt.Errorf("rewrite failed: %w", err)
		}
		if !equalBytes(rewritten, actual) {
			return fmt.Errorf("write is not byte-idempotent")
		}
		if raw, ok := tc.obj["semantics"]; ok {
			if err := checkSemantics(doc, raw, tc.context); err != nil {
				return err
			}
		}
		if raw, ok := tc.obj["accessors"]; ok {
			if err := checkAccessors(doc, raw, tc.context); err != nil {
				return err
			}
		}
		return nil
	case "invalid":
		inputRel, err := jsonString(tc.obj, "input", tc.context)
		if err != nil {
			return err
		}
		input, err := readInput(tc.obj, suiteRoot, inputRel)
		if err != nil {
			return err
		}
		_, parseErr := Parse(input, opts)
		if parseErr == nil {
			return fmt.Errorf("expected parse failure, document parsed")
		}
		var pe *ParseError
		if !errors.As(parseErr, &pe) {
			return fmt.Errorf("expected ParseError, got %T: %v", parseErr, parseErr)
		}
		expectedCategory, err := jsonString(tc.obj, "errorCategory", tc.context)
		if err != nil {
			return err
		}
		expectedLine, err := jsonInt(tc.obj["errorLine"], tc.context)
		if err != nil {
			return err
		}
		if pe.Category != expectedCategory || int64(pe.Line) != expectedLine {
			return fmt.Errorf("expected %s at line %d, got %s at line %d", expectedCategory, expectedLine, pe.Category, pe.Line)
		}
		return nil
	case "write":
		tree, err := buildTree(tc.obj["tree"], tc.context)
		if err != nil {
			return err
		}
		actual, err := Write([]Value{tree}, opts)
		if err != nil {
			return fmt.Errorf("write failed: %w", err)
		}
		expectedRel, err := jsonString(tc.obj, "expectedCanonical", tc.context)
		if err != nil {
			return err
		}
		expectedPath, err := safeJoin(suiteRoot, expectedRel)
		if err != nil {
			return err
		}
		expected, err := os.ReadFile(expectedPath)
		if err != nil {
			return err
		}
		if !equalBytes(actual, expected) {
			return fmt.Errorf("canonical bytes differ:\nexpected %q\ngot      %q", expected, actual)
		}
		reparsed, err := Parse(actual, opts)
		if err != nil {
			return fmt.Errorf("written output does not parse: %w", err)
		}
		if len(reparsed) != 1 || !SemanticEqual(reparsed[0], tree) {
			return fmt.Errorf("parsed written output does not equal the tree")
		}
		return nil
	case "write-invalid":
		tree, err := buildTree(tc.obj["tree"], tc.context)
		if err != nil {
			return fmt.Errorf("manifest tree malformed: %w", err)
		}
		out, writeErr := Write([]Value{tree}, opts)
		if writeErr == nil {
			return fmt.Errorf("expected refusal, wrote %q", out)
		}
		if len(out) != 0 {
			return fmt.Errorf("refused write produced output")
		}
		var we *WriteError
		if !errors.As(writeErr, &we) {
			return fmt.Errorf("expected WriteError, got %T", writeErr)
		}
		return nil
	case "stream-valid":
		inputRel, err := jsonString(tc.obj, "input", tc.context)
		if err != nil {
			return err
		}
		input, err := readInput(tc.obj, suiteRoot, inputRel)
		if err != nil {
			return err
		}
		docs, err := Parse(input, opts)
		if err != nil {
			return fmt.Errorf("parse failed: %w", err)
		}
		expectedDocs, err := jsonArray(tc.obj, "documents", tc.context)
		if err != nil {
			return err
		}
		if len(docs) != len(expectedDocs) {
			return fmt.Errorf("expected %d documents, got %d", len(expectedDocs), len(docs))
		}
		expectedRel, err := jsonString(tc.obj, "expectedCanonical", tc.context)
		if err != nil {
			return err
		}
		expectedPath, err := safeJoin(suiteRoot, expectedRel)
		if err != nil {
			return err
		}
		expected, err := os.ReadFile(expectedPath)
		if err != nil {
			return err
		}
		actual, err := Write(docs, opts)
		if err != nil {
			return fmt.Errorf("write failed: %w", err)
		}
		if !equalBytes(actual, expected) {
			return fmt.Errorf("canonical bytes differ:\nexpected %q\ngot      %q", expected, actual)
		}
		reparsed, err := Parse(actual, opts)
		if err != nil {
			return fmt.Errorf("reparse failed: %w", err)
		}
		if len(reparsed) != len(docs) {
			return fmt.Errorf("reparsed document count differs")
		}
		for i := range docs {
			if !SemanticEqual(docs[i], reparsed[i]) {
				return fmt.Errorf("reparsed document %d is not semantically equal", i)
			}
		}
		rewritten, err := Write(reparsed, opts)
		if err != nil {
			return fmt.Errorf("rewrite failed: %w", err)
		}
		if !equalBytes(rewritten, actual) {
			return fmt.Errorf("write is not byte-idempotent")
		}
		for i, raw := range expectedDocs {
			obj, ok := raw.(map[string]any)
			if !ok {
				return fmt.Errorf("documents[%d] is not an object", i)
			}
			if rawSem, ok := obj["semantics"]; ok {
				if err := checkSemantics(docs[i], rawSem, tc.context); err != nil {
					return err
				}
			}
			if rawAcc, ok := obj["accessors"]; ok {
				if err := checkAccessors(docs[i], rawAcc, tc.context); err != nil {
					return err
				}
			}
		}
		return nil
	case "stream-invalid":
		inputRel, err := jsonString(tc.obj, "input", tc.context)
		if err != nil {
			return err
		}
		input, err := readInput(tc.obj, suiteRoot, inputRel)
		if err != nil {
			return err
		}
		_, parseErr := Parse(input, opts)
		if parseErr == nil {
			return fmt.Errorf("expected parse failure, stream parsed")
		}
		var pe *ParseError
		if !errors.As(parseErr, &pe) {
			return fmt.Errorf("expected ParseError, got %T: %v", parseErr, parseErr)
		}
		expectedCategory, err := jsonString(tc.obj, "errorCategory", tc.context)
		if err != nil {
			return err
		}
		expectedLine, err := jsonInt(tc.obj["errorLine"], tc.context)
		if err != nil {
			return err
		}
		if pe.Category != expectedCategory || int64(pe.Line) != expectedLine {
			return fmt.Errorf("expected %s at line %d, got %s at line %d", expectedCategory, expectedLine, pe.Category, pe.Line)
		}
		return nil
	case "stream-write":
		rawTrees, err := jsonArray(tc.obj, "trees", tc.context)
		if err != nil {
			return err
		}
		trees := make([]Value, len(rawTrees))
		for i, raw := range rawTrees {
			tree, err := buildTree(raw, tc.context)
			if err != nil {
				return err
			}
			trees[i] = tree
		}
		actual, err := Write(trees, opts)
		if err != nil {
			return fmt.Errorf("write failed: %w", err)
		}
		expectedRel, err := jsonString(tc.obj, "expectedCanonical", tc.context)
		if err != nil {
			return err
		}
		expectedPath, err := safeJoin(suiteRoot, expectedRel)
		if err != nil {
			return err
		}
		expected, err := os.ReadFile(expectedPath)
		if err != nil {
			return err
		}
		if !equalBytes(actual, expected) {
			return fmt.Errorf("canonical bytes differ:\nexpected %q\ngot      %q", expected, actual)
		}
		reparsed, err := Parse(actual, opts)
		if err != nil {
			return fmt.Errorf("written output does not parse: %w", err)
		}
		if len(reparsed) != len(trees) {
			return fmt.Errorf("parsed written document count differs")
		}
		for i := range trees {
			if !SemanticEqual(reparsed[i], trees[i]) {
				return fmt.Errorf("parsed written document %d does not equal the tree", i)
			}
		}
		return nil
	case "stream-write-invalid":
		rawTrees, err := jsonArray(tc.obj, "trees", tc.context)
		if err != nil {
			return err
		}
		trees := make([]Value, len(rawTrees))
		for i, raw := range rawTrees {
			tree, err := buildTree(raw, tc.context)
			if err != nil {
				return fmt.Errorf("manifest tree malformed: %w", err)
			}
			trees[i] = tree
		}
		out, writeErr := Write(trees, opts)
		if writeErr == nil {
			return fmt.Errorf("expected refusal, wrote %q", out)
		}
		if len(out) != 0 {
			return fmt.Errorf("refused write produced output")
		}
		var we *WriteError
		if !errors.As(writeErr, &we) {
			return fmt.Errorf("expected WriteError, got %T", writeErr)
		}
		return nil
	case "path-valid":
		path, err := jsonString(tc.obj, "path", tc.context)
		if err != nil {
			return err
		}
		segments, err := ParsePath(path)
		if err != nil {
			return fmt.Errorf("parse path failed: %w", err)
		}
		expected, err := jsonArray(tc.obj, "segments", tc.context)
		if err != nil {
			return err
		}
		if len(segments) != len(expected) {
			return fmt.Errorf("expected %d segments, got %d", len(expected), len(segments))
		}
		for i, rawSeg := range expected {
			segObj, ok := rawSeg.(map[string]any)
			if !ok {
				return fmt.Errorf("segment %d is not an object", i)
			}
			if key, ok := segObj["key"]; ok {
				if len(segObj) != 1 {
					return fmt.Errorf("segment %d has extra fields", i)
				}
				keyStr, ok := key.(string)
				if !ok || segments[i].IsIndex || segments[i].Key != keyStr {
					return fmt.Errorf("segment %d expected key %q", i, keyStr)
				}
			} else if idx, ok := segObj["index"]; ok {
				if len(segObj) != 1 {
					return fmt.Errorf("segment %d has extra fields", i)
				}
				idxStr, ok := idx.(string)
				if !ok {
					return fmt.Errorf("segment %d index must be a string", i)
				}
				n, err := strconv.Atoi(idxStr)
				if err != nil || !segments[i].IsIndex || segments[i].Index != n {
					return fmt.Errorf("segment %d expected index %s", i, idxStr)
				}
			} else {
				return fmt.Errorf("segment %d has unknown fields", i)
			}
		}
		if rendered := RenderPath(LinkedPath(segments)); rendered != path {
			return fmt.Errorf("path rendered as %q, expected %q", rendered, path)
		}
		return nil
	case "path-invalid":
		path, err := jsonString(tc.obj, "path", tc.context)
		if err != nil {
			return err
		}
		expected, err := jsonString(tc.obj, "error", tc.context)
		if err != nil {
			return err
		}
		_, parseErr := ParsePath(path)
		if parseErr == nil {
			return fmt.Errorf("expected path error %s, path parsed", expected)
		}
		var ae *AccessError
		if !errors.As(parseErr, &ae) {
			return fmt.Errorf("expected AccessError, got %T", parseErr)
		}
		if ae.Category != expected {
			return fmt.Errorf("expected %s, got %s", expected, ae.Category)
		}
		return nil
	}
	return fmt.Errorf("unhandled expectation %q", tc.expect)
}

func resolveForAssertion(doc Value, path string) (Value, error) {
	return Get(doc, path)
}

func checkSemantics(doc Value, raw any, context string) error {
	list, ok := raw.([]any)
	if !ok {
		return fmt.Errorf("%s: semantics must be an array", context)
	}
	for i, item := range list {
		obj, ok := item.(map[string]any)
		if !ok {
			return fmt.Errorf("%s: semantics %d is not an object", context, i)
		}
		if err := checkFields(obj, []string{"path", "kind"}, []string{"value"}, fmt.Sprintf("%s semantics %d", context, i)); err != nil {
			return err
		}
		path, _ := jsonString(obj, "path", context)
		kind, _ := jsonString(obj, "kind", context)
		value, err := resolveForAssertion(doc, path)
		switch kind {
		case "string":
			expected, err2 := jsonString(obj, "value", context)
			if err2 != nil {
				return err2
			}
			if err != nil {
				return fmt.Errorf("%s: reading %s failed: %v", context, path, err)
			}
			if value.Kind() != KindString || value.String() != expected {
				return fmt.Errorf("%s: %s expected string %q", context, path, expected)
			}
		case "null":
			if err != nil || value.Kind() != KindNull {
				return fmt.Errorf("%s: %s expected explicit null (err=%v)", context, path, err)
			}
		case "map":
			if err != nil || value.Kind() != KindMap {
				return fmt.Errorf("%s: %s expected map (err=%v)", context, path, err)
			}
		case "array":
			if err != nil || value.Kind() != KindArray {
				return fmt.Errorf("%s: %s expected array (err=%v)", context, path, err)
			}
		case "missing":
			if err == nil {
				return fmt.Errorf("%s: %s expected missing, got %s", context, path, value.Kind())
			}
			var ae *AccessError
			if !errors.As(err, &ae) || ae.Category != "MISSING" {
				return fmt.Errorf("%s: %s expected MISSING, got %v", context, path, err)
			}
		default:
			return fmt.Errorf("%s: unknown semantic kind %q", context, kind)
		}
		if _, hasValue := obj["value"]; hasValue && kind != "string" {
			return fmt.Errorf("%s: semantic assertion has unexpected value field", context)
		}
	}
	return nil
}

func checkAccessors(doc Value, raw any, context string) error {
	list, ok := raw.([]any)
	if !ok {
		return fmt.Errorf("%s: accessors must be an array", context)
	}
	for i, item := range list {
		obj, ok := item.(map[string]any)
		if !ok {
			return fmt.Errorf("%s: accessor %d is not an object", context, i)
		}
		if err := checkFields(obj, []string{"path", "as"}, []string{"value", "error"}, fmt.Sprintf("%s accessor %d", context, i)); err != nil {
			return err
		}
		path, _ := jsonString(obj, "path", context)
		as, _ := jsonString(obj, "as", context)
		switch as {
		case "string", "integer32", "integer64", "decimal", "boolean", "map", "array", "null":
		default:
			return fmt.Errorf("%s: unknown accessor %q", context, as)
		}
		expectedErr, hasErr := obj["error"]
		expectedVal, hasVal := obj["value"]
		if hasErr && hasVal {
			return fmt.Errorf("%s: accessor has both error and value", context)
		}
		if hasErr {
			if _, ok := expectedErr.(string); !ok {
				return fmt.Errorf("%s: accessor error must be a string", context)
			}
		}
		if hasVal {
			if _, ok := expectedVal.(string); !ok {
				return fmt.Errorf("%s: accessor value must be a string", context)
			}
		}
		value, err := Get(doc, path)
		if err == nil {
			switch as {
			case "string":
				_, err = value.AsString()
			case "integer32":
				_, err = value.AsInt32()
			case "integer64":
				_, err = value.AsInt64()
			case "decimal":
				_, err = value.AsDecimal()
			case "boolean":
				_, err = value.AsBoolean()
			case "map":
				_, err = value.AsMap()
			case "array":
				_, err = value.AsArray()
			case "null":
				err = value.AsNull()
			}
		}
		if hasErr {
			want := expectedErr.(string)
			if err == nil {
				return fmt.Errorf("%s: expected access error %s, read succeeded", context, want)
			}
			var ae *AccessError
			if !errors.As(err, &ae) || ae.Category != want {
				return fmt.Errorf("%s: expected access error %s, got %v", context, want, err)
			}
			continue
		}
		if err != nil {
			return fmt.Errorf("%s: accessor failed: %v", context, err)
		}
		if hasVal {
			want := expectedVal.(string)
			var got string
			switch as {
			case "string":
				got, _ = value.AsString()
			case "integer32":
				n, _ := value.AsInt32()
				got = strconv.FormatInt(int64(n), 10)
			case "integer64":
				n, _ := value.AsInt64()
				got = strconv.FormatInt(n, 10)
			case "decimal":
				d, _ := value.AsDecimal()
				got = d.String()
			case "boolean":
				b, _ := value.AsBoolean()
				if b {
					got = "true"
				} else {
					got = "false"
				}
			default:
				return fmt.Errorf("%s: accessor %s does not take a value", context, as)
			}
			if got != want {
				return fmt.Errorf("%s: expected %q, got %q", context, want, got)
			}
		}
	}
	return nil
}

var _ = strings.TrimSpace
