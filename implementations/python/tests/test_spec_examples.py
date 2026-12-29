"""Tests taken from the text of LANGUAGE_SPEC.md and SCHEMA_SPEC.md (not from fixtures)."""

import os
import sys

import pytest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from riffle import (  # noqa: E402
    Arr,
    Map,
    MAX_DEPTH,
    Null,
    RiffleAccessError,
    RiffleConfigurationError,
    RiffleParseError,
    RiffleSchemaError,
    RiffleWriteError,
    Str,
    as_boolean,
    as_decimal,
    as_int32,
    as_int64,
    as_null,
    find,
    get,
    is_null,
    load_schema,
    parse_one as parse,
    parse_path,
    render_path,
    semantic_equal,
    write_one as write,
    META_SCHEMA_TEXT,
)

# ---------------------------------------------------------------------------- language §15.1

VALID_15_1 = '''# blank string and literal strings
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
'''


def test_15_1_meanings():
    doc = parse(VALID_15_1)
    assert get(doc, "/stringTrue").text == "true"
    assert as_boolean(get(doc, "/stringTrue")) is True
    assert get(doc, "/stringNull").text == "null"
    assert is_null(get(doc, "/nullable")) is True
    assert semantic_equal(as_null(get(doc, "/nullable")), Null())
    assert find(doc, "/nullable") is not None
    assert get(doc, "/empty").text == ""
    assert get(doc, "/port").text == get(doc, "/escapedPort").text == "8080"
    assert get(doc, "/quotedPort").text == '"8080"'
    assert get(doc, "/literalAt").text == "@scope/name"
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
    assert is_null(get(doc, "/complex/items[3]")) is True
    assert get(doc, "/complex/items[4]/enabled").text == "false"
    assert get(doc, "/complex/items[5][0]").text == "nested"


def test_15_1_round_trip():
    doc = parse(VALID_15_1)
    out = write(doc)
    again = parse(out)
    assert semantic_equal(doc, again)
    assert write(again) == out
    assert b'"dotted.key"' not in out and b"dotted.key = a=b\n" in out
    assert b"empty =\n" in out
    assert b"nullable ~\n" in out
    assert b"emptyMap {\n}\n" in out
    assert b"emptyArray [\n]\n" in out


def test_canonical_example_section_2():
    text = '''schemaVersion = 1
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
'''
    assert write(parse(text)).decode() == text

# ---------------------------------------------------------------------------- language §12


def test_depth_limit_examples():
    with pytest.raises(RiffleParseError) as exc:
        parse("a {\nb {\n}\n}\n", max_depth=1)
    assert (exc.value.category, exc.value.line) == ("RESOURCE_LIMIT_EXCEEDED", 2)
    with pytest.raises(RiffleParseError) as exc:
        parse("a {\nb {\n}\n}\n", max_depth=1)
    assert (exc.value.line) == 2
    parse("a {\nb = x\n}\n", max_depth=1)
    parse("a {\n}\n", max_depth=1)
    parse("a [\n]\n", max_depth=1)
    parse("a = x\n", max_depth=0)
    with pytest.raises(RiffleParseError):
        parse("a {\n}\n", max_depth=0)
    with pytest.raises(RiffleParseError):
        parse("a [\n]\n", max_depth=0)


def test_empty_defaults_count_toward_schema_depth():
    schema = load_schema(
        "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        value {\n"
        "            type = map\n            optional = true\n            default {\n            }\n"
        "        }\n    }\n}\n"
    )
    document = parse("")
    filled = schema.apply_defaults(document, max_depth=1)
    assert semantic_equal(filled, parse("value {\n}\n"))
    with pytest.raises(RiffleWriteError):
        schema.apply_defaults(document, max_depth=0)

def _nested_arrays(depth):
    """A root map holding ``depth`` nested arrays, built in code without recursion."""
    value = Str("x")
    for _ in range(depth):
        value = Arr([value])
    return Map({"a": value})


