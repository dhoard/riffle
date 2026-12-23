package riffle

import (
	"fmt"
)

// The pattern limits of SCHEMA_SPEC §14: a range-quantifier count, group nesting, and the pattern
// size (MaxStates, named for the Thompson states the size approximates).
const (
	MaxCount      = 1000
	MaxGroupDepth = 100
	MaxStates     = 100000
)

// PatternError reports a pattern outside the profile of §6 or a §14 limit.
type PatternError struct {
	Message string
}

func (e *PatternError) Error() string { return e.Message }

var categories = map[string]bool{
	"L": true, "Ll": true, "Lm": true, "Lo": true, "Lt": true, "Lu": true,
	"M": true, "Mc": true, "Me": true, "Mn": true,
	"N": true, "Nd": true, "Nl": true, "No": true,
	"P": true, "Pc": true, "Pd": true, "Pe": true, "Pf": true, "Pi": true, "Po": true, "Ps": true,
	"S": true, "Sc": true, "Sk": true, "Sm": true, "So": true,
	"Z": true, "Zl": true, "Zp": true, "Zs": true,
	"C": true, "Cc": true, "Cf": true, "Cn": true, "Co": true,
}

var singleEscapes = map[rune]rune{
	'(': '(', ')': ')', '*': '*', '+': '+', '-': '-', '.': '.', '?': '?', '[': '[',
	'\\': '\\', '^': '^', ']': ']', 'n': '\n', 'r': '\r', 't': '\t', '{': '{',
	'|': '|', '}': '}', '$': '$',
}

type charSet struct {
	ranges     [][2]rune
	categories []catCheck
	negated    bool
}

type catCheck struct {
	name     string
	positive bool
}

func (cs *charSet) contains(cp rune) bool {
	hit := false
	for _, rg := range cs.ranges {
		if cp >= rg[0] && cp <= rg[1] {
			hit = true
			break
		}
	}
	if !hit && len(cs.categories) > 0 {
		cat := categoryOf(cp)
		for _, cc := range cs.categories {
			var inside bool
			if len(cc.name) == 2 {
				inside = cat == cc.name
			} else {
				inside = cat[0] == cc.name[0]
			}
			if inside == cc.positive {
				hit = true
				break
			}
		}
	}
	return hit != cs.negated
}

var dotSet = &charSet{ranges: [][2]rune{{0x0A, 0x0A}, {0x0D, 0x0D}}, negated: true}

type astNode struct {
	kind   string // set, cat, alt, rep, bol, eol
	set    *charSet
	kids   []*astNode
	child  *astNode
	low    int
	high   int
	hasMax bool
}

type patternParser struct {
	text  []rune
	pos   int
	depth int
}

func (p *patternParser) peek(offset int) (rune, bool) {
	i := p.pos + offset
	if i < len(p.text) {
		return p.text[i], true
	}
	return 0, false
}

func (p *patternParser) take() rune {
	ch := p.text[p.pos]
	p.pos++
	return ch
}

func (p *patternParser) fail(msg string) error {
	return &PatternError{Message: fmt.Sprintf("%s at offset %d", msg, p.pos)}
}

func (p *patternParser) parse() (*astNode, error) {
	for _, ch := range p.text {
		if ch >= 0xD800 && ch <= 0xDFFF {
			return nil, &PatternError{Message: "pattern holds a surrogate code point"}
		}
	}
	node, err := p.regexp()
	if err != nil {
		return nil, err
	}
	if p.pos != len(p.text) {
		return nil, p.fail("unmatched ')'")
	}
	return node, nil
}

func (p *patternParser) regexp() (*astNode, error) {
	first, err := p.branch()
	if err != nil {
		return nil, err
	}
	branches := []*astNode{first}
	for {
		ch, ok := p.peek(0)
		if !ok || ch != '|' {
			break
		}
		p.take()
		b, err := p.branch()
		if err != nil {
			return nil, err
		}
		branches = append(branches, b)
	}
	if len(branches) == 1 {
		return branches[0], nil
	}
	return &astNode{kind: "alt", kids: branches}, nil
}

