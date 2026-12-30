-- Unit and contract tests for the Lua implementation.
local script = arg and arg[0] or "tests/run_tests.lua"
local dir = script:match("^(.*/)") or "./"
package.path = dir .. "../?.lua;" .. dir .. "../?/init.lua;" .. package.path

local riffle = require("riffle")
local access = require("riffle.access")
local errors = require("riffle.errors")
local json = require("riffle.json")
local model = require("riffle.model")
local pattern = require("riffle.pattern")
local schema_mod = require("riffle.schema")
local utf8 = require("riffle.utf8")
local run_conformance = require("run_conformance")
local run_schema_conformance = require("run_schema_conformance")

local passed, failed = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        io.write("FAIL " .. name .. ": " .. tostring(err) .. "\n")
    end
end
local function assert_eq(a, b, message)
    if a ~= b then error((message or "assertion failed") .. ": got " .. tostring(a) .. ", expected " .. tostring(b), 2) end
end
local function assert_true(v, message)
    if not v then error(message or "assertion failed", 2) end
end
local function expect_error(fn, kind, category)
    local ok, err = pcall(fn)
    if ok then error("expected error " .. tostring(kind or category or ""), 2) end
    if kind then assert_true(errors.is_error(err, kind), "expected " .. kind .. " error, got " .. tostring(err)) end
    if category then assert_eq(err.category, category, "error category") end
    return err
end

test("parse and canonical write", function()
    local doc = riffle.parse_one("port = 8080\nnullable ~\n")
    assert_eq(riffle.write_one(doc), "port = 8080\nnullable ~\n")
    assert_eq(riffle.as_int64(riffle.get(doc, "/port")), 8080)
    assert_true(riffle.is_null(riffle.get(doc, "/nullable")))
end)

test("writer rejects duplicate keys within a mutable map", function()
    local doc = riffle.parse_one("owner ~\nchild {\n    owner ~\n}\n")
    assert_eq(riffle.write_one(doc), "owner ~\nchild {\n    owner ~\n}\n")
    local child = doc.index.child
    child.entries[2] = { key = "owner", value = riffle.Str("other") }
    expect_error(function() riffle.write_one(doc) end, "write", "INVALID_TREE")
end)

test("single-line text and paired quotation marks", function()
    local doc = riffle.parse_one('a = hello\nb = "  keep  "\nc = ""hello""\nd = "hello\ne = hello"\nf =\ng = ""\nh = a\\nb\n')
    assert_eq(doc.index.a.text, "hello")
    assert_eq(doc.index.b.text, "  keep  ")
    assert_eq(doc.index.c.text, '"hello"')
    assert_eq(doc.index.d.text, '"hello')
    assert_eq(doc.index.e.text, 'hello"')
    assert_eq(doc.index.f.text, "")
    assert_eq(doc.index.g.text, "")
    assert_eq(doc.index.h.text, "a\\nb")
    assert_eq(riffle.write_one(riffle.parse_one('k = ""x""\n')), 'k = ""x""\n')
end)

test("introducers and source locations", function()
    local doc = riffle.parse_one("lit =   text\nempty =\nnil ~\nm {\n}\na [\n    ~\n]\nh < EOF\n    body\n    EOF\n")
    assert_eq(doc.index.lit.text, "text")
    assert_eq(doc.index.empty.text, "")
    assert_eq(doc.index["nil"].kind, "null")
    assert_eq(doc.index.m.kind, "map")
    assert_eq(doc.index.a.items[1].kind, "null")
    assert_eq(doc.index.h.text, "body")
    assert_eq(doc.index.lit.line, 1)
    assert_eq(doc.index.a.line, 6)
    assert_eq(doc.index.a.items[1].line, 7)
    assert_eq(doc.index.h.line, 9)
end)

test("heredoc delimiter collision selection", function()
    local doc = riffle.parse_one("k = hello\nm < END\n    EOF\n    EOF1\n    text\n    END\n")
    assert_eq(doc.index.m.text, "EOF\nEOF1\ntext")
    local out = riffle.write_one(riffle.parse_one("m < END\n    EOF\n    EOF1\n    text\n    END\n"))
    assert_eq(out, "m < EOF2\n    EOF\n    EOF1\n    text\n    EOF2\n")
end)

