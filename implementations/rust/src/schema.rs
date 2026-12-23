use crate::decimal::{interpret_decimal, interpret_int64, Decimal};
use crate::errors::{
    AccessError, DocumentProblem, Problem, RiffleError, SchemaError, StreamValidationError,
    ValidationError, WriteError,
};
use crate::path::{render_segments, Segment};
use crate::pattern::{compile_pattern, Pattern};
use crate::value::{tree_depth, Doc, Interner, Kind, NodeKind, Value};
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, OnceLock};

pub(crate) struct PathArena {
    cells: Vec<(Option<usize>, Segment)>,
}

impl PathArena {
    fn new() -> Self {
        PathArena { cells: Vec::new() }
    }
    fn add(&mut self, parent: Option<usize>, seg: Segment) -> usize {
        self.cells.push((parent, seg));
        self.cells.len() - 1
    }
    fn segments_of(&self, path: Option<usize>) -> Vec<Segment> {
        let mut segs = Vec::new();
        let mut cur = path;
        while let Some(id) = cur {
            let (parent, seg) = &self.cells[id];
            segs.push(seg.clone());
            cur = *parent;
        }
        segs.reverse();
        segs
    }
    fn render(&self, path: Option<usize>) -> String {
        render_segments(&self.segments_of(path))
    }
    fn from_segments(segments: &[Segment]) -> (PathArena, Option<usize>) {
        let mut arena = PathArena::new();
        let mut parent: Option<usize> = None;
        for seg in segments {
            parent = Some(arena.add(parent, seg.clone()));
        }
        (arena, parent)
    }
    fn child(&mut self, parent: Option<usize>, seg: Segment) -> usize {
        self.add(parent, seg)
    }
}

pub(crate) struct SNode {
    pub value: Value,
    pub path: Option<usize>,
    pub member: bool,
    pub typ: String,
    pub keys: HashMap<String, usize>,
    pub key_order: Vec<String>,
    pub other_key: Option<usize>,
    pub items: Option<usize>,
    pub cases: HashMap<String, usize>,
    pub case_order: Vec<String>,
    pub alts: HashMap<String, usize>,
    pub def_name: Option<String>,
    pub optional: bool,
    pub default: Option<Value>,
    pub min_length: Option<i64>,
    pub max_length: Option<i64>,
    pub not_blank: bool,
    pub pattern_text: Option<String>,
    pub pattern: Option<Pattern>,
    pub pattern_err: Option<String>,
    pub values: Option<Vec<Value>>,
    pub min: Option<i64>,
    pub max: Option<i64>,
    pub min_d: Option<Decimal>,
    pub max_d: Option<Decimal>,
    pub min_excl: bool,
    pub max_excl: bool,
    pub key_pattern_text: Option<String>,
    pub key_pattern: Option<Pattern>,
    pub key_pattern_err: Option<String>,
    pub min_keys: Option<i64>,
    pub max_keys: Option<i64>,
    pub rules: Option<Vec<Value>>,
    pub min_items: Option<i64>,
    pub max_items: Option<i64>,
    pub unique: bool,
    pub unique_key: Option<String>,
    pub discriminator: Option<String>,
}

pub(crate) struct SchemaGraph {
    pub nodes: Vec<SNode>,
    pub root: usize,
    pub defs: HashMap<String, usize>,
    pub def_names: Vec<String>,
    pub paths: PathArena,
}

const KIND_ALTERNATIVES: [&str; 4] = ["string", "map", "array", "null"];

fn is_scalar(t: &str) -> bool {
    matches!(t, "string" | "integer" | "decimal" | "boolean")
}

fn alternative_fits(kind: &str, typ: &str) -> bool {
    match kind {
        "string" => is_scalar(typ),
        "map" => typ == "map" || typ == "taggedUnion",
        "array" => typ == "array",
        "null" => typ == "null",
        _ => false,
    }
}

fn lookup(value: &Value, key: &str) -> Option<Value> {
    value.get_member(key)
}

fn count_of(value: Option<Value>) -> Result<Option<i64>, AccessError> {
    match value {
        None => Ok(None),
        Some(v) => interpret_int64(v.as_str()?).map(Some),
    }
}

fn dec_of(value: Option<Value>) -> Result<Option<Decimal>, AccessError> {
    match value {
        None => Ok(None),
        Some(v) => interpret_decimal(v.as_str()?).map(Some),
    }
}

fn new_snode(
    value: Value,
    path: Option<usize>,
    member: bool,
    _paths: &mut PathArena,
) -> Result<SNode, AccessError> {
    let typ = lookup(&value, "type")
        .and_then(|v| v.as_str().ok().map(|s| s.to_string()))
        .unwrap_or_default();
    let optional = lookup(&value, "optional").is_some();
    let default = lookup(&value, "default");
    let mut node = SNode {
        value,
        path,
        member,
        typ: typ.clone(),
        keys: HashMap::new(),
        key_order: Vec::new(),
        other_key: None,
        items: None,
        cases: HashMap::new(),
        case_order: Vec::new(),
        alts: HashMap::new(),
        def_name: None,
        optional,
        default,
        min_length: None,
        max_length: None,
        not_blank: false,
        pattern_text: None,
        pattern: None,
        pattern_err: None,
        values: None,
        min: None,
        max: None,
        min_d: None,
        max_d: None,
        min_excl: false,
        max_excl: false,
        key_pattern_text: None,
        key_pattern: None,
        key_pattern_err: None,
        min_keys: None,
        max_keys: None,
        rules: None,
        min_items: None,
        max_items: None,
        unique: false,
        unique_key: None,
        discriminator: None,
    };
    match typ.as_str() {
        "string" => {
            node.min_length = count_of(lookup(&node.value, "minLength"))?;
            node.max_length = count_of(lookup(&node.value, "maxLength"))?;
            node.not_blank = lookup(&node.value, "notBlank").is_some();
            if let Some(p) = lookup(&node.value, "pattern") {
                let text = p.as_str()?.to_string();
                node.pattern_text = Some(text.clone());
                match compile_pattern(&text) {
                    Ok(pattern) => node.pattern = Some(pattern),
                    Err(e) => node.pattern_err = Some(e.message),
                }
            }
            if let Some(vals) = lookup(&node.value, "values") {
                node.values = Some(vals.items());
            }
        }
        "integer" => {
            node.min = count_of(lookup(&node.value, "min"))?;
            node.max = count_of(lookup(&node.value, "max"))?;
            if let Some(vals) = lookup(&node.value, "values") {
                node.values = Some(vals.items());
            }
        }
        "decimal" => {
            node.min_d = dec_of(lookup(&node.value, "min"))?;
            node.max_d = dec_of(lookup(&node.value, "max"))?;
            node.min_excl = lookup(&node.value, "minExclusive").is_some();
            node.max_excl = lookup(&node.value, "maxExclusive").is_some();
            if let Some(vals) = lookup(&node.value, "values") {
                node.values = Some(vals.items());
            }
        }
        "map" => {
            if let Some(p) = lookup(&node.value, "keyPattern") {
                let text = p.as_str()?.to_string();
                node.key_pattern_text = Some(text.clone());
                match compile_pattern(&text) {
                    Ok(pattern) => node.key_pattern = Some(pattern),
                    Err(e) => node.key_pattern_err = Some(e.message),
                }
            }
            node.min_keys = count_of(lookup(&node.value, "minKeys"))?;
            node.max_keys = count_of(lookup(&node.value, "maxKeys"))?;
            if let Some(r) = lookup(&node.value, "rules") {
                node.rules = Some(r.items());
            }
        }
        "array" => {
            node.min_items = count_of(lookup(&node.value, "minItems"))?;
            node.max_items = count_of(lookup(&node.value, "maxItems"))?;
            node.unique = lookup(&node.value, "unique").is_some();
            if let Some(u) = lookup(&node.value, "uniqueKey") {
                node.unique_key = Some(u.as_str()?.to_string());
            }
        }
        "ref" => {
            if let Some(d) = lookup(&node.value, "definition") {
                node.def_name = Some(d.as_str()?.to_string());
            }
        }
        "taggedUnion" => {
            if let Some(d) = lookup(&node.value, "discriminator") {
                node.discriminator = Some(d.as_str()?.to_string());
            }
        }
        _ => {}
    }
    Ok(node)
}

