package riffle

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

type schemaCase struct {
	id      string
	expect  string
	obj     map[string]any
	context string
}

func loadSchemaManifest(t *testing.T, suiteRoot string) []schemaCase {
	t.Helper()
	manifestPath := filepath.Join(suiteRoot, "manifest.json")
	data, err := os.ReadFile(manifestPath)
	if err != nil {
		t.Fatalf("missing schema conformance manifest %s: %v", manifestPath, err)
	}
	root, err := readJSONObject(data, "schema manifest")
	if err != nil {
		t.Fatal(err)
	}
	if err := checkFields(root, []string{"schemaVersion", "cases"}, nil, "schema manifest"); err != nil {
		t.Fatal(err)
	}
	version, err := jsonInt(root["schemaVersion"], "schemaVersion")
	if err != nil || version != 1 {
		t.Fatalf("schema manifest schemaVersion must be 1")
	}
	rawCases, err := jsonArray(root, "cases", "schema manifest")
	if err != nil {
		t.Fatal(err)
	}
	if len(rawCases) == 0 {
		t.Fatal("schema manifest has zero cases")
	}
	required := map[string][]string{
		"schema-valid":         {"id", "expectation", "schema"},
		"schema-invalid":       {"id", "expectation", "schema", "problems"},
		"document":             {"id", "expectation", "schema", "input", "problems"},
		"defaults":             {"id", "expectation", "schema", "input"},
		"pattern-valid":        {"id", "expectation", "pattern", "matches", "nonMatches"},
		"pattern-invalid":      {"id", "expectation", "pattern"},
		"stream-document":      {"id", "expectation", "input", "problems"},
		"stream-defaults":      {"id", "expectation", "input"},
		"stream-misconfigured": {"id", "expectation", "schemas", "input"},
	}
	optional := map[string][]string{
		"schema-valid":         {},
		"schema-invalid":       {},
		"document":             {},
		"defaults":             {"expectedCanonical", "problems"},
		"pattern-valid":        {},
		"pattern-invalid":      {},
		"stream-document":      {"schema", "schemas"},
		"stream-defaults":      {"schema", "schemas", "expectedCanonical", "problems"},
		"stream-misconfigured": {},
	}
	seen := map[string]bool{}
	var cases []schemaCase
	for i, raw := range rawCases {
		obj, ok := raw.(map[string]any)
		if !ok {
			t.Fatalf("schema manifest case %d is not an object", i)
		}
		id, err := jsonString(obj, "id", fmt.Sprintf("case %d", i))
		if err != nil {
			t.Fatal(err)
		}
		if seen[id] {
			t.Fatalf("schema manifest duplicates id %q", id)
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
		if expect == "defaults" || expect == "stream-defaults" {
			_, hasExpected := obj["expectedCanonical"]
			_, hasProblems := obj["problems"]
			if hasExpected == hasProblems {
				t.Fatalf("%s: %s needs exactly one of expectedCanonical or problems", id, expect)
			}
		}
		if expect == "stream-document" || expect == "stream-defaults" {
			_, hasSchema := obj["schema"]
			_, hasSchemas := obj["schemas"]
			if hasSchema == hasSchemas {
				t.Fatalf("%s: %s needs exactly one of schema or schemas", id, expect)
			}
		}
		cases = append(cases, schemaCase{id: id, expect: expect, obj: obj, context: id})
	}
	return cases
}

// TestSchemaConformance runs every case of the shared schema conformance manifest.
func TestSchemaConformance(t *testing.T) {
	root := repositoryRoot(t)
	suiteRoot := filepath.Join(root, "conformance", "schema")
	cases := loadSchemaManifest(t, suiteRoot)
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
			if err := runSchemaCase(t, suiteRoot, tc); err != nil {
				t.Fatal(err)
			}
		}) {
			passed++
		}
	}
	fmt.Printf("schema conformance: %d/%d passed\n", passed, len(cases))
	for _, exp := range order {
		fmt.Printf("  %-16s %d\n", exp, counts[exp])
	}
	if len(cases) == 0 {
		t.Fatal("schema conformance suite ran zero cases")
	}
}

