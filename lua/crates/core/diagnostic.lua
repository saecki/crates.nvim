local state = require("crates.core.state")
local cargo = require("crates.fmt.cargo")
local semver = require("crates.fmt.semver")
local util = require("crates.util")
local edit = require("crates.util.edit")
local types = require("crates.util.types")
local CratesDiagnostic = types.CratesDiagnostic
local CratesDiagnosticKind = types.CratesDiagnosticKind
local MatchKind = types.MatchKind
local ChangeKind = types.ChangeKind

local M = {}

---@enum SectionScope
local SectionScope = {
    HEADER = 1,
}

---@enum CrateScope
local CrateScope = {
    VERS = 1,
    DEF = 2,
    FEAT = 3,
    PACKAGE = 4,
}

---@param section CargoSection
---@param kind CratesDiagnosticKind
---@param severity vim.diagnostic.Severity
---@param scope SectionScope?
---@param data table<string,any>?
---@param message_args any[]?
---@return CratesDiagnostic
local function section_diagnostic(section, kind, severity, scope, data, message_args)
    local d = CratesDiagnostic.new({
        range = section.tbl.lines:to_range(),
        severity = severity,
        kind = kind,
        data = data,
        message_args = message_args,
    })

    if scope == SectionScope.HEADER then
        d.range = section.tbl.header.range
    end

    return d
end

---@param crate CargoCrate
---@param kind CratesDiagnosticKind
---@param severity vim.diagnostic.Severity
---@param scope CrateScope?
---@param data table<string,any>?
---@param message_args any[]?
---@return CratesDiagnostic
local function crate_diagnostic(crate, kind, severity, scope, data, message_args)
    local d = CratesDiagnostic.new({
        range = crate.range,
        severity = severity,
        kind = kind,
        data = data,
        message_args = message_args,
    })

    if not scope then
        return d
    end

    if scope == CrateScope.VERS then
        if crate.vers then
            d.range = crate.vers:range()
        end
    elseif scope == CrateScope.DEF then
        if crate.def then
            d.range = crate.def:range()
        end
    elseif scope == CrateScope.FEAT then
        if crate.feat then
            d.range = crate.feat:range()
        end
    elseif scope == CrateScope.PACKAGE then
        d.range = crate:package().literal_range
    end

    return d
end

---@param feat CargoFeature
---@param kind CratesDiagnosticKind
---@param severity vim.diagnostic.Severity
---@param data table<string,any>?
---@return CratesDiagnostic
local function feat_diagnostic(feat, kind, severity, data)
    return CratesDiagnostic.new({
        range = feat.value.literal_range,
        severity = severity,
        kind = kind,
        data = data,
    })
end

-- TODO: This could probably be done directly in `parse_manifest()`.
---@param manifest CargoManifest
---@param diags ParserDiag[]
---@return CratesDiagnostic[]
function M.process_manifest(manifest, diags)
    ---@type CratesDiagnostic[]
    local diagnostics = {}
    ---@type table<string,CargoSection>
    local sections = {}
    ---@type table<string,CargoCrate>
    local crates = {}

    for _, diag in ipairs(diags) do
        local diagnostic = CratesDiagnostic.new({
            range = diag.range,
            severity = diag.severity,
            kind = diag.severity == vim.diagnostic.severity.ERROR and CratesDiagnosticKind.TOML_ERROR
                or CratesDiagnosticKind.TOML_WARNING,
            message_args = { diag.message },
        })
        table.insert(diagnostics, diagnostic)
    end

    for _, section in ipairs(manifest.sections) do
        local key = section:display()

        if section.workspace and section.kind ~= cargo.SectionKind.DEFAULT then
            table.insert(diagnostics, section_diagnostic(
                section,
                CratesDiagnosticKind.WORKSPACE_SECTION_NOT_DEFAULT,
                vim.diagnostic.severity.WARN
            ))
        elseif section.workspace and section.target ~= nil then
            table.insert(diagnostics, section_diagnostic(
                section,
                CratesDiagnosticKind.WORKSPACE_SECTION_HAS_TARGET,
                vim.diagnostic.severity.ERROR
            ))
        elseif sections[key] then
            table.insert(diagnostics, section_diagnostic(
                sections[key],
                CratesDiagnosticKind.SECTION_DUP_ORIG,
                vim.diagnostic.severity.HINT,
                SectionScope.HEADER,
                { lines = sections[key].tbl.lines }
            ))
            table.insert(diagnostics, section_diagnostic(
                section,
                CratesDiagnosticKind.SECTION_DUP,
                vim.diagnostic.severity.ERROR,
                nil,
                { lines = section.tbl.lines }
            ))
        else
            sections[key] = section
        end
    end

    for _, crate in ipairs(manifest.crates) do
        local key = crate:info_key()
        if crate.section.invalid then
            goto continue
        end

        if crates[key] then
            table.insert(diagnostics, crate_diagnostic(
                crates[key],
                CratesDiagnosticKind.CRATE_DUP_ORIG,
                vim.diagnostic.severity.HINT
            ))
            table.insert(diagnostics, crate_diagnostic(
                crate,
                CratesDiagnosticKind.CRATE_DUP,
                vim.diagnostic.severity.ERROR
            ))
        else
            crates[key] = crate

            ---@type table<string,integer>
            local feat_indices = {}
            for i, feat in crate:feat_iter() do
                local orig_idx = feat_indices[feat.value.text]
                if orig_idx then
                    local orig = crate:feats()[orig_idx]
                    ---@cast orig CargoFeature
                    table.insert(diagnostics, feat_diagnostic(
                        orig,
                        CratesDiagnosticKind.FEAT_DUP_ORIG,
                        vim.diagnostic.severity.HINT,
                        { feat_index = orig_idx }
                    ))
                    table.insert(diagnostics, feat_diagnostic(
                        feat,
                        CratesDiagnosticKind.FEAT_DUP,
                        vim.diagnostic.severity.WARN,
                        { feat_index = i }
                    ))
                else
                    feat_indices[feat.value.text] = i
                end
            end
        end

        ::continue::
    end

    return diagnostics
