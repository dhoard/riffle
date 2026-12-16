package riffle

import (
	_ "embed"
	"fmt"
	"strings"
	"sync"
)

//go:embed meta-schema.riffle
var metaSchemaBytes []byte

// MetaSchemaText is the normative §15 meta-schema text embedded in the package.
var MetaSchemaText = string(metaSchemaBytes)

// MetaSchema returns the embedded meta-schema bytes.
func MetaSchema() []byte { return append([]byte(nil), metaSchemaBytes...) }

var scalarTypes = map[string]bool{"string": true, "integer": true, "decimal": true, "boolean": true}

var constraintsByType = map[string][]string{
	"string":  {"minLength", "maxLength", "notBlank", "pattern"},
	"integer": {"min", "max"},
	"decimal": {"min", "max", "minExclusive", "maxExclusive"},
}

var kindAlternatives = []string{"string", "map", "array", "null"}

var alternativeTypes = map[string]map[string]bool{
	"string": {"string": true, "integer": true, "decimal": true, "boolean": true},
	"map":    {"map": true, "taggedUnion": true},
	"array":  {"array": true},
	"null":   {"null": true},
}

type snode struct {
	value    Value
	path     *PathCell
	line     int
	column   int
	member   bool
	typ      string
	keyOrder []string
	keys     map[string]*snode
	otherKey *snode
	items    *snode
	caseKeys []string
	cases    map[string]*snode
	alts     map[string]*snode
	defName  string

	optional bool
	deflt    *Value

	minLength *int64
	maxLength *int64
	notBlank  bool
	patText   string
	pat       *Pattern
	patErr    error

	values []Value

	min, max           *int64
	minD, maxD         *Decimal
	minExcl, maxExcl   bool
	keyPatText         string
	keyPat             *Pattern
	keyPatErr          error
	minKeys, maxKeys   *int64
	rules              []Value
	minItems, maxItems *int64
	unique             bool
	uniqueKey          string
	discriminator      string
}

func countOf(v Value, ok bool) (*int64, error) {
	if !ok {
		return nil, nil
	}
	n, err := InterpretInt64(v.str)
	if err != nil {
		return nil, err
	}
	return &n, nil
}

func intOf(v Value, ok bool) (*int64, error) {
	if !ok {
		return nil, nil
	}
	n, err := InterpretInt64(v.str)
	if err != nil {
		return nil, err
	}
	return &n, nil
}

func decOf(v Value, ok bool) (*Decimal, error) {
	if !ok {
		return nil, nil
	}
	d, err := InterpretDecimal(v.str)
	if err != nil {
		return nil, err
	}
	return &d, nil
}

func tryCompile(text string) (*Pattern, error) {
	p, err := CompilePattern(text)
	if err != nil {
		return nil, err
	}
	return p, nil
}

func newSNode(value Value, path *PathCell, member bool) (*snode, error) {
	e := value.index
	get := func(k string) (Value, bool) {
		i, ok := e[k]
		if !ok {
			return Value{}, false
		}
		return value.entries[i].Value, true
	}
	n := &snode{
		value: value, path: path, line: value.line, column: value.column, member: member,
		keys: map[string]*snode{}, cases: map[string]*snode{}, alts: map[string]*snode{},
	}
	typV, _ := get("type")
	n.typ = typV.str
	if _, ok := get("optional"); ok {
		n.optional = true
	}
	if d, ok := get("default"); ok {
		cp := d
		n.deflt = &cp
	}
	switch n.typ {
	case "string":
		var err error
		if n.minLength, err = countOf(get("minLength")); err != nil {
			return nil, err
		}
		if n.maxLength, err = countOf(get("maxLength")); err != nil {
			return nil, err
		}
		if _, ok := get("notBlank"); ok {
			n.notBlank = true
		}
		if p, ok := get("pattern"); ok {
			n.patText = p.str
			n.pat, n.patErr = tryCompile(p.str)
		}
		if vals, ok := get("values"); ok {
			n.values = vals.Items()
		}
	case "integer":
		var err error
		if n.min, err = intOf(get("min")); err != nil {
			return nil, err
		}
		if n.max, err = intOf(get("max")); err != nil {
			return nil, err
		}
		if vals, ok := get("values"); ok {
			n.values = vals.Items()
		}
	case "decimal":
		var err error
		if n.minD, err = decOf(get("min")); err != nil {
			return nil, err
		}
		if n.maxD, err = decOf(get("max")); err != nil {
			return nil, err
		}
		if _, ok := get("minExclusive"); ok {
			n.minExcl = true
		}
		if _, ok := get("maxExclusive"); ok {
			n.maxExcl = true
		}
		if vals, ok := get("values"); ok {
			n.values = vals.Items()
		}
	case "map":
		if p, ok := get("keyPattern"); ok {
			n.keyPatText = p.str
			n.keyPat, n.keyPatErr = tryCompile(p.str)
		}
		var err error
		if n.minKeys, err = countOf(get("minKeys")); err != nil {
			return nil, err
		}
		if n.maxKeys, err = countOf(get("maxKeys")); err != nil {
			return nil, err
		}
		if r, ok := get("rules"); ok {
			n.rules = r.Items()
		}
	case "array":
		var err error
		if n.minItems, err = countOf(get("minItems")); err != nil {
			return nil, err
		}
		if n.maxItems, err = countOf(get("maxItems")); err != nil {
			return nil, err
		}
		if _, ok := get("unique"); ok {
			n.unique = true
		}
		if u, ok := get("uniqueKey"); ok {
			n.uniqueKey = u.str
		}
	case "ref":
		d, _ := get("definition")
		n.defName = d.str
	case "taggedUnion":
		d, _ := get("discriminator")
		n.discriminator = d.str
	}
	return n, nil
}

