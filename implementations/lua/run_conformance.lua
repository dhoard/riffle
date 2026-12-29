#!/usr/bin/env lua
-- Runner for the Riffle 0.1.0 language conformance suite.
-- Exit status: 0 all pass, 1 a case fails, 2 manifest rejected.
local script = arg and arg[0] or "run_conformance.lua"
local script_dir = script:match("^(.*/)") or "./"
package.path = script_dir .. "?.lua;" .. script_dir .. "?/init.lua;" .. package.path

local riffle = require("riffle")
local json = require("riffle.json")
local errors = require("riffle.errors")
local model = require("riffle.model")

local M = {}

local function runner_error(kind, message)
    error({ __runner_error = kind, message = message }, 0)
end
local function manifest_error(message) runner_error("ManifestError", message) end
local function case_failure(message) runner_error("CaseFailure", message) end
function M.is_runner_error(err, kind)
    return type(err) == "table" and err.__runner_error == kind
end

local TOP_FIELDS = { schemaVersion = true, cases = true, description = true, defaultEncoding = true, defaultLineEndings = true }
local CASE_FIELDS = {
    ["valid"] = { required = { input = true, expectedCanonical = true, semantics = true }, optional = { accessors = true, options = true, encoding = true } },
    ["invalid"] = { required = { input = true, errorCategory = true, errorLine = true }, optional = { options = true, encoding = true } },
    ["write"] = { required = { tree = true, expectedCanonical = true }, optional = { options = true } },
    ["write-invalid"] = { required = { tree = true }, optional = { options = true } },
    ["path-valid"] = { required = { path = true, segments = true }, optional = {} },
    ["path-invalid"] = { required = { path = true, error = true }, optional = {} },
    ["stream-valid"] = { required = { input = true, expectedCanonical = true, documents = true }, optional = { options = true, encoding = true } },
    ["stream-invalid"] = { required = { input = true, errorCategory = true, errorLine = true }, optional = { options = true, encoding = true } },
    ["stream-write"] = { required = { trees = true, expectedCanonical = true }, optional = { options = true } },
    ["stream-write-invalid"] = { required = { trees = true }, optional = { options = true } },
}
local ENCODINGS = { ["UTF-8 with BOM"] = true, ["invalid UTF-8"] = true }
local KINDS = { string = true, null = true, map = true, array = true, missing = true }
local ACCESSOR_AS = { string = true, integer32 = true, integer64 = true, decimal = true, boolean = true, map = true, array = true, null = true }
local ACCESS_ERRORS = { MISSING = true, WRONG_KIND = true, INVALID_FORMAT = true, OUT_OF_RANGE = true, INVALID_VALUE = true }
local PATH_ERRORS = { INVALID_PATH = true, OUT_OF_RANGE = true }
local OPTION_KEYS = { maxDepth = true }

local function set_of(list)
    local out = {}
    for _, v in ipairs(list) do out[v] = true end
    return out
end

local function is_json_number(v)
    return type(v) == "number" and not (type(v) == "boolean")
end

local function has(obj, key)
    return obj[key] ~= nil
end

function M.check_assertions(semantics, accessors)
    if not json.is_array(semantics) then manifest_error("semantics must be an array") end
    for _, assertion in ipairs(semantics) do
        if not json.is_object(assertion) then manifest_error("undefined semantic assertion field") end
        for k in pairs(assertion) do
            if k ~= "path" and k ~= "kind" and k ~= "value" then manifest_error("undefined semantic assertion field") end
        end
        if not KINDS[assertion.kind] then manifest_error("undefined semantic kind " .. tostring(assertion.kind)) end
        if (assertion.kind == "string") ~= has(assertion, "value") then
            manifest_error("a semantic value is given exactly for kind string")
        end
    end
    if not json.is_array(accessors) then manifest_error("accessors must be an array") end
    for _, accessor in ipairs(accessors) do
        if not json.is_object(accessor) then manifest_error("undefined accessor field") end
        for k in pairs(accessor) do
            if k ~= "path" and k ~= "as" and k ~= "value" and k ~= "error" then manifest_error("undefined accessor field") end
        end
        if not ACCESSOR_AS[accessor.as] then manifest_error("undefined accessor as " .. tostring(accessor.as)) end
        local as_collection = accessor.as == "map" or accessor.as == "array" or accessor.as == "null"
        if (has(accessor, "value") == has(accessor, "error")) and not as_collection then
            manifest_error("an accessor has exactly one of value or error")
        end
        if has(accessor, "value") and as_collection then
            manifest_error("map, array and null accessors take no value")
        end
        if has(accessor, "error") and not ACCESS_ERRORS[accessor.error] then
            manifest_error("undefined access error " .. tostring(accessor.error))
        end
    end
