local M = {}

---@class CrateInfo
---@field range vim.Range
---@field vers_line integer
---@field vers_match ApiVersion?
---@field vers_update ApiVersion?
---@field vers_upgrade ApiVersion?
---@field match_kind MatchKind

---NOTE: Used to index the user configuration, so keys have to be in sync
---@enum MatchKind
M.MatchKind = {
    VERSION = "version",
    YANKED = "yanked",
    PRERELEASE = "prerelease",
    NOMATCH = "nomatch"
}

---NOTE: Completion only shows a very minimal summary at the moment,
---`crates.io/api/v1/crates?q=<search>` gives a lot more information
---that may be displayed in the future.
---@class ApiCrateSummary
---@field name string
---@field description string
---@field newest_version string

---@class ApiCrate
---@field name string
---@field description string
---@field created DateTime
---@field updated DateTime
---@field downloads integer
---@field homepage string?
---@field repository string?
---@field documentation string?
---@field categories string[]
---@field keywords string[]
---@field versions ApiVersion[]

---@class ApiVersion
---@field num string
---@field parsed SemVer
---@field yanked boolean
---@field created DateTime
---@field features ApiFeatures
---@field deps ApiDependency[]

---@class ApiFeature
---@field name string
---@field members string[]
---@field dep boolean?

---@class ApiDependency
---@field name string
---@field package string
---@field opt boolean
---@field kind ApiDependencyKind
---@field vers ApiDependencyVers

---@enum ApiDependencyKind
M.ApiDependencyKind = {
    NORMAL = 1,
    BUILD = 2,
    DEV = 3,
}

---@class ApiDependencyVers
---@field reqs Requirement[]
---@field text string

---@class Requirement
---@field cond Cond
---@field cond_col ColRange -- Relative to the version requirement start
---@field vers SemVer
---@field vers_col ColRange

-- See: https://doc.rust-lang.org/cargo/reference/specifying-dependencies.html#version-requirement-syntax
---@enum Cond
M.Cond = {
    -- `=` equals
    EQ = 1,
    -- `<` less than
    LT = 2,
    -- `<=` less than or equals
    LE = 3,
    -- `>` greater than
    GT = 4,
    -- `>=` greater than or equals
    GE = 5,
    -- `^` caret
    CR = 6,
    -- `~` tilde
    TL = 7,
    -- `*` wildcard
    WL = 8,
    -- blank (no explicit condition), equivalent to caret
    BL = 9,
}

---@class CratesDiagnostic
---@field range vim.Range
---@field severity vim.diagnostic.Severity
---@field kind CratesDiagnosticKind
---@field data table<string,any>?
---@field message_args any[]?
local CratesDiagnostic = {}
M.CratesDiagnostic = CratesDiagnostic

---@param obj CratesDiagnostic
---@return CratesDiagnostic
function CratesDiagnostic.new(obj)
    return setmetatable(obj, { __index = CratesDiagnostic })
end

---@param template string
---@return string
function CratesDiagnostic:message(template)
    return string.format(template, unpack(self.message_args or {}))
end

---NOTE: Used to index the user configuration, so keys have to be in sync
---@enum CratesDiagnosticKind
M.CratesDiagnosticKind = {
    -- error
    TOML_ERROR = "toml_error",
    TOML_WARNING = "toml_warning",
    WORKSPACE_SECTION_NOT_DEFAULT = "workspace_section_not_default",
    WORKSPACE_SECTION_HAS_TARGET = "workspace_section_has_target",
    SECTION_DUP = "section_dup",
    CRATE_DUP = "crate_dup",
    CRATE_NOVERS = "crate_novers",
    CRATE_ERROR_FETCHING = "crate_error_fetching",
    CRATE_NAME_CASE = "crate_name_case",
    VERS_NOMATCH = "vers_nomatch",
    VERS_YANKED = "vers_yanked",
    VERS_PRE = "vers_pre",
    FEAT_UNKNOWN = "feat_unknown",
    FEAT_EXPLICIT_DEP = "feat_explicit_dep",
    -- warning
    VERS_UPGRADE = "vers_upgrade",
    FEAT_DUP = "feat_dup",
    -- hint
    SECTION_DUP_ORIG = "section_dup_orig",
    CRATE_DUP_ORIG = "crate_dup_orig",
    FEAT_DUP_ORIG = "feat_dup_orig",
}