func buildNodes(doc Value) (*snode, map[string]*snode, []string, error) {
	defs := map[string]*snode{}
	var defNames []string
	rootVal, _ := doc.Lookup("root")
	root, err := newSNode(rootVal, &PathCell{Key: "root"}, false)
	if err != nil {
		return nil, nil, nil, err
	}
	var stack []*snode
	stack = append(stack, root)
	if defsVal, ok := doc.Lookup("definitions"); ok && defsVal.kind == KindMap {
		defsPath := &PathCell{Key: "definitions"}
		for _, e := range defsVal.entries {
			node, err := newSNode(e.Value, &PathCell{Parent: defsPath, Key: e.Key}, false)
			if err != nil {
				return nil, nil, nil, err
			}
			defs[e.Key] = node
			defNames = append(defNames, e.Key)
			stack = append(stack, node)
		}
	}
	for len(stack) > 0 {
		node := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		switch node.typ {
		case "map":
			if keysVal, ok := node.value.Lookup("keys"); ok && keysVal.kind == KindMap {
				keysPath := &PathCell{Parent: node.path, Key: "keys"}
				for _, e := range keysVal.entries {
					child, err := newSNode(e.Value, &PathCell{Parent: keysPath, Key: e.Key}, true)
					if err != nil {
						return nil, nil, nil, err
					}
					node.keyOrder = append(node.keyOrder, e.Key)
					node.keys[e.Key] = child
					stack = append(stack, child)
				}
			}
			if okVal, ok := node.value.Lookup("otherKeys"); ok {
				child, err := newSNode(okVal, &PathCell{Parent: node.path, Key: "otherKeys"}, false)
				if err != nil {
					return nil, nil, nil, err
				}
				node.otherKey = child
				stack = append(stack, child)
			}
		case "array":
			itemsVal, _ := node.value.Lookup("items")
			child, err := newSNode(itemsVal, &PathCell{Parent: node.path, Key: "items"}, false)
			if err != nil {
				return nil, nil, nil, err
			}
			node.items = child
			stack = append(stack, child)
		case "taggedUnion":
			casesVal, _ := node.value.Lookup("cases")
			casesPath := &PathCell{Parent: node.path, Key: "cases"}
			for _, e := range casesVal.entries {
				child, err := newSNode(e.Value, &PathCell{Parent: casesPath, Key: e.Key}, false)
				if err != nil {
					return nil, nil, nil, err
				}
				node.caseKeys = append(node.caseKeys, e.Key)
				node.cases[e.Key] = child
				stack = append(stack, child)
			}
		case "kindUnion":
			for _, alt := range kindAlternatives {
				if av, ok := node.value.Lookup(alt); ok {
					child, err := newSNode(av, &PathCell{Parent: node.path, Key: alt}, false)
					if err != nil {
						return nil, nil, nil, err
					}
					node.alts[alt] = child
					stack = append(stack, child)
				}
			}
		}
	}
	return root, defs, defNames, nil
}

func resolveNode(node *snode, defs map[string]*snode) *snode {
	seen := map[*snode]bool{}
	for node != nil && node.typ == "ref" {
		if seen[node] {
			return nil
		}
		seen[node] = true
		node = defs[node.defName]
	}
	return node
}

func hasUnusableReference(node *snode, defs map[string]*snode) bool {
	seen := map[*snode]bool{}
	pending := []*snode{node}
	for len(pending) > 0 {
		current := pending[len(pending)-1]
		pending = pending[:len(pending)-1]
		if current == nil || seen[current] {
			continue
		}
		seen[current] = true
		if resolveNode(current, defs) == nil {
			return true
		}
		for kind, alt := range current.alts {
			resolved := resolveNode(alt, defs)
			if resolved == nil || !alternativeTypes[kind][resolved.typ] {
				return true
			}
		}
		for _, caseNode := range current.cases {
			resolved := resolveNode(caseNode, defs)
			if resolved == nil || resolved.typ != "map" {
				return true
			}
		}
		pending = append(pending, walkChildren(current)...)
		if current.typ == "ref" {
			if target := defs[current.defName]; target != nil {
				pending = append(pending, target)
			}
		}
	}
	return false
}

func walkChildren(node *snode) []*snode {
	var out []*snode
	for _, k := range node.keyOrder {
		out = append(out, node.keys[k])
	}
	if node.otherKey != nil {
		out = append(out, node.otherKey)
	}
	if node.items != nil {
		out = append(out, node.items)
	}
	for _, k := range node.caseKeys {
		out = append(out, node.cases[k])
	}
	for _, alt := range kindAlternatives {
		if child, ok := node.alts[alt]; ok {
			out = append(out, child)
		}
	}
	return out
}

func documentChildren(node *snode) []*snode {
	var out []*snode
	for _, e := range node.value.entries {
		kw := e.Key
		switch {
		case kw == "keys" && node.typ == "map":
			for _, k := range node.keyOrder {
				out = append(out, node.keys[k])
			}
		case kw == "otherKeys" && node.typ == "map":
			out = append(out, node.otherKey)
		case kw == "items" && node.typ == "array":
			out = append(out, node.items)
		case kw == "cases" && node.typ == "taggedUnion":
			for _, k := range node.caseKeys {
				out = append(out, node.cases[k])
			}
		case node.typ == "kindUnion" && containsString(kindAlternatives, kw):
			out = append(out, node.alts[kw])
		}
	}
	return out
}

func containsString(list []string, target string) bool {
	for _, s := range list {
		if s == target {
			return true
		}
	}
	return false
}

func cloneShallow(value Value) Value {
	switch value.kind {
	case KindString:
		return Value{kind: KindString, str: value.str}
	case KindNull:
		return Value{kind: KindNull}
	case KindMap:
		return Value{kind: KindMap, index: map[string]int{}}
	default:
		return Value{kind: KindArray}
	}
}

// cloneWithoutLocation deep copies a value with no source metadata.
func cloneWithoutLocation(value Value) Value {
	top := cloneShallow(value)
	type item struct {
		src Value
		dst *Value
	}
	stack := []item{{value, &top}}
	for len(stack) > 0 {
		it := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		if it.src.kind == KindMap {
			for _, e := range it.src.entries {
				cp := cloneShallow(e.Value)
				it.dst.index[e.Key] = len(it.dst.entries)
				it.dst.entries = append(it.dst.entries, Entry{Key: e.Key, Value: cp})
				if e.Value.kind == KindMap || e.Value.kind == KindArray {
					childPtr := &it.dst.entries[len(it.dst.entries)-1].Value
					stack = append(stack, item{e.Value, childPtr})
				}
			}
		} else if it.src.kind == KindArray {
			for _, child := range it.src.items {
				cp := cloneShallow(child)
				it.dst.items = append(it.dst.items, cp)
				if child.kind == KindMap || child.kind == KindArray {
					childPtr := &it.dst.items[len(it.dst.items)-1]
					stack = append(stack, item{child, childPtr})
				}
			}
		}
	}
	return top
}

// validator holds state for one validation run.
type validator struct {
	defs     map[string]*snode
	lenient  bool
	problems []Problem
	interner *semanticInterner
	allowed  map[*snode]map[string]bool
}

func newValidator(defs map[string]*snode, lenient bool) *validator {
	return &validator{defs: defs, lenient: lenient, interner: newSemanticInterner(), allowed: map[*snode]map[string]bool{}}
}

func (v *validator) add(category string, path *PathCell, value Value, reason string, atKey bool) {
	col := value.column
	if atKey {
		col = 0
	}
	v.problems = append(v.problems, Problem{Category: category, PathCell: path, Line: value.line, Column: col, Reason: reason})
}