func (p *patternParser) branch() (*astNode, error) {
	var pieces []*astNode
	for {
		ch, ok := p.peek(0)
		if !ok || ch == '|' || ch == ')' {
			break
		}
		piece, err := p.piece()
		if err != nil {
			return nil, err
		}
		pieces = append(pieces, piece)
	}
	return &astNode{kind: "cat", kids: pieces}, nil
}

func (p *patternParser) piece() (*astNode, error) {
	ch, ok := p.peek(0)
	if ok && (ch == '*' || ch == '+' || ch == '?' || ch == '{') {
		return nil, p.fail("quantifier with no preceding atom")
	}
	atom, err := p.atom()
	if err != nil {
		return nil, err
	}
	nxt, ok := p.peek(0)
	if ok && (nxt == '*' || nxt == '+' || nxt == '?' || nxt == '{') {
		low, high, hasMax, err := p.quantifier()
		if err != nil {
			return nil, err
		}
		after, ok := p.peek(0)
		if ok && (after == '*' || after == '+' || after == '?' || after == '{') {
			return nil, p.fail("quantifier after a quantifier")
		}
		return &astNode{kind: "rep", child: atom, low: low, high: high, hasMax: hasMax}, nil
	}
	return atom, nil
}

func (p *patternParser) quantifier() (int, int, bool, error) {
	ch := p.take()
	switch ch {
	case '*':
		return 0, 0, false, nil
	case '+':
		return 1, 0, false, nil
	case '?':
		return 0, 1, true, nil
	}
	low, err := p.count()
	if err != nil {
		return 0, 0, false, err
	}
	if c, ok := p.peek(0); ok && c == '}' {
		p.take()
		return low, low, true, nil
	}
	if c, ok := p.peek(0); !ok || c != ',' {
		return 0, 0, false, p.fail("malformed range quantifier")
	}
	p.take()
	if c, ok := p.peek(0); ok && c == '}' {
		p.take()
		return low, 0, false, nil
	}
	high, err := p.count()
	if err != nil {
		return 0, 0, false, err
	}
	if c, ok := p.peek(0); !ok || c != '}' {
		return 0, 0, false, p.fail("malformed range quantifier")
	}
	p.take()
	if high < low {
		return 0, 0, false, p.fail("range quantifier maximum is smaller than its minimum")
	}
	return low, high, true, nil
}

func (p *patternParser) count() (int, error) {
	start := p.pos
	for {
		ch, ok := p.peek(0)
		if !ok || ch < '0' || ch > '9' {
			break
		}
		p.take()
	}
	digits := string(p.text[start:p.pos])
	if digits == "" {
		return 0, p.fail("range quantifier needs a count")
	}
	trimmed := digits
	for len(trimmed) > 1 && trimmed[0] == '0' {
		trimmed = trimmed[1:]
	}
	if len(trimmed) > 4 {
		return 0, p.fail(fmt.Sprintf("range quantifier count exceeds %d", MaxCount))
	}
	value := 0
	for i := 0; i < len(trimmed); i++ {
		value = value*10 + int(trimmed[i]-'0')
	}
	if value > MaxCount {
		return 0, p.fail(fmt.Sprintf("range quantifier count exceeds %d", MaxCount))
	}
	return value, nil
}

