package riffle

import "strings"

// Kind is the kind of a Riffle value: string, explicit null, map, or array (LANGUAGE_SPEC §3).
type Kind int

const (
	KindString Kind = iota
	KindNull
	KindMap
	KindArray
)

func (k Kind) String() string {
	switch k {
	case KindString:
		return "string"
	case KindNull:
		return "null"
	case KindMap:
		return "map"
	case KindArray:
		return "array"
	}
	return "unknown"
}

// Entry is one insertion-ordered map entry.
type Entry struct {
	Key   string
	Value Value
}

// PathCell is a linked address segment; nil means the root.
type PathCell struct {
	Parent  *PathCell
	Key     string
	Index   int
	IsIndex bool
}

// PathSegment is one parsed path segment.
type PathSegment struct {
	Key     string
	Index   int
	IsIndex bool
}

// PathSegments returns the segments of a linked path in order.
func PathSegments(path *PathCell) []PathSegment {
	var out []PathSegment
	for node := path; node != nil; node = node.Parent {
		out = append(out, PathSegment{Key: node.Key, Index: node.Index, IsIndex: node.IsIndex})
	}
	for i, j := 0, len(out)-1; i < j; i, j = i+1, j-1 {
		out[i], out[j] = out[j], out[i]
	}
	return out
}

// LinkedPath builds a linked path from segments.
func LinkedPath(segments []PathSegment) *PathCell {
	var path *PathCell
	for _, seg := range segments {
		if seg.IsIndex {
			path = &PathCell{Parent: path, Index: seg.Index, IsIndex: true}
		} else {
			path = &PathCell{Parent: path, Key: seg.Key}
		}
	}
	return path
}

func childPath(parent *PathCell, key string) *PathCell {
	return &PathCell{Parent: parent, Key: key}
}

func childIndexPath(parent *PathCell, index int) *PathCell {
	return &PathCell{Parent: parent, Index: index, IsIndex: true}
}

// Value is an immutable Riffle value with optional source metadata.
type Value struct {
	kind    Kind
	str     string
	entries []Entry
	index   map[string]int
	items   []Value
	line    int
	column  int
	path    *PathCell
}

// NewString builds a string value.
func NewString(text string) Value { return Value{kind: KindString, str: text} }

// NewNull builds an explicit null value.
func NewNull() Value { return Value{kind: KindNull} }

// NewMap builds an insertion-ordered map, refusing duplicate keys.
func NewMap(entries ...Entry) (Value, error) {
	m := Value{kind: KindMap, entries: make([]Entry, 0, len(entries)), index: make(map[string]int, len(entries))}
	for _, e := range entries {
		if _, dup := m.index[e.Key]; dup {
			return Value{}, &WriteError{Category: "INVALID_TREE", Reason: "a map cannot hold the same key twice"}
		}
		m.index[e.Key] = len(m.entries)
		m.entries = append(m.entries, e)
	}
	return m, nil
}

// NewArray builds an array value.
func NewArray(items ...Value) Value {
	cp := make([]Value, len(items))
	copy(cp, items)
	return Value{kind: KindArray, items: cp}
}

// Kind returns the value's kind.
func (v Value) Kind() Kind { return v.kind }

// String returns the underlying text of a string value.
func (v Value) String() string { return v.str }

// IsNull reports whether the value is explicit null.
func (v Value) IsNull() bool { return v.kind == KindNull }

// Line returns the 1-based source line, or 0 for a value built in code.
func (v Value) Line() int { return v.line }

// Column returns the 1-based source column, or 0.
func (v Value) Column() int { return v.column }

// SourcePath returns the original absolute source path, if any.
func (v Value) SourcePath() *PathCell { return v.path }

// Len returns the number of entries or elements.
func (v Value) Len() int {
	switch v.kind {
	case KindMap:
		return len(v.entries)
	case KindArray:
		return len(v.items)
	}
	return 0
}

// Entries returns a copy of the ordered map entries.
func (v Value) Entries() []Entry {
	if v.kind != KindMap {
		return nil
	}
	cp := make([]Entry, len(v.entries))
	copy(cp, v.entries)
	return cp
}

// Items returns a copy of the array elements.
func (v Value) Items() []Value {
	if v.kind != KindArray {
		return nil
	}
	cp := make([]Value, len(v.items))
	copy(cp, v.items)
	return cp
}

// Lookup returns a map member; ok is false when the key is absent. A present explicit null
// returns ok true.
func (v Value) Lookup(key string) (Value, bool) {
	if v.kind != KindMap {
		return Value{}, false
	}
	i, ok := v.index[key]
	if !ok {
		return Value{}, false
	}
	return v.entries[i].Value, true
}