func (v *validator) selectNode(value Value, node *snode, path *PathCell) *snode {
	seen := map[*snode]bool{}
	for node != nil {
		if seen[node] {
			return nil
		}
		seen[node] = true
		switch node.typ {
		case "ref":
			target := v.defs[node.defName]
			if target == nil {
				return nil
			}
			node = target
		case "kindUnion":
			alt := node.alts[value.kind.String()]
			if alt == nil {
				v.add("WRONG_KIND", path, value, "no kindUnion alternative accepts this kind", false)
				return nil
			}
			node = alt
		case "taggedUnion":
			if value.kind != KindMap {
				v.add("WRONG_KIND", path, value, "a taggedUnion requires a map", false)
				return nil
			}
			disc := node.discriminator
			member, ok := value.Lookup(disc)
			if !ok {
				v.add("MISSING", childPath(path, disc), value, fmt.Sprintf("missing discriminator '%s'", disc), false)
				return nil
			}
			if member.kind != KindString {
				v.add("WRONG_KIND", childPath(path, disc), member, "the discriminator must be a string", false)
				return nil
			}
			caseNode := node.cases[member.str]
			if caseNode == nil {
				v.add("NOT_ALLOWED", childPath(path, disc), member, "discriminator is not one of: "+strings.Join(node.caseKeys, ", "), false)
				return nil
			}
			node = caseNode
		default:
			return node
		}
	}
	return nil
}

func (v *validator) comparisonKey(value Value, typeName string) string {
	if value.kind == KindString {
		if typeName == "integer" {
			if n, err := InterpretInt64(value.str); err == nil {
				return "i\x00" + decimalFromInt(n).Key()
			}
		} else if typeName == "decimal" {
			if d, err := InterpretDecimal(value.str); err == nil {
				return "d\x00" + d.Key()
			}
		}
	}
	return "v\x00" + strconvItoa(v.interner.ident(value))
}

func (v *validator) scalarType(node *snode) string {
	if node == nil {
		return ""
	}
	resolved := resolveNode(node, v.defs)
	if resolved != nil && scalarTypes[resolved.typ] {
		return resolved.typ
	}
	return ""
}

func (v *validator) allowedKeys(node *snode) map[string]bool {
	if cached, ok := v.allowed[node]; ok {
		return cached
	}
	set := make(map[string]bool, len(node.values))
	for _, item := range node.values {
		set[v.comparisonKey(item, node.typ)] = true
	}
	v.allowed[node] = set
	return set
}

const (
	taskValidate = iota
	taskMapFinish
	taskArrayFinish
	taskMapNext
)

type validateTask struct {
	kind  int
	value Value
	node  *snode
	path  *PathCell
	index int
}

func (v *validator) validateIterative(value Value, node *snode, path *PathCell) {
	stack := []validateTask{{kind: taskValidate, value: value, node: node, path: path}}
	for len(stack) > 0 {
		task := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		switch task.kind {
		case taskValidate:
			v.runValidate(task, &stack)
		case taskMapFinish:
			v.finishMap(task.value, task.node, task.path)
		case taskArrayFinish:
			v.finishArray(task.value, task.node, task.path)
		case taskMapNext:
			v.mapNext(task, &stack)
		}
	}
}

func (v *validator) runValidate(task validateTask, stack *[]validateTask) {
	node := v.selectNode(task.value, task.node, task.path)
	if node == nil {
		return
	}
	value, path := task.value, task.path
	switch node.typ {
	case "any":
		return
	case "null":
		if value.kind != KindNull {
			v.add("WRONG_KIND", path, value, "expected null", false)
		}
		return
	case "string", "integer", "decimal", "boolean":
		if value.kind != KindString {
			v.add("WRONG_KIND", path, value, "expected a string ("+node.typ+")", false)
			return
		}
		v.checkScalar(value, node, path)
		return
	case "map":
		if value.kind != KindMap {
			v.add("WRONG_KIND", path, value, "expected a map", false)
			return
		}
		*stack = append(*stack, validateTask{kind: taskMapFinish, value: value, node: node, path: path})
		*stack = append(*stack, validateTask{kind: taskMapNext, value: value, node: node, path: path, index: 0})
		return
	case "array":
		if value.kind != KindArray {
			v.add("WRONG_KIND", path, value, "expected an array", false)
			return
		}
		*stack = append(*stack, validateTask{kind: taskArrayFinish, value: value, node: node, path: path})
		for i := len(value.items) - 1; i >= 0; i-- {
			*stack = append(*stack, validateTask{kind: taskValidate, value: value.items[i], node: node.items, path: childIndexPath(path, i)})
		}
	}
}

func (v *validator) mapNext(task validateTask, stack *[]validateTask) {
	if task.index >= len(task.value.entries) {
		return
	}
	e := task.value.entries[task.index]
	node := task.node
	path := task.path
	childPath := childPath(path, e.Key)
	member := node.keys[e.Key]
	if member != nil {
		*stack = append(*stack, validateTask{kind: taskMapNext, value: task.value, node: node, path: path, index: task.index + 1})
		*stack = append(*stack, validateTask{kind: taskValidate, value: e.Value, node: member, path: childPath})
		return
	}
	if node.otherKey != nil {
		if node.keyPat != nil && !node.keyPat.FullMatch(e.Key) {
			v.add("PATTERN_MISMATCH", childPath, e.Value, "key does not match keyPattern "+node.keyPatText, true)
		}
		*stack = append(*stack, validateTask{kind: taskMapNext, value: task.value, node: node, path: path, index: task.index + 1})
		*stack = append(*stack, validateTask{kind: taskValidate, value: e.Value, node: node.otherKey, path: childPath})
		return
	}
	v.add("UNKNOWN_KEY", childPath, e.Value, "key is not declared", true)
	*stack = append(*stack, validateTask{kind: taskMapNext, value: task.value, node: node, path: path, index: task.index + 1})
}

func (v *validator) finishMap(value Value, node *snode, path *PathCell) {
	entries := value.entries
	for _, name := range node.keyOrder {
		member := node.keys[name]
		if !member.optional {
			if _, ok := value.Lookup(name); !ok {
				v.add("MISSING", childPath(path, name), value, fmt.Sprintf("required member '%s' is absent", name), false)
			}
		}
	}
	count := int64(len(entries))
	if node.minKeys != nil && count < *node.minKeys {
		v.add("INVALID_SIZE", path, value, fmt.Sprintf("fewer than minKeys %d", *node.minKeys), false)
	} else if node.maxKeys != nil && count > *node.maxKeys {
		v.add("INVALID_SIZE", path, value, fmt.Sprintf("more than maxKeys %d", *node.maxKeys), false)
	}
	for _, rule := range node.rules {
		v.checkRule(rule, value, node, path)
	}
}

func (v *validator) finishArray(value Value, node *snode, path *PathCell) {
	items := value.items
	count := int64(len(items))
	if node.minItems != nil && count < *node.minItems {
		v.add("INVALID_SIZE", path, value, fmt.Sprintf("fewer than minItems %d", *node.minItems), false)
	} else if node.maxItems != nil && count > *node.maxItems {
		v.add("INVALID_SIZE", path, value, fmt.Sprintf("more than maxItems %d", *node.maxItems), false)
	}
	if node.unique {
		typeName := v.scalarType(node.items)
		seen := map[string]bool{}
		for i, element := range items {
			key := v.comparisonKey(element, typeName)
			if seen[key] {
				v.add("DUPLICATE", childIndexPath(path, i), element, "duplicates an earlier element", false)
			} else {
				seen[key] = true
			}
		}
	} else if node.uniqueKey != "" {
		name := node.uniqueKey
		seen := map[string]bool{}
		for i, element := range items {
			if element.kind != KindMap {
				continue
			}
			member, ok := element.Lookup(name)
			if !ok {
				continue
			}
			memberNode := v.uniqueMemberNode(node.items, element, name)
			typeName := v.scalarType(memberNode)
			key := v.comparisonKey(member, typeName)
			if seen[key] {
				v.add("DUPLICATE", childIndexPath(path, i), element, fmt.Sprintf("duplicates the '%s' of an earlier element", name), false)
			} else {
				seen[key] = true
			}
		}
	}
}

