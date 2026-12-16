"""Focused regression tests for explicit null and heredocs across parsing, writing, and schemas."""

import pytest

from riffle import (
    Arr,
    Map,
    Null,
    RiffleAccessError,
    RiffleParseError,
    RiffleSchemaError,
    RiffleValidationError,
    Str,
    as_null,
    as_string,
    exists,
    find,
    get,
    is_null,
    load_schema,
    parse_one as parse,
    semantic_equal,
    write_one as write,
)


def test_explicit_null_is_present_and_distinct():
    doc = parse("present ~\nstring = null\nempty =\nlist [\n    ~\n]\n")
    assert is_null(get(doc, "/present")) is True
    assert semantic_equal(as_null(get(doc, "/present")), Null())
    assert find(doc, "/present") is not None
    assert exists(doc, "/present") is True
    assert get(doc, "/string").text == "null"
    assert get(doc, "/empty").text == ""
    assert is_null(get(doc, "/list[0]")) is True
    assert get(doc, "/present").line == 1
    assert Null().line is None

    with pytest.raises(RiffleAccessError) as exc:
        as_string(get(doc, "/present"))
    assert exc.value.category == "WRONG_KIND"
    with pytest.raises(RiffleAccessError) as exc:
        get(doc, "/present/x")
    assert exc.value.category == "WRONG_KIND"
    with pytest.raises(RiffleAccessError) as exc:
        as_null(get(doc, "/string"))
    assert exc.value.category == "WRONG_KIND"


def test_writer_null_empty_and_heredoc_collision_selection():
    tree = Map.from_pairs([
        ("n", Null()),
        ("empty", Str("")),
        ("quote", Str('"')),
        ("content", Str("EOF\nEOF1\n")),
        ("trailing", Str("end\n")),
    ])
    expected = (
        b"n ~\n"
        b"empty =\n"
        b'quote = "\n'
        b"content < EOF2\n"
        b"    EOF\n"
        b"    EOF1\n"
        b"\n"
        b"    EOF2\n"
        b"trailing < EOF\n"
        b"    end\n"
        b"\n"
        b"    EOF\n"
    )
    out = write(tree)
    assert out == expected
    reparsed = parse(out)
    assert semantic_equal(reparsed, tree)
    assert write(reparsed) == out


def test_parser_heredoc_delimiters_and_exact_closer_matching():
    doc = parse("a < EOF\n    EOF1\n    body\n    EOF\nb <\tTab\n    text\n    Tab\nc ~\n")
    assert get(doc, "/a").text == "EOF1\nbody"
    assert get(doc, "/b").text == "text"
    assert is_null(get(doc, "/c")) is True

    with pytest.raises(RiffleParseError) as exc:
        parse("a < EOF\n    body\n    EOF extra\n")
    assert exc.value.category == "UNTERMINATED_STRING"
    with pytest.raises(RiffleParseError) as exc:
        parse("a < EOF\n  less\n    EOF\n")
    assert (exc.value.category, exc.value.line) == ("INVALID_INDENTATION", 2)
    for legacy in (
        "a =<<EOF\n",
        "a =<< EOF\n    body\n    EOF\n",
        "a =< EOF\n    body\n    EOF\n",
        "a <EOF\n    body\n    EOF\n",
        "a << EOF\n    body\n    EOF\n",
    ):
        with pytest.raises(RiffleParseError) as exc:
            parse(legacy)
        assert (exc.value.category, exc.value.line) == ("INVALID_VALUE", 1)


NULL_SCHEMA = '''riffleSchema = 0.1.0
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
'''


def _categories(schema, text):
    return [(p.category, p.path_text) for p in schema.validate(parse(text))]


def test_schema_null_validation_defaults_unique_and_unique_key():
    schema = load_schema(NULL_SCHEMA)
    assert _categories(schema, "n ~\na ~\none = x\ns = hi\n") == []
    assert _categories(schema, "one ~\n") == []
    assert _categories(schema, "s ~\n") == [("WRONG_KIND", "/s")]
    assert _categories(schema, "list [\n    ~\n    ~\n]") == [("DUPLICATE", "/list[1]")]
    assert _categories(schema, "members [\n    {\n        id ~\n    }\n    {\n    }\n]") == []
    assert _categories(
        schema,
        "members [\n    {\n        id ~\n    }\n    {\n        id ~\n    }\n    {\n    }\n]",
    ) == [("DUPLICATE", "/members[1]")]

    present = parse("n ~\n")
    filled = schema.apply_defaults(present)
    assert is_null(filled.entries["n"]) is True
    assert filled.entries["n"].line == 1  # the explicit null in the input was preserved
    assert is_null(filled.entries["a"]) is True
    assert filled.entries["a"].line is None  # a default is inserted without a location
    assert write(filled) == b"n ~\na ~\n"
    assert "a" not in present.entries  # the input tree is unchanged


def test_schema_kind_union_tagged_union_and_member_of_with_null():
    with_null = load_schema(NULL_SCHEMA)
    assert _categories(with_null, "one ~\n") == []

    without_null = load_schema('''riffleSchema = 0.1.0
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
''')
    assert _categories(without_null, "mode ~\n") == [("WRONG_KIND", "/mode")]

    tagged = load_schema('''riffleSchema = 0.1.0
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
''')
    assert _categories(tagged, "shape ~\n") == [("WRONG_KIND", "/shape")]

    with pytest.raises(RiffleSchemaError) as exc:
        load_schema('''riffleSchema = 0.1.0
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
''')
    assert [(p.category, p.path_text) for p in exc.value.problems] == [("INVALID_RULE", "/root/rules[0]")]

    member_of = load_schema('''riffleSchema = 0.1.0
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
''')
    assert _categories(member_of, "k ~\narr [\n    = x\n]\n") == [
        ("WRONG_KIND", "/k"),
        ("RULE_VIOLATION", "/k"),
    ]
    assert _categories(member_of, "k ~\narr [\n    ~\n]\n") == [
        ("WRONG_KIND", "/k"),
        ("WRONG_KIND", "/arr[0]"),
    ]


def test_null_default_on_non_null_node_is_invalid_default():
    with pytest.raises(RiffleSchemaError) as exc:
        load_schema('''riffleSchema = 0.1.0
root {
    type = map
    keys {
        s {
            type = string
            optional = true
            default ~
        }
    }
}
''')
    assert [(p.category, p.path_text) for p in exc.value.problems] == [
        ("INVALID_DEFAULT", "/root/keys/s/default")
    ]


def test_empty_and_null_array_elements_round_trip():
    tree = Map.from_pairs([("list", Arr([Str(""), Null(), Str("x")]))])
    out = write(tree)
    assert out == b"list [\n    =\n    ~\n    = x\n]\n"
    assert semantic_equal(parse(out), tree)
