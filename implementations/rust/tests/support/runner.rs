use super::*;
use riffle::{
    parse, parse_one, parse_with_options, semantic_equal, write_with_options, AccessError, Kind,
    Path, RiffleError, Schema, Segment, Value,
};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::Path as FsPath;

pub type CaseList = Vec<(String, String, HashMap<String, Json>)>;

pub fn load_language_cases(suite: &FsPath) -> Result<CaseList, String> {
    let manifest_path = suite.join("manifest.json");
    let data = std::fs::read_to_string(&manifest_path).map_err(|e| {
        format!(
            "missing language conformance manifest {}: {}",
            manifest_path.display(),
            e
        )
    })?;
    let parsed = parse_json(&data)?;
    let root = as_object(&parsed).map_err(|e| format!("language manifest: {}", e))?;
    check_fields(
        root,
        &["schemaVersion", "cases"],
        &["description", "defaultEncoding", "defaultLineEndings"],
        "language manifest",
    )?;
    if get_int(root, "schemaVersion", "language manifest")? != 1 {
        return Err("language manifest schemaVersion must be 1".to_string());
    }
    if let Some(v) = root.get("defaultEncoding") {
        if as_str(v)? != "UTF-8" {
            return Err("language manifest defaultEncoding must be UTF-8".to_string());
        }
    }
    if let Some(v) = root.get("defaultLineEndings") {
        if as_str(v)? != "LF" {
            return Err("language manifest defaultLineEndings must be LF".to_string());
        }
    }
    let raw_cases = get_array(root, "cases", "language manifest")?;
    if raw_cases.is_empty() {
        return Err("language manifest has zero cases".to_string());
    }
    let mut seen = HashSet::new();
    let mut cases = Vec::new();
    for (i, raw) in raw_cases.iter().enumerate() {
        let obj = as_object(raw).map_err(|e| format!("case {}: {}", i, e))?;
        let id = get_str(obj, "id", &format!("case {}", i))?.to_string();
        if !seen.insert(id.clone()) {
            return Err(format!("language manifest duplicates id {:?}", id));
        }
        let expectation = get_str(obj, "expectation", &id)?.to_string();
        let (required, optional): (&[&str], &[&str]) = match expectation.as_str() {
            "valid" => (
                &[
                    "id",
                    "expectation",
                    "input",
                    "expectedCanonical",
                    "semantics",
                ],
                &["accessors", "options", "encoding"],
            ),
            "invalid" => (
                &["id", "expectation", "input", "errorCategory", "errorLine"],
                &["options", "encoding"],
            ),
            "write" => (
                &["id", "expectation", "tree", "expectedCanonical"],
                &["options"],
            ),
            "write-invalid" => (&["id", "expectation", "tree"], &["options"]),
            "path-valid" => (&["id", "expectation", "path", "segments"], &[]),
            "path-invalid" => (&["id", "expectation", "path", "error"], &[]),
            "stream-valid" => (
                &[
                    "id",
                    "expectation",
                    "input",
                    "expectedCanonical",
                    "documents",
                ],
                &["options", "encoding"],
            ),
            "stream-invalid" => (
                &["id", "expectation", "input", "errorCategory", "errorLine"],
                &["options", "encoding"],
            ),
            "stream-write" => (
                &["id", "expectation", "trees", "expectedCanonical"],
                &["options"],
            ),
            "stream-write-invalid" => (&["id", "expectation", "trees"], &["options"]),
            other => return Err(format!("{}: unknown expectation {:?}", id, other)),
        };
        check_fields(obj, required, optional, &id)?;
        if let Some(enc) = obj.get("encoding") {
            let text = as_str(enc)?;
            if text != "UTF-8 with BOM" && text != "invalid UTF-8" {
                return Err(format!("{}: unknown encoding {}", id, text));
            }
        }
        cases.push((id, expectation, obj.clone()));
    }
    Ok(cases)
}