fn build_graph(doc: &Value) -> Result<SchemaGraph, AccessError> {
    let mut paths = PathArena::new();
    let root_path = Some(paths.add(None, Segment::Key("root".to_string())));
    let root_val = lookup(doc, "root").unwrap_or_else(Value::null);
    let root_node = new_snode(root_val, root_path, false, &mut paths)?;
    let mut nodes = vec![root_node];
    let root = 0usize;
    let mut defs: HashMap<String, usize> = HashMap::new();
    let mut def_names: Vec<String> = Vec::new();
    let mut stack: Vec<usize> = vec![root];
    if let Some(defs_val) = lookup(doc, "definitions") {
        if defs_val.kind() == Kind::Map {
            let defs_path = Some(paths.add(None, Segment::Key("definitions".to_string())));
            let entries = defs_val.entries();
            let mut def_ids: Vec<(String, usize)> = Vec::new();
            for (name, val) in entries {
                let path = Some(paths.add(defs_path, Segment::Key(name.clone())));
                let node = new_snode(val, path, false, &mut paths)?;
                let id = nodes.len();
                nodes.push(node);
                def_ids.push((name.clone(), id));
                def_names.push(name);
                stack.push(id);
            }
            for (name, id) in def_ids {
                defs.insert(name, id);
            }
        }
    }
    while let Some(id) = stack.pop() {
        let typ = nodes[id].typ.clone();
        let node_path = nodes[id].path;
        let node_value = nodes[id].value.clone();
        match typ.as_str() {
            "map" => {
                let mut key_entries: Option<Vec<(String, usize)>> = None;
                if let Some(keys_val) = lookup(&node_value, "keys") {
                    if keys_val.kind() == Kind::Map {
                        let keys_path =
                            Some(paths.add(node_path, Segment::Key("keys".to_string())));
                        let entries = keys_val.entries();
                        let mut list = Vec::new();
                        for (name, val) in entries {
                            let path = Some(paths.add(keys_path, Segment::Key(name.clone())));
                            let child = new_snode(val, path, true, &mut paths)?;
                            let cid = nodes.len();
                            nodes.push(child);
                            list.push((name, cid));
                            stack.push(cid);
                        }
                        key_entries = Some(list);
                    }
                }
                let mut other_id: Option<usize> = None;
                if let Some(ok_val) = lookup(&node_value, "otherKeys") {
                    let path = Some(paths.add(node_path, Segment::Key("otherKeys".to_string())));
                    let child = new_snode(ok_val, path, false, &mut paths)?;
                    let cid = nodes.len();
                    nodes.push(child);
                    other_id = Some(cid);
                    stack.push(cid);
                }
                if let Some(list) = key_entries {
                    for (name, cid) in list {
                        nodes[id].keys.insert(name.clone(), cid);
                        nodes[id].key_order.push(name);
                    }
                }
                nodes[id].other_key = other_id;
            }
            "array" => {
                if let Some(items_val) = lookup(&node_value, "items") {
                    let path = Some(paths.add(node_path, Segment::Key("items".to_string())));
                    let child = new_snode(items_val, path, false, &mut paths)?;
                    let cid = nodes.len();
                    nodes.push(child);
                    nodes[id].items = Some(cid);
                    stack.push(cid);
                }
            }
            "taggedUnion" => {
                if let Some(cases_val) = lookup(&node_value, "cases") {
                    let cases_path = Some(paths.add(node_path, Segment::Key("cases".to_string())));
                    let entries = cases_val.entries();
                    let mut list = Vec::new();
                    for (name, val) in entries {
                        let path = Some(paths.add(cases_path, Segment::Key(name.clone())));
                        let child = new_snode(val, path, false, &mut paths)?;
                        let cid = nodes.len();
                        nodes.push(child);
                        list.push((name, cid));
                        stack.push(cid);
                    }
                    for (name, cid) in list {
                        nodes[id].cases.insert(name.clone(), cid);
                        nodes[id].case_order.push(name);
                    }
                }
            }
            "kindUnion" => {
                for alt in KIND_ALTERNATIVES {
                    if let Some(av) = lookup(&node_value, alt) {
                        let path = Some(paths.add(node_path, Segment::Key(alt.to_string())));
                        let child = new_snode(av, path, false, &mut paths)?;
                        let cid = nodes.len();
                        nodes.push(child);
                        nodes[id].alts.insert(alt.to_string(), cid);
                        stack.push(cid);
                    }
                }
            }
            _ => {}
        }
    }
    Ok(SchemaGraph {
        nodes,
        root,
        defs,
        def_names,
        paths,
    })
}

fn resolve_node(graph: &SchemaGraph, mut node: Option<usize>) -> Option<usize> {
    let mut seen: HashSet<usize> = HashSet::new();
    while let Some(id) = node {
        if graph.nodes[id].typ != "ref" {
            return Some(id);
        }
        if !seen.insert(id) {
            return None;
        }
        let name = graph.nodes[id].def_name.clone()?;
        node = graph.defs.get(&name).copied();
    }
    None
}

fn walk_children(graph: &SchemaGraph, id: usize) -> Vec<usize> {
    let node = &graph.nodes[id];
    let mut out = Vec::new();
    for k in &node.key_order {
        out.push(node.keys[k]);
    }
    if let Some(o) = node.other_key {
        out.push(o);
    }
    if let Some(i) = node.items {
        out.push(i);
    }
    for k in &node.case_order {
        out.push(node.cases[k]);
    }
    for alt in KIND_ALTERNATIVES {
        if let Some(&c) = node.alts.get(alt) {
            out.push(c);
        }
    }
    out
}

fn document_children(graph: &SchemaGraph, id: usize) -> Vec<usize> {
    let node = &graph.nodes[id];
    let mut out = Vec::new();
    let entries = node.value.entries();
    for (kw, _) in entries {
        match kw.as_str() {
            "keys" if node.typ == "map" => {
                for k in &node.key_order {
                    out.push(node.keys[k]);
                }
            }
            "otherKeys" if node.typ == "map" => {
                if let Some(o) = node.other_key {
                    out.push(o);
                }
            }
            "items" if node.typ == "array" => {
                if let Some(i) = node.items {
                    out.push(i);
                }
            }
            "cases" if node.typ == "taggedUnion" => {
                for k in &node.case_order {
                    out.push(node.cases[k]);
                }
            }
            other if node.typ == "kindUnion" && KIND_ALTERNATIVES.contains(&other) => {
                if let Some(&c) = node.alts.get(other) {
                    out.push(c);
                }
            }
            _ => {}
        }
    }
    out
}

fn has_unusable_reference(graph: &SchemaGraph, start: usize) -> bool {
    let mut seen: HashSet<usize> = HashSet::new();
    let mut pending = vec![start];
    while let Some(id) = pending.pop() {
        if !seen.insert(id) {
            continue;
        }
        if resolve_node(graph, Some(id)).is_none() {
            return true;
        }
        let node = &graph.nodes[id];
        for alt in KIND_ALTERNATIVES {
            if let Some(&child) = node.alts.get(alt) {
                match resolve_node(graph, Some(child)) {
                    None => return true,
                    Some(r) => {
                        if !alternative_fits(alt, &graph.nodes[r].typ) {
                            return true;
                        }
                    }
                }
            }
        }
        for (&_, &case) in node.cases.iter() {
            match resolve_node(graph, Some(case)) {
                None => return true,
                Some(r) => {
                    if graph.nodes[r].typ != "map" {
                        return true;
                    }
                }
            }
        }
        pending.extend(walk_children(graph, id));
        if node.typ == "ref" {
            if let Some(name) = &node.def_name {
                if let Some(&target) = graph.defs.get(name) {
                    pending.push(target);
                }
            }
        }
    }
    false
}

static META: OnceLock<Schema> = OnceLock::new();
pub static META_SCHEMA_TEXT: &str = include_str!("meta-schema.riffle");

fn meta_schema() -> &'static Schema {
    META.get_or_init(|| {
        let doc = crate::parser::parse_one(META_SCHEMA_TEXT.as_bytes())
            .expect("embedded meta-schema parses");
        let graph = build_graph(&doc).expect("embedded meta-schema builds");
        Schema { graph }
    })
}

// ------------------------------------------------------------------------------------------------
// Validation (§12)

enum Task {
    Validate {
        value: Value,
        node: usize,
        path: Option<usize>,
    },
    MapNext {
        value: Value,
        node: usize,
        path: Option<usize>,
        index: usize,
    },
    MapFinish {
        value: Value,
        node: usize,
        path: Option<usize>,
    },
    ArrayFinish {
        value: Value,
        node: usize,
        path: Option<usize>,
    },
}

struct Validator<'a> {
    graph: &'a SchemaGraph,
    problems: Vec<Problem>,
    paths: PathArena,
    root_path: Option<usize>,
    interner: Interner,
    allowed: HashMap<usize, HashSet<String>>,
}

impl<'a> Validator<'a> {
    fn new(graph: &'a SchemaGraph, _lenient: bool, initial_segments: &[Segment]) -> Self {
        let (paths, root_path) = PathArena::from_segments(initial_segments);
        Validator {
            graph,
            problems: Vec::new(),
            paths,
            root_path,
            interner: Interner::new(),
            allowed: HashMap::new(),
        }
    }

    fn add(
        &mut self,
        category: &str,
        path: Option<usize>,
        value: &Value,
        reason: String,
        at_key: bool,
    ) {
        let rendered = self.paths.render(path);
        self.problems.push(Problem {
            category: category.to_string(),
            path: rendered,
            line: value.line(),
            column: if at_key { 0 } else { value.column() },
            reason,
        });
    }

    fn child_path(&mut self, parent: Option<usize>, seg: Segment) -> usize {
        self.paths.child(parent, seg)
    }

