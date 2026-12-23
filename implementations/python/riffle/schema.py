"""Riffle schemas, version 0.1.0 (SCHEMA_SPEC.md).

* :func:`load_schema` parses a schema document and loads it in the three phases of §11.
* :meth:`Schema.validate` reports every problem in the order of §12.
* :meth:`Schema.apply_defaults` implements §13.

Validation and defaults are written as generators driven by an explicit stack (:func:`_run`), so
they keep the shape of the recursive procedure of §12 without using the host stack.
"""

from __future__ import annotations

import os

from .access import RDecimal, decimal_compare, interpret_decimal, interpret_int64
from .errors import (
    RiffleAccessError,
    RiffleConfigurationError,
    RiffleSchemaError,
    RiffleStreamValidationError,
    RiffleValidationError,
    RiffleWriteError,
)
from .model import Arr, Map, Null, SemanticInterner, Str, Value, kind_of, resolve_max_depth, tree_depth
from .parser import parse_one
from .path import ROOT, render_path
from .pattern import PatternError, compile_pattern

__all__ = [
    "Problem", "DocumentProblem", "Schema", "load_schema", "load_schema_document",
    "parse_with_schema", "validate_documents", "apply_defaults_documents", "META_SCHEMA_TEXT",
]

SCALARS = ("string", "integer", "decimal", "boolean")
_CONSTRAINTS = {
    "string": ("minLength", "maxLength", "notBlank", "pattern"),
    "integer": ("min", "max"),
    "decimal": ("min", "max", "minExclusive", "maxExclusive"),
}
_KIND_ALTERNATIVES = ("string", "map", "array", "null")
_ALTERNATIVE_TYPES = {
    "string": SCALARS,
    "map": ("map", "taggedUnion"),
    "array": ("array",),
    "null": ("null",),
}
_BLANK = frozenset("\t\n\r ")

with open(os.path.join(os.path.dirname(__file__), "meta-schema.riffle"), "rb") as _fh:
    META_SCHEMA_BYTES = _fh.read()
META_SCHEMA_TEXT = META_SCHEMA_BYTES.decode("utf-8")


class Problem:
    """One problem (§10): category, path, location, and a reason that never holds data."""

    __slots__ = ("category", "path", "line", "column", "reason")

    def __init__(self, category: str, path, line, column, reason: str) -> None:
        self.category = category
        self.path = path
        self.line = line
        self.column = column
        self.reason = reason

    @property
    def path_text(self) -> str:
        return render_path(self.path)

    def key(self) -> tuple:
        return (self.category, self.path_text, self.line)

    def __eq__(self, other) -> bool:
        return isinstance(other, Problem) and self.key() == other.key()

    def __hash__(self) -> int:
        return hash(self.key())

    def __str__(self) -> str:
        where = f" (line {self.line})" if self.line is not None else ""
        return f"{self.category} at {self.path_text}{where}: {self.reason}"

    __repr__ = __str__


def _run(gen):
    """Drive a generator-based traversal with an explicit stack; returns the outer result."""
    stack = [gen]
    result = None
    while stack:
        try:
            sub = stack[-1].send(result)
        except StopIteration as stop:
            stack.pop()
            result = stop.value
            continue
        result = None
        stack.append(sub)
    return result


def _clone_value(value: Value) -> Value:
    if isinstance(value, Str):
        return Str(value.text)
    if isinstance(value, Null):
        return Null()
    return Map() if isinstance(value, Map) else Arr()


def _clone_without_location(value: Value) -> Value:
    """Deep copy with no line, column, or path (an inserted default, §13 item 4)."""
    if isinstance(value, Str):
        return Str(value.text)
    if isinstance(value, Null):
        return Null()
    top = Map() if isinstance(value, Map) else Arr()
    stack = [(value, top)]
    while stack:
        src, dst = stack.pop()
        if isinstance(src, Map):
            for key, child in src.entries.items():
                copy = _clone_value(child)
                dst.entries[key] = copy
                if not isinstance(child, (Str, Null)):
                    stack.append((child, copy))
        else:
            for child in src.items:
                copy = _clone_value(child)
                dst.items.append(copy)
                if not isinstance(child, (Str, Null)):
                    stack.append((child, copy))
    return top


# ------------------------------------------------------------------------------------------------
# Schema nodes


