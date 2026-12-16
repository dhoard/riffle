package riffle

import (
	"fmt"
	"strings"
)

// ParseError reports a document that failed the parser (LANGUAGE_SPEC §10).
type ParseError struct {
	Category string
	Line     int
	Column   int
	Reason   string
}

func (e *ParseError) Error() string {
	return fmt.Sprintf("%s at line %d, column %d: %s", e.Category, e.Line, e.Column, e.Reason)
}

// DocumentCountError reports a single-document convenience given a stream of another length.
type DocumentCountError struct {
	Actual   int
	Expected int
}

func (e *DocumentCountError) Error() string {
	return fmt.Sprintf("expected %d document, found %d", e.Expected, e.Actual)
}

// ConfigurationError reports invalid host stream configuration.
type ConfigurationError struct{ Reason string }

func (e *ConfigurationError) Error() string { return e.Reason }

// StreamValidationError reports document-indexed schema problems across a stream.
type StreamValidationError struct {
	Problems []DocumentProblem
}

func (e *StreamValidationError) Error() string {
	if len(e.Problems) == 0 {
		return "invalid document stream"
	}
	msg := e.Problems[0].String()
	if len(e.Problems) > 1 {
		msg += fmt.Sprintf(" (and %d more problems)", len(e.Problems)-1)
	}
	return msg
}

// DocumentProblem wraps a schema problem with its zero-based document index.
type DocumentProblem struct {
	Document int
	Problem  Problem
}

func (p DocumentProblem) String() string {
	return fmt.Sprintf("document %d: %s", p.Document, p.Problem.String())
}

// AccessError reports a failed path read or value interpretation (LANGUAGE_SPEC §13.3).
type AccessError struct {
	Category string
	Path     *PathCell
	Line     int
	Column   int
	Reason   string
}

func (e *AccessError) Error() string {
	where := ""
	if e.Path != nil {
		where = " at " + RenderPath(e.Path)
	}
	if e.Line != 0 {
		where += fmt.Sprintf(" (line %d)", e.Line)
	}
	return fmt.Sprintf("%s%s: %s", e.Category, where, e.Reason)
}

// WriteError reports a value tree that cannot be serialized (LANGUAGE_SPEC §11.2, §12).
type WriteError struct {
	Category string
	Reason   string
}

func (e *WriteError) Error() string { return e.Reason }

// Problem is one schema load, validation, or defaults problem (SCHEMA_SPEC §10).
type Problem struct {
	Category string
	PathCell *PathCell
	Line     int
	Column   int
	Reason   string
}

// Path renders the problem path in absolute path syntax.
func (p Problem) Path() string { return RenderPath(p.PathCell) }

// Key identifies a problem by category, path, and line.
func (p Problem) Key() string { return fmt.Sprintf("%s\x00%s\x00%d", p.Category, p.Path(), p.Line) }

func (p Problem) String() string {
	where := ""
	if p.Line != 0 {
		where = fmt.Sprintf(" (line %d)", p.Line)
	}
	return fmt.Sprintf("%s at %s%s: %s", p.Category, p.Path(), where, p.Reason)
}

// SchemaError reports problems found while loading a schema (SCHEMA_SPEC §11).
type SchemaError struct {
	Problems []Problem
}

func (e *SchemaError) Error() string {
	if len(e.Problems) == 0 {
		return "invalid schema"
	}
	msg := e.Problems[0].String()
	if len(e.Problems) > 1 {
		msg += fmt.Sprintf(" (and %d more problems)", len(e.Problems)-1)
	}
	return msg
}

// ValidationError reports problems found while validating a document (SCHEMA_SPEC §12).
type ValidationError struct {
	Problems []Problem
}

func (e *ValidationError) Error() string {
	if len(e.Problems) == 0 {
		return "invalid document"
	}
	msg := e.Problems[0].String()
	if len(e.Problems) > 1 {
		msg += fmt.Sprintf(" (and %d more problems)", len(e.Problems)-1)
	}
	return msg
}

// RenderPath renders a path canonically: "/" for root, "/a/b[0]" otherwise. A key outside the
// key alphabet uses the diagnostic-only quoted form.
func RenderPath(path *PathCell) string {
	segs := PathSegments(path)
	if len(segs) == 0 {
		return "/"
	}
	var b strings.Builder
	for _, seg := range segs {
		if seg.IsIndex {
			if b.Len() == 0 {
				b.WriteString("/")
			}
			fmt.Fprintf(&b, "[%d]", seg.Index)
		} else {
			b.WriteString("/")
			if IsValidKey(seg.Key) {
				b.WriteString(seg.Key)
			} else {
				b.WriteString(quoteKeySegment(seg.Key))
			}
		}
	}
	return b.String()
}

func quoteKeySegment(key string) string {
	var b strings.Builder
	b.WriteString(`"`)
	for _, ch := range key {
		cp := rune(ch)
		switch ch {
		case '\\':
			b.WriteString(`\\`)
		case '"':
			b.WriteString(`\"`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		default:
			if cp < 0x20 || cp == 0x7F || cp == 0xFEFF || (cp >= 0xD800 && cp <= 0xDFFF) {
				fmt.Fprintf(&b, `\u%04X`, cp)
			} else {
				b.WriteRune(ch)
			}
		}
	}
	b.WriteString(`"`)
	return b.String()
}
