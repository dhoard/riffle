"""Tests taken from the text of LANGUAGE_SPEC.md and SCHEMA_SPEC.md (not from fixtures)."""

import os
import sys

import pytest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from riffle import (  # noqa: E402
    Arr,
    Map,
    RiffleAccessError,
    RiffleParseError,
    RiffleSchemaError,
    RiffleWriteError,
    Str,
    as_boolean,
    as_decimal,
    as_int32,
    as_int64,
    get,
    load_schema,
    parse,
    parse_path,
    render_path,
    semantic_equal,
    write,
    META_SCHEMA_TEXT,
)

# ---------------------------------------------------------------------------- language §15.1

VALID_15_1 = '''# blank string and literal strings
empty :
stringTrue : true
stringNull : null
stringTilde : ~
port : 8080
quotedPort : "8080"
literalAt : "@scope/name"

# quoted key spelling and punctuation
"dotted.key" : a=b
url : https://example.org/a#fragment
note : prod # primary

# empty collections
emptyMap {}
emptyArray []

# nested values and mixed array
complex {
    items [
        text
        9000000000
        1.25
        {
            enabled : false
        }
        [
            nested
        ]
    ]
}

# multiline raw block
query : """
    SELECT *
      FROM users
    """

# block comment region: whole lines are ignored until the matching `#/`
/#
disabled : 1
#/
'''


def test_15_1_meanings():
    doc = parse(VALID_15_1)
    assert get(doc, "/stringTrue").text == "true"
    assert as_boolean(get(doc, "/stringTrue")) is True
    assert get(doc, "/stringNull").text == "null"
    assert get(doc, "/empty").text == ""
    assert get(doc, "/port").text == get(doc, "/quotedPort").text == "8080"
    assert get(doc, "/dotted.key").text == "a=b"
    assert get(doc, "/note").text == "prod # primary"
    assert get(doc, "/query").text == "SELECT *\n  FROM users"
    with pytest.raises(RiffleAccessError) as exc:
        get(doc, "/disabled")
    assert exc.value.category == "MISSING"
    assert as_int64(get(doc, "/complex/items[1]")) == 9000000000
    with pytest.raises(RiffleAccessError) as exc:
        as_int32(get(doc, "/complex/items[1]"))
    assert exc.value.category == "OUT_OF_RANGE"
    assert str(as_decimal(get(doc, "/complex/items[2]"))) == "125E-2"
    assert get(doc, "/complex/items[3]/enabled").text == "false"
    assert get(doc, "/complex/items[4][0]").text == "nested"


def test_15_1_round_trip():
    doc = parse(VALID_15_1)
    out = write(doc)
    again = parse(out)
    assert semantic_equal(doc, again)
    assert write(again) == out
    assert b'"dotted.key"' not in out and b"dotted.key : a=b\n" in out
    assert b'empty : ""\n' in out


def test_canonical_example_section_2():
    text = '''schemaVersion : 1
provider : chatgpt
model : gpt-6-sol
transport : chatgpt-oauth
capabilities {
    tools : true
    streaming : true
    contextWindow : 272000
    maxOutputTokens : 128000
    reasoning [
        none
        low
        medium
        high
        xhigh
        max
    ]
    defaultReasoning : high
    tokenizer : heuristic
    replayRequirements [
        chatgpt-oauth
    ]
}
options {
    chatgpt-oauth {}
}
'''
    assert write(parse(text)).decode() == text


# ---------------------------------------------------------------------------- language §12


def test_depth_limit_examples():
    with pytest.raises(RiffleParseError) as exc:
        parse("a {\nb {\n}\n}", max_depth=1)
    assert (exc.value.category, exc.value.line) == ("RESOURCE_LIMIT_EXCEEDED", 2)
    parse("a {\nb {}\n}", max_depth=1)