// Index returns an array element.
func (v Value) Index(i int) (Value, bool) {
	if v.kind != KindArray || i < 0 || i >= len(v.items) {
		return Value{}, false
	}
	return v.items[i], true
}

const keyStartChars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"
const keyCharChars = keyStartChars + ".-"

// IsValidKey reports whether text matches [A-Za-z0-9_][A-Za-z0-9_.-]*, ASCII only (§6.2).
func IsValidKey(text string) bool {
	if text == "" {
		return false
	}
	if strings.IndexByte(keyStartChars, text[0]) < 0 {
		return false
	}
	for i := 1; i < len(text); i++ {
		if strings.IndexByte(keyCharChars, text[i]) < 0 {
			return false
		}
	}
	return true
}

// SemanticInterner assigns equal integers to semantically equal values without recursion.
type semanticInterner struct {
	table map[string]int
}

func newSemanticInterner() *semanticInterner {
	return &semanticInterner{table: make(map[string]int)}
}

func (s *semanticInterner) intern(key string) int {
	if id, ok := s.table[key]; ok {
		return id
	}
	id := len(s.table)
	s.table[key] = id
	return id
}

func (s *semanticInterner) ident(root Value) int {
	if root.kind == KindString {
		return s.intern("s\x00" + root.str)
	}
	if root.kind == KindNull {
		return s.intern("n")
	}
	results := make(map[*Value]int)
	type frame struct {
		p        *Value
		expanded bool
	}
	stack := []frame{{&root, false}}
	for len(stack) > 0 {
		f := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		v := f.p
		if v.kind == KindString {
			results[v] = s.intern("s\x00" + v.str)
			continue
		}
		if v.kind == KindNull {
			results[v] = s.intern("n")
			continue
		}
		if !f.expanded {
			stack = append(stack, frame{v, true})
			if v.kind == KindMap {
				for i := len(v.entries) - 1; i >= 0; i-- {
					c := &v.entries[i].Value
					if _, done := results[c]; !done {
						stack = append(stack, frame{c, false})
					}
				}
			} else {
				for i := len(v.items) - 1; i >= 0; i-- {
					c := &v.items[i]
					if _, done := results[c]; !done {
						stack = append(stack, frame{c, false})
					}
				}
			}
			continue
		}
		var b strings.Builder
		if v.kind == KindMap {
			b.WriteString("m")
			ids := make([]int, len(v.entries))
			for i := range v.entries {
				ids[i] = results[&v.entries[i].Value]
			}
			idx := make([]int, len(v.entries))
			for i := range idx {
				idx[i] = i
			}
			// Insertion sort keeps this allocation-light; maps are typically small here.
			for i := 1; i < len(idx); i++ {
				for j := i; j > 0 && v.entries[idx[j-1]].Key > v.entries[idx[j]].Key; j-- {
					idx[j-1], idx[j] = idx[j], idx[j-1]
				}
			}
			for _, i := range idx {
				b.WriteString(strconvItoa(len(v.entries[i].Key)))
				b.WriteByte(':')
				b.WriteString(v.entries[i].Key)
				b.WriteByte('=')
				b.WriteString(strconvItoa(ids[i]))
				b.WriteByte(';')
			}
		} else {
			b.WriteString("a")
			for i := range v.items {
				if i > 0 {
					b.WriteByte(',')
				}
				b.WriteString(strconvItoa(results[&v.items[i]]))
			}
		}
		results[v] = s.intern(b.String())
	}
	return results[&root]
}

func strconvItoa(n int) string {
	if n == 0 {
		return "0"
	}
	var buf [24]byte
	i := len(buf)
	neg := n < 0
	if neg {
		n = -n
	}
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	if neg {
		i--
		buf[i] = '-'
	}
	return string(buf[i:])
}

// SemanticEqual reports whether two values are semantically equal (§3.2).
func SemanticEqual(a, b Value) bool {
	interner := newSemanticInterner()
	return interner.ident(a) == interner.ident(b)
}

// TreeDepth counts nesting as §12 does: nonempty collections below the root; root counts 0.
func TreeDepth(value Value) int {
	best := 0
	type item struct {
		v      Value
		depth  int
		isRoot bool
	}
	stack := []item{{value, 0, true}}
	for len(stack) > 0 {
		it := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		node := it.v
		depth := it.depth
		var children []Value
		switch node.kind {
		case KindMap:
			for _, e := range node.entries {
				children = append(children, e.Value)
			}
		case KindArray:
			children = node.items
		default:
			continue
		}
		if !it.isRoot && len(children) > 0 {
			depth++
			if depth > best {
				best = depth
			}
		}
		for _, child := range children {
			stack = append(stack, item{child, depth, false})
		}
	}
	return best
}
