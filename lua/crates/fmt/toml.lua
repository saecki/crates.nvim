local util = require("crates.util")

local M = {}

---@enum TomlType
local Type = {
    BOOL = 1,
    INT = 2,
    FLOAT = 3,
    STRING = 4,
    ARRAY = 5,
    INLINE_TABLE = 6,
}
M.Type = Type

local TYPE_NAMES = {
    [Type.BOOL] = "bool",
    [Type.INT] = "int",
    [Type.FLOAT] = "float",
    [Type.STRING] = "string",
    [Type.ARRAY] = "array",
    [Type.INLINE_TABLE] = "inline-table",
}
M.TYPE_NAMES = TYPE_NAMES


-- Entries are key-value assignments --

---An assignment with a value
---@class TomlEntry
---The range of entry, excluding surrounding whitespace and the optional comma.
---@field range vim.Range
---Range of the value including surrounding whitespace, but excluding the comma.
---@field decor vim.Range
---The key of the entry.
---@field key TomlKey?
---The equals sign between key and value.
---@field eq vim.Range?
---The value of the entry.
---@field value TomlValue?
---Whether there is a comma after the `decor` range.
---@field comma boolean

---@class TomlEntryString: TomlEntry
---The text value of the string.
---@field value TomlString

---@class TomlEntryBool: TomlEntry
---The boolean value.
---@field value TomlBool

---@class TomlEntryStringArray: TomlEntry
---The array values.
---@field value TomlArray


-- Items are values inside an array --

---An array item.
---@class TomlItem
---The range of entry, excluding surrounding whitespace and the optional comma.
---@field range vim.Range
---Range of the value including surrounding whitespace, but excluding the comma.
---@field decor vim.Range
---The value of the entry.
---@field value TomlValue?
---Whether there is a comma after the `decor` range.
---@field comma boolean

---@class TomlItemString: TomlItem
---@field value TomlString


---A TOML key. Can either be a bare identifier or a quoted string key.
---@class TomlKey
---@field literal_range vim.Range
---@field text_range vim.Range
---@field text string
---@field quote Quotes?


---@class TomlValue
---Range of the literal value. String quotes are included.
---@field literal_range vim.Range
---The type of the value
---@field type TomlType

---@class TomlInlineTable: TomlValue
---The array may also contain values of other types or missing values, we retain
---them so we can achieve better edits, even when there are parsing errors.
---@field entries TomlEntry[]
---The range inside the array brackets.
---@field entries_range vim.Range
---@field unclosed boolean

---@class TomlArray: TomlValue
---The array may also contain values of other types or missing values, we retain
---them so we can achieve better edits, even when there are parsing errors.
---@field items TomlItem[]
---The range inside the array brackets.
---@field items_range vim.Range
---@field unclosed boolean

---@class TomlBool: TomlValue
---@field value boolean

---@class TomlString: TomlValue
---@field text_range vim.Range
---@field text string
---@field quote Quotes

---@class Quotes
---@field s string
---@field e string?


---@class TomlDiag
---@field severity vim.diagnostic.Severity
---@field range vim.Range
---@field message string

---Trim a TOML comment off the end of the line.
---
---@param line string
---@return string
local function trim_comment(line)
    local uncommented = line:match("^([^#]*)#.*$")
    return uncommented or line
end

---@class Parser
---The current position of the parser within the buffer `lines`.
---@field private [1] vim.Pos
---All lines of the buffer that is being parser. Comments are trimmed off the
---end of the lines during construction.
---@field lines string[]
---
---Parsing diagnostics.
---@field diags TomlDiag[]
---
---The active dependency section. This is nil if none has been found or there
---was another section after it.
---@field current_dep_section CargoSection?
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

        lines = vim.iter(lines):map(trim_comment):totable(),
        diags = {},
    }
    return setmetatable(parser, { __index = Parser })
end

---Create a parser for the specified buffer.
---
---@param buf integer
---@return Parser
function Parser.from_buf(buf)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    return Parser.new(buf, lines)
end

