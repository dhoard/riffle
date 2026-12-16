import pytest

from riffle import (
    DocumentProblem,
    Map,
    RiffleConfigurationError,
    RiffleDocumentCountError,
    RiffleParseError,
    RiffleStreamValidationError,
    RiffleWriteError,
    Schema,
    Str,
    apply_defaults_documents,
    load_schema,
    parse,
    parse_one,
    semantic_equal,
    validate_documents,
    write,
)


def test_stream_markers_and_canonical_output():
    assert len(parse("")) == 1
    docs = parse("a = 1\n---\nb = 2\n")
    assert [write([d]) for d in docs] == [b"a = 1\n", b"b = 2\n"]
    docs = parse("---\n---\na = 1\n")
    assert [len(d.entries) for d in docs] == [0, 1]
    assert write(docs) == b"---\n---\na = 1\n"
    docs = parse("---\n---\n---\na = 1\n")
    assert [len(d.entries) for d in docs] == [0, 0, 1]
    assert write(docs) == b"---\n---\n---\na = 1\n"
    assert write(parse("a = 1\n---\n")) == b"---\na = 1\n---\n"
    assert write(parse("---\na = 1\n")) == b"a = 1\n"


def test_stream_markers_in_content_are_not_separators():
    docs = parse("t < EOF\n---\n    ---\nEOF\n/#\n---\n#/\n---\nx = 1\n")
    assert len(docs) == 2
    assert docs[0].entries["t"].text == "---\n    ---"
    assert docs[1].entries["x"].text == "1"
    assert parse("literal = ---\n")[0].entries["literal"].text == "---"


def test_stream_unexpected_separator_and_ordering():
    with pytest.raises(RiffleParseError) as err:
        parse("m {\n    ---\n}\n")
    assert (err.value.category, err.value.line) == ("UNEXPECTED_SEPARATOR", 2)
    with pytest.raises(RiffleParseError) as err:
        parse("a [\n    ---\n]\n")
    assert (err.value.category, err.value.line) == ("UNEXPECTED_SEPARATOR", 2)
    with pytest.raises(RiffleParseError) as err:
        parse("bad line\n---\na = 1\n")
    assert (err.value.category, err.value.line) == ("MISSING_ENTRY_DELIMITER", 1)
    with pytest.raises(RiffleParseError) as err:
        parse("---\n\ufeffa = 1\n")
    assert (err.value.category, err.value.line) == ("INVALID_CHARACTER", 2)


def test_stream_state_is_per_document():
    assert len(parse("a = 1\n---\na = 2\n")) == 2
    docs = parse("m {\n}\n---\nn {\n}\n", max_depth=1)
    assert len(docs) == 2
    with pytest.raises(RiffleParseError) as err:
        parse("m {\n    n {\n    }\n}\n---\na = 1\n", max_depth=1)
    assert err.value.category == "RESOURCE_LIMIT_EXCEEDED"


def test_parse_one_and_write_stream_edges():
    assert semantic_equal(parse_one("a = 1\n"), parse("a = 1\n")[0])
    assert semantic_equal(parse_one("---\na = 1\n"), parse("a = 1\n")[0])
    for text in ("a = 1\n---\nb = 2\n", "a = 1\n---\n"):
        with pytest.raises(RiffleDocumentCountError):
            parse_one(text)
    with pytest.raises(RiffleWriteError):
        write([])
    with pytest.raises(RiffleWriteError):
        write(parse("a = 1\n")[0])


def _schema(required: str, default: str | None = None):
    lines = [
        "riffleSchema = 0.1.0",
        "root {",
        "    type = map",
        "    keys {",
        f"        {required} {{",
        "            type = string",
        "        }",
    ]
    if default is not None:
        lines = [
            "riffleSchema = 0.1.0",
            "root {",
            "    type = map",
            "    keys {",
            f"        {required} {{",
            "            type = string",
            "        }",
            "        label {",
            "            type = string",
            "            optional = true",
            f"            default = {default}",
            "        }",
            "    }",
            "}",
        ]
    else:
        lines += ["    }", "}"]
    return load_schema("\n".join(lines) + "\n")


def test_stream_schema_uniform_positional_and_selector():
    a = _schema("a")
    b = _schema("b")
    docs = parse("a = 1\n---\nb = 2\n")
    assert {p.document for p in validate_documents(docs, a)} == {1}
    assert {p.document for p in validate_documents(docs, b)} == {0}
    assert validate_documents(docs, [a, b]) == []
    assert validate_documents(docs, lambda i, d: a if i == 0 else b) == []
    with pytest.raises(RiffleConfigurationError):
        validate_documents(docs, [a])


def test_stream_schema_defaults_are_per_document_and_atomic():
    schema = _schema("a", "x")
    docs = parse("a = 1\n---\na = 2\n")
    filled = apply_defaults_documents(docs, schema)
    assert [d.entries["label"].text for d in filled] == ["x", "x"]
    bad = parse("a = 1\n---\nb = 2\n")
    with pytest.raises(RiffleStreamValidationError) as err:
        apply_defaults_documents(bad, schema)
    assert all(p.document == 1 for p in err.value.problems)
    assert isinstance(err.value.problems[0], DocumentProblem)
