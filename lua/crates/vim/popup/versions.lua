local state = require("crates.core.state")
local cargo = require("crates.fmt.cargo")
local util = require("crates.util")
local edit = require("crates.util.edit")
local popup = require("crates.vim.popup.common")

local M = {}

---@class VersContext
---@field buf integer
---@field crate CargoCrate
---@field prev_vers CargoCrateVers?
---@field versions ApiVersion[]

---@param ctx VersContext
---@param line integer
---@param alt boolean?
local function select_version(ctx, line, alt)
    local index = popup.item_index(line)
    local version = ctx.versions[index]
    if not version then
        return
    end

    local lines_before = vim.api.nvim_buf_line_count(ctx.buf)
    edit.set_version(ctx.crate, version.parsed, alt, ctx.prev_vers)
    local lines_after = vim.api.nvim_buf_line_count(ctx.buf)

    -- Spans shift after an edit; stale columns would corrupt the next toggle.
    local refreshed = cargo.reparse_crate(ctx.crate, lines_after - lines_before)
    if not refreshed then
        util.notify(vim.log.levels.WARN, "Failed to re-parse crate after edit")
        return
    end
    ctx.crate = refreshed

    if state.cfg.popup.hide_on_select then
        popup.hide()
    end
end

---@param versions ApiVersion[]
---@param line integer
local function copy_version(versions, line)
    local index = popup.item_index(line)
    local version = versions[index]
    if not version then
        return
    end

    vim.fn.setreg(state.cfg.popup.copy_register, version.num)
end

---@param crate CargoCrate
---@param versions ApiVersion[]
---@param opts WinOpts
function M.open(crate, versions, opts)
    popup.type = popup.Type.VERSIONS

    local title = string.format(state.cfg.popup.text.title, crate:package().text)
    local vers_width = 0
    ---@type HighlightText[][]
    local versions_text = {}

    for _, v in ipairs(versions) do
        ---@type string, string
        local text, hl
        if v.yanked then
            text = string.format(state.cfg.popup.text.yanked, v.num)
            hl = state.cfg.popup.highlight.yanked
        elseif v.parsed.pre then
            text = string.format(state.cfg.popup.text.prerelease, v.num)
            hl = state.cfg.popup.highlight.prerelease
        else
            text = string.format(state.cfg.popup.text.version, v.num)
            hl = state.cfg.popup.highlight.version
        end
        ---@type HighlightText
        local t = { text = text, hl = hl }

        table.insert(versions_text, { t })
        vers_width = math.max(vim.fn.strdisplaywidth(t.text), vers_width)
    end

    local date_width = 0
    if state.cfg.popup.show_version_date then
        for i, line in ipairs(versions_text) do
            local vers_text = line[1]
            ---@type integer
            local diff = vers_width - vim.fn.strdisplaywidth(vers_text.text)
            local date = versions[i].created:display(state.cfg.date_format)
            vers_text.text = vers_text.text .. string.rep(" ", diff)

            ---@type HighlightText
            local date_text = {
                text = string.format(state.cfg.popup.text.version_date, date),
                hl = state.cfg.popup.highlight.version_date
            }
            table.insert(line, date_text)
            date_width = math.max(vim.fn.strdisplaywidth(date_text.text), date_width)
        end
    end

    local width = popup.win_width(title, vers_width + date_width)
    local height = popup.win_height(versions)
    ---@param _win integer
    ---@param buf integer
    popup.open_win(width, height, title, versions_text, opts, function(_win, buf)
        ---@type VersContext
        local ctx = {
            buf = util.current_buf(),
            crate = crate,
            prev_vers = crate.vers,
            versions = versions,
        }
        for _, k in ipairs(state.cfg.popup.keys.select) do
            vim.api.nvim_buf_set_keymap(buf, "n", k, "", {
                callback = function()
                    local line = util.cursor_pos().row
                    select_version(ctx, line)
                end,
                noremap = true,
                silent = true,
                desc = "Select version"
            })
        end

        for _, k in ipairs(state.cfg.popup.keys.select_alt) do
            vim.api.nvim_buf_set_keymap(buf, "n", k, "", {
                callback = function()
                    local line = util.cursor_pos().row
                    select_version(ctx, line, true)
                end,
                noremap = true,
                silent = true,
                desc = "Select version alt",
            })
        end

        for _, k in ipairs(state.cfg.popup.keys.copy_value) do
            vim.api.nvim_buf_set_keymap(buf, "n", k, "", {
                callback = function()
                    local line = util.cursor_pos().row
                    copy_version(versions, line)
                end,
                noremap = true,
                silent = true,
                desc = "Copy version",
            })
        end
    end)
end

return M