fn check_semantics(doc: &Value, raw: &Json, context: &str) -> Result<(), String> {
    let list = as_array(raw).map_err(|e| format!("{}: {}", context, e))?;
    for (i, item) in list.iter().enumerate() {
        let obj = as_object(item).map_err(|e| format!("{} semantics {}: {}", context, i, e))?;
        check_fields(obj, &["path", "kind"], &["value"], context)?;
        let path = get_str(obj, "path", context)?;
        let kind = get_str(obj, "kind", context)?;
        let result = doc.get(path);
        match kind {
            "string" => {
                let expected = get_str(obj, "value", context)?;
                match result {
                    Err(e) => return Err(format!("{}: reading {} failed: {}", context, path, e)),
                    Ok(v) => {
                        if v.kind() != Kind::String || v.as_str().unwrap_or("") != expected {
                            return Err(format!(
                                "{}: {} expected string {:?}",
                                context, path, expected
                            ));
                        }
                    }
                }
            }
            "null" => {
                if !matches!(result, Ok(ref v) if v.kind() == Kind::Null) {
                    return Err(format!("{}: {} expected explicit null", context, path));
                }
            }
            "map" => {
                if !matches!(result, Ok(ref v) if v.kind() == Kind::Map) {
                    return Err(format!("{}: {} expected map", context, path));
                }
            }
            "array" => {
                if !matches!(result, Ok(ref v) if v.kind() == Kind::Array) {
                    return Err(format!("{}: {} expected array", context, path));
                }
            }
            "missing" => match result {
                Ok(v) => {
                    return Err(format!(
                        "{}: {} expected missing, got {}",
                        context,
                        path,
                        v.kind()
                    ))
                }
                Err(e) => {
                    if e.category != "MISSING" {
                        return Err(format!(
                            "{}: {} expected MISSING, got {}",
                            context, path, e.category
                        ));
                    }
                }
            },
            other => return Err(format!("{}: unknown semantic kind {:?}", context, other)),
        }
        if obj.contains_key("value") && kind != "string" {
            return Err(format!(
                "{}: semantic assertion has unexpected value field",
                context
            ));
        }
    }
    Ok(())
}

fn check_accessors(doc: &Value, raw: &Json, context: &str) -> Result<(), String> {
    let list = as_array(raw).map_err(|e| format!("{}: {}", context, e))?;
    for (i, item) in list.iter().enumerate() {
        let obj = as_object(item).map_err(|e| format!("{} accessor {}: {}", context, i, e))?;
        check_fields(obj, &["path", "as"], &["value", "error"], context)?;
        let path = get_str(obj, "path", context)?;
        let as_kind = get_str(obj, "as", context)?;
        match as_kind {
            "string" | "integer32" | "integer64" | "decimal" | "boolean" | "map" | "array"
            | "null" => {}
            other => return Err(format!("{}: unknown accessor {:?}", context, other)),
        }
        let expected_err = obj.get("error");
        let expected_val = obj.get("value");
        if expected_err.is_some() && expected_val.is_some() {
            return Err(format!("{}: accessor has both error and value", context));
        }
        let value_result = doc.get(path);
        let read_result: Result<String, AccessError> = match value_result {
            Err(e) => Err(e),
            Ok(value) => match as_kind {
                "string" => value.as_str().map(|s| s.to_string()),
                "integer32" => value.as_i32().map(|n| n.to_string()),
                "integer64" => value.as_i64().map(|n| n.to_string()),
                "decimal" => value.as_decimal().map(|d| d.to_string()),
                "boolean" => value.as_bool().map(|b| {
                    if b {
                        "true".to_string()
                    } else {
                        "false".to_string()
                    }
                }),
                "map" => value.as_map().map(|_| String::new()),
                "array" => value.as_array().map(|_| String::new()),
                "null" => value.as_null().map(|_| String::new()),
                _ => unreachable!(),
            },
        };
        if let Some(expected) = expected_err {
            let want = as_str(expected)?;
            match read_result {
                Ok(_) => {
                    return Err(format!(
                        "{}: expected access error {}, read succeeded",
                        context, want
                    ))
                }
                Err(e) => {
                    if e.category != want {
                        return Err(format!(
                            "{}: expected access error {}, got {}",
                            context, want, e.category
                        ));
                    }
                }
            }
            continue;
        }
        let got = match read_result {
            Ok(v) => v,
            Err(e) => return Err(format!("{}: accessor failed: {}", context, e)),
        };
        if let Some(expected) = expected_val {
            let want = as_str(expected)?;
            if as_kind == "map" || as_kind == "array" || as_kind == "null" {
                return Err(format!(
                    "{}: accessor {} does not take a value",
                    context, as_kind
                ));
            }
            if got != want {
                return Err(format!("{}: expected {:?}, got {:?}", context, want, got));
            }
        }
    }
    Ok(())
}