class SNode:
    """A node of a loaded schema (§4), built from a structurally valid schema-document map."""

    __slots__ = (
        "value", "path", "line", "column", "member", "type",
        "keys", "other_keys", "items", "cases", "alts",
        "definition", "optional", "default",
        "min_length", "max_length", "not_blank", "pattern_text", "pattern", "pattern_error",
        "values", "min", "max", "min_excl", "max_excl",
        "key_pattern_text", "key_pattern", "key_pattern_error",
        "min_keys", "max_keys", "rules",
        "min_items", "max_items", "unique", "unique_key", "discriminator",
    )

    def __init__(self, value: Map, path, member: bool) -> None:
        e = value.entries
        self.value = value
        self.path = path
        self.line = value.line
        self.column = value.column
        self.member = member
        self.type = e["type"].text
        self.keys = {}
        self.other_keys = None
        self.items = None
        self.cases = {}
        self.alts = {}
        self.definition = None
        self.optional = "optional" in e
        self.default = e.get("default")
        self.min_length = self.max_length = None
        self.not_blank = False
        self.pattern_text = self.pattern = self.pattern_error = None
        self.values = None
        self.min = self.max = None
        self.min_excl = self.max_excl = False
        self.key_pattern_text = self.key_pattern = self.key_pattern_error = None
        self.min_keys = self.max_keys = None
        self.rules = []
        self.min_items = self.max_items = None
        self.unique = False
        self.unique_key = None
        self.discriminator = None
        t = self.type
        if t == "string":
            self.min_length = _count(e.get("minLength"))
            self.max_length = _count(e.get("maxLength"))
            self.not_blank = "notBlank" in e
            if "pattern" in e:
                self.pattern_text = e["pattern"].text
                self.pattern, self.pattern_error = _try_compile(self.pattern_text)
            if "values" in e:
                self.values = list(e["values"].items)
        elif t == "integer":
            self.min = _int_or_none(e.get("min"))
            self.max = _int_or_none(e.get("max"))
            if "values" in e:
                self.values = list(e["values"].items)
        elif t == "decimal":
            self.min = _dec_or_none(e.get("min"))
            self.max = _dec_or_none(e.get("max"))
            self.min_excl = "minExclusive" in e
            self.max_excl = "maxExclusive" in e
            if "values" in e:
                self.values = list(e["values"].items)
        elif t == "map":
            if "keyPattern" in e:
                self.key_pattern_text = e["keyPattern"].text
                self.key_pattern, self.key_pattern_error = _try_compile(self.key_pattern_text)
            self.min_keys = _count(e.get("minKeys"))
            self.max_keys = _count(e.get("maxKeys"))
            if "rules" in e:
                self.rules = list(e["rules"].items)
        elif t == "array":
            self.min_items = _count(e.get("minItems"))
            self.max_items = _count(e.get("maxItems"))
            self.unique = "unique" in e
            if "uniqueKey" in e:
                self.unique_key = e["uniqueKey"].text
        elif t == "ref":
            self.definition = e["definition"].text
        elif t == "taggedUnion":
            self.discriminator = e["discriminator"].text


def _count(value):
    if value is None:
        return None
    return interpret_int64(value.text)


def _int_or_none(value):
    return None if value is None else interpret_int64(value.text)


def _dec_or_none(value):
    return None if value is None else interpret_decimal(value.text)


def _try_compile(text: str):
    try:
        return compile_pattern(text), None
    except PatternError as exc:
        return None, str(exc)


def _build_nodes(doc: Map):
    """Build every node of a structurally valid schema document, without recursion."""
    defs: dict = {}
    stack = []
    root = SNode(doc.entries["root"], (ROOT, "root"), False)
    stack.append(root)
    definitions = doc.entries.get("definitions")
    if isinstance(definitions, Map):
        for name, value in definitions.entries.items():
            node = SNode(value, ((ROOT, "definitions"), name), False)
            defs[name] = node
            stack.append(node)
    while stack:
        node = stack.pop()
        e = node.value.entries
        if node.type == "map":
            keys = e.get("keys")
            if isinstance(keys, Map):
                keys_path = (node.path, "keys")
                for name, value in keys.entries.items():
                    child = SNode(value, (keys_path, name), True)
                    node.keys[name] = child
                    stack.append(child)
            if "otherKeys" in e:
                node.other_keys = SNode(e["otherKeys"], (node.path, "otherKeys"), False)
                stack.append(node.other_keys)
        elif node.type == "array":
            node.items = SNode(e["items"], (node.path, "items"), False)
            stack.append(node.items)
        elif node.type == "taggedUnion":
            cases_path = (node.path, "cases")
            for name, value in e["cases"].entries.items():
                child = SNode(value, (cases_path, name), False)
                node.cases[name] = child
                stack.append(child)
        elif node.type == "kindUnion":
            for alt in _KIND_ALTERNATIVES:
                if alt in e:
                    child = SNode(e[alt], (node.path, alt), False)
                    node.alts[alt] = child
                    stack.append(child)
    return root, defs


def _resolve(node, defs):
    """Follow ``ref`` nodes; None when a ref names no definition or the chain never ends."""
    seen = set()
    while node is not None and node.type == "ref":
        if id(node) in seen:
            return None
        seen.add(id(node))
        node = defs.get(node.definition)
    return node


_ALTERNATIVE_FITS = {
    "string": ("string", "integer", "decimal", "boolean"),
    "map": ("map", "taggedUnion"),
    "array": ("array",),
    "null": ("null",),
}


def _has_unusable_reference(node, defs) -> bool:
    """Whether ``node`` or a node it reaches is a ref that does not resolve, a kindUnion alternative
    of the wrong kind, or a taggedUnion case that is not a map (SCHEMA_SPEC §11 check 7)."""
    seen = set()
    pending = [node]
    while pending:
        current = pending.pop()
        if id(current) in seen:
            continue
        seen.add(id(current))
        if _resolve(current, defs) is None:
            return True
        for kind, alt in current.alts.items():
            resolved = _resolve(alt, defs)
            if resolved is None or resolved.type not in _ALTERNATIVE_FITS[kind]:
                return True
        for case in current.cases.values():
            resolved = _resolve(case, defs)
            if resolved is None or resolved.type != "map":
                return True
        pending.extend(_walk_children(current))
        if current.type == "ref":
            pending.append(defs.get(current.definition))
    return False