end

function M.check_manifest(manifest)
    if not json.is_object(manifest) then manifest_error("manifest is not a JSON object") end
    for field in pairs(manifest) do
        if not TOP_FIELDS[field] then manifest_error("undefined manifest field " .. tostring(field)) end
    end
    if manifest.description ~= nil and type(manifest.description) ~= "string" then manifest_error("description must be a string") end
    if manifest.defaultEncoding ~= nil and manifest.defaultEncoding ~= "UTF-8" then manifest_error("manifest field 'defaultEncoding' has an unsupported value") end
    if manifest.defaultLineEndings ~= nil and manifest.defaultLineEndings ~= "LF" then manifest_error("manifest field 'defaultLineEndings' has an unsupported value") end
    if manifest.schemaVersion ~= 1 then manifest_error("schemaVersion must be 1") end
    if not json.is_array(manifest.cases) then manifest_error("cases must be an array") end
    local seen = {}
    for _, case in ipairs(manifest.cases) do
        if not json.is_object(case) or type(case.id) ~= "string" then manifest_error("every case needs a string id") end
        if seen[case.id] then manifest_error("duplicate case id " .. case.id) end
        seen[case.id] = true
    end
end

local function sorted_keys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
end

function M.check_case_fields(case)
    local expectation = case.expectation
    if not CASE_FIELDS[expectation] then manifest_error("undefined expectation " .. tostring(expectation)) end
    local spec = CASE_FIELDS[expectation]
    for field in pairs(case) do
        if field ~= "id" and field ~= "expectation" and not spec.required[field] and not spec.optional[field] then
            manifest_error("undefined field(s) " .. field .. " for " .. expectation)
        end
    end
    for field in pairs(spec.required) do
        if case[field] == nil then manifest_error("missing field(s) " .. field) end
    end
    if case.encoding ~= nil and not ENCODINGS[case.encoding] then
        manifest_error("undefined encoding " .. tostring(case.encoding))
    end
    if case.options ~= nil then
        if not json.is_object(case.options) then manifest_error("undefined options key") end
        for k in pairs(case.options) do
            if not OPTION_KEYS[k] then manifest_error("undefined options key") end
        end
        if case.options.maxDepth ~= nil and not is_json_number(case.options.maxDepth) then
            manifest_error("maxDepth must be a JSON number")
        end
    end
    if (expectation == "invalid" or expectation == "stream-invalid") and not is_json_number(case.errorLine) then
        manifest_error("errorLine must be a JSON number")
    end
    M.check_assertions(case.semantics or json.array(), case.accessors or json.array())
    if expectation == "stream-valid" or expectation == "stream-invalid" or expectation == "stream-write" or expectation == "stream-write-invalid" then
        if expectation == "stream-valid" then
            local documents = case.documents
            if not json.is_array(documents) or #documents == 0 then manifest_error("documents must be a non-empty array") end
            for _, document in ipairs(documents) do
                if not json.is_object(document) then manifest_error("undefined documents entry field") end
                for k in pairs(document) do
                    if k ~= "semantics" and k ~= "accessors" then manifest_error("undefined documents entry field") end
                end
                M.check_assertions(document.semantics or json.array(), document.accessors or json.array())
            end
        end
        if expectation == "stream-write" or expectation == "stream-write-invalid" then
            if not json.is_array(case.trees) then manifest_error("trees must be an array") end
        end
    end
    if expectation == "path-invalid" and not PATH_ERRORS[case.error] then
        manifest_error("undefined path error " .. tostring(case.error))
    end
    if expectation == "path-valid" then
        if not json.is_array(case.segments) then manifest_error("segments must be an array") end
        for _, seg in ipairs(case.segments) do
            if not json.is_object(seg) then manifest_error("a segment is {key} or {index}") end
            local count, key_ok = 0, true
            for k in pairs(seg) do
                count = count + 1
                if k ~= "key" and k ~= "index" then key_ok = false end
            end
            if count ~= 1 or not key_ok then manifest_error("a segment is {key} or {index}") end
        end
    end
