-- Value interpretation (LANGUAGE_SPEC §13) and path resolution (§10.1, §13.3).
local errors = require("riffle.errors")
local model = require("riffle.model")
local path_mod = require("riffle.path")

local M = {}

M.INT64_MIN = math.mininteger
M.INT64_MAX = math.maxinteger
M.INT32_MIN = -2147483648
M.INT32_MAX = 2147483647
M.EXP_MIN = -2147483647
M.EXP_MAX = 2147483648

local DIGITS = {}
for i = 0, 9 do DIGITS[tostring(i)] = true end

local function all_digits(text)
    if text == "" then return false end
    for i = 1, #text do
        local b = string.byte(text, i)
        if b < 48 or b > 57 then return false end
    end
    return true
end

local function match_integer(text)
    local negative = string.sub(text, 1, 1) == "-"
    local digits = negative and string.sub(text, 2) or text
    if not all_digits(digits) then return nil end
    if #digits > 1 and string.byte(digits, 1) == 48 then return nil end
    return negative, digits
end

local function compare_digits(a, b)
    -- both canonical digit strings, compare numeric magnitudes
    if #a ~= #b then return #a < #b and -1 or 1 end
    if a == b then return 0 end
    return a < b and -1 or 1
end

local function parse_magnitude(digits)
    local value = 0
    for i = 1, #digits do
        value = value * 10 + (string.byte(digits, i) - 48)
    end
    return value
end

function M.interpret_int64(text)
    local negative, digits = match_integer(text)
    if not negative and digits == nil then
        error(errors.access_error("INVALID_FORMAT", "not an integer"))
    end
    if #digits > 19 then
        error(errors.access_error("OUT_OF_RANGE", "integer outside the signed 64-bit range"))
    end
    local bound = negative and "9223372036854775808" or "9223372036854775807"
    if compare_digits(digits, bound) > 0 then
        error(errors.access_error("OUT_OF_RANGE", "integer outside the signed 64-bit range"))
    end
    if negative and digits == "9223372036854775808" then return math.mininteger end
    local value = parse_magnitude(digits)
    if negative then value = -value end
    return value
end

function M.interpret_int32(text)
    local value = M.interpret_int64(text)
    if value < M.INT32_MIN or value > M.INT32_MAX then
        error(errors.access_error("OUT_OF_RANGE", "integer outside the signed 32-bit range"))
    end
    return value
end

M.RDecimal = {}
M.RDecimal.__index = M.RDecimal
local RDecimal = M.RDecimal

function RDecimal.new(negative, coefficient, exponent)
    return setmetatable({ negative = negative, coefficient = coefficient, exponent = exponent }, RDecimal)
end

