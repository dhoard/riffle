mod contract;

use contract::*;
use riffle::{
    interpret_boolean, interpret_decimal, interpret_int64,
    parse_one_with_options as parse_with_options, write_one as write, write_one_text as write_text,
    write_one_with_options as write_with_options, Kind, ParseError, Path, RiffleError, Segment,
    Value,
};
use std::str;

const VALID_15_1: &str = r#"# blank string and literal strings
empty =
stringTrue = true
stringNull = null
stringTilde = ~
port = 8080
escapedPort = "8080"
quotedPort = ""8080""
literalAt = @scope/name

# key punctuation
# A quoted key is not valid: "dotted.key" = a=b is INVALID_KEY.
dotted.key = a=b
url = https://example.org/a#fragment
note = prod # primary

# explicit null and literal collections
nullable ~
emptyMap {
}
emptyArray [
]

# nested values and mixed array
complex {
    items [
        = text
        = 9000000000
        = 1.25
        ~
        {
            enabled = false
        }
        [
            = nested
        ]
    ]
}

# multiline heredoc
query < EOF
    SELECT *
      FROM users
    EOF

# block comment region: whole lines are ignored until the matching `#/`
/#
disabled = 1
#/
"#;

#[test]
fn spec_section_15_1_meanings_and_round_trip() {
    let doc = must_parse(VALID_15_1);
    assert_eq!(must_str(&doc, "/stringTrue"), "true");
    assert!(doc.get("/stringTrue").unwrap().as_bool().unwrap());
    assert_eq!(must_str(&doc, "/stringNull"), "null");
    let nullable = doc.get("/nullable").unwrap();
    assert_eq!(nullable.kind(), Kind::Null);
    assert!(nullable.as_null().is_ok());
    assert!(doc.exists("/nullable").unwrap());
    assert_eq!(must_str(&doc, "/empty"), "");
    assert_eq!(must_str(&doc, "/port"), "8080");
    assert_eq!(must_str(&doc, "/escapedPort"), "8080");
    assert_eq!(must_str(&doc, "/quotedPort"), "\"8080\"");
    assert_eq!(must_str(&doc, "/literalAt"), "@scope/name");
    assert_eq!(must_str(&doc, "/dotted.key"), "a=b");
    assert_eq!(must_str(&doc, "/note"), "prod # primary");
    assert_eq!(must_str(&doc, "/query"), "SELECT *\n  FROM users");
    expect_access_error(&doc.get("/disabled").unwrap_err(), "MISSING");
    assert_eq!(
        doc.get("/complex/items[1]").unwrap().as_i64().unwrap(),
        9_000_000_000
    );
    expect_access_error(
        &doc.get("/complex/items[1]").unwrap().as_i32().unwrap_err(),
        "OUT_OF_RANGE",
    );
    assert_eq!(
        doc.get("/complex/items[2]")
            .unwrap()
            .as_decimal()
            .unwrap()
            .to_string(),
        "125E-2"
    );
    assert_eq!(doc.get("/complex/items[3]").unwrap().kind(), Kind::Null);
    assert_eq!(must_str(&doc, "/complex/items[4]/enabled"), "false");
    assert_eq!(must_str(&doc, "/complex/items[5][0]"), "nested");

    let out = write(&doc).unwrap();
    let again = riffle::parse_one(&out).unwrap();
    assert!(riffle::semantic_equal(&doc, &again));
    let out2 = write(&again).unwrap();
    assert_eq!(out, out2);
    let text = str::from_utf8(&out).unwrap();
    assert!(!text.contains("\"dotted.key\""));
    assert!(text.contains("dotted.key = a=b\n"));
    for want in [
        "empty =\n",
        "nullable ~\n",
        "emptyMap {\n}\n",
        "emptyArray [\n]\n",
    ] {
        assert!(text.contains(want), "missing {:?}", want);
    }
}