def test_deep_nesting_without_recursion():
    # Canonical output is quadratic in depth (four spaces per level), so parse a much deeper
    # unindented document than the one that is written back.
    deep = 200000
    parse("a [\n" + "[\n" * deep + "x\n" + "]\n" * deep + "]\n")
    depth = 3000
    text = "a [\n" + "[\n" * depth + "x\n" + "]\n" * depth + "]\n"
    doc = parse(text)
    out = write(doc)
    assert semantic_equal(parse(out), doc)


# ---------------------------------------------------------------------------- language §10.1

PATHS = [
    ("/", []),
    ("/server/host", ["server", "host"]),
    ("/servers", ["servers"]),
    ("/servers[0]", ["servers", 0]),
    ("/servers[0]/host", ["servers", 0, "host"]),
    ("/matrix[0][1]", ["matrix", 0, 1]),
    ("/schema.version", ["schema.version"]),
    ("/settings/0", ["settings", "0"]),
    ("/settings[0]", ["settings", 0]),
    ("/a..b", ["a..b"]),
]


@pytest.mark.parametrize("text,segments", PATHS)
def test_path_table(text, segments):
    assert parse_path(text) == segments
    assert render_path(segments) == text


@pytest.mark.parametrize(
    "text,category",
    [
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
        ("/a[2147483647]", None),
    ],
)
def test_path_faults(text, category):
    if category is None:
        parse_path(text)
        return
    with pytest.raises(RiffleAccessError) as exc:
        parse_path(text)
    assert exc.value.category == category


def test_wrong_kind_segment():
    doc = parse("servers [\n    a\n]\n")
    with pytest.raises(RiffleAccessError) as exc:
        get(doc, "/servers/0")
    assert exc.value.category == "WRONG_KIND"
    with pytest.raises(RiffleAccessError) as exc:
        get(doc, "/servers[1]")
    assert exc.value.category == "MISSING"


def test_diagnostic_paths():
    assert render_path(["display name"]) == '/"display name"'
    assert render_path(["a/b"]) == '/"a/b"'
    assert render_path(["a[b]"]) == '/"a[b]"'
    assert render_path([0]) == "/[0]"


# ---------------------------------------------------------------------------- language §13


@pytest.mark.parametrize(
    "text,expected",
    [("1.50", "15E-1"), ("8080", "808E1"), ("1e3", "1E3"), ("0", "0E0"), ("-0", "0E0"), ("0.000e99", "0E0"),
     ("-12.5e-3", "-125E-4"), ("1", "1E0"), ("1.0", "1E0"), ("1.00", "1E0")],
)
def test_decimal_normal_form(text, expected):
    assert str(as_decimal(Str(text))) == expected


@pytest.mark.parametrize("text", ["+5", "1_000", ".5", "1.", "01", "NaN", "Infinity", " 1", "1 ", "0x10", "1e", "1e+"])
def test_decimal_rejections(text):
    with pytest.raises(RiffleAccessError) as exc:
        as_decimal(Str(text))
    assert exc.value.category == "INVALID_FORMAT"


def test_decimal_exponent_range():
    assert str(as_decimal(Str("1e2147483648"))) == "1E2147483648"
    with pytest.raises(RiffleAccessError) as exc:
        as_decimal(Str("1e2147483649"))
    assert exc.value.category == "OUT_OF_RANGE"
    assert str(as_decimal(Str("1e-2147483647"))) == "1E-2147483647"
    with pytest.raises(RiffleAccessError):
        as_decimal(Str("1e-2147483648"))
    assert str(as_decimal(Str("10e2147483647"))) == "1E2147483648"
    assert str(as_decimal(Str("0e99999999999999999999"))) == "0E0"
    with pytest.raises(RiffleAccessError) as exc:
        as_decimal(Str("1e" + "9" * 10000))
    assert exc.value.category == "OUT_OF_RANGE"