pub fn run_language_case(
    suite: &FsPath,
    id: &str,
    expectation: &str,
    obj: &HashMap<String, Json>,
) -> Result<(), String> {
    let opts = parse_options(obj)?;
    match expectation {
        "valid" => {
            let input_rel = get_str(obj, "input", id)?;
            let input = read_fixture(suite, input_rel)?;
            let docs =
                parse_with_options(&input, opts).map_err(|e| format!("parse failed: {}", e))?;
            if docs.len() != 1 {
                return Err(format!("expected one document, got {}", docs.len()));
            }
            let doc = &docs[0];
            let expected_rel = get_str(obj, "expectedCanonical", id)?;
            let expected = read_fixture(suite, expected_rel)?;
            let actual =
                write_with_options(&docs, opts).map_err(|e| format!("write failed: {}", e))?;
            if actual != expected {
                return Err(format!(
                    "canonical bytes differ:\nexpected {:?}\ngot      {:?}",
                    String::from_utf8_lossy(&expected),
                    String::from_utf8_lossy(&actual)
                ));
            }
            let reparsed =
                parse_with_options(&actual, opts).map_err(|e| format!("reparse failed: {}", e))?;
            if reparsed.len() != 1 || !semantic_equal(doc, &reparsed[0]) {
                return Err("reparsed value is not semantically equal".to_string());
            }
            let rewritten = write_with_options(&reparsed, opts)
                .map_err(|e| format!("rewrite failed: {}", e))?;
            if rewritten != actual {
                return Err("write is not byte-idempotent".to_string());
            }
            if let Some(raw) = obj.get("semantics") {
                check_semantics(doc, raw, id)?;
            }
            if let Some(raw) = obj.get("accessors") {
                check_accessors(doc, raw, id)?;
            }
            Ok(())
        }
        "invalid" => {
            let input_rel = get_str(obj, "input", id)?;
            let input = read_fixture(suite, input_rel)?;
            let err = match parse_with_options(&input, opts) {
                Ok(_) => return Err("expected parse failure, document parsed".to_string()),
                Err(RiffleError::Parse(e)) => e,
                Err(other) => return Err(format!("expected a parse error, got {}", other)),
            };
            let expected_category = get_str(obj, "errorCategory", id)?;
            let expected_line = get_int(obj, "errorLine", id)?;
            if err.category != expected_category || err.line as i64 != expected_line {
                return Err(format!(
                    "expected {} at line {}, got {} at line {}",
                    expected_category, expected_line, err.category, err.line
                ));
            }
            Ok(())
        }
        "write" => {
            let tree_json = obj
                .get("tree")
                .ok_or_else(|| format!("{}: missing tree", id))?;
            let tree = build_tree(tree_json, id)?;
            let actual = write_with_options(std::slice::from_ref(&tree), opts)
                .map_err(|e| format!("write failed: {}", e))?;
            let expected_rel = get_str(obj, "expectedCanonical", id)?;
            let expected = read_fixture(suite, expected_rel)?;
            if actual != expected {
                return Err(format!(
                    "canonical bytes differ:\nexpected {:?}\ngot      {:?}",
                    String::from_utf8_lossy(&expected),
                    String::from_utf8_lossy(&actual)
                ));
            }
            let reparsed =
                parse(&actual).map_err(|e| format!("written output does not parse: {}", e))?;
            if reparsed.len() != 1 || !semantic_equal(&reparsed[0], &tree) {
                return Err("parsed written output does not equal the tree".to_string());
            }
            Ok(())
        }
        "write-invalid" => {
            let tree_json = obj
                .get("tree")
                .ok_or_else(|| format!("{}: missing tree", id))?;
            let tree = build_tree(tree_json, id)?;
            match write_with_options(&[tree], opts) {
                Ok(out) => Err(format!(
                    "expected refusal, wrote {:?}",
                    String::from_utf8_lossy(&out)
                )),
                Err(_) => Ok(()),
            }
        }
        "stream-valid" => {
            let input_rel = get_str(obj, "input", id)?;
            let input = read_fixture(suite, input_rel)?;
            let docs =
                parse_with_options(&input, opts).map_err(|e| format!("parse failed: {}", e))?;
            let expected_docs = get_array(obj, "documents", id)?;
            if docs.len() != expected_docs.len() {
                return Err(format!(
                    "expected {} documents, got {}",
                    expected_docs.len(),
                    docs.len()
                ));
            }
            let expected_rel = get_str(obj, "expectedCanonical", id)?;
            let expected = read_fixture(suite, expected_rel)?;
            let actual =
                write_with_options(&docs, opts).map_err(|e| format!("write failed: {}", e))?;
            if actual != expected {
                return Err(format!(
                    "canonical bytes differ:\nexpected {:?}\ngot      {:?}",
                    String::from_utf8_lossy(&expected),
                    String::from_utf8_lossy(&actual)
                ));
            }
            let reparsed =
                parse_with_options(&actual, opts).map_err(|e| format!("reparse failed: {}", e))?;
            if reparsed.len() != docs.len()
                || docs
                    .iter()
                    .zip(reparsed.iter())
                    .any(|(a, b)| !semantic_equal(a, b))
            {
                return Err("canonical output does not reparse to equal documents".to_string());
            }
            let rewritten = write_with_options(&reparsed, opts)
                .map_err(|e| format!("rewrite failed: {}", e))?;
            if rewritten != actual {
                return Err("write is not byte-idempotent".to_string());
            }
            for (i, raw) in expected_docs.iter().enumerate() {
                let expected_doc =
                    as_object(raw).map_err(|e| format!("documents[{}]: {}", i, e))?;
                check_fields(expected_doc, &[], &["semantics", "accessors"], id)?;
                if let Some(value) = expected_doc.get("semantics") {
                    check_semantics(&docs[i], value, id)?;
                }
                if let Some(value) = expected_doc.get("accessors") {
                    check_accessors(&docs[i], value, id)?;
                }
            }
            Ok(())
        }
        "stream-invalid" => {
            let input_rel = get_str(obj, "input", id)?;
            let input = read_fixture(suite, input_rel)?;
            let err = match parse_with_options(&input, opts) {
                Ok(_) => return Err("expected parse failure, stream parsed".to_string()),
                Err(RiffleError::Parse(e)) => e,
                Err(other) => return Err(format!("expected a parse error, got {}", other)),
            };
            let expected_category = get_str(obj, "errorCategory", id)?;
            let expected_line = get_int(obj, "errorLine", id)?;
            if err.category != expected_category || err.line as i64 != expected_line {
                return Err(format!(
                    "expected {} at line {}, got {} at line {}",
                    expected_category, expected_line, err.category, err.line
                ));
            }
            Ok(())
        }
        "stream-write" => {
            let raw_trees = get_array(obj, "trees", id)?;
            let mut trees = Vec::with_capacity(raw_trees.len());
            for raw in raw_trees {
                trees.push(build_tree(raw, id)?);
            }
            let actual =
                write_with_options(&trees, opts).map_err(|e| format!("write failed: {}", e))?;
            let expected_rel = get_str(obj, "expectedCanonical", id)?;
            let expected = read_fixture(suite, expected_rel)?;
            if actual != expected {
                return Err(format!(
                    "canonical bytes differ:\nexpected {:?}\ngot      {:?}",
                    String::from_utf8_lossy(&expected),
                    String::from_utf8_lossy(&actual)
                ));
            }
            let reparsed =
                parse(&actual).map_err(|e| format!("written output does not parse: {}", e))?;
            if reparsed.len() != trees.len()
                || trees
                    .iter()
                    .zip(reparsed.iter())
                    .any(|(a, b)| !semantic_equal(b, a))
            {
                return Err("parsed written stream does not equal the trees".to_string());
            }
            Ok(())
        }
        "stream-write-invalid" => {
            let raw_trees = get_array(obj, "trees", id)?;
            let mut trees = Vec::with_capacity(raw_trees.len());
            for raw in raw_trees {
                trees.push(build_tree(raw, id)?);
            }
            match write_with_options(&trees, opts) {
                Ok(out) => Err(format!(
                    "expected refusal, wrote {:?}",
                    String::from_utf8_lossy(&out)
                )),
                Err(_) => Ok(()),
            }
        }
        "path-valid" => {
            let path_text = get_str(obj, "path", id)?;
            let path = Path::parse(path_text).map_err(|e| format!("parse path failed: {}", e))?;
            let expected = get_array(obj, "segments", id)?;
            if path.segments().len() != expected.len() {
                return Err(format!(
                    "expected {} segments, got {}",
                    expected.len(),
                    path.segments().len()
                ));
            }
            for (i, raw_seg) in expected.iter().enumerate() {
                let seg_obj = as_object(raw_seg).map_err(|e| format!("segment {}: {}", i, e))?;
                if seg_obj.len() != 1 {
                    return Err(format!("segment {} has extra fields", i));
                }
                if let Some(key) = seg_obj.get("key") {
                    let key_str = as_str(key)?;
                    if path.segments()[i] != Segment::Key(key_str.to_string()) {
                        return Err(format!("segment {} expected key {:?}", i, key_str));
                    }
                } else if let Some(idx) = seg_obj.get("index") {
                    let idx_str = as_str(idx)?;
                    let n: usize = idx_str
                        .parse()
                        .map_err(|_| format!("segment {} index must be decimal", i))?;
                    if path.segments()[i] != Segment::Index(n) {
                        return Err(format!("segment {} expected index {}", i, idx_str));
                    }
                } else {
                    return Err(format!("segment {} has unknown fields", i));
                }
            }
            if path.render() != path_text {
                return Err(format!(
                    "path rendered as {:?}, expected {:?}",
                    path.render(),
                    path_text
                ));
            }
            Ok(())
        }
        "path-invalid" => {
            let path_text = get_str(obj, "path", id)?;
            let expected = get_str(obj, "error", id)?;
            match Path::parse(path_text) {
                Ok(_) => Err(format!("expected path error {}, path parsed", expected)),
                Err(e) => {
                    if e.category != expected {
                        Err(format!("expected {}, got {}", expected, e.category))
                    } else {
                        Ok(())
                    }
                }
            }
        }
        other => Err(format!("unhandled expectation {:?}", other)),
    }
}

