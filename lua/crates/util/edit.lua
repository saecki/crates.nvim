local state = require("crates.core.state")
local cargo = require("crates.fmt.cargo")
local semver = require("crates.fmt.semver")
local SemVer = semver.SemVer
local util = require("crates.util")
local types = require("crates.util.types")
local LineRange = types.LineRange

local M = {}

---@param range vim.Range
---@return string[]
function M.get_range(range)
    return vim.api.nvim_buf_get_text(
        range.buf,
        range.start_row,
        range.start_col,
        range.end_row,
        range.end_col
    )
end

---@param lines LineRange
---@param replacement string[]
function M.replace_lines(lines, replacement)
    vim.api.nvim_buf_set_lines(
        lines.buf,
        lines.start_row,
        lines.end_row,
        true,
        replacement
    )
end

---@param range vim.Range
---@param replacement string|string[]
function M.replace_range(range, replacement)
    vim.api.nvim_buf_set_text(
        range.buf,
        range.start_row,
        range.start_col,
        range.end_row,
        range.end_col,
        replacement
    )
end

---@alias TomlCrateEntryKey =
--- | "workspace"
--- | "vers"
--- | "registry"
--- | "path"
--- | "git"
--- | "branch"
--- | "tag"
--- | "rev"
--- | "pkg"
--- | "def"
--- | "feat"
--- | "opt"

---@type TomlCrateEntryKey[]
local DEFAULT_KEY_ORDER = {
    "workspace",
    "vers",
    "registry",
    "path",
    "git",
    "branch",
    "tag",
    "rev",
    "pkg",
    "def",
    "feat",
    "opt",
}

---Returns the buffer position at which the `key` should be inserted and whether
---another key precedes it.
---
---Requires that `key` is missing and that at least one other key is present.
---
---@param crate CargoCrate
---@param key TomlCrateEntryKey
---@return vim.Range, boolean
function M.inline_table_insert_pos(crate, key)
    -- TODO: Use `Crate.entries`.
    ---@type vim.Pos?
    local ins_pos = nil
    local before = true
    for _, k in ipairs(DEFAULT_KEY_ORDER) do
        if key == k then
            if ins_pos then
                return vim.range(ins_pos, ins_pos), true
            end

            before = false
            goto continue
        end

        ---@type TomlEntry
        local entry = crate[k]
        if entry then
            if before then
                ins_pos = util.range_end(entry.range)
            else
                local pos = util.range_start(entry.range)
                return vim.range(pos, pos), false
            end
        end

        ::continue::
    end

    if ins_pos then
        return vim.range(ins_pos, ins_pos), true
    end

    error("no other keys present")
end

---Returns the line at which the `key` should be inserted.
---
---Requires that `key` is missing.
---
---@param crate CargoCrate
---@param key TomlCrateEntryKey
---@return LineRange
function M.table_insert_line(crate, key)
    -- TODO: Use `Crate.entries`.
    local line = nil
    local before = true
    for _, k in ipairs(DEFAULT_KEY_ORDER) do
        if key == k then
            if line then
                return line
            end

            before = false
            goto continue
        end

        ---@type TomlEntry
        local entry = crate[k]
        if entry then
            if before then
                line = entry.range.end_row + 1
            else
                return LineRange.pos(crate.range.buf, entry.range.start_row)
            end
        end

        ::continue::
    end

    return LineRange.pos(crate.range.buf, crate.range.start_row + 1)
end

---@param crate CargoCrate
---@param entry TomlEntry
local function remove_inline_table_entry(crate, entry)
    -- TODO: handle multi-line inline-tables
    local index = nil
    for i, e in ipairs(crate.entries) do
        if e == entry then
            index = i
            break
        end
    end
    assert(index)

    local remove_start = util.range_start(entry.decor)
    local remove_end = util.range_start(entry.decor)
    if index < #crate.entries then
        local next = assert(crate.entries[index + 1])
        remove_end = util.range_start(next.decor)
    else -- if index == #crate.entries then
        local prev = crate.entries[index - 1]
        if prev then
            remove_start = util.range_end(prev.decor)
        end
    end

    M.replace_range(vim.range(remove_start, remove_end), {})
end

---@param entry TomlEntry
local function remove_table_entry(entry)
    local lines = LineRange.from_range(entry.range)
    M.replace_lines(lines, {})
end

