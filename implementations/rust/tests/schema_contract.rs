mod contract;

use contract::*;
use riffle::{write_one as write, Kind, RiffleError, Schema, Value};

const SERVICE_SCHEMA: &str = r#"riffleSchema = 0.1.0
root {
    type = map
    keys {
        name {
            type = string
            notBlank = true
        }
        port {
            type = integer
            min = 1
            max = 65535
            optional = true
            default = 8080
        }
        command {
            type = string
            optional = true
        }
        url {
            type = string
            pattern = https?://.+
            optional = true
        }
        env {
            type = map
            optional = true
            keyPattern = [A-Z_][A-Z0-9_]*
            otherKeys {
                type = string
            }
        }
    }
    rules [
        {
            rule = atMostOne
            keys [
                = command
                = url
            ]
        }
    ]
}
"#;

const BAD_SERVICE: &str = r#"port = 0
url = https://example.org
command = run
env {
    region = eu
    lower_key = x
}
extra = 1
"#;

#[test]
fn schema_service_examples_and_defaults() {
    let schema = must_schema(SERVICE_SCHEMA);
    let valid = must_parse("name = gateway\nport = 8443\nurl = https://example.org/gateway\nenv {\n    STAGE = prod\n}\n");
    assert!(schema.validate(&valid).is_empty());
    assert_eq!(
        problem_triples(&schema, BAD_SERVICE),
        vec![
            "OUT_OF_RANGE /port 1",
            "PATTERN_MISMATCH /env/region 5",
            "PATTERN_MISMATCH /env/lower_key 6",
            "UNKNOWN_KEY /extra 8",
            "MISSING /name 1",
            "RULE_VIOLATION / 1",
        ]
    );
    let one = |text: &str| {
        let problems = schema.validate(&must_parse(text));
        problems
            .into_iter()
            .map(|p| {
                let path = p.path().to_string();
                (p.category, path)
            })
            .collect::<Vec<_>>()
    };
    assert!(one("name = gateway").is_empty());
    assert_eq!(
        one("name = gateway\nport = 70000"),
        vec![("OUT_OF_RANGE".into(), "/port".into())]
    );
    assert_eq!(
        one("name = gateway\ncommand = run\nurl = https://x"),
        vec![("RULE_VIOLATION".into(), "/".into())]
    );
    assert_eq!(
        one("name = gateway\nunknown = 1"),
        vec![("UNKNOWN_KEY".into(), "/unknown".into())]
    );
    assert_eq!(one("name ="), vec![("BLANK".into(), "/name".into())]);

    let filled = schema
        .apply_defaults(&must_parse("name = gateway\n"))
        .unwrap();
    assert_eq!(
        String::from_utf8(write(&filled).unwrap()).unwrap(),
        "name = gateway\nport = 8080\n"
    );
    let filled2 = schema
        .apply_defaults(&must_parse("port = 1\nname = gateway\n"))
        .unwrap();
    assert_eq!(
        String::from_utf8(write(&filled2).unwrap()).unwrap(),
        "port = 1\nname = gateway\n"
    );
}

#[test]
fn schema_kind_union_tagged_union_and_null() {
    let kind_union = must_schema(
        r#"riffleSchema = 0.1.0
root {
    type = map
    keys {
        mode {
            type = kindUnion
            string {
                type = integer
            }
            map {
                type = map
            }
            array {
                type = array
                items {
                    type = any
                }
            }
            null {
                type = null
            }
        }
    }
}
"#,
    );
    for ok in ["mode = 3", "mode {\n}", "mode ~"] {
        assert!(kind_union.validate(&must_parse(ok)).is_empty(), "{}", ok);
    }
    assert_eq!(
        problem_triples(&kind_union, "mode = 1.5"),
        vec!["INVALID_FORMAT /mode 1"]
    );
    let without_null = must_schema(
        r#"riffleSchema = 0.1.0
root {
    type = map
    keys {
        mode {
            type = kindUnion
            string {
                type = string
            }
            map {
                type = map
            }
        }
    }
}
"#,
    );
    assert_eq!(
        problem_triples(&without_null, "mode ~"),
        vec!["WRONG_KIND /mode 1"]
    );
    let tagged = must_schema(
        r#"riffleSchema = 0.1.0
root {
    type = map
    keys {
        shape {
            type = taggedUnion
            discriminator = kind
            cases {
                circle {
                    type = map
                    keys {
                        kind {
                            type = string
                        }
                    }
                }
            }
        }
    }
}
"#,
    );
    assert_eq!(
        problem_triples(&tagged, "shape ~"),
        vec!["WRONG_KIND /shape 1"]
    );
}

