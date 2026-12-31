-- A best effort, resilient TOML 1.1 parser.
--
-- Retain as much partial state as possible.
--
-- If a `parse_something()` function returns `nil`, it shouldn't have advanced
-- the parser past any non-whitespace characters. This means, once the parser
-- consumed any non-whitespace text, it should return some partial form of the
-- syntax construct it started parsing.
--
-- The parser shouldn't silently skip text that it can't interpret.
-- If unexpected text is encountered , an error should be generated.

local util = require("crates.util")
local types = require("crates.util.types")
local LineRange = types.LineRange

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

---@class TomlFile
---Entries of the root table
---@field entries TomlEntry[]
---All tables and array-of-tables
---@field tables TomlTable[]

---@class TomlTable
---@field lines LineRange
---@field header TomlHeader
---@field entries TomlEntry[]
local Table = {}

---@param obj TomlTable
---@return TomlTable
function Table.new(obj)
    return setmetatable(obj, { __index = Table })
end

---Find the index of the first entry with the key.
---
---@param key string
---@return integer?
function Table:key_index(key)
    for i, entry in ipairs(self.entries) do
        if entry.key and entry.key.text == key then
            return i
        end
    end
end

---Whether the table entries are alphabetically ordered by key.
---
---@return boolean
function Table:is_sorted()
    local sorted = true
    local prev = nil
    for _, entry in ipairs(self.entries) do
        -- Ignore entries without keys.
        if entry.key then
            if prev and prev.key.text > entry.key.text then
                sorted = false
                break
            end
            prev = entry
        end
    end

    return sorted
end

---Either a table or array-of-tables header
---@class TomlHeader
---Range of the header, including the brackets `[]`.
---@field range vim.Range
---Range of the keys inside the brackets `[]`.
---@field keys_range vim.Range
---The list of dot-separated keys.
---@field keys TomlKey[]
---Whether this is an array header, enclosed in two pairs of brackets, e.g. `[[bin]]`.
---@field is_array boolean
---The number of unclosed brackets or `nil` if everything is properly closed.
---@field unclosed integer?

---An assignment with a value.
---
---@class TomlEntry
---The range of key-value assignment, excluding surrounding whitespace and the optional comma.
---@field assign_range vim.Range
---The key of the entry.
---@field key TomlKey?
---The equals sign between key and value.
---@field eq vim.Range?
---The value of the entry.
---@field value TomlValue?
---The range of an optional following comma.
---@field comma vim.Range?
local Entry = {}
M.Entry = Entry

---@param obj TomlEntry
---@return TomlEntry
function Entry.new(obj)
    return setmetatable(obj, { __index = Entry })
end

---@return vim.Pos
function Entry:range_start()
    return util.range_start(self.assign_range)
end

---@return vim.Pos
function Entry:range_end()
    return util.range_end(self.comma or self.assign_range)
end

---@return vim.Range
function Entry:range()
    return util.range_across(self.assign_range, self.comma or self.assign_range)
end

---@class TomlEntryString: TomlEntry
---The text value of the string.
---@field value TomlString

---@class TomlEntryBool: TomlEntry
---The boolean value.
---@field value TomlBool

---@class TomlEntryArray: TomlEntry
---The array values.
---@field value TomlArray


---An array item.
---
---@class TomlItem
---The range of entry, excluding surrounding whitespace and the optional comma.
---@field value_range vim.Range
---The value of the entry.
---@field value TomlValue?
---The range of an optional following comma.
---@field comma vim.Range?
local Item = {}

---@param obj TomlItem
---@return TomlItem
function Item.new(obj)
    return setmetatable(obj, { __index = Item })
end

---@return vim.Pos
function Item:range_start()
    return util.range_start(self.value_range)
end

---@return vim.Pos
function Item:range_end()
    return util.range_end(self.comma or self.value_range)
end

---@return vim.Range
function Item:range()
    return util.range_across(self.value_range, self.comma or self.value_range)
end

---@class TomlItemString: TomlItem
---@field value TomlString

---@class TomlItemBool: TomlItem
---@field value TomlBool

