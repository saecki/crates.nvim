local core = require("crates.core")
local api = require("crates.core.api")
local state = require("crates.core.state")
local ui = require("crates.core.ui")
local cargo = require("crates.fmt.cargo")
local semver = require("crates.fmt.semver")
local async = require("crates.util.async")
local edit = require("crates.util.edit")
local util = require("crates.util")

local M = {}

---@class CompletionItem: lsp.CompletionItem
---nvim-cmp extensions
---@field cmp CmpCompletionExtension?
---
---blink.cmp extensions
---@field kind_name string?
---@field kind_icon string?
---@field kind_hl string?

---@class CmpCompletionExtension
---@field kind_text string
---@field kind_hl_group string

-- lsp spec: https://microsoft.github.io/language-server-protocol/specifications/specification-current
---@type table<string, lsp.CompletionItemKind>
local CompletionItemKind = {
    VALUE = 12,
}
---@type table<string, lsp.InsertTextFormat>
local InsertTextFormat = {
    PLAIN_TEXT = 1,
    SNIPPET = 2,
}

---@param range vim.Range
---@return lsp.Range
local function lsp_range(range)
    -- The server forces use of `utf-8` position encodings.
    return range:to_lsp("utf-8")
end

---Whether the range contains the cursor. This is also true if the cursor is
---directly after the range, which the `vim.Range:has()` method wouldn't count.
---@param range vim.Range
---@param cursor vim.Pos
---@return boolean
local function contains_cursor(range, cursor)
    -- TODO: Currently this is documented wrong, see how
    -- https://github.com/neovim/neovim/issues/41225 is resolved.
    return range:has(cursor)
end

M.TRIGGER_CHARACTERS = {
    '"', "'", ".", "<", ">", "=", "^", "~", "+",
    "1", "2", "3", "4", "5", "6", "7", "8", "9", "0",
    "a", "b", "c", "d", "e", "f", "g",
    "h", "i", "j", "k", "l", "m", "n",
    "o", "p", "q", "r", "s", "t", "u",
    "v", "w", "x", "y", "z", "-", "_",
}

---@param crate CargoCrate
---@param versions ApiVersion[]
---@return lsp.CompletionList
local function complete_versions(crate, versions)
    local items = {}

    local cursor = util.cursor_pos()

    local edit_range = nil
    for _, req in ipairs(crate:vers_reqs()) do
        local req_vers_range = req.vers_col:range_at(crate.vers:range_start())
        if contains_cursor(req_vers_range, cursor) then
            edit_range = lsp_range(req_vers_range)
            break
        end
    end

    for i, v in ipairs(versions) do
        ---@type CompletionItem
        local r = {
            label = v.num,
            kind = CompletionItemKind.VALUE,
            sortText = string.format("%04d", i),
        }
        if state.cfg.completion.insert_closing_quote then
            if crate.vers and not crate.vers.value.quote.e then
                r.insertText = v.num .. crate.vers.value.quote.s
            end
        end
        local detail = { v.created:display(state.cfg.date_format) }
        if v.yanked then
            r.deprecated = true
            table.insert(detail, state.cfg.completion.text.yanked)
        elseif v.parsed.pre then
            table.insert(detail, state.cfg.completion.text.prerelease)
        end
        r.detail = table.concat(detail, "\n")
        if state.cfg.completion.cmp.use_custom_kind then
            r.cmp = {
                kind_text = state.cfg.completion.cmp.kind_text.version,
                kind_hl_group = state.cfg.completion.cmp.kind_highlight.version,
            }
        end
        if state.cfg.completion.blink.use_custom_kind then
            r.kind_name = state.cfg.completion.blink.kind_text.version
            r.kind_icon = state.cfg.completion.blink.kind_icon.version
            r.kind_hl = state.cfg.completion.blink.kind_highlight.version
        end

        table.insert(items, r)
    end

    return {
        isIncomplete = false,
        itemDefaults = {
            editRange = edit_range,
        },
        items = items,
    }
end

