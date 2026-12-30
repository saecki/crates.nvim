local M = {}

---Trim a TOML comment off the end of the line.
---
---@param line string
---@return string
local function trim_toml_comment(line)
    local pos = line:find("#", nil, true)
    return pos and line:sub(1, pos - 1) or line
end

---@param buf integer
---@param start_row integer?
---@param end_row integer?
---@return string[]
function M.toml_lines(buf, start_row, end_row)
    local lines = vim.api.nvim_buf_get_lines(buf, start_row or 0, end_row or -1, true)
    return vim.iter(lines):map(trim_toml_comment):totable()
end

---@class ParserDiags
---@field [1] ParserDiag
local ParserDiags = {}

---@class ParserDiag
---@field severity vim.diagnostic.Severity
---@field range vim.Range
---@field message string

---@return ParserDiags
function ParserDiags.new()
    return setmetatable({}, { __index = ParserDiags })
end

---Generate a parsing error.
---@param range vim.Range
---@param message string
function ParserDiags:error(range, message)
    ---@type ParserDiag
    local error = {
        severity = vim.diagnostic.severity.ERROR,
        range = range,
        message = message,
    }
    table.insert(self, error)
end

---Generate a parsing warning.
---@param range vim.Range
---@param message string
function ParserDiags:warn(range, message)
    ---@type ParserDiag
    local warning = {
        severity = vim.diagnostic.severity.WARN,
        range = range,
        message = message,
    }
    table.insert(self, warning)
end

---@class Parser
---The current position of the parser within the buffer `lines`.
---@field private [1] vim.Pos
---All lines of the buffer that is being parser. Comments are trimmed off the
---end of the lines during construction.
---@field lines string[]
---Parsing diagnostics.
---@field diags ParserDiags
local Parser = {}
M.Parser = Parser

---Create a new parser with the buffer and line-array.
---
---@param buf integer
---@param lines string[]
---@return Parser
function Parser.new(buf, lines)
    ---@type Parser
    local parser = {
        vim.pos(buf, 0, 0),
        lines = lines,
        diags = ParserDiags.new(),
    }
    return setmetatable(parser, { __index = Parser })
end

---Generate a parsing error.
---@param range vim.Range
---@param message string
function Parser:error(range, message)
    self.diags:error(range, message)
end

---Generate a parsing warning.
---@param range vim.Range
---@param message string
function Parser:warn(range, message)
    self.diags:warn(range, message)
end

---Rewind the parser to the specified position.
---
---@return vim.Pos
function Parser:pos()
    local p = self[1]
    return vim.pos(p.buf, p.row, p.col)
end

---Rewind the parser to the specified position.
---
---@param pos vim.Pos
function Parser:rewind(pos)
    self[1] = pos
end

---Whether the parser is at the end of the file.
---@return boolean
function Parser:at_end()
    if self[1].row >= #self.lines then
        return true
    end

    if self[1].row + 1 == #self.lines then
        return self:remainder() == ""
    end

    return false
end

---Advance to the first column of the next line.
---
---If the end of the buffer is reached, the parser will be moved to the first
---non-existing line and will keep on returning only emtpy strings.
---@return boolean
function Parser:next_line()
    local next = self[1].row < #self.lines

    if next then
        self[1].row = self[1].row + 1
    end
    self[1].col = 0

    return next
end

---Advance the parser within the current line.
---
---0-based offset to add to the current position.
---@param offset integer
function Parser:advance(offset)
    self[1].col = self[1].col + offset
end

---Return the remainder of the current line.
function Parser:remainder()
    if self[1].row >= #self.lines then
        return ""
    else
        return self.lines[self[1].row + 1]:sub(self[1].col + 1)
    end
end

---Search for a pattern and advance the parser after that pattern, if it is found.
---
---The pattern is always anchored with a `^` prefix to the current position.
---
---Return piece of text that was matched the pattern.
---
---@param pattern string
---Inverse of the `plain` option of the `string.find` function.
---@param regex boolean
---@return string?
---@return vim.Range?
function Parser:find(pattern, regex)
    local remainder = self:remainder()
    ---@type string
    local text
    if regex then
        local anchored = "^" .. pattern
        local start_offset, end_offset = remainder:find(anchored)
        if not start_offset then
            return nil, nil
        end
        assert(start_offset == 1)
        text = remainder:sub(start_offset, end_offset)
    else
        if not vim.startswith(remainder, pattern) then
            return nil, nil
        end
        text = pattern
    end

    -- Make a copy of the cursor position.
    local start_pos = self:pos()
    self:advance(text:len())
    local end_pos = self[1]

    ---@type vim.Range
    local range = vim.range(start_pos, end_pos)

    return text, range
end

---Search for and consume a plain pattern directly after the cursor.
---
---@param pattern string
---@return boolean
function Parser:eat(pattern)
    if self:at(pattern) then
        self:advance(pattern:len())
        return true
    else
        return false
    end
end

---Search for a plain pattern directly after the cursor.
---
---@param pattern string
---@return boolean
function Parser:at(pattern)
    local remainder = self:remainder()
    return vim.startswith(remainder, pattern)
end

---Advance the praser until the next non-whitespace character.
---
---Whether to advance the parser until the next line, if no match was found within
---the current lines.
---@param advance_lines boolean
function Parser:skip_whitespace(advance_lines)
    local remainder = self:remainder()
    while not self:at_end() do
        local offset = remainder:find("[^%s]")

        if offset ~= nil then
            -- Found non-whitespace character.
            self:advance(offset - 1)
            return
        end

        if advance_lines then
            -- Advance to the next line
            self:next_line()
            remainder = self:remainder()
        else
            -- Advance to the end of the line
            self:advance(remainder:len())
            return
        end
    end
end

return M
