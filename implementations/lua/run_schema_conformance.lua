#!/usr/bin/env lua
-- Runner for the Riffle schema version 0.1.0 conformance suite.
local script = arg and arg[0] or "run_schema_conformance.lua"
local script_dir = script:match("^(.*/)") or "./"
package.path = script_dir .. "?.lua;" .. script_dir .. "?/init.lua;" .. package.path

local riffle = require("riffle")
local json = require("riffle.json")
local errors = require("riffle.errors")
local model = require("riffle.model")
local run_conformance = require("run_conformance")

local M = {}

local function manifest_error(message) error({ __runner_error = "ManifestError", message = message }, 0) end
local function case_failure(message) error({ __runner_error = "CaseFailure", message = message }, 0) end

local TOP_FIELDS = { schemaVersion = true, cases = true }
local CASE_FIELDS = {
    ["schema-valid"] = { required = { schema = true }, optional = {} },
    ["schema-invalid"] = { required = { schema = true, problems = true }, optional = {} },
    ["document"] = { required = { schema = true, input = true, problems = true }, optional = {} },
    ["defaults"] = { required = { schema = true, input = true }, optional = { expectedCanonical = true, problems = true } },
    ["pattern-valid"] = { required = { pattern = true, matches = true, nonMatches = true }, optional = {} },
    ["pattern-invalid"] = { required = { pattern = true }, optional = {} },
    ["stream-document"] = { required = { input = true, problems = true }, optional = { schema = true, schemas = true } },
    ["stream-defaults"] = { required = { input = true }, optional = { schema = true, schemas = true, expectedCanonical = true, problems = true } },
    ["stream-misconfigured"] = { required = { schemas = true, input = true }, optional = {} },
}
local PROBLEM_FIELDS = { category = true, path = true, line = true }
local STREAM_PROBLEM_FIELDS = { category = true, path = true, line = true, document = true }
local STREAM_EXPECTATIONS = { ["stream-document"] = true, ["stream-defaults"] = true, ["stream-misconfigured"] = true }
local HARNESS_PATTERN_PATH = "/root/keys/value/pattern"

local function has(obj, key) return obj[key] ~= nil end

function M.check_manifest(manifest)
    if not json.is_object(manifest) then manifest_error("manifest is not a JSON object") end
    for field in pairs(manifest) do
        if not TOP_FIELDS[field] then manifest_error("undefined manifest field(s) " .. field) end
    end
    if manifest.schemaVersion ~= 1 then manifest_error("schemaVersion must be 1") end
    if not json.is_array(manifest.cases) then manifest_error("cases must be an array") end
    local seen = {}
    for _, case in ipairs(manifest.cases) do
        if not json.is_object(case) or type(case.id) ~= "string" then manifest_error("every case needs a string id") end
        if seen[case.id] then manifest_error("duplicate case id " .. case.id) end
        seen[case.id] = true
    end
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
    if (expectation == "defaults" or expectation == "stream-defaults")
        and (has(case, "expectedCanonical") == has(case, "problems")) then
        manifest_error("a " .. expectation .. " case has exactly one of expectedCanonical or problems")
    end
    if (expectation == "stream-document" or expectation == "stream-defaults")
        and (has(case, "schema") == has(case, "schemas")) then
        manifest_error("a " .. expectation .. " case has exactly one of schema or schemas")
    end
    if has(case, "schemas") then
        if not json.is_array(case.schemas) or #case.schemas == 0 then manifest_error("schemas must be a non-empty array of strings") end
        for _, s in ipairs(case.schemas) do
            if type(s) ~= "string" then manifest_error("schemas must be a non-empty array of strings") end
        end
    end
    local fields = STREAM_EXPECTATIONS[expectation] and STREAM_PROBLEM_FIELDS or PROBLEM_FIELDS
    if has(case, "problems") then
        if not json.is_array(case.problems) then manifest_error("problems must be an array") end
        for _, problem in ipairs(case.problems) do
            if not json.is_object(problem) then manifest_error("a problem has the required fields") end
            local count = 0
            for k in pairs(problem) do
                if not fields[k] then manifest_error("a problem has an undefined field: " .. k) end
                count = count + 1
            end
            local want = 0
            for _ in pairs(fields) do want = want + 1 end
            if count ~= want then manifest_error("a problem has exactly the required fields") end
        end
    end
    for _, field in ipairs({ "matches", "nonMatches" }) do
        if case[field] ~= nil then
            if not json.is_array(case[field]) then manifest_error(field .. " must be an array of strings") end
            for _, t in ipairs(case[field]) do
                if type(t) ~= "string" then manifest_error(field .. " must be an array of strings") end
            end
        end
    end
    if has(case, "pattern") and type(case.pattern) ~= "string" then
        manifest_error("pattern must be a string")
    end
