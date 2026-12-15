"""Repository checks: the packaged resources match the shared normative copies."""

import os

HERE = os.path.dirname(os.path.abspath(__file__))
PACKAGE = os.path.join(HERE, "..", "riffle")
ROOT = os.path.abspath(os.path.join(HERE, "..", "..", ".."))


def read_bytes(path):
    with open(path, "rb") as fh:
        return fh.read()


def test_meta_schema_matches_shared_corpus_and_spec():
    for rel in [
        "conformance/schema/meta-schema.riffle",
        "implementations/java/src/main/resources/io/github/dhoard/riffle/meta-schema.riffle",
        "implementations/go/meta-schema.riffle",
        "implementations/rust/src/meta-schema.riffle",
    ]:
        assert read_bytes(os.path.join(PACKAGE, "meta-schema.riffle")) == read_bytes(
            os.path.join(ROOT, rel)
        ), rel


def test_license_matches_root():
    assert read_bytes(os.path.join(HERE, "..", "LICENSE")) == read_bytes(
        os.path.join(ROOT, "LICENSE")
    )