def _walk_children(node):
    """Children in the §11 walk order : keys, otherKeys, items, cases, alternatives."""
    out = list(node.keys.values())
    if node.other_keys is not None:
        out.append(node.other_keys)
    if node.items is not None:
        out.append(node.items)
    out.extend(node.cases.values())
    for alt in _KIND_ALTERNATIVES:
        if alt in node.alts:
            out.append(node.alts[alt])
    return out


def _document_children(node):
    """Children in true source order of the entries that hold them (for 'document order')."""
    out = []
    for kw in node.value.entries:
        if kw == "keys" and node.type == "map":
            out.extend(node.keys.values())
        elif kw == "otherKeys" and node.type == "map":
            out.append(node.other_keys)
        elif kw == "items" and node.type == "array":
            out.append(node.items)
        elif kw == "cases" and node.type == "taggedUnion":
            out.extend(node.cases.values())
        elif kw in _KIND_ALTERNATIVES and node.type == "kindUnion":
            out.append(node.alts[kw])
    return out


# ------------------------------------------------------------------------------------------------
# Validation (§12)


class _Validator:
    def __init__(self, defs, lenient: bool = False) -> None:
        self.defs = defs
        self.lenient = lenient
        self.problems: list = []
        self.interner = SemanticInterner()
        self._allowed: dict = {}

    # -- helpers --------------------------------------------------------------------------------

    def add(self, category, path, value, reason, at_key=False):
        line = value.line if value is not None else None
        column = None if at_key or value is None else value.column
        self.problems.append(Problem(category, path, line, column, reason))

    def select(self, value, node, path):
        """Steps 1-3 of §12: resolve refs, pick a kindUnion alternative and a taggedUnion case.

        Returns the node that describes ``value``, or None after reporting a problem (or, in
        lenient mode, when the node cannot be resolved). A second visit of one node without
        consuming data means a non-consuming cycle (only possible before pass 10).
        """
        seen = set()
        while True:
            if id(node) in seen:
                return None
            seen.add(id(node))
            if node.type == "ref":
                target = self.defs.get(node.definition)
                if target is None:
                    return None
                node = target
                continue
            if node.type == "kindUnion":
                alt = node.alts.get(kind_of(value))
                if alt is None:
                    self.add("WRONG_KIND", path, value, "no kindUnion alternative accepts this kind")
                    return None
                node = alt
                continue
            if node.type == "taggedUnion":
                if not isinstance(value, Map):
                    self.add("WRONG_KIND", path, value, "a taggedUnion requires a map")
                    return None
                disc = node.discriminator
                member = value.entries.get(disc)
                if member is None:
                    self.add("MISSING", (path, disc), value, f"missing discriminator '{disc}'")
                    return None
                if not isinstance(member, Str):
                    self.add("WRONG_KIND", (path, disc), member, "the discriminator must be a string")
                    return None
                case = node.cases.get(member.text)
                if case is None:
                    allowed = ", ".join(node.cases)
                    self.add("NOT_ALLOWED", (path, disc), member, f"discriminator is not one of: {allowed}")
                    return None
                node = case
                continue
            return node

    def comparison_key(self, value, type_name):
        """§5 comparison key for ``type_name`` (a scalar type name, or None for value equality)."""
        if isinstance(value, Str):
            if type_name == "integer":
                try:
                    return ("i", RDecimal.from_int(interpret_int64(value.text)).key())
                except RiffleAccessError:
                    pass
            elif type_name == "decimal":
                try:
                    return ("d", interpret_decimal(value.text).key())
                except RiffleAccessError:
                    pass
        return ("v", self.interner.ident(value))

    def scalar_type(self, node):
        resolved = _resolve(node, self.defs) if node is not None else None
        if resolved is not None and resolved.type in SCALARS:
            return resolved.type
        return None

    # -- traversal ------------------------------------------------------------------------------

    def validate(self, value, node, path):
        node = self.select(value, node, path)
        if node is None:
            return
        t = node.type
        if t == "any":
            return
        if t == "null":
            if not isinstance(value, Null):
                self.add("WRONG_KIND", path, value, "expected null")
            return
        if t in SCALARS:
            if not isinstance(value, Str):
                self.add("WRONG_KIND", path, value, f"expected a string ({t})")
                return
            self.check_scalar(value, node, path)
            return
        if t == "map":
            if not isinstance(value, Map):
                self.add("WRONG_KIND", path, value, "expected a map")
                return
            yield from self.check_map(value, node, path)
            return
        if t == "array":
            if not isinstance(value, Arr):
                self.add("WRONG_KIND", path, value, "expected an array")
                return
            yield from self.check_array(value, node, path)
            return

    def check_scalar(self, value: Str, node, path) -> None:
        text = value.text
        t = node.type
        if t == "integer":
            try:
                number = interpret_int64(text)
            except RiffleAccessError as exc:
                self.add(exc.category, path, value, "not a 64-bit integer" if exc.category == "INVALID_FORMAT"
                         else "outside the signed 64-bit range")
                return
            if node.min is not None and number < node.min:
                self.add("OUT_OF_RANGE", path, value, f"below the minimum {node.min}")
            elif node.max is not None and number > node.max:
                self.add("OUT_OF_RANGE", path, value, f"above the maximum {node.max}")
            if node.values is not None:
                key = ("i", RDecimal.from_int(number).key())
                if key not in self.allowed_keys(node):
                    self.add("NOT_ALLOWED", path, value, "not one of the allowed values")
            return
        if t == "decimal":
            try:
                number = interpret_decimal(text)
            except RiffleAccessError as exc:
                self.add(exc.category, path, value, "not a decimal" if exc.category == "INVALID_FORMAT"
                         else "decimal exponent outside the supported range")
                return
            if node.min is not None and (
                decimal_compare(number, node.min) < 0
                or (node.min_excl and decimal_compare(number, node.min) == 0)
            ):
                self.add("OUT_OF_RANGE", path, value, "below the minimum")
            elif node.max is not None and (
                decimal_compare(number, node.max) > 0
                or (node.max_excl and decimal_compare(number, node.max) == 0)
            ):
                self.add("OUT_OF_RANGE", path, value, "above the maximum")
            if node.values is not None and ("d", number.key()) not in self.allowed_keys(node):
                self.add("NOT_ALLOWED", path, value, "not one of the allowed values")
            return
        if t == "boolean":
            if text != "true" and text != "false":
                self.add("INVALID_FORMAT", path, value, "not a boolean (true or false)")
            return
        # string
        if node.values is not None:
            if ("v", self.interner.ident(value)) not in self.allowed_keys(node):
                self.add("NOT_ALLOWED", path, value, "not one of the allowed values")
            return
        length = len(text)
        if node.min_length is not None and length < node.min_length:
            self.add("INVALID_LENGTH", path, value, f"shorter than minLength {node.min_length}")
        elif node.max_length is not None and length > node.max_length:
            self.add("INVALID_LENGTH", path, value, f"longer than maxLength {node.max_length}")
        if node.not_blank and all(ch in _BLANK for ch in text):
            self.add("BLANK", path, value, "must not be blank")
        if node.pattern is not None and not node.pattern.fullmatch(text):
            self.add("PATTERN_MISMATCH", path, value, f"does not match pattern {node.pattern_text}")

    def allowed_keys(self, node):
        cached = self._allowed.get(id(node))
        if cached is None:
            cached = {self.comparison_key(v, node.type) for v in node.values}
            self._allowed[id(node)] = cached
        return cached

    def check_array(self, value: Arr, node, path):
        items = value.items
        for index, element in enumerate(items):
            yield self.validate(element, node.items, (path, index))
        count = len(items)
        if node.min_items is not None and count < node.min_items:
            self.add("INVALID_SIZE", path, value, f"fewer than minItems {node.min_items}")
        elif node.max_items is not None and count > node.max_items:
            self.add("INVALID_SIZE", path, value, f"more than maxItems {node.max_items}")
        if node.unique:
            type_name = self.scalar_type(node.items)
            seen = set()
            for index, element in enumerate(items):
                key = self.comparison_key(element, type_name)
                if key in seen:
                    self.add("DUPLICATE", (path, index), element, "duplicates an earlier element")
                else:
                    seen.add(key)
        elif node.unique_key is not None:
            name = node.unique_key
            seen = set()
            for index, element in enumerate(items):
                if not isinstance(element, Map) or name not in element.entries:
                    continue
                member_node = self.unique_member_node(node.items, element, name)
                type_name = self.scalar_type(member_node)
                key = self.comparison_key(element.entries[name], type_name)
                if key in seen:
                    self.add("DUPLICATE", (path, index), element, f"duplicates the '{name}' of an earlier element")
                else:
                    seen.add(key)

    def unique_member_node(self, node, element: Map, name: str):
        """§7 steps 1-3: the node that describes member ``name`` in this element, or None."""
        seen = set()
        while node is not None:
            if id(node) in seen:
                return None
            seen.add(id(node))
            if node.type == "ref":
                node = self.defs.get(node.definition)
            elif node.type == "kindUnion":
                node = node.alts.get("map")
            elif node.type == "taggedUnion":
                disc = element.entries.get(node.discriminator)
                node = node.cases.get(disc.text) if isinstance(disc, Str) else None
            else:
                break
        if node is None or node.type != "map":
            return None
        member = node.keys.get(name)
        if member is None:
            member = node.other_keys
        return member

    def check_map(self, value: Map, node, path):
        entries = value.entries
        for key, child in entries.items():
            member = node.keys.get(key)
            child_path = (path, key)
            if member is not None:
                yield self.validate(child, member, child_path)
            elif node.other_keys is not None:
                if node.key_pattern is not None and not node.key_pattern.fullmatch(key):
                    self.add("PATTERN_MISMATCH", child_path, child,
                             f"key does not match keyPattern {node.key_pattern_text}", at_key=True)
                yield self.validate(child, node.other_keys, child_path)
            else:
                self.add("UNKNOWN_KEY", child_path, child, "key is not declared", at_key=True)
        for name, member in node.keys.items():
            if not member.optional and name not in entries:
                self.add("MISSING", (path, name), value, f"required member '{name}' is absent")
        count = len(entries)
        if node.min_keys is not None and count < node.min_keys:
            self.add("INVALID_SIZE", path, value, f"fewer than minKeys {node.min_keys}")
        elif node.max_keys is not None and count > node.max_keys:
            self.add("INVALID_SIZE", path, value, f"more than maxKeys {node.max_keys}")
        for rule in node.rules:
            self.check_rule(rule, value, node, path)

    def check_rule(self, rule: Map, value: Map, node, path) -> None:
        e = rule.entries
        name = e["rule"].text
        entries = value.entries
        if name == "memberOf":
            key_name = e["key"].text
            array_name = e["array"].text
            if key_name not in entries or array_name not in entries:
                return
            key_value = entries[key_name]
            array_value = entries[array_name]
            if not isinstance(array_value, Arr):
                return
            type_name = self.scalar_type(node.keys.get(key_name))
            wanted = self.comparison_key(key_value, type_name)
            for element in array_value.items:
                if self.comparison_key(element, type_name) == wanted:
                    return
            self.add("RULE_VIOLATION", (path, key_name), key_value,
                     f"memberOf: '{key_name}' is not an element of '{array_name}'")
            return
        names = [item.text for item in e["keys"].items]
        present = sum(1 for n in names if n in entries)
        if name == "exactlyOne":
            ok = present == 1
        elif name == "atMostOne":
            ok = present <= 1
        elif name == "allOrNone":
            ok = present == 0 or present == len(names)
        elif name == "requires":
            ok = e["key"].text not in entries or present == len(names)
        else:  # pragma: no cover - the meta-schema admits no other rule
            ok = True
        if not ok:
            self.add("RULE_VIOLATION", path, value, f"{name} rule on keys: {', '.join(names)}")