#[test]
fn canonical_example_section_2() {
    let text = r#"schemaVersion = 1
provider = chatgpt
model = gpt-6-sol
transport = chatgpt-oauth
capabilities {
    tools = true
    streaming = true
    contextWindow = 272000
    maxOutputTokens = 128000
    reasoning [
        = none
        = low
        = medium
        = high
        = xhigh
        = max
    ]
    defaultReasoning = high
    tokenizer = heuristic
    replayRequirements [
        = chatgpt-oauth
    ]
}
options {
    chatgpt-oauth {
    }
}
"#;
    let out = write(&must_parse(text)).unwrap();
    assert_eq!(str::from_utf8(&out).unwrap(), text);
}

#[test]
fn depth_limit_examples() {
    match parse_with_options(b"a {\nb {\n}\n}\n", Some(1)) {
        Err(RiffleError::Parse(ParseError { category, line, .. })) => {
            assert_eq!(category, "RESOURCE_LIMIT_EXCEEDED");
            assert_eq!(line, 2);
        }
        other => panic!("expected depth error, got {:?}", other),
    }
    assert!(parse_with_options(b"a {\nb = x\n}\n", Some(1)).is_ok());
    assert!(parse_with_options(b"a {\n}\n", Some(1)).is_ok());
    assert!(parse_with_options(b"a [\n    {\n    }\n]\n", Some(2)).is_ok());
    match parse_with_options(b"a {\nb {\n}\n}\n", Some(1)).unwrap_err() {
        RiffleError::Parse(ParseError { line, .. }) => assert_eq!(line, 2),
        other => panic!("expected parse error, got {:?}", other),
    }
    assert!(parse_with_options(b"a = x\n", Some(0)).is_ok());
    for text in [&b"a {\n}\n"[..], &b"a [\n]\n"[..]] {
        match parse_with_options(text, Some(0)) {
            Err(RiffleError::Parse(ParseError { category, line, .. })) => {
                assert_eq!(category, "RESOURCE_LIMIT_EXCEEDED");
                assert_eq!(line, 1);
            }
            other => panic!("expected depth error for {:?}, got {:?}", text, other),
        }
    }
}

#[test]
fn empty_schema_defaults_count_toward_depth() {
    let schema_text = "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        value {\n            type = map\n            optional = true\n            default {\n            }\n        }\n    }\n}\n";
    let schema = riffle::Schema::load(schema_text.as_bytes()).unwrap();
    let document = must_parse("");
    assert!(schema.apply_defaults_with_limit(&document, Some(1)).is_ok());
    assert!(schema
        .apply_defaults_with_limit(&document, Some(0))
        .is_err());
}

#[test]
fn path_table_and_faults() {
    let valid: Vec<(&str, Vec<Segment>)> = vec![
        ("/", vec![]),
        (
            "/server/host",
            vec![Segment::Key("server".into()), Segment::Key("host".into())],
        ),
        ("/servers", vec![Segment::Key("servers".into())]),
        (
            "/servers[0]",
            vec![Segment::Key("servers".into()), Segment::Index(0)],
        ),
        (
            "/servers[0]/host",
            vec![
                Segment::Key("servers".into()),
                Segment::Index(0),
                Segment::Key("host".into()),
            ],
        ),
        (
            "/matrix[0][1]",
            vec![
                Segment::Key("matrix".into()),
                Segment::Index(0),
                Segment::Index(1),
            ],
        ),
        (
            "/schema.version",
            vec![Segment::Key("schema.version".into())],
        ),
        (
            "/settings/0",
            vec![Segment::Key("settings".into()), Segment::Key("0".into())],
        ),
        (
            "/settings[0]",
            vec![Segment::Key("settings".into()), Segment::Index(0)],
        ),
        ("/a..b", vec![Segment::Key("a..b".into())]),
    ];
    for (text, segments) in valid {
        let parsed = Path::parse(text).unwrap_or_else(|e| panic!("{}: {}", text, e));
        assert_eq!(parsed.segments(), segments.as_slice(), "{}", text);
        assert_eq!(parsed.render(), text);
    }
    let faults = [
        ("/a[2147483648]/b[01]", "OUT_OF_RANGE"),
        ("/a[01]/b[2147483648]", "INVALID_PATH"),
        ("", "INVALID_PATH"),
        ("/a/", "INVALID_PATH"),
        ("//a", "INVALID_PATH"),
        ("/a[-1]", "INVALID_PATH"),
        ("/a[+1]", "INVALID_PATH"),
        ("/a[1.0]", "INVALID_PATH"),
        ("/a[ 0 ]", "INVALID_PATH"),
        ("/server%20host", "INVALID_PATH"),
        ("/server/host?x=1", "INVALID_PATH"),
        ("/server/host#top", "INVALID_PATH"),
        ("/servers/*", "INVALID_PATH"),
        ("/.", "INVALID_PATH"),
        ("/..", "INVALID_PATH"),
    ];
    for (text, category) in faults {
        expect_access_error(&Path::parse(text).unwrap_err(), category);
    }
    assert!(Path::parse("/a[2147483647]").is_ok());
}

