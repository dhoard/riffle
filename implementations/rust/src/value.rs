use crate::errors::WriteError;
use crate::path::{render_segments, Segment};
use std::collections::HashMap;
use std::fmt;
use std::sync::Arc;

/// The kind of a Riffle value.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    String,
    Null,
    Map,
    Array,
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::String => "string",
            Kind::Null => "null",
            Kind::Map => "map",
            Kind::Array => "array",
        }
    }
}

impl fmt::Display for Kind {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}

pub(crate) type NodeId = usize;

#[derive(Clone)]
pub(crate) struct Node {
    pub kind: NodeKind,
    pub line: usize,
    pub column: usize,
    pub path: Option<usize>,
}

#[derive(Clone)]
pub(crate) enum NodeKind {
    Str(String),
    Null,
    Map(Vec<(String, NodeId)>),
    Array(Vec<NodeId>),
}

#[derive(Clone)]
pub(crate) struct PathCell {
    pub parent: Option<usize>,
    pub seg: Segment,
}

#[derive(Default)]
pub(crate) struct Doc {
    pub nodes: Vec<Node>,
    pub paths: Vec<PathCell>,
}

impl Doc {
    pub fn push_node(
        &mut self,
        kind: NodeKind,
        line: usize,
        column: usize,
        path: Option<usize>,
    ) -> NodeId {
        self.nodes.push(Node {
            kind,
            line,
            column,
            path,
        });
        self.nodes.len() - 1
    }

    pub fn add_path(&mut self, parent: Option<usize>, seg: Segment) -> usize {
        self.paths.push(PathCell { parent, seg });
        self.paths.len() - 1
    }

    pub fn render_path(&self, path: Option<usize>) -> String {
        let mut segs = Vec::new();
        let mut cur = path;
        while let Some(id) = cur {
            let cell = &self.paths[id];
            segs.push(cell.seg.clone());
            cur = cell.parent;
        }
        segs.reverse();
        render_segments(&segs)
    }

    /// Copies a subtree from `src` into this document, dropping source metadata.
    pub fn copy_subtree(&mut self, src: &Doc, src_id: NodeId) -> NodeId {
        let dst_root = self.push_node(NodeKind::Null, 0, 0, None);
        let mut stack = vec![(src_id, dst_root)];
        while let Some((s, d)) = stack.pop() {
            match src.nodes[s].kind.clone() {
                NodeKind::Str(t) => self.nodes[d].kind = NodeKind::Str(t),
                NodeKind::Null => {}
                NodeKind::Array(ids) => {
                    let mut new_ids = Vec::with_capacity(ids.len());
                    for c in ids {
                        let nd = self.push_node(NodeKind::Null, 0, 0, None);
                        new_ids.push(nd);
                        stack.push((c, nd));
                    }
                    self.nodes[d].kind = NodeKind::Array(new_ids);
                }
                NodeKind::Map(entries) => {
                    let mut new_entries = Vec::with_capacity(entries.len());
                    for (k, c) in entries {
                        let nd = self.push_node(NodeKind::Null, 0, 0, None);
                        new_entries.push((k, nd));
                        stack.push((c, nd));
                    }
                    self.nodes[d].kind = NodeKind::Map(new_entries);
                }
            }
        }
        dst_root
    }
}

/// A lightweight handle to an immutable Riffle value.
#[derive(Clone)]
pub struct Value {
    pub(crate) doc: Arc<Doc>,
    pub(crate) id: NodeId,
}

impl Value {
    pub(crate) fn node(&self) -> &Node {
        &self.doc.nodes[self.id]
    }

    pub(crate) fn kind_ref(&self) -> &NodeKind {
        &self.doc.nodes[self.id].kind
    }

    pub fn kind(&self) -> Kind {
        match self.node().kind {
            NodeKind::Str(_) => Kind::String,
            NodeKind::Null => Kind::Null,
            NodeKind::Map(_) => Kind::Map,
            NodeKind::Array(_) => Kind::Array,
        }
    }

