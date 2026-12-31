local config = require("crates.config")
local state = require("crates.core.state")
local cargo = require("crates.fmt.cargo")
local semver = require("crates.fmt.semver")
local types = require("crates.util.types")
local edit = require("crates.util.edit")

---@param lines string[]
---@return integer, CargoManifest
local function parse(lines)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].expandtab = true
    vim.bo[buf].shiftwidth = 2

    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local manifest = cargo.parse_manifest(buf)
    return buf, manifest
end

---@param lines string[]
---@return integer, CargoCrate
local function parse_crate(lines)
    local buf, manifest = parse(lines)
    assert.is_not_nil(manifest.crates[1])
    return buf, manifest.crates[1]
end

-- TODO: track line delta automatically
---@param crate CargoCrate
---@param line_delta integer
---@return CargoCrate
local function reparse_crate(crate, line_delta)
    local reparsed = cargo.reparse_crate(crate, line_delta)
    assert.is_not_nil(reparsed)
    ---@cast reparsed -nil
    return reparsed
end

local function buf_lines(buf)
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

describe("edits", function()
    state.cfg = config.build({})

    it("enable feature in unsorted list", function()
        local buf, crate = parse_crate({
            '[dependencies]',
            'diesel = { version = "1.4.8", features = [',
            '  "uuidv07",',
            '  "extras",',
            '] }',
        })
        edit.enable_feature(crate, "mysql")

        assert.same(
            buf_lines(buf),
            {
                '[dependencies]',
                'diesel = { version = "1.4.8", features = [',
                '  "uuidv07",',
                '  "extras",',
                '  "mysql",',
                '] }',
            }
        )
    end)

    it("enable feature in sorted list", function()
        local buf, crate = parse_crate({
            '[dependencies]',
            'diesel = { version = "1.4.8", features = [',
            '  "extras",',
            '  "uuidv07",',
            '] }',
        })
        edit.enable_feature(crate, "mysql")

        assert.same(
            buf_lines(buf),
            {
                '[dependencies]',
                'diesel = { version = "1.4.8", features = [',
                '  "extras",',
                '  "mysql",',
                '  "uuidv07",',
                '] }',
            }
        )
    end)

    do
        local buf, crate = parse_crate({
            '[dependencies]',
            'diesel = { version = "1.4.8", features = [',
            '  "uuidv07",',
            '  "extras",',
            '  "another",',
            '  "mysql",',
            '] }',
        })

        it("disable feature in the middle of a multiline list", function()
            edit.disable_feature(crate, 2)
            crate = reparse_crate(crate, -1)
            assert.same(
                buf_lines(buf),
                {
                    '[dependencies]',
                    'diesel = { version = "1.4.8", features = [',
                    '  "uuidv07",',
                    '  "another",',
                    '  "mysql",',
                    '] }',
                }
            )
        end)

        it("disable feature at the end of a multiline list", function()
            edit.disable_feature(crate, 3)
            crate = reparse_crate(crate, -1)
            assert.same(
                buf_lines(buf),
                {
                    '[dependencies]',
                    'diesel = { version = "1.4.8", features = [',
                    '  "uuidv07",',
                    '  "another",',
                    '] }',
                }
            )
        end)

        it("disable feature at the start of a multiline list", function()
            edit.disable_feature(crate, 1)
            crate = reparse_crate(crate, -1)
            assert.same(
                buf_lines(buf),
                {
                    '[dependencies]',
                    'diesel = { version = "1.4.8", features = [',
                    '  "another",',
                    '] }',
                }
            )
        end)

        local lines = buf_lines(buf)
        state.cfg = config.build({
            remove_empty_features = false,
        })
        it("disable last feature in a multiline list", function()
            edit.disable_feature(crate, 1)
            crate = reparse_crate(crate, -1)
            assert.same(
                buf_lines(buf),
                {
                    '[dependencies]',
                    'diesel = { version = "1.4.8", features = [',
                    '] }',
                }
            )
        end)

        vim.api.nvim_buf_set_lines(buf, 0, -1, true, lines)
        crate = reparse_crate(crate, 1)
        state.cfg = config.build({
            remove_empty_features = true,
        })
        it("remove features when disabling last feature in a multiline list", function()
            edit.disable_feature(crate, 1)
            crate = reparse_crate(crate, -2)
            assert.same(
                buf_lines(buf),
                {
                    '[dependencies]',
                    'diesel = { version = "1.4.8" }',
                }
            )
        end)
    end

    it("separates upgrade and downgrade candidates", function()
        local downgrade_buf, downgrade_crate = parse_crate({
            '[dependencies]',
            'serde = "1.2.3"',
        })
        state.buf_cache[downgrade_buf] = {
            info = {
                [downgrade_crate:info_key()] = {
                    vers_upgrade = { parsed = semver.parse_version("1.2.2") },
                    change_kind = types.ChangeKind.DOWNGRADE,
                },
            },
        }
        edit.upgrade_crates({ downgrade_crate })
        assert.same(buf_lines(downgrade_buf), {
            '[dependencies]',
            'serde = "1.2.3"',
        })
        edit.downgrade_crates({ downgrade_crate })
        assert.same(buf_lines(downgrade_buf), {
            '[dependencies]',
            'serde = "1.2.2"',
        })

        local upgrade_buf, upgrade_crate = parse_crate({
            '[dependencies]',
            'serde = "1.2.3"',
        })
        state.buf_cache[upgrade_buf] = {
            info = {
                [upgrade_crate:info_key()] = {
                    vers_upgrade = { parsed = semver.parse_version("1.2.4") },
                    change_kind = types.ChangeKind.UPGRADE,
                },
            },
        }
        edit.downgrade_crates({ upgrade_crate })
        assert.same(buf_lines(upgrade_buf), {
            '[dependencies]',
            'serde = "1.2.3"',
        })
        edit.upgrade_crates({ upgrade_crate })
        assert.same(buf_lines(upgrade_buf), {
            '[dependencies]',
            'serde = "1.2.4"',
        })
    end)
end)