def test_integer_bounds():
    assert as_int64(Str("-9223372036854775808")) == -(2**63)
    assert as_int64(Str("9223372036854775807")) == 2**63 - 1
    for text in ("9223372036854775808", "-9223372036854775809", "1" * 50):
        with pytest.raises(RiffleAccessError) as exc:
            as_int64(Str(text))
        assert exc.value.category == "OUT_OF_RANGE"
    assert as_int32(Str("-2147483648")) == -(2**31)
    for text in ("12.0", "+1", "01", "", "-", "1_0", "\u0661"):
        with pytest.raises(RiffleAccessError) as exc:
            as_int64(Str(text))
        assert exc.value.category == "INVALID_FORMAT"


def test_boolean():
    assert as_boolean(Str("false")) is False
    for text in ("True", "yes", "1", "TRUE"):
        with pytest.raises(RiffleAccessError):
            as_boolean(Str(text))


# ---------------------------------------------------------------------------- language §11


def _tree(pairs):
    return Map.from_pairs(pairs)


def test_writer_forms():
    tree = _tree([
        ("a", Str("")),
        ("b", Str('"')),
        ("c", Str("x\ny")),
        ("d", Str("#x")),
        ("e", Str("/#x")),
        ("f", Str(" lead")),
        ("g", Str("tab\there")),
        ("h", Str("\ufeff")),
        ("i", Str("\x01\x7f")),
        ("j", Str("end\n")),
        ("k", Str('a\n"""\nb')),
        ("l", Str("x\r\ny")),
        ("m", Arr([Str("#c"), Map(), Arr(), Str("plain")])),
        ("n", Str("\u2028\u0085")),
    ])
    out = write(tree).decode()
    assert out == (
        'a : ""\n'
        'b : "\\""\n'
        'c : """\n    x\n    y\n    """\n'
        'd : "#x"\n'
        'e : "/#x"\n'
        'f : " lead"\n'
        'g : "tab\\there"\n'
        'h : "\\uFEFF"\n'
        'i : "\\u0001\\u007F"\n'
        'j : """\n    end\n\n    """\n'
        'k : "a\\n\"\"\"\\nb"\n'
        'l : "x\\r\\ny"\n'
        'm [\n    "#c"\n    {}\n    []\n    plain\n]\n'
        'n : \u2028\u0085\n'
    )
    assert semantic_equal(parse(out), tree)


def test_writer_refusals():
    with pytest.raises(RiffleWriteError):
        write(Arr([Str("x")]))
    with pytest.raises(RiffleWriteError):
        write(_tree([("bad key", Str("x"))]))
    with pytest.raises(RiffleWriteError):
        write(_tree([("a", Str("x\x00y"))]))
    with pytest.raises(RiffleWriteError):
        write(_tree([("a", Str("x\ud800y"))]))
    with pytest.raises(RiffleWriteError):
        Map.from_pairs([("a", Str("1")), ("a", Str("2"))])
    deep = _tree([("a", _tree([("b", _tree([("c", Str("x"))]))]))])
    write(deep, max_depth=2)
    with pytest.raises(RiffleWriteError):
        write(deep, max_depth=1)
    write(_tree([("a", _tree([("b", Map())]))]), max_depth=1)


def test_empty_document():
    assert write(parse("")) == b""
    assert write(parse("# only a comment\n\n")) == b""


# ---------------------------------------------------------------------------- schema §2

SERVICE_SCHEMA = '''riffleSchema : 1
root {
    type : map
    keys {
        name {
            type : string
            notBlank : true
        }
        port {
            type : integer
            min : 1
            max : 65535
            optional : true
            default : 8080
        }
        command {
            type : string
            optional : true
        }
        url {
            type : string
            pattern : https?://.+
            optional : true
        }
        env {
            type : map
            optional : true
            keyPattern : "[A-Z_][A-Z0-9_]*"
            otherKeys {
                type : string
            }
        }
    }
    rules [
        {
            rule : atMostOne
            keys [
                command
                url
            ]
        }
    ]
}
'''

BAD_SERVICE = '''port : 0
url : https://example.org
command : run
env {
    region : eu
    lower_key : x
}
extra : 1
'''


def problems_of(schema, text):
    return [(p.category, p.path_text, p.line) for p in schema.validate(parse(text))]