def _validate_tree(defs, node, value, path, lenient=False) -> list:
    validator = _Validator(defs, lenient)

    def top():
        yield validator.validate(value, node, path)

    _run(top())
    return validator.problems




# ------------------------------------------------------------------------------------------------
# Defaults (§13)


class _Filler:
    def __init__(self, defs) -> None:
        self.defs = defs

    def select(self, value, node):
        seen = set()
        while node is not None:
            if id(node) in seen:
                return None
            seen.add(id(node))
            if node.type == "ref":
                node = self.defs.get(node.definition)
            elif node.type == "kindUnion":
                node = node.alts.get(kind_of(value))
            elif node.type == "taggedUnion":
                if not isinstance(value, Map):
                    return None
                disc = value.entries.get(node.discriminator)
                node = node.cases.get(disc.text) if isinstance(disc, Str) else None
            else:
                return node
        return None

    def fill(self, value, node):
        resolved = self.select(value, node)
        if resolved is None:
            return value
        if resolved.type == "map" and isinstance(value, Map):
            out = {}
            for key, child in value.entries.items():
                member = resolved.keys.get(key)
                if member is None:
                    member = resolved.other_keys
                out[key] = (yield self.fill(child, member)) if member is not None else child
            for name, member in resolved.keys.items():
                if name not in value.entries and member.optional and member.default is not None:
                    inserted = _clone_without_location(member.default)
                    out[name] = yield self.fill(inserted, member)
            return Map(out, value.line, value.column, value.path)
        if resolved.type == "array" and isinstance(value, Arr):
            items = []
            for child in value.items:
                items.append((yield self.fill(child, resolved.items)))
            return Arr(items, value.line, value.column, value.path)
        return value