    /// Builds a string value.
    pub fn string(text: impl Into<String>) -> Value {
        let mut doc = Doc::default();
        let id = doc.push_node(NodeKind::Str(text.into()), 0, 0, None);
        Value {
            doc: Arc::new(doc),
            id,
        }
    }

    /// Builds an explicit null value.
    pub fn null() -> Value {
        let mut doc = Doc::default();
        let id = doc.push_node(NodeKind::Null, 0, 0, None);
        Value {
            doc: Arc::new(doc),
            id,
        }
    }

    /// Builds an array, copying the items into an independent document.
    pub fn array(items: Vec<Value>) -> Value {
        let mut doc = Doc::default();
        let mut ids = Vec::with_capacity(items.len());
        let root = doc.push_node(NodeKind::Array(Vec::new()), 0, 0, None);
        for item in &items {
            let cid = doc.copy_subtree(&item.doc, item.id);
            ids.push(cid);
        }
        doc.nodes[root].kind = NodeKind::Array(ids);
        Value {
            doc: Arc::new(doc),
            id: root,
        }
    }

    /// Builds a map, refusing duplicate keys.
    pub fn map(entries: Vec<(&str, Value)>) -> Result<Value, WriteError> {
        let mut doc = Doc::default();
        let root = doc.push_node(NodeKind::Map(Vec::new()), 0, 0, None);
        let mut out = Vec::with_capacity(entries.len());
        let mut seen = std::collections::HashSet::new();
        for (key, value) in &entries {
            if !seen.insert((*key).to_string()) {
                return Err(WriteError {
                    category: "INVALID_TREE".to_string(),
                    reason: "a map cannot hold the same key twice".to_string(),
                });
            }
            let cid = doc.copy_subtree(&value.doc, value.id);
            out.push(((*key).to_string(), cid));
        }
        doc.nodes[root].kind = NodeKind::Map(out);
        Ok(Value {
            doc: Arc::new(doc),
            id: root,
        })
    }

    pub fn line(&self) -> usize {
        self.node().line
    }

    pub fn column(&self) -> usize {
        self.node().column
    }

    /// The original absolute source path segments, when parsed from a document.
    pub fn source_path(&self) -> Option<Vec<Segment>> {
        let mut segs = Vec::new();
        let mut cur = self.node().path;
        while let Some(id) = cur {
            let cell = &self.doc.paths[id];
            segs.push(cell.seg.clone());
            cur = cell.parent;
        }
        segs.reverse();
        if segs.is_empty() && self.node().path.is_none() {
            None
        } else {
            Some(segs)
        }
    }

    pub fn len(&self) -> usize {
        match self.kind_ref() {
            NodeKind::Map(e) => e.len(),
            NodeKind::Array(i) => i.len(),
            _ => 0,
        }
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Ordered entries of a map.
    pub fn entries(&self) -> Vec<(String, Value)> {
        match self.kind_ref() {
            NodeKind::Map(entries) => entries
                .iter()
                .map(|(k, id)| {
                    (
                        k.clone(),
                        Value {
                            doc: self.doc.clone(),
                            id: *id,
                        },
                    )
                })
                .collect(),
            _ => Vec::new(),
        }
    }

    /// Elements of an array.
    pub fn items(&self) -> Vec<Value> {
        match self.kind_ref() {
            NodeKind::Array(ids) => ids
                .iter()
                .map(|id| Value {
                    doc: self.doc.clone(),
                    id: *id,
                })
                .collect(),
            _ => Vec::new(),
        }
    }

    /// Looks up a map member; a present explicit null is returned as `Some`.
    pub fn get_member(&self, key: &str) -> Option<Value> {
        match self.kind_ref() {
            NodeKind::Map(entries) => entries.iter().find(|(k, _)| k == key).map(|(_, id)| Value {
                doc: self.doc.clone(),
                id: *id,
            }),
            _ => None,
        }
    }

    /// Looks up an array element.
    pub fn get_index(&self, index: usize) -> Option<Value> {
        match self.kind_ref() {
            NodeKind::Array(ids) => ids.get(index).map(|id| Value {
                doc: self.doc.clone(),
                id: *id,
            }),
            _ => None,
        }
    }
}

pub(crate) fn is_valid_key(text: &str) -> bool {
    if text.is_empty() {
        return false;
    }
    let bytes = text.as_bytes();
    let first = bytes[0];
    if !(first.is_ascii_alphanumeric() || first == b'_') {
        return false;
    }
    bytes
        .iter()
        .all(|&b| b.is_ascii_alphanumeric() || b == b'_' || b == b'.' || b == b'-')
}

pub(crate) struct Interner {
    table: HashMap<String, usize>,
}

impl Interner {
    pub fn new() -> Self {
        Interner {
            table: HashMap::new(),
        }
    }