#[test]
fn schema_null_defaults_unique_and_unique_key() {
    let schema = must_schema(
        r#"riffleSchema = 0.1.0
root {
    type = map
    keys {
        n {
            type = null
            optional = true
            default ~
        }
        a {
            type = any
            optional = true
            default ~
        }
        s {
            type = string
            optional = true
        }
        one {
            type = kindUnion
            string {
                type = string
            }
            null {
                type = null
            }
            optional = true
        }
        list {
            type = array
            optional = true
            items {
                type = null
            }
            unique = true
        }
        members {
            type = array
            optional = true
            items {
                type = map
                keys {
                    id {
                        type = null
                        optional = true
                    }
                }
            }
            uniqueKey = id
        }
    }
}
"#,
    );
    assert!(problem_triples(&schema, "n ~\na ~\none = x\ns = hi\n").is_empty());
    assert!(problem_triples(&schema, "one ~\n").is_empty());
    assert_eq!(problem_triples(&schema, "s ~\n"), vec!["WRONG_KIND /s 1"]);
    assert_eq!(
        problem_triples(&schema, "list [\n    ~\n    ~\n]"),
        vec!["DUPLICATE /list[1] 3"]
    );
    assert!(problem_triples(
        &schema,
        "members [\n    {\n        id ~\n    }\n    {\n    }\n]"
    )
    .is_empty());
    assert_eq!(
        problem_triples(
            &schema,
            "members [\n    {\n        id ~\n    }\n    {\n        id ~\n    }\n    {\n    }\n]"
        ),
        vec!["DUPLICATE /members[1] 5"]
    );

    let present = must_parse("n ~\n");
    let filled = schema.apply_defaults(&present).unwrap();
    let n = filled.get_member("n").unwrap();
    assert_eq!(n.kind(), Kind::Null);
    assert_eq!(n.line(), 1);
    let a = filled.get_member("a").unwrap();
    assert_eq!(a.kind(), Kind::Null);
    assert_eq!(a.line(), 0);
    assert_eq!(
        String::from_utf8(write(&filled).unwrap()).unwrap(),
        "n ~\na ~\n"
    );
    assert!(present.get_member("a").is_none());
}