# ------------------------------------------------------------------------------------------------
# Schema


class DocumentProblem:
    """A schema problem wrapped with the zero-based index of the document in a stream."""

    __slots__ = ("document", "problem")

    def __init__(self, document: int, problem: Problem) -> None:
        self.document = document
        self.problem = problem

    def key(self) -> tuple:
        return (self.document, self.problem.key())

    def __eq__(self, other) -> bool:
        return isinstance(other, DocumentProblem) and self.key() == other.key()

    def __hash__(self) -> int:
        return hash(self.key())

    def __str__(self) -> str:
        return f"document {self.document}: {self.problem}"

    __repr__ = __str__


class Schema:
    """A loaded schema: immutable after loading, safe to share between threads."""

    def __init__(self, root: SNode, defs: dict) -> None:
        self._root = root
        self._defs = defs

    def validate(self, document: Value) -> list:
        """Every problem of ``document`` in the order of §12 (an empty list when valid)."""
        path = document.path if document.path is not None else ROOT
        return _validate_tree(self._defs, self._root, document, path)

    def apply_defaults(self, document: Value, max_depth=None) -> Value:
        """§13: validate, then return a new tree with every absent defaulted member inserted.

        Raises :class:`RiffleValidationError` (inserting nothing) when the input has problems.
        """
        max_depth = resolve_max_depth(max_depth)
        problems = self.validate(document)
        if problems:
            raise RiffleValidationError(problems)
        result = _run(_Filler(self._defs).fill(document, self._root))
        if tree_depth(result) > max_depth:
            raise RiffleWriteError(f"filled result exceeds the nesting limit of {max_depth}", "RESOURCE_LIMIT_EXCEEDED")
        return result