pub fn load_schema_cases(suite: &FsPath) -> Result<CaseList, String> {
    let manifest_path = suite.join("manifest.json");
    let data = std::fs::read_to_string(&manifest_path).map_err(|e| {
        format!(
            "missing schema conformance manifest {}: {}",
            manifest_path.display(),
            e
        )
    })?;
    let parsed = parse_json(&data)?;
    let root = as_object(&parsed).map_err(|e| format!("schema manifest: {}", e))?;
    check_fields(root, &["schemaVersion", "cases"], &[], "schema manifest")?;
    if get_int(root, "schemaVersion", "schema manifest")? != 1 {
        return Err("schema manifest schemaVersion must be 1".to_string());
    }
    let raw_cases = get_array(root, "cases", "schema manifest")?;
    if raw_cases.is_empty() {
        return Err("schema manifest has zero cases".to_string());
    }
    let mut seen = HashSet::new();
    let mut cases = Vec::new();
    for (i, raw) in raw_cases.iter().enumerate() {
        let obj = as_object(raw).map_err(|e| format!("case {}: {}", i, e))?;
        let id = get_str(obj, "id", &format!("case {}", i))?.to_string();
        if !seen.insert(id.clone()) {
            return Err(format!("schema manifest duplicates id {:?}", id));
        }
        let expectation = get_str(obj, "expectation", &id)?.to_string();
        let (required, optional): (&[&str], &[&str]) = match expectation.as_str() {
            "schema-valid" => (&["id", "expectation", "schema"], &[]),
            "schema-invalid" => (&["id", "expectation", "schema", "problems"], &[]),
            "document" => (&["id", "expectation", "schema", "input", "problems"], &[]),
            "defaults" => (
                &["id", "expectation", "schema", "input"],
                &["expectedCanonical", "problems"],
            ),
            "pattern-valid" => (
                &["id", "expectation", "pattern", "matches", "nonMatches"],
                &[],
            ),
            "pattern-invalid" => (&["id", "expectation", "pattern"], &[]),
            "stream-document" => (
                &["id", "expectation", "input", "problems"],
                &["schema", "schemas"],
            ),
            "stream-defaults" => (
                &["id", "expectation", "input"],
                &["schema", "schemas", "expectedCanonical", "problems"],
            ),
            "stream-misconfigured" => (&["id", "expectation", "schemas", "input"], &[]),
            other => return Err(format!("{}: unknown expectation {:?}", id, other)),
        };
        check_fields(obj, required, optional, &id)?;
        if (expectation == "stream-document" || expectation == "stream-defaults")
            && obj.contains_key("schema") == obj.contains_key("schemas")
        {
            return Err(format!(
                "{}: {} needs exactly one of schema or schemas",
                id, expectation
            ));
        }
        if expectation == "defaults" || expectation == "stream-defaults" {
            let has_expected = obj.contains_key("expectedCanonical");
            let has_problems = obj.contains_key("problems");
            if has_expected == has_problems {
                return Err(format!(
                    "{}: defaults needs exactly one of expectedCanonical or problems",
                    id
                ));
            }
        }
        cases.push((id, expectation, obj.clone()));
    }
    Ok(cases)
}

