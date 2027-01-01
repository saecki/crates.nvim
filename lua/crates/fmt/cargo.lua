local state = require("crates.core.state")
local common = require("crates.fmt.common")
local Parser = common.Parser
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

---@return CargoManifest
function Manifest.new()
    ---@type CargoManifest
    local obj = {
        sections = {},
        crates = {},
        working_crates = {},
    }
    return setmetatable(obj, { __index = Manifest })
end

---@class CargoSection
---@field tbl TomlTable
---
---Whether this is a workspace dependency.
---@field workspace boolean?
---The optional target string.
---@field target TomlKey?
---Whether these are `build-`, `dev-`, or regular dependencies.
---@field kind CargoSectionKind
---All crates in this section.
---@field crates CargoCrate[]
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
---The cached `CargoCrate:info_key()`
---@field private _cached_info_key string?
---
--- The explicit name is either the name of the package, or a rename
--- if the following syntax is used:
--- explicit_name = { package = "package" }
---@field explicit_name TomlKey
---@field range vim.Range
---
---@field section CargoSection
---@field dep_kind CargoDepKind
---
---The syntax in which the crate was defined.
---@field syntax CargoCrateSyntax
---The underlying TOML representation.
---@field repr TomlTable|TomlInlineTable|TomlString
---List of all crate entries.
---@field entries TomlEntry[]
---
---@field feat TomlEntryArray?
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
    return LineRange.from_range(self.range)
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
    return self.feat and self.feat.value:scalar_index(name)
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

---Whether the feature list is sorted.
---
---@return boolean
function Crate:feat_is_sorted()
    local sorted = true
    local prev = nil
    for _, feat in self:feat_iter() do
        if prev and prev.value.text > feat.value.text then
            sorted = false
            break
        end
        prev = feat
    end

    return sorted
end

---@return boolean
function Crate:is_def_enabled()
    return not self.def or self.def.value.val
end

---@return boolean
function Crate:is_workspace()
    return not self.workspace or self.workspace.value.val
end

---@return TomlKey|TomlString
function Crate:package()
    return (self.pkg and self.pkg.value)
        or self.explicit_name
end

---@return string
function Crate:info_key()
    if not self._cached_info_key then
        self._cached_info_key = string.format(
            "%s:%s:%s:%s",
            self.section.target or "",
            self.section.workspace and "workspace" or "",
            self.section.kind,
            state.normalize_crate_name(self.explicit_name.text)
        )
    end
    return self._cached_info_key
end

---@class CargoFeature: TomlItemString

---@class CargoCrateVers: TomlEntryString
---The version requirements.
---@field reqs Requirement[]

---Insert an entry into the crate struct
---
---@param diags ParserDiags
---@param crate CargoCrate
---@param entry TomlEntry
local function set_crate_entry(diags, crate, entry)
    if #entry.keys ~= 1 then
        return
    end
    local key = entry.keys[1].text

    -- string array
    if key == "features" then
        local feat = toml.expect_entry_array(diags, entry)
        if feat then
            for _, f in ipairs(feat.value.items) do
                toml.expect(diags, toml.Type.STRING, f.value)
            end
        end
        crate.feat = feat

        -- string
    elseif key == "version" then
        local vers = toml.expect_entry_string(diags, entry)
        if vers then
            ---@cast vers CargoCrateVers
            vers.reqs = semver.parse_requirements(vers.value.text)
        end
        crate.vers = vers
    elseif key == "registry" then
        crate.registry = toml.expect_entry_string(diags, entry)
    elseif key == "path" then
        crate.path = toml.expect_entry_string(diags, entry)
    elseif key == "git" then
        crate.git = toml.expect_entry_string(diags, entry)
    elseif key == "branch" then
        crate.branch = toml.expect_entry_string(diags, entry)
    elseif key == "tag" then
        crate.tag = toml.expect_entry_string(diags, entry)
    elseif key == "rev" then
        crate.rev = toml.expect_entry_string(diags, entry)
    elseif key == "package" then
        crate.pkg = toml.expect_entry_string(diags, entry)

        -- boolean
    elseif key == "workspace" then
        local workspace = toml.expect_entry_bool(diags, entry)
        if workspace and workspace.value.val ~= true then
            diags:error(workspace.value.literal_range, "`workspace` cannot be `false`")
        end
        crate.workspace = workspace
    elseif key == "optional" then
        local opt = toml.expect_entry_bool(diags, entry)
        if opt and opt.value.val ~= true then
            diags:warn(opt.value.literal_range, "`optional` with value `false` has no effect")
        end
        crate.opt = opt
    elseif key == "default_features" or key == "default-features" then
        if key == "default_features" then
            -- TODO: check package version.
            diags:warn(
                entry.keys[1].literal_range,
                "`default_features` is deprecated, use `default-features` with a `-` instead"
            )

            -- Fixup the entry.
            entry.keys[1].text = "default-features"
        end

        local def = toml.expect_entry_bool(diags, entry)
        if def and def.value.val ~= false then
            diags:warn(def.value.literal_range, "`default-features` with value `true` has no effect")
        end
        crate.def = def
    end
end

---@param diags ParserDiags
---@param manifest CargoManifest
---@param crate CargoCrate
local function finish_crate(diags, manifest, crate)
    for _, entry in ipairs(crate.entries) do
        set_crate_entry(diags, crate, entry)
    end

    if crate.workspace then
        crate.dep_kind = DepKind.WORKSPACE
    elseif crate.path then
        crate.dep_kind = DepKind.PATH
    elseif crate.git then
        crate.dep_kind = DepKind.GIT
    end

    table.insert(crate.section.crates, crate)
    table.insert(manifest.crates, crate)
