package riffle

import (
	"fmt"
	"strings"
	"unicode/utf8"
)

// Options configure parsing or writing. MaxDepth 0 means no limit.
type Options struct {
	MaxDepth int
}

func isControlRune(r rune) bool { return r < 0x20 || r == 0x7F }

func lineOfIndex(text string, index int) int {
	return strings.Count(text[:index], "\n") + 1
}

func columnOfIndex(text string, index int) int {
	start := strings.LastIndexByte(text[:index], '\n') + 1
	return utf8.RuneCountInString(text[start:index]) + 1
}

func firstNonWS(line string, start int) int {
	for start < len(line) && (line[start] == ' ' || line[start] == '\t') {
		start++
	}
	return start
}

func trimEndWS(line string, start int) int {
	end := len(line)
	for end > start && (line[end-1] == ' ' || line[end-1] == '\t') {
		end--
	}
	return end
}

func decodeDocument(data []byte) (string, error) {
	// Pass 1: INVALID_UTF8.
	if !utf8.Valid(data) {
		line := 1
		col := 1
		for i := 0; i < len(data); {
			r, size := utf8.DecodeRune(data[i:])
			if r == utf8.RuneError && size == 1 {
				return "", &ParseError{Category: "INVALID_UTF8", Line: line, Column: col, Reason: "malformed UTF-8"}
			}
			if r == '\n' {
				line++
				col = 1
			} else {
				col++
			}
			i += size
		}
		return "", &ParseError{Category: "INVALID_UTF8", Line: line, Column: col, Reason: "malformed UTF-8"}
	}
	text := string(data)
	// Pass 2: INVALID_LINE_ENDING.
	for i := 0; i < len(text); i++ {
		if text[i] == '\r' && (i+1 >= len(text) || text[i+1] != '\n') {
			return "", &ParseError{Category: "INVALID_LINE_ENDING", Line: lineOfIndex(text, i), Column: columnOfIndex(text, i), Reason: "carriage return without line feed"}
		}
	}
	// Pass 3: INVALID_CHARACTER, a U+FEFF that is not the first character.
	if len(text) >= 1 {
		rest := text
		if strings.HasPrefix(text, "\ufeff") {
			rest = text[len("\ufeff"):]
		}
		if idx := strings.Index(rest, "\ufeff"); idx >= 0 {
			pos := idx
			if pos != 0 || rest != text {
				pos = strings.Index(text, "\ufeff")
				if strings.HasPrefix(text, "\ufeff") {
					pos = len("\ufeff") + idx
				}
			}
			return "", &ParseError{Category: "INVALID_CHARACTER", Line: lineOfIndex(text, pos), Column: columnOfIndex(text, pos), Reason: "byte-order mark inside the document"}
		}
		if strings.HasPrefix(text, "\ufeff") {
			text = text[len("\ufeff"):]
		}
	}
	return text, nil
}

