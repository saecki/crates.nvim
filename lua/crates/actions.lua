local edit = require("crates.edit")
local util = require("crates.util")
local state = require("crates.state")
local toml = require("crates.toml")
local TomlCrateSyntax = toml.CrateSyntax
local types = require("crates.types")
local CratesDiagnosticKind = types.CratesDiagnosticKind

local M = {}

---@class CratesAction
---@field name string
---@field action function

function M.use_git_source()
    local _, crate = util.get_crate_at(util.cursor_pos())

    if crate and crate.vers and not crate.git then
        local api_crate = state.api_cache[crate:package().text]
        if api_crate and api_crate.repository then
            edit.use_git_source(crate, api_crate.repository)
        else
            util.notify(
                vim.log.levels.INFO,
                "The `%s` crate has no repository specified",
                crate:package().text
            )
        end
    end
end

---@param alt boolean?
function M.upgrade_crate(alt)
    local pos = util.cursor_pos()
    local key, crate = util.get_crate_at(pos)
    local info = util.get_buf_info(pos.buf)
    if crate and info then
        edit.upgrade_crates({ [key] = crate }, info, alt)
    end
end

---@param alt boolean?
function M.upgrade_crates(alt)
    local range = util.selection_range()
    local crates = util.get_crates_within(range)
    local info = util.get_buf_info(range.buf)
    if next(crates) and info then
        edit.upgrade_crates(crates, info, alt)
    end
end

---@param alt boolean?
function M.upgrade_all_crates(alt)
    local buf = util.current_buf()
    local cache = state.buf_cache[buf]
    if cache.crates and cache.info then
        edit.upgrade_crates(cache.crates, cache.info, alt)
    end
end

---@param alt boolean?
function M.update_crate(alt)
    local pos = util.cursor_pos()
    local key, crate = util.get_crate_at(pos)
    local info = util.get_buf_info(pos.buf)
    if crate and info then
        edit.update_crates({ [key] = crate }, info, alt)
    end
end

function M.update_crates(alt)
    local range = util.selection_range()
    local crates = util.get_crates_within(range)
    local info = util.get_buf_info(range.buf)
    if next(crates) and info then
        edit.update_crates(crates, info, alt)
    end
end

---@param alt boolean?
function M.update_all_crates(alt)
    local buf = util.current_buf()
    local cache = state.buf_cache[buf]
    if cache.crates and cache.info then
        edit.update_crates(cache.crates, cache.info, alt)
    end
end

function M.expand_plain_crate_to_inline_table()
    local _, crate = util.get_crate_at(util.cursor_pos())
    if crate then
        edit.expand_plain_crate_to_inline_table(crate)
    end
end

function M.extract_crate_into_table()
    local _, crate = util.get_crate_at(util.cursor_pos())
    if crate then
        edit.extract_crate_into_table(crate)
    end
end

function M.open_homepage()
    local _, crate = util.get_crate_at(util.cursor_pos())
    if crate then
        local api_crate = state.api_cache[crate:package().text]
        if api_crate and api_crate.homepage then
            util.open_url(api_crate.homepage)
        else
            util.notify(
                vim.log.levels.INFO,
                "The `%s` crate has no homepage specified",
                crate:package().text
            )
        end
    end
end

function M.open_repository()
    local _, crate = util.get_crate_at(util.cursor_pos())
    if crate then
        local api_crate = state.api_cache[crate:package().text]
        if api_crate and api_crate.repository then
            util.open_url(api_crate.repository)
        else
            util.notify(
                vim.log.levels.INFO,
                "The `%s` crate has no repository specified",
                crate:package().text
            )
        end
    end
end

function M.open_documentation()
    local _, crate = util.get_crate_at(util.cursor_pos())
    if crate then
        local api_crate = state.api_cache[crate:package().text]
        local url = api_crate and api_crate.documentation
        url = url or util.docs_rs_url(crate:package().text)
        util.open_url(url)
    end
end

function M.open_crates_io()
    local _, crate = util.get_crate_at(util.cursor_pos())
    if crate then
        util.open_url(util.crates_io_url(crate:package().text))
    end
end

function M.open_lib_rs()
    local _, crate = util.get_crate_at(util.cursor_pos())
    if crate then
        util.open_url(util.lib_rs_url(crate:package().text))
    end
end

---@param crate TomlCrate
---@param name string
---@return fun()
local function rename_crate_package_action(crate, name)
    return function()
        edit.replace_range(crate:package().text_range, name)
    end
end

---@param d CratesDiagnostic
---@return fun()
local function remove_diagnostic_range_action(d)
    return function()
        edit.replace_range(d.range, "")
    end
end

---@param lines LineRange
---@return fun()
local function remove_lines_action(lines)
    return function()
        edit.replace_lines(lines, {})
    end