# ------------------------------------------------------------------------------------------------
# Loading (§11)


class _Loader:
    def __init__(self, doc: Map, root: SNode, defs: dict) -> None:
        self.doc = doc
        self.root = root
        self.defs = defs
        self.problems: list = []

    def problem(self, category, path, value, reason):
        return Problem(category, path, value.line, value.column, reason)

    def run(self) -> list:
        visited_defs: set = set()
        for top_key in self.doc.entries:
            if top_key == "root":
                self.walk(self.root, visited_defs)
            elif top_key == "definitions":
                for name, node in self.defs.items():
                    if name not in visited_defs:
                        visited_defs.add(name)
                        self.walk(node, visited_defs)
        self.unused_pass()
        self.circular_pass()
        return self.problems

    def walk(self, start: SNode, visited_defs: set) -> None:
        """Pre-order walk (§11) that follows each ref target once per definition ."""
        stack = [start]
        while stack:
            node = stack.pop()
            found = self.check_node(node)
            if found is not None:
                self.problems.append(found)
            children = _walk_children(node)
            if node.type == "ref" and node.definition in self.defs and node.definition not in visited_defs:
                visited_defs.add(node.definition)
                children.append(self.defs[node.definition])
            stack.extend(reversed(children))

    # -- node checks, in the order of §11; the first problem stops the node -----------------------

    def check_node(self, node: SNode):
        for check in (
            self.check_constraints,
            self.check_patterns,
            self.check_tagged_union,
            self.check_kind_union,
            self.check_ref,
            self.check_root,
            self.check_default,
            self.check_rules,
        ):
            found = check(node)
            if found is not None:
                return found
        return None

    def check_constraints(self, node: SNode):
        e = node.value.entries
        t = node.type

        def bad(reason):
            return self.problem("INVALID_CONSTRAINT", node.path, node.value, reason)

        if "values" in e and any(kw in e for kw in _CONSTRAINTS.get(t, ())):
            return bad("values cannot be combined with another constraint")
        if node.min_length is not None and node.max_length is not None and node.min_length > node.max_length:
            return bad("minLength is greater than maxLength")
        if t == "integer" and node.min is not None and node.max is not None and node.min > node.max:
            return bad("min is greater than max")
        if t == "decimal" and node.min is not None and node.max is not None:
            c = decimal_compare(node.min, node.max)
            if c > 0 or (c == 0 and (node.min_excl or node.max_excl)):
                return bad("min and max leave an empty range")
        if node.min_keys is not None and node.max_keys is not None and node.min_keys > node.max_keys:
            return bad("minKeys is greater than maxKeys")
        if node.min_items is not None and node.max_items is not None and node.min_items > node.max_items:
            return bad("minItems is greater than maxItems")
        if t == "decimal" and ((node.min_excl and node.min is None) or (node.max_excl and node.max is None)):
            return bad("an exclusive flag requires its bound")
        if t == "map" and node.key_pattern_text is not None and node.other_keys is None:
            return bad("keyPattern requires otherKeys")
        if t == "array" and node.unique and node.unique_key is not None:
            return bad("unique and uniqueKey cannot both appear")
        if not node.member and ("optional" in e or "default" in e):
            return bad("optional and default are allowed only on a member node")
        if "default" in e and "optional" not in e:
            return bad("default requires optional : true")
        if node.values is not None:
            keyer = _Validator(self.defs)
            seen = set()
            for item in node.values:
                key = keyer.comparison_key(item, t)
                if key in seen:
                    return bad("values holds two equal entries")
                seen.add(key)
        return None

    def check_patterns(self, node: SNode):
        e = node.value.entries
        if node.type == "string" and node.pattern_error is not None:
            return self.problem("INVALID_PATTERN", (node.path, "pattern"), e["pattern"],
                                f"not a valid I-Regexp: {node.pattern_error}")
        if node.type == "map" and node.key_pattern_error is not None:
            return self.problem("INVALID_PATTERN", (node.path, "keyPattern"), e["keyPattern"],
                                f"not a valid I-Regexp: {node.key_pattern_error}")
        return None

    def check_tagged_union(self, node: SNode):
        if node.type != "taggedUnion":
            return None
        disc = node.discriminator
        for name, case in node.cases.items():
            resolved = _resolve(case, self.defs)
            if resolved is None:
                continue
            usable = False
            if resolved.type == "map":
                member = resolved.keys.get(disc)
                if member is not None and not member.optional:
                    member_resolved = _resolve(member, self.defs)
                    usable = member_resolved is None or member_resolved.type == "string"
            if not usable:
                return self.problem("INVALID_CONSTRAINT", case.path, case.value,
                                    f"case must be a map declaring '{disc}' as a required string member")
        return None

    def check_kind_union(self, node: SNode):
        if node.type != "kindUnion":
            return None
        if len(node.alts) < 2:
            return self.problem("INVALID_CONSTRAINT", node.path, node.value,
                                "a kindUnion declares at least two alternatives")
        for alt in _KIND_ALTERNATIVES:
            child = node.alts.get(alt)
            if child is None:
                continue
            resolved = _resolve(child, self.defs)
            if resolved is None:
                continue
            if resolved.type not in _ALTERNATIVE_TYPES[alt]:
                return self.problem("INVALID_CONSTRAINT", child.path, child.value,
                                    f"the {alt} alternative has the wrong kind of node")
        return None

    def check_ref(self, node: SNode):
        if node.type == "ref" and node.definition not in self.defs:
            return self.problem("UNKNOWN_DEFINITION", (node.path, "type"), node.value.entries["type"],
                                f"no definition named '{node.definition}'")
        return None

    def check_root(self, node: SNode):
        if node is not self.root:
            return None
        resolved = _resolve(node, self.defs)
        if resolved is not None and resolved.type not in ("map", "taggedUnion"):
            return self.problem("INVALID_ROOT", node.path, node.value,
                                "root must resolve to a map or taggedUnion node")
        return None

    def check_default(self, node: SNode):
        if not node.member or node.default is None:
            return None
        # SCHEMA_SPEC §11 check 7: a default is not
        # checked through a ref that does not resolve or a malformed union; their own checks
        # report those faults.
        member = _resolve(node, self.defs)
        if member is None or _has_unusable_reference(member, self.defs):
            return None
        problems = _validate_tree(self.defs, node, node.default, (node.path, "default"), lenient=True)
        if problems:
            return self.problem("INVALID_DEFAULT", (node.path, "default"), node.default,
                                "default does not satisfy its node")
        return None

    def check_rules(self, node: SNode):
        if node.type != "map":
            return None
        for index, rule in enumerate(node.rules):
            reason = self.rule_fault(rule, node)
            if reason is not None:
                return self.problem("INVALID_RULE", ((node.path, "rules"), index), rule, reason)
        return None

    def rule_fault(self, rule: Map, node: SNode):
        e = rule.entries
        name = e["rule"].text
        declared = node.keys
        if name == "memberOf":
            key_name = e["key"].text
            array_name = e["array"].text
            if key_name not in declared or array_name not in declared:
                return "memberOf names a key that is not a declared member"
            if key_name == array_name:
                return "memberOf repeats a member"
            key_node = _resolve(declared[key_name], self.defs)
            array_node = _resolve(declared[array_name], self.defs)
            if key_node is None or array_node is None:
                return None
            if key_node.type not in SCALARS:
                return "memberOf key must be a scalar member"
            if array_node.type != "array":
                return "memberOf array must be an array member"
            item_node = _resolve(array_node.items, self.defs)
            if item_node is None:
                return None
            if item_node.type != key_node.type:
                return "memberOf array items must have the type of the key member"
            return None
        names = [item.text for item in e["keys"].items]
        operands = list(names)
        if name == "requires":
            operands = [e["key"].text] + names
        for operand in operands:
            if operand not in declared:
                return f"{name} names a key that is not a declared member"
        # Only `keys` can repeat a member; `requires` may name its `key` in `keys` too
        # (SCHEMA_SPEC §8).
        if len(set(names)) != len(names):
            return f"{name} repeats a member"
        if name in ("exactlyOne", "atMostOne", "allOrNone") and len(names) < 2:
            return f"{name} needs at least two members"
        for member_name in names:
            if not declared[member_name].optional:
                return f"{name} names a member that is not optional"
        return None

    # -- passes over definitions ------------------------------------------------------------------

    def reachable(self) -> set:
        reached: set = set()
        stack = [self.root]
        seen_nodes: set = set()
        while stack:
            node = stack.pop()
            if id(node) in seen_nodes:
                continue
            seen_nodes.add(id(node))
            stack.extend(_walk_children(node))
            if node.type == "ref" and node.definition in self.defs and node.definition not in reached:
                reached.add(node.definition)
                stack.append(self.defs[node.definition])
        return reached

    def unused_pass(self) -> None:
        reached = self.reachable()
        for name, node in self.defs.items():
            if name not in reached:
                self.problems.append(self.problem("UNUSED_DEFINITION", node.path, node.value,
                                                  f"definition '{name}' is not reachable from root"))

    def circular_pass(self) -> None:
        names = list(self.defs)
        order = {name: index for index, name in enumerate(names)}
        edges: dict = {}
        for name in names:
            targets = []
            stack = [self.defs[name]]
            while stack:
                node = stack.pop()
                if node.type == "ref":
                    if node.definition in self.defs:
                        targets.append(node.definition)
                elif node.type == "taggedUnion":
                    stack.extend(node.cases.values())
                elif node.type == "kindUnion":
                    stack.extend(node.alts.values())
            edges[name] = targets
        cycles = []
        for component in _strongly_connected(names, edges):
            if len(component) > 1 or component[0] in edges[component[0]]:
                cycles.append(sorted(component, key=order.__getitem__))
        cycles.sort(key=lambda comp: order[comp[0]])
        for component in cycles:
            members = set(component)
            first = self.defs[component[0]]
            ref_node = self._first_ref_in_document_order(first, members)
            self.problems.append(self.problem(
                "CIRCULAR_DEFINITION", (ref_node.path, "type"), ref_node.value.entries["type"],
                "definitions refer to each other without consuming data: " + ", ".join(component)))

    def _first_ref_in_document_order(self, start: SNode, members: set) -> SNode:
        stack = [start]
        while stack:
            node = stack.pop()
            if node.type == "ref" and node.definition in members:
                return node
            stack.extend(reversed(_document_children(node)))
        return start  # unreachable: a cycle member always holds such a ref


