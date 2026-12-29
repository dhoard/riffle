-- Riffle parser (LANGUAGE_SPEC §4-§10): whole-document checks, then a line scanner.
local errors = require("riffle.errors")
local model = require("riffle.model")
local utf8 = require("riffle.utf8")

local M = {}

local function is_hws(b) return b == 32 or b == 9 end
local function is_control_byte(b) return b < 0x20 or b == 0x7F end

local function first_non_ws(raw, start)
    local n = #raw
    while start <= n and is_hws(string.byte(raw, start)) do start = start + 1 end
    return start
end

local function trim_end(raw, start)
    local last = #raw
    while last >= start and is_hws(string.byte(raw, last)) do last = last - 1 end
    return last
end

local function trim_hws(text)
    return (text:gsub("^[ \t]+", ""):gsub("[ \t]+$", ""))
end

local function line_of(text, index)
    local _, count = string.sub(text, 1, index - 1):gsub("\n", "")
    return count + 1
end

local function column_of(text, index)
    local prior = string.sub(text, 1, index - 1)
    local nl = prior:match(".*()\n") or 0
    return index - nl
end

function M.decode_document(data)
    if type(data) ~= "string" then error("parse() takes a byte string") end
    -- Pass 1: strict UTF-8.
    local valid, bad = utf8.validate(data)
    if not valid then
        error(errors.parse_error("INVALID_UTF8", line_of(data, bad), column_of(data, bad), "malformed UTF-8"))
    end
    -- Pass 2: a CR not immediately followed by LF.
    local pos = string.find(data, "\r", 1, true)
    while pos do
        if pos + 1 > #data or string.byte(data, pos + 1) ~= 10 then
            error(errors.parse_error("INVALID_LINE_ENDING", line_of(data, pos), column_of(data, pos), "carriage return without line feed"))
        end
        pos = string.find(data, "\r", pos + 1, true)
    end
    -- Pass 3: a BOM that is not the first character.
    local bom_pos = string.find(data, utf8.BOM, 2, true)
    if bom_pos then
        error(errors.parse_error("INVALID_CHARACTER", line_of(data, bom_pos), column_of(data, bom_pos), "byte-order mark inside the document"))
    end
    if string.sub(data, 1, 3) == utf8.BOM then data = string.sub(data, 4) end
    return data
end

