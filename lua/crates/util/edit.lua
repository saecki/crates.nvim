local state = require("crates.core.state")
local cargo = require("crates.fmt.cargo")
local semver = require("crates.fmt.semver")
local toml = require("crates.fmt.toml")
local SemVer = semver.SemVer
local util = require("crates.util")
local types = require("crates.util.types")
local LineRange = types.LineRange
local ChangeKind = types.ChangeKind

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

---These are the identifiers in the `Cargo.toml` file, not the fields of `Crate`.
---@alias CargoCrateKey =
--- | "workspace"
--- | "version"
--- | "registry"
--- | "path"
--- | "git"
--- | "branch"
--- | "tag"
--- | "rev"
--- | "package"
--- | "default-features"
--- | "features"
--- | "optional"

---@type CargoCrateKey[]
local DEFAULT_KEY_ORDER = {
    "workspace",
    "version",
    "registry",
    "path",
    "git",
    "branch",
    "tag",
    "rev",
    "package",
    "default-features",
    "features",
    "optional",
}

---@type table<CargoCrateKey, integer>
local DEFAULT_KEY_ORDINALS = {}
do
    for i, key in ipairs(DEFAULT_KEY_ORDER) do
        DEFAULT_KEY_ORDINALS[key] = i
    end
end

---Returns the index inside the `CargCrate.entries` list, at which the `key` should be inserted.
---
---Requires that `key` is missing.
---
---@param crate CargoCrate
---@param key CargoCrateKey
---@return integer
function M.entry_insert_index(crate, key)
    local ordinal = DEFAULT_KEY_ORDINALS[key]

    for i, entry in ipairs(crate.entries) do
        if entry.key then
            local o = DEFAULT_KEY_ORDINALS[entry.key.text]
            if o > ordinal then
                return i
            end
        end
    end

    return #crate.entries + 1
end

---@param range_start vim.Pos
---@param range_end vim.Pos
---@return boolean
local function is_multiline(range_start, range_end)
    return range_start.row ~= range_end.row
end

---Remove an item from a comma separated inline-table or array.
---
---@param container TomlInlineTable|TomlArray
---@param index integer
local function remove_container_item(container, index)
    ---@type TomlEntry[]|TomlItem[]
    local list
    ---@type vim.Range
    local list_range
    ---@type string, string
    local padding, close_delim
    if container.type == toml.Type.INLINE_TABLE then
        list = container.entries
        list_range = container.entries_range
        padding = " "
        close_delim = "}"
    elseif container.type == toml.Type.ARRAY then
        list = container.items
        list_range = container.items_range
        padding = ""
        close_delim = "]"
    else
        error("expected inline-table or array")
    end

    local prev = list[index - 1]
    local entry = list[index]
    local next = list[index + 1]

    local replace_start = util.range_start(list_range)
    local replace_end = util.range_end(list_range)
    if prev then
        replace_start = prev:range_end()
    end
    if next then
        replace_end = next:range_start()
    end

    ---@type string
    local replacement

    --- Only consider this to be a multi-line edit, if the whitespace before
    --- *and* after the items spans multiple lines. Removing the `features`
    --- entry in the example below, should be treated like a single-line edit:
    ---
    --- ```toml
    --- [dependencies]
    --- diesel = { version = "1.4.8", features = [
    ---   "another",
    --- ] }
    --- ```
    if is_multiline(replace_start, entry:range_start()) and is_multiline(entry:range_end(), replace_end) then
        ---@type vim.Pos
        local line_start = vim.pos(replace_end.buf, replace_end.row, 0)
        replace_end = line_start

        local prefix = (prev and not prev.comma) and "," or ""
        -- Always insert a trailing comma, for multi-line containers.
        replacement = prefix .. "\n"
    else
        if next and prev then
            -- Both next and previous item.
            replacement = not prev.comma and ", " or " "
        else
            -- Insert at the start or end.
            if prev then
                -- Remove trailing comma at the end of the container.
                local inner_range = prev.assign_range or prev.value_range
                replace_start = util.range_end(inner_range)
            end
            replacement = padding
        end
    end

    if index == #list + 1 and state.cfg.insert_closing_delimiter and container.unclosed then
        -- Insert closing delimiter.
        replacement = replacement .. close_delim
    end

    M.replace_range(vim.range(replace_start, replace_end), replacement)