func (p *patternParser) atom() (*astNode, error) {
	ch := p.take()
	switch ch {
	case '(':
		p.depth++
		if p.depth > MaxGroupDepth {
			return nil, p.fail(fmt.Sprintf("groups nest more than %d levels", MaxGroupDepth))
		}
		node, err := p.regexp()
		if err != nil {
			return nil, err
		}
		if c, ok := p.peek(0); !ok || c != ')' {
			return nil, p.fail("unclosed group")
		}
		p.take()
		p.depth--
		return node, nil
	case '.':
		return &astNode{kind: "set", set: dotSet}, nil
	case '[':
		cs, err := p.charClass()
		if err != nil {
			return nil, err
		}
		return &astNode{kind: "set", set: cs}, nil
	case '\\':
		cs, err := p.escape()
		if err != nil {
			return nil, err
		}
		return &astNode{kind: "set", set: cs}, nil
	case '^':
		return &astNode{kind: "bol"}, nil
	case '$':
		return &astNode{kind: "eol"}, nil
	case ')', '*', '+', '?', ']', '{', '|', '}':
		p.pos--
		return nil, p.fail(fmt.Sprintf("unescaped '%c'", ch))
	}
	return &astNode{kind: "set", set: &charSet{ranges: [][2]rune{{ch, ch}}}}, nil
}

func (p *patternParser) propertyEscape(positive bool) (*charSet, error) {
	if c, ok := p.peek(0); !ok || c != '{' {
		return nil, p.fail("property escape needs braces")
	}
	p.take()
	start := p.pos
	for {
		c, ok := p.peek(0)
		if !ok || c == '}' {
			break
		}
		p.take()
	}
	if c, ok := p.peek(0); !ok || c != '}' {
		return nil, p.fail("unclosed property escape")
	}
	name := string(p.text[start:p.pos])
	p.take()
	if !categories[name] {
		return nil, p.fail("unknown general category")
	}
	return &charSet{categories: []catCheck{{name: name, positive: positive}}}, nil
}

func (p *patternParser) escape() (*charSet, error) {
	ch, ok := p.peek(0)
	if !ok {
		return nil, p.fail("backslash at end of pattern")
	}
	p.take()
	if ch == 'p' || ch == 'P' {
		return p.propertyEscape(ch == 'p')
	}
	literal, ok := singleEscapes[ch]
	if !ok {
		p.pos--
		return nil, p.fail("unsupported escape")
	}
	return &charSet{ranges: [][2]rune{{literal, literal}}}, nil
}

func (p *patternParser) classChar() (rune, error) {
	ch, ok := p.peek(0)
	if !ok {
		return 0, p.fail("unclosed character class")
	}
	if ch == '\\' {
		p.take()
		nxt, ok := p.peek(0)
		if !ok {
			return 0, p.fail("backslash at end of pattern")
		}
		if nxt == 'p' || nxt == 'P' {
			return 0, p.fail("a property escape cannot be a range end")
		}
		literal, ok := singleEscapes[nxt]
		if !ok {
			return 0, p.fail("unsupported escape")
		}
		p.take()
		return literal, nil
	}
	if ch == ']' || ch == '[' || ch == '-' {
		return 0, p.fail(fmt.Sprintf("'%c' is not a class character here", ch))
	}
	p.take()
	return ch, nil
}

func (p *patternParser) cce1(cs *charSet) error {
	if c, ok := p.peek(0); ok && c == '\\' {
		if nxt, ok2 := p.peek(1); ok2 && (nxt == 'p' || nxt == 'P') {
			p.take()
			positive := p.take() == 'p'
			prop, err := p.propertyEscape(positive)
			if err != nil {
				return err
			}
			cs.categories = append(cs.categories, prop.categories...)
			return nil
		}
	}
	lo, err := p.classChar()
	if err != nil {
		return err
	}
	if c, ok := p.peek(0); ok && c == '-' {
		if nxt, ok2 := p.peek(1); ok2 && nxt != ']' {
			p.take()
			hi, err := p.classChar()
			if err != nil {
				return err
			}
			if lo > hi {
				return p.fail("class range is reversed")
			}
			cs.ranges = append(cs.ranges, [2]rune{lo, hi})
			return nil
		}
	}
	cs.ranges = append(cs.ranges, [2]rune{lo, lo})
	return nil
}

