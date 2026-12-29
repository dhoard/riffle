//! Value introducers: source locations, single-line text forms, and a seeded round trip.

mod contract;

use contract::*;
use riffle::{parse_one as parse, semantic_equal, write_one as write, Value};

#[test]
fn value_locations_follow_the_introducer() {
    let doc = must_parse(
        "lit =   text\nempty =\nesc = \"x\"\nnil ~\nm {\n}\na [\n    ~\n]\nh < EOF\n    body\n    EOF\n",
    );
    for (path, want) in [
        ("/lit", (1, 9)),
        ("/empty", (2, 8)),
        ("/esc", (3, 7)),
        ("/nil", (4, 5)),
        ("/m", (5, 3)),
        ("/a", (7, 3)),
        ("/a[0]", (8, 5)),
        ("/h", (10, 3)),
    ] {
        let v = doc.get(path).unwrap();
        assert_eq!((v.line(), v.column()), want, "{}", path);
    }
}

#[test]
fn bare_and_quoted_single_line_forms() {
    let doc = must_parse("a = hello\nb = \"hello\"\nc = \"\"hello\"\"\nd = hello\"\ne = \"hello\n");
    assert!(semantic_equal(
        &doc.get("/a").unwrap(),
        &doc.get("/b").unwrap()
    ));
    assert_eq!(must_str(&doc, "/c"), "\"hello\"");
    assert_eq!(must_str(&doc, "/d"), "hello\"");
    assert_eq!(must_str(&doc, "/e"), "\"hello");
}

#[test]
fn paired_quotes_and_literal_backslashes() {
    expect_parse_error(br#"k "abc\""#, "MISSING_ENTRY_DELIMITER", 1);
    expect_parse_error(br#"k "a\"b" x"#, "MISSING_ENTRY_DELIMITER", 1);
    assert_eq!(must_str(&must_parse(r#"k = "abc\""#), "/k"), r"abc\");
    assert_eq!(must_str(&must_parse(r#"k = "a\"b""#), "/k"), r#"a\"b"#);
    assert_eq!(must_str(&must_parse(r#"k = "\\""#), "/k"), r"\\");
}

const ALPHABET: &[&str] = &[
    " ",
    "\t",
    "\"",
    "\\",
    "=",
    "~",
    "{",
    "}",
    "[",
    "]",
    "<",
    ">",
    "#",
    "/",
    ",",
    ":",
    ";",
    "'",
    "`",
    "$",
    "@",
    "a",
    "X",
    "0",
    "9",
    "\n",
    "\u{A0}",
    "\u{85}",
    "\u{2028}",
    "\u{E9}",
    "\u{1F600}",
];

/// A small deterministic generator, so the test needs no dependency.
struct Lcg(u64);

impl Lcg {
    fn below(&mut self, n: usize) -> usize {
        self.0 = self
            .0
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        ((self.0 >> 33) % n as u64) as usize
    }
}

fn random_text(rng: &mut Lcg) -> String {
    (0..rng.below(12))
        .map(|_| ALPHABET[rng.below(ALPHABET.len())])
        .collect()
}

fn random_value(rng: &mut Lcg, depth: usize) -> Value {
    if depth > 3 || rng.below(2) == 0 {
        if rng.below(10) == 0 {
            return Value::null();
        }
        return Value::string(random_text(rng));
    }
    if rng.below(2) == 0 {
        let items = (0..rng.below(4))
            .map(|_| random_value(rng, depth + 1))
            .collect();
        return arr(items);
    }
    random_map(rng, depth + 1)
}

fn random_map(rng: &mut Lcg, depth: usize) -> Value {
    let keys: Vec<String> = (0..rng.below(4)).map(|i| format!("k{}", i)).collect();
    let entries = keys
        .iter()
        .map(|k| (k.as_str(), random_value(rng, depth)))
        .collect();
    map(entries)
}

#[test]
fn seeded_round_trip_of_punctuation_heavy_trees() {
    let mut rng = Lcg(20261215);
    for case in 0..500 {
        let tree = random_map(&mut rng, 0);
        let out = write(&tree).unwrap();
        let reparsed = parse(&out).unwrap_or_else(|e| panic!("case {}: {}", case, e));
        assert!(semantic_equal(&reparsed, &tree), "case {}", case);
        assert_eq!(write(&reparsed).unwrap(), out, "case {}", case);
    }
}

#[test]
fn writer_refuses_unrepresentable_strings() {
    for text in [
        "a\rb",
        "a\u{1}b",
        "a\u{7F}b",
        "a\u{FEFF}b",
        "a\nb\rc",
        "a\nb\u{1}c",
    ] {
        let tree = map(vec![("k", Value::string(text))]);
        assert!(
            write(&tree).is_err(),
            "unrepresentable string {:?} was written",
            text
        );
    }
}