end

---Insert an item into a comma separated inline-table or array.
---
---@param container TomlInlineTable|TomlArray
---@param index integer
---The serialized literal that should be inserted
---@param literal string
---@return vim.Range, string
function M.insert_container_item_edit(container, index, literal)
    ---@type TomlEntry[]|TomlItem[]
    local list
    ---@type vim.Range
    local list_range
    ---@type string, string
    local padding, close_delim
    if container.type == toml.Type.INLINE_TABLE then
        list = container.entries
        list_range = container.entries_range
        padding = " "
        close_delim = "}"
    elseif container.type == toml.Type.ARRAY then
        list = container.items
        list_range = container.items_range
        padding = ""
        close_delim = "]"
    else
        error("expected inline-table or array")
    end

    ---The string used for one level of indentation inside the buffer.
    ---@return string
    local function buf_indent()
        return vim.bo[container.literal_range.buf].expandtab
            and string.rep(" ", vim.bo[container.literal_range.buf].shiftwidth)
            or "\t"
    end

    local prev = list[index - 1]
    local next = list[index]

    local replace_start = util.range_start(list_range)
    local replace_end = util.range_end(list_range)
    if prev then
        replace_start = prev:range_end()
    end
    if next then
        replace_end = next:range_start()
    end

    local replacement = literal

    if is_multiline(replace_start, replace_end) then
        ---@type vim.Pos
        local line_start = vim.pos(replace_end.buf, replace_end.row, 0)
        local indent = M.get_range(vim.range(line_start, replace_end))[1]
        replace_end = line_start

        -- Indent an additional level, if we're inserting at the end, because
        -- `indent` is currently just the indentation of the delimiter.
        if not next then
            indent = indent .. buf_indent()
        end

        local prefix = (prev and not prev.comma) and "," or ""
        -- Always insert a trailing comma, for multi-line containers.
        replacement = prefix .. "\n" .. indent .. replacement .. ",\n"
    else
        local prefix = prev and (not prev.comma and ", " or " ") or padding
        local suffix = next and ", " or padding
        replacement = prefix .. replacement .. suffix
    end

    if index == #list + 1 and state.cfg.insert_closing_delimiter and container.unclosed then
        -- Insert closing delimiter.
        replacement = replacement .. close_delim
    end

    return vim.range(replace_start, replace_end), replacement
end

---Insert an item into a comma separated inline-table or array.
---
---@param container TomlInlineTable|TomlArray
---@param index integer
---The serialized literal that should be inserted
---@param literal string
local function insert_container_item(container, index, literal)
    local range, replacement = M.insert_container_item_edit(container, index, literal)
    M.replace_range(range, replacement)
end

---@param entry TomlEntry
local function remove_table_entry(entry)
    local lines = LineRange.from_range(entry:range())
    M.replace_lines(lines, {})
end

---@param tbl TomlTable
---@param index integer
---The serialized literal that should be inserted
---@param literal string[]
---@return LineRange, string[]
function M.insert_table_entry_edit(tbl, index, literal)
    local entry = tbl.entries[index]
    local line = entry and entry:range_start().row or tbl.lines.end_row
    local lines = LineRange.pos(tbl.lines.buf, line)
    return lines, literal
end

---@param tbl TomlTable
---@param index integer
---The serialized literal that should be inserted
---@param literal string[]
local function insert_table_entry(tbl, index, literal)
    local lines, replacement = M.insert_table_entry_edit(tbl, index, literal)
    M.replace_lines(lines, replacement)
end

---Removes the key and returns the crate's line-delta after editing.
---@param crate CargoCrate
---@param key CargoCrateKey
function M.remove_entry(crate, key)
    if crate.syntax == cargo.CrateSyntax.TABLE then
        local index = assert(crate.repr:key_index(key))
        local entry = crate.entries[index]
        remove_table_entry(entry)
    elseif crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
        local index = assert(crate.repr:key_index(key))
        local container = crate.repr
        ---@cast container TomlInlineTable
        remove_container_item(container, index)
    else
        error("unreachable")
    end
end