end

---@param crate TomlCrate
---@param feat_index integer
---@return fun()
local function remove_feature_action(crate, feat_index)
    return function()
        edit.disable_feature(crate, feat_index)
    end
end

---@param feat TomlFeature
---@return fun()
local function remove_feature_dep_prefix_action(feat)
    return function()
        local dep_start = util.range_start(feat.value.text_range)
        local dep_end = util.range_start(feat.value.text_range)
        dep_end.col = dep_end.col + 4
        edit.replace_range(vim.range(dep_start, dep_end))
    end
end

---@return CratesAction[]
function M.get_actions()
    ---@type CratesAction[]
    local actions = {}

    local buf = util.current_buf()
    local buf_cache = state.buf_cache[buf]
    local cursor = util.cursor_pos()
    local key, crate = util.get_crate_at(cursor)

    local diagnostics = util.get_buf_diagnostics(buf) or {}
    for _, diag in ipairs(diagnostics) do
        if not diag.range:has(cursor) then
            goto continue
        end

        if diag.kind == CratesDiagnosticKind.SECTION_DUP then
            table.insert(actions, {
                name = "remove duplicate section",
                action = remove_diagnostic_range_action(diag),
            })
        elseif diag.kind == CratesDiagnosticKind.SECTION_DUP_ORIG then
            table.insert(actions, {
                name = "remove original section",
                action = remove_lines_action(diag.data["lines"]),
            })
        elseif diag.kind == CratesDiagnosticKind.CRATE_DUP then
            table.insert(actions, {
                name = "remove duplicate crate",
                action = remove_diagnostic_range_action(diag),
            })
        elseif diag.kind == CratesDiagnosticKind.CRATE_DUP_ORIG then
            table.insert(actions, {
                name = "remove original crate",
                action = remove_diagnostic_range_action(diag),
            })
        elseif diag.kind == CratesDiagnosticKind.CRATE_NAME_CASE then
            table.insert(actions, {
                name = "rename crate",
                action = rename_crate_package_action(diag.data["crate"], diag.data["crate_name"]),
            })
        elseif crate and diag.kind == CratesDiagnosticKind.FEAT_DUP then
            table.insert(actions, {
                name = "remove duplicate feature",
                action = remove_feature_action(crate, diag.data["feat_index"]),
            })
        elseif crate and diag.kind == CratesDiagnosticKind.FEAT_DUP_ORIG then
            table.insert(actions, {
                name = "remove original feature",
                action = remove_feature_action(crate, diag.data["feat_index"]),
            })
        elseif crate and diag.kind == CratesDiagnosticKind.FEAT_UNKNOWN then
            table.insert(actions, {
                name = "remove invalid feature",
                action = remove_feature_action(crate, diag.data["feat_index"]),
            })
        elseif crate and diag.kind == CratesDiagnosticKind.FEAT_EXPLICIT_DEP then
            table.insert(actions, {
                name = "remove `dep:` prefix",
                action = remove_feature_dep_prefix_action(diag.data["feat"]),
            })
        end

        ::continue::
    end

    if key and crate then
        local info = buf_cache.info[key]
        if info then
            if info.vers_update then
                table.insert(actions, {
                    name = "update crate",
                    action = M.update_crate,
                })
            end
            if info.vers_upgrade then
                table.insert(actions, {
                    name = "upgrade crate",
                    action = M.upgrade_crate,
                })
            end
        end

        -- refactorings
        if crate.syntax == TomlCrateSyntax.PLAIN then
            table.insert(actions, {
                name = "expand crate to inline table",
                action = M.expand_plain_crate_to_inline_table,
            })
        end
        if crate.syntax ~= TomlCrateSyntax.TABLE then
            table.insert(actions, {
                name = "extract crate into table",
                action = M.extract_crate_into_table,
            })
        end

        if crate.vers and not crate.git then
            table.insert(actions, {
                name = "use git source",
                action = M.use_git_source,
            })
        end

        table.insert(actions, {
            name = "open documentation",
            action = M.open_documentation,
        })
        table.insert(actions, {
            name = "open crates.io",
            action = M.open_crates_io,
        })
        table.insert(actions, {
            name = "open lib.rs",
            action = M.open_lib_rs,
        })
    end

    local has_update = false
    local has_upgrade = false
    for _, info in pairs(buf_cache.info) do
        has_update = has_update or (info.vers_update ~= nil)
        has_upgrade = has_upgrade or (info.vers_upgrade ~= nil)
    end
    if has_update then
        table.insert(actions, {
            name = "update all crates",
            action = M.update_all_crates,
        })
    end
    if has_upgrade then
        table.insert(actions, {
            name = "upgrade all crates",
            action = M.upgrade_all_crates,
        })
    end

    return actions
end

return M
