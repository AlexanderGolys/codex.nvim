local config = require("codex_ide.config")
local project = require("codex_ide.project")
local thread = require("codex_ide.thread")

---@class CodexIdeRootApi
---@field status fun(): table

---@class CodexIdeDebugPanel
---@field win table|nil
---@field buf integer|nil
---@type CodexIdeDebugPanel
local M = {
    win = nil,
    buf = nil,
}

---@return table|nil
--- Resolve snacks.nvim when it is available for debug panel rendering.
local function snacks()
    local ok, module = pcall(require, "snacks")
    if ok then
        return module
    end

    return nil
end

---@param value any
---@return string
--- Convert values into a stable one-line debug string.
local function display_value(value)
    if value == nil then
        return "nil"
    end

    if type(value) == "string" then
        return value
    end

    return vim.inspect(value)
end

---@param value table|nil
---@return integer
--- Count keyed records in a state table without assuming array shape.
local function table_count(value)
    if type(value) ~= "table" then
        return 0
    end

    local count = 0
    for _ in pairs(value) do
        count = count + 1
    end

    return count
end

---@param lines string[]
---@param title string
--- Append a titled section to the debug output.
local function push_section(lines, title)
    if #lines > 0 then
        table.insert(lines, "")
    end

    table.insert(lines, ("## %s"):format(title))
end

---@param lines string[]
---@param key string
---@param value any
--- Append one key-value line to the debug output.
local function push_value(lines, key, value)
    table.insert(lines, ("- %s: %s"):format(key, display_value(value)))
end

---@param lines string[]
---@param title string
---@param value any
--- Append a multi-line inspected value to the debug output.
local function push_inspect(lines, title, value)
    table.insert(lines, ("### %s"):format(title))
    local inspected = vim.inspect(value)
    for _, line in ipairs(vim.split(inspected, "\n", { plain = true })) do
        table.insert(lines, line)
    end
end

---@param lines string[]
---@return string[]
--- Split embedded newlines so every item is safe for nvim_buf_set_lines.
local function sanitize_buffer_lines(lines)
    local sanitized = {}
    for _, line in ipairs(lines) do
        for _, segment in ipairs(vim.split(tostring(line or ""), "\n", { plain = true })) do
            local cleaned = segment:gsub("\r$", "")
            table.insert(sanitized, cleaned)
        end
    end

    return sanitized
end

---@param root CodexIdeRootApi
---@return table
--- Read the transport status without letting status failures break the panel.
local function client_status(root)
    if not root or type(root.status) ~= "function" then
        return { available = false }
    end

    local ok, status = pcall(root.status)
    if ok then
        return status or {}
    end

    return {
        available = false,
        error = status,
    }
end

---@return table
--- Collect chat UI state without opening or mutating the chat window.
local function chat_status()
    local ok, chat = pcall(require, "codex_ide.ui.chat")
    if not ok then
        return {
            loaded = false,
            error = chat,
        }
    end

    local win = chat.win and chat.win.win or nil
    return {
        loaded = true,
        visible = win and vim.api.nvim_win_is_valid(win) or false,
        win = win,
        buf = chat.buf,
        buffer_valid = chat.buf and vim.api.nvim_buf_is_valid(chat.buf) or false,
        project_root = chat.project_root,
        bootstrapping = chat.bootstrapping,
        bootstrap_error = chat.bootstrap_error,
        hydrating_thread_id = chat.hydrating_thread_id,
        input_line = chat.input_line,
        protected_line_count = chat.protected_lines and #chat.protected_lines or 0,
    }
end

---@param current table|nil
---@param turns CodexIdeTurnRecord[]
---@return string
--- Resolve the most specific model name currently known for the active conversation.
local function current_model(current, turns)
    if not current then
        return "unknown"
    end

    local model = current.model
        or current.modelId
        or current.modelSlug
        or (type(current.status) == "table" and (current.status.model or current.status.modelId))
    if type(model) == "string" and model ~= "" then
        return model
    end

    for turn_index = #turns, 1, -1 do
        local turn = turns[turn_index]
        for item_index = #(turn.items or {}), 1, -1 do
            local item = turn.items[item_index]
            if type(item.model) == "string" and item.model ~= "" then
                return item.model
            end
        end
    end

    return "unknown"
end

---@param usage table|nil
---@return string
--- Render known token usage fields for the active thread.
local function token_summary(usage)
    if not usage then
        return "n/a"
    end

    local total = usage.total or usage.totalTokens or usage.total_tokens or usage.tokens
    local input = usage.input or usage.promptTokens or usage.inputTokens or usage.input_tokens
    local output = usage.output or usage.completionTokens or usage.outputTokens or usage.output_tokens
    return ("total=%s input=%s output=%s"):format(
        display_value(total or "n/a"),
        display_value(input or "n/a"),
        display_value(output or "n/a")
    )
end

