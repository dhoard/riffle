use riffle::{
    apply_defaults_documents, apply_defaults_documents_with, apply_defaults_documents_with_schema,
    parse, parse_one, parse_one_with_options, parse_with_options, semantic_equal,
    validate_documents, validate_documents_with, validate_documents_with_schema, write, write_text,
    Kind, ParseError, RiffleError, Schema, StreamValidationError, Value,
};

fn parse_ok(text: &str) -> Vec<Value> {
    parse(text.as_bytes()).expect("parse stream")
}

#[test]
fn stream_markers_and_canonical_output() {
    assert_eq!(parse_ok("").len(), 1);
    let docs = parse_ok("a = 1\n---\nb = 2\n");
    assert_eq!(docs.len(), 2);
    assert_eq!(
        String::from_utf8(write(&docs).unwrap()).unwrap(),
        "---\na = 1\n---\nb = 2\n"
    );
    let docs = parse_ok("---\n---\na = 1\n");
    assert_eq!(docs.len(), 2);
    assert!(docs[0].entries().is_empty());
    assert_eq!(docs[1].entries().len(), 1);
    let docs = parse_ok("---\n---\n---\na = 1\n");
    assert_eq!(docs.len(), 3);
    assert_eq!(write_text(&docs).unwrap(), "---\n---\n---\na = 1\n");
    assert_eq!(
        write_text(&parse_ok("a = 1\n---\n")).unwrap(),
        "---\na = 1\n---\n"
    );
}

#[test]
fn stream_markers_in_content_are_not_separators() {
    let docs = parse_ok("t < EOF\n---\n    ---\nEOF\n/#\n---\n#/\n---\nx = 1\n");
    assert_eq!(docs.len(), 2);
    assert_eq!(docs[0].get("/t").unwrap().as_str().unwrap(), "---\n    ---");
    let doc = parse_one("literal = ---\n".as_bytes()).unwrap();
    assert_eq!(doc.get("/literal").unwrap().as_str().unwrap(), "---");
}

#[test]
fn stream_unexpected_separator_and_ordering() {
    for (input, category, line) in [
        ("m {\n    ---\n}\n", "UNEXPECTED_SEPARATOR", 2usize),
        ("a [\n    ---\n]\n", "UNEXPECTED_SEPARATOR", 2),
        ("bad line\n---\na = 1\n", "MISSING_ENTRY_DELIMITER", 1),
        ("---\n\u{FEFF}a = 1\n", "INVALID_CHARACTER", 2),
    ] {
        match parse(input.as_bytes()) {
            Err(ParseError {
                category: got,
                line: got_line,
                ..
            }) => {
                assert_eq!(
                    (got.as_str(), got_line),
                    (category, line),
                    "input {:?}",
                    input
                );
            }
            other => panic!("expected parse error for {:?}, got {:?}", input, other),
        }
    }
    match parse(b"---\na = 1\n---\nb = \xff\n") {
        Err(ParseError { category, line, .. }) => {
            assert_eq!((category.as_str(), line), ("INVALID_UTF8", 4));
        }
        other => panic!("expected invalid UTF-8, got {:?}", other),
    }
}

#[test]
fn stream_state_is_per_document() {
    assert_eq!(parse_ok("a = 1\n---\na = 2\n").len(), 2);
    assert_eq!(
        parse_with_options(b"m {\n}\n---\nn {\n}\n", Some(1))
            .unwrap()
            .len(),
        2
    );
    match parse_one_with_options(b"m {\n    n {\n    }\n}\n---\na = 1\n", Some(1)) {
        Err(RiffleError::Parse(ParseError { category, .. })) => {
            assert_eq!(category, "RESOURCE_LIMIT_EXCEEDED")
        }
        other => panic!("expected depth error, got {:?}", other),
    }
}

#[test]
fn parse_one_and_empty_write() {
    assert!(semantic_equal(
        &parse_one(b"a = 1\n").unwrap(),
        &parse_ok("a = 1\n")[0]
    ));
    assert!(semantic_equal(
        &parse_one(b"---\na = 1\n").unwrap(),
        &parse_ok("a = 1\n")[0]
    ));
    for text in [&b"a = 1\n---\nb = 2\n"[..], &b"a = 1\n---\n"[..]] {
        match parse_one(text) {
            Err(RiffleError::DocumentCount(e)) => assert_eq!(e.actual, 2),
            other => panic!("expected document count error, got {:?}", other),
        }
    }
    assert!(write(&[]).is_err());
}

fn schema_for(key: &str, default: Option<&str>) -> Schema {
    let mut text = format!(
        "riffleSchema = 0.1.0\nroot {{\n    type = map\n    keys {{\n        {} {{\n            type = string\n        }}\n",
        key
    );
    if let Some(value) = default {
        text.push_str(&format!(
            "        label {{\n            type = string\n            optional = true\n            default = {}\n        }}\n",
            value
        ));
    }
    text.push_str("    }\n}\n");
    Schema::load(text.as_bytes()).expect("schema loads")
}

#[test]
fn stream_schema_helpers() {
    let a = schema_for("a", None);
    let b = schema_for("b", None);
    let docs = parse_ok("a = 1\n---\nb = 2\n");
    assert!(validate_documents(&docs, &[&a, &b]).unwrap().is_empty());
    let problems = validate_documents_with_schema(&docs, &a).unwrap();
    assert!(!problems.is_empty());
    assert!(problems.iter().all(|p| p.document == 1));
    assert!(validate_documents(&docs, &[&a]).is_err());

    let filled = apply_defaults_documents_with_schema(
        &parse_ok("a = 1\n---\na = 2\n"),
        &schema_for("a", Some("x")),
        None,
    )
    .unwrap();
    for doc in &filled {
        assert_eq!(doc.get("/label").unwrap().as_str().unwrap(), "x");
    }

    let selected =
        validate_documents_with(&docs, |index, _| Some(if index == 0 { &a } else { &b })).unwrap();
    assert!(selected.is_empty());
    let with_default = schema_for("a", Some("x"));
    let selected_filled = apply_defaults_documents_with(
        &parse_ok("a = 1\n---\na = 2\n"),
        |_, _| Some(&with_default),
        None,
    );
    assert!(selected_filled.is_ok());
    assert!(matches!(
        validate_documents_with(&docs, |_, _| None),
        Err(RiffleError::Configuration(_))
    ));
    let err = apply_defaults_documents(
        &parse_ok("a = 1\n---\nb = 2\n"),
        &[&schema_for("a", Some("x")), &schema_for("a", Some("x"))],
        None,
    )
    .unwrap_err();
    match err {
        RiffleError::StreamValidation(StreamValidationError { problems }) => {
            assert!(!problems.is_empty());
            assert!(problems.iter().all(|p| p.document == 1));
        }
        other => panic!("expected stream validation error, got {:?}", other),
    }
    assert_eq!(
        schema_for("a", None)
            .validate(&Value::null())
            .first()
            .unwrap()
            .category,
        "WRONG_KIND"
    );
    assert_eq!(Kind::Map, docs[0].kind());
}
