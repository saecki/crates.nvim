local semver = require("crates.fmt.semver")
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

local TYPE_NAMES = {
    [Type.BOOL] = "bool",
    [Type.INT] = "int",
    [Type.FLOAT] = "float",
    [Type.STRING] = "string",
    [Type.ARRAY] = "array",
    [Type.INLINE_TABLE] = "inline-table",
}

---@class TomlManifest
---All parsed dependency section.
---@field sections TomlSection[]
---All parsed crates.
---@field crates TomlCrate[]
---List of identifiers at the start of a line. Used to do crate searches.
---@field working_crates WorkingCrate[]
local Manifest = {}

---@param obj TomlManifest
---@return TomlManifest
function Manifest.new(obj)
    return setmetatable(obj, { __index = Manifest })
end

---@class TomlSection
---Range of the header text, including the brackets `[]`.
---@field header_range vim.Range
---The end-inclusive last non-whitespace line of the section.
---@field last_line integer
---The end-inclusive last decor line of the section.
---@field last_decor_line integer
---
---Whether this is a workspace dependency.
---@field workspace boolean?
---The optional target string.
---@field target TomlKey?
---Whether these are `build-`, `dev-`, or regular dependencies.
---@field kind TomlSectionKind
---
---Whether this section is invalid, because both `workspace` and a more specific
---`target` or `kind` are specified.
---@field invalid boolean
---
---Name of the dependency, if the section defines one, e.g.
---`[target.`cfg(unix).dependencies.daemonize]`
---@field name TomlKey?
local Section = {}
M.Section = Section

---@enum TomlSectionKind
local SectionKind = {
    DEFAULT = 1,
    DEV = 2,
    BUILD = 3,
}
M.SectionKind = SectionKind

---@param obj TomlSection
---@return TomlSection
function Section.new(obj)
    return setmetatable(obj, { __index = Section })
end

---@return LineRange
function Section:lines()
    local r = self.header_range
    return LineRange.new(r.buf, r.start_row, self.last_line + 1)
end

---@return LineRange
function Section:decor_lines()
    local r = self.header_range
    return LineRange.new(r.buf, r.start_row, self.last_line + 1)
end

---@param override_name string?
---@return string
function Section:display(override_name)
    ---@type string[]
    local text = {}

    if self.target then
        table.insert(text, "target")
        table.insert(text, self.target.quote.s .. self.target.text .. self.target.quote.s)
    end

    if self.workspace then
        table.insert(text, "workspace")
    end

    if self.kind == SectionKind.DEFAULT then
        table.insert(text, "dependencies")
    elseif self.kind == SectionKind.DEV then
        table.insert(text, "dev-dependencies")
    elseif self.kind == SectionKind.BUILD then
        table.insert(text, "build-dependencies")
    end

    table.insert(text, override_name or (self.name and self.name.text))

    return "[" .. table.concat(text, ".") .. "]"
end

---An incomplete crate declaration, useful for crate name completion.
---@class WorkingCrate
---@field name TomlKey
---@field eq vim.Range?

---@class TomlCrate
--- The explicit name is either the name of the package, or a rename
--- if the following syntax is used:
--- explicit_name = { package = "package" }
---@field explicit_name TomlKey
---@field range vim.Range
---@field syntax TomlCrateSyntax
---@field section TomlSection
---@field dep_kind TomlDepKind
---
---List of all key-value pair entries.
---Only filled for table and inlien-table syntax.
---@field entries TomlEntry[]
---
---@field feat TomlCrateFeat?
---@field vers TomlCrateVers?
---@field registry TomlEntryString?
---@field path TomlEntryString?
---@field git TomlEntryString?
---@field branch TomlEntryString?
---@field tag TomlEntryString?
---@field rev TomlEntryString?
---@field pkg TomlEntryString?
---@field workspace TomlEntryBool?
---@field opt TomlEntryBool?
---@field def TomlEntryBool?
local Crate = {}

---@enum TomlCrateSyntax
local CrateSyntax = {
    PLAIN = 1,
    INLINE_TABLE = 2,
    TABLE = 3,
}
M.CrateSyntax = CrateSyntax

---@enum TomlDepKind
local DepKind = {
    REGISTRY = 1,
    PATH = 2,
    GIT = 3,
    WORKSPACE = 4,
}
M.DepKind = DepKind

---@param obj TomlCrate
---@return TomlCrate
function Crate.new(obj)
    return setmetatable(obj, { __index = Crate })
end

---@return LineRange
function Crate:lines()
    local r = self.range
    return LineRange.new(r.buf, r.start_row, r.end_row + 1)
end

---@return Requirement[]
function Crate:vers_reqs()
    return self.vers and self.vers.reqs or {}
end

---@return TomlItem[]
function Crate:feats()
    return self.feat and self.feat.value.items or {}
end

---Get the index of a feature item by name.
---@param name string
---@return integer?
function Crate:feat_index(name)
    return self.feat and self.feat.by_name[name]
end

---An iterator that skips items with missing and non-string values.
---The index is the item index in the `Crate:feats()` array, which includes the
---items that are not returned by this iterator.
---
---@return fun(): integer?, TomlFeature?
function Crate:feat_iter()
    local items = self:feats()
    local index = 1
    return function()
        while index <= #items do
            local i = index
            index = index + 1

            local item = items[i]
            if item.value and item.value.type == Type.STRING then
                ---@cast item TomlFeature
                return i, item
            end
        end
    end
end

---@return boolean
function Crate:is_def_enabled()
    return not self.def or self.def.value.value
end

---@return boolean
function Crate:is_workspace()
    return not self.workspace or self.workspace.value.value
end

---@return TomlKey|TomlString
function Crate:package()
    return (self.pkg and self.pkg.value)
        or self.explicit_name
end

---@return string
function Crate:cache_key()
    return string.format(
        "%s:%s:%s:%s",
        self.section.target or "",
        self.section.workspace and "workspace" or "",
        self.section.kind,
        self.explicit_name
    )
end

---@class TomlCrateFeat: TomlEntryStringArray
---Lookup table from feature name to index in the array.
---@field by_name table<string, integer>

---@class TomlFeature: TomlItemString

---@class TomlCrateVers: TomlEntryString
---The version requirements.
---@field reqs Requirement[]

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
---@field current_dep_section TomlSection?
---Parsed manifest output.
---@field manifest TomlManifest
local Parser = {}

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
        manifest = Manifest.new({
            sections = {},
            crates = {},
            working_crates = {},
        })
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
---@param crate TomlCrate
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

---@param parser Parser
---@param type TomlType
---@param value TomlValue?
---@return boolean
local function expect(parser, type, value)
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
local function parse_key(parser, string_stop_set)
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

    local key = parse_key(parser, (string_stop_set or "") .. "%.=")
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
---@param entry TomlEntry
---@return TomlEntryStringArray?
local function expect_entry_array(parser, entry)
    if entry.value and expect(parser, Type.ARRAY, entry.value) then
        ---@cast entry TomlEntryStringArray
        return entry
    end
end

---@param parser Parser
---@param entry TomlEntry
---@return TomlEntryString?
local function expect_entry_string(parser, entry)
    if entry.value and expect(parser, Type.STRING, entry.value) then
        ---@cast entry TomlEntryString
        return entry
    end
end

---@param parser Parser
---@param entry TomlEntry
---@return TomlEntryBool?
local function expect_entry_bool(parser, entry)
    if entry.value and expect(parser, Type.BOOL, entry.value) then
        ---@cast entry TomlEntryBool
        return entry
    end
end

---Insert an entry into the crate struct
---
---@param parser Parser
---@param crate TomlCrate
---@param entry TomlEntry
local function insert_crate_entry(parser, crate, entry)
    if entry.key == nil then
        return
    end
    local key = entry.key.text

    table.insert(crate.entries, entry)

    -- string array
    if key == "features" then
        local feat = expect_entry_array(parser, entry)
        if feat then
            ---@type table<string, integer>
            local by_name = {}
            for i, f in ipairs(feat.value.items) do
                if expect(parser, Type.STRING, f.value) then
                    ---@cast f TomlFeature
                    by_name[f.value.text] = i
                end
            end

            ---@cast feat TomlCrateFeat
            feat.by_name = by_name
        end
        crate.feat = feat

        -- string
    elseif key == "version" then
        local vers = expect_entry_string(parser, entry)
        if vers then
            ---@cast vers TomlCrateVers
            vers.reqs = semver.parse_requirements(vers.value.text)
        end
        crate.vers = vers
    elseif key == "registry" then
        crate.registry = expect_entry_string(parser, entry)
    elseif key == "path" then
        crate.path = expect_entry_string(parser, entry)
    elseif key == "git" then
        crate.git = expect_entry_string(parser, entry)
    elseif key == "branch" then
        crate.branch = expect_entry_string(parser, entry)
    elseif key == "tag" then
        crate.tag = expect_entry_string(parser, entry)
    elseif key == "rev" then
        crate.rev = expect_entry_string(parser, entry)
    elseif key == "package" then
        crate.pkg = expect_entry_string(parser, entry)

        -- boolean
    elseif key == "workspace" then
        local workspace = expect_entry_bool(parser, entry)
        if workspace and workspace.value.value ~= true then
            parser:error(workspace.value.literal_range, "`workspace` cannot be `false`")
        end
        crate.workspace = workspace
    elseif key == "optional" then
        local opt = expect_entry_bool(parser, entry)
        if opt and opt.value.value ~= true then
            parser:warn(opt.value.literal_range, "`optional` with value `false` has no effect")
        end
        crate.opt = opt
    elseif key == "default_features" or key == "default-features" then
        if key == "default_features" then
            -- TODO: check package version.
            parser:warn(
                entry.key.literal_range,
                "`default_features` is deprecated, use `default-features` with a `-` instead"
            )
        end

        local def = expect_entry_bool(parser, entry)
        if def and def.value.value ~= false then
            parser:warn(def.value.literal_range, "`default-features` with value `true` has no effect")
        end
        crate.def = def
    end
end

---@param parser Parser
---@param crate TomlCrate
local function finish_crate(parser, crate)
    if crate.workspace then
        crate.dep_kind = DepKind.WORKSPACE
    elseif crate.path then
        crate.dep_kind = DepKind.PATH
    elseif crate.git then
        crate.dep_kind = DepKind.GIT
    end

    table.insert(parser.manifest.crates, crate)
end

---@param parser Parser
---@param section TomlSection
local function parse_crate(parser, section)
    local decor_start = parser:pos()
    decor_start.col = 0

    local entry = M.parse_entry(parser, decor_start)
    if not entry or not entry.key then
        return
    end

    local value = entry.value
    if not value then
        -- Store workign crate, to provide completion.
        ---@type WorkingCrate
        local working = {
            name = entry.key,
            eq = entry.eq,
        }
        table.insert(parser.manifest.working_crates, working)
        return
    end

    ---@type TomlCrate
    local crate = Crate.new({
        explicit_name = entry.key,
        range = entry.range,
        syntax = CrateSyntax.PLAIN,
        section = section,
        dep_kind = DepKind.REGISTRY,
        entries = {},
    })

    if value.type == Type.STRING then
        ---@cast value TomlString
        crate.syntax = CrateSyntax.PLAIN

        ---@type TomlCrateVers
        local vers = {
            range = value.literal_range,
            decor = value.literal_range,
            value = value,
            reqs = semver.parse_requirements(value.text),
            comma = false
        }
        insert_crate_entry(parser, crate, vers)
    elseif value.type == Type.INLINE_TABLE then
        ---@cast value TomlInlineTable
        crate.syntax = CrateSyntax.INLINE_TABLE

        for _, entry in ipairs(value.entries) do
            insert_crate_entry(parser, crate, entry)
        end
    else
        local actual = TYPE_NAMES[value.type]
        parser:error(
            value.literal_range,
            string.format("expected crate specification, found `%s`", actual)
        )

        return
    end

    finish_crate(parser, crate)
end

---Parses assignments of a dependency that is specified as a full TOML table.
---@param parser Parser
---@param section TomlSection
local function parse_crate_section(parser, section)
    local crate = Crate.new({
        explicit_name = assert(section.name),
        range = section.header_range,
        syntax = CrateSyntax.TABLE,
        section = section,
        dep_kind = DepKind.REGISTRY,
        entries = {},
    })

    while not parser:at_end() do
        local decor_start = parser:pos()
        parser:skip_whitespace(false)

        if parser:at("[") then
            break
        end

        local entry = M.parse_entry(parser, decor_start)
        if entry then
            insert_crate_entry(parser, crate, entry)
        end
        parser:next_line()
    end

    local last = crate.entries[#crate.entries]
    if last then
        crate.range.end_row = last.range.end_row
        crate.range.end_col = last.range.end_col
    end

    finish_crate(parser, crate)
end

---Parse the next dot separated key.
---If there is no dot, simply return nil.
---If there is a dot, expect a key, otherwise generate a missing key error.
---@param parser Parser
---@param message string?
---@return TomlKey?
local function next_key(parser, message)
    message = message or "invalid table header, missing key"

    parser:skip_whitespace(false)

    local before_dot = parser:pos()
    if not parser:eat(".") then
        return nil
    end

    parser:skip_whitespace(false)

    local key = parse_key(parser, "%.%]")
    if not key then
        ---@type vim.Range
        local error_range = vim.range(before_dot, parser:pos())
        parser:error(error_range, message)
        return
    end

    return key
end

---@param parser Parser
---@return TomlSection?
local function parse_section(parser)
    local header_start = parser:pos()
    assert(parser:eat("["))

    parser.current_dep_section = nil

    parser:skip_whitespace(false)

    -- Return if this is an array of tables.
    if parser:at("[") then
        return
    end

    local key = parse_key(parser, "%.%]")
    if not key then
        ---@type vim.Range
        local error_range = vim.range(header_start, parser:pos())
        parser:error(error_range, "invalid table header, missing key")
        return
    end

    ---@type boolean
    local workspace = false
    if key.text == "workspace" then
        workspace = true

        key = next_key(parser)
        if not key then return end
    end

    ---@type TomlKey?
    local target
    if key.text == "target" then
        parser:skip_whitespace(false)

        target = next_key(parser, "expected target config")
        if not target then return end

        key = next_key(parser)
        if not key then return end
    end

    local deps = key
    ---@type TomlSectionKind
    local kind
    if deps.text == "dev-dependencies" then
        kind = SectionKind.DEV
    elseif deps.text == "build-dependencies" then
        kind = SectionKind.BUILD
    elseif deps.text == "dependencies" then
        kind = SectionKind.DEFAULT
    else
        return
    end

    local name = next_key(parser, "expected crate name")

    while true do
        local unexpected = next_key(parser)
        if unexpected then
            parser:error(unexpected.literal_range, "unexpected key")
        else
            break
        end
    end

    if not parser:eat("]") then
        ---@type vim.Range
        local error_range = vim.range(header_start, parser:pos())
        parser:error(error_range, "unclosed table header")
    end

    local header_end = parser:pos()

    local invalid = false
    if workspace then
        if target then
            parser:error(target.literal_range, "workspace cannot specify target specific dependencies")
            invalid = true
        elseif kind ~= SectionKind.DEFAULT then
            parser:error(
                deps.literal_range,
                string.format("workspace cannot specify `%s`", deps.text)
            )
            invalid = true
        end
    end


    local section = Section.new({
        header_range = vim.range(header_start, header_end),
        last_line = header_end.row,
        last_decor_line = header_end.row,

        target = target,
        workspace = workspace,
        kind = kind,

        invalid = invalid,

        name = name,
    })

    parser.current_dep_section = section
    table.insert(parser.manifest.sections, section)

    if section.name then
        parser:next_line()
        parse_crate_section(parser, section)
    else
        parser:next_line()
    end

    return section
end

---@param parser Parser
---@return TomlManifest
---@return TomlDiag[]
local function parse_root(parser)
    while not parser:at_end() do
        parser:skip_whitespace(false)

        if parser:at("[") then
            local section = parse_section(parser)
            if not section then
                parser:next_line()
            end
        else
            local section = parser.current_dep_section
            if section then
                parse_crate(parser, section)
            end
            parser:next_line()
        end
    end

    return parser.manifest, parser.diags
end

---@param buf integer
---@return TomlManifest
---@return TomlDiag[]
function M.parse_manifest(buf)
    local parser = Parser.from_buf(buf)
    return parse_root(parser)
end

---@param crate TomlCrate
---The line range delta that happened during the edit
---@param line_delta integer
---@return TomlCrate?
function M.reparse_crate(crate, line_delta)
    local parser = Parser.for_crate(crate, line_delta)
    local manifest = parse_root(parser)
    return manifest.crates[1]
end

return M
