---@class CodexIdeConfig
---@field codex_cmd string
---@field app_server_args string[]
---@field client_name string
---@field client_title string
---@field version string
---@field experimental_api boolean
---@field notify boolean
---@field thread_list_limit integer
---@field chat_window CodexIdeChatWindowConfig
---@field keymaps CodexIdeKeymapsConfig|false

---@class CodexIdeChatWindowConfig
---@field position "left"|"right"|"top"|"bottom"|"float"|"floating"
---@field width number
---@field height number
---@field border string
---@field title string
---@field enter boolean
---@field style CodexIdeChatWindowStyleConfig|false

---@class CodexIdeChatWindowStyleConfig
---@field background string|false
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
    chat_window = {
        position = "left",
        width = 0.3,
        height = 1.0,
        border = "single",
        title = " Codex IDE ",
        enter = true,
        style = {
            background = "NONE",
            winblend = 0,
            winhighlight = {
                Normal = "CodexIdeChatNormal",
                NormalFloat = "CodexIdeChatNormal",
                FloatBorder = "FloatBorder",
                FloatTitle = "FloatTitle",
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
