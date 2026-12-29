-- Riffle value model: string, explicit null, insertion-ordered map, array.
local errors = require("riffle.errors")
local utf8 = require("riffle.utf8")

local M = {}

M.MAX_DEPTH = 256

local function is_key_start(b)
    return (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 95
end

local function is_key_char(b)
    return is_key_start(b) or b == 46 or b == 45
end

function M.is_valid_key(text)
    if type(text) ~= "string" or #text == 0 then return false end
    if not is_key_start(string.byte(text, 1)) then return false end
    for i = 2, #text do
        if not is_key_char(string.byte(text, i)) then return false end
    end
    return true
end

function M.str(text, line, column)
    return { kind = "string", text = text, line = line, column = column }
end

function M.null(line, column)
    return { kind = "null", line = line, column = column }
end

function M.array(items, line, column)
    return { kind = "array", items = items or {}, line = line, column = column }
end

function M.map(entries, line, column)
    local value = { kind = "map", entries = {}, index = {}, line = line, column = column }
    if entries then
        for _, pair in ipairs(entries) do
            local key, child = pair[1], pair[2]
            if type(key) ~= "string" then error(errors.write_error("a map key must be text")) end
            if value.index[key] ~= nil then error(errors.write_error("a map cannot hold the same key twice")) end
            value.index[key] = child
            value.entries[#value.entries + 1] = { key = key, value = child }
        end
    end
    return value
end

function M.map_set(map, key, value)
    if map.index[key] ~= nil then
        map.index[key] = value
        for _, entry in ipairs(map.entries) do
            if entry.key == key then entry.value = value; return end
        end
        return
    end
    map.index[key] = value
    map.entries[#map.entries + 1] = { key = key, value = value }
end

function M.map_get(map, key)
    return map.index[key]
end

function M.kind_of(value)
    if type(value) ~= "table" or not value.kind then error("not a Riffle value") end
    return value.kind
end

function M.resolve_max_depth(max_depth)
    if max_depth == nil then return M.MAX_DEPTH end
    if math.type(max_depth) ~= "integer" or max_depth < 0 or max_depth > M.MAX_DEPTH then
        error(errors.configuration_error("max_depth must be an integer from 0 to 256"))
    end
    return max_depth
end

function M.tree_depth(value)
    local best = 0
    local stack = { { value, 0 } }
    while #stack > 0 do
        local top = table.remove(stack)
        local node, depth = top[1], top[2]
        local children = nil
        if node.kind == "map" then
            children = {}
            for i, entry in ipairs(node.entries) do children[i] = entry.value end
        elseif node.kind == "array" then
            children = node.items
        end
        if children then
            if node ~= value then
                depth = depth + 1
                if depth > best then best = depth end
            end
            for _, child in ipairs(children) do
                stack[#stack + 1] = { child, depth }
            end
        end
    end
    return best
end

--- Assigns equal integer identities to semantically equal values without recursion.
local Interner = {}
Interner.__index = Interner

local function new_interner()
    return setmetatable({ table = {}, next_id = 0 }, Interner)
end

function Interner:intern(key)
    local id = self.table[key]
    if id == nil then
        id = self.next_id
        self.next_id = id + 1
        self.table[key] = id
    end
    return id
end

function Interner:ident(value)
    if value.kind == "string" then
        return self:intern("S" .. tostring(#value.text) .. ":" .. value.text)
    elseif value.kind == "null" then
        return self:intern("N")
    end
    local results = {}
    local stack = { { value, false } }
    while #stack > 0 do
        local top = table.remove(stack)
        local node, expanded = top[1], top[2]
        if node.kind == "string" then
            results[node] = self:intern("S" .. tostring(#node.text) .. ":" .. node.text)
        elseif node.kind == "null" then
            results[node] = self:intern("N")
        elseif not expanded then
            stack[#stack + 1] = { node, true }
            if node.kind == "map" then
                for _, entry in ipairs(node.entries) do
                    if results[entry.value] == nil then stack[#stack + 1] = { entry.value, false } end
                end
            else
                for _, child in ipairs(node.items) do
                    if results[child] == nil then stack[#stack + 1] = { child, false } end
                end
            end
        elseif node.kind == "map" then
            local pairs_list = {}
            for _, entry in ipairs(node.entries) do
                pairs_list[#pairs_list + 1] = { entry.key, results[entry.value] }
            end
            table.sort(pairs_list, function(a, b) return a[1] < b[1] end)
            local parts = { "M" }
            for _, p in ipairs(pairs_list) do
                parts[#parts + 1] = tostring(#p[1]) .. ":" .. p[1] .. "=" .. tostring(p[2]) .. ";"
            end
            results[node] = self:intern(table.concat(parts))
        else
            local parts = { "A" }
            for _, child in ipairs(node.items) do
                parts[#parts + 1] = tostring(results[child]) .. ","
            end
            results[node] = self:intern(table.concat(parts))
        end
    end
    return results[value]
end

function M.semantic_equal(a, b)
    local interner = new_interner()
    return interner:ident(a) == interner:ident(b)
end

M.new_interner = new_interner

function M.clone_without_location(value)
    if value.kind == "string" then return M.str(value.text) end
    if value.kind == "null" then return M.null() end
    local top = value.kind == "map" and M.map() or M.array()
    local stack = { { value, top } }
    while #stack > 0 do
        local top_item = table.remove(stack)
        local src, dst = top_item[1], top_item[2]
        if src.kind == "map" then
            for _, entry in ipairs(src.entries) do
                local child = entry.value
                local copy
                if child.kind == "string" then copy = M.str(child.text)
                elseif child.kind == "null" then copy = M.null()
                elseif child.kind == "map" then copy = M.map()
                else copy = M.array() end
                M.map_set(dst, entry.key, copy)
                if child.kind == "map" or child.kind == "array" then
                    stack[#stack + 1] = { child, copy }
                end
            end
        else
            for _, child in ipairs(src.items) do
                local copy
                if child.kind == "string" then copy = M.str(child.text)
                elseif child.kind == "null" then copy = M.null()
                elseif child.kind == "map" then copy = M.map()
                else copy = M.array() end
                dst.items[#dst.items + 1] = copy
                if child.kind == "map" or child.kind == "array" then
                    stack[#stack + 1] = { child, copy }
                end
            end
        end
    end
    return top
end

return M