---Create a parser for reparsing the specified line range.
---
---@param crate CargoCrate
---@param line_delta integer
---@return Parser
function Parser.for_crate(crate, line_delta)
    local range = crate:lines()
    range.end_row = range.end_row + line_delta

    ---@type vim.Pos
    local pos = vim.pos(range.buf, range.start_row, 0)
    local lines = vim.api.nvim_buf_get_lines(range.buf, 0, -1, false)

    -- Remove other lines, so the parser stops after the crate.
    for i = range.end_row + 1, #lines do
        table.remove(lines, i)
    end

    local parser = Parser.new(range.buf, lines)

    -- Set the section, so crates are being parsed.
    -- When the crate uses the table syntax, the section will be overwritten.
    parser.current_dep_section = crate.section
    parser[1] = pos

    return parser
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

---Generate a parsing error.
---@param range vim.Range
---@param message string
function Parser:error(range, message)
    ---@type TomlDiag
    local error = {
        severity = vim.diagnostic.severity.ERROR,
        range = range,
        message = message,
    }
    table.insert(self.diags, error)
end

---Generate a parsing warning.
---@param range vim.Range
---@param message string
function Parser:warn(range, message)
    ---@type TomlDiag
    local warning = {
        severity = vim.diagnostic.severity.WARN,
        range = range,
        message = message,
    }
    table.insert(self.diags, warning)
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

    local start_pos = self[1]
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


---The stop-set is a set of characters the parser should stop at, if the string
---is unclosed. String parsing will never advance past the end of the line.
---
---@param parser Parser
---@param stop_set string?
---@return TomlString?
local function parse_string(parser, stop_set)
    local literal_start = parser:pos()

    local start_quote = parser:find('"', false) or parser:find("'", false)
    if not start_quote then
        return nil
    end

    -- FIXME: This doesn't handle escape sequences and multi-line strings.
    -- Though for the types of documents we parse, that shouldn't be an issue.
    local text_start = parser:pos()
    local text = parser:find("[^" .. start_quote .. "]*", true)
    local text_end = parser:pos()

    local end_quote = parser:eat(start_quote) and start_quote or nil
    if not end_quote then
        if stop_set then
            -- If the end quote wasn't found, and a stop-set is provided,
            -- search for a stop-set character.
            parser:rewind(text_start)
            text = parser:find("[^" .. stop_set .. "]*", true)
            text_end = parser:pos()
        end

        ---@type vim.Range
        local error_range = vim.range(literal_start, parser:pos())
        parser:error(error_range, "unclosed string")
    end

    if text == nil then
        return nil
    end

    local literal_end = parser:pos()

    ---@type TomlString
    return {
        literal_range = vim.range(literal_start, literal_end),
        type = Type.STRING,
        text_range = vim.range(text_start, text_end),
        text = text,
        quote = { s = start_quote, e = end_quote },
    }
end

---@param parser Parser
---@param string_stop_set string?
---@return TomlValue?
local function parse_value(parser, string_stop_set)
    local literal_start = parser:pos()

    ---@return vim.Range
    local function literal_range()
        return vim.range(literal_start, parser:pos())
    end

    if parser:at('"') or parser:at("'") then
        return parse_string(parser, string_stop_set)
    elseif parser:at("[") then
        return M.parse_array(parser)
    elseif parser:at("{") then
        return M.parse_inline_table(parser)
    elseif parser:at("t") then
        -- boolean
        local literal = parser:find("tr?u?e?", true)
        if literal ~= "true" then
            parser:error(literal_range(), "invalid boolean, expected `true`")
        end

        ---@type TomlBool
        return {
            literal_range = literal_range(),
            type = Type.BOOL,
            value = true,
        }
    elseif parser:at("f") then
        -- boolean
        local literal = parser:find("fa?l?s?e?", true)
        if literal ~= "false" then
            parser:error(literal_range(), "invalid boolean, expected `false`")
        end

        ---@type TomlBool
        return {
            literal_range = literal_range(),
            type = Type.BOOL,
            value = false
        }
    elseif parser:find("[0-9]+", true) then
        -- int or float
        local type = Type.INT
        if parser:eat(".") then
            parser:find("[0-9]+", true)
            type = Type.FLOAT
        end
        if parser:eat("e") or parser:eat("E") then
            local _sign = parser:eat("-") or parser:eat("+")
            parser:find("[0-9]+", true)
            type = Type.FLOAT
        end

        return {
            literal_range = literal_range(),
            type = type,
        }
    end
end