def _strongly_connected(names, edges):
    """Tarjan's algorithm, iterative. Yields components as lists."""
    index_of: dict = {}
    low: dict = {}
    on_stack: set = set()
    stack: list = []
    counter = 0
    result = []
    for root in names:
        if root in index_of:
            continue
        work = [(root, iter(edges[root]))]
        index_of[root] = low[root] = counter
        counter += 1
        stack.append(root)
        on_stack.add(root)
        while work:
            node, it = work[-1]
            advanced = False
            for target in it:
                if target not in index_of:
                    index_of[target] = low[target] = counter
                    counter += 1
                    stack.append(target)
                    on_stack.add(target)
                    work.append((target, iter(edges[target])))
                    advanced = True
                    break
                if target in on_stack:
                    low[node] = min(low[node], index_of[target])
            if advanced:
                continue
            work.pop()
            if work:
                parent = work[-1][0]
                low[parent] = min(low[parent], low[node])
            if low[node] == index_of[node]:
                component = []
                while True:
                    item = stack.pop()
                    on_stack.discard(item)
                    component.append(item)
                    if item == node:
                        break
                result.append(component)
    return result


_META = None


def _meta_schema() -> Schema:
    """The meta-schema of §15, bootstrapped without validating it against itself."""
    global _META
    if _META is None:
        doc = parse_one(META_SCHEMA_BYTES)
        root, defs = _build_nodes(doc)
        _META = Schema(root, defs)
    return _META