---@param root CodexIdeRootApi
---@return string[]
--- Build the complete debug panel text from current plugin state.
function M.render_lines(root)
    local lines = {
        "# Codex IDE Debug",
        "",
        ("Generated: %s"):format(os.date("%Y-%m-%d %H:%M:%S")),
    }

    local root_path = project.current_project()
    local root_key = root_path or ""
    local project_state = thread.state.project_current[root_key] or {}
    local current = thread.current_thread(root_key)
    local thread_id = current and current.id or project_state.thread_id
    local turns = thread.current_turns(root_key)
    local usage = thread_id and thread.state.token_usage[thread_id] or nil

    push_section(lines, "Client")
    push_inspect(lines, "status", client_status(root))
    push_inspect(lines, "config", config.get())

    push_section(lines, "Project")
    push_value(lines, "current buffer project", root_path)
    push_value(lines, "thread state project", thread.state.current_project_root)
    push_value(lines, "project thread id", project_state.thread_id)
    push_value(lines, "project turn id", project_state.turn_id)

    push_section(lines, "Chat Window")
    push_inspect(lines, "chat", chat_status())

    push_section(lines, "Current Conversation")
    push_value(lines, "thread id", thread_id)
    push_value(lines, "turn id", project_state.turn_id or thread.state.current_turn_id)
    push_value(lines, "thread status", current and current.status or nil)
    push_value(lines, "model", current_model(current, turns))
    push_value(lines, "token usage", token_summary(usage))
    push_value(lines, "turn count", #turns)
    push_value(lines, "known thread count", table_count(thread.state.threads))
    push_value(lines, "known item count", table_count(thread.state.items))
    push_value(lines, "known diff count", table_count(thread.state.diff_by_turn))
    push_value(lines, "warning count", #thread.state.warnings)
    push_value(lines, "error count", #thread.state.errors)

    push_section(lines, "Stored State")
    push_inspect(lines, "current thread", current)
    push_inspect(lines, "token usage by thread", thread.state.token_usage)
    push_inspect(lines, "project current", thread.state.project_current)
    push_inspect(lines, "thread project map", thread.state.thread_project)
    push_inspect(lines, "threads", thread.state.threads)
    push_inspect(lines, "turns", thread.state.turns)
    push_inspect(lines, "items", thread.state.items)
    push_inspect(lines, "diffs by turn", thread.state.diff_by_turn)
    push_inspect(lines, "warnings", thread.state.warnings)
    push_inspect(lines, "errors", thread.state.errors)

    return lines
end

---@return integer
--- Create or reset the debug buffer used by the panel.
local function ensure_buffer()
    if M.buf and vim.api.nvim_buf_is_valid(M.buf) then
        return M.buf
    end

    M.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[M.buf].buftype = "nofile"
    vim.bo[M.buf].bufhidden = "wipe"
    vim.bo[M.buf].filetype = "markdown"
    return M.buf
end

---@param root CodexIdeRootApi
--- Refresh the visible debug buffer from current plugin state.
function M.refresh(root)
    local buf = ensure_buffer()
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, sanitize_buffer_lines(M.render_lines(root)))
    vim.bo[buf].modifiable = false
end

---@param root CodexIdeRootApi
---@return table
--- Open the debug panel using snacks.nvim, falling back to a native float.
local function open_window(root)
    local Snacks = snacks()
    if Snacks then
        return Snacks.win({
            buf = M.buf,
            title = " Codex Debug ",
            border = "single",
            width = 0.7,
            height = 0.8,
            position = "float",
            enter = true,
            keys = {
                q = "close",
                r = function()
                    M.refresh(root)
                end,
            },
            wo = {
                wrap = false,
                number = false,
                relativenumber = false,
            },
        })
    end

    local width = math.max(math.floor(vim.o.columns * 0.7), 40)
    local height = math.max(math.floor((vim.o.lines - 4) * 0.8), 10)
    local win = vim.api.nvim_open_win(M.buf, true, {
        relative = "editor",
        row = math.max(math.floor((vim.o.lines - height) / 2), 0),
        col = math.max(math.floor((vim.o.columns - width) / 2), 0),
        width = width,
        height = height,
        border = "single",
        title = " Codex Debug ",
    })
    vim.wo[win].wrap = false
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.keymap.set("n", "q", function()
        M.close()
    end, { buffer = M.buf, nowait = true })
    vim.keymap.set("n", "r", function()
        M.refresh(root)
    end, { buffer = M.buf, nowait = true })

    return { win = win }
end

---@param root CodexIdeRootApi
--- Open or refresh the Codex IDE debug state panel.
function M.open(root)
    ensure_buffer()
    M.refresh(root)

    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        vim.api.nvim_set_current_win(M.win.win)
        return
    end

    M.win = open_window(root)
end

--- Close the visible debug panel if it is open.
function M.close()
    if not M.win or not M.win.win or not vim.api.nvim_win_is_valid(M.win.win) then
        M.win = nil
        return
    end

    vim.api.nvim_win_close(M.win.win, true)
    M.win = nil
end

return M
