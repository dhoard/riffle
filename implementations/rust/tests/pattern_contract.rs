use riffle::{compile_pattern, PatternError};

#[test]
fn pattern_rejected_profile_table() {
    let rejected = [
        r"[\p{L}-z]",
        "[a-c-e]",
        "[]",
        "[^]",
        "[z-a]",
        "a**",
        "a*?",
        "a{2}{3}",
        "*a",
        "(*)",
        "a|*",
        "a{1001}",
        "a{0,1001}",
        "a{1001,}",
        "a{00001001}",
        "a{3,2}",
        "a{,3}",
        "a{}",
        "a{1",
        "(a",
        "a)",
        r"\d",
        r"\w",
        r"\s",
        r"\b",
        r"\A",
        r"\z",
        "(?:a)",
        "(?=a)",
        "a+?",
        "a++",
        r"\p{Cs}",
        r"\p{IsBasicLatin}",
        r"\p{L&}",
        r"\pL",
        r"\p{l}",
        "[[]",
        "a]",
        "a}",
        "{",
        r"\",
        "[a",
        "[a-",
        r"[\d]",
    ];
    for pattern in rejected {
        match compile_pattern(pattern) {
            Ok(_) => panic!("pattern {:?} should be rejected", pattern),
            Err(e) => assert!(!e.message.is_empty()),
        }
    }
}

#[test]
fn pattern_matching_profile_table() {
    let cases: Vec<(&str, Vec<&str>, Vec<String>)> = vec![
        ("a{01}", vec!["a"], vec!["".into(), "aa".into()]),
        ("a{2,3}", vec!["aa", "aaa"], vec!["a".into(), "aaaa".into()]),
        ("a{2,}", vec!["aa", "aaaaa"], vec!["a".into()]),
        ("a{0,1000}", vec!["", "PLACEHOLDER"], vec!["a".repeat(1001)]),
        (
            "https?://.+",
            vec!["http://x", "https://example.org"],
            vec!["ftp://x".into(), "http://".into()],
        ),
        (
            "[A-Z_][A-Z0-9_]*",
            vec!["STAGE", "_X1"],
            vec!["region".into(), "lower_key".into(), "".into()],
        ),
        (
            ".",
            vec!["a", "é", "\u{1F600}"],
            vec!["\n".into(), "\r".into(), "".into(), "ab".into()],
        ),
        ("[^a]", vec!["\n", "\r", "b"], vec!["a".into(), "".into()]),
        ("^abc$", vec!["abc"], vec!["xabc".into(), "abcx".into()]),
        (r"\$", vec!["$"], vec!["".into(), r"\$".into()]),
        ("[$]", vec!["$"], vec!["a".into()]),
        ("a|", vec!["a", ""], vec!["b".into()]),
        ("()", vec![""], vec!["a".into()]),
        ("[-]", vec!["-"], vec!["a".into()]),
        ("[--]", vec!["-"], vec!["a".into()]),
        ("[a-]", vec!["a", "-"], vec!["b".into()]),
        ("[^-a]", vec!["b"], vec!["-".into(), "a".into()]),
        (r"[\-\]\[]", vec!["-", "]", "["], vec!["a".into()]),
        ("[.]", vec!["."], vec!["a".into()]),
        ("[a^]", vec!["a", "^"], vec!["b".into()]),
        (r"\p{Lu}+", vec!["ABC", "É"], vec!["aBC".into(), "".into()]),
        (r"\P{L}", vec!["1", " "], vec!["a".into()]),
        (r"[\p{N}x]+", vec!["12x3"], vec!["y".into()]),
        (r"\n\r\t", vec!["\n\r\t"], vec!["nrt".into()]),
        (
            "(a|b)*c",
            vec!["c", "ababc"],
            vec!["abab".into(), "abcx".into()],
        ),
        ("a b", vec!["a b"], vec!["ab".into()]),
        ("(a*)*", vec!["", "aaa"], vec!["b".into()]),
        ("x(^a)?", vec!["x"], vec!["xa".into()]),
        ("^*a", vec!["a"], vec!["".into(), "^a".into()]),
        ("a$+", vec!["a"], vec!["".into(), "a$".into()]),
    ];
    let thousand = "a".repeat(1000);
    let mut cases = cases;
    cases[3].1[1] = thousand.as_str();
    for (pattern, matches, non_matches) in cases {
        let compiled = compile_pattern(pattern).unwrap_or_else(|e| panic!("{}: {}", pattern, e));
        for text in matches {
            assert!(
                compiled.full_match(text),
                "pattern {:?} should match {:?}",
                pattern,
                text
            );
        }
        for text in non_matches {
            assert!(
                !compiled.full_match(&text),
                "pattern {:?} should not match {:?}",
                pattern,
                text
            );
        }
    }
}

#[test]
fn pattern_limits() {
    assert!(compile_pattern("((a{1000}){1000}){1000}").is_err());
    let ok = format!("{}a{}", "(".repeat(100), ")".repeat(100));
    assert!(compile_pattern(&ok).is_ok());
    let deep = format!("{}a{}", "(".repeat(101), ")".repeat(101));
    let err: Result<_, PatternError> = compile_pattern(&deep);
    assert!(err.is_err());
}