def load_schema_document(doc: Map) -> Schema:
    """Load a parsed schema document (§11). Raises :class:`RiffleSchemaError` with problems."""
    if not isinstance(doc, Map):
        raise TypeError("a schema document is a map")
    root_path = doc.path if doc.path is not None else ROOT
    # Phase 1: version.
    version = doc.entries.get("riffleSchema")
    if version is None:
        raise RiffleSchemaError([Problem("MISSING", (root_path, "riffleSchema"), doc.line, doc.column,
                                         "the schema has no riffleSchema key")])
    if not (isinstance(version, Str) and version.text == "0.1.0"):
        raise RiffleSchemaError([Problem("UNSUPPORTED_VERSION", (root_path, "riffleSchema"), version.line,
                                         version.column, "riffleSchema must be the string 0.1.0")])
    # Phase 2: structure against the meta-schema.
    problems = _meta_schema().validate(doc)
    if problems:
        raise RiffleSchemaError(problems)
    # Phase 3: semantics.
    root, defs = _build_nodes(doc)
    problems = _Loader(doc, root, defs).run()
    if problems:
        raise RiffleSchemaError(problems)
    return Schema(root, defs)


def load_schema(data, max_depth=None) -> Schema:
    """Parse schema text (``bytes`` or ``str``) and load it."""
    return load_schema_document(parse_one(data, max_depth))


def parse_with_schema(data, schema: Schema, max_depth=None) -> Map:
    """Parse one data document and validate it; raises :class:`RiffleValidationError` on problems."""
    doc = parse_one(data, max_depth)
    problems = schema.validate(doc)
    if problems:
        raise RiffleValidationError(problems)
    return doc


def _resolve_schema_policy(documents, schemas):
    """Return one Schema per document from a uniform schema, sequence, or callback."""
    docs = list(documents)
    if not docs:
        raise RiffleConfigurationError("a stream has at least one document")
    if isinstance(schemas, Schema):
        return docs, [schemas] * len(docs)
    if callable(schemas):
        resolved = []
        for index, doc in enumerate(docs):
            schema = schemas(index, doc)
            if not isinstance(schema, Schema):
                raise RiffleConfigurationError(
                    f"the schema selector for document {index} did not return a Schema"
                )
            resolved.append(schema)
        return docs, resolved
    try:
        resolved = list(schemas)
    except TypeError:
        raise RiffleConfigurationError("schemas must be a Schema, a sequence of schemas, or a selector") from None
    if len(resolved) != len(docs):
        raise RiffleConfigurationError(
            f"the schema sequence has {len(resolved)} entries for {len(docs)} documents"
        )
    if any(not isinstance(schema, Schema) for schema in resolved):
        raise RiffleConfigurationError("every schema-list entry must be a Schema")
    return docs, resolved


def validate_documents(documents, schemas) -> list:
    """Validate every document against its schema; returns document-indexed problems in order."""
    docs, policies = _resolve_schema_policy(documents, schemas)
    problems = []
    for index, (doc, schema) in enumerate(zip(docs, policies)):
        for problem in schema.validate(doc):
            problems.append(DocumentProblem(index, problem))
    return problems


def apply_defaults_documents(documents, schemas, max_depth=None) -> list:
    """Validate every document against its schema, then insert defaults atomically per document."""
    docs, policies = _resolve_schema_policy(documents, schemas)
    problems = []
    for index, (doc, schema) in enumerate(zip(docs, policies)):
        for problem in schema.validate(doc):
            problems.append(DocumentProblem(index, problem))
    if problems:
        raise RiffleStreamValidationError(problems)
    return [schema.apply_defaults(doc, max_depth) for doc, schema in zip(docs, policies)]
