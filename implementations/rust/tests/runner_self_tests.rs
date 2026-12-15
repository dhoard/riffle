mod support;

use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use support::runner::{load_language_cases, load_schema_cases, run_language_case, run_schema_case};
use support::{build_tree, check_fields, compare_problems, parse_json, safe_join};

fn temp_dir(tag: &str) -> PathBuf {
    let unique = format!(
        "riffle-self-test-{}-{}-{}",
        tag,
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    );
    let dir = std::env::temp_dir().join(unique);
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn write_file(root: &Path, rel: &str, content: &str) {
    let path = root.join(rel);
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).unwrap();
    }
    fs::write(path, content).unwrap();
}

fn object(text: &str) -> HashMap<String, support::Json> {
    match parse_json(text).unwrap() {
        support::Json::Object(map) => map,
        _ => panic!("expected object"),
    }
}

#[test]
fn json_and_helper_strictness() {
    assert!(parse_json("{\"a\": 1, \"a\": 2}").is_err());
    assert!(parse_json("{\"a\": \"\\uD800\"}").is_err());
    assert!(parse_json("[1,]").is_err());
    assert!(parse_json("{} trailing").is_err());
    let obj = object("{\"id\": \"x\"}");
    assert!(check_fields(&obj, &["id"], &[], "ctx").is_ok());
    assert!(check_fields(&object("{\"x\": 1}"), &["id"], &[], "ctx").is_err());
    assert!(check_fields(
        &object("{\"id\": \"x\", \"extra\": 1}"),
        &["id"],
        &[],
        "ctx"
    )
    .is_err());
    assert!(safe_join(std::path::Path::new("/tmp"), "../escape").is_err());
    assert!(safe_join(std::path::Path::new("/tmp"), "a/./b").is_err());
    assert!(safe_join(std::path::Path::new("/tmp"), "/abs").is_err());
    let dup_tree = parse_json("{\"map\": [[\"a\", \"1\"], [\"a\", \"2\"]]}").unwrap();
    assert!(build_tree(&dup_tree, "ctx").is_err());
    let bad_problems =
        parse_json("[{\"category\": \"MISSING\", \"path\": \"/a\", \"line\": 1}]").unwrap();
    let got = vec![riffle::Problem {
        category: "UNKNOWN_KEY".to_string(),
        path: "/a".to_string(),
        line: 1,
        column: 0,
        reason: "x".to_string(),
    }];
    assert!(compare_problems(&got, &bad_problems, "ctx").is_err());
}

#[test]
fn manifest_strictness_and_resource_failures() {
    let root = temp_dir("manifest");
    write_file(&root, "valid/a.riffle", "x = 1\n");
    write_file(&root, "canonical/a.riffle", "x = 2\n");
    write_file(&root, "invalid/a.riffle", "x = 1\n");
    write_file(
        &root,
        "schema/bad.riffle",
        "riffleSchema = 0.1.0\nroot ={\n    type = map\n    keys ={\n        a ={\n            type = integer\n        }\n        unknown = 1\n    }\n}\n",
    );
    write_file(
        &root,
        "schema/valid.riffle",
        "riffleSchema = 0.1.0\nroot ={\n    type = map\n    keys ={\n        a ={\n            type = integer\n        }\n    }\n}\n",
    );
    write_file(
        &root,
        "schema/document.riffle",
        "a = not-integer\nb = extra\n",
    );

    // Valid mini language manifest loads; duplicate ids, unknown and missing fields fail.
    write_file(
        &root,
        "lang/manifest.json",
        r#"{"schemaVersion":1,"cases":[{"id":"ok","expectation":"valid","input":"../valid/a.riffle","expectedCanonical":"../canonical/a.riffle","semantics":[]}]}"#,
    );
    assert!(load_language_cases(&root.join("lang")).is_ok());
    write_file(
        &root,
        "lang-dup/manifest.json",
        r#"{"schemaVersion":1,"cases":[{"id":"ok","expectation":"path-valid","path":"/","segments":[]},{"id":"ok","expectation":"path-valid","path":"/","segments":[]}]}"#,
    );
    assert!(load_language_cases(&root.join("lang-dup")).is_err());
    write_file(
        &root,
        "lang-unknown/manifest.json",
        r#"{"schemaVersion":1,"bogus":true,"cases":[]}"#,
    );
    assert!(load_language_cases(&root.join("lang-unknown")).is_err());
    write_file(
        &root,
        "lang-missing/manifest.json",
        r#"{"schemaVersion":1,"cases":[{"id":"x","expectation":"valid","input":"a"}]}"#,
    );
    assert!(load_language_cases(&root.join("lang-missing")).is_err());
    assert!(load_language_cases(&root.join("nonexistent")).is_err());

    // Wrong canonical bytes, wrong category, and wrong line all fail.
    let wrong_canonical = object(
        r#"{"expectation":"valid","input":"../../../valid/a.riffle","expectedCanonical":"../../../canonical/a.riffle","semantics":[]}"#,
    );
    assert!(run_language_case(&root.join("lang"), "self", "valid", &wrong_canonical).is_err());
    let wrong_category = object(
        r#"{"expectation":"invalid","input":"../../../invalid/a.riffle","errorCategory":"DUPLICATE_KEY","errorLine":1}"#,
    );
    assert!(run_language_case(&root.join("lang"), "self", "invalid", &wrong_category).is_err());
    let wrong_line = object(
        r#"{"expectation":"invalid","input":"../../../invalid/a.riffle","errorCategory":"UNKNOWN_KEY","errorLine":99}"#,
    );
    assert!(run_language_case(&root.join("lang"), "self", "invalid", &wrong_line).is_err());

    // Schema manifest strictness.
    write_file(
        &root,
        "sch/manifest.json",
        r#"{"schemaVersion":1,"cases":[{"id":"x","expectation":"schema-valid","schema":"bad.riffle"}]}"#,
    );
    assert!(load_schema_cases(&root.join("sch")).is_ok());
    write_file(
        &root,
        "sch-dup/manifest.json",
        r#"{"schemaVersion":1,"cases":[{"id":"x","expectation":"schema-valid","schema":"bad.riffle"},{"id":"x","expectation":"schema-valid","schema":"bad.riffle"}]}"#,
    );
    assert!(load_schema_cases(&root.join("sch-dup")).is_err());
    write_file(
        &root,
        "sch-missing/manifest.json",
        r#"{"schemaVersion":1,"cases":[{"id":"x","expectation":"document","schema":"valid.riffle"}]}"#,
    );
    assert!(load_schema_cases(&root.join("sch-missing")).is_err());

    // Wrong problem ordering and count are rejected.
    let document_case = object(
        r#"{"expectation":"document","schema":"valid.riffle","input":"document.riffle","problems":[{"category":"UNKNOWN_KEY","path":"/b","line":2},{"category":"INVALID_FORMAT","path":"/a","line":1}]}"#,
    );
    assert!(run_schema_case(&root.join("schema"), "self", "document", &document_case).is_err());
    let document_case_ok = object(
        r#"{"expectation":"document","schema":"valid.riffle","input":"document.riffle","problems":[{"category":"INVALID_FORMAT","path":"/a","line":1},{"category":"UNKNOWN_KEY","path":"/b","line":2}]}"#,
    );
    assert!(run_schema_case(&root.join("schema"), "self", "document", &document_case_ok).is_ok());
    let missing_resource = object(r#"{"expectation":"schema-valid","schema":"absent.riffle"}"#);
    assert!(run_schema_case(
        &root.join("schema"),
        "self",
        "schema-valid",
        &missing_resource
    )
    .is_err());
    let _ = fs::remove_dir_all(&root);
}