var simpleEscapes = map[byte]string{
	'"': `"`, '\\': `\`, 'n': "\n", 'r': "\r", 't': "\t", 'b': "\b", 'f': "\f",
}

func isHex(b byte) bool {
	return (b >= '0' && b <= '9') || (b >= 'a' && b <= 'f') || (b >= 'A' && b <= 'F')
}

func hex4(s string) (int, bool) {
	if len(s) < 4 {
		return 0, false
	}
	val := 0
	for i := 0; i < 4; i++ {
		c := s[i]
		switch {
		case c >= '0' && c <= '9':
			val = val*16 + int(c-'0')
		case c >= 'a' && c <= 'f':
			val = val*16 + int(c-'a'+10)
		case c >= 'A' && c <= 'F':
			val = val*16 + int(c-'A'+10)
		default:
			return 0, false
		}
	}
	return val, true
}

func decodeEscapes(span string, lineno, column int) (string, error) {
	var b strings.Builder
	i := 0
	for i < len(span) {
		if span[i] == '\\' {
			if i+1 >= len(span) {
				return "", &ParseError{Category: "INVALID_ESCAPE", Line: lineno, Column: column + i, Reason: "backslash with nothing to escape"}
			}
			esc := span[i+1]
			if simple, ok := simpleEscapes[esc]; ok {
				b.WriteString(simple)
				i += 2
				continue
			}
			if esc != 'u' {
				return "", &ParseError{Category: "INVALID_ESCAPE", Line: lineno, Column: column + i, Reason: "unsupported escape"}
			}
			if i+6 > len(span) {
				return "", &ParseError{Category: "INVALID_ESCAPE", Line: lineno, Column: column + i, Reason: "malformed \\u escape"}
			}
			cp, ok := hex4(span[i+2 : i+6])
			if !ok {
				return "", &ParseError{Category: "INVALID_ESCAPE", Line: lineno, Column: column + i, Reason: "malformed \\u escape"}
			}
			if cp == 0 {
				return "", &ParseError{Category: "INVALID_ESCAPE", Line: lineno, Column: column + i, Reason: "\\u0000 is not allowed"}
			}
			if cp >= 0xD800 && cp <= 0xDBFF {
				if i+12 <= len(span) && span[i+6] == '\\' && span[i+7] == 'u' {
					lo, ok2 := hex4(span[i+8 : i+12])
					if ok2 && lo >= 0xDC00 && lo <= 0xDFFF {
						b.WriteRune(rune(0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)))
						i += 12
						continue
					}
				}
				return "", &ParseError{Category: "INVALID_ESCAPE", Line: lineno, Column: column + i, Reason: "isolated surrogate escape"}
			}
			if cp >= 0xDC00 && cp <= 0xDFFF {
				return "", &ParseError{Category: "INVALID_ESCAPE", Line: lineno, Column: column + i, Reason: "isolated surrogate escape"}
			}
			b.WriteRune(rune(cp))
			i += 6
			continue
		}
		r, size := utf8.DecodeRuneInString(span[i:])
		if isControlRune(r) || r == 0xFEFF {
			return "", &ParseError{Category: "INVALID_CHARACTER", Line: lineno, Column: column + i, Reason: "control character in a quoted string"}
		}
		b.WriteString(span[i : i+size])
		i += size
	}
	return b.String(), nil
}

type frame struct {
	kind  string
	value *Value
	line  int
}

func onlyWS(raw string, start, lineno int) error {
	i := firstNonWS(raw, start)
	if i < len(raw) {
		return &ParseError{Category: "TRAILING_TOKENS", Line: lineno, Column: i + 1, Reason: "unexpected text after the value"}
	}
	return nil
}

func readKey(raw string, start, lineno int, top *Value) (string, int, error) {
	n := len(raw)
	var key string
	var equals int
	separated := false
	if raw[start] == '"' {
		end := trimEndWS(raw, start)
		j := start + 1
		found := false
		for j < end {
			ch := raw[j]
			if ch == '"' {
				found = true
				break
			}
			if ch == '\\' {
				if j+1 >= end {
					return "", 0, &ParseError{Category: "INVALID_ESCAPE", Line: lineno, Column: j + 1, Reason: "backslash with nothing to escape"}
				}
				j++
			}
			j++
		}
		if !found {
			return "", 0, &ParseError{Category: "UNTERMINATED_STRING", Line: lineno, Column: start + 1, Reason: "quoted key has no closing quote"}
		}
		decoded, err := decodeEscapes(raw[start+1:j], lineno, start+2)
		if err != nil {
			return "", 0, err
		}
		key = decoded
		pos := firstNonWS(raw, j+1)
		if pos >= n || raw[pos] != '=' {
			col := pos
			if col > n {
				col = n
			}
			return "", 0, &ParseError{Category: "MISSING_ENTRY_DELIMITER", Line: lineno, Column: col + 1, Reason: "expected '=' after the key"}
		}
		equals = pos
		separated = pos > j+1
	} else {
		rel := strings.IndexByte(raw[start:], '=')
		if rel < 0 {
			return "", 0, &ParseError{Category: "MISSING_ENTRY_DELIMITER", Line: lineno, Column: start + 1, Reason: "entry has no '=' introducer"}
		}
		equals = start + rel
		rawKey := raw[start:equals]
		key = strings.Trim(rawKey, " \t")
		separated = len(rawKey) > 0 && (rawKey[len(rawKey)-1] == ' ' || rawKey[len(rawKey)-1] == '\t')
	}
	if !IsValidKey(key) {
		return "", 0, &ParseError{Category: "INVALID_KEY", Line: lineno, Column: start + 1, Reason: "key is outside the key alphabet"}
	}
	if _, dup := top.Lookup(key); dup {
		return "", 0, &ParseError{Category: "DUPLICATE_KEY", Line: lineno, Column: start + 1, Reason: "duplicate key"}
	}
	if !separated {
		return "", 0, &ParseError{Category: "MISSING_ENTRY_DELIMITER", Line: lineno, Column: equals + 1, Reason: "a space or tab is required between the key and '='"}
	}
	return key, equals, nil
}

func readCollection(raw string, at, lineno int, path *PathCell) (Value, *frame, error) {
	n := len(raw)
	openCh := raw[at]
	closeCh := byte(']')
	kind := "array"
	var value Value
	if openCh == '{' {
		closeCh = '}'
		kind = "map"
		value = Value{kind: KindMap, index: map[string]int{}, line: lineno, column: at + 1, path: path}
	} else {
		value = Value{kind: KindArray, line: lineno, column: at + 1, path: path}
	}
	if at+1 < n && raw[at+1] == closeCh {
		i := firstNonWS(raw, at+2)
		if i < n {
			return Value{}, nil, &ParseError{Category: "TRAILING_TOKENS", Line: lineno, Column: i + 1, Reason: "unexpected text after the value"}
		}
		return value, nil, nil
	}
	i := firstNonWS(raw, at+1)
	if i < n {
		return Value{}, nil, &ParseError{Category: "UNSUPPORTED_INLINE_COLLECTION", Line: lineno, Column: i + 1, Reason: "an inline collection is not supported; write it in block form"}
	}
	return value, &frame{kind: kind, value: &value, line: lineno}, nil
}

var delimiterStart = func() [256]bool {
	var t [256]bool
	for _, c := range "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_" {
		t[c] = true
	}
	return t
}()
var delimiterChar = func() [256]bool {
	var t [256]bool
	for _, c := range "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_0123456789" {
		t[c] = true
	}
	return t
}()

func readHeredoc(lines []string, start, openerLine, eq int, delimiter string, path *PathCell) (Value, int, error) {
	n := len(lines)
	closer := start
	for closer < n && strings.Trim(lines[closer], " \t") != delimiter {
		closer++
	}
	if closer >= n {
		return Value{}, 0, &ParseError{Category: "UNTERMINATED_STRING", Line: openerLine, Column: eq + 1, Reason: "heredoc has no closing delimiter"}
	}
	closerRaw := lines[closer]
	lead := 0
	for lead < len(closerRaw) && (closerRaw[lead] == ' ' || closerRaw[lead] == '\t') {
		lead++
	}
	indent := closerRaw[:lead]
	plen := len(indent)
	out := make([]string, 0, closer-start)
	for k := start; k < closer; k++ {
		line := lines[k]
		lineno := k + 1
		for offset, r := range line {
			if (isControlRune(r) && r != '\t') || r == 0xFEFF {
				return Value{}, 0, &ParseError{Category: "INVALID_CHARACTER", Line: lineno, Column: offset + 1, Reason: "control character in a heredoc"}
			}
		}
		trimmed := strings.Trim(line, " \t")
		if line == "" || (trimmed == "" && len(line) < plen) {
			out = append(out, "")
		} else if strings.HasPrefix(line, indent) {
			out = append(out, line[plen:])
		} else {
			column := 0
			for column < len(line) && column < plen && line[column] == indent[column] {
				column++
			}
			return Value{}, 0, &ParseError{Category: "INVALID_INDENTATION", Line: lineno, Column: column + 1, Reason: "heredoc line does not start with the closer's indentation"}
		}
	}
	return Value{kind: KindString, str: strings.Join(out, "\n"), line: openerLine, column: eq + 1, path: path}, closer + 1, nil
}

func readValue(raw string, eq, lineno int, path *PathCell, lines []string, nextI int) (Value, int, *frame, error) {
	n := len(raw)
	fromI := eq + 1
	if fromI >= n || firstNonWS(raw, fromI) >= n {
		return Value{kind: KindString, line: lineno, column: fromI + 1, path: path}, nextI, nil, nil
	}
	first := raw[fromI]
	if first == '~' {
		if err := onlyWS(raw, fromI+1, lineno); err != nil {
			return Value{}, 0, nil, err
		}
		return Value{kind: KindNull, line: lineno, column: eq + 1, path: path}, nextI, nil, nil
	}
	if first == '<' {
		if fromI+1 >= n || raw[fromI+1] != '<' {
			return Value{}, 0, nil, &ParseError{Category: "INVALID_VALUE", Line: lineno, Column: fromI + 1, Reason: "a string starting with '<' needs a space after '='"}
		}
		start := firstNonWS(raw, fromI+2)
		if start >= n {
			return Value{}, 0, nil, &ParseError{Category: "INVALID_VALUE", Line: lineno, Column: start + 1, Reason: "a heredoc needs a delimiter matching [A-Za-z_][A-Za-z0-9_]*"}
		}
		if !delimiterStart[raw[start]] {
			return Value{}, 0, nil, &ParseError{Category: "INVALID_VALUE", Line: lineno, Column: start + 1, Reason: "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*"}
		}
		end := start + 1
		for end < n && delimiterChar[raw[end]] {
			end++
		}
		if end < n && raw[end] != ' ' && raw[end] != '\t' {
			return Value{}, 0, nil, &ParseError{Category: "INVALID_VALUE", Line: lineno, Column: end + 1, Reason: "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*"}
		}
		delimiter := raw[start:end]
		trailing := firstNonWS(raw, end)
		if trailing < n {
			return Value{}, 0, nil, &ParseError{Category: "TRAILING_TOKENS", Line: lineno, Column: trailing + 1, Reason: "unexpected text after the heredoc delimiter"}
		}
		value, next, err := readHeredoc(lines, nextI, lineno, eq, delimiter, path)
		if err != nil {
			return Value{}, 0, nil, err
		}
		return value, next, nil, nil
	}
	if first == '{' || first == '[' {
		value, fr, err := readCollection(raw, fromI, lineno, path)
		return value, nextI, fr, err
	}
	if first == ' ' || first == '\t' {
		vs := firstNonWS(raw, fromI)
		if raw[vs] == '"' {
			closing := strings.LastIndexByte(raw, '"')
			if closing <= vs {
				return Value{}, 0, nil, &ParseError{Category: "UNTERMINATED_STRING", Line: lineno, Column: vs + 1, Reason: "quoted value has no closing quote"}
			}
			text, err := decodeEscapes(raw[vs+1:closing], lineno, vs+2)
			if err != nil {
				return Value{}, 0, nil, err
			}
			i := firstNonWS(raw, closing+1)
			if i < n {
				return Value{}, 0, nil, &ParseError{Category: "TRAILING_TOKENS", Line: lineno, Column: i + 1, Reason: "text after a quoted value"}
			}
			return Value{kind: KindString, str: text, line: lineno, column: vs + 1, path: path}, nextI, nil, nil
		}
		end := trimEndWS(raw, vs)
		text := raw[vs:end]
		for offset, r := range text {
			if isControlRune(r) {
				return Value{}, 0, nil, &ParseError{Category: "INVALID_CHARACTER", Line: lineno, Column: vs + offset + 1, Reason: "control character in a bare string; quote it"}
			}
		}
		return Value{kind: KindString, str: text, line: lineno, column: vs + 1, path: path}, nextI, nil, nil
	}
	return Value{}, 0, nil, &ParseError{Category: "INVALID_VALUE", Line: lineno, Column: fromI + 1, Reason: "a value operator must be '= ', '=~', '=<<', '={', or '=['; a string needs a space after '='"}
}

// Parse parses a Riffle document from bytes into a root map.
func Parse(data []byte, opts ...Options) (Value, error) {
	text, err := decodeDocument(data)
	if err != nil {
		return Value{}, err
	}
	return parseText(text, opts...)
}

// ParseString parses a Riffle document from a string.
func ParseString(text string, opts ...Options) (Value, error) {
	decoded, err := decodeDocument([]byte(text))
	if err != nil {
		return Value{}, err
	}
	return parseText(decoded, opts...)
}

func parseText(text string, opts ...Options) (Value, error) {
	var maxDepth int
	for _, o := range opts {
		if o.MaxDepth > 0 {
			maxDepth = o.MaxDepth
		}
	}
	lines := strings.Split(text, "\n")
	if len(lines) > 0 && lines[len(lines)-1] == "" && strings.HasSuffix(text, "\n") {
		lines = lines[:len(lines)-1]
	} else if text == "" {
		lines = nil
	}
	for i := range lines {
		if strings.HasSuffix(lines[i], "\r") {
			lines[i] = lines[i][:len(lines[i])-1]
		}
	}
	root := Value{kind: KindMap, index: map[string]int{}, line: 1, column: 1}
	stack := []frame{{kind: "map", value: &root, line: 1}}
	nlines := len(lines)
	i := 0
	commentDepth := 0
	commentLine := 0
	for i < nlines {
		raw := lines[i]
		lineno := i + 1
		lead := 0
		for lead < len(raw) && (raw[lead] == ' ' || raw[lead] == '\t') {
			lead++
		}
		col0 := lead + 1
		i++
		if commentDepth > 0 {
			content := strings.Trim(raw, " \t")
			if strings.HasPrefix(content, "/#") {
				commentDepth++
			} else if content == "#/" {
				commentDepth--
			}
			continue
		}
		if lead >= len(raw) || raw[lead] == '#' {
			continue
		}
		if strings.HasPrefix(raw[lead:], "/#") {
			commentDepth = 1
			commentLine = lineno
			continue
		}
		top := &stack[len(stack)-1]
		first := raw[lead]
		if first == '}' || first == ']' {
			if len(stack) == 1 {
				return Value{}, &ParseError{Category: "UNEXPECTED_CLOSER", Line: lineno, Column: col0, Reason: "closing delimiter with no open collection"}
			}
			if (first == '}') != (top.kind == "map") {
				return Value{}, &ParseError{Category: "MISMATCHED_CLOSER", Line: lineno, Column: col0, Reason: "closing delimiter does not match the open collection"}
			}
			trailing := firstNonWS(raw, lead+1)
			if trailing < len(raw) {
				return Value{}, &ParseError{Category: "TRAILING_TOKENS", Line: lineno, Column: trailing + 1, Reason: "text after a closing delimiter"}
			}
			stack = stack[:len(stack)-1]
			continue
		}
		var value Value
		var child *frame
		if top.kind == "map" {
			key, eq, err := readKey(raw, lead, lineno, top.value)
			if err != nil {
				return Value{}, err
			}
			path := childPath(top.value.path, key)
			value, i, child, err = readValue(raw, eq, lineno, path, lines, i)
			if err != nil {
				return Value{}, err
			}
			top.value.index[key] = len(top.value.entries)
			top.value.entries = append(top.value.entries, Entry{Key: key, Value: value})
			value = top.value.entries[len(top.value.entries)-1].Value
		} else {
			if first != '=' {
				return Value{}, &ParseError{Category: "INVALID_VALUE", Line: lineno, Column: col0, Reason: "an array element must start with '='"}
			}
			path := childIndexPath(top.value.path, len(top.value.items))
			var err error
			value, i, child, err = readValue(raw, lead, lineno, path, lines, i)
			if err != nil {
				return Value{}, err
			}
			top.value.items = append(top.value.items, value)
			value = top.value.items[len(top.value.items)-1]
		}
		if child != nil {
			if maxDepth > 0 && len(stack) > maxDepth {
				col := value.column
				if col == 0 {
					col = 1
				}
				return Value{}, &ParseError{Category: "RESOURCE_LIMIT_EXCEEDED", Line: lineno, Column: col, Reason: fmt.Sprintf("nesting exceeds the limit of %d", maxDepth)}
			}
			if top.kind == "map" {
				child.value = &top.value.entries[len(top.value.entries)-1].Value
			} else {
				child.value = &top.value.items[len(top.value.items)-1]
			}
			stack = append(stack, *child)
		}
	}
	if commentDepth > 0 {
		return Value{}, &ParseError{Category: "UNCLOSED_COMMENT", Line: commentLine, Column: 1, Reason: "block comment is not closed"}
	}
	if len(stack) > 1 {
		inner := stack[len(stack)-1]
		col := inner.value.column
		if col == 0 {
			col = 1
		}
		return Value{}, &ParseError{Category: "UNCLOSED_COLLECTION", Line: inner.line, Column: col, Reason: "collection is not closed"}
	}
	return *stack[0].value, nil
}
