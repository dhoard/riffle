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
		"schema-valid":    {"id", "expectation", "schema"},
		"schema-invalid":  {"id", "expectation", "schema", "problems"},
		"document":        {"id", "expectation", "schema", "input", "problems"},
		"defaults":        {"id", "expectation", "schema", "input"},
		"pattern-valid":   {"id", "expectation", "pattern", "matches", "nonMatches"},
		"pattern-invalid": {"id", "expectation", "pattern"},
	}
	optional := map[string][]string{
		"schema-valid":    {},
		"schema-invalid":  {},
		"document":        {},
		"defaults":        {"expectedCanonical", "problems"},
		"pattern-valid":   {},
		"pattern-invalid": {},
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
		if expect == "defaults" {
			_, hasExpected := obj["expectedCanonical"]
			_, hasProblems := obj["problems"]
			if hasExpected == hasProblems {
				t.Fatalf("%s: defaults needs exactly one of expectedCanonical or problems", id)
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