    fn select_node(&mut self, value: &Value, start: usize, path: Option<usize>) -> Option<usize> {
        let mut seen: HashSet<usize> = HashSet::new();
        let mut node = Some(start);
        while let Some(id) = node {
            if !seen.insert(id) {
                return None;
            }
            let typ = self.graph.nodes[id].typ.clone();
            match typ.as_str() {
                "ref" => {
                    let name = self.graph.nodes[id].def_name.clone()?;
                    node = self.graph.defs.get(&name).copied();
                    node?;
                }
                "kindUnion" => {
                    let key = value.kind().as_str();
                    match self.graph.nodes[id].alts.get(key).copied() {
                        Some(alt) => node = Some(alt),
                        None => {
                            self.add(
                                "WRONG_KIND",
                                path,
                                value,
                                "no kindUnion alternative accepts this kind".to_string(),
                                false,
                            );
                            return None;
                        }
                    }
                }
                "taggedUnion" => {
                    if value.kind() != Kind::Map {
                        self.add(
                            "WRONG_KIND",
                            path,
                            value,
                            "a taggedUnion requires a map".to_string(),
                            false,
                        );
                        return None;
                    }
                    let disc = self.graph.nodes[id]
                        .discriminator
                        .clone()
                        .unwrap_or_default();
                    let member = match value.get_member(&disc) {
                        Some(m) => m,
                        None => {
                            let p = self.child_path(path, Segment::Key(disc.clone()));
                            self.add(
                                "MISSING",
                                Some(p),
                                value,
                                format!("missing discriminator '{}'", disc),
                                false,
                            );
                            return None;
                        }
                    };
                    let member_text = match member.kind_ref() {
                        NodeKind::Str(s) => s.clone(),
                        _ => {
                            let p = self.child_path(path, Segment::Key(disc.clone()));
                            self.add(
                                "WRONG_KIND",
                                Some(p),
                                &member,
                                "the discriminator must be a string".to_string(),
                                false,
                            );
                            return None;
                        }
                    };
                    let case = self.graph.nodes[id].cases.get(&member_text).copied();
                    match case {
                        Some(c) => node = Some(c),
                        None => {
                            let allowed = self.graph.nodes[id].case_order.join(", ");
                            let p = self.child_path(path, Segment::Key(disc));
                            self.add(
                                "NOT_ALLOWED",
                                Some(p),
                                &member,
                                format!("discriminator is not one of: {}", allowed),
                                false,
                            );
                            return None;
                        }
                    }
                }
                _ => return Some(id),
            }
        }
        None
    }

    fn comparison_key(&mut self, value: &Value, type_name: Option<&str>) -> String {
        if let NodeKind::Str(text) = value.kind_ref() {
            if type_name == Some("integer") {
                if let Ok(n) = interpret_int64(text) {
                    return format!("i\0{}", Decimal::from_i64(n).key());
                }
            } else if type_name == Some("decimal") {
                if let Ok(d) = interpret_decimal(text) {
                    return format!("d\0{}", d.key());
                }
            }
        }
        format!("v\0{}", self.interner.ident(value))
    }

    fn scalar_type(&self, node: Option<usize>) -> Option<String> {
        let resolved = resolve_node(self.graph, node)?;
        let typ = &self.graph.nodes[resolved].typ;
        if is_scalar(typ) {
            Some(typ.clone())
        } else {
            None
        }
    }

    fn allowed_keys(&mut self, node_id: usize) -> HashSet<String> {
        if let Some(set) = self.allowed.get(&node_id) {
            return set.clone();
        }
        let typ = self.graph.nodes[node_id].typ.clone();
        let values = self.graph.nodes[node_id].values.clone().unwrap_or_default();
        let mut set = HashSet::new();
        for item in &values {
            set.insert(self.comparison_key(item, Some(typ.as_str())));
        }
        self.allowed.insert(node_id, set.clone());
        set
    }

    fn validate_iterative(&mut self, value: &Value, node: usize, path: Option<usize>) {
        let mut stack = vec![Task::Validate {
            value: value.clone(),
            node,
            path,
        }];
        while let Some(task) = stack.pop() {
            match task {
                Task::Validate { value, node, path } => {
                    self.run_validate(value, node, path, &mut stack)
                }
                Task::MapNext {
                    value,
                    node,
                    path,
                    index,
                } => self.map_next(value, node, path, index, &mut stack),
                Task::MapFinish { value, node, path } => self.finish_map(&value, node, path),
                Task::ArrayFinish { value, node, path } => self.finish_array(&value, node, path),
            }
        }
    }

    fn run_validate(
        &mut self,
        value: Value,
        node: usize,
        path: Option<usize>,
        stack: &mut Vec<Task>,
    ) {
        let selected = match self.select_node(&value, node, path) {
            Some(n) => n,
            None => return,
        };
        let typ = self.graph.nodes[selected].typ.clone();
        match typ.as_str() {
            "any" => {}
            "null" => {
                if value.kind() != Kind::Null {
                    self.add(
                        "WRONG_KIND",
                        path,
                        &value,
                        "expected null".to_string(),
                        false,
                    );
                }
            }
            "string" | "integer" | "decimal" | "boolean" => {
                if value.kind() != Kind::String {
                    self.add(
                        "WRONG_KIND",
                        path,
                        &value,
                        format!("expected a string ({})", typ),
                        false,
                    );
                } else {
                    self.check_scalar(&value, selected, path);
                }
            }
            "map" => {
                if value.kind() != Kind::Map {
                    self.add(
                        "WRONG_KIND",
                        path,
                        &value,
                        "expected a map".to_string(),
                        false,
                    );
                    return;
                }
                stack.push(Task::MapFinish {
                    value: value.clone(),
                    node: selected,
                    path,
                });
                stack.push(Task::MapNext {
                    value,
                    node: selected,
                    path,
                    index: 0,
                });
            }
            "array" => {
                if value.kind() != Kind::Array {
                    self.add(
                        "WRONG_KIND",
                        path,
                        &value,
                        "expected an array".to_string(),
                        false,
                    );
                    return;
                }
                stack.push(Task::ArrayFinish {
                    value: value.clone(),
                    node: selected,
                    path,
                });
                let items = value.items();
                for (i, item) in items.into_iter().enumerate().rev() {
                    let child_path = self.child_path(path, Segment::Index(i));
                    let items_node = self.graph.nodes[selected].items.unwrap_or(selected);
                    stack.push(Task::Validate {
                        value: item,
                        node: items_node,
                        path: Some(child_path),
                    });
                }
            }
            _ => {}
        }
    }

    fn map_next(
        &mut self,
        value: Value,
        node: usize,
        path: Option<usize>,
        index: usize,
        stack: &mut Vec<Task>,
    ) {
        let entries = value.entries();
        if index >= entries.len() {
            return;
        }
        let (key, child) = entries[index].clone();
        let child_path = self.child_path(path, Segment::Key(key.clone()));
        let member = self.graph.nodes[node].keys.get(&key).copied();
        if let Some(member) = member {
            stack.push(Task::MapNext {
                value: value.clone(),
                node,
                path,
                index: index + 1,
            });
            stack.push(Task::Validate {
                value: child,
                node: member,
                path: Some(child_path),
            });
            return;
        }
        let other = self.graph.nodes[node].other_key;
        if let Some(other) = other {
            let key_pattern_text = self.graph.nodes[node].key_pattern_text.clone();
            if let Some(pattern) = self.graph.nodes[node].key_pattern.as_ref() {
                if !pattern.full_match(&key) {
                    let reason = format!(
                        "key does not match keyPattern {}",
                        key_pattern_text.unwrap_or_default()
                    );
                    self.add("PATTERN_MISMATCH", Some(child_path), &child, reason, true);
                }
            }
            stack.push(Task::MapNext {
                value: value.clone(),
                node,
                path,
                index: index + 1,
            });
            stack.push(Task::Validate {
                value: child,
                node: other,
                path: Some(child_path),
            });
            return;
        }
        self.add(
            "UNKNOWN_KEY",
            Some(child_path),
            &child,
            "key is not declared".to_string(),
            true,
        );
        stack.push(Task::MapNext {
            value,
            node,
            path,
            index: index + 1,
        });
    }

    fn finish_map(&mut self, value: &Value, node: usize, path: Option<usize>) {
        let key_order = self.graph.nodes[node].key_order.clone();
        for name in &key_order {
            let member = self.graph.nodes[node].keys[name];
            if !self.graph.nodes[member].optional && value.get_member(name).is_none() {
                let p = self.child_path(path, Segment::Key(name.clone()));
                self.add(
                    "MISSING",
                    Some(p),
                    value,
                    format!("required member '{}' is absent", name),
                    false,
                );
            }
        }
        let count = value.len() as i64;
        let min_keys = self.graph.nodes[node].min_keys;
        let max_keys = self.graph.nodes[node].max_keys;
        if min_keys.map(|m| count < m).unwrap_or(false) {
            self.add(
                "INVALID_SIZE",
                path,
                value,
                format!("fewer than minKeys {}", min_keys.unwrap()),
                false,
            );
        } else if max_keys.map(|m| count > m).unwrap_or(false) {
            self.add(
                "INVALID_SIZE",
                path,
                value,
                format!("more than maxKeys {}", max_keys.unwrap()),
                false,
            );
        }
        let rules = self.graph.nodes[node].rules.clone().unwrap_or_default();
        for rule in &rules {
            self.check_rule(rule, value, node, path);
        }
    }

