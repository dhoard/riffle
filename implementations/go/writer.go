package riffle

import (
	"fmt"
	"strings"
	"unicode/utf8"
)

func checkText(text, what string) error {
	if strings.IndexByte(text, 0) >= 0 {
		return &WriteError{Category: "INVALID_TREE", Reason: fmt.Sprintf("a %s cannot hold U+0000", what)}
	}
	if !utf8.ValidString(text) {
		return &WriteError{Category: "INVALID_TREE", Reason: fmt.Sprintf("a %s must be valid UTF-8 and cannot hold an unpaired surrogate", what)}
	}
	return nil
}

func hasControl(text string, allowTab, allowLF bool) bool {
	for _, r := range text {
		if r == 0x7F || r < 0x20 {
			if (r == '\t' && allowTab) || (r == '\n' && allowLF) {
				continue
			}
			return true
		}
	}
	return false
}

// IsBare reports whether text is written in the canonical bare form "= text" (spec §11.2).
func IsBare(text string) bool {
	if text == "" || strings.Contains(text, "\n") {
		return false
	}
	if text[0] == ' ' || text[0] == '\t' {
		return false
	}
	last, _ := utf8.DecodeLastRuneInString(text)
	if last == ' ' || last == '\t' {
		return false
	}
	if len(text) >= 2 && text[0] == '"' && text[len(text)-1] == '"' {
		return false
	}
	if strings.Contains(text, "\ufeff") || hasControl(text, true, false) {
		return false
	}
	return true
}

func heredocOK(text string) bool {
	if !strings.Contains(text, "\n") || strings.Contains(text, "\r") || strings.Contains(text, "\ufeff") {
		return false
	}
	return !hasControl(text, true, true)
}

func renderHeredoc(text string, level int) string {
	lines := strings.Split(text, "\n")
	present := make(map[string]bool, len(lines))
	for _, line := range lines {
		present[strings.Trim(line, " \t")] = true
	}
	number := 0
	var delimiter string
	for {
		if number == 0 {
			delimiter = "EOF"
		} else {
			delimiter = fmt.Sprintf("EOF%d", number)
		}
		if !present[delimiter] {
			break
		}
		number++
	}
	indent := strings.Repeat("    ", level+1)
	var b strings.Builder
	b.WriteString("< ")
	b.WriteString(delimiter)
	b.WriteByte('\n')
	for _, line := range lines {
		if line != "" {
			b.WriteString(indent)
		}
		b.WriteString(line)
		b.WriteByte('\n')
	}
	b.WriteString(indent)
	b.WriteString(delimiter)
	return b.String()
}

func singleLineOK(text string) bool {
	if strings.ContainsAny(text, "\n\r\ufeff") {
		return false
	}
	return !hasControl(text, true, false)
}

func needsQuotes(text string) bool {
	if text[0] == ' ' || text[0] == '\t' {
		return true
	}
	last, _ := utf8.DecodeLastRuneInString(text)
	if last == ' ' || last == '\t' {
		return true
	}
	return len(text) >= 2 && text[0] == '"' && text[len(text)-1] == '"'
}

// RenderString renders a string value written at nesting level, including its value introducer.
func RenderString(text string, level int) (string, error) {
	if err := checkText(text, "string"); err != nil {
		return "", err
	}
	if text == "" {
		return "=", nil
	}
	if heredocOK(text) {
		return renderHeredoc(text, level), nil
	}
	if !singleLineOK(text) {
		return "", &WriteError{Category: "INVALID_TREE", Reason: "a string holds a character that cannot be represented in Riffle 0.1.0"}
	}
	if needsQuotes(text) {
		return "= \"" + text + "\"", nil
	}
	return "= " + text, nil
}

type writeFrame struct {
	entries []Entry
	items   []Value
	idx     int
	level   int
	closer  string
	isMap   bool
}