fn harness_schema(pattern: &str) -> Value {
    let value_node = Value::map(vec![
        ("type", Value::string("string")),
        ("pattern", Value::string(pattern)),
    ])
    .expect("harness value node");
    let keys_node = Value::map(vec![("value", value_node)]).expect("harness keys node");
    let root_node = Value::map(vec![("type", Value::string("map")), ("keys", keys_node)])
        .expect("harness root node");
    Value::map(vec![
        ("riffleSchema", Value::string("0.1.0")),
        ("root", root_node),
    ])
    .expect("harness document")
}

fn matched_document(text: &str) -> Value {
    Value::map(vec![("value", Value::string(text))]).expect("matched document")
}

pub fn run_schema_case(
    suite: &FsPath,
    id: &str,
    expectation: &str,
    obj: &HashMap<String, Json>,
) -> Result<(), String> {
    match expectation {
        "schema-valid" => {
            let rel = get_str(obj, "schema", id)?;
            let data = read_fixture(suite, rel)?;
            Schema::load(&data)
                .map(|_| ())
                .map_err(|e| format!("schema should load: {}", e))
        }
        "schema-invalid" => {
            let rel = get_str(obj, "schema", id)?;
            let data = read_fixture(suite, rel)?;
            match Schema::load(&data) {
                Ok(_) => Err("schema should have been rejected".to_string()),
                Err(riffle::RiffleError::Schema(se)) => {
                    let problems = obj
                        .get("problems")
                        .ok_or_else(|| format!("{}: missing problems", id))?;
                    compare_problems(&se.problems, problems, id)
                }
                Err(other) => Err(format!("expected SchemaError, got {:?}", other)),
            }
        }
        "document" => {
            let schema_rel = get_str(obj, "schema", id)?;
            let schema_data = read_fixture(suite, schema_rel)?;
            let schema =
                Schema::load(&schema_data).map_err(|e| format!("schema load failed: {}", e))?;
            let input_rel = get_str(obj, "input", id)?;
            let input = read_fixture(suite, input_rel)?;
            let doc = parse_one(&input).map_err(|e| format!("input parse failed: {}", e))?;
            let problems = schema.validate(&doc);
            let expected = obj
                .get("problems")
                .ok_or_else(|| format!("{}: missing problems", id))?;
            compare_problems(&problems, expected, id)
        }
        "defaults" => {
            let schema_rel = get_str(obj, "schema", id)?;
            let schema_data = read_fixture(suite, schema_rel)?;
            let schema =
                Schema::load(&schema_data).map_err(|e| format!("schema load failed: {}", e))?;
            let input_rel = get_str(obj, "input", id)?;
            let input = read_fixture(suite, input_rel)?;
            let doc = parse_one(&input).map_err(|e| format!("input parse failed: {}", e))?;
            let result = schema.apply_defaults(&doc);
            if let Some(expected_rel_json) = obj.get("expectedCanonical") {
                let expected_rel = as_str(expected_rel_json)?;
                let expected = read_fixture(suite, expected_rel)?;
                let value = match result {
                    Ok(v) => v,
                    Err(e) => return Err(format!("defaults failed: {}", e)),
                };
                let actual = riffle::write(&[value]).map_err(|e| format!("write failed: {}", e))?;
                if actual != expected {
                    return Err(format!(
                        "defaults canonical bytes differ:\nexpected {:?}\ngot      {:?}",
                        String::from_utf8_lossy(&expected),
                        String::from_utf8_lossy(&actual)
                    ));
                }
                Ok(())
            } else {
                let expected = obj
                    .get("problems")
                    .ok_or_else(|| format!("{}: missing problems", id))?;
                match result {
                    Ok(_) => Err("defaults should have reported problems".to_string()),
                    Err(riffle::RiffleError::Validation(ve)) => {
                        compare_problems(&ve.problems, expected, id)
                    }
                    Err(other) => Err(format!("expected ValidationError, got {:?}", other)),
                }
            }
        }
        "pattern-valid" => {
            let pattern = get_str(obj, "pattern", id)?;
            let schema_doc = harness_schema(pattern);
            let schema = Schema::load_document(&schema_doc)
                .map_err(|e| format!("pattern should be valid: {}", e))?;
            let matches = get_array(obj, "matches", id)?;
            for raw in matches {
                let text = as_str(raw)?;
                let doc = matched_document(text);
                let problems = schema.validate(&doc);
                if !problems.is_empty() {
                    return Err(format!(
                        "expected match for {:?}, got problems {:?}",
                        text, problems
                    ));
                }
            }
            let non_matches = get_array(obj, "nonMatches", id)?;
            for raw in non_matches {
                let text = as_str(raw)?;
                let doc = matched_document(text);
                let problems = schema.validate(&doc);
                if problems.len() != 1
                    || problems[0].category != "PATTERN_MISMATCH"
                    || problems[0].path() != "/value"
                {
                    return Err(format!(
                        "expected PATTERN_MISMATCH at /value for {:?}, got {:?}",
                        text, problems
                    ));
                }
            }
            Ok(())
        }
        "pattern-invalid" => {
            let pattern = get_str(obj, "pattern", id)?;
            let schema_doc = harness_schema(pattern);
            match Schema::load_document(&schema_doc) {
                Ok(_) => Err("pattern should have been rejected".to_string()),
                Err(riffle::RiffleError::Schema(se)) => {
                    let ok = se.problems.len() == 1
                        && se.problems[0].category == "INVALID_PATTERN"
                        && se.problems[0].path() == "/root/keys/value/pattern";
                    if ok {
                        Ok(())
                    } else {
                        Err(format!(
                            "expected single INVALID_PATTERN at /root/keys/value/pattern, got {:?}",
                            se.problems
                        ))
                    }
                }
                Err(other) => Err(format!("expected SchemaError, got {:?}", other)),
            }
        }
        "stream-document" => {
            let (documents, schemas) = stream_fixtures(suite, id, obj)?;
            let refs: Vec<&Schema> = schemas.iter().collect();
            let problems = riffle::validate_documents(&documents, &refs)
                .map_err(|e| format!("stream validation failed: {}", e))?;
            let expected = obj
                .get("problems")
                .ok_or_else(|| format!("{}: missing problems", id))?;
            compare_stream_problems(&problems, expected, id)
        }
        "stream-defaults" => {
            let (documents, schemas) = stream_fixtures(suite, id, obj)?;
            let refs: Vec<&Schema> = schemas.iter().collect();
            let result = riffle::apply_defaults_documents(&documents, &refs, None);
            if let Some(expected_rel_json) = obj.get("expectedCanonical") {
                let expected = read_fixture(suite, as_str(expected_rel_json)?)?;
                let filled = result.map_err(|e| format!("stream defaults failed: {}", e))?;
                let actual = riffle::write(&filled).map_err(|e| format!("write failed: {}", e))?;
                if actual != expected {
                    return Err(format!(
                        "stream defaults canonical bytes differ:\nexpected {:?}\ngot      {:?}",
                        String::from_utf8_lossy(&expected),
                        String::from_utf8_lossy(&actual)
                    ));
                }
                Ok(())
            } else {
                let expected = obj
                    .get("problems")
                    .ok_or_else(|| format!("{}: missing problems", id))?;
                match result {
                    Ok(_) => Err("stream defaults should have reported problems".to_string()),
                    Err(riffle::RiffleError::StreamValidation(se)) => {
                        compare_stream_problems(&se.problems, expected, id)
                    }
                    Err(other) => Err(format!("expected StreamValidationError, got {:?}", other)),
                }
            }
        }
        "stream-misconfigured" => {
            let (documents, schemas) = stream_fixtures(suite, id, obj)?;
            let refs: Vec<&Schema> = schemas.iter().collect();
            match riffle::validate_documents(&documents, &refs) {
                Err(riffle::RiffleError::Configuration(_)) => Ok(()),
                other => Err(format!("expected a configuration error, got {:?}", other)),
            }
        }
        other => Err(format!("unhandled expectation {:?}", other)),
    }
}

