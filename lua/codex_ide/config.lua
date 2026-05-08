---@class CodexIdeConfig
---@field codex_cmd string
---@field app_server_args string[]
---@field client_name string
---@field client_title string
---@field version string
---@field experimental_api boolean
---@field notify boolean
---@field thread_list_limit integer
---@field keymaps CodexIdeKeymapsConfig|false

---@class CodexIdeKeymapsConfig
---@field chat CodexIdeChatKeymapsConfig|false

---@class CodexIdeChatKeymapsConfig
---@field close string|false
---@field send string|string[]|false
---@field interrupt string|false

local M = {}

---@type CodexIdeConfig
M.defaults = {
    codex_cmd = "codex",
    app_server_args = { "app-server", "--listen", "stdio://" },
    client_name = "codex_nvim",
    client_title = "Codex IDE.nvim",
    version = "0.1.0",
    experimental_api = true,
    notify = true,
    thread_list_limit = 50,
    keymaps = {
        chat = {
            close = "q",
            send = { "i", "s" },
            interrupt = "x",
        },
    },
}

---@type CodexIdeConfig
M.options = vim.deepcopy(M.defaults)

---@param options? CodexIdeConfig
---@return CodexIdeConfig
function M.setup(options)
    M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), options or {})
    return M.options
end

---@return CodexIdeConfig
function M.get()
    return M.options
end

return M