---Parse either a bare or a quoted (string) key.
---@param parser Parser
---@param string_stop_set string
---@return TomlKey?
function M.parse_key(parser, string_stop_set)
    local key, key_range = parser:find("[a-zA-Z0-9_%-]+", true)
    if key and key_range then
        ---@type TomlKey
        return {
            literal_range = key_range,
            text_range = key_range,
            text = key,
            quote = nil,
        }
    end

    --- If the string is unclosed, stop at:
    --- - periods: separating keys
    --- - equal signs: before a following value
    --- - right brackets: at the end of a table header
    local string = parse_string(parser, string_stop_set)
    if string then
        if string.quote.s:len() > 1 then
            parser:error(string.literal_range, "multi-line strings cannot be used as TOML keys")
        end

        ---@type TomlKey
        return {
            literal_range = string.literal_range,
            text_range = string.text_range,
            text = string.text,
            quote = string.quote,
        }
    end
end

---@param parser Parser
---@return TomlArray?
function M.parse_array(parser)
    local literal_start = parser:pos()
    if not parser:eat("[") then
        return nil
    end

    local items_start = parser:pos()

    ---@type TomlItem[]
    local items = {}
    local decor_start = parser:pos()
    while not parser:at_end() do
        parser:skip_whitespace(true)
        local range_start = parser:pos()

        -- Never advance past commas, when parsing crate features.
        local value = parse_value(parser, ",%]%}")

        local range_end = parser:pos()
        parser:skip_whitespace(true)
        local decor_end = parser:pos()

        local comma = parser:eat(",")

        if not value then
            ---@type vim.Range
            local error_range = vim.range(decor_start, parser:pos())
            parser:error(error_range, "expected value")
        end

        ---@type TomlItem
        local item = {
            range = vim.range(range_start, range_end),
            decor = vim.range(decor_start, decor_end),
            value = value,
            comma = comma,
        }

        -- Set decor_start for the next item, before skipping whitespace.
        decor_start = parser:pos()

        parser:skip_whitespace(true)

        if parser:at("]") then
            if value or comma then
                table.insert(items, item)
            end
            break
        end

        if not comma then
            parser:error(vim.range(parser:pos(), parser:pos()), "missing comma")

            -- If both the value *and* the following comma are missing, there is
            -- a more fundamental parsing issue.
            if not value then
                break
            end
        end

        table.insert(items, item)
    end

    local items_end = parser:pos()
    local unclosed = not parser:eat("]")
    if unclosed then
        -- Rewind parser to the end of the last valid item.
        local last = items[#items]
        local range_end = last and util.range_end(last.range) or items_start
        parser:rewind(range_end)
        items_end = range_end

        ---@type vim.Range
        local error_range = vim.range(literal_start, parser:pos())
        parser:error(error_range, "unclosed array")
    end

    local range_end = parser:pos()

    ---@type TomlArray
    return {
        literal_range = vim.range(literal_start, range_end),
        type = Type.ARRAY,
        items = items,
        items_range = vim.range(items_start, items_end),
        unclosed = unclosed,
    }
end

---@param parser Parser
---@return TomlInlineTable?
function M.parse_inline_table(parser)
    local literal_start = parser:pos()
    if not parser:eat("{") then
        return nil
    end

    local entries_start = parser:pos()

    ---@type TomlEntry[]
    local entries = {}
    local decor_start = parser:pos()
    while not parser:at_end() do
        parser:skip_whitespace(true)

        local range_start = parser:pos()
        local entry = M.parse_entry(parser, decor_start, "%,%]%}")
        local range_end = parser:pos()

        parser:skip_whitespace(true)

        local decor_end = parser:pos()

        local comma = parser:eat(",")

        if not entry then
            ---@type vim.Range
            local error_range = vim.range(decor_start, parser:pos())
            parser:error(error_range, "expected entry")

            -- Create entry, in case a comma was found
            entry = {
                decor = vim.range(decor_start, decor_end),
                range = vim.range(range_start, range_end),
                comma = comma,
            }
        else
            entry.decor.end_row = decor_end.row
            entry.decor.end_col = decor_end.col
            entry.comma = comma
        end

        -- Set decor_start for the next item, before skipping whitespace.
        decor_start = parser:pos()

        parser:skip_whitespace(true)

        if parser:at("}") then
            if entry.key or entry.value or entry.comma then
                table.insert(entries, entry)
            end
            break
        end

        if not comma then
            parser:error(vim.range(parser:pos(), parser:pos()), "missing comma")

            -- If both the entry *and* the following comma are missing, there is
            -- a more fundamental parsing issue.
            if not entry.key and not entry.value then
                break
            end
        end

        table.insert(entries, entry)
    end

    local entries_end = parser:pos()
    local unclosed = not parser:eat("}")
    if unclosed then
        -- Rewind parser to the end of the last valid item.
        local last = entries[#entries]
        local range_end = last and util.range_end(last.range) or entries_start
        parser:rewind(range_end)
        entries_end = range_end

        ---@type vim.Range
        local error_range = vim.range(literal_start, parser:pos())
        parser:error(error_range, "unclosed inline-table")
    end

    local range_end = parser:pos()

    ---@type TomlInlineTable
    return {
        literal_range = vim.range(literal_start, range_end),
        type = Type.INLINE_TABLE,
        entries = entries,
        entries_range = vim.range(entries_start, entries_end),
        unclosed = unclosed,
    }
end

---Parses a key-value pair.
---
---This doesn't advance the parser to the next line, unless the value itself
---spans multiple lines. Even then, the parser is left immediately after it.
---
---@param parser Parser
---@param decor_start vim.Pos
---@param string_stop_set string?
---@return TomlEntry?
function M.parse_entry(parser, decor_start, string_stop_set)
    local range_start = parser:pos()

    local key = M.parse_key(parser, (string_stop_set or "") .. "%.=")
    if not key then
        -- Allow missing keys, if there is an equals sign.
        if not parser:at("=") then
            return
        end

        parser:error(vim.range(decor_start, range_start), "missing key before `=`")
    end

    -- NOTE: Consider supporting dotted keys here.
    -- Lookup in two steps: 1. by section key 2. by name
    --
    -- Keys of crates could then occur anywhere in the section, with other
    -- crates being interspersed. Edits become significantly more complicated.
    --
    -- A first step could be to add parsing suport, and just bail on any
    -- more complex edits.

    local key_end = parser:pos()

    parser:skip_whitespace(false)

    local eq_start = parser:pos()
    if not parser:eat("=") then
        ---@type vim.Range
        local error_range = vim.range(key_end, parser:pos())
        parser:error(error_range, "expected `=`")
    end
    local eq_end = parser:pos()

    parser:skip_whitespace(false)

    local value = parse_value(parser, string_stop_set)
    if not value then
        ---@type vim.Range
        local error_range = vim.range(eq_end, parser:pos())
        parser:error(error_range, "expected value")
    end

    local range_end = parser:pos()

    parser:skip_whitespace(false)

    local decor_end = parser:pos()

    ---@type TomlEntry
    return {
        range = vim.range(range_start, range_end),
        decor = vim.range(decor_start, decor_end),
        key = key,
        eq = vim.range(eq_start, eq_end),
        value = value,
        comma = false,
    }
end


---@param parser Parser
---@param type TomlType
---@param value TomlValue?
---@return boolean
function M.expect(parser, type, value)
    if value then
        if value.type == type then
            return true
        else
            local expected = TYPE_NAMES[type]
            local actual = TYPE_NAMES[value.type]
            parser:error(value.literal_range, string.format("expected `%s` found `%s`", expected, actual))
        end
    end
    return false
end

---@param parser Parser
---@param entry TomlEntry
---@return TomlEntryStringArray?
function M.expect_entry_array(parser, entry)
    if entry.value and M.expect(parser, Type.ARRAY, entry.value) then
        ---@cast entry TomlEntryStringArray
        return entry
    end
end

---@param parser Parser
---@param entry TomlEntry
---@return TomlEntryString?
function M.expect_entry_string(parser, entry)
    if entry.value and M.expect(parser, Type.STRING, entry.value) then
        ---@cast entry TomlEntryString
        return entry
    end
end

---@param parser Parser
---@param entry TomlEntry
---@return TomlEntryBool?
function M.expect_entry_bool(parser, entry)
    if entry.value and M.expect(parser, Type.BOOL, entry.value) then
        ---@cast entry TomlEntryBool
        return entry
    end
end

return M