---@param crate CargoCrate
---@param quote Quotes?
---@param versions ApiVersion[]
---@return lsp.CompletionList
local function complete_features(crate, quote, versions)
    local newest = util.get_newest(versions, crate:vers_reqs())

    if not newest then
        return {
            isIncomplete = false,
            items = {},
        }
    end

    local items = {}
    for _, f in ipairs(newest.features.list) do
        if f.name == "default" or crate:feat_index(f.name) then
            goto continue
        end

        -- handle `dep:<crate_name>` features
        local insert_text = nil
        if f.dep then
            local parent_name = string.sub(f.name, 5)
            -- don't suggest duplicates         or already enabled features
            if newest.features.map[parent_name] or crate:feat_index(parent_name) then
                goto continue
            end

            insert_text = parent_name
        end

        -- Insert a new feature.
        if not quote then
            insert_text = '"' .. (insert_text or f.name)
        end

        -- Insert closing quote.
        if state.cfg.completion.insert_closing_quote and not (quote and quote.e) then
            insert_text = (insert_text or f.name) .. (quote and quote.s or '"')
        end

        ---@type CompletionItem
        local r = {
            label = f.name,
            kind = CompletionItemKind.VALUE,
            sortText = f.name,
            detail = table.concat(f.members, "\n"),
            insertText = insert_text,
        }

        if state.cfg.completion.cmp.use_custom_kind then
            r.cmp = {
                kind_text = state.cfg.completion.cmp.kind_text.feature,
                kind_hl_group = state.cfg.completion.cmp.kind_highlight.feature,
            }
        end
        if state.cfg.completion.blink.use_custom_kind then
            r.kind_name = state.cfg.completion.blink.kind_text.feature
            r.kind_icon = state.cfg.completion.blink.kind_icon.feature
            r.kind_hl = state.cfg.completion.blink.kind_highlight.feature
        end

        table.insert(items, r)

        ::continue::
    end

    return {
        isIncomplete = not newest.deps,
        items = items,
    }
end

---@param name TomlKey|TomlString
---@param crate CargoCrate?
---@param cursor vim.Pos
---@return lsp.CompletionList?
local function complete_crates(name, crate, cursor)
    local prefix_len = cursor.col - name.text_range.start_col
    local prefix = name.text:sub(1, prefix_len)

    if prefix:len() < state.cfg.completion.crates.min_chars then
        return
    end

    ---@type string[]
    local search = state.search_cache.searches[prefix]
    if not search then
        ---@type number?
        local transaction
        if state.cfg.search_indicator then
            transaction = ui.show_search_indicator(name.text_range.buf, name.text_range.start_row)
        end

        ---@type ApiCrateSummary[]?, boolean?
        local searches, cancelled
        if api.is_fetching_search(prefix) then
            searches, cancelled = api.await_search(prefix)
        else
            api.cancel_search_jobs()
            searches, cancelled = api.fetch_search(prefix)
        end
        if cancelled then
            return
        end

        if searches then
            state.search_cache.searches[prefix] = {}
            for _, result in ipairs(searches) do
                state.search_cache.results[result.name] = result
                table.insert(state.search_cache.searches[prefix], result.name)
            end
        end
        search = state.search_cache.searches[prefix]

        if transaction then
            cancelled = ui.hide_search_indicator(name.text_range.buf, transaction)
            if cancelled then
                return
            end
        end

        if not search then
            return
        end
    end

    local itemDefaults = {
        insertTextFormat = InsertTextFormat.PLAIN_TEXT,
        editRange = nil,
    }
    ---@param name string
    ---@param _version string
    ---@return string
    local function insertText(name, _version) return name end
    ---@param _version string
    ---@return lsp.TextEdit[]?
    local function additionalTextEdits(_version) end

    if crate then
        if crate.vers then
            -- Replace the version.

            ---@param version string
            ---@return lsp.TextEdit[]?
            additionalTextEdits = function(version)
                local parsed = semver.parse_version(version)
                local text = edit.version_text(parsed, nil, crate.vers)
                return { {
                    range = lsp_range(crate.vers.value.text_range),
                    newText = text,
                } }
            end
        else
            -- Insert a new version entry.

            local repr = crate.repr
            local insert_index = edit.entry_insert_index(crate, "version")
            local literal = 'version = "%s"'
            if crate.syntax == cargo.CrateSyntax.TABLE then
                ---@cast repr TomlTable
                local edit_start = util.range_start(name.literal_range)
                local edit_end = util.range_end(crate.section.header.keys_range)
                itemDefaults.editRange = lsp_range(vim.range(edit_start, edit_end))

                ---@param name string
                ---@return string
                insertText = function(name)
                    if state.cfg.completion.insert_closing_delimiter and crate.section.header.unclosed then
                        name = name .. string.rep("]", crate.section.header.unclosed)
                    end
                    return name
                end

                local lines, replacement = edit.insert_table_entry_edit(repr, insert_index, { literal })
                local replacement = table.concat(replacement, "\n") .. "\n"
                ---@param version string
                ---@return lsp.TextEdit[]?
                additionalTextEdits = function(version)
                    return { {
                        range = lsp_range(lines:to_range()),
                        newText = string.format(replacement, version),
                    } }
                end
            elseif crate.syntax == cargo.CrateSyntax.INLINE_TABLE then
                ---@cast repr TomlInlineTable
                local range, replacement = edit.insert_container_item_edit(repr, insert_index, literal)
                ---@param version string
                ---@return lsp.TextEdit[]?
                additionalTextEdits = function(version)
                    return { {
                        range = lsp_range(range),
                        newText = string.format(replacement, version),
                    } }
                end
            else
                error("unreachable")
            end
        end
    else
        itemDefaults.insertTextFormat = InsertTextFormat.SNIPPET
        itemDefaults.editRange = lsp_range(name.literal_range)
        insertText = function(name, version)
            return ('%s = "${1:%s}"'):format(name, version)
        end
    end

    ---@type lsp.CompletionItem[]
    local items = {}
    for _, r in ipairs(search) do
        local result = state.search_cache.results[r]
        ---@type lsp.CompletionItem
        local item ={
            label = result.name,
            labelDetails = {
                description = result.newest_version,
            },
            kind = CompletionItemKind.VALUE,
            detail = table.concat({ result.newest_version, result.description }, "\n"),
            textEditText = insertText(result.name, result.newest_version),
            additionalTextEdits = additionalTextEdits(result.newest_version),
        }
        table.insert(items, item)
    end

    ---@type lsp.CompletionList
    return {
        -- Always set `isIncomplete = true`.
        -- A completion list that has isIncomplete set to false, might prevent a
        -- completion engine from requesting further completions. This is correct
        -- behavior, because normally the results will only get reduced by further
        -- characters typed.
        isIncomplete = true,
        items = items,
        itemDefaults = itemDefaults,
    }
