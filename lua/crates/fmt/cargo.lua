local semver = require("crates.fmt.semver")
local toml = require("crates.fmt.toml")
local types = require("crates.util.types")
local LineRange = types.LineRange

local M = {}

---@class CargoManifest
---All parsed dependency section.
---@field sections CargoSection[]
---All parsed crates.
---@field crates CargoCrate[]
---List of identifiers at the start of a line. Used to do crate searches.
---@field working_crates WorkingCrate[]
local Manifest = {}

---@param obj CargoManifest
---@return CargoManifest
function Manifest.new(obj)
    return setmetatable(obj, { __index = Manifest })
end

---@class CargoSection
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
---@field kind CargoSectionKind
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

---@enum CargoSectionKind
local SectionKind = {
    DEFAULT = 1,
    DEV = 2,
    BUILD = 3,
}
M.SectionKind = SectionKind

---@param obj CargoSection
---@return CargoSection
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

---@class CargoCrate
--- The explicit name is either the name of the package, or a rename
--- if the following syntax is used:
--- explicit_name = { package = "package" }
---@field explicit_name TomlKey
---@field range vim.Range
---@field syntax CargoCrateSyntax
---@field section CargoSection
---@field dep_kind CargoDepKind
---
---List of all key-value pair entries.
---Only filled for table and inlien-table syntax.
---@field entries TomlEntry[]
---
---@field feat CargoCrateFeat?
---@field vers CargoCrateVers?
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

---@enum CargoCrateSyntax
local CrateSyntax = {
    PLAIN = 1,
    INLINE_TABLE = 2,
    TABLE = 3,
}
M.CrateSyntax = CrateSyntax

---@enum CargoDepKind
local DepKind = {
    REGISTRY = 1,
    PATH = 2,
    GIT = 3,
    WORKSPACE = 4,
}
M.DepKind = DepKind

---@param obj CargoCrate
---@return CargoCrate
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
---@return fun(): integer?, CargoFeature?
function Crate:feat_iter()
    local items = self:feats()
    local index = 1
    return function()
        while index <= #items do
            local i = index
            index = index + 1

            local item = items[i]
            if item.value and item.value.type == toml.Type.STRING then
                ---@cast item CargoFeature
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

---@class CargoCrateFeat: TomlEntryStringArray
---Lookup table from feature name to index in the array.
---@field by_name table<string, integer>

---@class CargoFeature: TomlItemString

---@class CargoCrateVers: TomlEntryString
---The version requirements.
---@field reqs Requirement[]

---Insert an entry into the crate struct
---
---@param parser Parser
---@param crate CargoCrate
---@param entry TomlEntry
local function insert_crate_entry(parser, crate, entry)
    if entry.key == nil then
        return
    end
    local key = entry.key.text

    table.insert(crate.entries, entry)

    -- string array
    if key == "features" then
        local feat = toml.expect_entry_array(parser, entry)
        if feat then
            ---@type table<string, integer>
            local by_name = {}
            for i, f in ipairs(feat.value.items) do
                if toml.expect(parser, toml.Type.STRING, f.value) then
                    ---@cast f CargoFeature
                    by_name[f.value.text] = i
                end
            end

            ---@cast feat CargoCrateFeat
            feat.by_name = by_name
        end
        crate.feat = feat

        -- string
    elseif key == "version" then
        local vers = toml.expect_entry_string(parser, entry)
        if vers then
            ---@cast vers CargoCrateVers
            vers.reqs = semver.parse_requirements(vers.value.text)
        end
        crate.vers = vers
    elseif key == "registry" then
        crate.registry = toml.expect_entry_string(parser, entry)
    elseif key == "path" then
        crate.path = toml.expect_entry_string(parser, entry)
    elseif key == "git" then
        crate.git = toml.expect_entry_string(parser, entry)
    elseif key == "branch" then
        crate.branch = toml.expect_entry_string(parser, entry)
    elseif key == "tag" then
        crate.tag = toml.expect_entry_string(parser, entry)
    elseif key == "rev" then
        crate.rev = toml.expect_entry_string(parser, entry)
    elseif key == "package" then
        crate.pkg = toml.expect_entry_string(parser, entry)

        -- boolean
    elseif key == "workspace" then
        local workspace = toml.expect_entry_bool(parser, entry)
        if workspace and workspace.value.value ~= true then
            parser:error(workspace.value.literal_range, "`workspace` cannot be `false`")
        end
        crate.workspace = workspace
    elseif key == "optional" then
        local opt = toml.expect_entry_bool(parser, entry)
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

        local def = toml.expect_entry_bool(parser, entry)
        if def and def.value.value ~= false then
            parser:warn(def.value.literal_range, "`default-features` with value `true` has no effect")
        end
        crate.def = def
    end
