---@class CodexConfig
---@field codex_cmd string
---@field app_server_args string[]
---@field tui_cmd string[]
---@field client_name string
---@field client_title string
---@field version string
---@field experimental_api boolean
---@field notify boolean
---@field thread_list_limit integer
---@field project CodexProjectConfig
---@field integrations CodexIntegrationsConfig
---@field chat_window CodexChatWindowConfig
---@field keymaps CodexKeymapsConfig|false

---@class CodexProjectConfig
---@field resolver? fun(bufnr: integer|nil): string|nil
---@field root_markers string[]

---@class CodexIntegrationsConfig
---@field lualine boolean

---@class CodexChatWindowConfig
---@field position "left"|"right"|"top"|"bottom"|"float"|"floating"
---@field width number
---@field height number
---@field border string
---@field title string
---@field enter boolean
---@field input_placeholder string

---@class CodexKeymapsConfig
---@field toggle_chat string|false

local M = {}

---@type CodexConfig
M.defaults = {
    codex_cmd = "codex",
    app_server_args = { "app-server", "--listen", "stdio://" },
    tui_cmd = { "cargo", "run", "--quiet", "-p", "codex-ide-tui", "--", "--embedded" },
    client_name = "codex_nvim",
    client_title = "Codex IDE.nvim",
    version = "0.1.0",
    experimental_api = true,
    notify = true,
    thread_list_limit = 50,
    project = {
        resolver = nil,
        root_markers = {
            ".git",
        },
    },
    integrations = {
        lualine = false,
    },
    chat_window = {
        position = "left",
        width = 0.3,
        height = 1.0,
        border = "single",
        title = " Codex IDE ",
        enter = true,
        input_placeholder = "Message Codex",
    },
    keymaps = {
        toggle_chat = "<leader>kk",
    },
}

---@type CodexConfig
M.options = vim.deepcopy(M.defaults)

--- Merge and apply a partial configuration update over defaults.
---@param options? CodexConfig
---@return CodexConfig
function M.setup(options)
    M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), options or {})
    return M.options
end

--- Return the active runtime configuration.
---@return CodexConfig
function M.get()
    return M.options
end

return M
