local Client = require("codex_ide.client")
local config = require("codex_ide.config")

local M = {}

---@type CodexClient|nil
M.client = nil

--- Initialize configuration, transport client, and all command bindings once.
---@param options? CodexConfig
function M.setup(options)
    local current_config = config.setup(options)
    M.client = M.client or Client.new()
    require("codex_ide.thread").setup(M.client)
    require("codex_ide.commands").setup(M)
    local integrations = current_config.integrations or {}
    if integrations.lualine then
        require("codex_ide.integrations.lualine").apply()
    end
end

--- Access the lazily-created Codex client.
---@return CodexClient
function M.get_client()
    if not M.client then
        M.setup()
    end

    return M.client
end

--- Start Codex transport and initialize if not already running.
---@param callback? fun(err: table|nil, result: table|nil)
function M.start(callback)
    M.get_client():start(callback)
end

--- Stop Codex transport and clear client state.
function M.stop()
    M.get_client():stop()
end

--- Return transport+protocol status for debugging/inspection.
function M.status()
    return M.get_client():status()
end

--- Access thread state module.
function M.thread()
    return require("codex_ide.thread")
end

--- Access chat UI module.
function M.chat()
    return require("codex_ide.ui.chat")
end

--- Access context attachment helpers.
function M.context()
    return require("codex_ide.context")
end

--- Access debug state panel module.
function M.debug()
    return require("codex_ide.ui.debug")
end

--- Access lualine integration helpers.
function M.lualine()
    return require("codex_ide.integrations.lualine")
end

return M
