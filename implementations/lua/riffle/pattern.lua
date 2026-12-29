-- I-Regexp patterns (SCHEMA_SPEC §6, §14; RFC 9485 profile) with a Thompson NFA.
local errors = require("riffle.errors")
local utf8 = require("riffle.utf8")
local categories = require("riffle.unicode_categories")

local M = {}

M.MAX_COUNT = 1000
M.MAX_GROUP_DEPTH = 100
M.MAX_STATES = 100000

local CATEGORY_SET = {}
for name in ("L Ll Lm Lo Lt Lu M Mc Me Mn N Nd Nl No P Pc Pd Pe Pf Pi Po Ps S Sc Sk Sm So Z Zl Zp Zs C Cc Cf Cn Co"):gmatch("%S+") do
    CATEGORY_SET[name] = true
end

local SINGLE_ESCAPES = {
    ["("] = "(", [")"] = ")", ["*"] = "*", ["+"] = "+", ["-"] = "-", ["."] = ".", ["?"] = "?",
    ["["] = "[", ["\\"] = "\\", ["^"] = "^", ["]"] = "]", ["n"] = "\n", ["r"] = "\r", ["t"] = "\t",
    ["{"] = "{", ["|"] = "|", ["}"] = "}", ["$"] = "$",
}

local NOT_NORMAL = {}
for ch in ("()*+.?[\\]{|}^$"):gmatch(".") do NOT_NORMAL[ch] = true end

local function pattern_error(message)
    error(errors.pattern_error(message))
end

local CharSet = {}
CharSet.__index = CharSet

local function new_charset(ranges, cats, negated)
    return setmetatable({ ranges = ranges or {}, categories = cats or {}, negated = negated or false }, CharSet)
end

function CharSet:contains(cp)
    local hit = false
    for _, r in ipairs(self.ranges) do
        if cp >= r[1] and cp <= r[2] then hit = true; break end
    end
    if not hit and #self.categories > 0 then
        local cat = categories.category_of(cp)
        for _, entry in ipairs(self.categories) do
            local name, positive = entry[1], entry[2]
            local inside
            if #name == 2 then inside = (cat == name) else inside = (string.sub(cat, 1, 1) == name) end
            if inside == positive then hit = true; break end
        end
    end
    if self.negated then return not hit end
    return hit
end

local DOT = new_charset({ { 0x0A, 0x0A }, { 0x0D, 0x0D } }, {}, true)

local Parser = {}
Parser.__index = Parser

local function new_parser(cps, original)
    return setmetatable({ cps = cps, pos = 1, depth = 0, original = original }, Parser)
end

function Parser:peek(offset)
    local index = self.pos + (offset or 0)
    return self.cps[index]
end

function Parser:take()
    local cp = self.cps[self.pos]
    self.pos = self.pos + 1
    return cp
end

function Parser:fail(message)
    pattern_error(message .. " at offset " .. tostring(self.pos - 1))
end

local function cp_to_ascii(cp)
    if cp == nil or cp < 0x80 then return cp end
    return nil
end

function Parser:parse()
    local node = self:regexp()
    if self.pos <= #self.cps then self:fail("unmatched ')'") end
    return node
end

