package riffle

import "strconv"

// MaxIndex is the largest supported array index in a path (LANGUAGE_SPEC §10.1).
const MaxIndex = 2147483647

// ParsePath parses an addressable absolute path into segments.
func ParsePath(text string) ([]PathSegment, error) {
	n := len(text)
	if n == 0 || text[0] != '/' {
		return nil, &AccessError{Category: "INVALID_PATH", Reason: "a path starts with '/'"}
	}
	if text == "/" {
		return []PathSegment{}, nil
	}
	var segments []PathSegment
	i := 1
	for {
		start := i
		if i >= n || !isKeyStartByte(text[i]) {
			return nil, &AccessError{Category: "INVALID_PATH", Reason: "expected a key at offset " + strconv.Itoa(i)}
		}
		i++
		for i < n && isKeyCharByte(text[i]) {
			i++
		}
		segments = append(segments, PathSegment{Key: text[start:i]})
		for i < n && text[i] == '[' {
			i++
			digitsStart := i
			for i < n && text[i] >= '0' && text[i] <= '9' {
				i++
			}
			digits := text[digitsStart:i]
			if i >= n || text[i] != ']' || digits == "" || (len(digits) > 1 && digits[0] == '0') {
				return nil, &AccessError{Category: "INVALID_PATH", Reason: "malformed index at offset " + strconv.Itoa(digitsStart-1)}
			}
			i++
			if len(digits) > 10 {
				return nil, &AccessError{Category: "OUT_OF_RANGE", Reason: "index exceeds the supported address range"}
			}
			value, err := strconv.ParseInt(digits, 10, 64)
			if err != nil || value > MaxIndex {
				return nil, &AccessError{Category: "OUT_OF_RANGE", Reason: "index exceeds the supported address range"}
			}
			segments = append(segments, PathSegment{Index: int(value), IsIndex: true})
		}
		if i == n {
			return segments, nil
		}
		if text[i] != '/' {
			return nil, &AccessError{Category: "INVALID_PATH", Reason: "unexpected character at offset " + strconv.Itoa(i)}
		}
		i++
	}
}

func isKeyStartByte(b byte) bool {
	return (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') || b == '_'
}
func isKeyCharByte(b byte) bool { return isKeyStartByte(b) || b == '.' || b == '-' }

// Resolve reads a value by an absolute path (text or segment slice). Refs: LANGUAGE_SPEC §13.3.
func Resolve(root Value, path interface{}) (Value, error) {
	var segments []PathSegment
	switch p := path.(type) {
	case string:
		parsed, err := ParsePath(p)
		if err != nil {
			return Value{}, err
		}
		segments = parsed
	case []PathSegment:
		segments = p
	case *PathCell:
		segments = PathSegments(p)
	default:
		return Value{}, &AccessError{Category: "INVALID_PATH", Reason: "a path is text or segments"}
	}
	current := root
	currentPath := root.path
	for _, seg := range segments {
		if seg.IsIndex {
			if seg.Index < 0 {
				return Value{}, &AccessError{Category: "INVALID_PATH", Path: currentPath, Reason: "negative index segment"}
			}
			if current.kind != KindArray {
				return Value{}, &AccessError{Category: "WRONG_KIND", Path: currentPath, Line: current.line, Column: current.column, Reason: "index applied to a " + current.kind.String()}
			}
			nextPath := childIndexPath(currentPath, seg.Index)
			if seg.Index >= len(current.items) {
				return Value{}, &AccessError{Category: "MISSING", Path: nextPath, Line: current.line, Column: current.column, Reason: "no element at this index"}
			}
			current = current.items[seg.Index]
			if current.path != nil {
				currentPath = current.path
			} else {
				currentPath = nextPath
			}
		} else {
			if current.kind != KindMap {
				return Value{}, &AccessError{Category: "WRONG_KIND", Path: currentPath, Line: current.line, Column: current.column, Reason: "key applied to a " + current.kind.String()}
			}
			nextPath := childPath(currentPath, seg.Key)
			child, ok := current.Lookup(seg.Key)
			if !ok {
				return Value{}, &AccessError{Category: "MISSING", Path: nextPath, Line: current.line, Column: current.column, Reason: "no such key"}
			}
			current = child
			if current.path != nil {
				currentPath = current.path
			} else {
				currentPath = nextPath
			}
		}
	}
	return current, nil
}

// Get reads a value by path.
func Get(root Value, path interface{}) (Value, error) { return Resolve(root, path) }

// Find reads a value by path, suppressing only MISSING.
func Find(root Value, path interface{}) (Value, bool, error) {
	v, err := Resolve(root, path)
	if err != nil {
		if ae, ok := err.(*AccessError); ok && ae.Category == "MISSING" {
			return Value{}, false, nil
		}
		return Value{}, false, err
	}
	return v, true, nil
}

// Exists reports whether a path resolves to a value (explicit null counts as present).
func Exists(root Value, path interface{}) (bool, error) {
	_, ok, err := Find(root, path)
	return ok, err
}