    fn finish_array(&mut self, value: &Value, node: usize, path: Option<usize>) {
        let items = value.items();
        let count = items.len() as i64;
        let min_items = self.graph.nodes[node].min_items;
        let max_items = self.graph.nodes[node].max_items;
        if min_items.map(|m| count < m).unwrap_or(false) {
            self.add(
                "INVALID_SIZE",
                path,
                value,
                format!("fewer than minItems {}", min_items.unwrap()),
                false,
            );
        } else if max_items.map(|m| count > m).unwrap_or(false) {
            self.add(
                "INVALID_SIZE",
                path,
                value,
                format!("more than maxItems {}", max_items.unwrap()),
                false,
            );
        }
        if self.graph.nodes[node].unique {
            let type_name = self.scalar_type(self.graph.nodes[node].items);
            let mut seen: HashSet<String> = HashSet::new();
            for (i, element) in items.iter().enumerate() {
                let key = self.comparison_key(element, type_name.as_deref());
                if !seen.insert(key) {
                    let p = self.child_path(path, Segment::Index(i));
                    self.add(
                        "DUPLICATE",
                        Some(p),
                        element,
                        "duplicates an earlier element".to_string(),
                        false,
                    );
                }
            }
        } else if let Some(name) = self.graph.nodes[node].unique_key.clone() {
            let items_node = self.graph.nodes[node].items;
            let mut seen: HashSet<String> = HashSet::new();
            for (i, element) in items.iter().enumerate() {
                if element.kind() != Kind::Map {
                    continue;
                }
                let member = match element.get_member(&name) {
                    Some(m) => m,
                    None => continue,
                };
                let member_node = self.unique_member_node(items_node, element, &name);
                let type_name = self.scalar_type(member_node);
                let key = self.comparison_key(&member, type_name.as_deref());
                if !seen.insert(key) {
                    let p = self.child_path(path, Segment::Index(i));
                    self.add(
                        "DUPLICATE",
                        Some(p),
                        element,
                        format!("duplicates the '{}' of an earlier element", name),
                        false,
                    );
                }
            }
        }
    }

    fn unique_member_node(
        &self,
        start: Option<usize>,
        element: &Value,
        name: &str,
    ) -> Option<usize> {
        let mut seen: HashSet<usize> = HashSet::new();
        let mut node = start;
        while let Some(id) = node {
            if !seen.insert(id) {
                return None;
            }
            let typ = self.graph.nodes[id].typ.clone();
            match typ.as_str() {
                "ref" => {
                    let nm = self.graph.nodes[id].def_name.clone()?;
                    node = self.graph.defs.get(&nm).copied();
                }
                "kindUnion" => node = self.graph.nodes[id].alts.get("map").copied(),
                "taggedUnion" => {
                    let disc_name = self.graph.nodes[id]
                        .discriminator
                        .clone()
                        .unwrap_or_default();
                    node = match element.get_member(&disc_name) {
                        Some(disc) => match disc.kind_ref() {
                            NodeKind::Str(s) => self.graph.nodes[id].cases.get(s).copied(),
                            _ => None,
                        },
                        None => None,
                    };
                }
                "map" => {
                    return self.graph.nodes[id]
                        .keys
                        .get(name)
                        .copied()
                        .or(self.graph.nodes[id].other_key);
                }
                _ => return None,
            }
        }
        None
    }

    fn check_scalar(&mut self, value: &Value, node: usize, path: Option<usize>) {
        let text = match value.kind_ref() {
            NodeKind::Str(s) => s.clone(),
            _ => return,
        };
        let typ = self.graph.nodes[node].typ.clone();
        match typ.as_str() {
            "integer" => match interpret_int64(&text) {
                Err(e) => {
                    let reason = if e.category == "INVALID_FORMAT" {
                        "not a 64-bit integer".to_string()
                    } else {
                        "outside the signed 64-bit range".to_string()
                    };
                    self.add(&e.category, path, value, reason, false);
                }
                Ok(number) => {
                    let min = self.graph.nodes[node].min;
                    let max = self.graph.nodes[node].max;
                    if min.map(|m| number < m).unwrap_or(false) {
                        self.add(
                            "OUT_OF_RANGE",
                            path,
                            value,
                            format!("below the minimum {}", min.unwrap()),
                            false,
                        );
                    } else if max.map(|m| number > m).unwrap_or(false) {
                        self.add(
                            "OUT_OF_RANGE",
                            path,
                            value,
                            format!("above the maximum {}", max.unwrap()),
                            false,
                        );
                    }
                    if self.graph.nodes[node].values.is_some() {
                        let key = format!("i\0{}", Decimal::from_i64(number).key());
                        if !self.allowed_keys(node).contains(&key) {
                            self.add(
                                "NOT_ALLOWED",
                                path,
                                value,
                                "not one of the allowed values".to_string(),
                                false,
                            );
                        }
                    }
                }
            },
            "decimal" => match interpret_decimal(&text) {
                Err(e) => {
                    let reason = if e.category == "INVALID_FORMAT" {
                        "not a decimal".to_string()
                    } else {
                        "decimal exponent outside the supported range".to_string()
                    };
                    self.add(&e.category, path, value, reason, false);
                }
                Ok(number) => {
                    let min_d = self.graph.nodes[node].min_d.clone();
                    let max_d = self.graph.nodes[node].max_d.clone();
                    let min_excl = self.graph.nodes[node].min_excl;
                    let max_excl = self.graph.nodes[node].max_excl;
                    let below = match &min_d {
                        Some(m) => {
                            let cmp = number.compare(m);
                            cmp == std::cmp::Ordering::Less
                                || (min_excl && cmp == std::cmp::Ordering::Equal)
                        }
                        None => false,
                    };
                    if below {
                        self.add(
                            "OUT_OF_RANGE",
                            path,
                            value,
                            "below the minimum".to_string(),
                            false,
                        );
                    } else if let Some(m) = &max_d {
                        let cmp = number.compare(m);
                        if cmp == std::cmp::Ordering::Greater
                            || (max_excl && cmp == std::cmp::Ordering::Equal)
                        {
                            self.add(
                                "OUT_OF_RANGE",
                                path,
                                value,
                                "above the maximum".to_string(),
                                false,
                            );
                        }
                    }
                    if self.graph.nodes[node].values.is_some() {
                        let key = format!("d\0{}", number.key());
                        if !self.allowed_keys(node).contains(&key) {
                            self.add(
                                "NOT_ALLOWED",
                                path,
                                value,
                                "not one of the allowed values".to_string(),
                                false,
                            );
                        }
                    }
                }
            },
            "boolean" => {
                if text != "true" && text != "false" {
                    self.add(
                        "INVALID_FORMAT",
                        path,
                        value,
                        "not a boolean (true or false)".to_string(),
                        false,
                    );
                }
            }
            _ => {
                if self.graph.nodes[node].values.is_some() {
                    let key = format!("v\0{}", self.interner.ident(value));
                    if !self.allowed_keys(node).contains(&key) {
                        self.add(
                            "NOT_ALLOWED",
                            path,
                            value,
                            "not one of the allowed values".to_string(),
                            false,
                        );
                    }
                    return;
                }
                let length = text.chars().count() as i64;
                let min_length = self.graph.nodes[node].min_length;
                let max_length = self.graph.nodes[node].max_length;
                if min_length.map(|m| length < m).unwrap_or(false) {
                    self.add(
                        "INVALID_LENGTH",
                        path,
                        value,
                        format!("shorter than minLength {}", min_length.unwrap()),
                        false,
                    );
                } else if max_length.map(|m| length > m).unwrap_or(false) {
                    self.add(
                        "INVALID_LENGTH",
                        path,
                        value,
                        format!("longer than maxLength {}", max_length.unwrap()),
                        false,
                    );
                }
                if self.graph.nodes[node].not_blank
                    && text.chars().all(|c| matches!(c, '\t' | '\n' | '\r' | ' '))
                {
                    self.add("BLANK", path, value, "must not be blank".to_string(), false);
                }
                if let Some(pattern) = self.graph.nodes[node].pattern.as_ref() {
                    if !pattern.full_match(&text) {
                        let ptext = self.graph.nodes[node]
                            .pattern_text
                            .clone()
                            .unwrap_or_default();
                        let reason = format!("does not match pattern {}", ptext);
                        self.add("PATTERN_MISMATCH", path, value, reason, false);
                    }
                }
            }
        }
    }

    fn check_rule(&mut self, rule: &Value, value: &Value, node: usize, path: Option<usize>) {
        let name = lookup(rule, "rule")
            .and_then(|v| v.as_str().ok().map(|s| s.to_string()))
            .unwrap_or_default();
        if name == "memberOf" {
            let key_name = lookup(rule, "key")
                .and_then(|v| v.as_str().ok().map(|s| s.to_string()))
                .unwrap_or_default();
            let array_name = lookup(rule, "array")
                .and_then(|v| v.as_str().ok().map(|s| s.to_string()))
                .unwrap_or_default();
            let key_value = match value.get_member(&key_name) {
                Some(v) => v,
                None => return,
            };
            let array_value = match value.get_member(&array_name) {
                Some(v) => v,
                None => return,
            };
            if array_value.kind() != Kind::Array {
                return;
            }
            let type_name = self.scalar_type(self.graph.nodes[node].keys.get(&key_name).copied());
            let wanted = self.comparison_key(&key_value, type_name.as_deref());
            for element in array_value.items() {
                if self.comparison_key(&element, type_name.as_deref()) == wanted {
                    return;
                }
            }
            let p = self.child_path(path, Segment::Key(key_name.clone()));
            self.add(
                "RULE_VIOLATION",
                Some(p),
                &key_value,
                format!(
                    "memberOf: '{}' is not an element of '{}'",
                    key_name, array_name
                ),
                false,
            );
            return;
        }
        let keys_val = lookup(rule, "keys");
        let names: Vec<String> = keys_val
            .map(|v| {
                v.items()
                    .iter()
                    .filter_map(|x| x.as_str().ok().map(|s| s.to_string()))
                    .collect()
            })
            .unwrap_or_default();
        let present = names
            .iter()
            .filter(|n| value.get_member(n).is_some())
            .count();
        let ok = match name.as_str() {
            "exactlyOne" => present == 1,
            "atMostOne" => present <= 1,
            "allOrNone" => present == 0 || present == names.len(),
            "requires" => {
                let key_name = lookup(rule, "key")
                    .and_then(|v| v.as_str().ok().map(|s| s.to_string()))
                    .unwrap_or_default();
                value.get_member(&key_name).is_none() || present == names.len()
            }
            _ => true,
        };
        if !ok {
            self.add(
                "RULE_VIOLATION",
                path,
                value,
                format!("{} rule on keys: {}", name, names.join(", ")),
                false,
            );
        }
    }
}