func (v *validator) uniqueMemberNode(node *snode, element Value, name string) *snode {
	seen := map[*snode]bool{}
	for node != nil {
		if seen[node] {
			return nil
		}
		seen[node] = true
		switch node.typ {
		case "ref":
			node = v.defs[node.defName]
		case "kindUnion":
			node = node.alts["map"]
		case "taggedUnion":
			disc, ok := element.Lookup(node.discriminator)
			if ok && disc.kind == KindString {
				node = node.cases[disc.str]
			} else {
				node = nil
			}
		default:
			if node.typ != "map" {
				return nil
			}
			member := node.keys[name]
			if member == nil {
				member = node.otherKey
			}
			return member
		}
	}
	return nil
}

func (v *validator) checkScalar(value Value, node *snode, path *PathCell) {
	text := value.str
	switch node.typ {
	case "integer":
		number, err := InterpretInt64(text)
		if err != nil {
			ae := err.(*AccessError)
			reason := "not a 64-bit integer"
			if ae.Category != "INVALID_FORMAT" {
				reason = "outside the signed 64-bit range"
			}
			v.add(ae.Category, path, value, reason, false)
			return
		}
		if node.min != nil && number < *node.min {
			v.add("OUT_OF_RANGE", path, value, fmt.Sprintf("below the minimum %d", *node.min), false)
		} else if node.max != nil && number > *node.max {
			v.add("OUT_OF_RANGE", path, value, fmt.Sprintf("above the maximum %d", *node.max), false)
		}
		if node.values != nil {
			key := "i\x00" + decimalFromInt(number).Key()
			if !v.allowedKeys(node)[key] {
				v.add("NOT_ALLOWED", path, value, "not one of the allowed values", false)
			}
		}
	case "decimal":
		number, err := InterpretDecimal(text)
		if err != nil {
			ae := err.(*AccessError)
			reason := "not a decimal"
			if ae.Category != "INVALID_FORMAT" {
				reason = "decimal exponent outside the supported range"
			}
			v.add(ae.Category, path, value, reason, false)
			return
		}
		if node.minD != nil && (CompareDecimals(number, *node.minD) < 0 || (node.minExcl && CompareDecimals(number, *node.minD) == 0)) {
			v.add("OUT_OF_RANGE", path, value, "below the minimum", false)
		} else if node.maxD != nil && (CompareDecimals(number, *node.maxD) > 0 || (node.maxExcl && CompareDecimals(number, *node.maxD) == 0)) {
			v.add("OUT_OF_RANGE", path, value, "above the maximum", false)
		}
		if node.values != nil {
			key := "d\x00" + number.Key()
			if !v.allowedKeys(node)[key] {
				v.add("NOT_ALLOWED", path, value, "not one of the allowed values", false)
			}
		}
	case "boolean":
		if text != "true" && text != "false" {
			v.add("INVALID_FORMAT", path, value, "not a boolean (true or false)", false)
		}
	default: // string
		if node.values != nil {
			key := "v\x00" + strconvItoa(v.interner.ident(value))
			if !v.allowedKeys(node)[key] {
				v.add("NOT_ALLOWED", path, value, "not one of the allowed values", false)
			}
			return
		}
		length := int64(len([]rune(text)))
		if node.minLength != nil && length < *node.minLength {
			v.add("INVALID_LENGTH", path, value, fmt.Sprintf("shorter than minLength %d", *node.minLength), false)
		} else if node.maxLength != nil && length > *node.maxLength {
			v.add("INVALID_LENGTH", path, value, fmt.Sprintf("longer than maxLength %d", *node.maxLength), false)
		}
		if node.notBlank {
			blank := true
			for _, r := range text {
				if r != '\t' && r != '\n' && r != '\r' && r != ' ' {
					blank = false
					break
				}
			}
			if blank {
				v.add("BLANK", path, value, "must not be blank", false)
			}
		}
		if node.pat != nil && !node.pat.FullMatch(text) {
			v.add("PATTERN_MISMATCH", path, value, "does not match pattern "+node.patText, false)
		}
	}
}

func (v *validator) checkRule(rule Value, value Value, node *snode, path *PathCell) {
	name, _ := rule.Lookup("rule")
	entries := value
	switch name.str {
	case "memberOf":
		keyNameV, _ := rule.Lookup("key")
		arrayNameV, _ := rule.Lookup("array")
		keyName, arrayName := keyNameV.str, arrayNameV.str
		keyValue, hasKey := entries.Lookup(keyName)
		arrayValue, hasArray := entries.Lookup(arrayName)
		if !hasKey || !hasArray {
			return
		}
		if arrayValue.kind != KindArray {
			return
		}
		typeName := v.scalarType(node.keys[keyName])
		wanted := v.comparisonKey(keyValue, typeName)
		for _, element := range arrayValue.items {
			if v.comparisonKey(element, typeName) == wanted {
				return
			}
		}
		v.add("RULE_VIOLATION", childPath(path, keyName), keyValue,
			fmt.Sprintf("memberOf: '%s' is not an element of '%s'", keyName, arrayName), false)
		return
	}
	keysV, _ := rule.Lookup("keys")
	var names []string
	for _, item := range keysV.Items() {
		names = append(names, item.str)
	}
	present := 0
	for _, n := range names {
		if _, ok := entries.Lookup(n); ok {
			present++
		}
	}
	var ok bool
	switch name.str {
	case "exactlyOne":
		ok = present == 1
	case "atMostOne":
		ok = present <= 1
	case "allOrNone":
		ok = present == 0 || present == len(names)
	case "requires":
		keyV, _ := rule.Lookup("key")
		_, present0 := entries.Lookup(keyV.str)
		ok = !present0 || present == len(names)
	default:
		ok = true
	}
	if !ok {
		v.add("RULE_VIOLATION", path, value, fmt.Sprintf("%s rule on keys: %s", name.str, strings.Join(names, ", ")), false)
	}
}

func validateTree(defs map[string]*snode, node *snode, value Value, path *PathCell, lenient bool) []Problem {
	v := newValidator(defs, lenient)
	v.validateIterative(value, node, path)
	return v.problems
}

// ------------------------------------------------------------------------------------------------
// Defaults (§13)

type filler struct {
	defs map[string]*snode
}