def test_service_example():
    schema = load_schema(SERVICE_SCHEMA)
    assert problems_of(schema, "name : gateway\nport : 8443\nurl : https://example.org/gateway\nenv {\n    STAGE : prod\n}\n") == []
    assert problems_of(schema, BAD_SERVICE) == [
        ("OUT_OF_RANGE", "/port", 1),
        ("PATTERN_MISMATCH", "/env/region", 5),
        ("PATTERN_MISMATCH", "/env/lower_key", 6),
        ("UNKNOWN_KEY", "/extra", 8),
        ("MISSING", "/name", 1),
        ("RULE_VIOLATION", "/", 1),
    ]


def test_16_3_service_cases():
    schema = load_schema(SERVICE_SCHEMA)
    assert problems_of(schema, "name : gateway") == []
    assert [p[:2] for p in problems_of(schema, "name : gateway\nport : 70000")] == [("OUT_OF_RANGE", "/port")]
    assert [p[:2] for p in problems_of(schema, "name : gateway\ncommand : run\nurl : https://x")] == [("RULE_VIOLATION", "/")]
    assert [p[:2] for p in problems_of(schema, "name : gateway\nunknown : 1")] == [("UNKNOWN_KEY", "/unknown")]
    assert [p[:2] for p in problems_of(schema, "name :")] == [("BLANK", "/name")]


def test_service_defaults():
    schema = load_schema(SERVICE_SCHEMA)
    filled = schema.apply_defaults(parse("name : gateway\n"))
    assert write(filled) == b"name : gateway\nport : 8080\n"
    filled = schema.apply_defaults(parse("port : 1\nname : gateway\n"))
    assert write(filled) == b"port : 1\nname : gateway\n"


def test_kind_union_cases():
    schema = load_schema('''riffleSchema : 1
root {
    type : map
    keys {
        mode {
            type : kindUnion
            string {
                type : integer
            }
            map {
                type : map
            }
            array {
                type : array
                items {
                    type : any
                }
            }
        }
    }
}
''')
    assert problems_of(schema, "mode : 3") == []
    assert problems_of(schema, "mode {\n}") == []
    assert [p[:2] for p in problems_of(schema, "mode : 1.5")] == [("INVALID_FORMAT", "/mode")]


def test_unique_decimal_cases():
    schema = load_schema('''riffleSchema : 1
root {
    type : map
    keys {
        values {
            type : array
            items {
                type : decimal
            }
            unique : true
        }
    }
}
''')
    assert [p[:2] for p in problems_of(schema, "values [\n    1\n    1.0\n]")] == [("DUPLICATE", "/values[1]")]
    assert [p[:2] for p in problems_of(schema, "values [\n    1\n    -0\n]")] == []


# ---------------------------------------------------------------------------- schema §16.1/16.2

VALID_16_1 = [
    '''riffleSchema : 1
root {
    type : map
    otherKeys {
        type : any
    }
}
''',
    '''riffleSchema : 1
definitions {
    tree {
        type : map
        keys {
            name {
                type : string
            }
            children {
                type : array
                optional : true
                items {
                    type : ref
                    definition : tree
                }
            }
        }
    }
}
root {
    type : ref
    definition : tree
}
''',
    '''riffleSchema : 1
root {
    type : map
    keys {
        shape {
            type : taggedUnion
            discriminator : shape
            cases {
                circle {
                    type : map
                    keys {
                        shape {
                            type : string
                        }
                        radius {
                            type : decimal
                            min : 0
                        }
                    }
                }
                square {
                    type : map
                    keys {
                        shape {
                            type : string
                        }
                        side {
                            type : decimal
                            min : 0
                        }
                    }
                }
            }
        }
    }
}
''',
    SERVICE_SCHEMA,
    META_SCHEMA_TEXT,
]


@pytest.mark.parametrize("text", VALID_16_1)
def test_valid_schemas(text):
    load_schema(text)


def test_meta_schema_validates_itself():
    meta = load_schema(META_SCHEMA_TEXT)
    assert meta.validate(parse(META_SCHEMA_TEXT)) == []