---Removes the key and returns the crate's line-delta after editing.
---@param crate CargoCrate
---@param key TomlCrateEntryKey
function M.remove_entry(crate, key)
    ---@type TomlEntry
    local entry = assert(crate[key])

    if crate.syntax == cargo.CrateSyntax.TABLE then
        remove_table_entry(entry)
    elseif crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
        remove_inline_table_entry(crate, entry)
    else -- crate.syntax == toml.CrateSyntax.PLAIN then
        error("unreachable")
    end
end

---@param crate CargoCrate
---@param text string
local function insert_version(crate, text)
    if crate.vers then
        if state.cfg.insert_closing_quote and not crate.vers.value.quote.e then
            text = text .. crate.vers.value.quote.s
        end

        M.replace_range(crate.vers.value.text_range, text)
        return
    end

    if crate.syntax == cargo.CrateSyntax.TABLE then
        local lines = crate:lines()
        lines.end_row = lines.start_row
        M.replace_lines(lines, { 'version = "' .. text .. '"' })
    elseif crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
        -- TODO: handle multi-line inline-tables
        local range = M.inline_table_insert_pos(crate, "vers")
        M.replace_range(range, ' version = "' .. text .. '",')
    else     -- crate.syntax == toml.CrateSyntax.PLAIN
        error("unreachable")
    end
end

---Return a requirement version string with the same fields as `r` but values from `version`
---@param r Requirement
---@param version SemVer
---@return string
local function req_version_like(r, version)
    if version.pre then
        return version:display_req()
    else
        local v = SemVer.new({
            major = version.major,
            minor = r.vers.minor and version.minor or nil,
            patch = r.vers.patch and version.patch or nil,
        })
        return v:display_req()
    end
end

---@param version SemVer
---@param prev_vers CargoCrateVers?
---@return string
function M.smart_version_text(version, prev_vers)
    if not prev_vers then
        return version:display()
    end

    local old_text = prev_vers.value.text

    local pos = 1
    local text = ""
    for _, r in ipairs(prev_vers.reqs) do
        if r.cond == semver.Cond.EQ then
            local v = req_version_like(r, version)
            text = text .. string.sub(old_text, pos, r.vers_col.s) .. v
        elseif r.cond == semver.Cond.WL then
            if version.pre then
                text = text .. string.sub(old_text, pos, r.vers_col.s) .. version:display_req()
            else
                local v = SemVer.new({
                    major = r.vers.major and version.major or nil,
                    minor = r.vers.minor and version.minor or nil,
                })
                local before = string.sub(old_text, pos, r.vers_col.s)
                local after = string.sub(old_text, r.vers_col.e + 1, r.cond_col.e)
                text = text .. before .. v:display_req() .. after
            end
        elseif r.cond == semver.Cond.TL then
            local v = req_version_like(r, version)
            text = text .. string.sub(old_text, pos, r.vers_col.s) .. v
        elseif r.cond == semver.Cond.CR then
            local v = req_version_like(r, version)
            text = text .. string.sub(old_text, pos, r.vers_col.s) .. v
        elseif r.cond == semver.Cond.BL then
            local v = req_version_like(r, version)
            text = text .. string.sub(old_text, pos, r.vers_col.s) .. v
        elseif r.cond == semver.Cond.LT and not semver.matches_requirement(version, r) then
            local v = SemVer.new({
                major = version.major,
                minor = r.vers.minor and version.minor or nil,
                patch = r.vers.patch and version.patch or nil,
            })

            if v.patch then
                v.patch = v.patch + 1
            elseif v.minor then
                v.minor = v.minor + 1
            elseif v.major then
                v.major = v.major + 1
            end

            text = text .. string.sub(old_text, pos, r.vers_col.s) .. v:display_req()
        elseif r.cond == semver.Cond.LE and not semver.matches_requirement(version, r) then
            ---@type SemVer
            local v

            if version.pre then
                v = version
            else
                v = SemVer.new({ major = version.major })
                if r.vers.minor or version.minor and version.minor > 0 then
                    v.minor = version.minor
                end
                if r.vers.patch or version.patch and version.patch > 0 then
                    v.minor = version.minor
                    v.patch = version.patch
                end
            end

            text = text .. string.sub(old_text, pos, r.vers_col.s) .. v:display_req()
        elseif r.cond == semver.Cond.GT and not semver.matches_requirement(version, r) then
            local v = SemVer.new({
                major = r.vers.major and version.major or nil,
                minor = r.vers.minor and version.minor or nil,
                patch = r.vers.patch and version.patch or nil,
            })

            if v.patch then
                v.patch = v.patch - 1
                if v.patch < 0 then
                    v.patch = 0
                    v.minor = v.minor - 1
                end
            elseif v.minor then
                v.minor = v.minor - 1
                if v.minor < 0 then
                    v.minor = 0
                    v.major = v.major - 1
                end
            elseif v.major then
                v.major = v.major - 1
                if v.major < 0 then
                    v.major = 0
                end
            end

            text = text .. string.sub(old_text, pos, r.vers_col.s) .. v:display_req()
        elseif r.cond == semver.Cond.GE and not semver.matches_requirement(version, r) then
            local v = req_version_like(r, version)
            text = text .. string.sub(old_text, pos, r.vers_col.s) .. v
        else
            text = text .. string.sub(old_text, pos, r.vers_col.e)
        end

        pos = math.max(r.cond_col.e + 1, r.vers_col.e + 1)
    end
    text = text .. string.sub(old_text, pos)

    return text
