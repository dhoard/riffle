-- Riffle schemas, version 0.1.0 (SCHEMA_SPEC.md): loading, validation, defaults.
local errors = require("riffle.errors")
local model = require("riffle.model")
local access = require("riffle.access")
local path_mod = require("riffle.path")
local parser = require("riffle.parser")
local writer = require("riffle.writer")
local pattern_mod = require("riffle.pattern")
local utf8 = require("riffle.utf8")

local M = {}

local SCALARS = { string = true, integer = true, decimal = true, boolean = true }
local CONSTRAINTS = {
    string = { minLength = true, maxLength = true, notBlank = true, pattern = true },
    integer = { min = true, max = true },
    decimal = { min = true, max = true, minExclusive = true, maxExclusive = true },
}
local KIND_ALTERNATIVES = { "string", "map", "array", "null" }
local ALTERNATIVE_TYPES = {
    string = { string = true, integer = true, decimal = true, boolean = true },
    map = { map = true, taggedUnion = true },
    array = { array = true },
    null = { null = true },
}
local ALTERNATIVE_FITS = {
    string = { string = true, integer = true, decimal = true, boolean = true },
    map = { map = true, taggedUnion = true },
    array = { array = true },
    null = { null = true },
}

local function append_path(path, seg)
    local out = {}
    for i = 1, #path do out[i] = path[i] end
    out[#out + 1] = seg
    return out
end

local function key_path(path, key) return append_path(path, path_mod.key_segment(key)) end
local function index_path(path, index) return append_path(path, path_mod.index_segment(index)) end

local Problem = {}
Problem.__index = Problem

local function new_problem(category, path, line, column, reason)
    return setmetatable({ category = category, path = path, line = line, column = column, reason = reason }, Problem)
end

function Problem:path_text() return path_mod.render_path(self.path) end

function Problem:__tostring()
    local where = self.line and (" (line " .. tostring(self.line) .. ")") or ""
    return self.category .. " at " .. self:path_text() .. where .. ": " .. tostring(self.reason)
end

M.Problem = Problem

local function has_entry(map, key)
    return map.index[key] ~= nil
end

-- Read the embedded package-local meta-schema text.
local function read_meta_schema_text()
    local info = debug.getinfo(1, "S")
    local source = info.source or ""
    local dir = source:match("^@(.*/)") or "./"
    local file = io.open(dir .. "meta-schema.riffle", "rb")
    if not file then
        file = io.open("riffle/meta-schema.riffle", "rb")
    end
    if not file then error("cannot read embedded meta-schema.riffle") end
    local text = file:read("*a")
    file:close()
    return text
end

M.META_SCHEMA_TEXT = read_meta_schema_text()

-- ---------------------------------------------------------------------------------------------
-- Schema nodes

local function count_value(value)
    if value == nil then return nil end
    return access.interpret_int64(value.text)
end
local function int_or_none(value)
    if value == nil then return nil end
    return access.interpret_int64(value.text)
end
local function dec_or_none(value)
    if value == nil then return nil end
    return access.interpret_decimal(value.text)
end
local function try_compile(text)
    local ok, result = pcall(pattern_mod.compile_pattern, text)
    if ok then return result, nil end
    return nil, tostring(result)
end

local SNode = {}

local function new_snode(value, path, member)
    local e = value.index
    local node = {
        value = value, path = path, line = value.line, column = value.column, member = member,
        type = e.type.text,
        keys = {}, keys_order = {},
        other_keys = nil, items = nil,
        cases = {}, cases_order = {}, alts = {},
        definition = nil,
        optional = e.optional ~= nil,
        default = e.default,
        min_length = nil, max_length = nil, not_blank = false,
        pattern_text = nil, pattern = nil, pattern_error = nil,
        values = nil,
        min = nil, max = nil, min_excl = false, max_excl = false,
        key_pattern_text = nil, key_pattern = nil, key_pattern_error = nil,
        min_keys = nil, max_keys = nil, rules = {},
        min_items = nil, max_items = nil, unique = false, unique_key = nil,
        discriminator = nil,
    }
    local t = node.type
    if t == "string" then
        node.min_length = count_value(e.minLength)
        node.max_length = count_value(e.maxLength)
        node.not_blank = has_entry(value, "notBlank")
        if e.pattern ~= nil then
            node.pattern_text = e.pattern.text
            node.pattern, node.pattern_error = try_compile(node.pattern_text)
        end
        if e.values ~= nil then node.values = e.values.items end
    elseif t == "integer" then
        node.min = int_or_none(e.min)
        node.max = int_or_none(e.max)
        if e.values ~= nil then node.values = e.values.items end
    elseif t == "decimal" then
        node.min = dec_or_none(e.min)
        node.max = dec_or_none(e.max)
        node.min_excl = has_entry(value, "minExclusive")
        node.max_excl = has_entry(value, "maxExclusive")
        if e.values ~= nil then node.values = e.values.items end
    elseif t == "map" then
        if e.keyPattern ~= nil then
            node.key_pattern_text = e.keyPattern.text
            node.key_pattern, node.key_pattern_error = try_compile(node.key_pattern_text)
        end
        node.min_keys = count_value(e.minKeys)
        node.max_keys = count_value(e.maxKeys)
        if e.rules ~= nil then node.rules = e.rules.items end
    elseif t == "array" then
        node.min_items = count_value(e.minItems)
        node.max_items = count_value(e.maxItems)
        node.unique = has_entry(value, "unique")
        if e.uniqueKey ~= nil then node.unique_key = e.uniqueKey.text end
    elseif t == "ref" then
        node.definition = e.definition.text
    elseif t == "taggedUnion" then
        node.discriminator = e.discriminator.text
    end
    return node
end

local function build_nodes(doc)
    local defs, defs_order = {}, {}
    local stack = {}
    local root = new_snode(doc.index.root, { path_mod.key_segment("root") }, false)
    stack[#stack + 1] = root
    local definitions = doc.index.definitions
    if definitions and definitions.kind == "map" then
        for _, entry in ipairs(definitions.entries) do
            local node = new_snode(entry.value, { path_mod.key_segment("definitions"), path_mod.key_segment(entry.key) }, false)
            defs[entry.key] = node
            defs_order[#defs_order + 1] = entry.key
            stack[#stack + 1] = node
        end
    end
    while #stack > 0 do
        local node = table.remove(stack)
        local e = node.value.index
        if node.type == "map" then
            local keys = e.keys
            if keys and keys.kind == "map" then
                local keys_path = append_path(node.path, path_mod.key_segment("keys"))
                for _, entry in ipairs(keys.entries) do
                    local child = new_snode(entry.value, key_path(keys_path, entry.key), true)
                    node.keys[entry.key] = child
                    node.keys_order[#node.keys_order + 1] = entry.key
                    stack[#stack + 1] = child
                end
            end
            if e.otherKeys ~= nil then
                node.other_keys = new_snode(e.otherKeys, append_path(node.path, path_mod.key_segment("otherKeys")), false)
                stack[#stack + 1] = node.other_keys
            end
        elseif node.type == "array" then
            node.items = new_snode(e.items, append_path(node.path, path_mod.key_segment("items")), false)
            stack[#stack + 1] = node.items
        elseif node.type == "taggedUnion" then
            local cases_path = append_path(node.path, path_mod.key_segment("cases"))
            for _, entry in ipairs(e.cases.entries) do
                local child = new_snode(entry.value, key_path(cases_path, entry.key), false)
                node.cases[entry.key] = child
                node.cases_order[#node.cases_order + 1] = entry.key
                stack[#stack + 1] = child
            end
        elseif node.type == "kindUnion" then
            for _, alt in ipairs(KIND_ALTERNATIVES) do
                if e[alt] ~= nil then
                    local child = new_snode(e[alt], append_path(node.path, path_mod.key_segment(alt)), false)
                    node.alts[alt] = child
                    stack[#stack + 1] = child
                end
            end
        end
    end
    return root, defs, defs_order
end

local function resolve_node(node, defs)
    local seen = {}
    while node ~= nil and node.type == "ref" do
        if seen[node] then return nil end
        seen[node] = true
        node = defs[node.definition]
    end
    return node
end

local function walk_children(node)
    local out = {}
    for _, name in ipairs(node.keys_order) do out[#out + 1] = node.keys[name] end
    if node.other_keys ~= nil then out[#out + 1] = node.other_keys end
    if node.items ~= nil then out[#out + 1] = node.items end
    for _, name in ipairs(node.cases_order) do out[#out + 1] = node.cases[name] end
    for _, alt in ipairs(KIND_ALTERNATIVES) do
        if node.alts[alt] ~= nil then out[#out + 1] = node.alts[alt] end
    end
    return out
end

local function document_children(node)
    local out = {}
    for _, entry in ipairs(node.value.entries) do
        local kw = entry.key
        if kw == "keys" and node.type == "map" then
            for _, name in ipairs(node.keys_order) do out[#out + 1] = node.keys[name] end
        elseif kw == "otherKeys" and node.type == "map" then
            out[#out + 1] = node.other_keys
        elseif kw == "items" and node.type == "array" then
            out[#out + 1] = node.items
        elseif kw == "cases" and node.type == "taggedUnion" then
            for _, name in ipairs(node.cases_order) do out[#out + 1] = node.cases[name] end
        elseif node.type == "kindUnion" then
            if kw == "string" or kw == "map" or kw == "array" or kw == "null" then
                out[#out + 1] = node.alts[kw]
            end
        end
    end
    return out
end

local function has_unusable_reference(node, defs)
    local seen = {}
    local pending = { node }
    while #pending > 0 do
        local current = table.remove(pending)
        if not seen[current] then
            seen[current] = true
            if resolve_node(current, defs) == nil then return true end
            for kind, alt in pairs(current.alts) do
                local resolved = resolve_node(alt, defs)
                if resolved == nil or not ALTERNATIVE_FITS[kind][resolved.type] then return true end
            end
            for _, case in pairs(current.cases) do
                local resolved = resolve_node(case, defs)
                if resolved == nil or resolved.type ~= "map" then return true end
            end
            for _, child in ipairs(walk_children(current)) do pending[#pending + 1] = child end
            if current.type == "ref" then
                local target = defs[current.definition]
                if target then pending[#pending + 1] = target end
            end
        end
    end
    return false
end

-- ---------------------------------------------------------------------------------------------
-- Validation (SCHEMA_SPEC §12)

local Validator = {}
Validator.__index = Validator

local function new_validator(defs, lenient)
    return setmetatable({ defs = defs, lenient = lenient or false, problems = {}, interner = model.new_interner(), allowed = {} }, Validator)
end

function Validator:add(category, path, value, reason, at_key)
    local line = value and value.line or nil
    local column = nil
    if not at_key and value then column = value.column end
    self.problems[#self.problems + 1] = new_problem(category, path, line, column, reason)
end

function Validator:select(value, node, path)
    local seen = {}
    while true do
        if seen[node] then return nil end
        seen[node] = true
        if node.type == "ref" then
            local target = self.defs[node.definition]
            if target == nil then return nil end
            node = target
        elseif node.type == "kindUnion" then
            local alt = node.alts[value.kind]
            if alt == nil then
                self:add("WRONG_KIND", path, value, "no kindUnion alternative accepts this kind")
                return nil
            end
            node = alt
        elseif node.type == "taggedUnion" then
            if value.kind ~= "map" then
                self:add("WRONG_KIND", path, value, "a taggedUnion requires a map")
                return nil
            end
            local disc = node.discriminator
            local member = value.index[disc]
            if member == nil then
                self:add("MISSING", key_path(path, disc), value, "missing discriminator '" .. disc .. "'")
                return nil
            end
            if member.kind ~= "string" then
                self:add("WRONG_KIND", key_path(path, disc), member, "the discriminator must be a string")
                return nil
            end
            local case = node.cases[member.text]
            if case == nil then
                local allowed = table.concat(node.cases_order, ", ")
                self:add("NOT_ALLOWED", key_path(path, disc), member, "discriminator is not one of: " .. allowed)
                return nil
            end
            node = case
        else
            return node
        end
    end
end

local function try_interpret_int64(text)
    local ok, result = pcall(access.interpret_int64, text)
    if ok then return result, nil end
    return nil, result.category
end

local function try_interpret_decimal(text)
    local ok, result = pcall(access.interpret_decimal, text)
    if ok then return result, nil end
    return nil, result.category
end

function Validator:comparison_key(value, type_name)
    if value.kind == "string" then
        if type_name == "integer" then
            local ok, number = pcall(access.interpret_int64, value.text)
            if ok then return "i:" .. tostring(access.RDecimal.from_int(number)) end
        elseif type_name == "decimal" then
            local ok, number = pcall(access.interpret_decimal, value.text)
            if ok then return "d:" .. tostring(number) end
        end
    end
    return "v:" .. tostring(self.interner:ident(value))
end

function Validator:scalar_type(node)
    local resolved = node ~= nil and resolve_node(node, self.defs) or nil
    if resolved ~= nil and SCALARS[resolved.type] then return resolved.type end
    return nil
end

function Validator:allowed_keys(node)
    local cached = self.allowed[node]
    if cached == nil then
        cached = {}
        for _, value in ipairs(node.values) do
            cached[self:comparison_key(value, node.type)] = true
        end
        self.allowed[node] = cached
    end
    return cached
end

function Validator:validate(value, node, path)
    node = self:select(value, node, path)
    if node == nil then return end
    local t = node.type
    if t == "any" then return end
    if t == "null" then
        if value.kind ~= "null" then self:add("WRONG_KIND", path, value, "expected null") end
        return
    end
    if SCALARS[t] then
        if value.kind ~= "string" then
            self:add("WRONG_KIND", path, value, "expected a string (" .. t .. ")")
            return
        end
        self:check_scalar(value, node, path)
        return
    end
    if t == "map" then
        if value.kind ~= "map" then
            self:add("WRONG_KIND", path, value, "expected a map")
            return
        end
        self:check_map(value, node, path)
        return
    end
    if t == "array" then
        if value.kind ~= "array" then
            self:add("WRONG_KIND", path, value, "expected an array")
            return
        end
        self:check_array(value, node, path)
        return
    end
end

function Validator:check_scalar(value, node, path)
    local text = value.text
    local t = node.type
    if t == "integer" then
        local number, category = try_interpret_int64(text)
        if number == nil then
            self:add(category, path, value, category == "INVALID_FORMAT" and "not a 64-bit integer" or "outside the signed 64-bit range")
            return
        end
        if node.min ~= nil and number < node.min then
            self:add("OUT_OF_RANGE", path, value, "below the minimum " .. tostring(node.min))
        elseif node.max ~= nil and number > node.max then
            self:add("OUT_OF_RANGE", path, value, "above the maximum " .. tostring(node.max))
        end
        if node.values ~= nil then
            local key = "i:" .. tostring(access.RDecimal.from_int(number))
            if not self:allowed_keys(node)[key] then
                self:add("NOT_ALLOWED", path, value, "not one of the allowed values")
            end
        end
        return
    end
    if t == "decimal" then
        local number, category = try_interpret_decimal(text)
        if number == nil then
            self:add(category, path, value, category == "INVALID_FORMAT" and "not a decimal" or "decimal exponent outside the supported range")
            return
        end
        if node.min ~= nil and (access.decimal_compare(number, node.min) < 0 or (node.min_excl and access.decimal_compare(number, node.min) == 0)) then
            self:add("OUT_OF_RANGE", path, value, "below the minimum")
        elseif node.max ~= nil and (access.decimal_compare(number, node.max) > 0 or (node.max_excl and access.decimal_compare(number, node.max) == 0)) then
            self:add("OUT_OF_RANGE", path, value, "above the maximum")
        end
        if node.values ~= nil and not self:allowed_keys(node)["d:" .. tostring(number)] then
            self:add("NOT_ALLOWED", path, value, "not one of the allowed values")
        end
        return
    end
    if t == "boolean" then
        if text ~= "true" and text ~= "false" then
            self:add("INVALID_FORMAT", path, value, "not a boolean (true or false)")
        end
        return
    end
    -- string
    if node.values ~= nil then
        if not self:allowed_keys(node)["v:" .. tostring(self.interner:ident(value))] then
            self:add("NOT_ALLOWED", path, value, "not one of the allowed values")
        end
        return
    end
    local length = utf8.codepoint_count(text)
    if length == nil then length = #text end
    if node.min_length ~= nil and length < node.min_length then
        self:add("INVALID_LENGTH", path, value, "shorter than minLength " .. tostring(node.min_length))
    elseif node.max_length ~= nil and length > node.max_length then
        self:add("INVALID_LENGTH", path, value, "longer than maxLength " .. tostring(node.max_length))
    end
    if node.not_blank and text:match("^[ \t\n\r]*$") then
        self:add("BLANK", path, value, "must not be blank")
    end
    if node.pattern ~= nil and not node.pattern:fullmatch(text) then
        self:add("PATTERN_MISMATCH", path, value, "does not match pattern " .. node.pattern_text)
    end
end

function Validator:unique_member_node(node, element, name)
    local seen = {}
    while node ~= nil do
        if seen[node] then return nil end
        seen[node] = true
        if node.type == "ref" then
            node = self.defs[node.definition]
        elseif node.type == "kindUnion" then
            node = node.alts["map"]
        elseif node.type == "taggedUnion" then
            local disc = element.index[node.discriminator]
            if disc ~= nil and disc.kind == "string" then
                node = node.cases[disc.text]
            else
                node = nil
            end
        else
            break
        end
    end
    if node == nil or node.type ~= "map" then return nil end
    local member = node.keys[name]
    if member == nil then member = node.other_keys end
    return member
end

function Validator:check_array(value, node, path)
    local items = value.items
    for index = 0, #items - 1 do
        self:validate(items[index + 1], node.items, index_path(path, index))
    end
    local count = #items
    if node.min_items ~= nil and count < node.min_items then
        self:add("INVALID_SIZE", path, value, "fewer than minItems " .. tostring(node.min_items))
    elseif node.max_items ~= nil and count > node.max_items then
        self:add("INVALID_SIZE", path, value, "more than maxItems " .. tostring(node.max_items))
    end
    if node.unique then
        local type_name = self:scalar_type(node.items)
        local seen = {}
        for index = 0, #items - 1 do
            local element = items[index + 1]
            local key = self:comparison_key(element, type_name)
            if seen[key] then
                self:add("DUPLICATE", index_path(path, index), element, "duplicates an earlier element")
            else
                seen[key] = true
            end
        end
    elseif node.unique_key ~= nil then
        local name = node.unique_key
        local seen = {}
        for index = 0, #items - 1 do
            local element = items[index + 1]
            if element.kind == "map" and element.index[name] ~= nil then
                local member_node = self:unique_member_node(node.items, element, name)
                local type_name = self:scalar_type(member_node)
                local key = self:comparison_key(element.index[name], type_name)
                if seen[key] then
                    self:add("DUPLICATE", index_path(path, index), element, "duplicates the '" .. name .. "' of an earlier element")
                else
                    seen[key] = true
                end
            end
        end
    end
end

function Validator:check_map(value, node, path)
    for _, entry in ipairs(value.entries) do
        local key, child = entry.key, entry.value
        local member = node.keys[key]
        local child_path = key_path(path, key)
        if member ~= nil then
            self:validate(child, member, child_path)
        elseif node.other_keys ~= nil then
            if node.key_pattern ~= nil and not node.key_pattern:fullmatch(key) then
                self:add("PATTERN_MISMATCH", child_path, child, "key does not match keyPattern " .. node.key_pattern_text, true)
            end
            self:validate(child, node.other_keys, child_path)
        else
            self:add("UNKNOWN_KEY", child_path, child, "key is not declared", true)
        end
    end
    for _, name in ipairs(node.keys_order) do
        local member = node.keys[name]
        if not member.optional and value.index[name] == nil then
            self:add("MISSING", key_path(path, name), value, "required member '" .. name .. "' is absent")
        end
    end
    local count = #value.entries
    if node.min_keys ~= nil and count < node.min_keys then
        self:add("INVALID_SIZE", path, value, "fewer than minKeys " .. tostring(node.min_keys))
    elseif node.max_keys ~= nil and count > node.max_keys then
        self:add("INVALID_SIZE", path, value, "more than maxKeys " .. tostring(node.max_keys))
    end
    for _, rule in ipairs(node.rules) do
        self:check_rule(rule, value, node, path)
    end
end

function Validator:check_rule(rule, value, node, path)
    local e = rule.index
    local name = e.rule.text
    local entries = value.index
    if name == "memberOf" then
        local key_name = e.key.text
        local array_name = e.array.text
        if entries[key_name] == nil or entries[array_name] == nil then return end
        local key_value = entries[key_name]
        local array_value = entries[array_name]
        if array_value.kind ~= "array" then return end
        local type_name = self:scalar_type(node.keys[key_name])
        local wanted = self:comparison_key(key_value, type_name)
        for _, element in ipairs(array_value.items) do
            if self:comparison_key(element, type_name) == wanted then return end
        end
        self:add("RULE_VIOLATION", key_path(path, key_name), key_value,
            "memberOf: '" .. key_name .. "' is not an element of '" .. array_name .. "'")
        return
    end
    local names = {}
    for i, item in ipairs(e.keys.items) do names[i] = item.text end
    local present = 0
    for _, n in ipairs(names) do if entries[n] ~= nil then present = present + 1 end end
    local ok
    if name == "exactlyOne" then ok = present == 1
    elseif name == "atMostOne" then ok = present <= 1
    elseif name == "allOrNone" then ok = present == 0 or present == #names
    elseif name == "requires" then ok = entries[e.key.text] == nil or present == #names
    else ok = true end
    if not ok then
        self:add("RULE_VIOLATION", path, value, name .. " rule on keys: " .. table.concat(names, ", "))
    end
end

local function validate_tree(defs, node, value, path, lenient)
    local validator = new_validator(defs, lenient)
    validator:validate(value, node, path)
    return validator.problems
end

-- ---------------------------------------------------------------------------------------------
-- Defaults (SCHEMA_SPEC §13)

local Filler = {}
Filler.__index = Filler

local function new_filler(defs)
    return setmetatable({ defs = defs }, Filler)
end

function Filler:select(value, node)
    local seen = {}
    while node ~= nil do
        if seen[node] then return nil end
        seen[node] = true
        if node.type == "ref" then
            node = self.defs[node.definition]
        elseif node.type == "kindUnion" then
            node = node.alts[value.kind]
        elseif node.type == "taggedUnion" then
            if value.kind ~= "map" then return nil end
            local disc = value.index[node.discriminator]
            if disc ~= nil and disc.kind == "string" then node = node.cases[disc.text] else node = nil end
        else
            return node
        end
    end
    return nil
end

function Filler:fill(value, node)
    local resolved = self:select(value, node)
    if resolved == nil then return value end
    if resolved.type == "map" and value.kind == "map" then
        local out = model.map(nil, value.line, value.column)
        for _, entry in ipairs(value.entries) do
            local key = entry.key
            local child = entry.value
            local member = resolved.keys[key]
            if member == nil then member = resolved.other_keys end
            if member ~= nil then
                model.map_set(out, key, self:fill(child, member))
            else
                model.map_set(out, key, child)
            end
        end
        for _, name in ipairs(resolved.keys_order) do
            local member = resolved.keys[name]
            if value.index[name] == nil and member.optional and member.default ~= nil then
                local inserted = model.clone_without_location(member.default)
                model.map_set(out, name, self:fill(inserted, member))
            end
        end
        return out
    end
    if resolved.type == "array" and value.kind == "array" then
        local items = {}
        for i, child in ipairs(value.items) do
            items[i] = self:fill(child, resolved.items)
        end
        return model.array(items, value.line, value.column)
    end
    return value
end

-- ---------------------------------------------------------------------------------------------
-- Schema

local DocumentProblem = {}
DocumentProblem.__index = DocumentProblem

local function new_document_problem(document, problem)
    return setmetatable({ document = document, problem = problem }, DocumentProblem)
end

function DocumentProblem:__tostring()
    return "document " .. tostring(self.document) .. ": " .. tostring(self.problem)
end

M.DocumentProblem = DocumentProblem

local Schema = {}
Schema.__index = Schema

local function new_schema(root, defs, defs_order)
    return setmetatable({ _is_schema = true, root = root, defs = defs, defs_order = defs_order }, Schema)
end

function Schema:validate(document)
    return validate_tree(self.defs, self.root, document, {})
end

function Schema:apply_defaults(document, max_depth)
    max_depth = model.resolve_max_depth(max_depth)
    local problems = self:validate(document)
    if #problems > 0 then error(errors.validation_error(problems)) end
    local result = new_filler(self.defs):fill(document, self.root)
    if model.tree_depth(result) > max_depth then
        error(errors.write_error("filled result exceeds the nesting limit of " .. tostring(max_depth), "RESOURCE_LIMIT_EXCEEDED"))
    end
    return result
end

-- ---------------------------------------------------------------------------------------------
-- Loading (SCHEMA_SPEC §11)

local Loader = {}
Loader.__index = Loader

local function new_loader(doc, root, defs, defs_order)
    return setmetatable({ doc = doc, root = root, defs = defs, defs_order = defs_order, problems = {} }, Loader)
end

function Loader:problem(category, path, value, reason)
    return new_problem(category, path, value.line, value.column, reason)
end

function Loader:run()
    local visited_defs = {}
    for _, entry in ipairs(self.doc.entries) do
        local top_key = entry.key
        if top_key == "root" then
            self:walk(self.root, visited_defs)
        elseif top_key == "definitions" then
            for _, name in ipairs(self.defs_order) do
                if not visited_defs[name] then
                    visited_defs[name] = true
                    self:walk(self.defs[name], visited_defs)
                end
            end
        end
    end
    self:unused_pass()
    self:circular_pass()
    return self.problems
end

function Loader:walk(start, visited_defs)
    local stack = { start }
    while #stack > 0 do
        local node = table.remove(stack)
        local found = self:check_node(node)
        if found ~= nil then self.problems[#self.problems + 1] = found end
        local children = walk_children(node)
        if node.type == "ref" and self.defs[node.definition] ~= nil and not visited_defs[node.definition] then
            visited_defs[node.definition] = true
            children[#children + 1] = self.defs[node.definition]
        end
        for i = #children, 1, -1 do stack[#stack + 1] = children[i] end
    end
end

function Loader:check_node(node)
    local checks = {
        self.check_constraints, self.check_patterns, self.check_tagged_union, self.check_kind_union,
        self.check_ref, self.check_root, self.check_default, self.check_rules,
    }
    for _, check in ipairs(checks) do
        local found = check(self, node)
        if found ~= nil then return found end
    end
    return nil
end

function Loader:check_constraints(node)
    local e = node.value.index
    local t = node.type
    local function bad(reason) return self:problem("INVALID_CONSTRAINT", node.path, node.value, reason) end
    if e.values ~= nil then
        local cs = CONSTRAINTS[t]
        if cs then
            for kw in pairs(cs) do
                if e[kw] ~= nil then return bad("values cannot be combined with another constraint") end
            end
        end
    end
    if node.min_length ~= nil and node.max_length ~= nil and node.min_length > node.max_length then
        return bad("minLength is greater than maxLength")
    end
    if t == "integer" and node.min ~= nil and node.max ~= nil and node.min > node.max then
        return bad("min is greater than max")
    end
    if t == "decimal" and node.min ~= nil and node.max ~= nil then
        local c = access.decimal_compare(node.min, node.max)
        if c > 0 or (c == 0 and (node.min_excl or node.max_excl)) then
            return bad("min and max leave an empty range")
        end
    end
    if node.min_keys ~= nil and node.max_keys ~= nil and node.min_keys > node.max_keys then
        return bad("minKeys is greater than maxKeys")
    end
    if node.min_items ~= nil and node.max_items ~= nil and node.min_items > node.max_items then
        return bad("minItems is greater than maxItems")
    end
    if t == "decimal" and ((node.min_excl and node.min == nil) or (node.max_excl and node.max == nil)) then
        return bad("an exclusive flag requires its bound")
    end
    if t == "map" and node.key_pattern_text ~= nil and node.other_keys == nil then
        return bad("keyPattern requires otherKeys")
    end
    if t == "array" and node.unique and node.unique_key ~= nil then
        return bad("unique and uniqueKey cannot both appear")
    end
    if not node.member and (e.optional ~= nil or e.default ~= nil) then
        return bad("optional and default are allowed only on a member node")
    end
    if e.default ~= nil and e.optional == nil then
        return bad("default requires optional : true")
    end
    if node.values ~= nil then
        local keyer = new_validator(self.defs)
        local seen = {}
        for _, item in ipairs(node.values) do
            local key = keyer:comparison_key(item, t)
            if seen[key] then return bad("values holds two equal entries") end
            seen[key] = true
        end
    end
    return nil
end

function Loader:check_patterns(node)
    local e = node.value.index
    if node.type == "string" and node.pattern_error ~= nil then
        return self:problem("INVALID_PATTERN", key_path(node.path, "pattern"), e.pattern,
            "not a valid I-Regexp: " .. node.pattern_error)
    end
    if node.type == "map" and node.key_pattern_error ~= nil then
        return self:problem("INVALID_PATTERN", key_path(node.path, "keyPattern"), e.keyPattern,
            "not a valid I-Regexp: " .. node.key_pattern_error)
    end
    return nil
end

function Loader:check_tagged_union(node)
    if node.type ~= "taggedUnion" then return nil end
    local disc = node.discriminator
    for _, name in ipairs(node.cases_order) do
        local case = node.cases[name]
        local resolved = resolve_node(case, self.defs)
        if resolved ~= nil then
            local usable = false
            if resolved.type == "map" then
                local member = resolved.keys[disc]
                if member ~= nil and not member.optional then
                    local member_resolved = resolve_node(member, self.defs)
                    usable = member_resolved == nil or member_resolved.type == "string"
                end
            end
            if not usable then
                return self:problem("INVALID_CONSTRAINT", case.path, case.value,
                    "case must be a map declaring '" .. disc .. "' as a required string member")
            end
        end
    end
    return nil
end

function Loader:check_kind_union(node)
    if node.type ~= "kindUnion" then return nil end
    local count = 0
    for _ in pairs(node.alts) do count = count + 1 end
    if count < 2 then
        return self:problem("INVALID_CONSTRAINT", node.path, node.value, "a kindUnion declares at least two alternatives")
    end
    for _, alt in ipairs(KIND_ALTERNATIVES) do
        local child = node.alts[alt]
        if child ~= nil then
            local resolved = resolve_node(child, self.defs)
            if resolved ~= nil and not ALTERNATIVE_TYPES[alt][resolved.type] then
                return self:problem("INVALID_CONSTRAINT", child.path, child.value,
                    "the " .. alt .. " alternative has the wrong kind of node")
            end
        end
    end
    return nil
end

function Loader:check_ref(node)
    if node.type == "ref" and self.defs[node.definition] == nil then
        return self:problem("UNKNOWN_DEFINITION", key_path(node.path, "type"), node.value.index.type,
            "no definition named '" .. node.definition .. "'")
    end
    return nil
end

function Loader:check_root(node)
    if node ~= self.root then return nil end
    local resolved = resolve_node(node, self.defs)
    if resolved ~= nil and resolved.type ~= "map" and resolved.type ~= "taggedUnion" then
        return self:problem("INVALID_ROOT", node.path, node.value, "root must resolve to a map or taggedUnion node")
    end
    return nil
end

function Loader:check_default(node)
    if not node.member or node.default == nil then return nil end
    local member = resolve_node(node, self.defs)
    if member == nil or has_unusable_reference(member, self.defs) then return nil end
    local problems = validate_tree(self.defs, node, node.default, key_path(node.path, "default"), true)
    if #problems > 0 then
        return self:problem("INVALID_DEFAULT", key_path(node.path, "default"), node.default, "default does not satisfy its node")
    end
    return nil
end

function Loader:check_rules(node)
    if node.type ~= "map" then return nil end
    for index = 0, #node.rules - 1 do
        local rule = node.rules[index + 1]
        local reason = self:rule_fault(rule, node)
        if reason ~= nil then
            local base = key_path(node.path, "rules")
            return self:problem("INVALID_RULE", index_path(base, index), rule, reason)
        end
    end
    return nil
end

function Loader:rule_fault(rule, node)
    local e = rule.index
    local name = e.rule.text
    local declared = node.keys
    if name == "memberOf" then
        local key_name = e.key.text
        local array_name = e.array.text
        if declared[key_name] == nil or declared[array_name] == nil then
            return "memberOf names a key that is not a declared member"
        end
        if key_name == array_name then return "memberOf repeats a member" end
        local key_node = resolve_node(declared[key_name], self.defs)
        local array_node = resolve_node(declared[array_name], self.defs)
        if key_node == nil or array_node == nil then return nil end
        if not SCALARS[key_node.type] then return "memberOf key must be a scalar member" end
        if array_node.type ~= "array" then return "memberOf array must be an array member" end
        local item_node = resolve_node(array_node.items, self.defs)
        if item_node == nil then return nil end
        if item_node.type ~= key_node.type then return "memberOf array items must have the type of the key member" end
        return nil
    end
    local names = {}
    for i, item in ipairs(e.keys.items) do names[i] = item.text end
    local operands = {}
    if name == "requires" then
        operands[1] = e.key.text
        for _, n in ipairs(names) do operands[#operands + 1] = n end
    else
        for _, n in ipairs(names) do operands[#operands + 1] = n end
    end
    for _, operand in ipairs(operands) do
        if declared[operand] == nil then
            return name .. " names a key that is not a declared member"
        end
    end
    local seen_names = {}
    for _, n in ipairs(names) do
        if seen_names[n] then return name .. " repeats a member" end
        seen_names[n] = true
    end
    if (name == "exactlyOne" or name == "atMostOne" or name == "allOrNone") and #names < 2 then
        return name .. " needs at least two members"
    end
    for _, member_name in ipairs(names) do
        if not declared[member_name].optional then
            return name .. " names a member that is not optional"
        end
    end
    return nil
end

function Loader:reachable()
    local reached = {}
    local stack = { self.root }
    local seen_nodes = {}
    while #stack > 0 do
        local node = table.remove(stack)
        if not seen_nodes[node] then
            seen_nodes[node] = true
            for _, child in ipairs(walk_children(node)) do stack[#stack + 1] = child end
            if node.type == "ref" and self.defs[node.definition] ~= nil and not reached[node.definition] then
                reached[node.definition] = true
                stack[#stack + 1] = self.defs[node.definition]
            end
        end
    end
    return reached
end

function Loader:unused_pass()
    local reached = self:reachable()
    for _, name in ipairs(self.defs_order) do
        if not reached[name] then
            local node = self.defs[name]
            self.problems[#self.problems + 1] = self:problem("UNUSED_DEFINITION", node.path, node.value,
                "definition '" .. name .. "' is not reachable from root")
        end
    end
end

local function strongly_connected(names, edges)
    local index_of, low, on_stack, stack = {}, {}, {}, {}
    local counter = 0
    local result = {}
    local function strong_connect(v)
        index_of[v] = counter
        low[v] = counter
        counter = counter + 1
        stack[#stack + 1] = v
        on_stack[v] = true
        for _, w in ipairs(edges[v]) do
            if index_of[w] == nil then
                strong_connect(w)
                if low[w] < low[v] then low[v] = low[w] end
            elseif on_stack[w] then
                if index_of[w] < low[v] then low[v] = index_of[w] end
            end
        end
        if low[v] == index_of[v] then
            local component = {}
            while true do
                local item = table.remove(stack)
                on_stack[item] = nil
                component[#component + 1] = item
                if item == v then break end
            end
            result[#result + 1] = component
        end
    end
    for _, name in ipairs(names) do
        if index_of[name] == nil then strong_connect(name) end
    end
    return result
end

function Loader:circular_pass()
    local names = self.defs_order
    local order = {}
    for index, name in ipairs(names) do order[name] = index end
    local edges = {}
    for _, name in ipairs(names) do
        local targets = {}
        local stack = { self.defs[name] }
        while #stack > 0 do
            local node = table.remove(stack)
            if node.type == "ref" then
                if self.defs[node.definition] ~= nil then targets[#targets + 1] = node.definition end
            elseif node.type == "taggedUnion" then
                for _, cname in ipairs(node.cases_order) do stack[#stack + 1] = node.cases[cname] end
            elseif node.type == "kindUnion" then
                for _, alt in ipairs(KIND_ALTERNATIVES) do
                    if node.alts[alt] ~= nil then stack[#stack + 1] = node.alts[alt] end
                end
            end
        end
        edges[name] = targets
    end
    local cycles = {}
    for _, component in ipairs(strongly_connected(names, edges)) do
        local is_cycle = #component > 1
        if not is_cycle then
            local only = component[1]
            for _, target in ipairs(edges[only]) do if target == only then is_cycle = true end end
        end
        if is_cycle then
            table.sort(component, function(a, b) return order[a] < order[b] end)
            cycles[#cycles + 1] = component
        end
    end
    table.sort(cycles, function(a, b) return order[a[1]] < order[b[1]] end)
    for _, component in ipairs(cycles) do
        local members = {}
        for _, name in ipairs(component) do members[name] = true end
        local first = self.defs[component[1]]
        local ref_node = self:first_ref_in_document_order(first, members)
        self.problems[#self.problems + 1] = self:problem(
            "CIRCULAR_DEFINITION", key_path(ref_node.path, "type"), ref_node.value.index.type,
            "definitions refer to each other without consuming data: " .. table.concat(component, ", "))
    end
end

function Loader:first_ref_in_document_order(start, members)
    local stack = { start }
    while #stack > 0 do
        local node = table.remove(stack)
        if node.type == "ref" and members[node.definition] then return node end
        local children = document_children(node)
        for i = #children, 1, -1 do stack[#stack + 1] = children[i] end
    end
    return start
end

local META = nil

local function meta_schema()
    if META == nil then
        local doc = parser.parse_one(M.META_SCHEMA_TEXT)
        local root, defs, defs_order = build_nodes(doc)
        META = new_schema(root, defs, defs_order)
    end
    return META
end

function M.load_schema_document(doc)
    if type(doc) ~= "table" or doc.kind ~= "map" then error("a schema document is a map") end
    local root_path = {}
    local version = doc.index.riffleSchema
    if version == nil then
        error(errors.schema_error({ new_problem("MISSING", key_path(root_path, "riffleSchema"), doc.line, doc.column, "the schema has no riffleSchema key") }))
    end
    if version.kind ~= "string" or version.text ~= "0.1.0" then
        error(errors.schema_error({ new_problem("UNSUPPORTED_VERSION", key_path(root_path, "riffleSchema"), version.line, version.column, "riffleSchema must be the string 0.1.0") }))
    end
    local problems = meta_schema():validate(doc)
    if #problems > 0 then error(errors.schema_error(problems)) end
    local root, defs, defs_order = build_nodes(doc)
    problems = new_loader(doc, root, defs, defs_order):run()
    if #problems > 0 then error(errors.schema_error(problems)) end
    return new_schema(root, defs, defs_order)
end

function M.load_schema(data, max_depth)
    return M.load_schema_document(parser.parse_one(data, max_depth))
end

function M.parse_with_schema(data, schema, max_depth)
    local doc = parser.parse_one(data, max_depth)
    local problems = schema:validate(doc)
    if #problems > 0 then error(errors.validation_error(problems)) end
    return doc
end

local function is_schema(value)
    return type(value) == "table" and value._is_schema == true
end

M.is_schema = is_schema

local function resolve_schema_policy(documents, schemas)
    local docs = documents
    if #docs == 0 then error(errors.configuration_error("a stream has at least one document")) end
    local resolved = {}
    if is_schema(schemas) then
        for i = 1, #docs do resolved[i] = schemas end
        return docs, resolved
    end
    if type(schemas) == "function" then
        for index = 0, #docs - 1 do
            local schema = schemas(index, docs[index + 1])
            if not is_schema(schema) then
                error(errors.configuration_error("the schema selector for document " .. tostring(index) .. " did not return a Schema"))
            end
            resolved[#resolved + 1] = schema
        end
        return docs, resolved
    end
    if type(schemas) ~= "table" then
        error(errors.configuration_error("schemas must be a Schema, a sequence of schemas, or a selector"))
    end
    for i = 1, #schemas do
        if not is_schema(schemas[i]) then
            error(errors.configuration_error("every schema-list entry must be a Schema"))
        end
        resolved[i] = schemas[i]
    end
    if #resolved ~= #docs then
        error(errors.configuration_error("the schema sequence has " .. tostring(#resolved) .. " entries for " .. tostring(#docs) .. " documents"))
    end
    return docs, resolved
end

function M.validate_documents(documents, schemas)
    local docs, policies = resolve_schema_policy(documents, schemas)
    local problems = {}
    for index = 0, #docs - 1 do
        local doc = docs[index + 1]
        local schema = policies[index + 1]
        for _, p in ipairs(schema:validate(doc)) do
            problems[#problems + 1] = new_document_problem(index, p)
        end
    end
    return problems
end

function M.apply_defaults_documents(documents, schemas, max_depth)
    local docs, policies = resolve_schema_policy(documents, schemas)
    local problems = {}
    for index = 0, #docs - 1 do
        for _, p in ipairs(policies[index + 1]:validate(docs[index + 1])) do
            problems[#problems + 1] = new_document_problem(index, p)
        end
    end
    if #problems > 0 then error(errors.stream_validation_error(problems)) end
    local out = {}
    for index = 1, #docs do
        out[index] = policies[index]:apply_defaults(docs[index], max_depth)
    end
    return out
end

return M
