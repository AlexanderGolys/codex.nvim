local Client = require("codex_ide.client")
local config = require("codex_ide.config")

local M = {}

---@type CodexIdeClient|nil
M.client = nil

---@param options? CodexIdeConfig
function M.setup(options)
    config.setup(options)
    M.client = M.client or Client.new()
    require("codex_ide.thread").setup(M.client)
    require("codex_ide.commands").setup(M)
end

---@return CodexIdeClient
function M.get_client()
    if not M.client then
        M.setup()
    end

    return M.client
end

---@param callback? fun(err: table|nil, result: table|nil)
function M.start(callback)
    M.get_client():start(callback)
end

function M.stop()
    M.get_client():stop()
end

function M.status()
    return M.get_client():status()
end

function M.thread()
    return require("codex_ide.thread")
end

function M.chat()
    return require("codex_ide.ui.chat")
end

return M