#[test]
fn wrong_kind_segment_and_diagnostic_paths() {
    let doc = must_parse("servers [\n    = a\n]\n");
    expect_access_error(&doc.get("/servers/0").unwrap_err(), "WRONG_KIND");
    expect_access_error(&doc.get("/servers[1]").unwrap_err(), "MISSING");
    assert_eq!(
        Path::from_segments(vec![Segment::Key("display name".into())]).render(),
        "/\"display name\""
    );
    assert_eq!(
        Path::from_segments(vec![Segment::Key("a/b".into())]).render(),
        "/\"a/b\""
    );
    assert_eq!(
        Path::from_segments(vec![Segment::Key("a[b]".into())]).render(),
        "/\"a[b]\""
    );
    assert_eq!(
        Path::from_segments(vec![Segment::Index(0)]).render(),
        "/[0]"
    );
}

#[test]
fn decimal_normal_form_and_rejections() {
    let valid = [
        ("1.50", "15E-1"),
        ("8080", "808E1"),
        ("1e3", "1E3"),
        ("0", "0E0"),
        ("-0", "0E0"),
        ("0.000e99", "0E0"),
        ("12.5e-3", "125E-4"),
        ("1", "1E0"),
        ("1.0", "1E0"),
        ("1.00", "1E0"),
        ("10e2147483647", "1E2147483648"),
        ("1e-2147483647", "1E-2147483647"),
        ("0e99999999999999999999", "0E0"),
    ];
    for (text, want) in valid {
        let d = interpret_decimal(text).unwrap_or_else(|e| panic!("{}: {}", text, e));
        assert_eq!(d.to_string(), want, "{}", text);
    }
    for text in [
        "+5", "1_000", ".5", "1.", "01", "NaN", "Infinity", " 1", "1 ", "0x10", "1e", "1e+",
    ] {
        expect_access_error(&interpret_decimal(text).unwrap_err(), "INVALID_FORMAT");
    }
    expect_access_error(
        &interpret_decimal("1e2147483649").unwrap_err(),
        "OUT_OF_RANGE",
    );
    expect_access_error(
        &interpret_decimal("1e-2147483648").unwrap_err(),
        "OUT_OF_RANGE",
    );
    let huge = format!("1e{}", "9".repeat(10000));
    expect_access_error(&interpret_decimal(&huge).unwrap_err(), "OUT_OF_RANGE");
}