end

local function expected_problems(case)
    local out = {}
    for i, p in ipairs(case.problems) do out[i] = { category = p.category, path = p.path, line = p.line } end
    return out
end

local function got_problems(problems)
    local out = {}
    for i, p in ipairs(problems) do out[i] = { category = p.category, path = p:path_text(), line = p.line } end
    return out
end

local function compare(got, want)
    local function same(a, b)
        if #a ~= #b then return false end
        for i = 1, #a do
            if a[i].category ~= b[i].category or a[i].path ~= b[i].path or a[i].line ~= b[i].line then return false end
        end
        return true
    end
    if same(got, want) then return end
    local lines = { "problem lists differ", "  got:" }
    if #got == 0 then lines[#lines + 1] = "    (none)" end
    for _, g in ipairs(got) do
        lines[#lines + 1] = "    {" .. tostring(g.category) .. ", " .. tostring(g.path) .. ", " .. tostring(g.line) .. "}"
    end
    lines[#lines + 1] = "  expected:"
    if #want == 0 then lines[#lines + 1] = "    (none)" end
    for _, w in ipairs(want) do
        lines[#lines + 1] = "    {" .. tostring(w.category) .. ", " .. tostring(w.path) .. ", " .. tostring(w.line) .. "}"
    end
    case_failure(table.concat(lines, "\n"))
end

local function read_bytes(suite, relative)
    local path = suite .. "/" .. relative
    local file, err = io.open(path, "rb")
    if not file then error("cannot read " .. path .. ": " .. tostring(err), 0) end
    local data = file:read("*a")
    file:close()
    return data
end

local function load_schema_file(suite, relative)
    local data = read_bytes(suite, relative)
    local ok, result = pcall(riffle.load_schema, data)
    if ok then return result end
    if errors.is_error(result, "parse") then
        case_failure("schema does not parse: " .. result.category .. " at line " .. tostring(result.line))
    end
    error(result, 0)
end

local function load_ok(suite, relative)
    local ok, result = pcall(load_schema_file, suite, relative)
    if ok then return result end
    if errors.is_error(result, "schema") then
        local lines = { "schema did not load:" }
        for _, p in ipairs(got_problems(result.problems)) do
            lines[#lines + 1] = "    {" .. tostring(p.category) .. ", " .. tostring(p.path) .. ", " .. tostring(p.line) .. "}"
        end
        case_failure(table.concat(lines, "\n"))
    end
    error(result, 0)
end

local function parse_input(suite, relative)
    local data = read_bytes(suite, relative)
    local ok, result = pcall(riffle.parse_one, data)
    if ok then return result end
    if errors.is_error(result, "parse") then
        case_failure("document does not parse: " .. result.category .. " at line " .. tostring(result.line))
    end
    error(result, 0)
end

function M.run_schema_valid(suite, case)
    load_ok(suite, case.schema)
end

function M.run_schema_invalid(suite, case)
    local ok, result = pcall(load_schema_file, suite, case.schema)
    if ok then case_failure("schema loaded, expected problems") end
    if not errors.is_error(result, "schema") then error(result, 0) end
    compare(got_problems(result.problems), expected_problems(case))
end

function M.run_document(suite, case)
    local schema = load_ok(suite, case.schema)
    local doc = parse_input(suite, case.input)
    compare(got_problems(schema:validate(doc)), expected_problems(case))
end

function M.run_defaults(suite, case)
    local schema = load_ok(suite, case.schema)
    local doc = parse_input(suite, case.input)
    local ok, filled = pcall(function() return schema:apply_defaults(doc) end)
    if not ok then
        if errors.is_error(filled, "validation") then
            if case.problems == nil then
                local lines = { "defaults reported problems:" }
                for _, p in ipairs(got_problems(filled.problems)) do
                    lines[#lines + 1] = "    " .. tostring(p.category) .. " " .. tostring(p.path) .. " " .. tostring(p.line)
                end
                case_failure(table.concat(lines, "\n"))
            end
            compare(got_problems(filled.problems), expected_problems(case))
            return
        end
        error(filled, 0)
    end
    if case.problems ~= nil then case_failure("defaults succeeded, expected problems") end
    local out = riffle.write({ filled })
    local expected = read_bytes(suite, case.expectedCanonical)
    if out ~= expected then
        case_failure("canonical bytes differ\n--- got ---\n" .. string.format("%q", out) .. "\n--- expected ---\n" .. string.format("%q", expected))
    end
end

local function stream_schemas(suite, case)
    if case.schema ~= nil then return load_ok(suite, case.schema) end
    local schemas = {}
    for i, relative in ipairs(case.schemas) do schemas[i] = load_ok(suite, relative) end
    return schemas
end

local function parse_stream(suite, relative)
    local data = read_bytes(suite, relative)
    local ok, docs = pcall(riffle.parse, data)
    if ok then return docs end
    if errors.is_error(docs, "parse") then
        case_failure("stream does not parse: " .. docs.category .. " at line " .. tostring(docs.line))
    end
    error(docs, 0)
end

local function expected_stream_problems(case)
    local out = {}
    for i, p in ipairs(case.problems) do
        out[i] = { document = p.document, category = p.category, path = p.path, line = p.line }
    end
    return out
end

local function got_stream_problems(problems)
    local out = {}
    for i, p in ipairs(problems) do
        out[i] = { document = p.document, category = p.problem.category, path = p.problem:path_text(), line = p.problem.line }
    end
    return out
end

local function compare_stream(got, want)
    local function same(a, b)
        if #a ~= #b then return false end
        for i = 1, #a do
            if a[i].document ~= b[i].document or a[i].category ~= b[i].category
                or a[i].path ~= b[i].path or a[i].line ~= b[i].line then return false end
        end
        return true
    end
    if same(got, want) then return end
    local lines = { "problem lists differ", "  got:" }
    if #got == 0 then lines[#lines + 1] = "    (none)" end
    for _, g in ipairs(got) do
        lines[#lines + 1] = "    doc " .. tostring(g.document) .. " " .. tostring(g.category) .. " " .. tostring(g.path) .. " " .. tostring(g.line)
    end
    lines[#lines + 1] = "  expected:"
    if #want == 0 then lines[#lines + 1] = "    (none)" end
    for _, w in ipairs(want) do
        lines[#lines + 1] = "    doc " .. tostring(w.document) .. " " .. tostring(w.category) .. " " .. tostring(w.path) .. " " .. tostring(w.line)
    end
    case_failure(table.concat(lines, "\n"))
end

function M.run_stream_document(suite, case)
    local schemas = stream_schemas(suite, case)
    local documents = parse_stream(suite, case.input)
    local ok, result = pcall(riffle.validate_documents, documents, schemas)
    if not ok then error(result, 0) end
    compare_stream(got_stream_problems(result), expected_stream_problems(case))
end

function M.run_stream_defaults(suite, case)
    local schemas = stream_schemas(suite, case)
    local documents = parse_stream(suite, case.input)
    local ok, filled = pcall(riffle.apply_defaults_documents, documents, schemas)
    if not ok then
        if errors.is_error(filled, "stream_validation") then
            if case.problems == nil then case_failure("stream defaults reported problems") end
            compare_stream(got_stream_problems(filled.problems), expected_stream_problems(case))
            return
        end
        error(filled, 0)
    end
    if case.problems ~= nil then case_failure("stream defaults succeeded, expected problems") end
    local out = riffle.write(filled)
    local expected = read_bytes(suite, case.expectedCanonical)
    if out ~= expected then
        case_failure("canonical bytes differ\n--- got ---\n" .. string.format("%q", out) .. "\n--- expected ---\n" .. string.format("%q", expected))
    end
end

function M.run_stream_misconfigured(suite, case)
    local schemas = stream_schemas(suite, case)
    local documents = parse_stream(suite, case.input)
    local ok, result = pcall(riffle.validate_documents, documents, schemas)
    if ok then case_failure("stream validation accepted a misconfigured schema list") end
    if not errors.is_error(result, "configuration") then error(result, 0) end
end

local function harness_schema(pattern)
    local value_node = model.map({
        { "type", model.str("string") },
        { "pattern", model.str(pattern) },
    })
    local keys = model.map({ { "value", value_node } })
    local root = model.map({
        { "type", model.str("map") },
        { "keys", keys },
    })
    local tree = model.map({
        { "riffleSchema", model.str("0.1.0") },
        { "root", root },
    })
    return riffle.load_schema(riffle.write({ tree }))
end

function M.run_pattern_valid(suite, case)
    local ok, schema = pcall(harness_schema, case.pattern)
    if not ok then
        if errors.is_error(schema, "schema") then
            local lines = { "pattern rejected:" }
            for _, p in ipairs(got_problems(schema.problems)) do
                lines[#lines + 1] = "    " .. tostring(p.category) .. " " .. tostring(p.path) .. " " .. tostring(p.line)
            end
            case_failure(table.concat(lines, "\n"))
        end
        error(schema, 0)
    end
    for _, text in ipairs(case.matches) do
        local document = model.map({ { "value", model.str(text) } })
        local problems = schema:validate(document)
        if #problems > 0 then
            local got = got_problems(problems)
            local parts = {}
            for _, p in ipairs(got) do parts[#parts + 1] = p.category .. "@" .. p.path end
            case_failure("pattern should match " .. string.format("%q", text) .. ", got " .. table.concat(parts, ","))
        end
    end
    for _, text in ipairs(case.nonMatches) do
        local document = model.map({ { "value", model.str(text) } })
        local problems = schema:validate(document)
        local got = got_problems(problems)
        if #got ~= 1 or got[1].category ~= "PATTERN_MISMATCH" or got[1].path ~= "/value" then
            local parts = {}
            for _, p in ipairs(got) do parts[#parts + 1] = p.category .. "@" .. p.path end
            case_failure("pattern should not match " .. string.format("%q", text) .. ", got " .. table.concat(parts, ","))
        end
    end
end

function M.run_pattern_invalid(suite, case)
    local ok, schema = pcall(harness_schema, case.pattern)
    if ok then case_failure("pattern accepted, expected INVALID_PATTERN") end
    if not errors.is_error(schema, "schema") then error(schema, 0) end
    local got = got_problems(schema.problems)
    if #got ~= 1 or got[1].category ~= "INVALID_PATTERN" or got[1].path ~= HARNESS_PATTERN_PATH then
        local parts = {}
        for _, p in ipairs(got) do parts[#parts + 1] = p.category .. "@" .. p.path end
        case_failure("got " .. table.concat(parts, ","))
    end
end

M.RUNNERS = {
    ["schema-valid"] = M.run_schema_valid,
    ["schema-invalid"] = M.run_schema_invalid,
    ["document"] = M.run_document,
    ["defaults"] = M.run_defaults,
    ["pattern-valid"] = M.run_pattern_valid,
    ["pattern-invalid"] = M.run_pattern_invalid,
    ["stream-document"] = M.run_stream_document,
    ["stream-defaults"] = M.run_stream_defaults,
    ["stream-misconfigured"] = M.run_stream_misconfigured,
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
        elseif run_conformance.is_runner_error(err_obj, "CaseFailure") then
            results[#results + 1] = { id = case.id, expectation = expectation, ok = false, message = err_obj.message }
        elseif run_conformance.is_runner_error(err_obj, "ManifestError") then
            results[#results + 1] = { id = case.id, expectation = expectation, ok = false, message = "manifest violation: " .. err_obj.message }
        else
            local msg
            if errors.is_error(err_obj) then msg = tostring(err_obj) else msg = type(err_obj) .. ": " .. tostring(err_obj) end
            results[#results + 1] = { id = case.id, expectation = expectation, ok = false, message = "unexpected " .. msg }
        end
    end
    return results
end

if arg and arg[0] and arg[0]:match("run_schema_conformance%.lua$") then
    local dir = arg[0]:match("^(.*/)") or "./"
    local opts = run_conformance.parse_args({ table.unpack(arg, 1) }, dir .. "../../conformance/schema")
    if not opts then os.exit(2) end
    local ok, results = pcall(M.run_suite, opts.suite)
    if not ok then
        if run_conformance.is_runner_error(results, "ManifestError") or errors.is_error(results, "configuration") then
            io.stderr:write("manifest rejected: " .. tostring(results.message or results) .. "\n")
            os.exit(2)
        end
        io.stderr:write(tostring(results) .. "\n")
        os.exit(2)
    end
    local summary = run_conformance.summarize(results, "schema conformance", opts.verbose)
    if opts.json then
        local f = io.open(opts.json, "w")
        if f then f:write(run_conformance.summary_json(summary)); f:close() end
    end
    os.exit(summary.passed == summary.total and 0 or 1)
end

return M