#[test]
fn schema_invalid_documents_table() {
    let cases: &[(&str, &str, &str)] = &[
        ("root {\n    type = any\n}", "MISSING", "/riffleSchema"),
        ("riffleSchema = 2\nroot {\n    type = any\n}", "UNSUPPORTED_VERSION", "/riffleSchema"),
        ("riffleSchema = 0.1.0\nroot {\n    type = any\n}\nversion = 1", "UNKNOWN_KEY", "/version"),
        ("riffleSchema = 0.1.0\nroot {\n    type = string\n    minLength = -1\n}", "OUT_OF_RANGE", "/root/minLength"),
        ("riffleSchema = 0.1.0\nroot {\n    type = null\n}", "INVALID_ROOT", "/root"),
        ("riffleSchema = 0.1.0\nroot {\n    type = integer\n    minLength = 3\n}", "UNKNOWN_KEY", "/root/minLength"),
        ("riffleSchema = 0.1.0\nroot {\n    type = maps\n}", "NOT_ALLOWED", "/root/type"),
        ("riffleSchema = 0.1.0\nroot {\n    type = map\n    keyPattern = x\n}", "INVALID_CONSTRAINT", "/root"),
        ("riffleSchema = 0.1.0\nroot {\n    type = string\n    pattern = ([a-z]\n}", "INVALID_PATTERN", "/root/pattern"),
        ("riffleSchema = 0.1.0\ndefinitions {\n    unused {\n        type = any\n    }\n}\nroot {\n    type = map\n}", "UNUSED_DEFINITION", "/definitions/unused"),
        ("riffleSchema = 0.1.0\nroot {\n    type = integer\n    min = 1\n    max = 0\n}", "INVALID_CONSTRAINT", "/root"),
        ("riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = any\n            default = 1\n        }\n    }\n}", "INVALID_CONSTRAINT", "/root/keys/a"),
        ("riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = kindUnion\n            string {\n                type = string\n            }\n            null {\n                type = string\n            }\n        }\n    }\n}", "INVALID_CONSTRAINT", "/root/keys/a/null"),
        ("riffleSchema = 0.1.0\nroot {\n    type = string\n}", "INVALID_ROOT", "/root"),
        ("riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        s {\n            type = string\n            optional = true\n            default ~\n        }\n    }\n}", "INVALID_DEFAULT", "/root/keys/s/default"),
    ];
    for (text, category, path) in cases {
        match Schema::load(text.as_bytes()) {
            Ok(_) => panic!("schema should fail with {}", category),
            Err(RiffleError::Schema(se)) => {
                assert_eq!(se.problems.len(), 1, "{}: {:?}", category, se.problems);
                assert_eq!(se.problems[0].category, *category);
                assert_eq!(se.problems[0].path(), *path);
            }
            Err(other) => panic!("expected SchemaError, got {:?}", other),
        }
    }
}

#[test]
fn schema_member_of_null_rule_and_validation() {
    let bad_rule = r#"riffleSchema = 0.1.0
root {
    type = map
    keys {
        k {
            type = null
        }
        arr {
            type = array
            items {
                type = null
            }
        }
    }
    rules [
        {
            rule = memberOf
            key = k
            array = arr
        }
    ]
}
"#;
    match Schema::load(bad_rule.as_bytes()) {
        Err(RiffleError::Schema(se)) => {
            assert_eq!(se.problems.len(), 1);
            assert_eq!(se.problems[0].category, "INVALID_RULE");
            assert_eq!(se.problems[0].path(), "/root/rules[0]");
        }
        other => panic!("expected INVALID_RULE, got {:?}", other),
    }
    let member_of = must_schema(
        r#"riffleSchema = 0.1.0
root {
    type = map
    keys {
        k {
            type = string
            optional = true
        }
        arr {
            type = array
            optional = true
            items {
                type = string
            }
        }
    }
    rules [
        {
            rule = memberOf
            key = k
            array = arr
        }
    ]
}
"#,
    );
    assert_eq!(
        problem_triples(&member_of, "k ~\narr [\n    = x\n]\n"),
        vec!["WRONG_KIND /k 1", "RULE_VIOLATION /k 1"]
    );
    assert_eq!(
        problem_triples(&member_of, "k ~\narr [\n    ~\n]\n"),
        vec!["WRONG_KIND /k 1", "WRONG_KIND /arr[0] 3"]
    );
}

#[test]
fn schema_unique_decimal_and_empty_null_arrays() {
    let schema = must_schema(
        r#"riffleSchema = 0.1.0
root {
    type = map
    keys {
        values {
            type = array
            items {
                type = decimal
            }
            unique = true
        }
    }
}
"#,
    );
    assert_eq!(
        problem_triples(&schema, "values [\n    = 1\n    = 1.0\n]"),
        vec!["DUPLICATE /values[1] 3"]
    );
    assert!(problem_triples(&schema, "values [\n    = 1\n    = -0\n]").is_empty());
    let tree = map(vec![(
        "list",
        arr(vec![Value::string(""), Value::null(), Value::string("x")]),
    )]);
    let out = write(&tree).unwrap();
    assert_eq!(
        String::from_utf8(out.clone()).unwrap(),
        "list [\n    =\n    ~\n    = x\n]\n"
    );
    assert!(riffle::semantic_equal(
        &riffle::parse_one(&out).unwrap(),
        &tree
    ));
}