fn validate_with_graph(
    graph: &SchemaGraph,
    node: usize,
    value: &Value,
    initial_segments: &[Segment],
    lenient: bool,
) -> Vec<Problem> {
    let mut validator = Validator::new(graph, lenient, initial_segments);
    validator.validate_iterative(value, node, validator.root_path);
    validator.problems
}

// ------------------------------------------------------------------------------------------------
// Defaults (§13)

struct FillSlot {
    key: String,
    is_const: bool,
    value: Value,
    node: usize,
}

enum FillFrame {
    Fill {
        value: Value,
        node: usize,
    },
    MapBuild {
        template: Value,
        resolved: usize,
        slots: Vec<FillSlot>,
        idx: usize,
        waiting: bool,
        pending_key: String,
        out_entries: Vec<(String, usize)>,
    },
    ArrayBuild {
        template: Value,
        resolved: usize,
        items: Vec<Value>,
        idx: usize,
        waiting: bool,
        out_items: Vec<usize>,
    },
}

fn select_fill(graph: &SchemaGraph, value: &Value, start: usize) -> Option<usize> {
    let mut seen: HashSet<usize> = HashSet::new();
    let mut node = Some(start);
    while let Some(id) = node {
        if !seen.insert(id) {
            return None;
        }
        let typ = graph.nodes[id].typ.clone();
        match typ.as_str() {
            "ref" => {
                let name = graph.nodes[id].def_name.clone()?;
                node = graph.defs.get(&name).copied();
            }
            "kindUnion" => {
                node = graph.nodes[id].alts.get(value.kind().as_str()).copied();
            }
            "taggedUnion" => {
                if value.kind() != Kind::Map {
                    return None;
                }
                let disc = graph.nodes[id].discriminator.clone().unwrap_or_default();
                node = match value.get_member(&disc) {
                    Some(d) => match d.kind_ref() {
                        NodeKind::Str(s) => graph.nodes[id].cases.get(s).copied(),
                        _ => None,
                    },
                    None => None,
                };
            }
            _ => return Some(id),
        }
    }
    None
}

struct Filler<'a> {
    graph: &'a SchemaGraph,
    out: Doc,
    path_map: HashMap<usize, usize>,
}

impl<'a> Filler<'a> {
    fn copy_value(&mut self, value: &Value) -> usize {
        self.out
            .copy_subtree_with_metadata_using(&value.doc, value.id, &mut self.path_map)
    }