#[test]
fn integer_bounds_and_formats() {
    assert_eq!(interpret_int64("-9223372036854775808").unwrap(), i64::MIN);
    assert_eq!(interpret_int64("9223372036854775807").unwrap(), i64::MAX);
    for text in ["9223372036854775808", "-9223372036854775809"] {
        expect_access_error(&interpret_int64(text).unwrap_err(), "OUT_OF_RANGE");
    }
    let fifty = "1".repeat(50);
    expect_access_error(&interpret_int64(&fifty).unwrap_err(), "OUT_OF_RANGE");
    assert_eq!(Value::string("-2147483648").as_i32().unwrap(), i32::MIN);
    for text in ["12.0", "+1", "01", "", "-", "1_0", "\u{0661}"] {
        expect_access_error(&interpret_int64(text).unwrap_err(), "INVALID_FORMAT");
    }
    assert!(!interpret_boolean("false").unwrap());
    for text in ["True", "yes", "1", "TRUE"] {
        expect_access_error(&interpret_boolean(text).unwrap_err(), "INVALID_FORMAT");
    }
}

#[test]
fn writer_forms_refusals_and_empty_document() {
    let tree = map(vec![
        ("a", Value::string("")),
        ("b", Value::string("\"")),
        ("c", Value::string("x\ny")),
        ("d", Value::string("#x")),
        ("e", Value::string("/#x")),
        ("f", Value::string(" lead")),
        ("g", Value::string("tab\there")),
        ("h", Value::string(" padded ")),
        ("i", Value::string("\"quoted\"")),
        ("j", Value::string("end\n")),
        ("k", Value::string("a\n\"\"\"\nb")),
        ("l", Value::string("  ")),
        (
            "m",
            arr(vec![
                Value::string("#c"),
                map(vec![]),
                arr(vec![]),
                Value::string("plain"),
            ]),
        ),
        ("n", Value::string("\u{2028}\u{0085}")),
        ("o", Value::null()),
    ]);
    let expected = concat!(
        "a =\n",
        "b = \"\n",
        "c < EOF\n    x\n    y\n    EOF\n",
        "d = #x\n",
        "e = /#x\n",
        "f = \" lead\"\n",
        "g = tab\there\n",
        "h = \" padded \"\n",
        "i = \"\"quoted\"\"\n",
        "j < EOF\n    end\n\n    EOF\n",
        "k < EOF\n    a\n    \"\"\"\n    b\n    EOF\n",
        "l = \"  \"\n",
        "m [\n    = #c\n    {\n    }\n    [\n    ]\n    = plain\n]\n",
        "n = \u{2028}\u{0085}\n",
        "o ~\n",
    );
    let out = write_text(&tree).unwrap();
    assert_eq!(out, expected);
    let again = riffle::parse_one(out.as_bytes()).unwrap();
    assert!(riffle::semantic_equal(&again, &tree));

    assert!(write(&arr(vec![Value::string("x")])).is_err());
    assert!(write(&map(vec![("bad key", Value::string("x"))])).is_err());
    assert!(write(&map(vec![("a", Value::string("x\0y"))])).is_err());
    for text in [
        "a\rb",
        "a\u{1}b",
        "a\u{7F}b",
        "a\u{FEFF}b",
        "a\nb\rc",
        "a\nb\u{1}c",
    ] {
        assert!(
            write(&map(vec![("a", Value::string(text))])).is_err(),
            "expected refusal for {:?}",
            text
        );
    }
    assert!(Value::map(vec![("a", Value::string("1")), ("a", Value::string("2"))]).is_err());
    let deep = map(vec![(
        "a",
        map(vec![("b", map(vec![("c", Value::string("x"))]))]),
    )]);
    assert!(write_with_options(&deep, Some(2)).is_ok());
    assert!(write_with_options(&deep, Some(1)).is_err());
    assert!(write_with_options(&map(vec![("a", map(vec![]))]), Some(1)).is_ok());
    assert!(write_with_options(&map(vec![("a", map(vec![]))]), Some(0)).is_err());
    let nested_empty = map(vec![("a", map(vec![("b", map(vec![]))]))]);
    assert!(write_with_options(&nested_empty, Some(2)).is_ok());
    assert!(write_with_options(&nested_empty, Some(1)).is_err());
    for text in ["", "# only a comment\n\n"] {
        let out = write(&must_parse(text)).unwrap();
        assert!(out.is_empty());
    }
}

