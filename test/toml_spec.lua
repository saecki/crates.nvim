local cargo = require("crates.fmt.cargo")
local toml = require("crates.fmt.toml")

---@class ParseFeature
---@field [1] integer
---@field [2] integer
---@field [3] string

---@param lines string[]
---@return ParseFeature[]
local function features(lines)
    --- Copy the table, so we don't modify the value that was passed in.
    lines = vim.list_slice(lines)

    local prefix = "crate = { features = ["
    lines[1] = prefix .. lines[1]
    lines[#lines] = lines[#lines] .. "] }"

    table.insert(lines, 1, "[dependencies]")


    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local manifest = cargo.parse_manifest(buf)
    local crate = manifest.crates[1]
    assert.is_not_nil(crate)
    assert.is_not_nil(crate.feat)
    assert.is_not_nil(crate.feat.value)
    assert.equals(crate.feat.value.type, toml.Type.ARRAY)
    assert.is_not_nil(crate.feat.value.items)
    return vim.iter(crate:feat_iter())
        ---@param _ integer
        ---@param feat CargoFeature
        ---@return ParseFeature
        :map(function(_, feat)
            local row = feat.value_range.start_row - 1
            local col = feat.value_range.start_col - (row == 0 and prefix:len() or 0)
            ---@type ParseFeature
            return { row, col, feat.value.text }
        end)
        :totable()
end

describe("parse_manifest", function()
    do
        local text = '"derive", "alloc"'
        local expected = {
            { 0, 0,  "derive" },
            { 0, 10, "alloc" },
        }
        it("parse single line features", function()
            assert.same(features({ text }), expected)
        end)

        it("parses features with trailing comma", function()
            assert.same(features({ text .. "," }), expected)
        end)
    end

    do
        local lines = {
            '"net",',
            '    "rt",',
            '    "macros"'
        }
        local expected = {
            { 0, 0, "net" },
            { 1, 4, "rt" },
            { 2, 4, "macros" },
        }
        it("parse multiline features", function()
            assert.same(features(lines), expected)
        end)

        lines[#lines] = lines[#lines] .. ","
        it("parse multiline features with trailing comma", function()
            assert.same(features(lines), expected)
        end)
    end

    it("parses features with extra whitespace", function()
        local lines = {
            '',
            '    "postgres"   ,',
            '        "r2d2",',
            '        "uuidv07"'
        }

        assert.same(
            features(lines),
            {
                { 1, 4, "postgres" },
                { 2, 8, "r2d2" },
                { 3, 8, "uuidv07" },
            }
        )
    end)

    it("parses empty array", function()
        assert.same(features({ "" }), {})
    end)
end)