---A TOML key. Can either be a bare identifier or a quoted string key.
---@class TomlKey
---@field literal_range vim.Range
---@field text_range vim.Range
---@field text string
---@field quote Quotes?
---@field dot vim.Range?
local Key = {}

---@param obj TomlKey
---@return TomlKey
function Key.new(obj)
    return setmetatable(obj, { __index = Key })
end

---@return vim.Pos
function Key:range_start()
    return util.range_start(self.literal_range)
end

---@return vim.Pos
function Key:range_end()
    return util.range_end(self.dot or self.literal_range)
end

---@return vim.Range
function Key:range()
    return util.range_across(self.literal_range, self.dot or self.literal_range)
end

---@class TomlInlineTable: TomlValue
---The inline table entries.
---@field entries TomlEntry[]
---The range inside the array brackets.
---@field entries_range vim.Range
---@field unclosed boolean
local InlineTable = {}

---@param obj TomlInlineTable
---@return TomlInlineTable
function InlineTable.new(obj)
    return setmetatable(obj, { __index = InlineTable })
end

---Find the index of the first entry with the key.
---
---@param key string
---@return integer?
function InlineTable:key_index(key)
    for i, entry in ipairs(self.entries) do
        if entry.key and entry.key.text == key then
            return i
        end
    end
end

---@class TomlArray: TomlValue
---The array may also contain values of other types or missing values, we retain
---them so we can achieve better edits, even when there are parsing errors.
---@field items TomlItem[]
---The range inside the array brackets.
---@field items_range vim.Range
---@field unclosed boolean
local Array = {}

---@param obj TomlArray
---@return TomlArray
function Array.new(obj)
    return setmetatable(obj, { __index = Array })
end

---Find the index of the first item with the scalar value.
---
---@param scalar TomlScalar
---@return integer?
function Array:scalar_index(scalar)
    for i, item in ipairs(self.items) do
        if item.value then
            if item.value.type == Type.STRING then
                ---@cast item TomlItemString
                if item.value.text == scalar then
                    return i
                end
            elseif item.value.type == Type.BOOL then
                ---@cast item TomlItemBool
                if item.value.val == scalar then
                    return i
                end
            end
        end
    end
end

---@class TomlValue
---Range of the literal value. String quotes are included.
---@field literal_range vim.Range
---The type of the value
---@field type TomlType


---NOTE: This is missing integer, number, and date-time because we don't fully
---parse those yet.
---@alias TomlScalar
---| string
---| boolean

---@class TomlString: TomlValue
---@field text_range vim.Range
---@field text string
---@field quote Quotes

---@class Quotes
---@field s string
---@field e string?

---@class TomlBool: TomlValue
---@field val boolean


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

    -- TODO: Add support for date-times.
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
            val = true,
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
            val = false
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
        return Key.new({
            literal_range = key_range,
            text_range = key_range,
            text = key,
        })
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
        return Key.new({
            literal_range = string.literal_range,
            text_range = string.text_range,
            text = string.text,
            quote = string.quote,
        })
    end
end

