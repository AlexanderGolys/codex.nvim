local M = {}

M.chat_filetype = "codex-ide-tui"

---@param list string[]|nil
---@return string[]
--- Return a copy of a lualine disabled-filetype list with the Codex TUI included.
local function append_chat_filetype(list)
    local result = vim.deepcopy(list or {})
    for _, filetype in ipairs(result) do
        if filetype == M.chat_filetype then
            return result
        end
    end

    table.insert(result, M.chat_filetype)
    return result
end

---@param options table
---@return boolean
--- Check whether lualine is rendering one global statusline instead of per-window statuslines.
local function uses_global_statusline(options)
    if options.globalstatus ~= nil then
        return options.globalstatus == true
    end

    return vim.go.laststatus == 3
end

---@param disabled table|nil
---@param disable_statusline boolean
---@return table
--- Extend lualine disabled filetypes for the Codex TUI without touching global statusline mode.
local function extend_disabled_filetypes(disabled, disable_statusline)
    local result = vim.deepcopy(disabled or {})
    if disable_statusline then
        result.statusline = append_chat_filetype(result.statusline)
    end
    result.winbar = append_chat_filetype(result.winbar)
    return result
end

---@param lualine_config table|nil
---@return table
--- Return a lualine setup config that skips Codex TUI chrome where lualine owns it.
function M.extend_config(lualine_config)
    local result = vim.deepcopy(lualine_config or {})
    result.options = result.options or {}
    result.options.disabled_filetypes = extend_disabled_filetypes(
        result.options.disabled_filetypes,
        not uses_global_statusline(result.options)
    )
    return result
end

---@return boolean
---@return string|nil
--- Patch the already-loaded lualine setup so Codex TUI windows are ignored.
function M.apply()
    local ok, lualine = pcall(require, "lualine")
    if not ok then
        return false, "lualine is not available"
    end

    if type(lualine.get_config) ~= "function" or type(lualine.setup) ~= "function" then
        return false, "lualine does not expose setup/get_config"
    end

    lualine.setup(M.extend_config(lualine.get_config()))
    return true, nil
end

return M