end

---@param crate CargoCrate
---@param api_crate ApiCrate?
---out parameter, diagnostics are appended
---@param diagnostics CratesDiagnostic[]
---@return CrateInfo
function M.process_api_crate(crate, api_crate, diagnostics)
    local versions = api_crate and api_crate.versions
    local allow_pre = semver.allows_pre(crate:vers_reqs())
    local newest, newest_pre, newest_yanked = util.get_newest(versions, nil, allow_pre)
    newest = newest or newest_pre or newest_yanked

    ---@type CrateInfo
    local info = {
        range = crate.range,
        vers_line = crate.vers and crate.vers:range_start().row or crate.range.start_row,
        match_kind = MatchKind.NOMATCH,
    }

    if crate.dep_kind == cargo.DepKind.REGISTRY then
        if api_crate then
            if api_crate.name ~= crate:package().text then
                table.insert(diagnostics, crate_diagnostic(
                    crate,
                    CratesDiagnosticKind.CRATE_NAME_CASE,
                    vim.diagnostic.severity.ERROR,
                    CrateScope.PACKAGE,
                    { crate = crate, crate_name = api_crate.name },
                    { api_crate.name }
                ))
            end
        end

        if newest then
            if semver.matches_requirements(newest.parsed, crate:vers_reqs()) then
                -- version matches, no upgrade available
                info.vers_match = newest
                info.match_kind = MatchKind.VERSION

                -- TODO: The comparison should return an integer.
                if crate.vers and crate.vers.value.text ~= edit.smart_version_text(newest.parsed, crate.vers) then
                    info.vers_update = newest
                end
            else
                -- version does not match, upgrade or downgrade available
                local match, match_pre, match_yanked = util.get_newest(versions, crate:vers_reqs())
                info.vers_match = match or match_pre or match_yanked
                info.vers_upgrade = newest

                local req = crate:vers_reqs()[1]
                if req and semver.is_lower(newest.parsed, req.vers) then
                    info.change_kind = ChangeKind.DOWNGRADE
                else
                    info.change_kind = ChangeKind.UPGRADE
                end

                if info.vers_match then
                    -- TODO: The comparison should return an integer.
                    if crate.vers and crate.vers.value.text ~= edit.smart_version_text(info.vers_match.parsed, crate.vers) then
                        info.vers_update = info.vers_match
                    end
                end

                if state.cfg.enable_update_available_warning then
                    local kind = info.change_kind == ChangeKind.DOWNGRADE
                        and CratesDiagnosticKind.VERS_DOWNGRADE
                        or CratesDiagnosticKind.VERS_UPGRADE
                    table.insert(diagnostics, crate_diagnostic(
                        crate,
                        kind,
                        vim.diagnostic.severity.WARN,
                        CrateScope.VERS
                    ))
                end

                if match then
                    -- found a match
                    info.match_kind = MatchKind.VERSION
                elseif match_pre then
                    -- found a pre-release match
                    info.match_kind = MatchKind.PRERELEASE
                    table.insert(diagnostics, crate_diagnostic(
                        crate,
                        CratesDiagnosticKind.VERS_PRE,
                        vim.diagnostic.severity.ERROR,
                        CrateScope.VERS
                    ))
                elseif match_yanked then
                    -- found a yanked match
                    info.match_kind = MatchKind.YANKED
                    table.insert(diagnostics, crate_diagnostic(
                        crate,
                        CratesDiagnosticKind.VERS_YANKED,
                        vim.diagnostic.severity.ERROR,
                        CrateScope.VERS
                    ))
                else
                    -- no match found
                    local kind = CratesDiagnosticKind.VERS_NOMATCH
                    if not crate.vers then
                        kind = CratesDiagnosticKind.CRATE_NOVERS
                    end
                    table.insert(diagnostics, crate_diagnostic(
                        crate,
                        kind,
                        vim.diagnostic.severity.ERROR,
                        CrateScope.VERS
                    ))
                end
            end

            -- invalid features diagnostics
            if info.vers_match then
                for i, feat in crate:feat_iter() do
                    if string.sub(feat.value.text, 1, 4) == "dep:" then
                        table.insert(diagnostics, feat_diagnostic(
                            feat,
                            CratesDiagnosticKind.FEAT_EXPLICIT_DEP,
                            vim.diagnostic.severity.ERROR,
                            { feat = feat }
                        ))
                    elseif not info.vers_match.features:get_feat(feat.value.text) then
                        table.insert(diagnostics, feat_diagnostic(
                            feat,
                            CratesDiagnosticKind.FEAT_UNKNOWN,
                            vim.diagnostic.severity.ERROR,
                            { feat_index = i }
                        ))
                    end
                end
            end
        else
            table.insert(diagnostics, crate_diagnostic(
                crate,
                CratesDiagnosticKind.CRATE_ERROR_FETCHING,
                vim.diagnostic.severity.ERROR,
                CrateScope.VERS
            ))
        end
    end

    return info
end

return M