---Set the value of an entry or insert an entry into the crate.
---
---@param crate CargoCrate
---@param key CargoCrateKey
---The serialized value.
---@param literal string
function M.set_entry(crate, key, literal)
    -- Handle special case of setting version on a plain crate.
    if crate.syntax == cargo.CrateSyntax.PLAIN and key == "version" then
        M.replace_range(crate.vers.value.literal_range, literal)
        return
    end

    -- If the entry already exists, just replace the value.
    local repr = crate.repr
    local entry_index = repr:key_index(key)
    if entry_index then
        local entry = repr.entries[entry_index]
        M.replace_range(entry.value.literal_range, literal)
        return
    end

    ---@type string
    literal = key .. " = " .. literal

    -- Insert a new entry.
    local insert_index = M.entry_insert_index(crate, key)
    if crate.syntax == cargo.CrateSyntax.TABLE then
        ---@cast repr TomlTable
        insert_table_entry(repr, insert_index, { literal })
    elseif crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
        ---@cast repr TomlInlineTable
        insert_container_item(repr, insert_index, literal)
    elseif crate.syntax == cargo.CrateSyntax.PLAIN then
        M.expand_plain_crate_to_inline_table(crate, ", " .. literal)
    else
        error("unreachable")
    end
end

---@class Sortable
---@field range vim.Range
---@field sort_key string

---Sort the provided iterator items using the provided `sort_key`.
---
---Assumes the iterator returns items with ordered item ranges.
---
---@param iter fun(): Sortable?
function M.sort_items(iter)
    ---@class SortItem
    ---@field old_index integer
    ---@field literal string[]
    ---@field sort_key string

    ---@type vim.Range[]
    local ranges = {}
    ---@type SortItem[]
    local items = {}
    local i = 1
    for sortable in iter do
        local literal = M.get_range(sortable.range)
        ---@type SortItem
        local item = { old_index = i, literal = literal, sort_key = sortable.sort_key }
        table.insert(items, item)
        table.insert(ranges, sortable.range)
        i = i + 1
    end

    -- Sort the items.
    table.sort(items, function(a, b)
        return a.sort_key < b.sort_key
    end)

    -- Make edits in reverse order, so the
    for new_idx = #items, 1, -1 do
        local item = items[new_idx]
        if item.old_index ~= new_idx then
            M.replace_range(ranges[new_idx], item.literal)
        end
    end
end

---@param crate CargoCrate
---@param additional string?
function M.expand_plain_crate_to_inline_table(crate, additional)
    if crate.syntax ~= cargo.CrateSyntax.PLAIN then
        return
    end

    local before = "{ version = "
    local after = (additional or "") .. " }"
    local vers_start = util.range_start(crate.vers.value.literal_range)
    local vers_end = util.range_end(crate.vers.value.literal_range)
    M.replace_range(vim.range(vers_end, vers_end), after)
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

    local new = { "", crate.section:display(crate.explicit_name.text) }

    if crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
        for _, entry in ipairs(crate.entries) do
            vim.list_extend(new, M.get_range(entry.assign_range))
        end
    elseif crate.syntax == cargo.CrateSyntax.PLAIN then
        table.insert(new, 'version = "' .. crate.vers.value.text .. '"')
    else
        error("unreachable")
    end

    -- Insert new crate section
    local lines = LineRange.pos(crate.range.buf, crate.section.tbl.lines.end_row)
    M.replace_lines(lines, new)

    -- Remove old crate
    M.replace_lines(crate:lines(), {})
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

    ---@type string
    local literal
    if crate.vers then
        local quote = crate.vers.value.quote
        local end_quote = quote.e or (state.cfg.insert_closing_quote and quote.s or "")
        literal = quote.s .. text .. end_quote
    else
        literal = '"' .. text .. '"'
    end

    M.set_entry(crate, "version", literal)
end

---@param crates CargoCrate[]
---@param alt boolean?
function M.upgrade_crates(crates, alt)
    for _, crate in ipairs(crates) do
        local cache = state.buf_cache[crate.range.buf]
        local info = cache.info[crate:info_key()]
        if info then
            local version = info.vers_update
            if info.vers_upgrade and info.change_kind ~= ChangeKind.DOWNGRADE then
                version = info.vers_upgrade
            end
            if version then
                M.set_version(crate, version.parsed, alt)
            end
        end
    end
