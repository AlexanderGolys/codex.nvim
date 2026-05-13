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

---@class CodexIdeProjectConfig
---@field resolver? fun(bufnr: integer|nil): string|nil
---@field root_markers string[]

---@class CodexIdeIntegrationsConfig
---@field lualine boolean

---@class CodexIdeChatWindowConfig
---@field position "left"|"right"|"top"|"bottom"|"float"|"floating"
---@field width number
---@field height number
---@field border string
---@field title string
---@field enter boolean
---@field input_placeholder string
---@field status CodexIdeChatStatusConfig|false
---@field style CodexIdeChatWindowStyleConfig|false

---@class CodexIdeChatStatusConfig
---@field mode "chat_footer"|false

---@class CodexIdeChatWindowStyleConfig
---@field background CodexIdeHighlightColor|false
---@field user_message_background CodexIdeHighlightColor|false
---@field item_background CodexIdeHighlightColor|false
---@field item_title CodexIdeHighlightColor|false
---@field item_muted CodexIdeHighlightColor|false
---@field input_background CodexIdeHighlightColor|false
---@field input_placeholder CodexIdeHighlightColor|false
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
        title = " Codex IDE ",
        enter = true,
        input_placeholder = "Message Codex",
        status = {
            mode = "chat_footer",
        },
        style = {
            background = "#181825",
            user_message_background = "#243145",
            item_background = "#202735",
            item_title = "#b7c0d8",
            item_muted = "#7d8597",
            input_background = "#11111B",
            input_placeholder = "#7d8597",
            winblend = 0,
            winhighlight = {
                Normal = "CodexIdeChatNormal",
                NormalFloat = "CodexIdeChatNormal",
                FloatBorder = "CodexIdeFloatBorder",
                FloatTitle = "CodexIdeFloatTitle",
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
