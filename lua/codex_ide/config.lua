local highlights = require("codex_ide.highlights")

---@class CodexIdeConfig
---@field codex_cmd string
---@field app_server_args string[]
---@field client_name string
---@field client_title string
---@field version string
---@field experimental_api boolean
---@field notify boolean
---@field thread_list_limit integer
---@field project CodexIdeProjectConfig
---@field integrations CodexIdeIntegrationsConfig
---@field chat_window CodexIdeChatWindowConfig
---@field keymaps CodexIdeKeymapsConfig|false

---@class CodexIdeIntegrationsConfig
---@field lualine boolean

---@class CodexIdeProjectConfig
---@field resolver? fun(bufnr: integer|nil): string|nil
---@field root_markers string[]

---@class CodexIdeChatWindowConfig
---@field position "left"|"right"|"top"|"bottom"|"float"|"floating"
---@field width number
---@field height number
---@field border string
---@field enter boolean
---@field input_placeholder string
---@field status CodexIdeChatStatusConfig|false
---@field style CodexIdeChatWindowStyleConfig|false

---@class CodexIdeChatStatusConfig
---@field mode "chat_footer"|false

---@class CodexIdeChatWindowStyleConfig
---@field background string|false
---@field user_message_background string|false
---@field item_background string|false
---@field item_title string|false
---@field item_muted string|false
---@field input_background string|false
---@field input_placeholder string|false
---@field winblend integer
---@field winhighlight table<string, string>|false

---@class CodexIdeKeymapsConfig
---@field toggle_chat string|false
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
        enter = true,
        input_placeholder = "Message Codex",
        status = {
            mode = "chat_footer",
        },
        style = {
            background = "NONE",
            user_message_background = "#243145",
            item_background = "#202735",
            item_title = "#b7c0d8",
            item_muted = "#7d8597",
            input_background = "#1f2430",
            input_placeholder = "#7d8597",
            winblend = 0,
            winhighlight = {
                Normal = highlights.groups.chat_normal,
                NormalFloat = highlights.groups.chat_normal,
                FloatBorder = highlights.groups.float_border,
                FloatTitle = highlights.groups.float_title,
            },
        },
    },
    keymaps = {
        toggle_chat = "<leader>kk",
        chat = {
            close = "q",
            send = "<CR>",
            interrupt = "x",
        },
    },
}

---@type CodexIdeConfig
M.options = vim.deepcopy(M.defaults)

--- Merge and apply a partial configuration update over defaults.
---@param options? CodexIdeConfig
---@return CodexIdeConfig
function M.setup(options)
    M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), options or {})
    return M.options
end

--- Return the active runtime configuration.
---@return CodexIdeConfig
function M.get()
    return M.options
end

return M
