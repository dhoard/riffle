-- Canonical serializer (LANGUAGE_SPEC §11, §12).
local errors = require("riffle.errors")
local model = require("riffle.model")
local utf8 = require("riffle.utf8")

local M = {}

local function is_hws(b) return b == 32 or b == 9 end

local function has_control(text, allowed_tab, allowed_lf)
    for i = 1, #text do
        local b = string.byte(text, i)
        if allowed_tab and b == 9 then
            -- allowed
        elseif allowed_lf and b == 10 then
            -- allowed
        elseif b < 0x20 or b == 0x7F then
            return true
        end
    end
    return false
end

local function check_text(text, what)
    if type(text) ~= "string" then error(errors.write_error("a " .. what .. " must be text")) end
    if string.find(text, "\0", 1, true) then error(errors.write_error("a " .. what .. " cannot hold U+0000")) end
    local valid = utf8.validate(text)
    if not valid then error(errors.write_error("a " .. what .. " must be valid UTF-8")) end
end

function M.is_bare(text)
    if text == "" or string.find(text, "\n", 1, true) then return false end
    local b1 = string.byte(text, 1)
    local bn = string.byte(text, #text)
    if is_hws(b1) or is_hws(bn) then return false end
    if #text >= 2 and b1 == 34 and bn == 34 then return false end
    if string.find(text, utf8.BOM, 1, true) then return false end
    if has_control(text, true, false) then return false end
    return true
end

local function trim_hws(text)
    local s = text:gsub("^[ \t]+", ""):gsub("[ \t]+$", "")
    return s
end

local function heredoc_ok(text)
    if not string.find(text, "\n", 1, true) then return false end
    if string.find(text, "\r", 1, true) or string.find(text, utf8.BOM, 1, true) then return false end
    if has_control(text, true, true) then return false end
    return true
end

local function heredoc(text, level)
    local lines = {}
    local start = 1
    while true do
        local pos = string.find(text, "\n", start, true)
        if not pos then lines[#lines + 1] = string.sub(text, start); break end
        lines[#lines + 1] = string.sub(text, start, pos - 1)
        start = pos + 1
    end
    local present = {}
    for _, line in ipairs(lines) do present[trim_hws(line)] = true end
    local number = 0
    local delimiter
    while true do
        delimiter = number == 0 and "EOF" or ("EOF" .. tostring(number))
        if not present[delimiter] then break end
        number = number + 1
    end
    local indent = string.rep("    ", level + 1)
    local parts = { "< ", delimiter, "\n" }
    for _, line in ipairs(lines) do
        if line ~= "" then parts[#parts + 1] = indent end
        parts[#parts + 1] = line
        parts[#parts + 1] = "\n"
    end
    parts[#parts + 1] = indent
    parts[#parts + 1] = delimiter
    return table.concat(parts)
end

local function single_line_ok(text)
    if string.find(text, "\n", 1, true) or string.find(text, "\r", 1, true) or string.find(text, utf8.BOM, 1, true) then
        return false
    end
    return not has_control(text, true, false)
end

local function needs_quotes(text)
    if is_hws(string.byte(text, 1)) or is_hws(string.byte(text, #text)) then return true end
    return #text >= 2 and string.byte(text, 1) == 34 and string.byte(text, #text) == 34
end

function M.render_string(text, level)
    check_text(text, "string")
    if text == "" then return "=" end
    if heredoc_ok(text) then return heredoc(text, level) end
    if not single_line_ok(text) then
        error(errors.write_error("a string holds a character that cannot be represented in Riffle 0.1.0"))
    end
    if needs_quotes(text) then return '= "' .. text .. '"' end
    return "= " .. text
end

local function write_document(tree, max_depth)
    max_depth = model.resolve_max_depth(max_depth)
    if type(tree) ~= "table" or tree.kind ~= "map" then
        error(errors.write_error("the root of a document must be a map"))
    end
    local out = {}
    -- frame: { map = bool, entries/items, index, level, closer }
    local stack = { { map = true, seen = {}, entries = tree.entries, index = 1, level = 0, closer = nil } }
    while #stack > 0 do
        local frame = stack[#stack]
        local count = frame.map and #frame.entries or #frame.items
        if frame.index > count then
            table.remove(stack)
            if frame.closer then
                out[#out + 1] = string.rep("    ", frame.level - 1) .. frame.closer .. "\n"
            end
        else
            local indent = string.rep("    ", frame.level)
            local value, prefix
            if frame.map then
                local entry = frame.entries[frame.index]
                frame.index = frame.index + 1
                check_text(entry.key, "key")
                if not model.is_valid_key(entry.key) then error(errors.write_error("a key is outside the key alphabet")) end
                if frame.seen[entry.key] then error(errors.write_error("a map cannot hold the same key twice")) end
                frame.seen[entry.key] = true
                prefix = indent .. entry.key .. " "
                value = entry.value
            else
                value = frame.items[frame.index]
                frame.index = frame.index + 1
                prefix = indent
            end
            if value.kind == "null" then
                out[#out + 1] = prefix .. "~\n"
            elseif value.kind == "string" then
                check_text(value.text, "string")
                out[#out + 1] = prefix .. M.render_string(value.text, frame.level) .. "\n"
            elseif value.kind == "map" then
                local depth = frame.level + 1
                if depth > max_depth then
                    error(errors.write_error("nesting exceeds the limit of " .. tostring(max_depth), "RESOURCE_LIMIT_EXCEEDED"))
                end
                out[#out + 1] = prefix .. "{\n"
                stack[#stack + 1] = { map = true, seen = {}, entries = value.entries, index = 1, level = depth, closer = "}" }
            elseif value.kind == "array" then
                local depth = frame.level + 1
                if depth > max_depth then
                    error(errors.write_error("nesting exceeds the limit of " .. tostring(max_depth), "RESOURCE_LIMIT_EXCEEDED"))
                end
                out[#out + 1] = prefix .. "[\n"
                stack[#stack + 1] = { map = false, items = value.items, index = 1, level = depth, closer = "]" }
            else
                error(errors.write_error("a value must be a string, null, map, or array"))
            end
        end
    end
    return table.concat(out)
end

function M.write_text(documents, max_depth)
    if type(documents) ~= "table" then error(errors.write_error("write expects a sequence of document root maps")) end
    if #documents == 0 then error(errors.write_error("a stream has at least one document")) end
    local only = write_document(documents[1], max_depth)
    if #documents == 1 then return only end
    local parts = { "---\n", only }
    for i = 2, #documents do
        parts[#parts + 1] = "---\n"
        parts[#parts + 1] = write_document(documents[i], max_depth)
    end
    return table.concat(parts)
end

function M.write_one_text(tree, max_depth)
    return write_document(tree, max_depth)
end

function M.write(documents, max_depth)
    return M.write_text(documents, max_depth)
end

function M.write_one(tree, max_depth)
    return write_document(tree, max_depth)
end

return M
