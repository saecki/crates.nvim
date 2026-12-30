local state = require("crates.core.state")
local cargo = require("crates.fmt.cargo")
local util = require("crates.util")
local types = require("crates.util.types")
local LineRange = types.LineRange
local popup = require("crates.vim.popup.common")
local popup_crate = require("crates.vim.popup.crate")
local popup_deps = require("crates.vim.popup.dependencies")
local popup_feat = require("crates.vim.popup.features")
local popup_vers = require("crates.vim.popup.versions")

local M = {}

---@class LineCrateInfo
---@field pref PopupType
---@field crate CargoCrate
---@field versions ApiVersion[]
---@field newest ApiVersion?
---@field feature ApiFeature?

---@return LineCrateInfo?
local function line_crate_info()
    local cursor = util.cursor_pos()

    local _, crate = util.get_crate_at(cursor)
    if not crate then
        return
    end

    local api_crate = state.api_cache[crate:package().text]
    if not api_crate then
        return
    end

    local m, p, y = util.get_newest(api_crate.versions, crate:vers_reqs())
    local newest = m or p or y or api_crate.versions[1]

    ---@type LineCrateInfo
    local info = {
        crate = crate,
        versions = api_crate.versions,
        newest = newest,
        pref = popup.Type.CRATE,
    }

    local function versions_info()
        info.pref = popup.Type.VERSIONS
    end

    local function features_info()
        for _, cf in crate:feat_iter() do
            if cf.value_range:has(cursor) then
                info.feature = newest.features:get_feat(cf.value.text)
                break
            end
        end

        if info.feature then
            info.pref = popup.Type.FEATURE_DETAILS
        else
            info.pref = popup.Type.FEATURES
        end
    end

    local function default_features_info()
        info.feature = newest.features.list[1]
        info.pref = popup.Type.FEATURE_DETAILS
    end

    if crate.syntax == cargo.CrateSyntax.PLAIN then
        if crate.vers.value.literal_range:has(cursor) then
            versions_info()
        else
            -- crate_info()
        end
    elseif crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
        if crate.vers and crate.vers.assign_range:has(cursor) then
            versions_info()
        elseif crate.feat and crate.feat.assign_range:has(cursor) then
            features_info()
        elseif crate.def and crate.def.assign_range:has(cursor) then
            default_features_info()
        else
            -- crate_info()
        end
    elseif crate.syntax == cargo.CrateSyntax.TABLE then
        if crate.vers and cursor.row == crate.vers:range_start().row then
            versions_info()
        elseif crate.feat and LineRange.from_range(crate.feat:range()):has(cursor.row) then
            features_info()
        elseif crate.def and cursor.row == crate.def:range_end().row then
            default_features_info()
        else
            -- crate_info()
        end
    else
        error("unreachable")
    end

    return info
end

---@return boolean
function M.available()
    return line_crate_info() ~= nil
end

function M.show()
    if popup.win and vim.api.nvim_win_is_valid(popup.win) then
        popup.focus()
        return
    end

    local info = line_crate_info()
    if not info then
        return
    end

    if info.pref == popup.Type.CRATE then
        local api_crate = state.api_cache[info.crate:package().text]
        if api_crate then
            popup_crate.open(api_crate, {})
        end
    elseif info.pref == popup.Type.VERSIONS then
        popup_vers.open(info.crate, info.versions, {})
    elseif info.pref == popup.Type.FEATURES then
        popup_feat.open(info.crate, info.newest, {})
    elseif info.pref == popup.Type.FEATURE_DETAILS then
        popup_feat.open_details(info.crate, info.newest, info.feature, {})
    elseif info.pref == popup.Type.DEPENDENCIES then
        popup_deps.open(info.crate:package().text, info.newest, {})
    end
end

function M.focus()
    popup.focus()
end

function M.hide()
    popup.hide()
end

function M.show_crate()
    if popup.win and vim.api.nvim_win_is_valid(popup.win) then
        if popup.type == popup.Type.CRATE then
            popup.focus()
            return
        else
            popup.hide()
        end
    end

    local info = line_crate_info()
    if not info then
        return
    end

    local api_crate = state.api_cache[info.crate:package().text]
    if api_crate then
        popup_crate.open(api_crate, {})
    end
end

function M.show_versions()
    if popup.win and vim.api.nvim_win_is_valid(popup.win) then
        if popup.type == popup.Type.VERSIONS then
            popup.focus()
            return
        else
            popup.hide()
        end
    end

    local info = line_crate_info()
    if not info then
        return
    end

    popup_vers.open(info.crate, info.versions, {})
end

function M.show_features()
    if popup.win and vim.api.nvim_win_is_valid(popup.win) then
        if popup.type == popup.Type.FEATURES then
            popup.focus()
            return
        else
            popup.hide()
        end
    end

    local info = line_crate_info()
    if not info then
        return
    end

    if info.pref == popup.Type.FEATURES then
        popup_feat.open(info.crate, info.newest, {})
    elseif info.pref == popup.Type.FEATURE_DETAILS then
        popup_feat.open_details(info.crate, info.newest, info.feature, {})
    elseif info.newest then
        popup_feat.open(info.crate, info.newest, {})
    end
end

function M.show_dependencies()
    if popup.win and vim.api.nvim_win_is_valid(popup.win) then
        if popup.type == popup.Type.DEPENDENCIES then
            popup.focus()
            return
        else
            popup.hide()
        end
    end

    local info = line_crate_info()
    if not info then
        return
    end

    popup_deps.open(info.crate:package().text, info.newest, {})
end

return M