def test_portable_depth_limit():
    assert MAX_DEPTH == 256
    at_limit = "a [\n" + "[\n" * 255 + "= x\n" + "]\n" * 256
    doc = parse(at_limit)
    assert semantic_equal(parse(write(doc)), doc)
    with pytest.raises(RiffleParseError) as exc:
        parse("a [\n" + "[\n" * 256 + "]\n" * 257)
    assert (exc.value.category, exc.value.line) == ("RESOURCE_LIMIT_EXCEEDED", 257)
    assert semantic_equal(parse(write(_nested_arrays(256))), _nested_arrays(256))
    with pytest.raises(RiffleWriteError) as exc:
        write(_nested_arrays(257))
    assert exc.value.category == "RESOURCE_LIMIT_EXCEEDED"


def test_depth_limit_may_only_be_lowered():
    parse("a {\n}\n", max_depth=256)
    for bad in (257, -1, True, 1.5, "3"):
        with pytest.raises(RiffleConfigurationError):
            parse("a = x\n", max_depth=bad)
        with pytest.raises(RiffleConfigurationError):
            write(parse("a = x\n"), max_depth=bad)


def test_trees_built_in_code_are_traversed_without_recursion():
    # A tree built in code can be far deeper than the limit; every operation on it must still
    # finish with an ordinary result or error rather than exhausting the host stack.
    deep = _nested_arrays(200000)
    assert semantic_equal(deep, _nested_arrays(200000))
    with pytest.raises(RiffleWriteError):
        write(deep)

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
    doc = parse("servers [\n    = a\n]\n")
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
        ("h", Str(" padded ")),
        ("i", Str('"quoted"')),
        ("j", Str("end\n")),
        ("k", Str('a\n"""\nb')),
        ("l", Str("  ")),
        ("m", Arr([Str("#c"), Map(), Arr(), Str("plain")])),
        ("n", Str("\u2028\u0085")),
        ("o", Null()),
    ])
    out = write(tree).decode()
    assert out == (
        'a =\n'
        'b = "\n'
        'c < EOF\n    x\n    y\n    EOF\n'
        'd = #x\n'
        'e = /#x\n'
        'f = " lead"\n'
        'g = tab\there\n'
        'h = " padded "\n'
        'i = ""quoted""\n'
        'j < EOF\n    end\n\n    EOF\n'
        'k < EOF\n    a\n    """\n    b\n    EOF\n'
        'l = "  "\n'
        'm [\n    = #c\n    {\n    }\n    [\n    ]\n    = plain\n]\n'
        'n = \u2028\u0085\n'
        'o ~\n'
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
    for bad in ("a\rb", "a\ufeffb", "a\x01b", "a\x7fb", "a\nb\rc", "a\nb\x01c"):
        with pytest.raises(RiffleWriteError):
            write(_tree([("a", Str(bad))]))
    with pytest.raises(RiffleWriteError):
        Map.from_pairs([("a", Str("1")), ("a", Str("2"))])
    deep = _tree([("a", _tree([("b", _tree([("c", Str("x"))]))]))])
    write(deep, max_depth=2)
    with pytest.raises(RiffleWriteError):
        write(deep, max_depth=1)
    write(_tree([("a", Map())]), max_depth=1)
    write(_tree([("a", _tree([("b", Map())]))]), max_depth=2)
    with pytest.raises(RiffleWriteError):
        write(_tree([("a", _tree([("b", Map())]))]), max_depth=1)


def test_empty_document():
    assert write(parse("")) == b""
    assert write(parse("# only a comment\n\n")) == b""


# ---------------------------------------------------------------------------- schema §2

SERVICE_SCHEMA = '''riffleSchema = 0.1.0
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
'''

BAD_SERVICE = '''port = 0
url = https://example.org
command = run
env {
    region = eu
    lower_key = x
}
extra = 1
'''


def problems_of(schema, text):
    return [(p.category, p.path_text, p.line) for p in schema.validate(parse(text))]


def test_service_example():
    schema = load_schema(SERVICE_SCHEMA)
    assert problems_of(schema, "name = gateway\nport = 8443\nurl = https://example.org/gateway\nenv {\n    STAGE = prod\n}\n") == []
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
    assert problems_of(schema, "name = gateway") == []
    assert [p[:2] for p in problems_of(schema, "name = gateway\nport = 70000")] == [("OUT_OF_RANGE", "/port")]
    assert [p[:2] for p in problems_of(schema, "name = gateway\ncommand = run\nurl = https://x")] == [("RULE_VIOLATION", "/")]
    assert [p[:2] for p in problems_of(schema, "name = gateway\nunknown = 1")] == [("UNKNOWN_KEY", "/unknown")]
    assert [p[:2] for p in problems_of(schema, "name =")] == [("BLANK", "/name")]


def test_service_defaults():
    schema = load_schema(SERVICE_SCHEMA)
    filled = schema.apply_defaults(parse("name = gateway\n"))
    assert write(filled) == b"name = gateway\nport = 8080\n"
    filled = schema.apply_defaults(parse("port = 1\nname = gateway\n"))
    assert write(filled) == b"port = 1\nname = gateway\n"


def test_kind_union_cases():
    schema = load_schema('''riffleSchema = 0.1.0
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
''')
    assert problems_of(schema, "mode = 3") == []
    assert problems_of(schema, "mode {\n}") == []
    assert problems_of(schema, "mode ~") == []
    assert [p[:2] for p in problems_of(schema, "mode = 1.5")] == [("INVALID_FORMAT", "/mode")]


def test_unique_decimal_cases():
    schema = load_schema('''riffleSchema = 0.1.0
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
''')
    assert [p[:2] for p in problems_of(schema, "values [\n    = 1\n    = 1.0\n]")] == [("DUPLICATE", "/values[1]")]
    assert [p[:2] for p in problems_of(schema, "values [\n    = 1\n    = -0\n]")] == []

# ---------------------------------------------------------------------------- schema §16.1/16.2

VALID_16_1 = [
    r'''riffleSchema = 0.1.0
root {
    type = map
    otherKeys {
        type = any
    }
}
''',
    r'''riffleSchema = 0.1.0
definitions {
    tree {
        type = map
        keys {
            name {
                type = string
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
''',
    r'''riffleSchema = 0.1.0
root {
    type = map
    keys {
        note {
            type = null
            optional = true
        }
        fallback {
            type = any
            optional = true
            default ~
        }
    }
}
''',
    r'''riffleSchema = 0.1.0
root {
    type = map
    keys {
        shape {
            type = taggedUnion
            discriminator = shape
            cases {
                circle {
                    type = map
                    keys {
                        shape {
                            type = string
                        }
                        radius {
                            type = decimal
                            min = 0
                        }
                    }
                }
                square {
                    type = map
                    keys {
                        shape {
                            type = string
                        }
                        side {
                            type = decimal
                            min = 0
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
    ("root {\n    type = any\n}", "MISSING", "/riffleSchema"),
    ("riffleSchema = 2\nroot {\n    type = any\n}", "UNSUPPORTED_VERSION", "/riffleSchema"),
    ("riffleSchema = 0.1.0\nroot {\n    type = any\n}\nversion = 1", "UNKNOWN_KEY", "/version"),
    ("riffleSchema = 0.1.0\nroot {\n    type = string\n    minLength = -1\n}", "OUT_OF_RANGE", "/root/minLength"),
    ("riffleSchema = 0.1.0\nroot {\n    type = null\n}", "INVALID_ROOT", "/root"),
    ("riffleSchema = 0.1.0\nroot {\n    type = integer\n    minLength = 3\n}", "UNKNOWN_KEY", "/root/minLength"),
    ("riffleSchema = 0.1.0\nroot {\n    type = maps\n}", "NOT_ALLOWED", "/root/type"),
    ("riffleSchema = 0.1.0\nroot {\n    type = map\n    keyPattern = x\n}", "INVALID_CONSTRAINT", "/root"),
    ('riffleSchema = 0.1.0\nroot {\n    type = string\n    pattern = ([a-z]\n}', "INVALID_PATTERN", "/root/pattern"),
    ("riffleSchema = 0.1.0\ndefinitions {\n    unused {\n        type = any\n    }\n}\nroot {\n    type = map\n}",
     "UNUSED_DEFINITION", "/definitions/unused"),
    ("riffleSchema = 0.1.0\nroot {\n    type = integer\n    min = 1\n    max = 0\n}", "INVALID_CONSTRAINT", "/root"),
    ("riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = any\n            default = 1\n        }\n    }\n}",
     "INVALID_CONSTRAINT", "/root/keys/a"),
    ("riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        a {\n            type = kindUnion\n            string {\n                type = string\n            }\n            null {\n                type = string\n            }\n        }\n    }\n}",
     "INVALID_CONSTRAINT", "/root/keys/a/null"),
    ("riffleSchema = 0.1.0\nroot {\n    type = string\n}", "INVALID_ROOT", "/root"),
]


@pytest.mark.parametrize("text,category,path", INVALID_16_2)
def test_invalid_schemas(text, category, path):
    with pytest.raises(RiffleSchemaError) as exc:
        load_schema(text)
    assert [(p.category, p.path_text) for p in exc.value.problems] == [(category, path)]


def test_host_string_surrogates_rejected():
    # LANGUAGE_SPEC §3.1 / Appendix B. The manifest cannot carry these (README).
    pair = chr(0xD83D) + chr(0xDE00)  # two surrogate code points, not one supplementary character
    for text, line in (("a = x\ud800\n", 1), ("a = 1\nb = \udc00", 2), ("# " + pair + "\n", 1)):
        with pytest.raises(RiffleParseError) as exc:
            parse(text)
        assert (exc.value.category, exc.value.line) == ("INVALID_UTF8", line)
    assert parse("a = \U0001F600").entries["a"].text == "\U0001F600" 

# ---------------------------------------------------------------------------- collection declarations


def test_named_collection_forms_and_array_context():
    text = """server {
    host = localhost
    tls {
    }
    protocols [
        = http
        = https
    ]
}
options {
}
plugins [
]
quoted.items [
]
values [
    = name = value
    = server {
    = items []
    = ""{}""
    = "{}"
    {
    }
]
"""
    doc = parse(text)
    assert get(doc, "/server/host").text == "localhost"
    assert get(doc, "/server/tls").entries == {}
    assert get(doc, "/server/protocols[1]").text == "https"
    assert get(doc, "/options").entries == {}
    assert get(doc, "/plugins").items == []
    assert get(doc, "/quoted.items").items == []
    assert get(doc, "/values[0]").text == "name = value"
    assert get(doc, "/values[1]").text == "server {"
    assert get(doc, "/values[2]").text == "items []"
    assert get(doc, "/values[3]").text == '"{}"'
    assert get(doc, "/values[4]").text == "{}"
    assert get(doc, "/values[5]").entries == {}
    out = write(doc)
    assert parse(out) and semantic_equal(parse(out), doc)
    assert write(parse(out)) == out
    assert b"server {\n" in out and b"quoted.items [\n]\n" in out
    assert b" : {" not in out and b" : [" not in out


def test_named_collection_canonical_writer():
    tree = Map.from_pairs([
        ("m", Map.from_pairs([("k", Str("v"))])),
        ("a", Arr([Str("x")])),
        ("em", Map()),
        ("ea", Arr()),
    ])
    assert write(tree) == b"m {\n    k = v\n}\na [\n    = x\n]\nem {\n}\nea [\n]\n"
    assert semantic_equal(parse(write(tree)), tree)


@pytest.mark.parametrize(
    "text,category,line",
    [
        ("k", "MISSING_ENTRY_DELIMITER", 1),
        ("k value", "MISSING_ENTRY_DELIMITER", 1),
        ('k """', "MISSING_ENTRY_DELIMITER", 1),
        ('"k" text = c', "INVALID_KEY", 1),
        ('""" : x', "MISSING_ENTRY_DELIMITER", 1),
        ("a b = c", "INVALID_KEY", 1),
        ("a b {", "INVALID_KEY", 1),
        ('"a b" []', "INVALID_KEY", 1),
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
        ('k"text"', "MISSING_ENTRY_DELIMITER", 1),
        ('"text"', "MISSING_ENTRY_DELIMITER", 1),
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
        ('x "He said "hi""', "MISSING_ENTRY_DELIMITER", 1),
        ('x "a" "b"', "MISSING_ENTRY_DELIMITER", 1),
        ('x "abc\\"', "MISSING_ENTRY_DELIMITER", 1),
        ("x ~~", "TRAILING_TOKENS", 1),
        ('"key"= value', "INVALID_KEY", 1),
        ("x =foo", "INVALID_VALUE", 1),
        ("x =+", "INVALID_VALUE", 1),
        ("x =<<EOF", "INVALID_VALUE", 1),
        ("x =<< EOF\n    body\n    EOF", "INVALID_VALUE", 1),
        ("x ==", "INVALID_VALUE", 1),
        ('x ="text"', "INVALID_VALUE", 1),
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
        ("x [\n    {}\n]\n", "TRAILING_TOKENS", 2),
        ('x "a" # comment', "MISSING_ENTRY_DELIMITER", 1),
        ("x ~ # note", "TRAILING_TOKENS", 1),
        ("x ~x", "TRAILING_TOKENS", 1),
        ("x {} extra", "TRAILING_TOKENS", 1),
        ("x []x", "TRAILING_TOKENS", 1),
        ("x <", "INVALID_VALUE", 1),
        ("x < 1EOF", "INVALID_VALUE", 1),
        ('x < "EOF"', "INVALID_VALUE", 1),
        ("x < A-B", "INVALID_VALUE", 1),
        ("x < -EOF", "INVALID_VALUE", 1),
        ("x < EOF extra", "TRAILING_TOKENS", 1),
        ("x < EOF # note", "TRAILING_TOKENS", 1),
        ("x < EOF\n  text", "UNTERMINATED_STRING", 1),
        ("x < EOF\ntext\n  EOF", "INVALID_INDENTATION", 2),
        ("x < EOF\n  a\n  EOF\u00a0", "UNTERMINATED_STRING", 1),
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
        ('"display name" = a', "INVALID_KEY", 1),
        ('"" = a', "INVALID_KEY", 1),
        ('".hidden" = a', "INVALID_KEY", 1),
        ('x "abc', "MISSING_ENTRY_DELIMITER", 1),
        ('x "bad\\q"', "MISSING_ENTRY_DELIMITER", 1),
        ('x "\\u0000"', "MISSING_ENTRY_DELIMITER", 1),
        ("x {\n y = z", "UNCLOSED_COLLECTION", 1),
        ("/#\n x = y", "UNCLOSED_COMMENT", 1),
        ("/#\n/#\n#/", "UNCLOSED_COMMENT", 1),
        ("x = a\x01b", "INVALID_CHARACTER", 1),
        ('x [\n    "hello"\n]', "INVALID_VALUE", 2),
        ('x "a\\q" junk', "MISSING_ENTRY_DELIMITER", 1),
        ("x = a\nx =@bad", "DUPLICATE_KEY", 2),
        ("# a\ufeffb", "INVALID_CHARACTER", 1),
        ("// comment", "MISSING_ENTRY_DELIMITER", 1),
        ("/* comment */", "MISSING_ENTRY_DELIMITER", 1),
    ],
)
def test_entry_delimiter_contract(text, category, line):
    with pytest.raises(RiffleParseError) as exc:
        parse(text)
    assert (exc.value.category, exc.value.line) == (category, line)


def test_entry_delimiter_diagnostics_do_not_echo_legacy_fragments():
    assert get(parse('k = ""{}""'), "/k").text == '"{}"'
    assert get(parse('k = "{}"'), "/k").text == "{}"
    for text, category in (
        ("k {secret}", "TRAILING_TOKENS"),
        ("k =xsecret", "INVALID_VALUE"),
        ('k "secret', "MISSING_ENTRY_DELIMITER"),
        ('k "s\\qsecret"', "MISSING_ENTRY_DELIMITER"),
        ('k "a" secret', "MISSING_ENTRY_DELIMITER"),
        ("k ~secret", "TRAILING_TOKENS"),
        ("k < secret-x", "INVALID_VALUE"),
        ("k =< secret", "INVALID_VALUE"),
        ("k = se\x01cret", "INVALID_CHARACTER"),
    ):
        with pytest.raises(RiffleParseError) as exc:
            parse(text)
        assert exc.value.category == category
        assert "secret" not in exc.value.reason


def test_named_collection_locations_and_literal_payloads():
    doc = parse("server {\n    host = localhost\n}\nitems [\n]\nscalar = prefix { x = y }\n")
    server = doc.entries["server"]
    assert (server.line, server.column) == (1, 8)
    assert (server.entries["host"].line, server.entries["host"].column) == (2, 12)
    items = doc.entries["items"]
    assert (items.line, items.column) == (4, 7)
    assert doc.entries["scalar"].text == "prefix { x = y }"

def test_document_level_fault_precedes_new_syntax_fault():
    with pytest.raises(RiffleParseError) as exc:
        parse("k {\nserver {\n\udc00\n")
    assert (exc.value.category, exc.value.line) == ("INVALID_UTF8", 3)