end

---@param manifest CargoManifest
---@param crate CargoCrate
local function finish_crate(manifest, crate)
    if crate.workspace then
        crate.dep_kind = DepKind.WORKSPACE
    elseif crate.path then
        crate.dep_kind = DepKind.PATH
    elseif crate.git then
        crate.dep_kind = DepKind.GIT
    end

    table.insert(manifest.crates, crate)
end

---@param parser Parser
---@param manifest CargoManifest
---@param section CargoSection
local function parse_crate(parser, manifest, section)
    local decor_start = parser:pos()
    decor_start.col = 0

    local entry = toml.parse_entry(parser, decor_start)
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
        table.insert(manifest.working_crates, working)
        return
    end

    ---@type CargoCrate
    local crate = Crate.new({
        explicit_name = entry.key,
        range = entry.range,
        syntax = CrateSyntax.PLAIN,
        section = section,
        dep_kind = DepKind.REGISTRY,
        entries = {},
    })

    if value.type == toml.Type.STRING then
        ---@cast value TomlString
        crate.syntax = CrateSyntax.PLAIN

        ---@type CargoCrateVers
        local vers = {
            range = value.literal_range,
            decor = value.literal_range,
            value = value,
            reqs = semver.parse_requirements(value.text),
            comma = false
        }
        insert_crate_entry(parser, crate, vers)
    elseif value.type == toml.Type.INLINE_TABLE then
        ---@cast value TomlInlineTable
        crate.syntax = CrateSyntax.INLINE_TABLE

        for _, entry in ipairs(value.entries) do
            insert_crate_entry(parser, crate, entry)
        end
    else
        local actual = toml.TYPE_NAMES[value.type]
        parser:error(
            value.literal_range,
            string.format("expected crate specification, found `%s`", actual)
        )

        return
    end

    finish_crate(manifest, crate)
end

---Parses assignments of a dependency that is specified as a full TOML table.
---@param parser Parser
---@param manifest CargoManifest
---@param section CargoSection
local function parse_crate_section(parser, manifest, section)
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

        local entry = toml.parse_entry(parser, decor_start)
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

    finish_crate(manifest, crate)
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

    local key = toml.parse_key(parser, "%.%]")
    if not key then
        ---@type vim.Range
        local error_range = vim.range(before_dot, parser:pos())
        parser:error(error_range, message)
        return
    end

    return key
end

---@param parser Parser
---@param manifest CargoManifest
---@return CargoSection?
local function parse_section(parser, manifest)
    local header_start = parser:pos()
    assert(parser:eat("["))

    parser.current_dep_section = nil

    parser:skip_whitespace(false)

    -- Return if this is an array of tables.
    if parser:at("[") then
        return
    end

    local key = toml.parse_key(parser, "%.%]")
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
    ---@type CargoSectionKind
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
    table.insert(manifest.sections, section)

    if section.name then
        parser:next_line()
        parse_crate_section(parser, manifest, section)
    else
        parser:next_line()
    end

    return section
end

---@param parser Parser
---@return CargoManifest
---@return TomlDiag[]
local function parse_root(parser)
    local manifest = Manifest.new({
        sections = {},
        crates = {},
        working_crates = {},
    })

    while not parser:at_end() do
        parser:skip_whitespace(false)

        if parser:at("[") then
            local section = parse_section(parser, manifest)
            if not section then
                parser:next_line()
            end
        else
            local section = parser.current_dep_section
            if section then
                parse_crate(parser, manifest, section)
            end
            parser:next_line()
        end
    end

    return manifest, parser.diags
end

---@param buf integer
---@return CargoManifest
---@return TomlDiag[]
function M.parse_manifest(buf)
    local parser = toml.Parser.from_buf(buf)
    return parse_root(parser)
end

---@param crate CargoCrate
---The line range delta that happened during the edit
---@param line_delta integer
---@return CargoCrate?
function M.reparse_crate(crate, line_delta)
    local parser = toml.Parser.for_crate(crate, line_delta)
    local manifest = parse_root(parser)
    return manifest.crates[1]
end

return M