func (f *filler) selectNode(value Value, node *snode) *snode {
	seen := map[*snode]bool{}
	for node != nil {
		if seen[node] {
			return nil
		}
		seen[node] = true
		switch node.typ {
		case "ref":
			node = f.defs[node.defName]
		case "kindUnion":
			node = node.alts[value.kind.String()]
		case "taggedUnion":
			if value.kind != KindMap {
				return nil
			}
			disc, ok := value.Lookup(node.discriminator)
			if ok && disc.kind == KindString {
				node = node.cases[disc.str]
			} else {
				node = nil
			}
		default:
			return node
		}
	}
	return nil
}

func newMapFromEntries(entries []Entry, template Value) Value {
	v := Value{kind: KindMap, entries: entries, index: make(map[string]int, len(entries)), line: template.line, column: template.column, path: template.path}
	for i, e := range entries {
		v.index[e.Key] = i
	}
	return v
}

func newArrayFromItems(items []Value, template Value) Value {
	return Value{kind: KindArray, items: items, line: template.line, column: template.column, path: template.path}
}

type fillSlot struct {
	key     string
	isConst bool
	constV  Value
	childV  Value
	childN  *snode
}

const (
	fillFrameFill = iota
	fillFrameMap
	fillFrameArray
)

type fillFrame struct {
	kind     int
	value    Value
	node     *snode
	resolved *snode

	slots      []fillSlot
	slotIdx    int
	waiting    bool
	pendingKey string

	items     []Value
	itemNodes []*snode
	outItems  []Value

	outEntries []Entry
	template   Value
}

func (f *filler) fill(rootValue Value, rootNode *snode) Value {
	stack := []*fillFrame{{kind: fillFrameFill, value: rootValue, node: rootNode}}
	var result Value
	for len(stack) > 0 {
		fr := stack[len(stack)-1]
		switch fr.kind {
		case fillFrameFill:
			resolved := f.selectNode(fr.value, fr.node)
			if resolved == nil {
				result = fr.value
				stack = stack[:len(stack)-1]
				continue
			}
			if resolved.typ == "map" && fr.value.kind == KindMap {
				var slots []fillSlot
				for _, e := range fr.value.entries {
					member := resolved.keys[e.Key]
					if member == nil {
						member = resolved.otherKey
					}
					if member != nil {
						slots = append(slots, fillSlot{key: e.Key, childV: e.Value, childN: member})
					} else {
						slots = append(slots, fillSlot{key: e.Key, isConst: true, constV: e.Value})
					}
				}
				for _, name := range resolved.keyOrder {
					member := resolved.keys[name]
					if _, present := fr.value.Lookup(name); present {
						continue
					}
					if member.optional && member.deflt != nil {
						inserted := cloneWithoutLocation(*member.deflt)
						slots = append(slots, fillSlot{key: name, childV: inserted, childN: member})
					}
				}
				stack[len(stack)-1] = &fillFrame{kind: fillFrameMap, resolved: resolved, slots: slots, template: fr.value}
				continue
			}
			if resolved.typ == "array" && fr.value.kind == KindArray {
				stack[len(stack)-1] = &fillFrame{kind: fillFrameArray, resolved: resolved, items: fr.value.items, template: fr.value}
				continue
			}
			result = fr.value
			stack = stack[:len(stack)-1]
		case fillFrameMap:
			if fr.waiting {
				fr.waiting = false
				fr.outEntries = append(fr.outEntries, Entry{Key: fr.pendingKey, Value: result})
				fr.slotIdx++
				continue
			}
			if fr.slotIdx >= len(fr.slots) {
				out := newMapFromEntries(fr.outEntries, fr.template)
				result = out
				stack = stack[:len(stack)-1]
				continue
			}
			slot := fr.slots[fr.slotIdx]
			if slot.isConst {
				fr.outEntries = append(fr.outEntries, Entry{Key: slot.key, Value: slot.constV})
				fr.slotIdx++
				continue
			}
			fr.waiting = true
			fr.pendingKey = slot.key
			stack = append(stack, &fillFrame{kind: fillFrameFill, value: slot.childV, node: slot.childN})
		case fillFrameArray:
			if fr.waiting {
				fr.waiting = false
				fr.outItems = append(fr.outItems, result)
				fr.slotIdx++
				continue
			}
			if fr.slotIdx >= len(fr.items) {
				out := newArrayFromItems(fr.outItems, fr.template)
				result = out
				stack = stack[:len(stack)-1]
				continue
			}
			fr.waiting = true
			stack = append(stack, &fillFrame{kind: fillFrameFill, value: fr.items[fr.slotIdx], node: fr.resolved.items})
		}
	}
	return result
}

// ------------------------------------------------------------------------------------------------
// Loading (§11)

type loader struct {
	doc      Value
	root     *snode
	defs     map[string]*snode
	defNames []string
	problems []Problem
}

func (l *loader) problem(category string, path *PathCell, value Value, reason string) Problem {
	return Problem{Category: category, PathCell: path, Line: value.line, Column: value.column, Reason: reason}
}

func (l *loader) run() []Problem {
	visitedDefs := map[string]bool{}
	for _, e := range l.doc.entries {
		if e.Key == "root" {
			l.walk(l.root, visitedDefs)
		} else if e.Key == "definitions" {
			for _, name := range l.defNames {
				if !visitedDefs[name] {
					visitedDefs[name] = true
					l.walk(l.defs[name], visitedDefs)
				}
			}
		}
	}
	l.unusedPass()
	l.circularPass()
	return l.problems
}

func (l *loader) walk(start *snode, visitedDefs map[string]bool) {
	stack := []*snode{start}
	for len(stack) > 0 {
		node := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		if found := l.checkNode(node); found != nil {
			l.problems = append(l.problems, *found)
		}
		children := walkChildren(node)
		if node.typ == "ref" {
			if target, ok := l.defs[node.defName]; ok && !visitedDefs[node.defName] {
				visitedDefs[node.defName] = true
				children = append(children, target)
			}
		}
		for i := len(children) - 1; i >= 0; i-- {
			stack = append(stack, children[i])
		}
	}
}

func (l *loader) checkNode(node *snode) *Problem {
	checks := []func(*snode) *Problem{
		l.checkConstraints, l.checkPatterns, l.checkTaggedUnion, l.checkKindUnion,
		l.checkRef, l.checkRoot, l.checkDefault, l.checkRules,
	}
	for _, check := range checks {
		if found := check(node); found != nil {
			return found
		}
	}
	return nil
}