local function split_lines(text)
    if text == "" then return {} end
    local lines = {}
    local start = 1
    while true do
        local pos = string.find(text, "\n", start, true)
        if not pos then
            lines[#lines + 1] = string.sub(text, start)
            break
        end
        lines[#lines + 1] = string.sub(text, start, pos - 1)
        start = pos + 1
    end
    if text:sub(-1) == "\n" then table.remove(lines) end
    for i = 1, #lines do
        local line = lines[i]
        if line:sub(-1) == "\r" then lines[i] = line:sub(1, -2) end
    end
    return lines
end

local function only_ws(raw, start, lineno)
    local i = first_non_ws(raw, start)
    if i <= #raw then
        error(errors.parse_error("TRAILING_TOKENS", lineno, i, "unexpected text after the value"))
    end
end

local function read_key(raw, start, lineno, top)
    local n = #raw
    local intro = start
    while intro <= n do
        local b = string.byte(raw, intro)
        if b == 61 or b == 126 or b == 123 or b == 91 or b == 60 then break end -- = ~ { [ <
        intro = intro + 1
    end
    if intro > n then
        error(errors.parse_error("MISSING_ENTRY_DELIMITER", lineno, start, "entry has no value introducer"))
    end
    local raw_key = string.sub(raw, start, intro - 1)
    local key = trim_hws(raw_key)
    local separated = #raw_key > 0 and is_hws(string.byte(raw_key, #raw_key))
    if not model.is_valid_key(key) then
        error(errors.parse_error("INVALID_KEY", lineno, start, "key is outside the key alphabet"))
    end
    if top.value.index[key] ~= nil then
        error(errors.parse_error("DUPLICATE_KEY", lineno, start, "duplicate key"))
    end
    if not separated then
        error(errors.parse_error("MISSING_ENTRY_DELIMITER", lineno, intro, "a space or tab is required between the key and its value introducer"))
    end
    return key, intro
end

local function read_collection(raw, at, lineno)
    local n = #raw
    local open_ch = string.sub(raw, at, at)
    local i = first_non_ws(raw, at + 1)
    if i <= n then
        error(errors.parse_error("TRAILING_TOKENS", lineno, i, "unexpected text after the value"))
    end
    local value
    if open_ch == "{" then value = model.map(nil, lineno, at) else value = model.array(nil, lineno, at) end
    local frame = { kind = open_ch == "{" and "map" or "array", value = value, line = lineno, column = at }
    return value, frame
end

local function check_heredoc_line(line, lineno)
    local i, n = 1, #line
    while i <= n do
        local cp, nxt = utf8.decode_at(line, i)
        if cp == 0xFEFF then
            error(errors.parse_error("INVALID_CHARACTER", lineno, i, "control character in a heredoc"))
        end
        if cp < 0x20 and cp ~= 9 or cp == 0x7F then
            error(errors.parse_error("INVALID_CHARACTER", lineno, i, "control character in a heredoc"))
        end
        i = nxt
    end
end

local function read_heredoc(lines, start, opener_line, intro, delimiter)
    local n = #lines
    local closer = start
    while closer <= n and trim_hws(lines[closer]) ~= delimiter do closer = closer + 1 end
    if closer > n then
        error(errors.parse_error("UNTERMINATED_STRING", opener_line, intro, "heredoc has no closing delimiter"))
    end
    local closer_raw = lines[closer]
    local indent = closer_raw:match("^[ \t]*") or ""
    local plen = #indent
    local out = {}
    for k = start, closer - 1 do
        local line = lines[k]
        local lineno = k
        check_heredoc_line(line, lineno)
        if line == "" or (trim_hws(line) == "" and #line < plen) then
            out[#out + 1] = ""
        elseif string.sub(line, 1, plen) == indent then
            out[#out + 1] = string.sub(line, plen + 1)
        else
            local column = 0
            local limit = #line
            while column < limit do
                if string.byte(line, column + 1) ~= string.byte(indent, column + 1) then break end
                column = column + 1
            end
            error(errors.parse_error("INVALID_INDENTATION", lineno, column + 1, "heredoc line does not start with the closer's indentation"))
        end
    end
    return model.str(table.concat(out, "\n"), opener_line, intro), closer + 1
end

local function read_value(raw, at, lineno, lines, next_i)
    local n = #raw
    local first = string.byte(raw, at)
    if first == 61 then -- =
        local after = at + 1
        if first_non_ws(raw, after) > n then
            return model.str("", lineno, after), next_i, nil
        end
        if not is_hws(string.byte(raw, after)) then
            error(errors.parse_error("INVALID_VALUE", lineno, after, "single-line text needs a space or tab after '='"))
        end
        local start = first_non_ws(raw, after)
        local last = trim_end(raw, start)
        local location = start
        if last - start + 1 >= 2 and string.byte(raw, start) == 34 and string.byte(raw, last) == 34 then
            start = start + 1
            last = last - 1
        end
        local i = start
        while i <= last do
            local cp, nxt = utf8.decode_at(raw, i)
            if (cp < 0x20 and cp ~= 9) or cp == 0x7F then
                error(errors.parse_error("INVALID_CHARACTER", lineno, i, "control character in single-line text"))
            end
            i = nxt
        end
        return model.str(string.sub(raw, start, last), lineno, location), next_i, nil
    elseif first == 126 then -- ~
        only_ws(raw, at + 1, lineno)
        return model.null(lineno, at), next_i, nil
    elseif first == 123 or first == 91 then -- { [
        local value, frame = read_collection(raw, at, lineno)
        return value, next_i, frame
    elseif first == 60 then -- <
        if at + 1 > n or not is_hws(string.byte(raw, at + 1)) then
            error(errors.parse_error("INVALID_VALUE", lineno, at + 1, "a heredoc needs a space or tab between '<' and its delimiter"))
        end
        local start = first_non_ws(raw, at + 1)
        if start > n then
            error(errors.parse_error("INVALID_VALUE", lineno, start, "a heredoc needs a delimiter matching [A-Za-z_][A-Za-z0-9_]*"))
        end
        local function is_delim_start(b)
            return (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 95
        end
        local function is_delim_char(b)
            return is_delim_start(b) or (b >= 48 and b <= 57)
        end
        local b = string.byte(raw, start)
        if not is_delim_start(b) then
            error(errors.parse_error("INVALID_VALUE", lineno, start, "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*"))
        end
        local last = start + 1
        while last <= n and is_delim_char(string.byte(raw, last)) do last = last + 1 end
        if last <= n and not is_hws(string.byte(raw, last)) then
            error(errors.parse_error("INVALID_VALUE", lineno, last, "a heredoc delimiter matches [A-Za-z_][A-Za-z0-9_]*"))
        end
        local delimiter = string.sub(raw, start, last - 1)
        local trailing = first_non_ws(raw, last)
        if trailing <= n then
            error(errors.parse_error("TRAILING_TOKENS", lineno, trailing, "unexpected text after the heredoc delimiter"))
        end
        local value, after = read_heredoc(lines, next_i, lineno, at, delimiter)
        return value, after, nil
    end
    error(errors.parse_error("INVALID_VALUE", lineno, at, "a value starts with '=', '~', '{', '[', or '<'"))
end

function M.parse(data, max_depth)
    max_depth = model.resolve_max_depth(max_depth)
    local text = M.decode_document(data)
    local lines = split_lines(text)
    local root = model.map(nil, 1, 1)
    local stack = { { kind = "map", value = root, line = 1, column = 1 } }
    local documents = {}
    local explicit_document = false
    local i = 1
    local nlines = #lines
    local comment_depth = 0
    local comment_line = 0
    while i <= nlines do
        local raw = lines[i]
        local lineno = i
        local lead = first_non_ws(raw, 1)
        local col0 = lead
        i = i + 1
        if comment_depth > 0 then
            local content = trim_hws(raw)
            if string.sub(content, 1, 2) == "/#" then
                comment_depth = comment_depth + 1
            elseif content == "#/" then
                comment_depth = comment_depth - 1
            end
        elseif lead > #raw or string.byte(raw, lead) == 35 then -- blank or # comment
            -- skip
        elseif string.sub(raw, lead, lead + 1) == "/#" then
            comment_depth = 1
            comment_line = lineno
        elseif trim_hws(raw) == "---" then
            if #stack ~= 1 then
                error(errors.parse_error("UNEXPECTED_SEPARATOR", lineno, col0, "a document separator cannot appear inside a collection"))
            end
            if explicit_document or #root.entries > 0 then documents[#documents + 1] = root end
            root = model.map(nil, lineno, 1)
            stack = { { kind = "map", value = root, line = lineno, column = 1 } }
            explicit_document = true
        else
            local top = stack[#stack]
            local first = string.sub(raw, lead, lead)
            if first == "}" or first == "]" then
                if #stack == 1 then
                    error(errors.parse_error("UNEXPECTED_CLOSER", lineno, col0, "closing delimiter with no open collection"))
                end
                if (first == "}") ~= (top.kind == "map") then
                    error(errors.parse_error("MISMATCHED_CLOSER", lineno, col0, "closing delimiter does not match the open collection"))
                end
                local trailing = first_non_ws(raw, lead + 1)
                if trailing <= #raw then
                    error(errors.parse_error("TRAILING_TOKENS", lineno, trailing, "text after a closing delimiter"))
                end
                table.remove(stack)
            else
                local value, after, child
                if top.kind == "map" then
                    local key, intro = read_key(raw, lead, lineno, top)
                    value, after, child = read_value(raw, intro, lineno, lines, i)
                    model.map_set(top.value, key, value)
                else
                    value, after, child = read_value(raw, lead, lineno, lines, i)
                    top.value.items[#top.value.items + 1] = value
                end
                i = after
                if child then
                    if #stack > max_depth then
                        error(errors.parse_error("RESOURCE_LIMIT_EXCEEDED", lineno, child.column or 1, "nesting exceeds the limit of " .. tostring(max_depth)))
                    end
                    stack[#stack + 1] = child
                end
            end
        end
    end
    if comment_depth > 0 then
        error(errors.parse_error("UNCLOSED_COMMENT", comment_line, 1, "block comment is not closed"))
    end
    if #stack > 1 then
        local inner = stack[#stack]
        error(errors.parse_error("UNCLOSED_COLLECTION", inner.line, inner.column or 1, "collection is not closed"))
    end
    documents[#documents + 1] = root
    return documents
end

function M.parse_one(data, max_depth)
    local documents = M.parse(data, max_depth)
    if #documents ~= 1 then
        error(errors.document_count_error(#documents, 1))
    end
    return documents[1]
end

return M