#[test]
fn parser_error_contract_table() {
    let cases: &[(&str, &str, usize)] = &[
        ("k", "MISSING_ENTRY_DELIMITER", 1),
        ("k value", "MISSING_ENTRY_DELIMITER", 1),
        ("k \"\"\"", "MISSING_ENTRY_DELIMITER", 1),
        ("\"k\" text = c", "INVALID_KEY", 1),
        ("\"\"\" : x", "MISSING_ENTRY_DELIMITER", 1),
        ("a b = c", "INVALID_KEY", 1),
        ("a b {", "INVALID_KEY", 1),
        ("\"a b\" []", "INVALID_KEY", 1),
        ("= text", "INVALID_KEY", 1),
        ("{}", "INVALID_KEY", 1),
        ("[]", "INVALID_KEY", 1),
        ("@int 1 = a", "INVALID_KEY", 1),
        ("a.b = x\n\"a.b\" = y", "INVALID_KEY", 2),
        ("k= value", "MISSING_ENTRY_DELIMITER", 1),
        ("k=~", "MISSING_ENTRY_DELIMITER", 1),
        ("k~", "MISSING_ENTRY_DELIMITER", 1),
        ("k{", "MISSING_ENTRY_DELIMITER", 1),
        ("k[", "MISSING_ENTRY_DELIMITER", 1),
        ("k< EOF", "MISSING_ENTRY_DELIMITER", 1),
        ("k\"text\"", "MISSING_ENTRY_DELIMITER", 1),
        ("\"text\"", "MISSING_ENTRY_DELIMITER", 1),
        ("< EOF", "INVALID_KEY", 1),
        ("~", "INVALID_KEY", 1),
        ("x =~", "INVALID_VALUE", 1),
        ("x ={\n}", "INVALID_VALUE", 1),
        ("x =[\n]", "INVALID_VALUE", 1),
        ("x =< EOF\n    a\n    EOF", "INVALID_VALUE", 1),
        ("x <EOF\n    a\n    EOF", "INVALID_VALUE", 1),
        ("x << EOF\n    a\n    EOF", "INVALID_VALUE", 1),
        ("x [\n    =~\n]", "INVALID_VALUE", 2),
        ("x [\n    foo\n]", "INVALID_VALUE", 2),
        ("x [\n    name = value\n]", "INVALID_VALUE", 2),
        ("x \"He said \"hi\"\"", "MISSING_ENTRY_DELIMITER", 1),
        ("x \"a\" \"b\"", "MISSING_ENTRY_DELIMITER", 1),
        ("x \"abc\\\"", "MISSING_ENTRY_DELIMITER", 1),
        ("x ~~", "TRAILING_TOKENS", 1),
        ("\"key\"= value", "INVALID_KEY", 1),
        ("x =foo", "INVALID_VALUE", 1),
        ("x =+", "INVALID_VALUE", 1),
        ("x =<<EOF", "INVALID_VALUE", 1),
        ("x =<< EOF\n    body\n    EOF", "INVALID_VALUE", 1),
        ("x ==", "INVALID_VALUE", 1),
        ("x =\"text\"", "INVALID_VALUE", 1),
        ("x =}", "INVALID_VALUE", 1),
        ("x =]", "INVALID_VALUE", 1),
        ("x { a = b }", "TRAILING_TOKENS", 1),
        ("x [ = a ]", "TRAILING_TOKENS", 1),
        ("x { }", "TRAILING_TOKENS", 1),
        ("x [ ]", "TRAILING_TOKENS", 1),
        ("x {}", "TRAILING_TOKENS", 1),
        ("x []", "TRAILING_TOKENS", 1),
        ("x {} y = 2", "TRAILING_TOKENS", 1),
        ("x {} # comment", "TRAILING_TOKENS", 1),
        ("x [\n    {}\n]", "TRAILING_TOKENS", 2),
        ("x \"a\" # comment", "MISSING_ENTRY_DELIMITER", 1),
        ("x ~ # note", "TRAILING_TOKENS", 1),
        ("x ~x", "TRAILING_TOKENS", 1),
        ("x {} extra", "TRAILING_TOKENS", 1),
        ("x []x", "TRAILING_TOKENS", 1),
        ("x <", "INVALID_VALUE", 1),
        ("x < 1EOF", "INVALID_VALUE", 1),
        ("x < \"EOF\"", "INVALID_VALUE", 1),
        ("x < A-B", "INVALID_VALUE", 1),
        ("x < -EOF", "INVALID_VALUE", 1),
        ("x < EOF extra", "TRAILING_TOKENS", 1),
        ("x < EOF # note", "TRAILING_TOKENS", 1),
        ("x < EOF\n  text", "UNTERMINATED_STRING", 1),
        ("x < EOF\ntext\n  EOF", "INVALID_INDENTATION", 2),
        ("x < EOF\n  a\n  EOF\u{00A0}", "UNTERMINATED_STRING", 1),
        ("x : value", "MISSING_ENTRY_DELIMITER", 1),
        ("x : {", "INVALID_KEY", 1),
        ("x : [", "INVALID_KEY", 1),
        ("x : value = y", "INVALID_KEY", 1),
        ("x [\n  = 1\n}", "MISMATCHED_CLOSER", 3),
        ("}", "UNEXPECTED_CLOSER", 1),
        ("} x", "UNEXPECTED_CLOSER", 1),
        ("x [\n  } x\n]", "MISMATCHED_CLOSER", 2),
        ("x {\n  y [\n", "UNCLOSED_COLLECTION", 2),
        ("x {", "UNCLOSED_COLLECTION", 1),
        ("x = a\nx = b", "DUPLICATE_KEY", 2),
        ("x = first\nx {", "DUPLICATE_KEY", 2),
        ("foo bar", "MISSING_ENTRY_DELIMITER", 1),
        ("\"display name\" = a", "INVALID_KEY", 1),
        ("\"\" = a", "INVALID_KEY", 1),
        ("\".hidden\" = a", "INVALID_KEY", 1),
        ("x \"abc", "MISSING_ENTRY_DELIMITER", 1),
        ("x \"bad\\q\"", "MISSING_ENTRY_DELIMITER", 1),
        ("x \"\\u0000\"", "MISSING_ENTRY_DELIMITER", 1),
        ("x {\n y = z", "UNCLOSED_COLLECTION", 1),
        ("/#\n x = y", "UNCLOSED_COMMENT", 1),
        ("/#\n/#\n#/", "UNCLOSED_COMMENT", 1),
        ("x = a\u{0001}b", "INVALID_CHARACTER", 1),
        ("x \"a\\q\" junk", "MISSING_ENTRY_DELIMITER", 1),
        ("x [\n    \"hello\"\n]", "INVALID_VALUE", 2),
        ("x = a\nx =@bad", "DUPLICATE_KEY", 2),
        ("# a\u{FEFF}b", "INVALID_CHARACTER", 1),
        ("// comment", "MISSING_ENTRY_DELIMITER", 1),
        ("/* comment */", "MISSING_ENTRY_DELIMITER", 1),
    ];
    for (text, category, line) in cases {
        expect_parse_error(text.as_bytes(), category, *line);
    }
    expect_parse_error(b"k {\nserver {\n\xff\n", "INVALID_UTF8", 3);
    expect_parse_error(b"x = 1\ry = 2\n", "INVALID_LINE_ENDING", 1);
    expect_parse_error("x = 1\n\u{FEFF}y = 2\n".as_bytes(), "INVALID_CHARACTER", 2);
}