function RDecimal.from_int(value)
    if value == 0 then return RDecimal.new(false, "0", 0) end
    local digits = string.format("%d", value)
    local negative = string.sub(digits, 1, 1) == "-"
    if negative then digits = string.sub(digits, 2) end
    local stripped = digits:gsub("0+$", "")
    return RDecimal.new(negative, stripped, #digits - #stripped)
end

function RDecimal:is_zero() return self.coefficient == "0" end
function RDecimal:key() return tostring(self.negative and 1 or 0) .. ":" .. self.coefficient .. ":" .. tostring(self.exponent) end
function RDecimal:__eq(other)
    return getmetatable(other) == RDecimal and self:key() == other:key()
end
function RDecimal:__tostring()
    return (self.negative and "-" or "") .. self.coefficient .. "E" .. tostring(self.exponent)
end

function M.interpret_decimal(text)
    local n = #text
    local i = 1
    local negative = false
    if i <= n and string.byte(text, i) == 45 then negative = true; i = i + 1 end
    local start = i
    while i <= n do local b = string.byte(text, i); if b < 48 or b > 57 then break end; i = i + 1 end
    local int_digits = string.sub(text, start, i - 1)
    if int_digits == "" or (#int_digits > 1 and string.byte(int_digits, 1) == 48) then
        error(errors.access_error("INVALID_FORMAT", "not a decimal"))
    end
    local frac_digits = ""
    if i <= n and string.byte(text, i) == 46 then
        i = i + 1
        start = i
        while i <= n do local b = string.byte(text, i); if b < 48 or b > 57 then break end; i = i + 1 end
        frac_digits = string.sub(text, start, i - 1)
        if frac_digits == "" then error(errors.access_error("INVALID_FORMAT", "not a decimal")) end
    end
    local exp_negative = false
    local exp_digits = ""
    local has_exp = false
    if i <= n and (string.byte(text, i) == 101 or string.byte(text, i) == 69) then
        has_exp = true
        i = i + 1
        if i <= n and (string.byte(text, i) == 43 or string.byte(text, i) == 45) then
            exp_negative = string.byte(text, i) == 45
            i = i + 1
        end
        start = i
        while i <= n do local b = string.byte(text, i); if b < 48 or b > 57 then break end; i = i + 1 end
        exp_digits = string.sub(text, start, i - 1)
        if exp_digits == "" then error(errors.access_error("INVALID_FORMAT", "not a decimal")) end
    end
    if i <= n then error(errors.access_error("INVALID_FORMAT", "not a decimal")) end
    local digits = int_digits .. frac_digits
    local stripped_lead = digits:gsub("^0+", "")
    if stripped_lead == "" then return RDecimal.new(false, "0", 0) end
    local coefficient = stripped_lead:gsub("0+$", "")
    local trailing = #stripped_lead - #coefficient
    local exponent_value = 0
    if has_exp then
        local significant = exp_digits:gsub("^0+", "")
        if #significant > 10 then
            error(errors.access_error("OUT_OF_RANGE", "decimal exponent outside the supported range"))
        end
        if significant ~= "" then exponent_value = tonumber(significant) end
        if exp_negative then exponent_value = -exponent_value end
    end
    local exponent = exponent_value - #frac_digits + trailing
    if exponent < M.EXP_MIN or exponent > M.EXP_MAX then
        error(errors.access_error("OUT_OF_RANGE", "decimal exponent outside the supported range"))
    end
    return RDecimal.new(negative, coefficient, exponent)
end

function M.interpret_boolean(text)
    if text == "true" then return true end
    if text == "false" then return false end
    error(errors.access_error("INVALID_FORMAT", "not a boolean"))
end

local function magnitude_compare(a, b)
    local adj_a = #a.coefficient + a.exponent
    local adj_b = #b.coefficient + b.exponent
    if adj_a ~= adj_b then
        if adj_a < adj_b then return -1 else return 1 end
    end
    local width = math.max(#a.coefficient, #b.coefficient)
    for i = 1, width do
        local ca = string.byte(a.coefficient, i) or 48
        local cb = string.byte(b.coefficient, i) or 48
        if ca ~= cb then return ca < cb and -1 or 1 end
    end
    return 0
end

function M.decimal_compare(a, b)
    local sa = a:is_zero() and 0 or (a.negative and -1 or 1)
    local sb = b:is_zero() and 0 or (b.negative and -1 or 1)
    if sa ~= sb then return sa < sb and -1 or 1 end
    if sa == 0 then return 0 end
    local mag = magnitude_compare(a, b)
    return sa > 0 and mag or -mag
end

function M.resolve(root, path)
    local segments
    if type(path) == "string" then
        segments = path_mod.parse_path(path)
    else
        segments = path_mod.copy(path)
    end
    local current = root
    local current_path = {}
    for _, seg in ipairs(segments) do
        local next_path = path_mod.copy(current_path)
        if seg.type == "index" then
            local idx = seg.value
            if idx < 0 then
                error(errors.access_error("INVALID_PATH", "negative index segment", current_path, current.line, current.column))
            end
            if current.kind ~= "array" then
                error(errors.access_error("WRONG_KIND", "index applied to a " .. current.kind, current_path, current.line, current.column))
            end
            next_path[#next_path + 1] = seg
            if idx + 1 > #current.items then
                error(errors.access_error("MISSING", "no element at this index", next_path, current.line, current.column))
            end
            current = current.items[idx + 1]
        else
            if current.kind ~= "map" then
                error(errors.access_error("WRONG_KIND", "key applied to a " .. current.kind, current_path, current.line, current.column))
            end
            next_path[#next_path + 1] = seg
            local child = current.index[seg.value]
            if child == nil then
                error(errors.access_error("MISSING", "no such key", next_path, current.line, current.column))
            end
            current = child
        end
        current_path = next_path
    end
    return current
end

function M.get(root, path) return M.resolve(root, path) end

function M.find(root, path)
    local ok, result = pcall(M.resolve, root, path)
    if ok then return result end
    if errors.is_error(result, "access") and result.category == "MISSING" then return nil end
    error(result, 0)
end

function M.exists(root, path) return M.find(root, path) ~= nil end

local function require_string(value)
    if value.kind ~= "string" then
        error(errors.access_error("WRONG_KIND", "a string was requested but the value is a " .. value.kind, nil, value.line, value.column))
    end
    return value.text
end

local function interpret(value, fn)
    local text = require_string(value)
    local ok, result = pcall(fn, text)
    if not ok then
        if errors.is_error(result, "access") then
            error(errors.access_error(result.category, result.reason, nil, value.line, value.column))
        end
        error(result, 0)
    end
    return result
end

function M.as_string(value) return require_string(value) end
function M.as_int64(value) return interpret(value, M.interpret_int64) end
function M.as_int32(value) return interpret(value, M.interpret_int32) end
function M.as_decimal(value) return interpret(value, M.interpret_decimal) end
function M.as_boolean(value) return interpret(value, M.interpret_boolean) end

function M.as_map(value)
    if value.kind ~= "map" then
        error(errors.access_error("WRONG_KIND", "a map was requested but the value is a " .. value.kind, nil, value.line, value.column))
    end
    return value
end

function M.as_array(value)
    if value.kind ~= "array" then
        error(errors.access_error("WRONG_KIND", "an array was requested but the value is a " .. value.kind, nil, value.line, value.column))
    end
    return value
end

function M.is_null(value) return value.kind == "null" end

function M.as_null(value)
    if value.kind ~= "null" then
        error(errors.access_error("WRONG_KIND", "null was requested but the value is a " .. value.kind, nil, value.line, value.column))
    end
    return value
end

return M