INVALID_16_2 = [
    ("root {\n    type : any\n}", "MISSING", "/riffleSchema"),
    ("riffleSchema : 2\nroot {\n    type : any\n}", "UNSUPPORTED_VERSION", "/riffleSchema"),
    ("riffleSchema : 1\nroot {\n    type : any\n}\nversion : 1", "UNKNOWN_KEY", "/version"),
    ("riffleSchema : 1\nroot {\n    type : string\n    minLength : -1\n}", "OUT_OF_RANGE", "/root/minLength"),
    ("riffleSchema : 1\nroot {\n    type : integer\n    minLength : 3\n}", "UNKNOWN_KEY", "/root/minLength"),
    ("riffleSchema : 1\nroot {\n    type : maps\n}", "NOT_ALLOWED", "/root/type"),
    ("riffleSchema : 1\nroot {\n    type : map\n    keyPattern : x\n}", "INVALID_CONSTRAINT", "/root"),
    ('riffleSchema : 1\nroot {\n    type : string\n    pattern : "([a-z]"\n}', "INVALID_PATTERN", "/root/pattern"),
    ("riffleSchema : 1\ndefinitions {\n    unused {\n        type : any\n    }\n}\nroot {\n    type : map\n}",
     "UNUSED_DEFINITION", "/definitions/unused"),
    ("riffleSchema : 1\nroot {\n    type : integer\n    min : 1\n    max : 0\n}", "INVALID_CONSTRAINT", "/root"),
    ("riffleSchema : 1\nroot {\n    type : map\n    keys {\n        a {\n            type : any\n            default : 1\n        }\n    }\n}",
     "INVALID_CONSTRAINT", "/root/keys/a"),
    ("riffleSchema : 1\nroot {\n    type : string\n}", "INVALID_ROOT", "/root"),
]


@pytest.mark.parametrize("text,category,path", INVALID_16_2)
def test_invalid_schemas(text, category, path):
    with pytest.raises(RiffleSchemaError) as exc:
        load_schema(text)
    assert [(p.category, p.path_text) for p in exc.value.problems] == [(category, path)]


def test_host_string_surrogates_rejected():
    # LANGUAGE_SPEC §3.1 / Appendix B; GUESSES G16. The manifest cannot carry these (README).
    pair = chr(0xD83D) + chr(0xDE00)  # two surrogate code points, not one supplementary character
    for text, line in (("a : x\ud800\n", 1), ("a : 1\nb : \udc00", 2), ("# " + pair + "\n", 1)):
        with pytest.raises(RiffleParseError) as exc:
            parse(text)
        assert (exc.value.category, exc.value.line) == ("INVALID_UTF8", line)
    assert parse("a : \U0001F600").entries["a"].text == "\U0001F600"


# ---------------------------------------------------------------------------- collection declarations


def test_named_collection_forms_and_array_context():
    text = """server {
    host : localhost
    tls {}
    protocols [
        http
        https
    ]
}
options {}
plugins []
"quoted.items" []
values [
    name : value
    server {
    items []
    "{}"
    {}
]
"""
    doc = parse(text)
    assert get(doc, "/server/host").text == "localhost"
    assert get(doc, "/server/tls").entries == {}
    assert get(doc, "/server/protocols[1]").text == "https"
    assert get(doc, "/options").entries == {}
    assert get(doc, "/plugins").items == []
    assert get(doc, "/quoted.items").items == []
    assert get(doc, "/values[0]").text == "name : value"
    assert get(doc, "/values[1]").text == "server {"
    assert get(doc, "/values[2]").text == "items []"
    assert get(doc, "/values[3]").text == "{}"
    assert get(doc, "/values[4]").entries == {}
    out = write(doc)
    assert parse(out) and semantic_equal(parse(out), doc)
    assert write(parse(out)) == out
    assert b"server {\n" in out and b"quoted.items []\n" in out
    assert b" : {" not in out and b" : [" not in out


