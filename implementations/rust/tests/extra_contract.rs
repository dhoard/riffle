mod contract;

use contract::*;
use riffle::{
    parse as stream_parse, parse_one as parse, semantic_equal, tree_depth, write as stream_write,
    write_one as write, ParseError, RiffleError, Schema, Value,
};

#[test]
fn unicode_escapes_bom_and_line_endings() {
    let doc = must_parse("quoted \"\\uD83D\\uDE00 \\uFEFF \\n\\r\\t\\b\\f\\\"\\\\\"\n");
    assert_eq!(
        must_str(&doc, "/quoted"),
        "\u{1F600} \u{FEFF} \n\r\t\u{0008}\u{000C}\"\\"
    );
    for text in [
        r#"x "\uD800""#,
        r#"x "\uDC00""#,
        r#"x "\uD800x""#,
        r#"x "\uD800\u0041""#,
    ] {
        expect_parse_error(text.as_bytes(), "INVALID_ESCAPE", 1);
    }
    expect_parse_error("x \"a\u{FEFF}b\"\n".as_bytes(), "INVALID_CHARACTER", 1);
    expect_parse_error("x \"a\u{0001}b\"\n".as_bytes(), "INVALID_CHARACTER", 1);
    let crlf = must_parse("\u{FEFF}a = x\r\nb [\r\n    = y\r\n]\r\n");
    let lf = must_parse("a = x\nb [\n    = y\n]\n");
    assert!(semantic_equal(&crlf, &lf));
    expect_parse_error(b"a = x\rb = y\n", "INVALID_LINE_ENDING", 1);
}

#[test]
fn comments_whitespace_quoted_values_and_heredoc_indent() {
    let doc = must_parse("/#\nouter\n/#\ninner\n#/\n#/ text after closer keeps it open\n#/\na = 1\n# a comment line\nb = x # data\nc = // not a comment\nd = /* not a comment */\n");
    assert_eq!(must_str(&doc, "/b"), "x # data");
    assert_eq!(must_str(&doc, "/c"), "// not a comment");
    assert_eq!(must_str(&doc, "/d"), "/* not a comment */");
    expect_parse_error(b"/#\n/#\n#/\n", "UNCLOSED_COMMENT", 1);
    expect_parse_error(b"a = x\tb\n", "INVALID_CHARACTER", 1);
    assert_eq!(
        must_str(&must_parse("q \"He said \\\"hello\\\"\"\n"), "/q"),
        "He said \"hello\""
    );
    expect_parse_error(b"q \"abc\" trailing\n", "TRAILING_TOKENS", 1);
    assert_eq!(
        must_str(&must_parse("spaced = \t  padded value\t \n"), "/spaced"),
        "padded value"
    );

    let heredoc = must_parse("a < EOF\n    EOF1\n      deeper\n    EOF\nb <\tTab\n\ttabbed body\n\tTab\nc < EOF\n    line with trailing   \n\n    EOF\n");
    assert_eq!(must_str(&heredoc, "/a"), "EOF1\n  deeper");
    assert_eq!(must_str(&heredoc, "/b"), "tabbed body");
    assert_eq!(must_str(&heredoc, "/c"), "line with trailing   \n");
    expect_parse_error(b"a < EOF\n  short\n    EOF\n", "INVALID_INDENTATION", 2);
    expect_parse_error(
        b"a < EOF\n    body\n    EOF extra\n",
        "UNTERMINATED_STRING",
        1,
    );
    expect_parse_error(b"a < EOF\n    body\x01\n    EOF\n", "INVALID_CHARACTER", 2);
    expect_parse_error(b"a =<<EOF\n", "INVALID_VALUE", 1);
    expect_parse_error(b"a =<< EOF\n    body\n    EOF\n", "INVALID_VALUE", 1);
    expect_parse_error(b"a =< EOF\n    body\n    EOF\n", "INVALID_VALUE", 1);
    expect_parse_error(b"a <EOF\n    body\n    EOF\n", "INVALID_VALUE", 1);
    expect_parse_error(b"a << EOF\n    body\n    EOF\n", "INVALID_VALUE", 1);
}

#[test]
fn tree_depth_and_map_order_semantics() {
    let cases = [
        ("", 0usize),
        ("a {\n}\n", 1),
        ("a [\n]\n", 1),
        ("a {\nb = 1\n}\n", 1),
        ("a {\nb {\nc = 1\n}\n}\n", 2),
        ("a {\n    b {\n    }\n}\n", 2),
        ("a [\n    {\n    }\n]\n", 2),
        (
            "a [\n    {\n        b [\n            = x\n        ]\n    }\n]\n",
            3,
        ),
    ];
    for (text, depth) in cases {
        assert_eq!(tree_depth(&must_parse(text)), depth, "depth of {:?}", text);
    }
    let a = map(vec![("a", Value::string("1")), ("b", Value::string("2"))]);
    let b = map(vec![("b", Value::string("2")), ("a", Value::string("1"))]);
    assert!(semantic_equal(&a, &b));
    let out_a = write(&a).unwrap();
    let out_b = write(&b).unwrap();
    assert_ne!(out_a, out_b);
    let oa = parse(&out_a).unwrap();
    let ob = parse(&out_b).unwrap();
    assert!(semantic_equal(&oa, &ob));
}