    fn fill(mut self, root_value: &Value, root_node: usize) -> Value {
        let mut stack: Vec<FillFrame> = vec![FillFrame::Fill {
            value: root_value.clone(),
            node: root_node,
        }];
        let mut result: usize = 0;
        while let Some(frame) = stack.pop() {
            match frame {
                FillFrame::Fill { value, node } => {
                    let resolved = match select_fill(self.graph, &value, node) {
                        Some(r) => r,
                        None => {
                            result = self.copy_value(&value);
                            continue;
                        }
                    };
                    let typ = self.graph.nodes[resolved].typ.clone();
                    if typ == "map" && value.kind() == Kind::Map {
                        let mut slots: Vec<FillSlot> = Vec::new();
                        for (key, child) in value.entries() {
                            let member = self.graph.nodes[resolved]
                                .keys
                                .get(&key)
                                .copied()
                                .or(self.graph.nodes[resolved].other_key);
                            match member {
                                Some(m) => slots.push(FillSlot {
                                    key,
                                    is_const: false,
                                    value: child,
                                    node: m,
                                }),
                                None => slots.push(FillSlot {
                                    key,
                                    is_const: true,
                                    value: child,
                                    node: 0,
                                }),
                            }
                        }
                        let key_order = self.graph.nodes[resolved].key_order.clone();
                        for name in key_order {
                            let member = self.graph.nodes[resolved].keys[&name];
                            if value.get_member(&name).is_some() {
                                continue;
                            }
                            if self.graph.nodes[member].optional {
                                if let Some(default) = self.graph.nodes[member].default.clone() {
                                    let inserted = crate::value::clone_without_location(&default);
                                    slots.push(FillSlot {
                                        key: name,
                                        is_const: false,
                                        value: inserted,
                                        node: member,
                                    });
                                }
                            }
                        }
                        stack.push(FillFrame::MapBuild {
                            template: value,
                            resolved,
                            slots,
                            idx: 0,
                            waiting: false,
                            pending_key: String::new(),
                            out_entries: Vec::new(),
                        });
                    } else if typ == "array" && value.kind() == Kind::Array {
                        let items = value.items();
                        stack.push(FillFrame::ArrayBuild {
                            template: value,
                            resolved,
                            items,
                            idx: 0,
                            waiting: false,
                            out_items: Vec::new(),
                        });
                    } else {
                        result = self.copy_value(&value);
                    }
                }
                FillFrame::MapBuild {
                    template,
                    resolved,
                    slots,
                    mut idx,
                    waiting,
                    mut pending_key,
                    mut out_entries,
                } => {
                    if waiting {
                        out_entries.push((pending_key.clone(), result));
                        idx += 1;
                    }
                    if idx < slots.len() {
                        let slot_key = slots[idx].key.clone();
                        let is_const = slots[idx].is_const;
                        let slot_value = slots[idx].value.clone();
                        let slot_node = slots[idx].node;
                        if is_const {
                            let cid = self.copy_value(&slot_value);
                            out_entries.push((slot_key, cid));
                            idx += 1;
                            stack.push(FillFrame::MapBuild {
                                template,
                                resolved,
                                slots,
                                idx,
                                waiting: false,
                                pending_key,
                                out_entries,
                            });
                        } else {
                            pending_key = slot_key;
                            stack.push(FillFrame::MapBuild {
                                template,
                                resolved,
                                slots,
                                idx,
                                waiting: true,
                                pending_key,
                                out_entries,
                            });
                            stack.push(FillFrame::Fill {
                                value: slot_value,
                                node: slot_node,
                            });
                        }
                    } else {
                        let (line, col, path) = self.out.copy_node_metadata_using(
                            &template.doc,
                            template.id,
                            &mut self.path_map,
                        );
                        let id = self
                            .out
                            .push_node(NodeKind::Map(out_entries), line, col, path);
                        result = id;
                    }
                }
                FillFrame::ArrayBuild {
                    template,
                    resolved,
                    items,
                    mut idx,
                    waiting,
                    mut out_items,
                } => {
                    if waiting {
                        out_items.push(result);
                        idx += 1;
                    }
                    if idx < items.len() {
                        let child = items[idx].clone();
                        let item_node = self.graph.nodes[resolved].items.unwrap_or(resolved);
                        stack.push(FillFrame::ArrayBuild {
                            template,
                            resolved,
                            items,
                            idx,
                            waiting: true,
                            out_items,
                        });
                        stack.push(FillFrame::Fill {
                            value: child,
                            node: item_node,
                        });
                    } else {
                        let (line, col, path) = self.out.copy_node_metadata_using(
                            &template.doc,
                            template.id,
                            &mut self.path_map,
                        );
                        let id = self
                            .out
                            .push_node(NodeKind::Array(out_items), line, col, path);
                        result = id;
                    }
                }
            }
        }
        Value {
            doc: Arc::new(self.out),
            id: result,
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Loading (§11)

struct Loader<'a> {
    graph: &'a SchemaGraph,
}

impl<'a> Loader<'a> {
    fn problem(&self, category: &str, path: String, value: &Value, reason: String) -> Problem {
        Problem {
            category: category.to_string(),
            path,
            line: value.line(),
            column: value.column(),
            reason,
        }
    }

    fn render_with(&self, node_path: Option<usize>, suffix: &[Segment]) -> String {
        let mut segs = self.graph.paths.segments_of(node_path);
        segs.extend(suffix.iter().cloned());
        render_segments(&segs)
    }

    fn run(&self, doc: &Value) -> Vec<Problem> {
        let mut problems: Vec<Problem> = Vec::new();
        let mut visited_defs: HashSet<String> = HashSet::new();
        for (key, _) in doc.entries() {
            if key == "root" {
                self.walk(self.graph.root, &mut visited_defs, &mut problems);
            } else if key == "definitions" {
                for name in &self.graph.def_names {
                    if !visited_defs.contains(name) {
                        visited_defs.insert(name.clone());
                        let id = self.graph.defs[name];
                        self.walk(id, &mut visited_defs, &mut problems);
                    }
                }
            }
        }
        self.unused_pass(&mut problems);
        self.circular_pass(&mut problems);
        problems
    }

    fn walk(&self, start: usize, visited_defs: &mut HashSet<String>, problems: &mut Vec<Problem>) {
        let mut stack = vec![start];
        while let Some(node) = stack.pop() {
            if let Some(found) = self.check_node(node) {
                problems.push(found);
            }
            let mut children = walk_children(self.graph, node);
            if self.graph.nodes[node].typ == "ref" {
                if let Some(name) = &self.graph.nodes[node].def_name {
                    if self.graph.defs.contains_key(name) && !visited_defs.contains(name) {
                        visited_defs.insert(name.clone());
                        children.push(self.graph.defs[name]);
                    }
                }
            }
            for child in children.into_iter().rev() {
                stack.push(child);
            }
        }
    }

    fn check_node(&self, node: usize) -> Option<Problem> {
        if let Some(p) = self.check_constraints(node) {
            return Some(p);
        }
        if let Some(p) = self.check_patterns(node) {
            return Some(p);
        }
        if let Some(p) = self.check_tagged_union(node) {
            return Some(p);
        }
        if let Some(p) = self.check_kind_union(node) {
            return Some(p);
        }
        if let Some(p) = self.check_ref(node) {
            return Some(p);
        }
        if let Some(p) = self.check_root(node) {
            return Some(p);
        }
        if let Some(p) = self.check_default(node) {
            return Some(p);
        }
        if let Some(p) = self.check_rules(node) {
            return Some(p);
        }
        None
    }

    fn check_constraints(&self, node_id: usize) -> Option<Problem> {
        let node = &self.graph.nodes[node_id];
        let bad = |reason: &str| {
            Some(self.problem(
                "INVALID_CONSTRAINT",
                self.render_with(node.path, &[]),
                &node.value,
                reason.to_string(),
            ))
        };
        let has_values = node.value.get_member("values").is_some();
        let constraint_keywords: &[&str] = match node.typ.as_str() {
            "string" => &["minLength", "maxLength", "notBlank", "pattern"],
            "integer" => &["min", "max"],
            "decimal" => &["min", "max", "minExclusive", "maxExclusive"],
            _ => &[],
        };
        if has_values
            && constraint_keywords
                .iter()
                .any(|k| node.value.get_member(k).is_some())
        {
            return bad("values cannot be combined with another constraint");
        }
        if let (Some(min), Some(max)) = (node.min_length, node.max_length) {
            if min > max {
                return bad("minLength is greater than maxLength");
            }
        }
        if node.typ == "integer" {
            if let (Some(min), Some(max)) = (node.min, node.max) {
                if min > max {
                    return bad("min is greater than max");
                }
            }
        }
        if node.typ == "decimal" {
            if let (Some(min), Some(max)) = (&node.min_d, &node.max_d) {
                let cmp = min.compare(max);
                if cmp == std::cmp::Ordering::Greater
                    || (cmp == std::cmp::Ordering::Equal && (node.min_excl || node.max_excl))
                {
                    return bad("min and max leave an empty range");
                }
            }
            if (node.min_excl && node.min_d.is_none()) || (node.max_excl && node.max_d.is_none()) {
                return bad("an exclusive flag requires its bound");
            }
        }
        if let (Some(min), Some(max)) = (node.min_keys, node.max_keys) {
            if min > max {
                return bad("minKeys is greater than maxKeys");
            }
        }
        if let (Some(min), Some(max)) = (node.min_items, node.max_items) {
            if min > max {
                return bad("minItems is greater than maxItems");
            }
        }
        if node.typ == "map" && node.key_pattern_text.is_some() && node.other_key.is_none() {
            return bad("keyPattern requires otherKeys");
        }
        if node.typ == "array" && node.unique && node.unique_key.is_some() {
            return bad("unique and uniqueKey cannot both appear");
        }
        if !node.member && (node.optional || node.default.is_some()) {
            return bad("optional and default are allowed only on a member node");
        }
        if node.default.is_some() && !node.optional {
            return bad("default requires optional : true");
        }
        if let Some(values) = &node.values {
            let mut validator = Validator::new(self.graph, false, &[]);
            let mut seen: HashSet<String> = HashSet::new();
            for item in values {
                let key = validator.comparison_key(item, Some(node.typ.as_str()));
                if !seen.insert(key) {
                    return bad("values holds two equal entries");
                }
            }
        }
        None
    }

    fn check_patterns(&self, node_id: usize) -> Option<Problem> {
        let node = &self.graph.nodes[node_id];
        if node.typ == "string" {
            if let Some(err) = &node.pattern_err {
                let pat_val = node.value.get_member("pattern").unwrap_or_else(Value::null);
                return Some(self.problem(
                    "INVALID_PATTERN",
                    self.render_with(node.path, &[Segment::Key("pattern".to_string())]),
                    &pat_val,
                    format!("not a valid I-Regexp: {}", err),
                ));
            }
        }
        if node.typ == "map" {
            if let Some(err) = &node.key_pattern_err {
                let pat_val = node
                    .value
                    .get_member("keyPattern")
                    .unwrap_or_else(Value::null);
                return Some(self.problem(
                    "INVALID_PATTERN",
                    self.render_with(node.path, &[Segment::Key("keyPattern".to_string())]),
                    &pat_val,
                    format!("not a valid I-Regexp: {}", err),
                ));
            }
        }
        None
    }

    fn check_tagged_union(&self, node_id: usize) -> Option<Problem> {
        let node = &self.graph.nodes[node_id];
        if node.typ != "taggedUnion" {
            return None;
        }
        let disc = node.discriminator.clone().unwrap_or_default();
        for case_name in &node.case_order {
            let case_id = node.cases[case_name];
            let resolved = match resolve_node(self.graph, Some(case_id)) {
                Some(r) => r,
                None => continue,
            };
            let mut usable = false;
            if self.graph.nodes[resolved].typ == "map" {
                if let Some(&member) = self.graph.nodes[resolved].keys.get(&disc) {
                    if !self.graph.nodes[member].optional {
                        let member_resolved = resolve_node(self.graph, Some(member));
                        usable = match member_resolved {
                            None => true,
                            Some(m) => self.graph.nodes[m].typ == "string",
                        };
                    }
                }
            }
            if !usable {
                let case = &self.graph.nodes[case_id];
                return Some(self.problem(
                    "INVALID_CONSTRAINT",
                    self.render_with(case.path, &[]),
                    &case.value,
                    format!(
                        "case must be a map declaring '{}' as a required string member",
                        disc
                    ),
                ));
            }
        }
        None
    }

    fn check_kind_union(&self, node_id: usize) -> Option<Problem> {
        let node = &self.graph.nodes[node_id];
        if node.typ != "kindUnion" {
            return None;
        }
        if node.alts.len() < 2 {
            return Some(self.problem(
                "INVALID_CONSTRAINT",
                self.render_with(node.path, &[]),
                &node.value,
                "a kindUnion declares at least two alternatives".to_string(),
            ));
        }
        for alt in KIND_ALTERNATIVES {
            if let Some(&child) = node.alts.get(alt) {
                let resolved = match resolve_node(self.graph, Some(child)) {
                    Some(r) => r,
                    None => continue,
                };
                if !alternative_fits(alt, &self.graph.nodes[resolved].typ) {
                    let c = &self.graph.nodes[child];
                    return Some(self.problem(
                        "INVALID_CONSTRAINT",
                        self.render_with(c.path, &[]),
                        &c.value,
                        format!("the {} alternative has the wrong kind of node", alt),
                    ));
                }
            }
        }
        None
    }

    fn check_ref(&self, node_id: usize) -> Option<Problem> {
        let node = &self.graph.nodes[node_id];
        if node.typ != "ref" {
            return None;
        }
        let name = node.def_name.clone().unwrap_or_default();
        if !self.graph.defs.contains_key(&name) {
            let type_val = node.value.get_member("type").unwrap_or_else(Value::null);
            return Some(self.problem(
                "UNKNOWN_DEFINITION",
                self.render_with(node.path, &[Segment::Key("type".to_string())]),
                &type_val,
                format!("no definition named '{}'", name),
            ));
        }
        None
    }

    fn check_root(&self, node_id: usize) -> Option<Problem> {
        if node_id != self.graph.root {
            return None;
        }
        if let Some(resolved) = resolve_node(self.graph, Some(node_id)) {
            let typ = &self.graph.nodes[resolved].typ;
            if typ != "map" && typ != "taggedUnion" {
                let node = &self.graph.nodes[node_id];
                return Some(self.problem(
                    "INVALID_ROOT",
                    self.render_with(node.path, &[]),
                    &node.value,
                    "root must resolve to a map or taggedUnion node".to_string(),
                ));
            }
        }
        None
    }

    fn check_default(&self, node_id: usize) -> Option<Problem> {
        let node = &self.graph.nodes[node_id];
        if !node.member || node.default.is_none() {
            return None;
        }
        let member = resolve_node(self.graph, Some(node_id))?;
        if has_unusable_reference(self.graph, member) {
            return None;
        }
        let default = node.default.clone().unwrap();
        let mut segments = self.graph.paths.segments_of(node.path);
        segments.push(Segment::Key("default".to_string()));
        let problems = validate_with_graph(self.graph, node_id, &default, &segments, true);
        if !problems.is_empty() {
            return Some(self.problem(
                "INVALID_DEFAULT",
                render_segments(&segments),
                &default,
                "default does not satisfy its node".to_string(),
            ));
        }
        None
    }

    fn check_rules(&self, node_id: usize) -> Option<Problem> {
        let node = &self.graph.nodes[node_id];
        if node.typ != "map" {
            return None;
        }
        if let Some(rules) = &node.rules {
            for (index, rule) in rules.iter().enumerate() {
                if let Some(reason) = self.rule_fault(rule, node_id) {
                    return Some(self.problem(
                        "INVALID_RULE",
                        self.render_with(
                            node.path,
                            &[Segment::Key("rules".to_string()), Segment::Index(index)],
                        ),
                        rule,
                        reason,
                    ));
                }
            }
        }
        None
    }

    fn rule_fault(&self, rule: &Value, node_id: usize) -> Option<String> {
        let node = &self.graph.nodes[node_id];
        let name = lookup(rule, "rule")
            .and_then(|v| v.as_str().ok().map(|s| s.to_string()))
            .unwrap_or_default();
        if name == "memberOf" {
            let key_name = lookup(rule, "key")
                .and_then(|v| v.as_str().ok().map(|s| s.to_string()))
                .unwrap_or_default();
            let array_name = lookup(rule, "array")
                .and_then(|v| v.as_str().ok().map(|s| s.to_string()))
                .unwrap_or_default();
            let key_decl = node.keys.get(&key_name).copied();
            let array_decl = node.keys.get(&array_name).copied();
            if key_decl.is_none() || array_decl.is_none() {
                return Some("memberOf names a key that is not a declared member".to_string());
            }
            if key_name == array_name {
                return Some("memberOf repeats a member".to_string());
            }
            let key_node = resolve_node(self.graph, key_decl);
            let array_node = resolve_node(self.graph, array_decl);
            if key_node.is_none() || array_node.is_none() {
                return None;
            }
            let key_node = key_node.unwrap();
            let array_node = array_node.unwrap();
            if !is_scalar(&self.graph.nodes[key_node].typ) {
                return Some("memberOf key must be a scalar member".to_string());
            }
            if self.graph.nodes[array_node].typ != "array" {
                return Some("memberOf array must be an array member".to_string());
            }
            let item_node = resolve_node(self.graph, self.graph.nodes[array_node].items);
            item_node?;
            if self.graph.nodes[item_node.unwrap()].typ != self.graph.nodes[key_node].typ {
                return Some(
                    "memberOf array items must have the type of the key member".to_string(),
                );
            }
            return None;
        }
        let names: Vec<String> = lookup(rule, "keys")
            .map(|v| {
                v.items()
                    .iter()
                    .filter_map(|x| x.as_str().ok().map(|s| s.to_string()))
                    .collect()
            })
            .unwrap_or_default();
        let mut operands = names.clone();
        if name == "requires" {
            let key_name = lookup(rule, "key")
                .and_then(|v| v.as_str().ok().map(|s| s.to_string()))
                .unwrap_or_default();
            operands.insert(0, key_name);
        }
        for operand in &operands {
            if !node.keys.contains_key(operand) {
                return Some(format!(
                    "{} names a key that is not a declared member",
                    name
                ));
            }
        }
        let mut seen = HashSet::new();
        for n in &names {
            if !seen.insert(n.clone()) {
                return Some(format!("{} repeats a member", name));
            }
        }
        if (name == "exactlyOne" || name == "atMostOne" || name == "allOrNone") && names.len() < 2 {
            return Some(format!("{} needs at least two members", name));
        }
        for member_name in &names {
            if !self.graph.nodes[node.keys[member_name]].optional {
                return Some(format!("{} names a member that is not optional", name));
            }
        }
        None
    }

    fn reachable(&self) -> HashSet<String> {
        let mut reached = HashSet::new();
        let mut seen_nodes = HashSet::new();
        let mut stack = vec![self.graph.root];
        while let Some(node) = stack.pop() {
            if !seen_nodes.insert(node) {
                continue;
            }
            stack.extend(walk_children(self.graph, node));
            if self.graph.nodes[node].typ == "ref" {
                if let Some(name) = &self.graph.nodes[node].def_name {
                    if self.graph.defs.contains_key(name) && !reached.contains(name) {
                        reached.insert(name.clone());
                        stack.push(self.graph.defs[name]);
                    }
                }
            }
        }
        reached
    }

    fn unused_pass(&self, problems: &mut Vec<Problem>) {
        let reached = self.reachable();
        for name in &self.graph.def_names {
            if !reached.contains(name) {
                let id = self.graph.defs[name];
                let node = &self.graph.nodes[id];
                problems.push(self.problem(
                    "UNUSED_DEFINITION",
                    self.render_with(node.path, &[]),
                    &node.value,
                    format!("definition '{}' is not reachable from root", name),
                ));
            }
        }
    }

    fn circular_pass(&self, problems: &mut Vec<Problem>) {
        let names = &self.graph.def_names;
        let order: HashMap<&str, usize> = names
            .iter()
            .enumerate()
            .map(|(i, n)| (n.as_str(), i))
            .collect();
        let mut edges: HashMap<&str, Vec<&str>> = HashMap::new();
        for name in names {
            let mut targets: Vec<&str> = Vec::new();
            let mut stack = vec![self.graph.defs[name]];
            while let Some(node) = stack.pop() {
                let n = &self.graph.nodes[node];
                match n.typ.as_str() {
                    "ref" => {
                        if let Some(def) = &n.def_name {
                            if self.graph.defs.contains_key(def) {
                                // Find the canonical name string in names
                                if let Some(canon) = names.iter().find(|x| *x == def) {
                                    targets.push(canon.as_str());
                                }
                            }
                        }
                    }
                    "taggedUnion" => {
                        for k in &n.case_order {
                            stack.push(n.cases[k]);
                        }
                    }
                    "kindUnion" => {
                        for alt in KIND_ALTERNATIVES {
                            if let Some(&c) = n.alts.get(alt) {
                                stack.push(c);
                            }
                        }
                    }
                    _ => {}
                }
            }
            edges.insert(name.as_str(), targets);
        }
        let name_refs: Vec<&str> = names.iter().map(|s| s.as_str()).collect();
        let mut cycles: Vec<Vec<&str>> = Vec::new();
        for component in strongly_connected(&name_refs, &edges) {
            let is_cycle = component.len() > 1
                || edges
                    .get(component[0])
                    .map(|ts| ts.contains(&component[0]))
                    .unwrap_or(false);
            if is_cycle {
                let mut sorted = component;
                sorted.sort_by_key(|n| order[n]);
                cycles.push(sorted);
            }
        }
        cycles.sort_by_key(|c| order[c[0]]);
        for component in cycles {
            let members: HashSet<&str> = component.iter().copied().collect();
            let first = self.graph.defs[component[0]];
            let ref_node = self.first_ref_in_document_order(first, &members);
            let n = &self.graph.nodes[ref_node];
            let type_val = n.value.get_member("type").unwrap_or_else(Value::null);
            problems.push(self.problem(
                "CIRCULAR_DEFINITION",
                self.render_with(n.path, &[Segment::Key("type".to_string())]),
                &type_val,
                format!(
                    "definitions refer to each other without consuming data: {}",
                    component.join(", ")
                ),
            ));
        }
    }

    fn first_ref_in_document_order(&self, start: usize, members: &HashSet<&str>) -> usize {
        let mut stack = vec![start];
        while let Some(node) = stack.pop() {
            let n = &self.graph.nodes[node];
            if n.typ == "ref" {
                if let Some(name) = &n.def_name {
                    if members.contains(name.as_str()) {
                        return node;
                    }
                }
            }
            for child in document_children(self.graph, node).into_iter().rev() {
                stack.push(child);
            }
        }
        start
    }
}

fn strongly_connected<'a>(
    names: &[&'a str],
    edges: &HashMap<&'a str, Vec<&'a str>>,
) -> Vec<Vec<&'a str>> {
    let mut index_of: HashMap<&str, usize> = HashMap::new();
    let mut low: HashMap<&str, usize> = HashMap::new();
    let mut on_stack: HashSet<&str> = HashSet::new();
    let mut stack: Vec<&str> = Vec::new();
    let mut counter = 0usize;
    let mut result: Vec<Vec<&str>> = Vec::new();
    for &root in names {
        if index_of.contains_key(root) {
            continue;
        }
        let mut work: Vec<(&str, usize)> = vec![(root, 0)];
        index_of.insert(root, counter);
        low.insert(root, counter);
        counter += 1;
        stack.push(root);
        on_stack.insert(root);
        while !work.is_empty() {
            let top_node = work.last().unwrap().0;
            let top_idx = work.last().unwrap().1;
            let targets = edges.get(top_node).map(|v| v.as_slice()).unwrap_or(&[]);
            let mut advanced = false;
            for (i, &target) in targets.iter().enumerate().skip(top_idx) {
                work.last_mut().unwrap().1 = i + 1;
                if !index_of.contains_key(target) {
                    index_of.insert(target, counter);
                    low.insert(target, counter);
                    counter += 1;
                    stack.push(target);
                    on_stack.insert(target);
                    work.push((target, 0));
                    advanced = true;
                    break;
                }
                if on_stack.contains(target) {
                    let target_index = index_of[target];
                    if target_index < low[top_node] {
                        low.insert(top_node, target_index);
                    }
                }
            }
            if advanced {
                continue;
            }
            let node = work.pop().unwrap().0;
            if let Some(&parent) = work.last().map(|(n, _)| n) {
                let nl = low[node];
                if nl < low[parent] {
                    low.insert(parent, nl);
                }
            }
            if low[node] == index_of[node] {
                let mut component = Vec::new();
                loop {
                    let item = stack.pop().unwrap();
                    on_stack.remove(item);
                    component.push(item);
                    if item == node {
                        break;
                    }
                }
                result.push(component);
            }
        }
    }
    result
}

// ------------------------------------------------------------------------------------------------
// Public schema API

/// A loaded schema: immutable after loading and safe to share between threads.
pub struct Schema {
    graph: SchemaGraph,
}

impl Schema {
    /// Loads a schema document from raw bytes.
    pub fn load(data: &[u8]) -> Result<Schema, crate::errors::RiffleError> {
        let doc = crate::parser::parse_one(data)?;
        Schema::load_document(&doc)
    }