#[test]
fn diagnostics_do_not_echo_legacy_fragments() {
    assert_eq!(must_str(&must_parse("k = \"\"{}\"\""), "/k"), "\"{}\"");
    assert_eq!(must_str(&must_parse("k = \"{}\""), "/k"), "{}");
    for (text, category) in [
        ("k {secret}", "TRAILING_TOKENS"),
        ("k =xsecret", "INVALID_VALUE"),
        ("k \"secret", "MISSING_ENTRY_DELIMITER"),
        ("k \"s\\qsecret\"", "MISSING_ENTRY_DELIMITER"),
        ("k \"a\" secret", "MISSING_ENTRY_DELIMITER"),
        ("k ~secret", "TRAILING_TOKENS"),
        ("k < secret-x", "INVALID_VALUE"),
        ("k =< secret", "INVALID_VALUE"),
        ("k = se\u{0001}cret", "INVALID_CHARACTER"),
    ] {
        let err = riffle::parse(text.as_bytes()).unwrap_err();
        assert_eq!(err.category, category);
        assert!(
            !err.reason.contains("secret"),
            "reason leaks input: {}",
            err.reason
        );
    }
}

#[test]
fn named_collections_and_locations() {
    let text = "server {\n    host = localhost\n    tls {\n    }\n    protocols [\n        = http\n        = https\n    ]\n}\noptions {\n}\nplugins [\n]\nquoted.items [\n]\nvalues [\n    = name = value\n    = server {\n    = items []\n    = \"\"{}\"\"\n    = \"{}\"\n    {\n    }\n]\n";
    let doc = must_parse(text);
    assert_eq!(must_str(&doc, "/server/host"), "localhost");
    assert_eq!(must_str(&doc, "/server/protocols[1]"), "https");
    assert_eq!(doc.get("/server/tls").unwrap().len(), 0);
    assert_eq!(doc.get("/options").unwrap().len(), 0);
    assert_eq!(doc.get("/plugins").unwrap().len(), 0);
    assert_eq!(doc.get("/quoted.items").unwrap().len(), 0);
    let expected = [
        ("/values[0]", "name = value"),
        ("/values[1]", "server {"),
        ("/values[2]", "items []"),
        ("/values[3]", "\"{}\""),
        ("/values[4]", "{}"),
    ];
    for (path, want) in expected {
        assert_eq!(must_str(&doc, path), want);
    }
    let out = write(&doc).unwrap();
    let reparsed = riffle::parse_one(&out).unwrap();
    assert!(riffle::semantic_equal(&reparsed, &doc));
    let text = str::from_utf8(&out).unwrap();
    assert!(!text.contains(" : {") && !text.contains(" : ["));

    let located =
        must_parse("server {\n    host = localhost\n}\nitems [\n]\nscalar = prefix { x = y }\n");
    let server = located.get("/server").unwrap();
    assert_eq!((server.line(), server.column()), (1, 8));
    let host = located.get("/server/host").unwrap();
    assert_eq!((host.line(), host.column()), (2, 12));
    let items = located.get("/items").unwrap();
    assert_eq!((items.line(), items.column()), (4, 7));
    assert_eq!(must_str(&located, "/scalar"), "prefix { x = y }");
}

#[test]
fn writer_canonical_named_collections() {
    let tree = map(vec![
        ("m", map(vec![("k", Value::string("v"))])),
        ("a", arr(vec![Value::string("x")])),
        ("em", map(vec![])),
        ("ea", arr(vec![])),
    ]);
    let out = write(&tree).unwrap();
    assert_eq!(
        str::from_utf8(&out).unwrap(),
        "m {\n    k = v\n}\na [\n    = x\n]\nem {\n}\nea [\n]\n"
    );
    let reparsed = riffle::parse_one(&out).unwrap();
    assert!(riffle::semantic_equal(&reparsed, &tree));
}
