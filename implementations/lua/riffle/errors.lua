-- Riffle error objects. Reasons never contain scalar values from a document.
local M = {}

local function make(kind, fields)
    local err = { __riffle_error = true, kind = kind }
    for k, v in pairs(fields or {}) do err[k] = v end
    local mt = {
        __tostring = function(self)
            if self.kind == "parse" or self.kind == "access" then
                local where = self.path_text and (" at " .. self.path_text) or ""
                if self.line then where = where .. " (line " .. tostring(self.line) .. ")" end
                return self.category .. where .. ": " .. tostring(self.reason or "")
            elseif self.problems then
                local p = self.problems[1]
                local msg = p and tostring(p) or "riffle error"
                if #self.problems > 1 then msg = msg .. " (and " .. tostring(#self.problems - 1) .. " more problems)" end
                return msg
            end
            return tostring(self.message or self.reason or self.kind)
        end,
    }
    return setmetatable(err, mt)
end

function M.parse_error(category, line, column, reason)
    return make("parse", { category = category, line = line, column = column, reason = reason })
end

function M.access_error(category, reason, path, line, column)
    local path_text = nil
    if path ~= nil then path_text = require("riffle.path").render_path(path) end
    return make("access", { category = category, reason = reason, path = path, path_text = path_text, line = line, column = column })
end

function M.document_count_error(actual, expected)
    expected = expected or 1
    return make("document_count", { actual = actual, expected = expected, message = "expected " .. tostring(expected) .. " document, found " .. tostring(actual) })
end

function M.configuration_error(message)
    return make("configuration", { message = message })
end

function M.write_error(message, category)
    return make("write", { category = category or "INVALID_TREE", message = message })
end

function M.schema_error(problems)
    return make("schema", { problems = problems })
end

function M.validation_error(problems)
    return make("validation", { problems = problems })
end

function M.stream_validation_error(problems)
    return make("stream_validation", { problems = problems })
end

function M.pattern_error(message)
    return make("pattern", { message = message })
end

function M.is_error(err, kind)
    return type(err) == "table" and err.__riffle_error == true and (kind == nil or err.kind == kind)
end

return M
