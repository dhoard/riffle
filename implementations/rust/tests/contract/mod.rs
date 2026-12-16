#![allow(dead_code)]

use riffle::{parse, parse_one, AccessError, ParseError, Schema, Value};

pub fn must_parse(text: &str) -> Value {
    parse_one(text.as_bytes()).expect("parse")
}

pub fn expect_parse_error(input: &[u8], category: &str, line: usize) {
    match parse(input) {
        Ok(_) => panic!("expected {} at line {}, document parsed", category, line),
        Err(ParseError {
            category: got,
            line: got_line,
            reason,
            ..
        }) => {
            assert_eq!(got, category, "category (reason: {})", reason);
            assert_eq!(got_line, line, "line for {} (reason: {})", category, reason);
        }
    }
}

pub fn expect_access_error(err: &AccessError, category: &str) {
    assert_eq!(err.category, category, "reason: {}", err.reason);
}

pub fn must_str(doc: &Value, path: &str) -> String {
    doc.get(path).expect(path).as_str().expect(path).to_string()
}

pub fn must_schema(text: &str) -> Schema {
    Schema::load(text.as_bytes()).expect("schema load")
}

pub fn problem_triples(schema: &Schema, text: &str) -> Vec<String> {
    let doc = must_parse(text);
    schema
        .validate(&doc)
        .into_iter()
        .map(|p| format!("{} {} {}", p.category, p.path(), p.line))
        .collect()
}

pub fn map(entries: Vec<(&str, Value)>) -> Value {
    Value::map(entries).expect("map")
}

pub fn arr(items: Vec<Value>) -> Value {
    Value::array(items)
}