---Parse one or more dot-separated keys.
---
---@param parser Parser
---@param string_stop_set string
---@return TomlKey[]?
function M.parse_dotted_key(parser, string_stop_set)
    string_stop_set = (string_stop_set or "") .. "%."

    local first = M.parse_key(parser, string_stop_set)
    if not first then
        return
    end

    local keys = { first }

    while not parser:at_end() do
        parser:skip_whitespace(false)

        local dot_start = parser:pos()
        if not parser:eat(".") then
            break
        end
        local dot_end = parser:pos()

        keys[#keys].dot = vim.range(dot_start, dot_end)

        parser:skip_whitespace(false)

        local key = M.parse_key(parser, string_stop_set)
        if not key then
            ---@type vim.Range
            local error_range = vim.range(dot_end, parser:pos())
            parser:error(error_range, "expected key")
            break
        end

        table.insert(keys, key)
    end

    return keys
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
    while not parser:at_end() do
        parser:skip_whitespace(true)

        if parser:at("]") then
            break
        end

        local value_start = parser:pos()
        -- Never advance past commas, when parsing crate features.
        local value = parse_value(parser, ",%]%}")
        local value_end = parser:pos()

        parser:skip_whitespace(true)

        local comma_start = parser:pos()
        local comma = parser:eat(",")
        local comma_end = parser:pos()

        if not value then
            ---@type vim.Range
            local error_range = vim.range(parser:pos(), parser:pos())
            parser:error(error_range, "expected value")
        end

        local item = Item.new({
            value_range = vim.range(value_start, value_end),
            value = value,
            comma = comma and vim.range(comma_start, comma_end) or nil,
        })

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
        -- FIXME: Because the item range doesn't include the comma, the range
        -- of the array will end before it.
        local range_end = last and last:range_end() or items_start
        parser:rewind(range_end)
        items_end = range_end

        ---@type vim.Range
        local error_range = vim.range(literal_start, parser:pos())
        parser:error(error_range, "unclosed array")
    end

    local range_end = parser:pos()

    return Array.new({
        literal_range = vim.range(literal_start, range_end),
        type = Type.ARRAY,
        items = items,
        items_range = vim.range(items_start, items_end),
        unclosed = unclosed,
    })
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
    while not parser:at_end() do
        parser:skip_whitespace(true)

        if parser:at("}") then
            break
        end

        local assign_start = parser:pos()
        local entry = M.parse_entry(parser, "%,%]%}")
        local assign_end = parser:pos()

        parser:skip_whitespace(true)

        if not entry then
            ---@type vim.Range
            local error_range = vim.range(assign_start, parser:pos())
            parser:error(error_range, "expected entry")

            -- Create entry, in case a comma was found
            entry = Entry.new({
                assign_range = vim.range(assign_start, assign_end),
            })
        end

        local comma_start = parser:pos()
        local comma = parser:eat(",")
        local comma_end = parser:pos()

        entry.comma = comma and vim.range(comma_start, comma_end) or nil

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
        -- FIXME: Because the entry range doesn't include the comma, the range
        -- of the inline-table will end before it.
        local range_end = last and last:range_end() or entries_start
        parser:rewind(range_end)
        entries_end = range_end

        ---@type vim.Range
        local error_range = vim.range(literal_start, parser:pos())
        parser:error(error_range, "unclosed inline-table")
    end

    local range_end = parser:pos()

    return InlineTable.new({
        literal_range = vim.range(literal_start, range_end),
        type = Type.INLINE_TABLE,
        entries = entries,
        entries_range = vim.range(entries_start, entries_end),
        unclosed = unclosed,
    })
end

---Parses a key-value pair.
---
---This doesn't advance the parser to the next line, unless the value itself
---spans multiple lines. Even then, the parser is left immediately after it.
---
---It won't parse the following optional comma.
---
---@param parser Parser
---@param string_stop_set string?
---@return TomlEntry?
function M.parse_entry(parser, string_stop_set)
    local range_start = parser:pos()

    -- TODO: add support for dotted keys here.
    local key = M.parse_key(parser, (string_stop_set or "") .. "%.=")
    if not key then
        -- Allow missing keys, if there is an equals sign.
        if not parser:at("=") then
            return
        end

        parser:error(vim.range(range_start, range_start), "missing key before `=`")
    end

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

    return Entry.new({
        assign_range = vim.range(range_start, range_end),
        key = key,
        eq = vim.range(eq_start, eq_end),
        value = value,
    })
end

---@param parser Parser
---@param message string
local function expect_next_line(parser, message)
    parser:skip_whitespace(false)

    local remainder = parser:remainder()
    if remainder ~= "" then
        local unexpected_start = parser:pos()
        parser:advance(remainder:len())

        ---@type vim.Range
        local error_range = vim.range(unexpected_start, parser:pos())
        parser:error(error_range, message)
    end

    parser:next_line()
end

---@param parser Parser
---@return TomlHeader?
function M.parse_header(parser)
    local range_start = parser:pos()
    if not parser:eat("[") then
        return
    end

    parser:skip_whitespace(false)

    -- Return if this is an array of tables.
    local is_array = parser:eat("[")

    parser:skip_whitespace(false)

    local keys_start = parser:pos()
    local keys = M.parse_dotted_key(parser, "%]")
    local keys_end = parser:pos()
    if not keys then
        ---@type vim.Range
        local error_range = vim.range(range_start, parser:pos())
        local what = is_array and "array" or "table"
        parser:error(error_range, "invalid " .. what .. " header, missing key")
    end

    parser:skip_whitespace(false)

    ---@type integer?
    local unclosed = nil
    ---@param prev_end vim.Pos?
    local function expect_close_bracket(prev_end)
        local bracket_start = parser:pos()
        if not parser:eat("]") then
            prev_end = prev_end or keys and keys[#keys]:range_end() or range_start
            ---@type vim.Range
            local error_range = vim.range(prev_end, parser:pos())
            local what = is_array and "array" or "table"
            parser:error(error_range, "unclosed " .. what .. " header, missing `]`")

            unclosed = (unclosed or 0) + 1
        elseif prev_end and prev_end ~= bracket_start then
            ---@type vim.Range
            local error_range = vim.range(prev_end, bracket_start)
            parser:error(error_range, "unclosed array header, no space is allowed between the two `]]`")
        end
    end

    expect_close_bracket()

    local prev_end = parser:pos()

    parser:skip_whitespace(false)

    if is_array then
        expect_close_bracket(prev_end)
    end

    local range_end = parser:pos()

    expect_next_line(parser, "unexpected text after table header")

    ---@type TomlHeader
    return {
        range = vim.range(range_start, range_end),
        keys_range = vim.range(keys_start, keys_end),
        keys = keys or {},
        is_array = is_array,
        unclosed = unclosed,
    }
end

---Parse an entry per line until EOF or a table header is found.
---
---@param parser Parser
---@return TomlEntry[]
local function parse_toplevel_entries(parser)
    ---@type TomlEntry[]
    local entries = {}

    while not parser:at_end() do
        parser:skip_whitespace(false)

        if parser:at("[") then
            break
        end

        local entry = M.parse_entry(parser)
        if entry then
            table.insert(entries, entry)
        end

        local message = entry and "unexpected text after assignment" or "unexpected text"
        expect_next_line(parser, message)
    end

    return entries
end

---@param parser Parser
---@param header TomlHeader
---@return TomlTable?
function M.parse_table(parser, header)
    local entries = parse_toplevel_entries(parser)

    local last = entries[#entries]
    local last_line = last and last:range_end().row or header.range.end_row
    local lines = LineRange.new(header.range.buf, header.range.start_row, last_line + 1)

    return Table.new({
        lines = lines,
        header = header,
        entries = entries,
    })
end

---@param parser Parser
---@return TomlFile
function M.parse_file(parser)
    ---@type TomlFile
    local file = {
        entries = {},
        tables = {},
    }

    file.entries = parse_toplevel_entries(parser)

    while not parser:at_end() do
        local header = M.parse_header(parser)
        if header then
            local tbl = M.parse_table(parser, header)
            if tbl then
                table.insert(file.tables, tbl)
            end
        else
            expect_next_line(parser, "unexpected text")
        end
    end

    return file
end

---@param diags ParserDiags
---@param type TomlType
---@param value TomlValue?
---@return boolean
function M.expect(diags, type, value)
    if value then
        if value.type == type then
            return true
        else
            local expected = TYPE_NAMES[type]
            local actual = TYPE_NAMES[value.type]
            diags:error(value.literal_range, string.format("expected `%s` found `%s`", expected, actual))
        end
    end
    return false
end

---@param diags ParserDiags
---@param entry TomlEntry
---@return TomlEntryArray?
function M.expect_entry_array(diags, entry)
    if entry.value and M.expect(diags, Type.ARRAY, entry.value) then
        ---@cast entry TomlEntryArray
        return entry
    end
end

---@param diags ParserDiags
---@param entry TomlEntry
---@return TomlEntryString?
function M.expect_entry_string(diags, entry)
    if entry.value and M.expect(diags, Type.STRING, entry.value) then
        ---@cast entry TomlEntryString
        return entry
    end
end

---@param diags ParserDiags
---@param entry TomlEntry
---@return TomlEntryBool?
function M.expect_entry_bool(diags, entry)
    if entry.value and M.expect(diags, Type.BOOL, entry.value) then
        ---@cast entry TomlEntryBool
        return entry
    end
end

return M
