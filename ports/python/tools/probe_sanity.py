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


S7 = "riffleSchema = 1\n"

G07 = '''riffleSchema = 1
root ={
    type = map
    keys ={
        a ={
            type = ref
            definition = d
        }
        b ={
            type = integer
            min = 2
            max = 1
        }
    }
}
definitions ={
    d ={
        type = integer
        min = 2
        max = 1
    }
}
'''

G10 = '''riffleSchema = 1
root ={
    type = map
    keys ={
        a ={
            type = string
            optional = true
        }
    }
    rules =[
        ={
            rule = requires
            key = a
            keys =[
                = a
            ]
        }
    ]
}
'''

G11 = '''riffleSchema = 1
definitions ={
    n ={
        type = integer
    }
}
root ={
    type = map
    keys ={
        k ={
            type = ref
            definition = n
        }
        arr ={
            type = array
            items ={
                type = integer
            }
        }
    }
    rules =[
        ={
            rule = memberOf
            key = k
            array = arr
        }
    ]
}
'''

G12 = '''riffleSchema = 1
definitions ={
    a ={
        type = taggedUnion
        discriminator = t
        cases ={
            x ={
                type = map
                keys ={
                    t ={
                        type = string
                    }
                    child ={
                        type = ref
                        definition = a
                    }
                }
            }
            y ={
                type = ref
                definition = a
            }
        }
    }
}
root ={
    type = map
    keys ={
        v ={
            type = ref
            definition = a
        }
    }
}
'''

G15_SCHEMA = '''riffleSchema = 1
root ={
    type = map
    keys ={
        k ={
            type = string
            optional = true
        }
        arr ={
            type = array
            optional = true
            items ={
                type = string
            }
        }
    }
    rules =[
        ={
            rule = memberOf
            key = k
            array = arr
        }
    ]
}
'''

G17 = '''riffleSchema = 1
root ={
    type = map
    keys ={
        k ={
            type = string
            values =[
                = a
            ]
            optional = true
            default = a
        }
    }
}
'''

G24_SCHEMA = '''riffleSchema = 1
root ={
    type = map
    keys ={
        list ={
            type = array
            uniqueKey = id
            items ={
                type = taggedUnion
                discriminator = t
                cases ={
                    i ={
                        type = map
                        keys ={
                            t ={
                                type = string
                            }
                            id ={
                                type = integer
                            }
                        }
                    }
                    d ={
                        type = map
                        keys ={
                            t ={
                                type = string
                            }
                            id ={
                                type = decimal
                            }
                        }
                    }
                }
            }
        }
    }
}
'''

G24_DOCUMENT = '''list =[
    ={
        t = i
        id = 1
    }
    ={
        t = d
        id = 1.0
    }
]
'''

G26 = '''riffleSchema = 1
root ={
    type = map
    otherKeys ={
        type = integer
        min = 2
        max = 1
    }
    keys ={
        a ={
            type = integer
            min = 2
            max = 1
        }
    }
}
'''

G27 = '''riffleSchema = 1
root ={
    type = map
    maxKeys = 0
    keys ={
        a ={
            type = string
        }
    }
}
'''

CHECKS = {
    "G04": lambda: PA.parse_path("/a[0999999999999]"),
    "G07": lambda: load_schema(G07),
    "G10": lambda: load_schema(G10),
    "G11": lambda: load_schema(G11),
    "G12": lambda: load_schema(G12),
    "G13": lambda: compile_pattern("^*a").source,
    "G15": lambda: problems(G15_SCHEMA, "k = x\narr = notAnArray\n"),
    "G17": lambda: load_schema(G17),
    "G23": lambda: len(Map.from_pairs([("a", Str("1")), ("a", Str("2"))]).entries),
    "G24": lambda: problems(G24_SCHEMA, G24_DOCUMENT),
    "G26": lambda: load_schema(G26),
    "G27": lambda: load_schema(G27),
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
