package riffle

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// repositoryRoot resolves the checkout root deterministically from the module directory.
func repositoryRoot(t *testing.T) string {
	t.Helper()
	dir, err := os.Getwd()
	if err != nil {
		t.Fatalf("getwd: %v", err)
	}
	for {
		if _, err := os.Stat(filepath.Join(dir, "LANGUAGE_SPEC.md")); err == nil {
			if _, err2 := os.Stat(filepath.Join(dir, "conformance", "manifest.json")); err2 == nil {
				return dir
			}
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			t.Fatalf("cannot locate repository root from working directory")
		}
		dir = parent
	}
}

func readJSONObject(data []byte, context string) (map[string]any, error) {
	dec := json.NewDecoder(strings.NewReader(string(data)))
	dec.UseNumber()
	var value any
	if err := dec.Decode(&value); err != nil {
		return nil, fmt.Errorf("%s: invalid JSON: %w", context, err)
	}
	if _, err := dec.Token(); err == nil {
		return nil, fmt.Errorf("%s: trailing JSON content", context)
	}
	obj, ok := value.(map[string]any)
	if !ok {
		return nil, fmt.Errorf("%s: expected a JSON object", context)
	}
	return obj, nil
}

func checkFields(obj map[string]any, required, optional []string, context string) error {
	allowed := map[string]bool{}
	for _, k := range required {
		if _, ok := obj[k]; !ok {
			return fmt.Errorf("%s: missing required field %q", context, k)
		}
		allowed[k] = true
	}
	for _, k := range optional {
		allowed[k] = true
	}
	for k := range obj {
		if !allowed[k] {
			return fmt.Errorf("%s: unknown field %q", context, k)
		}
	}
	return nil
}

func jsonString(obj map[string]any, key, context string) (string, error) {
	v, ok := obj[key]
	if !ok {
		return "", fmt.Errorf("%s: missing field %q", context, key)
	}
	s, ok := v.(string)
	if !ok {
		return "", fmt.Errorf("%s: field %q must be a string", context, key)
	}
	return s, nil
}

func jsonInt(v any, context string) (int64, error) {
	switch num := v.(type) {
	case json.Number:
		s := num.String()
		if strings.ContainsAny(s, ".eE") {
			return 0, fmt.Errorf("%s: expected an integer, got %s", context, s)
		}
		n, err := strconv.ParseInt(s, 10, 64)
		if err != nil {
			return 0, fmt.Errorf("%s: invalid integer %s", context, s)
		}
		return n, nil
	case int:
		return int64(num), nil
	case int64:
		return num, nil
	default:
		return 0, fmt.Errorf("%s: expected a JSON number", context)
	}
}

func jsonArray(obj map[string]any, key, context string) ([]any, error) {
	v, ok := obj[key]
	if !ok {
		return nil, fmt.Errorf("%s: missing field %q", context, key)
	}
	arr, ok := v.([]any)
	if !ok {
		return nil, fmt.Errorf("%s: field %q must be an array", context, key)
	}
	return arr, nil
}

func safeJoin(suiteRoot, rel string) (string, error) {
	if rel == "" || strings.HasPrefix(rel, "/") || strings.Contains(rel, "\\") {
		return "", fmt.Errorf("invalid fixture path %q", rel)
	}
	for _, part := range strings.Split(rel, "/") {
		if part == "" || part == "." || part == ".." {
			return "", fmt.Errorf("invalid fixture path %q", rel)
		}
	}
	return filepath.Join(suiteRoot, filepath.FromSlash(rel)), nil
}

func parseCaseOptions(obj map[string]any) (Options, error) {
	var opts Options
	raw, ok := obj["options"]
	if !ok {
		return opts, nil
	}
	optObj, ok := raw.(map[string]any)
	if !ok {
		return opts, fmt.Errorf("options must be an object")
	}
	if err := checkFields(optObj, nil, []string{"maxDepth"}, "options"); err != nil {
		return opts, err
	}
	if v, ok := optObj["maxDepth"]; ok {
		n, err := jsonInt(v, "options.maxDepth")
		if err != nil {
			return opts, err
		}
		if n < 0 || n > 1<<31-1 {
			return opts, fmt.Errorf("options.maxDepth out of range")
		}
		opts.MaxDepth = int(n)
	}
	return opts, nil
}

// buildTree constructs a value from the manifest tree notation. Duplicate map keys are treated
// as a malformed manifest, never as a write-invalid case.
func buildTree(node any, context string) (Value, error) {
	switch v := node.(type) {
	case string:
		return NewString(v), nil
	case map[string]any:
		if len(v) != 1 {
			return Value{}, fmt.Errorf("%s: tree object must have exactly one tag", context)
		}
		if raw, ok := v["null"]; ok {
			b, ok := raw.(bool)
			if !ok || !b {
				return Value{}, fmt.Errorf("%s: null tag must be true", context)
			}
			return NewNull(), nil
		}
		if raw, ok := v["map"]; ok {
			pairs, ok := raw.([]any)
			if !ok {
				return Value{}, fmt.Errorf("%s: map tag must be an array of pairs", context)
			}
			entries := make([]Entry, 0, len(pairs))
			seen := map[string]bool{}
			for i, p := range pairs {
				pair, ok := p.([]any)
				if !ok || len(pair) != 2 {
					return Value{}, fmt.Errorf("%s: map pair %d must have two elements", context, i)
				}
				key, ok := pair[0].(string)
				if !ok {
					return Value{}, fmt.Errorf("%s: map key %d must be a string", context, i)
				}
				if seen[key] {
					return Value{}, fmt.Errorf("%s: manifest repeats map key %q", context, key)
				}
				seen[key] = true
				child, err := buildTree(pair[1], context)
				if err != nil {
					return Value{}, err
				}
				entries = append(entries, Entry{Key: key, Value: child})
			}
			return NewMap(entries...)
		}
		if raw, ok := v["array"]; ok {
			elements, ok := raw.([]any)
			if !ok {
				return Value{}, fmt.Errorf("%s: array tag must be an array", context)
			}
			items := make([]Value, 0, len(elements))
			for _, e := range elements {
				child, err := buildTree(e, context)
				if err != nil {
					return Value{}, err
				}
				items = append(items, child)
			}
			return NewArray(items...), nil
		}
		return Value{}, fmt.Errorf("%s: unknown tree tag", context)
	default:
		return Value{}, fmt.Errorf("%s: invalid tree node", context)
	}
}

func writeTreeTo(t *testing.T, tree Value, opts []Options) ([]byte, error) {
	t.Helper()
	return WriteOne(tree, opts...)
}

func equalBytes(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}