def test_named_collection_canonical_writer():
    tree = Map.from_pairs([
        ("m", Map.from_pairs([("k", Str("v"))])),
        ("a", Arr([Str("x")])),
        ("em", Map()),
        ("ea", Arr()),
    ])
    assert write(tree) == b"m {\n    k : v\n}\na [\n    x\n]\nem {}\nea []\n"
    assert semantic_equal(parse(write(tree)), tree)


@pytest.mark.parametrize(
    "text,category,line",
    [
        ("k", "MISSING_ENTRY_DELIMITER", 1),
        ("k = value", "MISSING_ENTRY_DELIMITER", 1),
        ("k value", "MISSING_ENTRY_DELIMITER", 1),
        ('k """', "MISSING_ENTRY_DELIMITER", 1),
        ('"k" text {', "MISSING_ENTRY_DELIMITER", 1),
        ('""" : x', "MISSING_ENTRY_DELIMITER", 1),
        ("a b : c", "INVALID_KEY", 1),
        ("a b {", "INVALID_KEY", 1),
        ('"a b" []', "INVALID_KEY", 1),
        ("{", "INVALID_KEY", 1),
        ("[]", "INVALID_KEY", 1),
        (": value", "INVALID_KEY", 1),
        ("k : {", "INVALID_VALUE", 1),
        ("k : [", "INVALID_VALUE", 1),
        ("k : {}", "INVALID_VALUE", 1),
        ("k : []", "INVALID_VALUE", 1),
        ("k : [a-z]+", "INVALID_VALUE", 1),
        ("k : { a : b }", "INVALID_VALUE", 1),
        ("k { x : y }", "UNSUPPORTED_INLINE_COLLECTION", 1),
        ("k [ one ]", "UNSUPPORTED_INLINE_COLLECTION", 1),
        ("k { }", "UNSUPPORTED_INLINE_COLLECTION", 1),
        ("k [ ]", "UNSUPPORTED_INLINE_COLLECTION", 1),
        ("k {} # comment", "TRAILING_TOKENS", 1),
        ("k []x", "TRAILING_TOKENS", 1),
        ("k : }", "INVALID_VALUE", 1),
        ("k : ]", "INVALID_VALUE", 1),
        ("k {", "UNCLOSED_COLLECTION", 1),
        ("k : first\n\"k\" : {}", "DUPLICATE_KEY", 2),
        ("k : first\nk { invalid", "DUPLICATE_KEY", 2),
        ("a b { x : y }", "INVALID_KEY", 1),
        ("a b", "MISSING_ENTRY_DELIMITER", 1),
    ],
)
def test_entry_delimiter_contract(text, category, line):
    with pytest.raises(RiffleParseError) as exc:
        parse(text)
    assert (exc.value.category, exc.value.line) == (category, line)


def test_entry_delimiter_diagnostics_do_not_echo_legacy_fragments():
    for text in ("k : {secret}", "k : [a-z]+", 'k : "{}"'):
        if text == 'k : "{}"':
            assert get(parse(text), "/k").text == "{}"
            continue
        with pytest.raises(RiffleParseError) as exc:
            parse(text)
        assert exc.value.category == "INVALID_VALUE"
        assert "secret" not in exc.value.reason and "a-z" not in exc.value.reason


def test_named_collection_locations_and_literal_payloads():
    doc = parse("server {\n    host : localhost\n}\nitems []\nscalar : prefix { x : y }\n")
    server = doc.entries["server"]
    assert (server.line, server.column) == (1, 8)
    assert (server.entries["host"].line, server.entries["host"].column) == (2, 12)
    items = doc.entries["items"]
    assert (items.line, items.column) == (4, 7)
    assert doc.entries["scalar"].text == "prefix { x : y }"


def test_document_level_fault_precedes_new_syntax_fault():
    with pytest.raises(RiffleParseError) as exc:
        parse("k : {\nserver {\n\udc00\n")
    assert (exc.value.category, exc.value.line) == ("INVALID_UTF8", 3)
