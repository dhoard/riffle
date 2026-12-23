use riffle::{
    compile_pattern, interpret_decimal, interpret_int64, parse_one as parse,
    parse_one_with_options as parse_with_options, schema, semantic_equal, write_one as write,
    write_one_with_options as write_with_options, Decimal, Kind, RiffleError, Schema, Value,
};
use std::sync::Arc;

fn nested_array_input(depth: usize) -> String {
    let mut s = String::from("a [\n");
    for _ in 1..depth {
        s.push_str("[\n");
    }
    for _ in 0..depth {
        s.push_str("]\n");
    }
    s
}

fn deep_array_tree(depth: usize) -> Value {
    let mut value = Value::string("x");
    for _ in 0..depth {
        value = Value::array(vec![value]);
    }
    Value::map(vec![("a", value)]).expect("map")
}

#[test]
fn portable_depth_limit() {
    assert_eq!(riffle::MAX_DEPTH, 256);
    let doc = parse(nested_array_input(256).as_bytes()).expect("parse at the limit");
    let mut path = String::from("/a");
    for _ in 0..255 {
        path.push_str("[0]");
    }
    assert_eq!(doc.get(&path).expect("deep access").kind(), Kind::Array);
    let out = write(&doc).expect("write at the limit");
    assert!(semantic_equal(&parse(&out).expect("reparse"), &doc));
    match parse(nested_array_input(257).as_bytes()) {
        Err(RiffleError::Parse(e)) => {
            assert_eq!(
                (e.category.as_str(), e.line),
                ("RESOURCE_LIMIT_EXCEEDED", 257)
            );
        }
        other => panic!("expected parse limit refusal, got {:?}", other),
    }
    match parse_with_options(nested_array_input(50).as_bytes(), Some(10)) {
        Err(RiffleError::Parse(e)) if e.category == "RESOURCE_LIMIT_EXCEEDED" => {}
        other => panic!("expected parse limit refusal, got {:?}", other),
    }
    write(&deep_array_tree(256)).expect("write tree at the limit");
    match write(&deep_array_tree(257)) {
        Err(e) if e.category == "RESOURCE_LIMIT_EXCEEDED" => {}
        other => panic!("expected writer refusal, got {:?}", other),
    }
    match write_with_options(&doc, Some(10)) {
        Err(e) if e.category == "RESOURCE_LIMIT_EXCEEDED" => {}
        other => panic!("expected resource limit refusal, got {:?}", other),
    }
}

#[test]
fn depth_limit_may_only_be_lowered() {
    parse_with_options(b"a {\n}\n", Some(256)).expect("limit of 256");
    match parse_with_options(b"a = x\n", Some(257)) {
        Err(RiffleError::Configuration(_)) => {}
        other => panic!("expected configuration error, got {:?}", other),
    }
    let doc = parse(b"a = x\n").expect("parse");
    match write_with_options(&doc, Some(257)) {
        Err(e) if e.category == "INVALID_CONFIGURATION" => {}
        other => panic!("expected configuration refusal, got {:?}", other),
    }
}

#[test]
fn trees_built_in_code_are_traversed_without_recursion() {
    let deep = deep_array_tree(3000);
    assert!(semantic_equal(&deep, &deep_array_tree(3000)));
    assert_eq!(riffle::tree_depth(&deep), 3000);
    match write(&deep) {
        Err(e) if e.category == "RESOURCE_LIMIT_EXCEEDED" => {}
        other => panic!("expected writer refusal, got {:?}", other),
    }
    drop(deep);
}

#[test]
fn pattern_engine_does_not_backtrack() {
    let pattern = compile_pattern("(a+)+b").expect("compile");
    let subject = "a".repeat(100000);
    assert!(!pattern.full_match(&subject));
    let mut matched = subject.clone();
    matched.push('b');
    assert!(pattern.full_match(&matched));
}

#[test]
fn decimal_and_integer_edges() {
    let cases = [
        ("1.50", "15E-1"),
        ("8080", "808E1"),
        ("1e3", "1E3"),
        ("-0.0", "0E0"),
        ("0e999999999999999999999999", "0E0"),
        ("1.0e2147483647", "1E2147483647"),
        ("1e2147483648", "1E2147483648"),
        ("1.000e-2147483647", "1E-2147483647"),
    ];
    for (text, want) in cases {
        let d = interpret_decimal(text).unwrap_or_else(|e| panic!("{}: {}", text, e));
        assert_eq!(d.to_string(), want);
    }
    assert!(interpret_decimal("1e2147483649").is_err());
    assert!(interpret_decimal("1.0e-2147483648").is_err());
    assert!(interpret_decimal("01").is_err());
    assert!(interpret_decimal("1.").is_err());
    let a = interpret_decimal("1.0").unwrap();
    let b = interpret_decimal("1").unwrap();
    assert_eq!(a.compare(&b), std::cmp::Ordering::Equal);
    let c = interpret_decimal("2").unwrap();
    assert_eq!(a.compare(&c), std::cmp::Ordering::Less);
    assert_eq!(c.compare(&a), std::cmp::Ordering::Greater);
    for text in ["0", "-0", "9223372036854775807", "-9223372036854775808"] {
        assert!(interpret_int64(text).is_ok(), "{}", text);
    }
    for text in [
        "+1",
        "01",
        "9223372036854775808",
        "-9223372036854775809",
        "1.0",
        "true",
    ] {
        assert!(interpret_int64(text).is_err(), "{}", text);
    }
    let big = Value::string("9223372036854775808");
    assert_eq!(big.as_i64().unwrap_err().category, "OUT_OF_RANGE");
}