/// Parses a stream case's input and loads one schema per document: the single `schema` repeated,
/// or the positional `schemas` list exactly as given.
fn stream_fixtures(
    suite: &FsPath,
    id: &str,
    obj: &HashMap<String, Json>,
) -> Result<(Vec<Value>, Vec<Schema>), String> {
    let input = read_fixture(suite, get_str(obj, "input", id)?)?;
    let documents = parse(&input).map_err(|e| format!("input parse failed: {}", e))?;
    let rels: Vec<String> = match obj.get("schemas") {
        Some(raw) => {
            let list = as_array(raw).map_err(|e| format!("{}: schemas: {}", id, e))?;
            if list.is_empty() {
                return Err(format!("{}: schemas must not be empty", id));
            }
            list.iter()
                .map(|item| as_str(item).map(str::to_string))
                .collect::<Result<_, _>>()?
        }
        None => vec![get_str(obj, "schema", id)?.to_string(); documents.len()],
    };
    let mut schemas = Vec::with_capacity(rels.len());
    for rel in &rels {
        let data = read_fixture(suite, rel)?;
        schemas.push(Schema::load(&data).map_err(|e| format!("schema load failed: {}", e))?);
    }
    Ok((documents, schemas))
}

fn compare_stream_problems(
    got: &[riffle::DocumentProblem],
    expected: &Json,
    context: &str,
) -> Result<(), String> {
    let list = as_array(expected).map_err(|e| format!("{}: {}", context, e))?;
    if got.len() != list.len() {
        return Err(format!(
            "{}: expected {} problems, got {}: {:?}",
            context,
            list.len(),
            got.len(),
            got
        ));
    }
    for (i, item) in list.iter().enumerate() {
        let obj = as_object(item).map_err(|e| format!("{}: problem {}: {}", context, i, e))?;
        check_fields(obj, &["document", "category", "path", "line"], &[], context)?;
        let document = get_int(obj, "document", context)?;
        let category = get_str(obj, "category", context)?;
        let path = get_str(obj, "path", context)?;
        let line = get_int(obj, "line", context)?;
        let p = &got[i];
        if p.document as i64 != document
            || p.problem.category != category
            || p.problem.path() != path
            || p.problem.line as i64 != line
        {
            return Err(format!(
                "{}: problem {} expected {{{} {} {} {}}}, got {{{} {} {} {}}}",
                context,
                i,
                document,
                category,
                path,
                line,
                p.document,
                p.problem.category,
                p.problem.path(),
                p.problem.line
            ));
        }
    }
    Ok(())
}

pub fn count_by_expectation(cases: &CaseList) -> BTreeMap<String, usize> {
    let mut counts = BTreeMap::new();
    for (_, expectation, _) in cases {
        *counts.entry(expectation.clone()).or_insert(0) += 1;
    }
    counts
}