    fn intern(&mut self, key: String) -> usize {
        if let Some(&id) = self.table.get(&key) {
            return id;
        }
        let id = self.table.len();
        self.table.insert(key, id);
        id
    }

    pub fn ident(&mut self, root: &Value) -> usize {
        let doc = &root.doc;
        let mut results: HashMap<NodeId, usize> = HashMap::new();
        let mut stack: Vec<(NodeId, bool)> = vec![(root.id, false)];
        while let Some((id, expanded)) = stack.pop() {
            match &doc.nodes[id].kind {
                NodeKind::Str(s) => {
                    let k = format!("s\0{}", s);
                    let v = self.intern(k);
                    results.insert(id, v);
                }
                NodeKind::Null => {
                    let v = self.intern("n".to_string());
                    results.insert(id, v);
                }
                NodeKind::Array(ids) => {
                    if !expanded {
                        stack.push((id, true));
                        for &c in ids.iter().rev() {
                            if !results.contains_key(&c) {
                                stack.push((c, false));
                            }
                        }
                    } else {
                        let mut b = String::from("a");
                        for (i, &c) in ids.iter().enumerate() {
                            if i > 0 {
                                b.push(',');
                            }
                            b.push_str(&results[&c].to_string());
                        }
                        let v = self.intern(b);
                        results.insert(id, v);
                    }
                }
                NodeKind::Map(entries) => {
                    if !expanded {
                        stack.push((id, true));
                        for (_, c) in entries.iter().rev() {
                            if !results.contains_key(c) {
                                stack.push((*c, false));
                            }
                        }
                    } else {
                        let mut items: Vec<(&str, usize)> = entries
                            .iter()
                            .map(|(k, c)| (k.as_str(), results[c]))
                            .collect();
                        items.sort_by(|a, b| a.0.cmp(b.0));
                        let mut b = String::from("m");
                        for (k, cid) in items {
                            b.push_str(&format!("{}:{}={};", k.len(), k, cid));
                        }
                        let v = self.intern(b);
                        results.insert(id, v);
                    }
                }
            }
        }
        results[&root.id]
    }
}

/// Semantic equality (§3.2): ignores metadata and map insertion order.
pub fn semantic_equal(a: &Value, b: &Value) -> bool {
    if Arc::ptr_eq(&a.doc, &b.doc) && a.id == b.id {
        return true;
    }
    let mut interner = Interner::new();
    interner.ident(a) == interner.ident(b)
}

/// Nesting depth counted as §12 does: every explicit collection below the root counts; root is 0.
/// The portable nesting limit of LANGUAGE_SPEC §12.
pub const MAX_DEPTH: usize = 256;

/// Returns the nesting limit in effect: `None` means [`MAX_DEPTH`]; a host may only lower it.
pub(crate) fn resolve_max_depth(max_depth: Option<usize>) -> Result<usize, String> {
    match max_depth {
        None => Ok(MAX_DEPTH),
        Some(limit) if limit <= MAX_DEPTH => Ok(limit),
        Some(_) => Err(format!("max_depth must be from 0 to {}", MAX_DEPTH)),
    }
}

pub fn tree_depth(value: &Value) -> usize {
    let mut best = 0;
    let mut stack = vec![(value.id, 0usize, true)];
    while let Some((id, depth, is_root)) = stack.pop() {
        let children: Vec<NodeId> = match &value.doc.nodes[id].kind {
            NodeKind::Map(e) => e.iter().map(|(_, c)| *c).collect(),
            NodeKind::Array(ids) => ids.clone(),
            _ => continue,
        };
        let mut d = depth;
        if !is_root {
            d += 1;
            if d > best {
                best = d;
            }
        }
        for c in children {
            stack.push((c, d, false));
        }
    }
    best
}

/// Copies a value with no source metadata.
pub(crate) fn clone_without_location(value: &Value) -> Value {
    let mut doc = Doc::default();
    let id = doc.copy_subtree(&value.doc, value.id);
    Value {
        doc: Arc::new(doc),
        id,
    }
}

fn map_path_into(dst: &mut Doc, src: &Doc, old: usize, map: &mut HashMap<usize, usize>) -> usize {
    if let Some(&n) = map.get(&old) {
        return n;
    }
    let mut chain = Vec::new();
    let mut cur = Some(old);
    while let Some(id) = cur {
        if map.contains_key(&id) {
            break;
        }
        chain.push(id);
        cur = src.paths[id].parent;
    }
    while let Some(id) = chain.pop() {
        let cell = &src.paths[id];
        let parent = cell.parent.map(|p| map[&p]);
        let nid = dst.add_path(parent, cell.seg.clone());
        map.insert(id, nid);
    }
    map[&old]
}

impl Doc {
    /// Copies a subtree preserving metadata while sharing a source-to-destination path map.
    pub fn copy_subtree_with_metadata_using(
        &mut self,
        src: &Doc,
        src_id: NodeId,
        path_map: &mut HashMap<usize, usize>,
    ) -> NodeId {
        let root = self.push_node(NodeKind::Null, 0, 0, None);
        let mut stack = vec![(src_id, root)];
        while let Some((s, d)) = stack.pop() {
            let node = &src.nodes[s];
            let line = node.line;
            let column = node.column;
            let path = node.path.map(|p| map_path_into(self, src, p, path_map));
            self.nodes[d].line = line;
            self.nodes[d].column = column;
            self.nodes[d].path = path;
            match node.kind.clone() {
                NodeKind::Str(t) => self.nodes[d].kind = NodeKind::Str(t),
                NodeKind::Null => {}
                NodeKind::Array(ids) => {
                    let mut new_ids = Vec::with_capacity(ids.len());
                    for c in ids {
                        let nd = self.push_node(NodeKind::Null, 0, 0, None);
                        new_ids.push(nd);
                        stack.push((c, nd));
                    }
                    self.nodes[d].kind = NodeKind::Array(new_ids);
                }
                NodeKind::Map(entries) => {
                    let mut new_entries = Vec::with_capacity(entries.len());
                    for (k, c) in entries {
                        let nd = self.push_node(NodeKind::Null, 0, 0, None);
                        new_entries.push((k, nd));
                        stack.push((c, nd));
                    }
                    self.nodes[d].kind = NodeKind::Map(new_entries);
                }
            }
        }
        root
    }

    /// Copies metadata while sharing a source-to-destination path map.
    pub fn copy_node_metadata_using(
        &mut self,
        src: &Doc,
        src_id: NodeId,
        map: &mut HashMap<usize, usize>,
    ) -> (usize, usize, Option<usize>) {
        let node = &src.nodes[src_id];
        let line = node.line;
        let column = node.column;
        let path = node.path.map(|old| map_path_into(self, src, old, map));
        (line, column, path)
    }
}

impl fmt::Debug for Value {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let mut d = f.debug_struct("Value");
        d.field("kind", &self.kind());
        if let NodeKind::Str(text) = self.kind_ref() {
            d.field("text", text);
        }
        if self.node().line != 0 {
            d.field("line", &self.node().line);
        }
        d.finish()
    }
}