    /// Loads a schema document from text.
    pub fn load_str(text: &str) -> Result<Schema, crate::errors::RiffleError> {
        Schema::load(text.as_bytes())
    }

    /// Loads an already parsed schema document in the three phases of §11.
    pub fn load_document(doc: &Value) -> Result<Schema, crate::errors::RiffleError> {
        if doc.kind() != Kind::Map {
            return Err(crate::errors::RiffleError::Schema(SchemaError {
                problems: vec![Problem {
                    category: "INVALID_DOCUMENT".to_string(),
                    path: "/".to_string(),
                    line: doc.line(),
                    column: doc.column(),
                    reason: "a schema document is a map".to_string(),
                }],
            }));
        }
        let root_segments = doc.source_path().unwrap_or_default();
        let version = match doc.get_member("riffleSchema") {
            None => {
                let mut segs = root_segments.clone();
                segs.push(Segment::Key("riffleSchema".to_string()));
                return Err(crate::errors::RiffleError::Schema(SchemaError {
                    problems: vec![Problem {
                        category: "MISSING".to_string(),
                        path: render_segments(&segs),
                        line: doc.line(),
                        column: doc.column(),
                        reason: "the schema has no riffleSchema key".to_string(),
                    }],
                }));
            }
            Some(v) => v,
        };
        let version_text = version.as_str().ok();
        if version_text != Some("0.1.0") {
            let mut segs = root_segments.clone();
            segs.push(Segment::Key("riffleSchema".to_string()));
            return Err(crate::errors::RiffleError::Schema(SchemaError {
                problems: vec![Problem {
                    category: "UNSUPPORTED_VERSION".to_string(),
                    path: render_segments(&segs),
                    line: version.line(),
                    column: version.column(),
                    reason: "riffleSchema must be the string 0.1.0".to_string(),
                }],
            }));
        }
        let meta = meta_schema();
        let problems = meta.validate(doc);
        if !problems.is_empty() {
            return Err(crate::errors::RiffleError::Schema(SchemaError { problems }));
        }
        let graph = build_graph(doc)?;
        let loader = Loader { graph: &graph };
        let problems = loader.run(doc);
        if !problems.is_empty() {
            return Err(crate::errors::RiffleError::Schema(SchemaError { problems }));
        }
        Ok(Schema { graph })
    }