end

---@param crates CargoCrate[]
---@param alt boolean?
function M.downgrade_crates(crates, alt)
    for _, crate in ipairs(crates) do
        local cache = state.buf_cache[crate.range.buf]
        local info = cache.info[crate:info_key()]
        if info and info.change_kind == ChangeKind.DOWNGRADE and info.vers_upgrade then
            M.set_version(crate, info.vers_upgrade.parsed, alt)
        end
    end
end

---@param crates CargoCrate[]
---@param alt boolean?
function M.update_crates(crates, alt)
    for _, crate in ipairs(crates) do
        local cache = state.buf_cache[crate.range.buf]
        local info = cache.info[crate:info_key()]
        if info then
            local version = info.vers_update
            if version then
                M.set_version(crate, version.parsed, alt)
            end
        end
    end
end

---Replace the version specification with the git repository.
---
---@param crate CargoCrate
---@param repo_url string
function M.use_git_source(crate, repo_url)
    if not (repo_url and crate.vers and not crate.git) then
        return
    end

    assert(crate.vers, "")

    local literal = 'git = "' .. repo_url .. '"'
    if crate.syntax == cargo.CrateSyntax.PLAIN then
        M.replace_range(crate.vers.value.literal_range, "{ " .. literal .. " }")
    else
        M.replace_range(crate.vers.assign_range, literal)
    end
end

---@param crate CargoCrate
---@param feat_name string
function M.enable_feature(crate, feat_name)
    local literal = '"' .. feat_name .. '"'
    if crate.feat then
        local index = #crate.feat.value.items + 1

        -- Check if the feature list is sorted, and find the index at which
        -- the ordered item should be inserted.
        if state.cfg.infer_sorted_features and crate:feat_is_sorted() then
            for i, feat in crate:feat_iter() do
                if feat.value.text > feat_name then
                    index = i
                    break
                end
            end
        end

        insert_container_item(crate.feat.value, index, literal)
    else
        M.set_entry(crate, "features", "[" .. literal .. "]")
    end
end

---Returns the line-delta after editing.
---@param crate CargoCrate
---@param feat_index integer
function M.disable_feature(crate, feat_index)
    if state.cfg.remove_empty_features and #crate:feats() == 1 then
        M.remove_entry(crate, "features")
    else
        remove_container_item(crate.feat.value, feat_index)
    end
end

---@param crate CargoCrate
function M.enable_def_features(crate)
    if state.cfg.remove_enabled_default_features then
        M.remove_entry(crate, "default-features")
    else
        M.replace_range(crate.def.value.literal_range, "true")
    end
end

---@param crate CargoCrate
---@param feat_index integer?
function M.disable_def_features(crate, feat_index)
    M.set_entry(crate, "default-features", "false")

    if feat_index then
        local refreshed = cargo.reparse_crate(crate, 0)
        assert(refreshed, "failed to reparse crate")
        M.disable_feature(refreshed, feat_index)
    end
end

---@param crate CargoCrate
---@param name string
function M.toggle_feature(crate, name)
    local index = crate:feat_index(name)
    if name == "default" then
        if index ~= nil or crate:is_def_enabled() then
            M.disable_def_features(crate, index)
        else
            M.enable_def_features(crate)
        end
    else
        if index then
            M.disable_feature(crate, index)
        else
            M.enable_feature(crate, name)
        end
    end
end

---@param crate CargoCrate
function M.sort_features(crate)
    ---@param _i integer
    ---@param item CargoFeature
    ---@return Sortable
    local function sortable_features(_i, item)
        return { range = item.value_range, sort_key = item.value.text }
    end

    M.sort_items(vim.iter(crate:feat_iter()):map(sortable_features))
end

---@param tbl TomlTable
function M.sort_table(tbl)
    ---@param entry TomlEntry
    ---@return Sortable
    local function sortable_table_entries(entry)
        return {
            -- Move entire table lines.
            range = LineRange.from_range(entry.assign_range):to_range(),
            sort_key = entry.key.text,
        }
    end

    M.sort_items(vim.iter(tbl.entries)
        ---@param entry TomlEntry
        ---@return boolean
        :filter(function(entry) return entry.key ~= nil end)
        :map(sortable_table_entries))
end

return M
