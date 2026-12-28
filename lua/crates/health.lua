local M = {}

local state = require("crates.core.state")

local IS_WIN = vim.api.nvim_call_function("has", { "win32" }) == 1

---@param name string
---@return boolean
local function lualib_installed(name)
    local ok = pcall(require, name)
    return ok
end

---comment
---@param name string
---@return boolean
local function binary_installed(name)
    if IS_WIN then
        name = name .. ".exe"
    end

    return vim.fn.executable(name) == 1
end

function M.check()
    if not state.cfg then
        vim.health.info("skipping health check, setup hasn't been called")
        return
    end

    vim.health.start("Checking plugins")

    if lualib_installed("neoconf") then
        vim.health.ok("neoconf.nvim installed")
    elseif state.cfg.neoconf.enabled then
        vim.health.warn("neoconf.nvim not found, but `neoconf.enabled` is set")
    end

    if lualib_installed("cmp") then
        vim.health.ok("nvim-cmp installed")
    end

    if lualib_installed("blink.cmp") then
        vim.health.ok("blink installed")
    end

    vim.health.start("Checking external dependencies")
    if binary_installed("curl") then
        vim.health.ok("curl installed")
    else
        vim.health.error("curl not found")
    end
end

return M