func (l *loader) checkConstraints(node *snode) *Problem {
	bad := func(reason string) *Problem {
		p := l.problem("INVALID_CONSTRAINT", node.path, node.value, reason)
		return &p
	}
	_, hasValues := node.value.Lookup("values")
	hasConstraint := false
	for _, kw := range constraintsByType[node.typ] {
		if _, ok := node.value.Lookup(kw); ok {
			hasConstraint = true
		}
	}
	if hasValues && hasConstraint {
		return bad("values cannot be combined with another constraint")
	}
	if node.minLength != nil && node.maxLength != nil && *node.minLength > *node.maxLength {
		return bad("minLength is greater than maxLength")
	}
	if node.typ == "integer" && node.min != nil && node.max != nil && *node.min > *node.max {
		return bad("min is greater than max")
	}
	if node.typ == "decimal" && node.minD != nil && node.maxD != nil {
		c := CompareDecimals(*node.minD, *node.maxD)
		if c > 0 || (c == 0 && (node.minExcl || node.maxExcl)) {
			return bad("min and max leave an empty range")
		}
	}
	if node.minKeys != nil && node.maxKeys != nil && *node.minKeys > *node.maxKeys {
		return bad("minKeys is greater than maxKeys")
	}
	if node.minItems != nil && node.maxItems != nil && *node.minItems > *node.maxItems {
		return bad("minItems is greater than maxItems")
	}
	if node.typ == "decimal" && ((node.minExcl && node.minD == nil) || (node.maxExcl && node.maxD == nil)) {
		return bad("an exclusive flag requires its bound")
	}
	if node.typ == "map" && node.keyPatText != "" && node.otherKey == nil {
		return bad("keyPattern requires otherKeys")
	}
	if node.typ == "array" && node.unique && node.uniqueKey != "" {
		return bad("unique and uniqueKey cannot both appear")
	}
	_, hasOptional := node.value.Lookup("optional")
	_, hasDefault := node.value.Lookup("default")
	if !node.member && (hasOptional || hasDefault) {
		return bad("optional and default are allowed only on a member node")
	}
	if hasDefault && !hasOptional {
		return bad("default requires optional : true")
	}
	if node.values != nil {
		keyer := newValidator(l.defs, false)
		seen := map[string]bool{}
		for _, item := range node.values {
			key := keyer.comparisonKey(item, node.typ)
			if seen[key] {
				return bad("values holds two equal entries")
			}
			seen[key] = true
		}
	}
	return nil
}

func (l *loader) checkPatterns(node *snode) *Problem {
	if node.typ == "string" && node.patErr != nil {
		patVal, _ := node.value.Lookup("pattern")
		p := l.problem("INVALID_PATTERN", &PathCell{Parent: node.path, Key: "pattern"}, patVal,
			fmt.Sprintf("not a valid I-Regexp: %v", node.patErr))
		return &p
	}
	if node.typ == "map" && node.keyPatErr != nil {
		patVal, _ := node.value.Lookup("keyPattern")
		p := l.problem("INVALID_PATTERN", &PathCell{Parent: node.path, Key: "keyPattern"}, patVal,
			fmt.Sprintf("not a valid I-Regexp: %v", node.keyPatErr))
		return &p
	}
	return nil
}

func (l *loader) checkTaggedUnion(node *snode) *Problem {
	if node.typ != "taggedUnion" {
		return nil
	}
	disc := node.discriminator
	for _, caseName := range node.caseKeys {
		caseNode := node.cases[caseName]
		resolved := resolveNode(caseNode, l.defs)
		if resolved == nil {
			continue
		}
		usable := false
		if resolved.typ == "map" {
			member := resolved.keys[disc]
			if member != nil && !member.optional {
				memberResolved := resolveNode(member, l.defs)
				usable = memberResolved == nil || memberResolved.typ == "string"
			}
		}
		if !usable {
			p := l.problem("INVALID_CONSTRAINT", caseNode.path, caseNode.value,
				fmt.Sprintf("case must be a map declaring '%s' as a required string member", disc))
			return &p
		}
	}
	return nil
}

func (l *loader) checkKindUnion(node *snode) *Problem {
	if node.typ != "kindUnion" {
		return nil
	}
	if len(node.alts) < 2 {
		p := l.problem("INVALID_CONSTRAINT", node.path, node.value, "a kindUnion declares at least two alternatives")
		return &p
	}
	for _, alt := range kindAlternatives {
		child := node.alts[alt]
		if child == nil {
			continue
		}
		resolved := resolveNode(child, l.defs)
		if resolved == nil {
			continue
		}
		if !alternativeTypes[alt][resolved.typ] {
			p := l.problem("INVALID_CONSTRAINT", child.path, child.value, fmt.Sprintf("the %s alternative has the wrong kind of node", alt))
			return &p
		}
	}
	return nil
}

func (l *loader) checkRef(node *snode) *Problem {
	if node.typ != "ref" {
		return nil
	}
	if _, ok := l.defs[node.defName]; !ok {
		typeVal, _ := node.value.Lookup("type")
		p := l.problem("UNKNOWN_DEFINITION", &PathCell{Parent: node.path, Key: "type"}, typeVal,
			fmt.Sprintf("no definition named '%s'", node.defName))
		return &p
	}
	return nil
}

func (l *loader) checkRoot(node *snode) *Problem {
	if node != l.root {
		return nil
	}
	resolved := resolveNode(node, l.defs)
	if resolved != nil && resolved.typ != "map" && resolved.typ != "taggedUnion" {
		p := l.problem("INVALID_ROOT", node.path, node.value, "root must resolve to a map or taggedUnion node")
		return &p
	}
	return nil
}

func (l *loader) checkDefault(node *snode) *Problem {
	if !node.member || node.deflt == nil {
		return nil
	}
	member := resolveNode(node, l.defs)
	if member == nil || hasUnusableReference(member, l.defs) {
		return nil
	}
	problems := validateTree(l.defs, node, *node.deflt, &PathCell{Parent: node.path, Key: "default"}, true)
	if len(problems) > 0 {
		p := l.problem("INVALID_DEFAULT", &PathCell{Parent: node.path, Key: "default"}, *node.deflt, "default does not satisfy its node")
		return &p
	}
	return nil
}

func (l *loader) checkRules(node *snode) *Problem {
	if node.typ != "map" {
		return nil
	}
	for index, rule := range node.rules {
		if reason := l.ruleFault(rule, node); reason != "" {
			p := l.problem("INVALID_RULE", &PathCell{Parent: &PathCell{Parent: node.path, Key: "rules"}, Index: index, IsIndex: true}, rule, reason)
			return &p
		}
	}
	return nil
}

func (l *loader) ruleFault(rule Value, node *snode) string {
	nameV, _ := rule.Lookup("rule")
	name := nameV.str
	if name == "memberOf" {
		keyNameV, _ := rule.Lookup("key")
		arrayNameV, _ := rule.Lookup("array")
		keyName, arrayName := keyNameV.str, arrayNameV.str
		keyDecl, keyOK := node.keys[keyName]
		arrayDecl, arrayOK := node.keys[arrayName]
		if !keyOK || !arrayOK {
			return "memberOf names a key that is not a declared member"
		}
		if keyName == arrayName {
			return "memberOf repeats a member"
		}
		keyNode := resolveNode(keyDecl, l.defs)
		arrayNode := resolveNode(arrayDecl, l.defs)
		if keyNode == nil || arrayNode == nil {
			return ""
		}
		if !scalarTypes[keyNode.typ] {
			return "memberOf key must be a scalar member"
		}
		if arrayNode.typ != "array" {
			return "memberOf array must be an array member"
		}
		itemNode := resolveNode(arrayNode.items, l.defs)
		if itemNode == nil {
			return ""
		}
		if itemNode.typ != keyNode.typ {
			return "memberOf array items must have the type of the key member"
		}
		return ""
	}
	keysV, _ := rule.Lookup("keys")
	var names []string
	for _, item := range keysV.Items() {
		names = append(names, item.str)
	}
	operands := names
	if name == "requires" {
		keyV, _ := rule.Lookup("key")
		operands = append([]string{keyV.str}, names...)
	}
	for _, operand := range operands {
		if _, ok := node.keys[operand]; !ok {
			return fmt.Sprintf("%s names a key that is not a declared member", name)
		}
	}
	seen := map[string]bool{}
	for _, n := range names {
		if seen[n] {
			return fmt.Sprintf("%s repeats a member", name)
		}
		seen[n] = true
	}
	if (name == "exactlyOne" || name == "atMostOne" || name == "allOrNone") && len(names) < 2 {
		return fmt.Sprintf("%s needs at least two members", name)
	}
	for _, memberName := range names {
		if !node.keys[memberName].optional {
			return fmt.Sprintf("%s names a member that is not optional", name)
		}
	}
	return ""
}