    /// Reports every problem of document in the order of §12.
    pub fn validate(&self, document: &Value) -> Vec<Problem> {
        let initial = document.source_path().unwrap_or_default();
        validate_with_graph(&self.graph, self.graph.root, document, &initial, false)
    }

    /// Validates and returns a new tree with every absent defaulted member inserted (§13).
    pub fn apply_defaults(&self, document: &Value) -> Result<Value, crate::errors::RiffleError> {
        self.apply_defaults_with_limit(document, None)
    }

    /// Applies defaults and enforces the nesting limit on the filled result: `None` means the
    /// portable limit of 256, and `Some(n)` with `n > 256` is a configuration error.
    pub fn apply_defaults_with_limit(
        &self,
        document: &Value,
        max_depth: Option<usize>,
    ) -> Result<Value, crate::errors::RiffleError> {
        let max_depth = crate::value::resolve_max_depth(max_depth)
            .map_err(crate::errors::RiffleError::Configuration)?;
        let problems = self.validate(document);
        if !problems.is_empty() {
            return Err(crate::errors::RiffleError::Validation(ValidationError {
                problems,
            }));
        }
        let filler = Filler {
            graph: &self.graph,
            out: Doc::default(),
            path_map: HashMap::new(),
        };
        let result = filler.fill(document, self.graph.root);
        if tree_depth(&result) > max_depth {
            return Err(crate::errors::RiffleError::Write(WriteError {
                category: "RESOURCE_LIMIT_EXCEEDED".to_string(),
                reason: format!("filled result exceeds the nesting limit of {}", max_depth),
            }));
        }
        Ok(result)
    }
}

/// Parses a data document and validates it; raises on problems and never inserts defaults.
pub fn parse_with_schema(
    data: &[u8],
    schema: &Schema,
) -> Result<Value, crate::errors::RiffleError> {
    let doc = crate::parser::parse_one(data)?;
    let problems = schema.validate(&doc);
    if !problems.is_empty() {
        return Err(crate::errors::RiffleError::Validation(ValidationError {
            problems,
        }));
    }
    Ok(doc)
}

/// Validates each document against its corresponding positional schema.
pub fn validate_documents(
    documents: &[Value],
    schemas: &[&Schema],
) -> Result<Vec<DocumentProblem>, RiffleError> {
    if documents.is_empty() {
        return Err(RiffleError::Configuration(
            "a stream has at least one document".to_string(),
        ));
    }
    if documents.len() != schemas.len() {
        return Err(RiffleError::Configuration(format!(
            "the schema sequence has {} entries for {} documents",
            schemas.len(),
            documents.len()
        )));
    }
    let mut out = Vec::new();
    for (index, (document, schema)) in documents.iter().zip(schemas.iter()).enumerate() {
        for problem in schema.validate(document) {
            out.push(DocumentProblem {
                document: index,
                problem,
            });
        }
    }
    Ok(out)
}

/// Validates every document against one schema.
pub fn validate_documents_with_schema(
    documents: &[Value],
    schema: &Schema,
) -> Result<Vec<DocumentProblem>, RiffleError> {
    if documents.is_empty() {
        return Err(RiffleError::Configuration(
            "a stream has at least one document".to_string(),
        ));
    }
    let schemas: Vec<&Schema> = documents.iter().map(|_| schema).collect();
    validate_documents(documents, &schemas)
}

/// Validates every document against its positional schema and applies defaults atomically.
pub fn apply_defaults_documents(
    documents: &[Value],
    schemas: &[&Schema],
    max_depth: Option<usize>,
) -> Result<Vec<Value>, RiffleError> {
    crate::value::resolve_max_depth(max_depth).map_err(RiffleError::Configuration)?;
    let problems = validate_documents(documents, schemas)?;
    if !problems.is_empty() {
        return Err(RiffleError::StreamValidation(StreamValidationError {
            problems,
        }));
    }
    let mut out = Vec::with_capacity(documents.len());
    for (document, schema) in documents.iter().zip(schemas.iter()) {
        out.push(schema.apply_defaults_with_limit(document, max_depth)?);
    }
    Ok(out)
}

/// Validates every document against one schema and applies defaults atomically.
pub fn apply_defaults_documents_with_schema(
    documents: &[Value],
    schema: &Schema,
    max_depth: Option<usize>,
) -> Result<Vec<Value>, RiffleError> {
    crate::value::resolve_max_depth(max_depth).map_err(RiffleError::Configuration)?;
    if documents.is_empty() {
        return Err(RiffleError::Configuration(
            "a stream has at least one document".to_string(),
        ));
    }
    let schemas: Vec<&Schema> = documents.iter().map(|_| schema).collect();
    apply_defaults_documents(documents, &schemas, max_depth)
}

/// Validates every document using a selector that returns its schema.
pub fn validate_documents_with<'a, F>(
    documents: &[Value],
    mut selector: F,
) -> Result<Vec<DocumentProblem>, RiffleError>
where
    F: FnMut(usize, &Value) -> Option<&'a Schema>,
{
    if documents.is_empty() {
        return Err(RiffleError::Configuration(
            "a stream has at least one document".to_string(),
        ));
    }
    let mut problems = Vec::new();
    for (index, document) in documents.iter().enumerate() {
        let schema = selector(index, document).ok_or_else(|| {
            RiffleError::Configuration(format!("document {} has no schema", index))
        })?;
        for problem in schema.validate(document) {
            problems.push(DocumentProblem {
                document: index,
                problem,
            });
        }
    }
    Ok(problems)
}

/// Validates every document using a selector and applies defaults atomically.
pub fn apply_defaults_documents_with<'a, F>(
    documents: &[Value],
    mut selector: F,
    max_depth: Option<usize>,
) -> Result<Vec<Value>, RiffleError>
where
    F: FnMut(usize, &Value) -> Option<&'a Schema>,
{
    crate::value::resolve_max_depth(max_depth).map_err(RiffleError::Configuration)?;
    if documents.is_empty() {
        return Err(RiffleError::Configuration(
            "a stream has at least one document".to_string(),
        ));
    }
    let mut schemas: Vec<&Schema> = Vec::with_capacity(documents.len());
    for (index, document) in documents.iter().enumerate() {
        let schema = selector(index, document).ok_or_else(|| {
            RiffleError::Configuration(format!("document {} has no schema", index))
        })?;
        schemas.push(schema);
    }
    apply_defaults_documents(documents, &schemas, max_depth)
}

/// Returns the embedded normative §15 meta-schema text.
pub fn meta_schema_text() -> &'static str {
    META_SCHEMA_TEXT
}

impl std::fmt::Debug for Schema {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let mut d = f.debug_struct("Schema");
        d.field("nodes", &self.graph.nodes.len());
        d.field("root", &self.graph.root);
        d.finish()
    }
}
