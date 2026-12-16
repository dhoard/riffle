mod support;

use riffle::{parse_one, Schema};
use support::runner::{count_by_expectation, load_language_cases, run_language_case};

#[test]
fn language_conformance() {
    let root = support::repository_root().expect("repository root");
    let suite = root.join("conformance");
    let cases = load_language_cases(&suite).expect("language manifest");
    let mut failures = Vec::new();
    for (id, expectation, obj) in &cases {
        if let Err(err) = run_language_case(&suite, id, expectation, obj) {
            failures.push(format!("{}: {}", id, err));
        }
    }
    let total = cases.len();
    let passed = total - failures.len();
    println!("language conformance: {}/{} passed", passed, total);
    for (expectation, count) in count_by_expectation(&cases) {
        println!("  {:<16} {}", expectation, count);
    }
    if total == 0 {
        panic!("language conformance suite ran zero cases");
    }
    if !failures.is_empty() {
        panic!(
            "{} language cases failed:\n{}",
            failures.len(),
            failures.join("\n")
        );
    }
}

#[test]
fn meta_schema_embedded_matches_published() {
    let root = support::repository_root().expect("repository root");
    let published = std::fs::read(root.join("conformance/schema/meta-schema.riffle"))
        .expect("published meta-schema");
    if riffle::META_SCHEMA_TEXT.as_bytes() != published.as_slice() {
        panic!("embedded meta-schema differs from conformance/schema/meta-schema.riffle");
    }
    let schema = Schema::load(riffle::META_SCHEMA_TEXT.as_bytes()).expect("meta-schema loads");
    let doc = parse_one(riffle::META_SCHEMA_TEXT.as_bytes()).expect("meta-schema parses");
    let problems = schema.validate(&doc);
    if !problems.is_empty() {
        panic!("meta-schema does not validate itself: {:?}", problems);
    }
    let root_license = std::fs::read(root.join("LICENSE")).expect("root LICENSE");
    let package_license =
        std::fs::read(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("LICENSE"))
            .expect("package LICENSE");
    if root_license != package_license {
        panic!("package LICENSE differs from root LICENSE");
    }
}