end

---@param version SemVer
---@param alt boolean?
---@param prev_vers CargoCrateVers?
---@return string
function M.version_text(version, alt, prev_vers)
    local smart = state.cfg.smart_insert
    if alt then
        smart = not smart
    end

    if smart then
        return M.smart_version_text(version, prev_vers)
    else
        return version:display_req()
    end
end

---@param crate CargoCrate
---@param version SemVer
---@param alt boolean?
---Optional override of the version requirements used for `M.smart_version_text()`.
---@param prev_vers CargoCrateVers?
function M.set_version(crate, version, alt, prev_vers)
    local text = M.version_text(version, alt, prev_vers or crate.vers)
    insert_version(crate, text)
end

---@param crates table<string,CargoCrate>
---@param info table<string,CrateInfo>
---@param alt boolean?
function M.upgrade_crates(crates, info, alt)
    for k, c in pairs(crates) do
        local i = info[k]

        if i then
            local version = i.vers_upgrade or i.vers_update
            if version then
                M.set_version(c, version.parsed, alt)
            end
        end
    end
end

---@param crates table<string,CargoCrate>
---@param info table<string,CrateInfo>
---@param alt boolean?
function M.update_crates(crates, info, alt)
    for k, c in pairs(crates) do
        local i = info[k]

        if i then
            local version = i.vers_update
            if version then
                M.set_version(c, version.parsed, alt)
            end
        end
    end
end

---@param crate CargoCrate
---@param repo_url string
function M.use_git_source(crate, repo_url)
    if not (repo_url and crate.vers and not crate.git) then
        return
    end

    local text = 'git = "' .. repo_url .. '"'
    if crate.syntax == cargo.CrateSyntax.TABLE then
        M.replace_lines(LineRange.from_range(crate.vers.range), { text })
    elseif crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
        M.replace_range(crate.vers.range, text)
    elseif crate.syntax == cargo.CrateSyntax.PLAIN then
        text = "{ " .. text .. " }"
        M.replace_range(crate.vers.value.literal_range, text)
    else
        error("unreachable")
    end
end