// WriteText serializes a non-empty sequence of root maps to canonical text (§11).
func WriteText(documents []Value, opts ...Options) (string, error) {
	maxDepth, err := resolveMaxDepth(opts)
	if err != nil {
		return "", err
	}
	if len(documents) == 0 {
		return "", &WriteError{Category: "INVALID_TREE", Reason: "a stream has at least one document"}
	}
	if len(documents) == 1 {
		return writeTextOne(documents[0], maxDepth)
	}
	var out strings.Builder
	for _, tree := range documents {
		out.WriteString("---\n")
		part, err := writeTextOne(tree, maxDepth)
		if err != nil {
			return "", err
		}
		out.WriteString(part)
	}
	return out.String(), nil
}

func writeTextOne(tree Value, maxDepth int) (string, error) {
	if tree.kind != KindMap {
		return "", &WriteError{Category: "INVALID_TREE", Reason: "the root of a document must be a map"}
	}
	var out strings.Builder
	stack := []writeFrame{{entries: tree.entries, level: 0, isMap: true}}
	for len(stack) > 0 {
		f := &stack[len(stack)-1]
		n := len(f.entries)
		if !f.isMap {
			n = len(f.items)
		}
		if f.idx >= n {
			closer := f.closer
			level := f.level
			stack = stack[:len(stack)-1]
			if closer != "" {
				out.WriteString(strings.Repeat("    ", level-1))
				out.WriteString(closer)
				out.WriteByte('\n')
			}
			continue
		}
		indent := strings.Repeat("    ", f.level)
		var value Value
		var prefix string
		if f.isMap {
			entry := f.entries[f.idx]
			f.idx++
			if err := checkText(entry.Key, "key"); err != nil {
				return "", err
			}
			if !IsValidKey(entry.Key) {
				return "", &WriteError{Category: "INVALID_TREE", Reason: "a key is outside the key alphabet"}
			}
			prefix = indent + entry.Key + " "
			value = entry.Value
		} else {
			value = f.items[f.idx]
			f.idx++
			prefix = indent
		}
		level := f.level
		switch value.kind {
		case KindNull:
			out.WriteString(prefix + "~\n")
		case KindString:
			if err := checkText(value.str, "string"); err != nil {
				return "", err
			}
			rendered, err := RenderString(value.str, level)
			if err != nil {
				return "", err
			}
			out.WriteString(prefix)
			out.WriteString(rendered)
			out.WriteByte('\n')
		case KindMap:
			depth := level + 1
			if depth > maxDepth {
				return "", &WriteError{Category: "RESOURCE_LIMIT_EXCEEDED", Reason: fmt.Sprintf("nesting exceeds the limit of %d", maxDepth)}
			}
			out.WriteString(prefix + "{\n")
			stack = append(stack, writeFrame{entries: value.entries, level: depth, closer: "}", isMap: true})
		case KindArray:
			depth := level + 1
			if depth > maxDepth {
				return "", &WriteError{Category: "RESOURCE_LIMIT_EXCEEDED", Reason: fmt.Sprintf("nesting exceeds the limit of %d", maxDepth)}
			}
			out.WriteString(prefix + "[\n")
			stack = append(stack, writeFrame{items: value.items, level: depth, closer: "]", isMap: false})
		default:
			return "", &WriteError{Category: "INVALID_TREE", Reason: "a value must be a string, null, map, or array"}
		}
	}
	return out.String(), nil
}

// Write serializes a non-empty sequence of root maps to canonical UTF-8 bytes (§11.1).
func Write(documents []Value, opts ...Options) ([]byte, error) {
	text, err := WriteText(documents, opts...)
	if err != nil {
		return nil, err
	}
	return []byte(text), nil
}

// WriteOneText serializes one root map to canonical text.
func WriteOneText(tree Value, opts ...Options) (string, error) {
	maxDepth, err := resolveMaxDepth(opts)
	if err != nil {
		return "", err
	}
	return writeTextOne(tree, maxDepth)
}

// WriteOne serializes one root map to canonical UTF-8 bytes.
func WriteOne(tree Value, opts ...Options) ([]byte, error) {
	text, err := WriteOneText(tree, opts...)
	if err != nil {
		return nil, err
	}
	return []byte(text), nil
}