func (p *patternParser) charClass() (*charSet, error) {
	cs := &charSet{}
	if c, ok := p.peek(0); ok && c == '^' {
		p.take()
		cs.negated = true
	}
	if c, ok := p.peek(0); !ok {
		return nil, p.fail("empty character class")
	} else if c == '-' {
		p.take()
		cs.ranges = append(cs.ranges, [2]rune{'-', '-'})
	} else if c == ']' {
		return nil, p.fail("empty character class")
	} else {
		if err := p.cce1(cs); err != nil {
			return nil, err
		}
	}
	for {
		c, ok := p.peek(0)
		if !ok {
			return nil, p.fail("unclosed character class")
		}
		if c == ']' {
			p.take()
			break
		}
		if c == '-' {
			p.take()
			if nxt, ok2 := p.peek(0); !ok2 || nxt != ']' {
				return nil, p.fail("'-' inside a class must be first, last, or a range")
			}
			p.take()
			cs.ranges = append(cs.ranges, [2]rune{'-', '-'})
			break
		}
		if err := p.cce1(cs); err != nil {
			return nil, err
		}
	}
	return cs, nil
}

// astSize is the pattern size of SCHEMA_SPEC §14. Every sum and product saturates just above
// MaxStates, so a pattern of any size is measured without integer overflow.
func astSize(node *astNode) int {
	switch node.kind {
	case "set", "bol", "eol":
		return 1
	case "cat":
		total := 0
		for _, k := range node.kids {
			total = satAdd(total, astSize(k))
		}
		if total == 0 {
			return 1
		}
		return total
	case "alt":
		total := 0
		for _, k := range node.kids {
			total = satAdd(total, astSize(k))
		}
		return satAdd(total, satMul(2, len(node.kids)))
	}
	// rep
	s := astSize(node.child)
	if !node.hasMax {
		return satAdd(satAdd(satMul(node.low, s), s), 2)
	}
	return satAdd(satAdd(satMul(node.low, s), satMul(node.high-node.low, satAdd(s, 1))), 1)
}

// sizeCap is the saturation point of pattern-size arithmetic: any value above MaxStates.
const sizeCap = MaxStates + 1

func satAdd(a, b int) int {
	if a >= sizeCap || b >= sizeCap || a+b >= sizeCap {
		return sizeCap
	}
	return a + b
}

func satMul(a, b int) int {
	if a == 0 || b == 0 {
		return 0
	}
	if a >= sizeCap || b >= sizeCap || a > sizeCap/b {
		return sizeCap
	}
	return a * b
}

const (
	stateChar = iota
	stateSplit
	stateBol
	stateEol
	stateMatch
	stateJump
)

type nfaState struct {
	kind int
	set  *charSet
	out1 int
	out2 int
}

type nfaBuilder struct {
	states []nfaState
}

func (b *nfaBuilder) state(kind int, set *charSet) int {
	b.states = append(b.states, nfaState{kind: kind, set: set, out1: -1, out2: -1})
	return len(b.states) - 1
}

type outSlot struct {
	state int
	slot  int
}