---@param crate CargoCrate
---@param feature string
function M.enable_feature(crate, feature)
    local t = '"' .. feature .. '"'

    -- TODO: Factor this out and generalize for inline-table edits.
    if crate.feat then
        local items = crate.feat.value.items
        local last_item = items[#items]

        local replace_end = util.range_end(crate.feat.value.items_range)
        local replace_start = util.range_start(crate.feat.value.items_range)
        if last_item then
            if last_item.comma then
                replace_start = util.range_end(last_item.decor)
                replace_start.col = replace_start.col + 1
            else
                replace_start = util.range_end(last_item.range)
            end
        end

        -- Either insert a space or line-breaks.
        local multiline = replace_start.row ~= replace_end.row
        if multiline then
            -- Infer the indentation
            local last_line = vim.api.nvim_buf_get_lines(replace_end.buf, replace_end.row, replace_end.row + 1, true)[1]
            ---@type string
            local base_indent = last_line:match("^%s*")
            local additional = string.rep(" ", vim.bo.shiftwidth)
            t = "\n" .. base_indent .. additional .. t .. ",\n" .. base_indent
        elseif last_item then
            t = " " .. t
        end

        -- Insert comma
        if last_item and not last_item.comma then
            t = "," .. t
        end

        M.replace_range(vim.range(replace_start, replace_end), t)

        return
    end

    if crate.syntax == cargo.CrateSyntax.TABLE then
        local lines = M.table_insert_line(crate, "feat")
        M.replace_lines(lines, { "features = [" .. t .. "]" })
    elseif crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
        -- TODO: handle multi-line inline-tables
        local range, preceeding = M.inline_table_insert_pos(crate, "feat")
        local text = " features = [" .. t .. "]"
        if preceeding then
            text = "," .. text
        else
            text = text .. ","
        end
        M.replace_range(range, text)
    elseif crate.syntax == cargo.CrateSyntax.PLAIN then
        t = ", features = [" .. t .. "] }"
        local vers_start = util.range_start(crate.vers.value.literal_range)
        local vers_end = util.range_end(crate.vers.value.literal_range)
        M.replace_range(vim.range(vers_end, vers_end), t)
        M.replace_range(vim.range(vers_start, vers_start), "{ version = ")
    else
        error("unreachable")
    end
end

---Returns the line-delta after editing.
---@param crate CargoCrate
---@param feat_index integer
function M.disable_feature(crate, feat_index)
    if state.cfg.remove_empty_features and #crate:feats() == 1 then
        M.remove_entry(crate, "feat")
        return
    end

    local items = crate.feat.value.items
    local feat = items[feat_index]

    local remove_start = util.range_start(feat.decor)
    local remove_end = util.range_end(feat.decor)

    if feat_index == #items then
        remove_start = util.range_end(items[feat_index - 1].range)
    else
        if feat.comma then
            remove_end.col = remove_end.col + 1
        end
    end

    M.replace_range(vim.range(remove_start, remove_end), "")
end

---@param crate CargoCrate
function M.enable_def_features(crate)
    if state.cfg.remove_enabled_default_features then
        M.remove_entry(crate, "def")
    else
        M.replace_range(crate.def.value.literal_range, "true")
    end
end

---@param crate CargoCrate
local function disable_def_features(crate)
    if crate.def then
        M.replace_range(crate.def.value.literal_range, "false")
        return
    end

    if crate.syntax == cargo.CrateSyntax.TABLE then
        local lines = M.table_insert_line(crate, "def")
        M.replace_lines(lines, { "default-features = false" })
    elseif crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
        -- TODO: Handle multi-line tables, just like multi-line features.
        local range, preceeding = M.inline_table_insert_pos(crate, "def")
        local text = ", default-features = false"
        if not preceeding then
            text = "default-features = false, "
        end
        M.replace_range(range, text)
    elseif crate.syntax == cargo.CrateSyntax.PLAIN then
        do
            local t = ", default-features = false }"
            if not crate.vers.value.quote.e then
                t = crate.vers.value.quote.s .. t
            end
            local pos = util.range_end(crate.vers.value.literal_range)
            M.replace_range(vim.range(pos, pos), t)
        end

        do
            local pos = util.range_start(crate.vers.value.literal_range)
            M.replace_range(vim.range(pos, pos), "{ version = ")
        end
    else
        error("unreachable")
    end
end

---@param crate CargoCrate
---@param feat_index integer?
function M.disable_def_features(crate, feat_index)
    if feat_index then
        if crate.def.range < crate.feat.range then
            M.disable_feature(crate, feat_index)
            disable_def_features(crate)
        else
            disable_def_features(crate)
            M.disable_feature(crate, feat_index)
        end
    else
        disable_def_features(crate)
    end
end

---@param crate CargoCrate
function M.expand_plain_crate_to_inline_table(crate)
    if crate.syntax ~= cargo.CrateSyntax.PLAIN then
        return
    end

    local vers_start = util.range_start(crate.vers.value.literal_range)
    local vers_end = util.range_end(crate.vers.value.literal_range)
    M.replace_range(vim.range(vers_end, vers_end), " }")
    local before = "{ version = "
    M.replace_range(vim.range(vers_start, vers_start), before)

    if state.cfg.expand_crate_moves_cursor then
        local pos = vers_end
        pos.col = pos.col + before:len()
        vim.api.nvim_win_set_cursor(0, pos:to_cursor())
    end
end

---@param crate CargoCrate
function M.extract_crate_into_table(crate)
    if crate.syntax == cargo.CrateSyntax.TABLE then
        return
    end

    local new = {
        "",
        crate.section:display(crate.explicit_name.text),
    }

    if crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
        for _, entry in ipairs(crate.entries) do
            vim.list_extend(new, M.get_range(entry.range))
        end
    elseif crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
        table.insert(new, 'version = "' .. crate.vers.value.text .. '"')
    else
        error("unreachable")
    end

    -- Insert new crate section
    local lines = crate.section:lines()
    lines.start_row = lines.end_row
    M.replace_lines(lines, new)

    -- Remove old crate
    M.replace_lines(crate:lines(), {})
end

return M
