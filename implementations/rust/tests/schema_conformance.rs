mod support;

use riffle::Schema;
use support::runner::{count_by_expectation, load_schema_cases, run_schema_case};

#[test]
fn schema_conformance() {
    let root = support::repository_root().expect("repository root");
    let suite = root.join("conformance").join("schema");
    let cases = load_schema_cases(&suite).expect("schema manifest");
    let mut failures = Vec::new();
    for (id, expectation, obj) in &cases {
        if let Err(err) = run_schema_case(&suite, id, expectation, obj) {
            failures.push(format!("{}: {}", id, err));
        }
    }
    let total = cases.len();
    let passed = total - failures.len();
    println!("schema conformance: {}/{} passed", passed, total);
    for (expectation, count) in count_by_expectation(&cases) {
        println!("  {:<16} {}", expectation, count);
    }
    if total == 0 {
        panic!("schema conformance suite ran zero cases");
    }
    if !failures.is_empty() {
        panic!(
            "{} schema cases failed:\n{}",
            failures.len(),
            failures.join("\n")
        );
    }
}

#[test]
fn meta_schema_loads_and_self_validates() {
    let schema = Schema::load(riffle::META_SCHEMA_TEXT.as_bytes()).expect("meta-schema loads");
    let doc = riffle::parse_one(riffle::META_SCHEMA_TEXT.as_bytes()).expect("meta-schema parses");
    let problems = schema.validate(&doc);
    if !problems.is_empty() {
        panic!("meta-schema does not validate itself: {:?}", problems);
    }
}
