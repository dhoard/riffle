-- Strict UTF-8 decoding over Lua byte strings (no host locale or Unicode assumptions).
local M = {}

--- Decode one scalar value starting at 1-based byte index `i`.
-- Returns codepoint and next byte index, or nil and the fault byte index.
function M.decode_at(s, i)
    local n = #s
    if i > n then return nil, i end
    local b1 = string.byte(s, i)
    if b1 < 0x80 then return b1, i + 1 end
    local need, cp, min
    if b1 >= 0xC2 and b1 <= 0xDF then
        need, cp, min = 1, b1 - 0xC0, 0x80
    elseif b1 >= 0xE0 and b1 <= 0xEF then
        need, cp, min = 2, b1 - 0xE0, 0x800
    elseif b1 >= 0xF0 and b1 <= 0xF4 then
        need, cp, min = 3, b1 - 0xF0, 0x10000
    else
        return nil, i
    end
    if i + need > n then return nil, i end
    for k = 1, need do
        local b = string.byte(s, i + k)
        if b < 0x80 or b > 0xBF then return nil, i + k end
        cp = cp * 64 + (b - 0x80)
    end
    if cp < min or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then return nil, i end
    return cp, i + need + 1
end

--- Validate a whole byte string as strict UTF-8. Returns true or nil, bad_index.
function M.validate(s)
    local i, n = 1, #s
    while i <= n do
        local cp, nxt = M.decode_at(s, i)
        if not cp then return nil, nxt end
        i = nxt
    end
    return true
end

--- Number of Unicode scalar values in a valid UTF-8 string.
function M.codepoint_count(s)
    local i, n, count = 1, #s, 0
    while i <= n do
        local cp, nxt = M.decode_at(s, i)
        if not cp then return nil end
        count = count + 1
        i = nxt
    end
    return count
end

--- Encode a code point as UTF-8 bytes.
function M.encode(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + (cp >> 6), 0x80 + (cp & 0x3F))
    end
    if cp < 0x10000 then
        return string.char(0xE0 + (cp >> 12), 0x80 + ((cp >> 6) & 0x3F), 0x80 + (cp & 0x3F))
    end
    return string.char(0xF0 + (cp >> 18), 0x80 + ((cp >> 12) & 0x3F), 0x80 + ((cp >> 6) & 0x3F), 0x80 + (cp & 0x3F))
end

--- Iterate code points and byte positions: callback(cp, byte_index, next_index).
-- Returns true on valid UTF-8 or nil and the fault byte index.
function M.each(s, fn)
    local i, n = 1, #s
    while i <= n do
        local cp, nxt = M.decode_at(s, i)
        if not cp then return nil, nxt end
        if fn then fn(cp, i, nxt) end
        i = nxt
    end
    return true
end

M.BOM = "\239\187\191"

return M
