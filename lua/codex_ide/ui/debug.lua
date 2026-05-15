local config = require("codex_ide.config")
local Snacks = require("snacks")
local project = require("codex_ide.project")
local thread = require("codex_ide.thread")

---@class CodexRootApi
---@field status fun(): table

---@class CodexDebugPanel
---@field win table|nil
---@field buf integer|nil
---@field title string

---@class CodexDebugModule
---@field summary CodexDebugPanel
---@field history CodexDebugPanel
local M = {
    root = nil,
    summary = {
        win = nil,
        buf = nil,
        title = "Codex IDE Debug",
    },
    history = {
        win = nil,
        buf = nil,
        title = "Codex IDE Raw History",
    },
}

---@param panel CodexDebugPanel
---@return integer
--- Create or reuse the buffer backing a debug panel.
local function ensure_buffer(panel)
    if panel.buf and vim.api.nvim_buf_is_valid(panel.buf) then
        return panel.buf
    end

    panel.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[panel.buf].buftype = "nofile"
    vim.bo[panel.buf].bufhidden = "wipe"
    vim.bo[panel.buf].filetype = "markdown"
    return panel.buf
end

---@param panel CodexDebugPanel
---@return table|nil
--- Return the live window handle for a panel only when it is still valid.
local function panel_window(panel)
    if panel.win and panel.win.win and vim.api.nvim_win_is_valid(panel.win.win) then
        return panel.win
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
---@param lang? string
--- Append a fenced code block for raw or inspected debug data.
local function push_code_block(lines, title, value, lang)
    table.insert(lines, ("### %s"):format(title))
    table.insert(lines, ("```%s"):format(lang or ""))

    local payload = type(value) == "string" and value or vim.inspect(value)
    for _, line in ipairs(vim.split(payload, "\n", { plain = true })) do
        local cleaned = line:gsub("\r$", "")
        table.insert(lines, cleaned)
    end

    table.insert(lines, "```")
end

---@param lines string[]
---@param title string
---@param value any
--- Append a multi-line inspected value to the debug output.
local function push_inspect(lines, title, value)
    push_code_block(lines, title, value)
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

---@param root CodexRootApi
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
---@param turns CodexTurnRecord[]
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

---@param value any
---@return number|nil
--- Extract a numeric usage value from a scalar or a small token-usage table.
local function coerce_number(value)
    if type(value) == "number" then
        return value
    end

    if type(value) == "string" then
        return tonumber(value)
    end

    if type(value) ~= "table" then
        return nil
    end

    local candidates = {
        value.value,
        value.count,
        value.tokens,
        value.total,
        value.amount,
        value.number,
    }
    for _, candidate in ipairs(candidates) do
        local numeric = tonumber(candidate)
        if numeric then
            return numeric
        end
    end

    return nil
end

