local config = require("crates.config")
local state = require("crates.core.state")
local cargo = require("crates.fmt.cargo")
local semver = require("crates.fmt.semver")
local types = require("crates.util.types")
local ApiFeatures = types.ApiFeatures
local completion = require("crates.vim.completion")

---@param lines string[]
---@return integer
local function setup_buf(lines)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].expandtab = true
    vim.bo[buf].shiftwidth = 2

    ---@type integer[]?
    local cursor = nil
    for line_nr, line in ipairs(lines) do
        local col = line:find("|")
        if col then
            -- Remove caret from line.
            lines[line_nr] = line:sub(1, col - 1) .. line:sub(col + 1)
            cursor = { line_nr, col - 1 }
            break
        end
    end
    assert(cursor, "missing cursor caret in lines `|`")

    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_win_set_cursor(0, cursor)

    local manifest = cargo.parse_manifest(buf)
    state.buf_cache[buf] = {
        manifest = manifest,
        info = {},
        diagnostics = {},
    }
    state.api_cache["tokio"] = {
        name = "tokio",
        versions = {
            {
                num = "1.0.0",
                parsed = semver.parse_version("1.0.0"),
                yanked = false,
                features = ApiFeatures.new({
                    { name = "default", members = {}, dep = false },
                    { name = "full",    members = {}, dep = false },
                    { name = "net",     members = {}, dep = false },
                }),
                deps = {},
            },
        },
    }

    state.cfg = config.build({})

    return buf
end

---@return lsp.CompletionList?
local function completions()
    return completion.complete_sync()
end

---@param list lsp.CompletionList?
---@return string[]
local function insert_text(list)
    assert.is_not_nil(list)
    ---@cast list -nil
    return vim.iter(list.items)
        ---@param item lsp.CompletionItem
        ---@return string
        :map(function(item)
            return item.insertText or item.label
        end)
        :totable()
end

describe("feature completion", function()
    it("quotes a feature inserted on a blank line of a multiline array", function()
        setup_buf({
            "[dependencies]",
            'tokio = { version = "1", features = [',
            "|",
            "] }",
        })
        assert.same(
            insert_text(completions()),
            { '"full"', '"net"' }
        )
    end)

    it("quotes a feature inserted into an empty single-line array", function()
        setup_buf({
            "[dependencies]",
            'tokio = { version = "1", features = [|] }',
        })
        assert.same(
            insert_text(completions()),
            { '"full"', '"net"' }
        )
    end)

    it("does not wrap an existing quoted name under the cursor", function()
        setup_buf({
            "[dependencies]",
            'tokio = { version = "1", features = ["|net"] }',
        })
        assert.same(
            insert_text(completions()),
            { "full" }
        )
    end)
end)