end

local function build_tree(notation)
    if type(notation) == "string" then return model.str(notation) end
    if json.is_object(notation) then
        local count, known = 0, false
        for k in pairs(notation) do
            count = count + 1
            if k == "map" or k == "array" or k == "null" then known = true end
        end
        if count == 1 and known then
            if notation.map ~= nil and json.is_array(notation.map) then
                local pairs_list = {}
                for _, pair in ipairs(notation.map) do
                    if not (json.is_array(pair) and #pair == 2 and type(pair[1]) == "string") then
                        manifest_error("a map entry is a [key, value] pair")
                    end
                    pairs_list[#pairs_list + 1] = { pair[1], build_tree(pair[2]) }
                end
                return model.map(pairs_list)
            end
            if notation.array ~= nil and json.is_array(notation.array) then
                local items = {}
                for i, item in ipairs(notation.array) do items[i] = build_tree(item) end
                return model.array(items)
            end
            if notation["null"] == true then return model.null() end
        end
    end
    manifest_error("undefined tree notation")
end

local function read_bytes(suite, relative)
    local path = suite .. "/" .. relative
    local file, err = io.open(path, "rb")
    if not file then error("cannot read " .. path .. ": " .. tostring(err), 0) end
    local data = file:read("*a")
    file:close()
    return data
end

local function max_depth_of(case)
    if case.options == nil then return nil end
    local d = case.options.maxDepth
    if d == nil then return nil end
    return math.tointeger(d) or d
end

local function interpret(value, as_name)
    if as_name == "string" then return riffle.as_string(value) end
    if as_name == "integer32" then return string.format("%d", riffle.as_int32(value)) end
    if as_name == "integer64" then return string.format("%d", riffle.as_int64(value)) end
    if as_name == "decimal" then return tostring(riffle.as_decimal(value)) end
    if as_name == "boolean" then return riffle.as_boolean(value) and "true" or "false" end
    if as_name == "map" then riffle.as_map(value); return nil end
    if as_name == "null" then riffle.as_null(value); return nil end
    riffle.as_array(value)
    return nil
end

local function check_semantics(doc, assertions)
    for _, assertion in ipairs(assertions) do
        local path, kind = assertion.path, assertion.kind
        local ok, value = pcall(riffle.resolve, doc, path)
        if not ok then
            if errors.is_error(value, "access") then
                if kind == "missing" and value.category == "MISSING" then goto continue end
                case_failure("semantic " .. path .. ": expected " .. kind .. ", got access error " .. tostring(value.category))
            else
                error(value, 0)
            end
        end
        if kind == "missing" then
            case_failure("semantic " .. path .. ": expected missing, found a value")
        elseif kind == "string" then
            if value.kind ~= "string" then case_failure("semantic " .. path .. ": expected string, got another kind") end
            if value.text ~= assertion.value then case_failure("semantic " .. path .. ": string text differs") end
        elseif kind == "null" then
            if value.kind ~= "null" then case_failure("semantic " .. path .. ": expected null, got another kind") end
        elseif kind == "map" then
            if value.kind ~= "map" then case_failure("semantic " .. path .. ": expected map") end
        elseif kind == "array" then
            if value.kind ~= "array" then case_failure("semantic " .. path .. ": expected array") end
        end
        ::continue::
    end
end

local function check_accessors(doc, accessors)
    for _, accessor in ipairs(accessors) do
        local path, as_name = accessor.path, accessor.as
        local ok, result = pcall(function()
            local value = riffle.resolve(doc, path)
            return interpret(value, as_name)
        end)
        if not ok then
            if errors.is_error(result, "access") then
                if accessor.error ~= nil and result.category == accessor.error then goto continue end
                case_failure("accessor " .. path .. " as " .. as_name .. ": unexpected " .. tostring(result.category))
            else
                error(result, 0)
            end
        end
        if accessor.error ~= nil then
            case_failure("accessor " .. path .. " as " .. as_name .. ": expected " .. accessor.error .. ", read succeeded")
        end
        if accessor.value ~= nil and result ~= accessor.value then
            case_failure("accessor " .. path .. " as " .. as_name .. ": got " .. tostring(result) .. ", expected " .. tostring(accessor.value))
        end
        ::continue::
    end
end

local function check_bom(case, data)
    if case.encoding == "UTF-8 with BOM" and string.sub(data, 1, 3) ~= "\239\187\191" then
        case_failure("fixture marked 'UTF-8 with BOM' does not start with a BOM")
    end
end

local function parse_or_fail(data, depth)
    local ok, docs = pcall(riffle.parse, data, depth)
    if not ok then
        if errors.is_error(docs, "parse") then
            case_failure("parse failed: " .. docs.category .. " at line " .. tostring(docs.line))
        end
        error(docs, 0)
    end
    return docs
end

function M.run_valid(suite, case)
    local data = read_bytes(suite, case.input)
    check_bom(case, data)
    local depth = max_depth_of(case)
    local docs = parse_or_fail(data, depth)
    if #docs ~= 1 then case_failure("expected one document, got " .. tostring(#docs)) end
    local doc = docs[1]
    local out = riffle.write(docs, depth)
    local expected = read_bytes(suite, case.expectedCanonical)
    if out ~= expected then case_failure("canonical bytes differ\n--- got ---\n" .. string.format("%q", out) .. "\n--- expected ---\n" .. string.format("%q", expected)) end
    local again = parse_or_fail(out, depth)
    if #again ~= 1 or not model.semantic_equal(doc, again[1]) then case_failure("canonical output does not reparse to an equal tree") end
    if riffle.write(again, depth) ~= out then case_failure("second write differs") end
    check_semantics(doc, case.semantics)
    check_accessors(doc, case.accessors or json.array())
end

local function expected_parse_failure(suite, case)
    local data = read_bytes(suite, case.input)
    local ok, docs = pcall(riffle.parse, data, max_depth_of(case))
    if not ok then
        if errors.is_error(docs, "parse") then
            local got_cat, got_line = docs.category, docs.line
            local want_cat, want_line = case.errorCategory, case.errorLine
            if got_cat ~= want_cat or got_line ~= want_line then
                case_failure("got " .. tostring(got_cat) .. " at line " .. tostring(got_line) .. ", expected " .. tostring(want_cat) .. " at line " .. tostring(want_line))
            end
            return
        end
        error(docs, 0)
    end
    case_failure("parsed, expected " .. tostring(case.errorCategory) .. " at line " .. tostring(case.errorLine))
end

M.run_invalid = expected_parse_failure

function M.run_write(suite, case)
    local tree = build_tree(case.tree)
    local depth = max_depth_of(case)
    local ok, out = pcall(riffle.write, { tree }, depth)
    if not ok then
        if errors.is_error(out, "write") then case_failure("writer refused the tree: " .. tostring(out)) end
        error(out, 0)
    end
    local expected = read_bytes(suite, case.expectedCanonical)
    if out ~= expected then case_failure("canonical bytes differ\n--- got ---\n" .. string.format("%q", out) .. "\n--- expected ---\n" .. string.format("%q", expected)) end
    local again = parse_or_fail(out, depth)
    if #again ~= 1 or not model.semantic_equal(again[1], tree) then case_failure("output does not parse back to the tree") end
end

function M.run_write_invalid(suite, case)
    local ok, tree = pcall(build_tree, case.tree)
    if not ok then
        if errors.is_error(tree, "write") then return end
        error(tree, 0)
    end
    local ok2, out = pcall(riffle.write, { tree }, max_depth_of(case))
    if not ok2 then
        if errors.is_error(out, "write") then return end
        error(out, 0)
    end
    case_failure("writer produced output for a tree no document can hold")
end

function M.run_path_valid(suite, case)
    local ok, segments = pcall(riffle.parse_path, case.path)
    if not ok then
        if errors.is_error(segments, "access") then case_failure("path refused with " .. segments.category) end
        error(segments, 0)
    end
    if #segments ~= #case.segments then case_failure("segments differ from expected") end
    for i = 1, #segments do
        local seg = segments[i]
        local want = case.segments[i]
        if seg.type == "index" then
            if want.index == nil or want.key ~= nil or tostring(seg.value) ~= tostring(want.index) then
                case_failure("segments differ from expected")
            end
        else
            if want.key == nil or want.index ~= nil or seg.value ~= want.key then
                case_failure("segments differ from expected")
            end
        end
    end
    local rendered = riffle.render_path(segments)
    if rendered ~= case.path then case_failure("rendered path differs: " .. rendered) end
end

function M.run_path_invalid(suite, case)
    local ok, result = pcall(riffle.parse_path, case.path)
    if ok then case_failure("path accepted, expected " .. case.error) end
    if not errors.is_error(result, "access") then error(result, 0) end
    if result.category ~= case.error then case_failure("got " .. result.category .. ", expected " .. case.error) end
end

function M.run_stream_valid(suite, case)
    local data = read_bytes(suite, case.input)
    check_bom(case, data)
    local depth = max_depth_of(case)
    local docs = parse_or_fail(data, depth)
    local expected_docs = case.documents
    if #docs ~= #expected_docs then case_failure("expected " .. tostring(#expected_docs) .. " documents, got " .. tostring(#docs)) end
    local out = riffle.write(docs, depth)
    local expected = read_bytes(suite, case.expectedCanonical)
    if out ~= expected then case_failure("canonical bytes differ\n--- got ---\n" .. string.format("%q", out) .. "\n--- expected ---\n" .. string.format("%q", expected)) end
    local again = parse_or_fail(out, depth)
    if #again ~= #docs then case_failure("canonical output does not reparse to equal documents") end
    for i = 1, #docs do
        if not model.semantic_equal(docs[i], again[i]) then case_failure("canonical output does not reparse to equal documents") end
    end
    if riffle.write(again, depth) ~= out then case_failure("second write differs") end
    for i = 1, #docs do
        local expected_doc = expected_docs[i]
        check_semantics(docs[i], expected_doc.semantics or json.array())
        check_accessors(docs[i], expected_doc.accessors or json.array())
    end
end

M.run_stream_invalid = expected_parse_failure

function M.run_stream_write(suite, case)
    local trees = {}
    for i, notation in ipairs(case.trees) do trees[i] = build_tree(notation) end
    local depth = max_depth_of(case)
    local ok, out = pcall(riffle.write, trees, depth)
    if not ok then
        if errors.is_error(out, "write") then case_failure("writer refused the stream: " .. tostring(out)) end
        error(out, 0)
    end
    local expected = read_bytes(suite, case.expectedCanonical)
    if out ~= expected then case_failure("canonical bytes differ\n--- got ---\n" .. string.format("%q", out) .. "\n--- expected ---\n" .. string.format("%q", expected)) end
    local again = parse_or_fail(out, depth)
    if #again ~= #trees then case_failure("output does not parse back to the trees") end
    for i = 1, #trees do
        if not model.semantic_equal(again[i], trees[i]) then case_failure("output does not parse back to the trees") end
    end
end

function M.run_stream_write_invalid(suite, case)
    local trees = {}
    for i, notation in ipairs(case.trees) do trees[i] = build_tree(notation) end
    local ok, out = pcall(riffle.write, trees, max_depth_of(case))
    if not ok then
        if errors.is_error(out, "write") then return end
        error(out, 0)
    end
    case_failure("writer produced output for an invalid document stream")
end

M.RUNNERS = {
    ["valid"] = M.run_valid,
    ["invalid"] = M.run_invalid,
    ["write"] = M.run_write,
    ["write-invalid"] = M.run_write_invalid,
    ["path-valid"] = M.run_path_valid,
    ["path-invalid"] = M.run_path_invalid,
    ["stream-valid"] = M.run_stream_valid,
    ["stream-invalid"] = M.run_stream_invalid,
    ["stream-write"] = M.run_stream_write,
    ["stream-write-invalid"] = M.run_stream_write_invalid,
}

function M.run_suite(suite)
    local file, err = io.open(suite .. "/manifest.json", "rb")
    if not file then error("cannot open manifest: " .. tostring(err), 0) end
    local raw = file:read("*a")
    file:close()
    local manifest = json.decode(raw)
    M.check_manifest(manifest)
    local results = {}
    for _, case in ipairs(manifest.cases) do
        local expectation = case.expectation
        local ok, err_obj = pcall(function()
            M.check_case_fields(case)
            M.RUNNERS[expectation](suite, case)
        end)
        if ok then
            results[#results + 1] = { id = case.id, expectation = expectation, ok = true, message = "" }
        elseif M.is_runner_error(err_obj, "CaseFailure") then
            results[#results + 1] = { id = case.id, expectation = expectation, ok = false, message = err_obj.message }
        elseif M.is_runner_error(err_obj, "ManifestError") then
            results[#results + 1] = { id = case.id, expectation = expectation, ok = false, message = "manifest violation: " .. err_obj.message }
        else
            local msg
            if errors.is_error(err_obj) then msg = tostring(err_obj) else msg = type(err_obj) .. ": " .. tostring(err_obj) end
            results[#results + 1] = { id = case.id, expectation = expectation, ok = false, message = "unexpected " .. msg }
        end
    end
    return results
end

function M.summarize(results, title, verbose)
    local order = {}
    local by_kind = {}
    for _, r in ipairs(results) do
        if by_kind[r.expectation] == nil then
            by_kind[r.expectation] = { pass = 0, fail = 0 }
            order[#order + 1] = r.expectation
        end
        if r.ok then by_kind[r.expectation].pass = by_kind[r.expectation].pass + 1
        else by_kind[r.expectation].fail = by_kind[r.expectation].fail + 1 end
    end
    local failures = {}
    for _, r in ipairs(results) do
        if not r.ok then
            failures[#failures + 1] = r
            local msg = r.message
            if not verbose then msg = msg:match("^[^\n]*") or "" end
            io.write("FAIL " .. r.id .. " [" .. r.expectation .. "]: " .. msg .. "\n")
        end
    end
    local passed = 0
    for _, r in ipairs(results) do if r.ok then passed = passed + 1 end end
    io.write("\n" .. title .. ": " .. tostring(passed) .. "/" .. tostring(#results) .. " passed\n")
    for _, kind in ipairs(order) do
        local c = by_kind[kind]
        io.write(string.format("  %-16s pass %4d  fail %4d\n", kind, c.pass, c.fail))
    end
    return { title = title, total = #results, passed = passed, order = order, by_kind = by_kind, failures = failures }
end

function M.summary_json(summary)
    local obj = json.object()
    obj.suite = summary.title
    obj.total = summary.total
    obj.passed = summary.passed
    local by = json.object()
    for _, kind in ipairs(summary.order) do
        local o = json.object()
        o.pass = summary.by_kind[kind].pass
        o.fail = summary.by_kind[kind].fail
        by[kind] = o
    end
    obj.byExpectation = by
    local failures = json.array()
    for _, r in ipairs(summary.failures) do
        local o = json.object()
        o.id = r.id
        o.expectation = r.expectation
        o.message = r.message
        failures[#failures + 1] = o
    end
    obj.failures = failures
    return json.encode(obj)
end

function M.parse_args(argv, default_suite, description)
    local opts = { suite = default_suite, json = nil, verbose = false }
    local i = 1
    while i <= #argv do
        local a = argv[i]
        if a == "--suite" then
            i = i + 1
            if argv[i] == nil then io.stderr:write("missing value for --suite\n"); return nil end
            opts.suite = argv[i]
        elseif a == "--json" then
            i = i + 1
            if argv[i] == nil then io.stderr:write("missing value for --json\n"); return nil end
            opts.json = argv[i]
        elseif a == "--verbose" or a == "-v" then
            opts.verbose = true
        elseif a == "-h" or a == "--help" then
            io.write("Usage: lua run_conformance.lua [--suite DIR] [--json OUT] [--verbose]\n")
            os.exit(0)
        else
            io.stderr:write("unknown argument: " .. a .. "\n")
            return nil
        end
        i = i + 1
    end
    return opts
end

function M.main(argv, runner_suite, title, default_suite)
    local opts = M.parse_args(argv, default_suite, title)
    if not opts then os.exit(2) end
    local ok, results = pcall(M.run_suite, opts.suite)
    if not ok then
        if M.is_runner_error(results, "ManifestError") then
            io.stderr:write("manifest rejected: " .. results.message .. "\n")
            os.exit(2)
        end
        io.stderr:write(tostring(results) .. "\n")
        os.exit(2)
    end
    local summary = M.summarize(results, title, opts.verbose)
    if opts.json then
        local file = io.open(opts.json, "w")
        if file then file:write(M.summary_json(summary)); file:close() end
    end
    os.exit(summary.passed == summary.total and 0 or 1)
end

if arg and arg[0] and arg[0]:match("run_conformance%.lua$") and not arg[0]:match("run_schema_conformance%.lua$") then
    local dir = arg[0]:match("^(.*/)") or "./"
    M.main({ table.unpack(arg, 1) }, M.run_suite, "language conformance", dir .. "../../conformance")
end

return M