function Parser:regexp()
    local branches = { self:branch() }
    while self:peek() == 124 do -- |
        self:take()
        branches[#branches + 1] = self:branch()
    end
    if #branches == 1 then return branches[1] end
    return { kind = "alt", branches = branches }
end

function Parser:branch()
    local pieces = {}
    while true do
        local cp = self:peek()
        if cp == nil or cp == 124 or cp == 41 then break end -- | )
        pieces[#pieces + 1] = self:piece()
    end
    return { kind = "cat", pieces = pieces }
end

function Parser:piece()
    local cp = self:peek()
    if cp == 42 or cp == 43 or cp == 63 or cp == 123 then -- * + ? {
        self:fail("quantifier with no preceding atom")
    end
    local atom = self:atom()
    local nxt = self:peek()
    if nxt == 42 or nxt == 43 or nxt == 63 or nxt == 123 then
        local low, high = self:quantifier()
        local after = self:peek()
        if after == 42 or after == 43 or after == 63 or after == 123 then
            self:fail("quantifier after a quantifier")
        end
        return { kind = "rep", child = atom, low = low, high = high }
    end
    return atom
end

function Parser:quantifier()
    local ch = self:take()
    if ch == 42 then return 0, nil end
    if ch == 43 then return 1, nil end
    if ch == 63 then return 0, 1 end
    local low = self:count()
    if self:peek() == 125 then -- }
        self:take()
        return low, low
    end
    if self:peek() ~= 44 then self:fail("malformed range quantifier") end -- ,
    self:take()
    if self:peek() == 125 then
        self:take()
        return low, nil
    end
    local high = self:count()
    if self:peek() ~= 125 then self:fail("malformed range quantifier") end
    self:take()
    if high < low then self:fail("range quantifier maximum is smaller than its minimum") end
    return low, high
end

function Parser:count()
    local start = self.pos
    while true do
        local cp = self:peek()
        if cp == nil or cp < 48 or cp > 57 then break end
        self:take()
    end
    local digits = {}
    for i = start, self.pos - 1 do digits[#digits + 1] = string.char(self.cps[i]) end
    local text = table.concat(digits)
    if text == "" then self:fail("range quantifier needs a count") end
    local significant = text:gsub("^0+", "")
    if significant == "" then significant = "0" end
    if #significant > 4 or tonumber(significant) > M.MAX_COUNT then
        self:fail("range quantifier count exceeds " .. tostring(M.MAX_COUNT))
    end
    return tonumber(significant)
end

function Parser:atom()
    local cp = self:take()
    if cp == 40 then -- (
        self.depth = self.depth + 1
        if self.depth > M.MAX_GROUP_DEPTH then
            self:fail("groups nest more than " .. tostring(M.MAX_GROUP_DEPTH) .. " levels")
        end
        local node = self:regexp()
        if self:peek() ~= 41 then self:fail("unclosed group") end
        self:take()
        self.depth = self.depth - 1
        return node
    end
    if cp == 46 then return { kind = "set", cset = DOT } end -- .
    if cp == 91 then return { kind = "set", cset = self:char_class() } end -- [
    if cp == 92 then return { kind = "set", cset = self:escape(false) } end -- \\,
    if cp == 94 then return { kind = "bol" } end -- ^
    if cp == 36 then return { kind = "eol" } end -- $
    if cp < 0x80 and NOT_NORMAL[string.char(cp)] then
        self.pos = self.pos - 1
        self:fail("unescaped '" .. string.char(cp) .. "'")
    end
    return { kind = "set", cset = new_charset({ { cp, cp } }) }
end

function Parser:property_escape(positive)
    if self:peek() ~= 123 then self:fail("property escape needs braces") end -- {
    self:take()
    local start = self.pos
    while self:peek() ~= nil and self:peek() ~= 125 do self:take() end
    if self:peek() ~= 125 then self:fail("unclosed property escape") end
    local chars = {}
    for i = start, self.pos - 1 do chars[#chars + 1] = string.char(self.cps[i]) end
    local name = table.concat(chars)
    self:take()
    if not CATEGORY_SET[name] then self:fail("unknown general category") end
    return new_charset({}, { { name, positive } })
end

function Parser:escape(in_class)
    local cp = self:peek()
    if cp == nil then self:fail("backslash at end of pattern") end
    self:take()
    if cp == 112 or cp == 80 then -- p P
        return self:property_escape(cp == 112)
    end
    local ch = cp < 0x80 and string.char(cp) or nil
    local literal = ch and SINGLE_ESCAPES[ch]
    if literal == nil then
        self.pos = self.pos - 1
        self:fail("unsupported escape")
    end
    local lcp = string.byte(literal, 1)
    return new_charset({ { lcp, lcp } })
end

function Parser:class_char()
    local cp = self:peek()
    if cp == nil then self:fail("unclosed character class") end
    if cp == 92 then -- backslash
        self:take()
        local nxt = self:peek()
        if nxt == nil then self:fail("backslash at end of pattern") end
        if nxt == 112 or nxt == 80 then self:fail("a property escape cannot be a range end") end
        local ch = nxt < 0x80 and string.char(nxt) or nil
        local literal = ch and SINGLE_ESCAPES[ch]
        if literal == nil then self:fail("unsupported escape") end
        self:take()
        return string.byte(literal, 1)
    end
    if cp == 91 or cp == 93 or cp == 45 then -- [ ] -
        self:fail("'" .. string.char(cp) .. "' is not a class character here")
    end
    self:take()
    return cp
end

function Parser:cce1(ranges, cats)
    if self:peek() == 92 and (self:peek(1) == 112 or self:peek(1) == 80) then
        self:take()
        local positive = self:take() == 112
        local charset = self:property_escape(positive)
        for _, entry in ipairs(charset.categories) do cats[#cats + 1] = entry end
        return
    end
    local lo = self:class_char()
    if self:peek() == 45 and self:peek(1) ~= nil and self:peek(1) ~= 93 then
        self:take()
        local hi = self:class_char()
        if lo > hi then self:fail("class range is reversed") end
        ranges[#ranges + 1] = { lo, hi }
    else
        ranges[#ranges + 1] = { lo, lo }
    end
end

function Parser:char_class()
    local negated = false
    if self:peek() == 94 then self:take(); negated = true end
    local ranges, cats = {}, {}
    if self:peek() == 45 then
        self:take()
        ranges[#ranges + 1] = { 0x2D, 0x2D }
    elseif self:peek() == 93 or self:peek() == nil then
        self:fail("empty character class")
    else
        self:cce1(ranges, cats)
    end
    while true do
        local cp = self:peek()
        if cp == nil then self:fail("unclosed character class") end
        if cp == 93 then self:take(); break end
        if cp == 45 then
            self:take()
            if self:peek() ~= 93 then self:fail("'-' inside a class must be first, last, or a range") end
            self:take()
            ranges[#ranges + 1] = { 0x2D, 0x2D }
            break
        end
        self:cce1(ranges, cats)
    end
    return new_charset(ranges, cats, negated)
end

-- Size estimate and NFA construction.

local CHAR, SPLIT, BOL, EOL, MATCH, JUMP = 1, 2, 3, 4, 5, 6

local SIZE_CAP = M.MAX_STATES + 1
local function sat_add(a, b)
    if a >= SIZE_CAP or b >= SIZE_CAP or a + b > SIZE_CAP then return SIZE_CAP end
    return a + b
end
local function sat_mul(a, b)
    if a == 0 or b == 0 then return 0 end
    if a >= SIZE_CAP or b >= SIZE_CAP or a > SIZE_CAP // b then return SIZE_CAP end
    local p = a * b
    if p > SIZE_CAP then return SIZE_CAP end
    return p
end

local function size(node)
    local kind = node.kind
    if kind == "set" or kind == "bol" or kind == "eol" then return 1 end
    if kind == "cat" then
        local total = 0
        for _, child in ipairs(node.pieces) do total = sat_add(total, size(child)) end
        if total == 0 then return 1 end
        return total
    end
    if kind == "alt" then
        local total = 0
        for _, child in ipairs(node.branches) do total = sat_add(total, size(child)) end
        return sat_add(total, 2 * #node.branches)
    end
    local s = size(node.child)
    if node.high == nil then return sat_add(sat_add(sat_mul(node.low, s), s), 2) end
    return sat_add(sat_add(sat_mul(node.low, s), sat_mul(node.high - node.low, sat_add(s, 1))), 1)
end

local Builder = {}
Builder.__index = Builder

local function new_builder()
    return setmetatable({ kind = {}, out1 = {}, out2 = {}, cset = {} }, Builder)
end

function Builder:state(kind, cset)
    local n = #self.kind + 1
    self.kind[n] = kind
    self.out1[n] = 0
    self.out2[n] = 0
    self.cset[n] = cset
    return n
end

function Builder:patch(outs, target)
    for _, entry in ipairs(outs) do
        local state, slot = entry[1], entry[2]
        if slot == 1 then self.out1[state] = target else self.out2[state] = target end
    end
end

function Builder:build(node)
    local kind = node.kind
    if kind == "set" then
        local s = self:state(CHAR, node.cset)
        return s, { { s, 1 } }
    end
    if kind == "bol" or kind == "eol" then
        local s = self:state(kind == "bol" and BOL or EOL, nil)
        return s, { { s, 1 } }
    end
    if kind == "cat" then
        if #node.pieces == 0 then
            local s = self:state(JUMP, nil)
            return s, { { s, 1 } }
        end
        local start, outs = self:build(node.pieces[1])
        for i = 2, #node.pieces do
            local cstart, couts = self:build(node.pieces[i])
            self:patch(outs, cstart)
            outs = couts
        end
        return start, outs
    end
    if kind == "alt" then
        local branches = {}
        for i, child in ipairs(node.branches) do
            local bstart, bouts = self:build(child)
            branches[i] = { bstart, bouts }
        end
        local last = branches[#branches]
        local start, outs = last[1], last[2]
        for i = #branches - 1, 1, -1 do
            local bstart, bouts = branches[i][1], branches[i][2]
            local split = self:state(SPLIT, nil)
            self.out1[split] = bstart
            self.out2[split] = start
            start = split
            local merged = {}
            for _, o in ipairs(bouts) do merged[#merged + 1] = o end
            for _, o in ipairs(outs) do merged[#merged + 1] = o end
            outs = merged
        end
        return start, outs
    end
    -- rep
    local start = nil
    local outs = {}
    local function append(frag_start, frag_outs)
        if start == nil then
            start = frag_start
        else
            self:patch(outs, frag_start)
        end
        outs = frag_outs
    end
    for _ = 1, node.low do
        local fs, fo = self:build(node.child)
        append(fs, fo)
    end
    if node.high == nil then
        local split = self:state(SPLIT, nil)
        local cstart, couts = self:build(node.child)
        self.out1[split] = cstart
        self:patch(couts, split)
        append(split, { { split, 2 } })
    else
        for _ = 1, node.high - node.low do
            local split = self:state(SPLIT, nil)
            local cstart, couts = self:build(node.child)
            self.out1[split] = cstart
            local fused = {}
            for _, o in ipairs(couts) do fused[#fused + 1] = o end
            fused[#fused + 1] = { split, 2 }
            append(split, fused)
        end
    end
    if start == nil then
        local s = self:state(JUMP, nil)
        return s, { { s, 1 } }
    end
    return start, outs
end

local Pattern = {}
Pattern.__index = Pattern

local function closure(self, seeds, pos, length, marks, gen)
    local kind, out1, out2 = self.kind, self.out1, self.out2
    local result = {}
    local stack = {}
    for _, s in ipairs(seeds) do stack[#stack + 1] = s end
    while #stack > 0 do
        local s = table.remove(stack)
        if s > 0 and marks[s] ~= gen then
            marks[s] = gen
            local k = kind[s]
            if k == SPLIT then
                stack[#stack + 1] = out2[s]
                stack[#stack + 1] = out1[s]
            elseif k == JUMP then
                stack[#stack + 1] = out1[s]
            elseif k == BOL then
                if pos == 0 then stack[#stack + 1] = out1[s] end
            elseif k == EOL then
                if pos == length then stack[#stack + 1] = out1[s] end
            else
                result[#result + 1] = s
            end
        end
    end
    return result
end

function Pattern:fullmatch(subject)
    local cps = {}
    local i, n = 1, #subject
    while i <= n do
        local cp, nxt = utf8.decode_at(subject, i)
        if not cp then return false end
        cps[#cps + 1] = cp
        i = nxt
    end
    local length = #cps
    local marks = {}
    local gen = 1
    local current = closure(self, { self.start }, 0, length, marks, gen)
    local kind, cset, out1 = self.kind, self.cset, self.out1
    for pos = 1, length do
        if #current == 0 then return false end
        local cp = cps[pos]
        local nxt = {}
        for _, s in ipairs(current) do
            if kind[s] == CHAR and cset[s]:contains(cp) then
                nxt[#nxt + 1] = out1[s]
            end
        end
        gen = gen + 1
        current = closure(self, nxt, pos, length, marks, gen)
    end
    for _, s in ipairs(current) do
        if kind[s] == MATCH then return true end
    end
    return false
end

function M.compile_pattern(source)
    if type(source) ~= "string" then pattern_error("a pattern is text") end
    local cps = {}
    local i, n = 1, #source
    while i <= n do
        local cp, nxt = utf8.decode_at(source, i)
        if not cp then pattern_error("pattern is not valid UTF-8") end
        if cp >= 0xD800 and cp <= 0xDFFF then pattern_error("pattern holds a surrogate code point") end
        cps[#cps + 1] = cp
        i = nxt
    end
    local ast = new_parser(cps, source):parse()
    if size(ast) > M.MAX_STATES then
        pattern_error("pattern size exceeds " .. tostring(M.MAX_STATES))
    end
    local builder = new_builder()
    local start, outs = builder:build(ast)
    local match = builder:state(MATCH, nil)
    builder:patch(outs, match)
    return setmetatable({ source = source, kind = builder.kind, out1 = builder.out1, out2 = builder.out2, cset = builder.cset, start = start }, Pattern)
end

return M