func loadSchemaFixture(suiteRoot, rel string) (*Schema, error) {
	path, err := safeJoin(suiteRoot, rel)
	if err != nil {
		return nil, err
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return LoadSchema(data)
}

func schemaErrorProblems(err error) ([]Problem, bool) {
	var se *SchemaError
	if errors.As(err, &se) {
		return se.Problems, true
	}
	return nil, false
}

func validationErrorProblems(err error) ([]Problem, bool) {
	var ve *ValidationError
	if errors.As(err, &ve) {
		return ve.Problems, true
	}
	return nil, false
}

func harnessSchema(pattern string) (Value, error) {
	riffleSchema := NewString("0.1.0")
	valueNode, err := NewMap(
		Entry{Key: "type", Value: NewString("string")},
		Entry{Key: "pattern", Value: NewString(pattern)},
	)
	if err != nil {
		return Value{}, err
	}
	keysNode, err := NewMap(Entry{Key: "value", Value: valueNode})
	if err != nil {
		return Value{}, err
	}
	rootNode, err := NewMap(
		Entry{Key: "type", Value: NewString("map")},
		Entry{Key: "keys", Value: keysNode},
	)
	if err != nil {
		return Value{}, err
	}
	return NewMap(
		Entry{Key: "riffleSchema", Value: riffleSchema},
		Entry{Key: "root", Value: rootNode},
	)
}

func matchedDocument(text string) (Value, error) {
	return NewMap(Entry{Key: "value", Value: NewString(text)})
}

func runSchemaCase(t *testing.T, suiteRoot string, tc schemaCase) error {
	switch tc.expect {
	case "schema-valid":
		rel, err := jsonString(tc.obj, "schema", tc.context)
		if err != nil {
			return err
		}
		if _, err := loadSchemaFixture(suiteRoot, rel); err != nil {
			return fmt.Errorf("schema should load: %w", err)
		}
		return nil
	case "schema-invalid":
		rel, err := jsonString(tc.obj, "schema", tc.context)
		if err != nil {
			return err
		}
		_, err = loadSchemaFixture(suiteRoot, rel)
		if err == nil {
			return fmt.Errorf("schema should have been rejected")
		}
		problems, ok := schemaErrorProblems(err)
		if !ok {
			return fmt.Errorf("expected SchemaError, got %T: %v", err, err)
		}
		if err := checkProblemList(problems, tc.obj["problems"], tc.context); err != nil {
			return err
		}
		return nil
	case "document":
		schemaRel, err := jsonString(tc.obj, "schema", tc.context)
		if err != nil {
			return err
		}
		schema, err := loadSchemaFixture(suiteRoot, schemaRel)
		if err != nil {
			return fmt.Errorf("schema load failed: %w", err)
		}
		inputRel, err := jsonString(tc.obj, "input", tc.context)
		if err != nil {
			return err
		}
		inputPath, err := safeJoin(suiteRoot, inputRel)
		if err != nil {
			return err
		}
		data, err := os.ReadFile(inputPath)
		if err != nil {
			return err
		}
		doc, err := ParseOne(data)
		if err != nil {
			return fmt.Errorf("input parse failed: %w", err)
		}
		problems := schema.Validate(doc)
		if err := checkProblemList(problems, tc.obj["problems"], tc.context); err != nil {
			return err
		}
		return nil
	case "defaults":
		schemaRel, err := jsonString(tc.obj, "schema", tc.context)
		if err != nil {
			return err
		}
		schema, err := loadSchemaFixture(suiteRoot, schemaRel)
		if err != nil {
			return fmt.Errorf("schema load failed: %w", err)
		}
		inputRel, err := jsonString(tc.obj, "input", tc.context)
		if err != nil {
			return err
		}
		inputPath, err := safeJoin(suiteRoot, inputRel)
		if err != nil {
			return err
		}
		data, err := os.ReadFile(inputPath)
		if err != nil {
			return err
		}
		doc, err := ParseOne(data)
		if err != nil {
			return fmt.Errorf("input parse failed: %w", err)
		}
		result, applyErr := schema.ApplyDefaults(doc)
		if _, hasExpected := tc.obj["expectedCanonical"]; hasExpected {
			if applyErr != nil {
				return fmt.Errorf("defaults failed: %w", applyErr)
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
			actual, err := Write([]Value{result})
			if err != nil {
				return fmt.Errorf("write failed: %w", err)
			}
			if !equalBytes(actual, expected) {
				return fmt.Errorf("defaults canonical bytes differ:\nexpected %q\ngot      %q", expected, actual)
			}
			return nil
		}
		if applyErr == nil {
			return fmt.Errorf("defaults should have reported problems")
		}
		problems, ok := validationErrorProblems(applyErr)
		if !ok {
			return fmt.Errorf("expected ValidationError, got %T: %v", applyErr, applyErr)
		}
		if err := checkProblemList(problems, tc.obj["problems"], tc.context); err != nil {
			return err
		}
		return nil
	case "stream-document":
		documents, schemas, err := streamFixtures(suiteRoot, tc)
		if err != nil {
			return err
		}
		problems, err := ValidateDocuments(documents, schemas)
		if err != nil {
			return fmt.Errorf("stream validation failed: %w", err)
		}
		return checkStreamProblemList(problems, tc.obj["problems"], tc.context)
	case "stream-defaults":
		documents, schemas, err := streamFixtures(suiteRoot, tc)
		if err != nil {
			return err
		}
		result, applyErr := ApplyDefaultsDocuments(documents, schemas)
		if _, hasExpected := tc.obj["expectedCanonical"]; hasExpected {
			if applyErr != nil {
				return fmt.Errorf("stream defaults failed: %w", applyErr)
			}
			expected, err := readSuiteFile(suiteRoot, tc, "expectedCanonical")
			if err != nil {
				return err
			}
			actual, err := Write(result)
			if err != nil {
				return fmt.Errorf("write failed: %w", err)
			}
			if !equalBytes(actual, expected) {
				return fmt.Errorf("stream defaults canonical bytes differ:\nexpected %q\ngot      %q", expected, actual)
			}
			return nil
		}
		var sve *StreamValidationError
		if !errors.As(applyErr, &sve) {
			return fmt.Errorf("expected StreamValidationError, got %T: %v", applyErr, applyErr)
		}
		if result != nil {
			return fmt.Errorf("stream defaults returned documents despite problems")
		}
		return checkStreamProblemList(sve.Problems, tc.obj["problems"], tc.context)
	case "stream-misconfigured":
		documents, schemas, err := streamFixtures(suiteRoot, tc)
		if err != nil {
			return err
		}
		_, err = ValidateDocuments(documents, schemas)
		var ce *ConfigurationError
		if !errors.As(err, &ce) {
			return fmt.Errorf("expected ConfigurationError, got %v", err)
		}
		return nil
	case "pattern-valid":
		pattern, err := jsonString(tc.obj, "pattern", tc.context)
		if err != nil {
			return err
		}
		schemaDoc, err := harnessSchema(pattern)
		if err != nil {
			return err
		}
		schema, err := LoadSchemaDocument(schemaDoc)
		if err != nil {
			return fmt.Errorf("pattern should be valid: %w", err)
		}
		matches, err := jsonArray(tc.obj, "matches", tc.context)
		if err != nil {
			return err
		}
		for _, raw := range matches {
			text, ok := raw.(string)
			if !ok {
				return fmt.Errorf("match text must be a string")
			}
			doc, err := matchedDocument(text)
			if err != nil {
				return err
			}
			if problems := schema.Validate(doc); len(problems) != 0 {
				return fmt.Errorf("expected match for %q, got problems %v", text, problems)
			}
		}
		nonMatches, err := jsonArray(tc.obj, "nonMatches", tc.context)
		if err != nil {
			return err
		}
		for _, raw := range nonMatches {
			text, ok := raw.(string)
			if !ok {
				return fmt.Errorf("nonMatch text must be a string")
			}
			doc, err := matchedDocument(text)
			if err != nil {
				return err
			}
			problems := schema.Validate(doc)
			if len(problems) != 1 || problems[0].Category != "PATTERN_MISMATCH" || problems[0].Path() != "/value" {
				return fmt.Errorf("expected PATTERN_MISMATCH at /value for %q, got %v", text, problems)
			}
		}
		return nil
	case "pattern-invalid":
		pattern, err := jsonString(tc.obj, "pattern", tc.context)
		if err != nil {
			return err
		}
		schemaDoc, err := harnessSchema(pattern)
		if err != nil {
			return err
		}
		_, loadErr := LoadSchemaDocument(schemaDoc)
		if loadErr == nil {
			return fmt.Errorf("pattern should have been rejected")
		}
		problems, ok := schemaErrorProblems(loadErr)
		if !ok {
			return fmt.Errorf("expected SchemaError, got %T: %v", loadErr, loadErr)
		}
		if len(problems) != 1 || problems[0].Category != "INVALID_PATTERN" || problems[0].Path() != "/root/keys/value/pattern" {
			return fmt.Errorf("expected single INVALID_PATTERN at /root/keys/value/pattern, got %v", problems)
		}
		return nil
	}
	return fmt.Errorf("unhandled expectation %q", tc.expect)
}

func TestEmbeddedMetaSchemaMatchesPublishedCopy(t *testing.T) {
	root := repositoryRoot(t)
	published, err := os.ReadFile(filepath.Join(root, "conformance", "schema", "meta-schema.riffle"))
	if err != nil {
		t.Fatal(err)
	}
	if !equalBytes(MetaSchema(), published) {
		t.Fatal("embedded meta-schema differs from conformance/schema/meta-schema.riffle")
	}
	rootLicense, err := os.ReadFile(filepath.Join(root, "LICENSE"))
	if err != nil {
		t.Fatal(err)
	}
	packageLicense, err := os.ReadFile("LICENSE")
	if err != nil {
		t.Fatal(err)
	}
	if !equalBytes(rootLicense, packageLicense) {
		t.Fatal("package LICENSE differs from root LICENSE")
	}
	schema, err := LoadSchema(MetaSchema())
	if err != nil {
		t.Fatalf("meta-schema does not load: %v", err)
	}
	doc, err := ParseOne(MetaSchema())
	if err != nil {
		t.Fatal(err)
	}
	if problems := schema.Validate(doc); len(problems) != 0 {
		t.Fatalf("meta-schema does not validate itself: %v", problems)
	}
}

func readSuiteFile(suiteRoot string, tc schemaCase, field string) ([]byte, error) {
	rel, err := jsonString(tc.obj, field, tc.context)
	if err != nil {
		return nil, err
	}
	path, err := safeJoin(suiteRoot, rel)
	if err != nil {
		return nil, err
	}
	return os.ReadFile(path)
}

// streamFixtures parses a stream case's input and returns one schema per document: the case's
// single schema repeated, or its positional schemas list as given.
func streamFixtures(suiteRoot string, tc schemaCase) ([]Value, []*Schema, error) {
	data, err := readSuiteFile(suiteRoot, tc, "input")
	if err != nil {
		return nil, nil, err
	}
	documents, err := Parse(data)
	if err != nil {
		return nil, nil, fmt.Errorf("input parse failed: %w", err)
	}
	var rels []string
	if raw, ok := tc.obj["schemas"]; ok {
		list, ok := raw.([]any)
		if !ok || len(list) == 0 {
			return nil, nil, fmt.Errorf("%s: schemas must be a non-empty array", tc.context)
		}
		for _, item := range list {
			rel, ok := item.(string)
			if !ok {
				return nil, nil, fmt.Errorf("%s: schemas must hold strings", tc.context)
			}
			rels = append(rels, rel)
		}
	} else {
		rel, err := jsonString(tc.obj, "schema", tc.context)
		if err != nil {
			return nil, nil, err
		}
		for range documents {
			rels = append(rels, rel)
		}
	}
	var schemas []*Schema
	for _, rel := range rels {
		schema, err := loadSchemaFixture(suiteRoot, rel)
		if err != nil {
			return nil, nil, fmt.Errorf("schema load failed: %w", err)
		}
		schemas = append(schemas, schema)
	}
	return documents, schemas, nil
}

func checkStreamProblemList(got []DocumentProblem, raw any, context string) error {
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
		if err := checkFields(obj, []string{"document", "category", "path", "line"}, nil, context); err != nil {
			return fmt.Errorf("%s: problem %d: %v", context, i, err)
		}
		document, err := jsonInt(obj["document"], context)
		if err != nil {
			return err
		}
		category, _ := jsonString(obj, "category", context)
		path, _ := jsonString(obj, "path", context)
		line, err := jsonInt(obj["line"], context)
		if err != nil {
			return err
		}
		p := got[i]
		if int64(p.Document) != document || p.Problem.Category != category || p.Problem.Path() != path || int64(p.Problem.Line) != line {
			return fmt.Errorf("%s: problem %d expected {%d %s %s %d}, got {%d %s %s %d}", context, i,
				document, category, path, line, p.Document, p.Problem.Category, p.Problem.Path(), p.Problem.Line)
		}
	}
	return nil
}
