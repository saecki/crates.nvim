local config = require("crates.config")
local state = require("crates.core.state")
local cargo = require("crates.fmt.cargo")
local diagnostic = require("crates.core.diagnostic")
local semver = require("crates.fmt.semver")
local types = require("crates.util.types")

local function parse_crate(lines)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local manifest = cargo.parse_manifest(buf)
    assert.is_not_nil(manifest.crates[1])
    return manifest.crates[1]
end

local function api_crate(name, versions)
    local items = {}
    for _, num in ipairs(versions) do
        table.insert(items, {
            num = num,
            parsed = semver.parse_version(num),
            yanked = false,
            features = types.ApiFeatures.new({}),
        })
    end
    return { name = name, versions = items }
end

describe("diagnostic version changes", function()
    state.cfg = config.build({})

    it("marks a lower candidate as a downgrade", function()
        local crate = parse_crate({
            "[dependencies]",
            'serde = "=2.0.0"',
        })
        local diagnostics = {}
        local info = diagnostic.process_api_crate(
            crate,
            api_crate("serde", { "1.5.0", "1.0.0" }),
            diagnostics
        )
        assert.equal(info.vers_upgrade.num, "1.5.0")
        assert.equal(info.change_kind, types.ChangeKind.DOWNGRADE)
        assert.equal(diagnostics[1].kind, types.CratesDiagnosticKind.VERS_DOWNGRADE)
    end)

    it("marks a newer candidate as an upgrade", function()
        local crate = parse_crate({
            "[dependencies]",
            'serde = "^1.0.0"',
        })
        local diagnostics = {}
        local info = diagnostic.process_api_crate(
            crate,
            api_crate("serde", { "2.0.0", "1.5.0" }),
            diagnostics
        )
        assert.equal(info.vers_upgrade.num, "2.0.0")
        assert.equal(info.change_kind, types.ChangeKind.UPGRADE)
        assert.equal(diagnostics[1].kind, types.CratesDiagnosticKind.VERS_UPGRADE)
    end)
end)