#[test]
fn schema_rules_and_invalid_combinations() {
    let base = |rules: &str| {
        format!(
            "riffleSchema = 0.1.0\nroot {{\n    type = map\n    keys {{\n        a {{\n            type = string\n            optional = true\n        }}\n        b {{\n            type = string\n            optional = true\n        }}\n        c {{\n            type = string\n            optional = true\n        }}\n    }}\n    rules [\n{}\n    ]\n}}\n",
            rules
        )
    };
    let rule_block = |body: &str| {
        let indented = body
            .lines()
            .map(|l| {
                format!(
                    "        {{\n{}        }}",
                    l.lines()
                        .map(|x| format!("            {}\n", x))
                        .collect::<String>()
                )
            })
            .collect::<String>();
        indented
    };
    let _ = rule_block;
    let make_rule = |rule: &str| {
        let lines: String = rule
            .lines()
            .map(|l| format!("            {}\n", l))
            .collect();
        format!("        {{\n{}        }}", lines)
    };
    let cases: Vec<(String, Vec<&str>, Vec<&str>)> = vec![
        (
            "rule = exactlyOne\nkeys [\n = a\n = b\n]".to_string(),
            vec!["a = 1"],
            vec!["", "a = 1\nb = 2"],
        ),
        (
            "rule = atMostOne\nkeys [\n = a\n = b\n]".to_string(),
            vec!["", "a = 1"],
            vec!["a = 1\nb = 2"],
        ),
        (
            "rule = allOrNone\nkeys [\n = a\n = b\n]".to_string(),
            vec!["", "a = 1\nb = 2"],
            vec!["a = 1"],
        ),
        (
            "rule = requires\nkey = a\nkeys [\n = b\n = c\n]".to_string(),
            vec!["", "a = 1\nb = 2\nc = 3"],
            vec!["a = 1\nb = 2"],
        ),
    ];
    for (rule, valid, invalid) in cases {
        let text = base(&make_rule(&rule));
        let schema = must_schema(&text);
        for input in valid {
            assert!(
                schema.validate(&must_parse(input)).is_empty(),
                "rule {:?} valid {:?}",
                rule,
                input
            );
        }
        for input in invalid {
            let problems = schema.validate(&must_parse(input));
            assert_eq!(problems.len(), 1, "rule {:?} input {:?}", rule, input);
            assert_eq!(problems[0].category, "RULE_VIOLATION");
            assert_eq!(problems[0].path(), "/");
        }
    }
    let invalid_schemas: Vec<(String, &str, &str)> = vec![
        (
            base(&make_rule("rule = exactlyOne\nkeys [\n = a\n]")),
            "INVALID_RULE",
            "/root/rules[0]",
        ),
        (
            base(&make_rule("rule = atMostOne\nkeys [\n = a\n]")),
            "INVALID_RULE",
            "/root/rules[0]",
        ),
        (
            base(&make_rule("rule = requires\nkey = a\nkeys [\n = z\n]")),
            "INVALID_RULE",
            "/root/rules[0]",
        ),
        (
            "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = string\n            values [\n                = x\n            ]\n            notBlank = true\n        }\n    }\n}\n".to_string(),
            "INVALID_CONSTRAINT",
            "/root/keys/a",
        ),
        (
            "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = string\n            values [\n                = x\n                \"x\"\n            ]\n        }\n    }\n}\n".to_string(),
            "INVALID_CONSTRAINT",
            "/root/keys/a",
        ),
        (
            "riffleSchema = 0.1.0\nroot {\n    type = integer\n    minExclusive = true\n}\n".to_string(),
            "UNKNOWN_KEY",
            "/root/minExclusive",
        ),
        (
            "riffleSchema = 0.1.0\nroot {\n    type = decimal\n    min = 1\n    max = 1\n    minExclusive = true\n}\n".to_string(),
            "INVALID_CONSTRAINT",
            "/root",
        ),
        (
            "riffleSchema = 0.1.0\nroot {\n    type = array\n    unique = true\n    uniqueKey = x\n    items {\n        type = any\n    }\n}\n".to_string(),
            "INVALID_CONSTRAINT",
            "/root",
        ),
    ];
    for (text, category, path) in invalid_schemas {
        match Schema::load(text.as_bytes()) {
            Err(RiffleError::Schema(se)) => {
                assert!(
                    se.problems
                        .iter()
                        .any(|p| p.category == category && p.path() == path),
                    "expected {} at {}, got {:?}",
                    category,
                    path,
                    se.problems
                );
            }
            other => panic!("expected SchemaError {}, got {:?}", category, other),
        }
    }
}