#[test]
fn schema_deep_recursive_validation_and_defaults() {
    let schema = must_schema(
        r#"riffleSchema = 0.1.0
definitions {
    tree {
        type = map
        keys {
            name {
                type = string
            }
            tag {
                type = string
                optional = true
                default = leaf
            }
            children {
                type = array
                optional = true
                items {
                    type = ref
                    definition = tree
                }
            }
        }
    }
}
root {
    type = ref
    definition = tree
}
"#,
    );
    // Each level adds a map and an array; 1 + 2 * 127 = 255 stays within the portable limit.
    let depth = 127;
    let mut text = String::from("name = n\nchildren [\n");
    for _ in 0..depth {
        text.push_str("{\nname = n\nchildren [\n");
    }
    for _ in 0..depth {
        text.push_str("]\n}\n");
    }
    text.push_str("]\n");
    let doc = must_parse(&text);
    assert!(schema.validate(&doc).is_empty());
    let filled = schema.apply_defaults(&doc).unwrap();
    let mut node = filled.clone();
    for _ in 0..depth {
        assert_eq!(node.get_member("tag").unwrap().as_str().unwrap(), "leaf");
        let children = node.get_member("children").unwrap();
        let items = children.items();
        assert_eq!(items.len(), 1);
        node = items[0].clone();
    }
    let bad = must_parse(&(text + "extra = 1\n"));
    let problems = schema.validate(&bad);
    assert_eq!(problems.len(), 1);
    assert_eq!(problems[0].category, "UNKNOWN_KEY");

    // A tree built in code may be far deeper: validation still finishes without recursion, and a
    // filled result deeper than the limit is refused rather than returned.
    let leaf = Value::map(vec![
        ("name", Value::string("n")),
        ("children", Value::array(vec![])),
    ])
    .unwrap();
    // Building a tree in code copies each child, so keep this depth moderate.
    let mut deep = leaf.clone();
    for _ in 0..1000 {
        deep = Value::map(vec![
            ("name", Value::string("n")),
            ("children", Value::array(vec![deep])),
        ])
        .unwrap();
    }
    assert!(schema.validate(&deep).is_empty());
    match schema.apply_defaults(&deep) {
        Err(RiffleError::Write(e)) if e.category == "RESOURCE_LIMIT_EXCEEDED" => {}
        other => panic!("expected resource limit refusal, got {:?}", other),
    }
    match schema.apply_defaults_with_limit(&leaf, Some(257)) {
        Err(RiffleError::Configuration(_)) => {}
        other => panic!("expected configuration error, got {:?}", other),
    }
}

#[test]
fn schema_defaults_only_explicit_and_diagnostics_secrecy() {
    let schema = must_schema(SERVICE_SCHEMA);
    let doc = must_parse("name = gateway\n");
    assert!(schema.validate(&doc).is_empty());
    assert!(doc.get_member("port").is_none());
    let filled = schema.apply_defaults(&doc).unwrap();
    assert!(doc.get_member("port").is_none());
    assert_eq!(
        String::from_utf8(write(&filled).unwrap()).unwrap(),
        "name = gateway\nport = 8080\n"
    );

    let secret = "s3cr3t-value";
    let lowered = secret.replace('-', "_");
    let text = format!(
        "name = {}\nport = {}\nurl = {}\nenv {{\n    lower{} = {}\n}}\n",
        secret, secret, secret, lowered, secret
    );
    let problems = schema.validate(&must_parse(&text));
    assert!(!problems.is_empty());
    for p in problems {
        let rendered = p.to_string();
        assert!(!p.reason.contains(secret));
        assert!(!p.category.contains(secret));
        assert!(!rendered.contains(secret));
    }
}