func (b *nfaBuilder) build(node *astNode) (int, []outSlot) {
	switch node.kind {
	case "set":
		s := b.state(stateChar, node.set)
		return s, []outSlot{{s, 1}}
	case "bol", "eol":
		kind := stateBol
		if node.kind == "eol" {
			kind = stateEol
		}
		s := b.state(kind, nil)
		return s, []outSlot{{s, 1}}
	case "cat":
		if len(node.kids) == 0 {
			s := b.state(stateJump, nil)
			return s, []outSlot{{s, 1}}
		}
		start, outs := b.build(node.kids[0])
		for _, child := range node.kids[1:] {
			cstart, couts := b.build(child)
			b.patch(outs, cstart)
			outs = couts
		}
		return start, outs
	case "alt":
		branches := make([][2]interface{}, 0, len(node.kids))
		_ = branches
		type frag struct {
			start int
			outs  []outSlot
		}
		frags := make([]frag, 0, len(node.kids))
		for _, child := range node.kids {
			s, o := b.build(child)
			frags = append(frags, frag{s, o})
		}
		last := frags[len(frags)-1]
		start, outs := last.start, last.outs
		for i := len(frags) - 2; i >= 0; i-- {
			split := b.state(stateSplit, nil)
			b.states[split].out1 = frags[i].start
			b.states[split].out2 = start
			start = split
			outs = append(append([]outSlot{}, frags[i].outs...), outs...)
		}
		return start, outs
	}
	// rep
	child := node.child
	start := -1
	var outs []outSlot
	appendFrag := func(fs int, fo []outSlot) {
		if start == -1 {
			start = fs
		} else {
			b.patch(outs, fs)
		}
		outs = fo
	}
	for i := 0; i < node.low; i++ {
		fs, fo := b.build(child)
		appendFrag(fs, fo)
	}
	if !node.hasMax {
		split := b.state(stateSplit, nil)
		cstart, couts := b.build(child)
		b.states[split].out1 = cstart
		b.patch(couts, split)
		appendFrag(split, []outSlot{{split, 2}})
	} else {
		for i := node.low; i < node.high; i++ {
			split := b.state(stateSplit, nil)
			cstart, couts := b.build(child)
			b.states[split].out1 = cstart
			extra := append(append([]outSlot{}, couts...), outSlot{split, 2})
			appendFrag(split, extra)
		}
	}
	if start == -1 {
		s := b.state(stateJump, nil)
		return s, []outSlot{{s, 1}}
	}
	return start, outs
}

func (b *nfaBuilder) patch(outs []outSlot, target int) {
	for _, o := range outs {
		if o.slot == 1 {
			b.states[o.state].out1 = target
		} else {
			b.states[o.state].out2 = target
		}
	}
}

// Pattern is a compiled I-Regexp.
type Pattern struct {
	Source string
	states []nfaState
	start  int
}

func (p *Pattern) closure(seeds []int, pos, length int, marks []int, gen int) []int {
	var result []int
	stack := make([]int, 0, len(seeds))
	stack = append(stack, seeds...)
	for len(stack) > 0 {
		s := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		if s < 0 || marks[s] == gen {
			continue
		}
		marks[s] = gen
		st := &p.states[s]
		switch st.kind {
		case stateSplit:
			stack = append(stack, st.out2, st.out1)
		case stateJump:
			stack = append(stack, st.out1)
		case stateBol:
			if pos == 0 {
				stack = append(stack, st.out1)
			}
		case stateEol:
			if pos == length {
				stack = append(stack, st.out1)
			}
		default:
			result = append(result, s)
		}
	}
	return result
}

// FullMatch tests whether the whole subject matches.
func (p *Pattern) FullMatch(subject string) bool {
	runes := []rune(subject)
	length := len(runes)
	marks := make([]int, len(p.states))
	gen := 1
	current := p.closure([]int{p.start}, 0, length, marks, gen)
	pos := 0
	for _, cp := range runes {
		if len(current) == 0 {
			return false
		}
		var next []int
		for _, s := range current {
			st := &p.states[s]
			if st.kind == stateChar && st.set.contains(cp) {
				next = append(next, st.out1)
			}
		}
		pos++
		gen++
		current = p.closure(next, pos, length, marks, gen)
	}
	for _, s := range current {
		if p.states[s].kind == stateMatch {
			return true
		}
	}
	return false
}

// CompilePattern validates and compiles a pattern against the strict profile.
func CompilePattern(source string) (*Pattern, error) {
	parser := &patternParser{text: []rune(source)}
	ast, err := parser.parse()
	if err != nil {
		return nil, err
	}
	if astSize(ast) > MaxStates {
		return nil, &PatternError{Message: fmt.Sprintf("pattern size exceeds %d", MaxStates)}
	}
	builder := &nfaBuilder{}
	start, outs := builder.build(ast)
	match := builder.state(stateMatch, nil)
	builder.patch(outs, match)
	return &Pattern{Source: source, states: builder.states, start: start}, nil
}
