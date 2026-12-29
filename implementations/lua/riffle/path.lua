-- Absolute paths (LANGUAGE_SPEC §10.1): segment arrays of key/index segments.
local errors = require("riffle.errors")
local model = require("riffle.model")

local M = {}

M.MAX_INDEX = 2147483647

local function key_start(b)
    return (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 95
end

local function key_char(b)
    return key_start(b) or b == 46 or b == 45
end

function M.key_segment(key) return { type = "key", value = key } end
function M.index_segment(index) return { type = "index", value = index } end

function M.copy(segments)
    local out = {}
    for i, seg in ipairs(segments) do out[i] = seg end
    return out
end

function M.parse_path(text)
    if type(text) ~= "string" then
        error(errors.access_error("INVALID_PATH", "a path is text"))
    end
    local n = #text
    if n == 0 or string.byte(text, 1) ~= 47 then
        error(errors.access_error("INVALID_PATH", "a path starts with '/'"))
    end
    if text == "/" then return {} end
    local segments = {}
    local i = 2
    while true do
        if i > n or not key_start(string.byte(text, i)) then
            error(errors.access_error("INVALID_PATH", "expected a key at offset " .. tostring(i - 1)))
        end
        local start = i
        i = i + 1
        while i <= n and key_char(string.byte(text, i)) do i = i + 1 end
        segments[#segments + 1] = M.key_segment(string.sub(text, start, i - 1))
        while i <= n and string.byte(text, i) == 91 do -- '['
            i = i + 1
            local digits_start = i
            while i <= n do
                local b = string.byte(text, i)
                if b < 48 or b > 57 then break end
                i = i + 1
            end
            local digits = string.sub(text, digits_start, i - 1)
            if i > n or string.byte(text, i) ~= 93 or digits == "" or (#digits > 1 and string.byte(digits, 1) == 48) then
                error(errors.access_error("INVALID_PATH", "malformed index at offset " .. tostring(digits_start - 2)))
            end
            i = i + 1
            if #digits > 10 or tonumber(digits) > M.MAX_INDEX then
                error(errors.access_error("OUT_OF_RANGE", "index exceeds the supported address range"))
            end
            segments[#segments + 1] = M.index_segment(tonumber(digits))
        end
        if i > n then return segments end
        if string.byte(text, i) ~= 47 then
            error(errors.access_error("INVALID_PATH", "unexpected character at offset " .. tostring(i - 1)))
        end
        i = i + 1
    end
end

local function quote_segment(key)
    local out = { '"' }
    local i, n = 1, #key
    while i <= n do
        local cp, nxt = require("riffle.utf8").decode_at(key, i)
        if not cp then cp, nxt = string.byte(key, i), i + 1 end
        if cp == 92 then out[#out + 1] = "\\\\"
        elseif cp == 34 then out[#out + 1] = '\\"'
        elseif cp == 10 then out[#out + 1] = "\\n"
        elseif cp == 13 then out[#out + 1] = "\\r"
        elseif cp == 9 then out[#out + 1] = "\\t"
        elseif cp == 8 then out[#out + 1] = "\\b"
        elseif cp == 12 then out[#out + 1] = "\\f"
        elseif cp < 0x20 or cp == 0x7F or cp == 0xFEFF or (cp >= 0xD800 and cp <= 0xDFFF) then
            out[#out + 1] = string.format("\\u%04X", cp)
        else
            out[#out + 1] = string.sub(key, i, nxt - 1)
        end
        i = nxt
    end
    out[#out + 1] = '"'
    return table.concat(out)
end

function M.render_path(segments)
    if #segments == 0 then return "/" end
    local parts = {}
    for _, seg in ipairs(segments) do
        if seg.type == "index" then
            if #parts == 0 then parts[#parts + 1] = "/" end
            parts[#parts + 1] = "[" .. tostring(seg.value) .. "]"
        else
            parts[#parts + 1] = "/"
            local key = seg.value
            if model.is_valid_key(key) then parts[#parts + 1] = key
            else parts[#parts + 1] = quote_segment(key) end
        end
    end
    return table.concat(parts)
end

return M