local format_big_number = function(number)
    local numeric = coerce_number(number)
    if numeric == nil then
        return "n/a"
    end

    if numeric > 1000000 then
        local formatted = tostring(numeric / 1000000.0)
        return string.sub(formatted, 1, #formatted - 5) .. "M"
    end

    if numeric > 1000 then
        local formatted = tostring(numeric / 1000.0)
        return string.sub(formatted, 1, #formatted - 2) .. "K"
    end

    return tostring(numeric)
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
        display_value(format_big_number(total)),
        display_value(format_big_number(input)),
        display_value(format_big_number(output))
    )
end

---@param root CodexRootApi
---@return string[]
--- Build the concise debug summary from current plugin state.
function M.render_summary_lines(root)
    local lines = {
        "# Codex IDE Debug",
        "",
        ("Generated: %s"):format(os.date("%d.%m.%Y %H:%M:%S")),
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

    push_inspect(lines, "config", config.get())
    return lines
end

---@param root CodexRootApi
---@return string[]
--- Build the separate raw history panel from the stored thread cache.
function M.render_history_lines(root)
    local lines = {
        "# Codex IDE Raw History",
        "",
        ("Generated: %s"):format(os.date("%Y-%m-%d %H:%M:%S")),
    }

    local root_path = project.current_project()
    local root_key = root_path or ""
    local project_state = thread.state.project_current[root_key] or {}
    local current = thread.current_thread(root_key)
    local thread_id = current and current.id or project_state.thread_id
    local turns = thread.current_turns(root_key)

    push_section(lines, "Current Thread")
    push_value(lines, "active thread id", thread_id)
    push_value(lines, "active turn id", project_state.turn_id or thread.state.current_turn_id)
    push_inspect(lines, "current thread", current)
    push_inspect(lines, "ordered turns", turns)

    push_section(lines, "Raw Maps")
    push_inspect(lines, "project current", thread.state.project_current)
    push_inspect(lines, "thread project map", thread.state.thread_project)
    push_inspect(lines, "threads", thread.state.threads)
    push_inspect(lines, "turns", thread.state.turns)
    push_inspect(lines, "items", thread.state.items)
    push_inspect(lines, "diffs by turn", thread.state.diff_by_turn)
    push_inspect(lines, "token usage by thread", thread.state.token_usage)
    push_inspect(lines, "warnings", thread.state.warnings)
    push_inspect(lines, "errors", thread.state.errors)

    return lines
end

---@param panel CodexDebugPanel
---@param lines string[]
--- Write sanitized lines into the buffer backing a debug panel.
local function write_panel_lines(panel, lines)
    local buf = ensure_buffer(panel)
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, sanitize_buffer_lines(lines))
    vim.bo[buf].modifiable = false
end

---@param root CodexRootApi
---@param kind "summary"|"history"
--- Refresh the requested debug panel from current plugin state.
function M.refresh_panel(root, kind)
    if kind == "history" then
        write_panel_lines(M.history, M.render_history_lines(root))
        return
    end

    write_panel_lines(M.summary, M.render_summary_lines(root))
end

---@param root CodexRootApi
--- Refresh the visible summary debug buffer from current plugin state.
function M.refresh(root)
    M.refresh_panel(root, "summary")
end

---@param root CodexRootApi
---@param kind "summary"|"history"
---@return table
--- Open a debug panel using snacks.nvim, falling back to a native float.
local function open_window(root, kind)
    local panel = kind == "history" and M.history or M.summary
    local title = panel.title
    local buf = ensure_buffer(panel)
    local keys = {
        q = "close",
        r = function()
            M.refresh_panel(root, kind)
        end,
    }
    if kind == "summary" then
        keys.h = function()
            M.open_history(root)
        end
    else
        keys.s = function()
            M.open(root)
        end
    end

    return Snacks.win({
        buf = buf,
        title = (" %s "):format(title),
        border = "single",
        width = 0.7,
        height = 0.8,
        position = "float",
        enter = true,
        keys = keys,
        wo = {
            wrap = false,
            number = false,
            relativenumber = false,
        },
    })
end

---@param root CodexRootApi
--- Open or refresh the Codex debug state panel.
function M.open(root)
    M.root = root
    M.refresh_panel(root, "summary")

    local current = panel_window(M.summary)
    if current then
        vim.api.nvim_set_current_win(current.win)
        return
    end

    M.summary.win = open_window(root, "summary")
end

---@param root CodexRootApi
--- Open the raw history panel that shows stored thread state in full.
function M.open_history(root)
    M.root = root
    M.refresh_panel(root, "history")

    local current = panel_window(M.history)
    if current then
        vim.api.nvim_set_current_win(current.win)
        return
    end

    M.history.win = open_window(root, "history")
end

--- Close the visible debug panel if it is open.
function M.close()
    for _, panel in pairs({ M.summary, M.history }) do
        if panel.win and panel.win.win and vim.api.nvim_win_is_valid(panel.win.win) then
            vim.api.nvim_win_close(panel.win.win, true)
        end
        panel.win = nil
    end
end

-- Keep open debug panels in sync with live thread state changes.
thread.on_change(function()
    local root = M.root
    if panel_window(M.summary) then
        M.refresh_panel(root, "summary")
    end

    if panel_window(M.history) then
        M.refresh_panel(root, "history")
    end
end)

return M