#[test]
fn null_missing_and_typed_accessors() {
    let doc = parse(b"present ~\nvalue = 42\n").unwrap();
    let present = doc.get("/present").unwrap();
    assert_eq!(present.kind(), Kind::Null);
    assert!(doc.exists("/present").unwrap());
    assert!(!doc.exists("/absent").unwrap());
    assert!(doc.find("/absent").unwrap().is_none());
    assert_eq!(present.as_i64().unwrap_err().category, "WRONG_KIND");
    assert_eq!(doc.get("/present/x").unwrap_err().category, "WRONG_KIND");
    assert_eq!(doc.get("/value").unwrap().as_i32().unwrap(), 42);
    assert_eq!(doc.get("/missing").unwrap_err().category, "MISSING");
    assert_eq!(doc.get("/value/x").unwrap_err().category, "WRONG_KIND");
}

#[test]
fn map_order_equality_and_canonical_bytes() {
    let a = Value::map(vec![("a", Value::string("1")), ("b", Value::string("2"))]).unwrap();
    let b = Value::map(vec![("b", Value::string("2")), ("a", Value::string("1"))]).unwrap();
    assert!(semantic_equal(&a, &b));
    assert_ne!(write(&a).unwrap(), write(&b).unwrap());
}

#[test]
fn diagnostics_never_hold_data_values() {
    let schema_text = b"riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        secret {\n            type = string\n            maxLength = 3\n        }\n    }\n}\n";
    let schema = Schema::load(schema_text).unwrap();
    let secret = "SUPER_SECRET_VALUE_123";
    let doc = parse(format!("secret = {}\n", secret).as_bytes()).unwrap();
    let problems = schema.validate(&doc);
    assert_eq!(problems.len(), 1);
    assert_eq!(problems[0].category, "INVALID_LENGTH");
    assert!(!problems[0].to_string().contains(secret));
    assert!(!problems[0].reason.contains(secret));
}

#[test]
fn concurrent_validation_and_immutable_defaults() {
    let schema_text = b"riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        name {\n            type = string\n            optional = true\n            default = fallback\n        }\n        port {\n            type = integer\n            min = 1\n            max = 65535\n        }\n    }\n}\n";
    let schema = Arc::new(Schema::load(schema_text).unwrap());
    let input = Arc::new(parse(b"port = 8080\n").unwrap());
    let filled = schema.apply_defaults(&input).unwrap();
    let name = filled.get_member("name").expect("name default");
    assert_eq!(name.as_str().unwrap(), "fallback");
    assert_eq!(name.line(), 0);
    assert!(input.get_member("name").is_none());
    let again = schema.apply_defaults(&filled).unwrap();
    assert!(semantic_equal(&filled, &again));

    let bad = Arc::new(parse(b"port = 70000\n").unwrap());
    let mut handles = Vec::new();
    for _ in 0..8 {
        let schema = Arc::clone(&schema);
        let input = Arc::clone(&input);
        let bad = Arc::clone(&bad);
        handles.push(std::thread::spawn(move || {
            for _ in 0..100 {
                assert_eq!(schema.validate(&bad).len(), 1);
                let out = schema.apply_defaults(&input).expect("defaults");
                assert_eq!(
                    out.get_member("name").unwrap().as_str().unwrap(),
                    "fallback"
                );
            }
        }));
    }
    for handle in handles {
        handle.join().expect("thread");
    }
}

#[test]
fn schema_unknown_keyword_is_rejected() {
    let schema_text = b"riffleSchema = 0.1.0\nroot {\n    type = string\n    minLenght = 3\n}\n";
    match Schema::load(schema_text) {
        Err(RiffleError::Schema(se)) => {
            assert!(se.problems.iter().any(|p| p.category == "UNKNOWN_KEY"));
        }
        other => panic!("expected schema error, got {:?}", other),
    }
}

#[test]
fn explicit_null_and_optional_defaults() {
    let schema_text = b"riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        value {\n            type = kindUnion\n            string {\n                type = string\n            }\n            null {\n                type = null\n            }\n        }\n    }\n}\n";
    let schema = Schema::load(schema_text).unwrap();
    let doc = parse(b"value ~\n").unwrap();
    assert!(schema.validate(&doc).is_empty());
    let filled = schema.apply_defaults(&doc).unwrap();
    assert_eq!(filled.get_member("value").unwrap().kind(), Kind::Null);
}

#[test]
fn decimal_type_helpers_exposed() {
    let d = Decimal::from_i64(1200);
    assert_eq!(d.to_string(), "12E2");
    let _ = schema::meta_schema_text();
}

#[test]
fn embedded_meta_schema_loads_and_self_validates() {
    let schema = Schema::load(riffle::META_SCHEMA_TEXT.as_bytes()).expect("meta-schema loads");
    let doc = parse(riffle::META_SCHEMA_TEXT.as_bytes()).expect("meta-schema parses");
    assert!(schema.validate(&doc).is_empty());
}
