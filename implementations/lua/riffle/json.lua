-- Minimal strict JSON reader/writer used by the conformance runners and tests.
local utf8 = require("riffle.utf8")
local errors = require("riffle.errors")

local M = {}

M.null = setmetatable({}, { __tostring = function() return "null" end })
M.object_mt = { __json_type = "object" }
M.array_mt = { __json_type = "array" }

local function is_object(v) return type(v) == "table" and getmetatable(v) == M.object_mt end
local function is_array(v) return type(v) == "table" and getmetatable(v) == M.array_mt end
M.is_object = is_object
M.is_array = is_array

function M.object() return setmetatable({}, M.object_mt) end
function M.array() return setmetatable({}, M.array_mt) end

local function fail(message, pos)
    error(errors.configuration_error("JSON: " .. message .. " at offset " .. tostring(pos)), 0)
end

local function skip_ws(s, i)
    while i <= #s do
        local b = string.byte(s, i)
        if b == 32 or b == 9 or b == 10 or b == 13 then i = i + 1 else break end
    end
    return i
end

local function parse_string(s, i)
    -- i points at opening quote
    i = i + 1
    local out = {}
    while true do
        if i > #s then fail("unterminated string", i) end
        local b = string.byte(s, i)
        if b == 34 then return table.concat(out), i + 1 end
        if b == 92 then
            i = i + 1
            local e = string.sub(s, i, i)
            if e == '"' then out[#out + 1] = '"'
            elseif e == "\\" then out[#out + 1] = "\\"
            elseif e == "/" then out[#out + 1] = "/"
            elseif e == "b" then out[#out + 1] = "\b"
            elseif e == "f" then out[#out + 1] = "\f"
            elseif e == "n" then out[#out + 1] = "\n"
            elseif e == "r" then out[#out + 1] = "\r"
            elseif e == "t" then out[#out + 1] = "\t"
            elseif e == "u" then
                local hex = string.sub(s, i + 1, i + 4)
                if #hex ~= 4 or not hex:match("^[0-9a-fA-F]+$") then fail("invalid unicode escape", i) end
                local cp = tonumber(hex, 16)
                i = i + 4
                if cp >= 0xD800 and cp <= 0xDBFF then
                    if string.sub(s, i + 1, i + 2) ~= "\\u" then fail("unpaired surrogate", i) end
                    local low_hex = string.sub(s, i + 3, i + 6)
                    if #low_hex ~= 4 or not low_hex:match("^[0-9a-fA-F]+$") then fail("invalid unicode escape", i) end
                    local low = tonumber(low_hex, 16)
                    if low < 0xDC00 or low > 0xDFFF then fail("unpaired surrogate", i) end
                    cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00)
                    i = i + 6
                elseif cp >= 0xDC00 and cp <= 0xDFFF then
                    fail("unpaired surrogate", i)
                end
                out[#out + 1] = utf8.encode(cp)
            else fail("invalid escape", i) end
            i = i + 1
        elseif b < 0x20 then
            fail("control character in string", i)
        else
            out[#out + 1] = string.sub(s, i, i)
            i = i + 1
        end
    end
end

local parse_value
local function parse_value(s, i)
    i = skip_ws(s, i)
    if i > #s then fail("unexpected end", i) end
    local b = string.byte(s, i)
    if b == 34 then return parse_string(s, i) end
    if b == 123 then -- {
        local obj = M.object()
        i = skip_ws(s, i + 1)
        if string.byte(s, i) == 125 then return obj, i + 1 end
        while true do
            i = skip_ws(s, i)
            if string.byte(s, i) ~= 34 then fail("expected object key", i) end
            local key, next_i = parse_string(s, i)
            i = skip_ws(s, next_i)
            if string.byte(s, i) ~= 58 then fail("expected ':'", i) end
            local value
            value, i = parse_value(s, i + 1)
            obj[key] = value
            i = skip_ws(s, i)
            local ch = string.byte(s, i)
            if ch == 44 then i = i + 1
            elseif ch == 125 then return obj, i + 1
            else fail("expected ',' or '}'", i) end
        end
    end
    if b == 91 then -- [
        local arr = M.array()
        i = skip_ws(s, i + 1)
        if string.byte(s, i) == 93 then return arr, i + 1 end
        while true do
            local value
            value, i = parse_value(s, i)
            arr[#arr + 1] = value
            i = skip_ws(s, i)
            local ch = string.byte(s, i)
            if ch == 44 then i = i + 1
            elseif ch == 93 then return arr, i + 1
            else fail("expected ',' or ']'", i) end
        end
    end
    if string.sub(s, i, i + 3) == "true" then return true, i + 4 end
    if string.sub(s, i, i + 4) == "false" then return false, i + 5 end
    if string.sub(s, i, i + 3) == "null" then return M.null, i + 4 end
    local num = string.match(s, "^-?%d+%.?%d*[eE]?[+-]?%d*", i)
    if num and #num > 0 then
        local n = tonumber(num)
        if not n then fail("invalid number", i) end
        return n, i + #num
    end
    fail("unexpected character", i)
end

function M.decode(text)
    if type(text) ~= "string" then error(errors.configuration_error("JSON input must be a string")) end
    local value, i = parse_value(text, 1)
    i = skip_ws(text, i)
    if i <= #text then fail("trailing text", i) end
    return value
end

local function encode_string(text)
    local out = { '"' }
    local i, n = 1, #text
    while i <= n do
        local b = string.byte(text, i)
        if b == 34 then out[#out + 1] = '\\"'
        elseif b == 92 then out[#out + 1] = "\\\\"
        elseif b == 8 then out[#out + 1] = "\\b"
        elseif b == 12 then out[#out + 1] = "\\f"
        elseif b == 10 then out[#out + 1] = "\\n"
        elseif b == 13 then out[#out + 1] = "\\r"
        elseif b == 9 then out[#out + 1] = "\\t"
        elseif b < 0x20 then out[#out + 1] = string.format("\\u%04X", b)
        else out[#out + 1] = string.sub(text, i, i) end
        i = i + 1
    end
    out[#out + 1] = '"'
    return table.concat(out)
end

local encode_value
local function encode_value(value)
    if value == M.null or value == nil then return "null" end
    local t = type(value)
    if t == "boolean" then return value and "true" or "false" end
    if t == "number" then
        if math.type(value) == "integer" then return string.format("%d", value) end
        return tostring(value)
    end
    if t == "string" then return encode_string(value) end
    if t == "table" then
        if is_array(value) then
            local parts = {}
            for i, item in ipairs(value) do parts[i] = encode_value(item) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local keys = {}
        for k in pairs(value) do keys[#keys + 1] = k end
        table.sort(keys)
        local parts = {}
        for _, k in ipairs(keys) do
            parts[#parts + 1] = encode_string(k) .. ":" .. encode_value(value[k])
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    error("cannot encode JSON value of type " .. t)
end

function M.encode(value) return encode_value(value) end

return M
