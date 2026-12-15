#!/usr/bin/env python3
"""Check that every probe in probe_guesses.py that flipped no suite case does change behavior on a
hand-made input where the two readings differ (so "0 flips" means "untested", not "broken probe")."""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
sys.path.insert(0, HERE)

import probe_guesses as PG  # noqa: E402
import riffle.path as PA  # noqa: E402
import riffle.schema as S  # noqa: E402
from riffle import Map, RiffleError, Str, compile_pattern, load_schema, parse  # noqa: E402


def outcome(fn):
    try:
        return ("ok", fn())
    except RiffleError as exc:
        probs = getattr(exc, "problems", None)
        if probs is not None:
            return ("problems", [(p.category, p.path_text) for p in probs])
        return ("error", getattr(exc, "category", type(exc).__name__))
    except Exception as exc:  # PatternError etc.
        return ("error", type(exc).__name__)


def problems(schema_text, doc_text):
    return [(p.category, p.path_text) for p in load_schema(schema_text).validate(parse(doc_text))]


S7 = "riffleSchema : 1\n"

CHECKS = {
    "G04": lambda: PA.parse_path("/a[0999999999999]"),
    "G07": lambda: load_schema(S7 + "root : {\n type : map\n keys : {\n a : {\n type : ref\n definition : d\n }\n"
                                " b : {\n type : integer\n min : 2\n max : 1\n }\n }\n}\ndefinitions : {\n d : {\n"
                                " type : integer\n min : 2\n max : 1\n }\n}\n"),
    "G10": lambda: load_schema(S7 + "root : {\n type : map\n keys : {\n a : {\n type : string\n optional : true\n }\n"
                                " }\n rules : [\n {\n rule : requires\n key : a\n keys : [\n a\n ]\n }\n ]\n}\n"),
    "G11": lambda: load_schema(S7 + "definitions : {\n n : {\n type : integer\n }\n}\nroot : {\n type : map\n keys : {\n"
                                " k : {\n type : ref\n definition : n\n }\n arr : {\n type : array\n items : {\n"
                                " type : integer\n }\n }\n }\n rules : [\n {\n rule : memberOf\n key : k\n array : arr\n"
                                " }\n ]\n}\n"),
    "G12": lambda: load_schema(S7 + "definitions : {\n a : {\n type : taggedUnion\n discriminator : t\n cases : {\n"
                                " x : {\n type : map\n keys : {\n t : {\n type : string\n }\n child : {\n type : ref\n"
                                " definition : a\n }\n }\n }\n y : {\n type : ref\n definition : a\n }\n }\n }\n}\n"
                                "root : {\n type : map\n keys : {\n v : {\n type : ref\n definition : a\n }\n }\n}\n"),
    "G13": lambda: compile_pattern("^*a").source,
    "G15": lambda: problems(S7 + "root : {\n type : map\n keys : {\n k : {\n type : string\n optional : true\n }\n"
                             " arr : {\n type : array\n optional : true\n items : {\n type : string\n }\n }\n }\n"
                             " rules : [\n {\n rule : memberOf\n key : k\n array : arr\n }\n ]\n}\n",
                             "k : x\narr : notAnArray\n"),
    "G17": lambda: load_schema(S7 + "root : {\n type : map\n keys : {\n k : {\n type : string\n values : [\n a\n ]\n"
                                " optional : true\n default : a\n }\n }\n}\n"),
    "G23": lambda: len(Map.from_pairs([("a", Str("1")), ("a", Str("2"))]).entries),
    "G24": lambda: problems(S7 + "root : {\n type : map\n keys : {\n list : {\n type : array\n uniqueKey : id\n"
                             " items : {\n type : taggedUnion\n discriminator : t\n cases : {\n i : {\n type : map\n"
                             " keys : {\n t : {\n type : string\n }\n id : {\n type : integer\n }\n }\n }\n d : {\n"
                             " type : map\n keys : {\n t : {\n type : string\n }\n id : {\n type : decimal\n }\n }\n"
                             " }\n }\n }\n }\n }\n}\n",
                             "list : [\n {\n t : i\n id : 1\n }\n {\n t : d\n id : 1.0\n }\n]\n"),
    "G26": lambda: load_schema(S7 + "root : {\n type : map\n otherKeys : {\n type : integer\n min : 2\n max : 1\n }\n"
                                " keys : {\n a : {\n type : integer\n min : 2\n max : 1\n }\n }\n}\n"),
    "G27": lambda: load_schema(S7 + "root : {\n type : map\n maxKeys : 0\n keys : {\n a : {\n type : string\n }\n }\n}\n"),
}


def main() -> int:
    probes = {gid: factory for gid, _, factory in PG.PROBES}
    bad = 0
    for gid, check in CHECKS.items():
        S._META = None
        base = outcome(check)
        with probes[gid]():
            S._META = None
            alt = outcome(check)
        S._META = None
        differs = base != alt
        bad += not differs
        print(f"{gid}: {'probe effective' if differs else 'PROBE INEFFECTIVE'}\n   chosen: {base}\n   alternative: {alt}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