func (l *loader) reachable() map[string]bool {
	reached := map[string]bool{}
	seenNodes := map[*snode]bool{}
	stack := []*snode{l.root}
	for len(stack) > 0 {
		node := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		if seenNodes[node] {
			continue
		}
		seenNodes[node] = true
		stack = append(stack, walkChildren(node)...)
		if node.typ == "ref" {
			if target, ok := l.defs[node.defName]; ok && !reached[node.defName] {
				reached[node.defName] = true
				stack = append(stack, target)
			}
		}
	}
	return reached
}

func (l *loader) unusedPass() {
	reached := l.reachable()
	for _, name := range l.defNames {
		node := l.defs[name]
		if !reached[name] {
			p := l.problem("UNUSED_DEFINITION", node.path, node.value, fmt.Sprintf("definition '%s' is not reachable from root", name))
			l.problems = append(l.problems, p)
		}
	}
}

func (l *loader) circularPass() {
	order := make(map[string]int, len(l.defNames))
	for i, name := range l.defNames {
		order[name] = i
	}
	edges := make(map[string][]string, len(l.defNames))
	for _, name := range l.defNames {
		var targets []string
		stack := []*snode{l.defs[name]}
		for len(stack) > 0 {
			node := stack[len(stack)-1]
			stack = stack[:len(stack)-1]
			switch node.typ {
			case "ref":
				if _, ok := l.defs[node.defName]; ok {
					targets = append(targets, node.defName)
				}
			case "taggedUnion":
				for _, k := range node.caseKeys {
					stack = append(stack, node.cases[k])
				}
			case "kindUnion":
				for _, alt := range kindAlternatives {
					if c, ok := node.alts[alt]; ok {
						stack = append(stack, c)
					}
				}
			}
		}
		edges[name] = targets
	}
	type comp struct {
		names []string
		first int
	}
	var cycles []comp
	for _, component := range stronglyConnected(l.defNames, edges) {
		isCycle := len(component) > 1
		if !isCycle {
			for _, t := range edges[component[0]] {
				if t == component[0] {
					isCycle = true
					break
				}
			}
		}
		if isCycle {
			// sort by first-definition order
			for i := 1; i < len(component); i++ {
				for j := i; j > 0 && order[component[j-1]] > order[component[j]]; j-- {
					component[j-1], component[j] = component[j], component[j-1]
				}
			}
			cycles = append(cycles, comp{component, order[component[0]]})
		}
	}
	for i := 1; i < len(cycles); i++ {
		for j := i; j > 0 && cycles[j-1].first > cycles[j].first; j-- {
			cycles[j-1], cycles[j] = cycles[j], cycles[j-1]
		}
	}
	for _, c := range cycles {
		members := map[string]bool{}
		for _, n := range c.names {
			members[n] = true
		}
		first := l.defs[c.names[0]]
		refNode := l.firstRefInDocumentOrder(first, members)
		typeVal, _ := refNode.value.Lookup("type")
		p := l.problem("CIRCULAR_DEFINITION", &PathCell{Parent: refNode.path, Key: "type"}, typeVal,
			"definitions refer to each other without consuming data: "+strings.Join(c.names, ", "))
		l.problems = append(l.problems, p)
	}
}

func (l *loader) firstRefInDocumentOrder(start *snode, members map[string]bool) *snode {
	stack := []*snode{start}
	for len(stack) > 0 {
		node := stack[len(stack)-1]
		stack = stack[:len(stack)-1]
		if node.typ == "ref" && members[node.defName] {
			return node
		}
		children := documentChildren(node)
		for i := len(children) - 1; i >= 0; i-- {
			stack = append(stack, children[i])
		}
	}
	return start
}

func stronglyConnected(names []string, edges map[string][]string) [][]string {
	indexOf := map[string]int{}
	low := map[string]int{}
	onStack := map[string]bool{}
	var stack []string
	counter := 0
	var result [][]string
	for _, root := range names {
		if _, ok := indexOf[root]; ok {
			continue
		}
		type workItem struct {
			node string
			idx  int
		}
		work := []workItem{{root, 0}}
		indexOf[root] = counter
		low[root] = counter
		counter++
		stack = append(stack, root)
		onStack[root] = true
		for len(work) > 0 {
			top := &work[len(work)-1]
			advanced := false
			for top.idx < len(edges[top.node]) {
				target := edges[top.node][top.idx]
				top.idx++
				if _, ok := indexOf[target]; !ok {
					indexOf[target] = counter
					low[target] = counter
					counter++
					stack = append(stack, target)
					onStack[target] = true
					work = append(work, workItem{target, 0})
					advanced = true
					break
				}
				if onStack[target] {
					if indexOf[target] < low[top.node] {
						low[top.node] = indexOf[target]
					}
				}
			}
			if advanced {
				continue
			}
			node := top.node
			work = work[:len(work)-1]
			if len(work) > 0 {
				parent := work[len(work)-1].node
				if low[node] < low[parent] {
					low[parent] = low[node]
				}
			}
			if low[node] == indexOf[node] {
				var component []string
				for {
					item := stack[len(stack)-1]
					stack = stack[:len(stack)-1]
					onStack[item] = false
					component = append(component, item)
					if item == node {
						break
					}
				}
				result = append(result, component)
			}
		}
	}
	return result
}

// Schema is a loaded schema; it is immutable and safe for concurrent validation.
type Schema struct {
	root *snode
	defs map[string]*snode
}

// Validate reports every problem of document in the order of §12.
func (s *Schema) Validate(document Value) []Problem {
	path := document.path
	return validateTree(s.defs, s.root, document, path, false)
}