test("comments and document separators", function()
    local docs = riffle.parse("# comment\n/#\n#/\na = 1\n---\nb = 2\n")
    assert_eq(#docs, 2)
    assert_eq(riffle.write(docs), "---\na = 1\n---\nb = 2\n")
    local d2 = riffle.parse_one("k = ---\nh < EOF\n    ---\n    EOF\n")
    assert_eq(d2.index.k.text, "---")
    assert_eq(d2.index.h.text, "---")
end)

test("invalid document categories and precedence", function()
    expect_error(function() riffle.parse_one("a = x\x01y\n") end, "parse", "INVALID_CHARACTER")
    expect_error(function() riffle.parse_one("a = 1\rb = 2\n") end, "parse", "INVALID_LINE_ENDING")
    expect_error(function() riffle.parse_one("\255") end, "parse", "INVALID_UTF8")
    expect_error(function() riffle.parse_one("k = a\nk = b\n") end, "parse", "DUPLICATE_KEY")
    expect_error(function() riffle.parse_one("k {}") end, "parse", "TRAILING_TOKENS")
    expect_error(function() riffle.parse_one("k =~") end, "parse", "INVALID_VALUE")
    expect_error(function() riffle.parse_one("a {\n") end, "parse", "UNCLOSED_COLLECTION")
    expect_error(function() riffle.parse_one("/# open\n") end, "parse", "UNCLOSED_COMMENT")
    expect_error(function() riffle.parse_one("m {\n    k = v\n") end, "parse", "UNCLOSED_COLLECTION")
    expect_error(function() riffle.parse_one("a {\n]\n") end, "parse", "MISMATCHED_CLOSER")
    expect_error(function() riffle.parse_one("a {\n---\n}\n") end, "parse", "UNEXPECTED_SEPARATOR")
end)

test("depth limits", function()
    local text = "a {\n"
    for _ = 1, 256 do text = text .. "b {\n" end
    -- depth 257 exceeds the portable limit
    expect_error(function() riffle.parse_one(text) end, "parse", "RESOURCE_LIMIT_EXCEEDED")
    assert_eq(riffle.parse_one("a {\n}", 1).kind, "map")
    expect_error(function() riffle.parse_one("a {\n", 0) end, "parse", "RESOURCE_LIMIT_EXCEEDED")
    expect_error(function() riffle.parse_one("", 257) end, "configuration")
    local deep = riffle.parse_one("a {\nb {\nc =\n}\n}\n", 2)
    assert_eq(riffle.get(deep, "/a/b/c").text, "")
end)

test("write refusals and mixed newlines", function()
    expect_error(function() riffle.write_one(model.map({ { "k", model.str("a\rb") } })) end, "write")
    expect_error(function() riffle.write_one(model.map({ { "k", model.str("a\0b") } })) end, "write")
    expect_error(function() riffle.write_one(model.map({ { "bad key", model.str("x") } })) end, "write")
    expect_error(function() riffle.write({}) end, "write")
    expect_error(function() riffle.write({ model.array() }) end, "write")
    assert_eq(riffle.write_one(model.map({ { "k", model.str("line one\nline two \226\152\186") } })),
        "k < EOF\n    line one\n    line two \226\152\186\n    EOF\n")
end)

test("semantic equality ignores map order but preserves types", function()
    local a = riffle.parse_one("x {\n a = 1\n b = 2\n}\n")
    local b = riffle.parse_one("x {\n b = 2\n a = 1\n}\n")
    assert_true(riffle.semantic_equal(a, b))
    assert_true(not riffle.semantic_equal(riffle.parse_one("x =\n"), (riffle.parse_one("x =\n")).index.x))
    assert_true(riffle.semantic_equal(riffle.parse_one("n ~\n"), riffle.parse_one("n ~\n")))
    assert_true(not riffle.semantic_equal(riffle.parse_one("n ~\n"), riffle.parse_one("n = null\n")))
end)

test("paths and access", function()
    local segs = riffle.parse_path("/server/endpoints[0]/port")
    assert_eq(#segs, 4)
    assert_eq(segs[3].type, "index")
    assert_eq(riffle.render_path(segs), "/server/endpoints[0]/port")
    assert_eq(riffle.render_path(riffle.parse_path("/")), "/")
    expect_error(function() riffle.parse_path("a/b") end, "access", "INVALID_PATH")
    expect_error(function() riffle.parse_path("/a[01]") end, "access", "INVALID_PATH")
    expect_error(function() riffle.parse_path("/a[2147483648]") end, "access", "OUT_OF_RANGE")
    local doc = riffle.parse_one("a [\n    = x\n]\nm {\n}\n")
    assert_eq(riffle.as_string(riffle.get(doc, "/a[0]")), "x")
    expect_error(function() riffle.get(doc, "/a[5]") end, "access", "MISSING")
    expect_error(function() riffle.get(doc, "/a/key") end, "access", "WRONG_KIND")
    expect_error(function() riffle.get(doc, "/m[0]") end, "access", "WRONG_KIND")
    assert_true(riffle.find(doc, "/missing") == nil)
    assert_true(not riffle.exists(doc, "/missing"))
    assert_true(riffle.exists(doc, "/a[0]"))
end)

test("typed interpretation boundaries", function()
    assert_eq(riffle.interpret_int64("-9223372036854775808"), math.mininteger)
    assert_eq(riffle.interpret_int64("9223372036854775807"), math.maxinteger)
    expect_error(function() riffle.interpret_int64("-9223372036854775809") end, "access", "OUT_OF_RANGE")
    expect_error(function() riffle.interpret_int64("01") end, "access", "INVALID_FORMAT")
    assert_eq(riffle.interpret_int32("2147483647"), 2147483647)
    expect_error(function() riffle.interpret_int32("2147483648") end, "access", "OUT_OF_RANGE")
    assert_eq(tostring(riffle.interpret_decimal("1.50")), "15E-1")
    assert_eq(tostring(riffle.interpret_decimal("-0.0")), "0E0")
    assert_eq(tostring(riffle.interpret_decimal("1e3")), "1E3")
    expect_error(function() riffle.interpret_decimal("1e2147483649") end, "access", "OUT_OF_RANGE")
    expect_error(function() riffle.interpret_decimal("1.") end, "access", "INVALID_FORMAT")
    assert_eq(riffle.interpret_boolean("true"), true)
    assert_eq(riffle.interpret_boolean("false"), false)
    expect_error(function() riffle.interpret_boolean("True") end, "access", "INVALID_FORMAT")
    local doc = riffle.parse_one("port = 8080\nnull ~\nflags [\n]\n")
    expect_error(function() riffle.as_int64(riffle.get(doc, "/null")) end, "access", "WRONG_KIND")
    assert_eq(riffle.as_string(riffle.get(doc, "/port")), "8080")
    assert_eq(riffle.as_decimal(riffle.get(doc, "/port")).coefficient, "808")
end)

test("pattern engine profile and limits", function()
    local compiled = pattern.compile_pattern("(a+)+b")
    local long = string.rep("a", 20000)
    assert_true(not compiled:fullmatch(long))
    assert_true(compiled:fullmatch(long .. "b"))
    assert_true(pattern.compile_pattern("\\p{Lu}+"):fullmatch("ABC\195\137"))
    assert_true(pattern.compile_pattern("."):fullmatch("\240\159\152\128"))
    assert_true(not pattern.compile_pattern("."):fullmatch("\n"))
    assert_true(pattern.compile_pattern("^abc$"):fullmatch("abc"))
    for _, bad in ipairs({ "a{1001}", "a{3,2}", "(a", "a)", "\\d", "(?:a)", "\\p{Cs}", "[z-a]", "a**" }) do
        assert_true(not pcall(pattern.compile_pattern, bad), "should reject " .. bad)
    end
    assert_true(not pcall(pattern.compile_pattern, "((a{1000}){1000}){1000}"))
    assert_true(not pcall(pattern.compile_pattern, string.rep("(", 101) .. "a" .. string.rep(")", 101)))
    assert_true(pcall(pattern.compile_pattern, string.rep("(", 100) .. "a" .. string.rep(")", 100)))
end)

local SERVICE_SCHEMA = [[
riffleSchema = 0.1.0
root {
    type = map
    keys {
        name {
            type = string
            minLength = 1
            notBlank = true
        }
        port {
            type = integer
            min = 1
            max = 65535
        }
        label {
            type = string
            optional = true
            default = service
        }
    }
}
]]

test("schema load, validate, defaults and metadata self-validation", function()
    local schema = riffle.load_schema(SERVICE_SCHEMA)
    local doc = riffle.parse_one("name = gateway\nport = 8080\n")
    assert_eq(#schema:validate(doc), 0)
    assert_true(doc.index.label == nil)
    local filled = schema:apply_defaults(doc)
    assert_eq(riffle.write_one(filled), "name = gateway\nport = 8080\nlabel = service\n")
    assert_true(doc.index.label == nil)
    local bad = riffle.parse_one("name = \"   \"\nport = 70000\n")
    local problems = schema:validate(bad)
    assert_true(#problems >= 2)
    assert_eq(problems[1].category, "BLANK")
    assert_eq(problems[1]:path_text(), "/name")
    local meta = riffle.load_schema(riffle.META_SCHEMA_TEXT)
    local meta_doc = riffle.parse_one(riffle.META_SCHEMA_TEXT)
    assert_eq(#meta:validate(meta_doc), 0)
end)

test("schema errors and secrecy", function()
    local err = expect_error(function() riffle.load_schema("riffleSchema = 0.2.0\nroot {\n type = map\n}\n") end, "schema")
    assert_eq(err.problems[1].category, "UNSUPPORTED_VERSION")
    local secret = "s3cr3t-value"
    local schema = riffle.load_schema(SERVICE_SCHEMA)
    local doc = riffle.parse_one("name = " .. secret .. "\nport = " .. secret .. "\nunknown" .. secret .. " = x\n")
    for _, p in ipairs(schema:validate(doc)) do
        assert_true(not p.reason:find(secret, 1, true) and not p.category:find(secret, 1, true))
    end
    local default_schema = "riffleSchema = 0.1.0\nroot {\n    type = map\n    keys {\n        port {\n            type = integer\n            optional = true\n            default = " .. secret .. "\n        }\n    }\n}\n"
    local err2 = expect_error(function() riffle.load_schema(default_schema) end, "schema")
    assert_eq(err2.problems[1].category, "INVALID_DEFAULT")
    assert_true(not err2.problems[1].reason:find(secret, 1, true))
end)

test("deep built tree validation and defaults", function()
    local schema = riffle.load_schema([[
riffleSchema = 0.1.0
root {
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
                definition = node
            }
        }
    }
}
definitions {
    node {
        type = map
        keys {
            name {
                type = string
            }
            tag {
                type = string
                optional = true
                default = leaf
            }
            children {
                type = array
                optional = true
                items {
                    type = ref
                    definition = node
                }
            }
        }
    }
}
]])
    local deep = model.map({ { "name", model.str("n") }, { "children", model.array() } })
    for _ = 1, 5000 do
        deep = model.map({ { "name", model.str("n") }, { "children", model.array({ deep }) } })
    end
    assert_eq(#schema:validate(deep), 0)
    expect_error(function() schema:apply_defaults(deep) end, "write")
end)

test("stream validation, defaults and misconfiguration", function()
    local schema = riffle.load_schema(SERVICE_SCHEMA)
    local docs = riffle.parse("name = a\nport = 1\n---\nname = b\n")
    local problems = riffle.validate_documents(docs, schema)
    assert_eq(#problems, 1)
    assert_eq(problems[1].document, 1)
    assert_eq(problems[1].problem.category, "MISSING")
    expect_error(function() riffle.validate_documents(docs, {}) end, "configuration")
    expect_error(function() riffle.validate_documents(docs, { schema }) end, "configuration")
    expect_error(function() riffle.validate_documents(docs, function() return nil end) end, "configuration")
    local good = riffle.parse("name = a\nport = 1\n---\nname = b\nport = 2\n")
    local filled = riffle.apply_defaults_documents(good, schema)
    assert_eq(riffle.write(filled), "---\nname = a\nport = 1\nlabel = service\n---\nname = b\nport = 2\nlabel = service\n")
end)

test("runner manifest validation helpers", function()
    local manifest = json.decode('{"schemaVersion":1,"cases":[]}')
    run_conformance.check_manifest(manifest)
    manifest.extraTopLevel = 1
    assert_true(not pcall(run_conformance.check_manifest, manifest))
    local bad_case = json.decode('{"id":"x","expectation":"valid"}')
    assert_true(not pcall(run_conformance.check_case_fields, bad_case))
    local schema_manifest = json.decode('{"schemaVersion":1,"cases":[]}')
    run_schema_conformance.check_manifest(schema_manifest)
    schema_manifest.bogus = true
    assert_true(not pcall(run_schema_conformance.check_manifest, schema_manifest))
    assert_true(not pcall(run_conformance.check_case_fields, json.decode('{"id":"x","expectation":"bogus"}')))
end)

test("UTF-8 helpers reject malformed sequences", function()
    assert_true(utf8.validate("abc \226\152\186"))
    assert_true(not utf8.validate("\192\175"))
    assert_true(not utf8.validate("\237\160\128"))
    assert_true(not utf8.validate("\244\144\128\128"))
    assert_eq(utf8.codepoint_count("\226\152\186a"), 2)
    assert_eq(utf8.encode(0x1F600), "\240\159\152\128")
end)

test("reference quick example", function()
    local doc = riffle.parse_one("port = 8080\nnullable ~\n")
    assert_eq(riffle.as_int64(riffle.get(doc, "/port")), 8080)
    assert_true(riffle.is_null(riffle.get(doc, "/nullable")))
    assert_eq(riffle.write_one(doc), "port = 8080\nnullable ~\n")
end)

io.write(string.format("lua unit tests: %d passed, %d failed\n", passed, failed))
os.exit(failed == 0 and 0 or 1)