end

---@return lsp.CompletionList?
local function complete()
    local buf = util.current_buf()

    local awaited = core.await_throttled_update_if_any(buf)
    if awaited and buf ~= util.current_buf() then
        return
    end

    local cursor = util.cursor_pos()

    -- Working crate name completion.
    if state.cfg.completion.crates.enabled then
        local working_crates = state.buf_cache[buf].working_crates
        for _, wcrate in ipairs(working_crates) do
            if contains_cursor(wcrate.name.text_range, cursor) then
                return complete_crates(wcrate.name, nil, cursor);
            end
        end
    end

    local _, crate = util.get_crate_at(cursor)
    if not crate then
        return
    end

    local pkg = crate:package()

    -- Crate name completion for existing crates.
    if state.cfg.completion.crates.enabled then
        if contains_cursor(pkg.text_range, cursor) then
            return complete_crates(pkg, crate, cursor);
        end
    end

    local api_crate = state.api_cache[pkg.text]

    -- Crate version completion.
    if not api_crate and api.is_fetching_crate(pkg.text) then
        local _api_crate, cancelled = api.await_crate(pkg.text)
        if cancelled or buf ~= util.current_buf() then
            return
        end

        cursor = util.cursor_pos()
        _, crate = util.get_crate_at(cursor)
        if not crate then
            return
        end
        pkg = crate:package()

        api_crate = state.api_cache[pkg.text]
    end

    if not api_crate then
        return
    end

    -- Crate feature completion.
    if crate.vers and contains_cursor(crate.vers.value.text_range, cursor) then
        return complete_versions(crate, api_crate.versions)
    elseif crate.feat and contains_cursor(crate.feat.value.literal_range, cursor) then
        for _, cf in crate:feat_iter() do
            if contains_cursor(cf.value.text_range, cursor) then
                return complete_features(crate, cf.value.quote, api_crate.versions)
            end
        end

        -- New array element, not a replacement of an existing quoted name.
        return complete_features(crate, nil, api_crate.versions)
    end
end

---@return lsp.CompletionList?
function M.complete_sync()
    return complete()
end

---@param callback fun(list: lsp.CompletionList?)
function M.complete(callback)
    vim.schedule(async.wrap(function()
        callback(complete())
    end))
end

return M