---@class ApiFeatures
---@field list ApiFeature[]
---@field map table<string,ApiFeature>
local ApiFeatures = {}
M.ApiFeatures = ApiFeatures

---@param list ApiFeature[]
---@return ApiFeatures
function ApiFeatures.new(list)
    ---@type table<string,ApiFeature>
    local map = {}
    for _, f in ipairs(list) do
        map[f.name] = f
    end
    return setmetatable({ list = list, map = map }, { __index = ApiFeatures })
end

---Returns the feature directly matching `name` or alternatively in `dep:name` syntax.
---@param name string
---@return ApiFeature?
function ApiFeatures:get_feat(name)
    return self.map[name] or self.map["dep:" .. name]
end

---@param feat ApiFeature
function ApiFeatures:insert(feat)
    table.insert(self.list, feat)
    self.map[feat.name] = feat
end

---@class SemVer
---@field major integer?
---@field minor integer?
---@field patch integer?
---@field pre string?
---@field meta string?
local SemVer = {}
M.SemVer = SemVer

---@param obj SemVer
---@return SemVer
function SemVer.new(obj)
    return setmetatable(obj, { __index = SemVer })
end

---Display the full verison *without* the build-metadata
---@return string
function SemVer:display_req()
    local text = ""
    if self.major then
        text = text .. self.major
    end

    if self.minor then
        text = text .. "." .. self.minor
    end

    if self.patch then
        text = text .. "." .. self.patch
    end

    if self.pre then
        text = text .. "-" .. self.pre
    end

    return text
end

---@return string
function SemVer:display()
    local text = self:display_req()

    if self.meta then
        text = text .. "+" .. self.meta
    end

    return text
end

---@class LineRange
---@field buf integer
---0-based start line.
---@field start_row integer
---0-based end-exclusive end line.
---@field end_row integer
local LineRange = {}
M.LineRange = LineRange

---Construct an new line range.
---
---@param buf integer
---@param start_row integer
---@param end_row integer
---@return LineRange
function LineRange.new(buf, start_row, end_row)
    ---@type LineRange
    local obj = {
        buf = buf,
        start_row = start_row,
        end_row = end_row,
    }
    return setmetatable(obj, { __index = LineRange })
end

---Construct an empty line range.
---
---@param buf integer
---@param row integer
---@return LineRange
function LineRange.pos(buf, row)
    return LineRange.new(buf, row, row)
end

---Construct line range from a range.
---
---If the range end is at column zero, the line is considered to be excluded,
---otherwise the line is considered included.
---
---@param range vim.Range
---@return LineRange
function LineRange.from_range(range)
    local end_row = range.end_row
    if range.end_col > 0 then
        end_row = end_row + 1
    end
    return LineRange.new(range.buf, range.start_row, end_row)
end

---Convert the line range to a range.
---
---@return vim.Range
function LineRange:to_range()
    return vim.range(self.buf, self.start_row, 0, self.end_row, 0)
end

---Convert the line range to a range.
---
---@param row integer
---@return boolean
function LineRange:has(row)
    return self.start_row <= row and row < self.end_row
end

---The number of lines spanned by this range.
---
---@return integer
function LineRange:len()
    return self.end_row - self.start_row
end

---@class ColRange
---@field s integer -- 0-indexed inclusive
---@field e integer -- 0-indexed exclusive
local ColRange = {}
M.ColRange = ColRange

---@param s integer
---@param e integer
---@return ColRange
function ColRange.new(s, e)
    return setmetatable({ s = s, e = e }, { __index = ColRange })
end

--- Converts it into the expected format for LSP completion items
---@param range vim.Range
---@return vim.Range
function ColRange:at_range(range)
    return vim.range(
        range.buf,
        range.start_row,
        range.start_col + self.s,
        range.start_row,
        range.start_col + self.e
    )
end

return M