#[test]
fn schema_references_cycles_and_defaults_through_refs() {
    let cyclic = r#"riffleSchema = 0.1.0
definitions {
    a {
        type = ref
        definition = b
    }
    b {
        type = ref
        definition = a
    }
}
root {
    type = map
    keys {
        loop {
            type = ref
            definition = a
            optional = true
        }
    }
}
"#;
    match Schema::load(cyclic.as_bytes()) {
        Err(RiffleError::Schema(se)) => {
            assert_eq!(se.problems[0].category, "CIRCULAR_DEFINITION");
        }
        other => panic!("expected CIRCULAR_DEFINITION, got {:?}", other),
    }
    let unknown = "riffleSchema = 0.1.0\nroot {\n    type = ref\n    definition = missing\n}\n";
    match Schema::load(unknown.as_bytes()) {
        Err(RiffleError::Schema(se)) => {
            assert_eq!(se.problems[0].category, "UNKNOWN_DEFINITION");
            assert_eq!(se.problems[0].path(), "/root/type");
        }
        other => panic!("expected UNKNOWN_DEFINITION, got {:?}", other),
    }
    let schema = must_schema(
        r#"riffleSchema = 0.1.0
definitions {
    item {
        type = map
        keys {
            name {
                type = string
            }
            tags {
                type = array
                optional = true
                default [
                    = default-tag
                ]
                items {
                    type = string
                }
            }
        }
    }
}
root {
    type = map
    keys {
        item {
            type = ref
            definition = item
            optional = true
            default {
                name = fallback
            }
        }
        choice {
            type = kindUnion
            string {
                type = string
            }
            null {
                type = null
            }
            optional = true
            default = text-default
        }
    }
}
"#,
    );
    let input = must_parse("choice ~\n");
    let filled = schema.apply_defaults(&input).unwrap();
    let out = write(&filled).unwrap();
    assert_eq!(
        String::from_utf8(out).unwrap(),
        "choice ~\nitem {\n    name = fallback\n    tags [\n        = default-tag\n    ]\n}\n"
    );
    assert!(input.get_member("item").is_none());
    let invalid = must_parse("item {\n    name = x\n    tags [\n        ~\n    ]\n}\n");
    match schema.apply_defaults(&invalid) {
        Err(RiffleError::Validation(ve)) => assert!(!ve.problems.is_empty()),
        other => panic!("expected ValidationError, got {:?}", other),
    }
}

#[test]
fn parser_deterministic_fuzz_round_trip() {
    let seeds = [
        "a = value\nlist [\n    = one\n    {\n        k = v\n    }\n]\ntext < EOF\n    body\n    EOF\n",
        "# comment\n/##/\nx \"a\\nb\"\ny ~\nz {\n}\n",
    ];
    let alphabet: &[u8] = b"abcxyz0123 ~{}[]<>\"'#/\\\n\r\t\x00\x01\x7f\xff.:-+@";
    let mut state: u64 = 0x9E37_79B9_7F4A_7C15;
    let mut next = || -> u64 {
        state ^= state << 7;
        state ^= state >> 9;
        state ^= state << 8;
        state
    };
    for iteration in 0..300usize {
        let mut data = seeds[iteration % seeds.len()].as_bytes().to_vec();
        for _ in 0..3 {
            let op = next() % 5;
            if data.is_empty() {
                data.push(b'a');
            }
            let pos = (next() as usize) % data.len();
            match op {
                0 => {
                    data.remove(pos);
                }
                1 => {
                    let ch = alphabet[(next() as usize) % alphabet.len()];
                    data.insert(pos, ch);
                }
                2 => {
                    data[pos] = alphabet[(next() as usize) % alphabet.len()];
                }
                3 => {
                    data.truncate(pos);
                }
                _ => {
                    if data.len() > 1 {
                        let j = (next() as usize) % data.len();
                        data.swap(pos, j);
                    }
                }
            }
        }
        match stream_parse(&data) {
            Err(ParseError { category, line, .. }) => {
                assert!(!category.is_empty());
                assert!(line >= 1);
            }
            Ok(docs) => {
                let out = stream_write(&docs)
                    .unwrap_or_else(|e| panic!("write failed for {:?}: {}", data, e));
                let reparsed = stream_parse(&out)
                    .unwrap_or_else(|e| panic!("reparse failed for {:?}: {}", data, e));
                assert_eq!(
                    docs.len(),
                    reparsed.len(),
                    "document count changed for {:?}",
                    data
                );
                for (doc, again) in docs.iter().zip(reparsed.iter()) {
                    assert!(
                        semantic_equal(doc, again),
                        "round trip failed for {:?}",
                        data
                    );
                }
                let again = stream_write(&reparsed).unwrap();
                assert_eq!(out, again, "write not idempotent for {:?}", data);
            }
        }
    }
}