// ApplyDefaults validates document and returns a new tree with absent defaults inserted (§13).
func (s *Schema) ApplyDefaults(document Value, opts ...Options) (Value, error) {
	if problems := s.Validate(document); len(problems) > 0 {
		return Value{}, &ValidationError{Problems: problems}
	}
	var maxDepth int
	for _, o := range opts {
		if o.MaxDepth > 0 {
			maxDepth = o.MaxDepth
		}
	}
	f := &filler{defs: s.defs}
	result := f.fill(document, s.root)
	if maxDepth > 0 && TreeDepth(result) > maxDepth {
		return Value{}, &WriteError{Category: "RESOURCE_LIMIT_EXCEEDED", Reason: fmt.Sprintf("filled result exceeds the nesting limit of %d", maxDepth)}
	}
	return result, nil
}

var (
	metaOnce   sync.Once
	metaSchema *Schema
	metaErr    error
)

func metaSchemaInstance() (*Schema, error) {
	metaOnce.Do(func() {
		doc, err := ParseOne(metaSchemaBytes)
		if err != nil {
			metaErr = err
			return
		}
		root, defs, _, err := buildNodes(doc)
		if err != nil {
			metaErr = err
			return
		}
		metaSchema = &Schema{root: root, defs: defs}
	})
	return metaSchema, metaErr
}

// LoadSchemaDocument loads an already parsed schema document (§11).
func LoadSchemaDocument(doc Value) (*Schema, error) {
	if doc.kind != KindMap {
		return nil, fmt.Errorf("a schema document is a map")
	}
	rootPath := doc.path
	version, ok := doc.Lookup("riffleSchema")
	if !ok {
		return nil, &SchemaError{Problems: []Problem{{Category: "MISSING", PathCell: childPath(rootPath, "riffleSchema"), Line: doc.line, Column: doc.column, Reason: "the schema has no riffleSchema key"}}}
	}
	if version.kind != KindString || version.str != "0.1.0" {
		return nil, &SchemaError{Problems: []Problem{{Category: "UNSUPPORTED_VERSION", PathCell: childPath(rootPath, "riffleSchema"), Line: version.line, Column: version.column, Reason: "riffleSchema must be the string 0.1.0"}}}
	}
	meta, err := metaSchemaInstance()
	if err != nil {
		return nil, err
	}
	if problems := meta.Validate(doc); len(problems) > 0 {
		return nil, &SchemaError{Problems: problems}
	}
	root, defs, defNames, err := buildNodes(doc)
	if err != nil {
		return nil, err
	}
	loader := &loader{doc: doc, root: root, defs: defs, defNames: defNames}
	if problems := loader.run(); len(problems) > 0 {
		return nil, &SchemaError{Problems: problems}
	}
	return &Schema{root: root, defs: defs}, nil
}

// LoadSchema parses and loads a schema document.
func LoadSchema(data []byte, opts ...Options) (*Schema, error) {
	doc, err := ParseOne(data, opts...)
	if err != nil {
		return nil, err
	}
	return LoadSchemaDocument(doc)
}

// ParseWithSchema parses a data document and validates it; never inserts defaults.
func ParseWithSchema(data []byte, schema *Schema, opts ...Options) (Value, error) {
	doc, err := ParseOne(data, opts...)
	if err != nil {
		return Value{}, err
	}
	if problems := schema.Validate(doc); len(problems) > 0 {
		return Value{}, &ValidationError{Problems: problems}
	}
	return doc, nil
}

// ValidateDocuments validates each document against its corresponding positional schema.
func ValidateDocuments(documents []Value, schemas []*Schema) ([]DocumentProblem, error) {
	if len(documents) == 0 {
		return nil, &ConfigurationError{Reason: "a stream has at least one document"}
	}
	if len(schemas) != len(documents) {
		return nil, &ConfigurationError{Reason: fmt.Sprintf("the schema sequence has %d entries for %d documents", len(schemas), len(documents))}
	}
	var problems []DocumentProblem
	for i, doc := range documents {
		if schemas[i] == nil {
			return nil, &ConfigurationError{Reason: fmt.Sprintf("document %d has no schema", i)}
		}
		for _, problem := range schemas[i].Validate(doc) {
			problems = append(problems, DocumentProblem{Document: i, Problem: problem})
		}
	}
	return problems, nil
}

// ValidateDocumentsWithSchema validates every document against one schema.
func ValidateDocumentsWithSchema(documents []Value, schema *Schema) ([]DocumentProblem, error) {
	if len(documents) == 0 {
		return nil, &ConfigurationError{Reason: "a stream has at least one document"}
	}
	schemas := make([]*Schema, len(documents))
	for i := range schemas {
		schemas[i] = schema
	}
	return ValidateDocuments(documents, schemas)
}

// ApplyDefaultsDocuments validates every document against its positional schema and applies
// defaults atomically across the stream.
func ApplyDefaultsDocuments(documents []Value, schemas []*Schema, opts ...Options) ([]Value, error) {
	problems, err := ValidateDocuments(documents, schemas)
	if err != nil {
		return nil, err
	}
	if len(problems) > 0 {
		return nil, &StreamValidationError{Problems: problems}
	}
	out := make([]Value, len(documents))
	for i, doc := range documents {
		filled, err := schemas[i].ApplyDefaults(doc, opts...)
		if err != nil {
			return nil, err
		}
		out[i] = filled
	}
	return out, nil
}

// ApplyDefaultsDocumentsWithSchema validates every document against one schema and applies defaults.
func ApplyDefaultsDocumentsWithSchema(documents []Value, schema *Schema, opts ...Options) ([]Value, error) {
	if len(documents) == 0 {
		return nil, &ConfigurationError{Reason: "a stream has at least one document"}
	}
	schemas := make([]*Schema, len(documents))
	for i := range schemas {
		schemas[i] = schema
	}
	return ApplyDefaultsDocuments(documents, schemas, opts...)
}

// SchemaSelector selects the schema for document index before validation.
type SchemaSelector func(index int, document Value) *Schema

func resolveSelectedSchemas(documents []Value, selector SchemaSelector) ([]*Schema, error) {
	if len(documents) == 0 {
		return nil, &ConfigurationError{Reason: "a stream has at least one document"}
	}
	if selector == nil {
		return nil, &ConfigurationError{Reason: "a schema selector is required"}
	}
	schemas := make([]*Schema, len(documents))
	for i, doc := range documents {
		schema := selector(i, doc)
		if schema == nil {
			return nil, &ConfigurationError{Reason: fmt.Sprintf("document %d has no schema", i)}
		}
		schemas[i] = schema
	}
	return schemas, nil
}

// ValidateDocumentsWithSelector selects one schema per document and validates every document.
func ValidateDocumentsWithSelector(documents []Value, selector SchemaSelector) ([]DocumentProblem, error) {
	schemas, err := resolveSelectedSchemas(documents, selector)
	if err != nil {
		return nil, err
	}
	return ValidateDocuments(documents, schemas)
}

// ApplyDefaultsDocumentsWithSelector selects one schema per document and applies defaults atomically.
func ApplyDefaultsDocumentsWithSelector(documents []Value, selector SchemaSelector, opts ...Options) ([]Value, error) {
	schemas, err := resolveSelectedSchemas(documents, selector)
	if err != nil {
		return nil, err
	}
	return ApplyDefaultsDocuments(documents, schemas, opts...)
}