end

---@param diags ParserDiags
---@param manifest CargoManifest
---@param section CargoSection
---@param entry TomlEntry
local function check_crate(diags, manifest, section, entry)
    if #entry.keys ~= 1 then
        return
    end

    local value = entry.value
    if not value then
        -- Store workign crate, to provide completion.
        ---@type WorkingCrate
        local working = {
            name = entry.keys[1],
            eq = entry.eq,
        }
        table.insert(manifest.working_crates, working)
        return
    end

    ---@type CargoCrate
    local crate

    if value.type == toml.Type.STRING then
        ---@cast value TomlString

        -- HACK: Create a fake entry without a key. Maybe the `Crate` struct
        -- could be more explicit about this?
        local vers = toml.Entry.new({
            keys = {},
            assign_range = value.literal_range,
            value = value,
            reqs = semver.parse_requirements(value.text),
        })
        ---@cast vers CargoCrateVers

        crate = Crate.new({
            explicit_name = entry.keys[1],
            range = entry:range(),

            section = section,
            dep_kind = DepKind.REGISTRY,

            syntax = CrateSyntax.PLAIN,
            repr = value,
            entries = { vers },

            -- Insert manually, because `set_crate_entry` skips entries without keys.
            vers = vers,
        })
    elseif value.type == toml.Type.INLINE_TABLE then
        ---@cast value TomlInlineTable
        crate = Crate.new({
            explicit_name = entry.keys[1],
            range = entry:range(),

            section = section,
            dep_kind = DepKind.REGISTRY,

            syntax = CrateSyntax.INLINE_TABLE,
            repr = value,
            entries = value.entries,
        })
    else
        local actual = toml.TYPE_NAMES[value.type]
        diags:error(
            value.literal_range,
            string.format("expected crate specification, found `%s`", actual)
        )
        return
    end

    finish_crate(diags, manifest, crate)
end

---Parses assignments of a dependency that is specified as a full TOML table.
---@param diags ParserDiags
---@param manifest CargoManifest
---@param section CargoSection
---@param tbl TomlTable
local function check_crate_section(diags, manifest, section, tbl)
    local crate = Crate.new({
        explicit_name = assert(section.name),
        range = tbl.lines:to_range(),

        section = section,
        dep_kind = DepKind.REGISTRY,

        syntax = CrateSyntax.TABLE,
        repr = tbl,
        entries = tbl.entries,
    })

    finish_crate(diags, manifest, crate)
end

---@param diags ParserDiags
---@param manifest CargoManifest
---@param tbl TomlTable
---@return CargoSection?
local function check_section(diags, manifest, tbl)
    if tbl.header.is_array then
        return
    end

    local index = 1
    local keys = tbl.header.keys
    ---@return TomlKey?
    local function next_key()
        local key = keys[index]
        index = index + 1
        return key
    end

    local key = next_key()
    if not key then return end

    ---@type boolean
    local workspace = false
    if key.text == "workspace" then
        workspace = true

        key = next_key()
        if not key then return end
    end

    ---@type TomlKey?
    local target
    if key.text == "target" then
        target = next_key()
        if not target then return end

        key = next_key()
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

    local name = next_key()

    for unexpected in next_key do
        diags:error(unexpected.literal_range, "unexpected key")
    end

    local invalid = false
    if workspace then
        if target then
            diags:error(target.literal_range, "workspace cannot specify target specific dependencies")
            invalid = true
        elseif kind ~= SectionKind.DEFAULT then
            diags:error(
                deps.literal_range,
                string.format("workspace cannot specify `%s`", deps.text)
            )
            invalid = true
        end
    end

    local section = Section.new({
        tbl = tbl,

        target = target,
        workspace = workspace,
        kind = kind,
        crates = {},

        invalid = invalid,

        name = name,
    })

    table.insert(manifest.sections, section)

    if section.name then
        check_crate_section(diags, manifest, section, tbl)
    else
        for _, entry in ipairs(tbl.entries) do
            check_crate(diags, manifest, section, entry)
        end
    end

    return section
end

---@param buf integer
---@return CargoManifest
---@return ParserDiags
function M.parse_manifest(buf)
    local lines = common.toml_lines(buf)
    local parser = Parser.new(buf, lines)
    local file = toml.parse_file(parser)
    local diags = parser.diags

    local manifest = Manifest.new()
    for _, tbl in ipairs(file.tables) do
        check_section(diags, manifest, tbl)
    end

    return manifest, diags
end

---@param crate CargoCrate
---The line range delta that happened during the edit
---@param line_delta integer
---@return CargoCrate?
function M.reparse_crate(crate, line_delta)
    -- Create a parser to the start of the lines range.
    local range = crate:lines():offset(0, line_delta)
    local lines = common.toml_lines(range.buf, 0, range.end_row)
    local parser = Parser.new(range.buf, lines)
    parser:rewind(vim.pos(range.buf, range.start_row, 0))

    local manifest = Manifest.new()

    if crate.syntax == CrateSyntax.TABLE then
        local header = toml.parse_header(parser)
        if not header then return nil end

        local tbl = toml.parse_table(parser, header)
        if not tbl then return end

        check_section(parser.diags, manifest, tbl)
    elseif crate.syntax == CrateSyntax.INLINE_TABLE or crate.syntax == CrateSyntax.PLAIN then
        parser:skip_whitespace(false)

        local entry = toml.parse_entry(parser)
        if not entry then return end

        check_crate(parser.diags, manifest, crate.section, entry)
    else
        error("unreachable")
    end

    return manifest.crates[1]
end

return M
