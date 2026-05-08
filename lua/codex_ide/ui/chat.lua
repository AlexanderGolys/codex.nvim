local thread = require("codex_ide.thread")
local config = require("codex_ide.config")

---@class CodexIdeChatUi
---@field win any
---@field buf integer|nil
local M = {
    win = nil,
    buf = nil,
}

local function snacks()
    local ok, module = pcall(require, "snacks")
    if ok then
        return module
    end
    return nil
end

---@return CodexIdeChatKeymapsConfig|false
local function chat_keymaps()
    local keymaps = config.get().keymaps
    if keymaps == false or keymaps.chat == false then
        return false
    end

    return keymaps.chat or {}
end

---@param value string|string[]|false|nil
---@param callback fun(lhs: string)
local function each_key(value, callback)
    if not value then
        return
    end

    if type(value) == "string" then
        callback(value)
        return
    end

    for _, lhs in ipairs(value) do
        callback(lhs)
    end
end

---@param callback? fun(err: table|nil)
local function interrupt(callback)
    thread.interrupt(function(err)
        if err then
            vim.notify(err.message or vim.inspect(err), vim.log.levels.WARN, { title = "codex-ide.nvim" })
        end

        if callback then
            callback(err)
        end
    end)
end

---@param maps CodexIdeChatKeymapsConfig|false
---@return table<string, string|function>
local function snacks_keys(maps)
    local keys = {}
    if maps == false then
        return keys
    end

    if maps.close then
        keys[maps.close] = "close"
    end

    each_key(maps.send, function(lhs)
        keys[lhs] = function()
            M.send()
        end
    end)

    if maps.interrupt then
        keys[maps.interrupt] = function()
            interrupt()
        end
    end

    return keys
end

---@param maps CodexIdeChatKeymapsConfig|false
local function apply_buffer_keymaps(maps)
    if maps == false then
        return
    end

    each_key(maps.send, function(lhs)
        vim.keymap.set("n", lhs, function()
            M.send()
        end, { buffer = M.buf, nowait = true })
    end)

    if maps.interrupt then
        vim.keymap.set("n", maps.interrupt, function()
            interrupt()
        end, { buffer = M.buf, nowait = true })
    end
end

---@param item table
---@return string[]
local function format_item(item)
    if item.type == "userMessage" then
        local chunks = {}
        for _, content in ipairs(item.content or {}) do
            if content.text then
                table.insert(chunks, content.text)
            elseif content.path then
                table.insert(chunks, ("@%s"):format(content.path))
            end
        end
        return { "You: " .. table.concat(chunks, " ") }
    end

    if item.type == "agentMessage" then
        return vim.split("Codex: " .. (item.text or ""), "\n", { plain = true })
    end

    if item.type == "plan" then
        return vim.split("Plan: " .. (item.text or ""), "\n", { plain = true })
    end

    if item.type == "commandExecution" then
        return { ("Command [%s]: %s"):format(item.status or "unknown", item.command or "") }
    end

    if item.type == "fileChange" then
        return { ("File change [%s]"):format(item.status or "unknown") }
    end

    return { ("%s: %s"):format(item.type or "item", item.id or "") }
end

---@return string[]
function M.render_lines()
    local lines = {}
    local current = thread.current_thread()

    if not current then
        return {
            "Codex IDE",
            "",
            "No thread is open.",
            "Use :CodexNew {prompt} to start.",
        }
    end

    table.insert(lines, ("Thread: %s"):format(current.name or current.preview or current.id))
    table.insert(lines, ("Status: %s"):format(current.status and current.status.type or "unknown"))
    table.insert(lines, "")

    for _, turn in ipairs(thread.current_turns()) do
        for _, item in ipairs(turn.items or {}) do
            vim.list_extend(lines, format_item(item))
            table.insert(lines, "")
        end
    end

    if #thread.state.warnings > 0 then
        table.insert(lines, "Warnings:")
        for _, warning in ipairs(thread.state.warnings) do
            table.insert(lines, "- " .. warning)
        end
    end

    if #lines == 3 then
        table.insert(lines, "No messages yet.")
    end

    return lines
end

function M.refresh()
    if not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then
        return
    end

    local lines = M.render_lines()
    vim.bo[M.buf].modifiable = true
    vim.api.nvim_buf_set_lines(M.buf, 0, -1, false, lines)
    vim.bo[M.buf].modifiable = false

    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        vim.api.nvim_win_set_cursor(M.win.win, { math.max(#lines, 1), 0 })
    end
end

---@param prompt? string
function M.send(prompt)
    local function do_send(value)
        if not value or value == "" then
            return
        end

        thread.start_turn(value, nil, function(err)
            if err then
                vim.notify(err.message or vim.inspect(err), vim.log.levels.ERROR, { title = "codex-ide.nvim" })
            end
        end)
    end

    if prompt and prompt ~= "" then
        do_send(prompt)
        return
    end

    vim.ui.input({ prompt = "Codex> " }, do_send)
end

function M.open()
    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        vim.api.nvim_set_current_win(M.win.win)
        M.refresh()
        return
    end

    M.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[M.buf].buftype = "nofile"
    vim.bo[M.buf].bufhidden = "hide"
    vim.bo[M.buf].filetype = "markdown"

    local maps = chat_keymaps()
    local Snacks = snacks()
    if Snacks then
        M.win = Snacks.win({
            buf = M.buf,
            title = " Codex IDE ",
            title_pos = "center",
            position = "right",
            width = 0.42,
            border = "single",
            enter = true,
            keys = snacks_keys(maps),
        })
    else
        local width = math.floor(vim.o.columns * 0.42)
        local height = vim.o.lines - 4
        local col = vim.o.columns - width
        local win = vim.api.nvim_open_win(M.buf, true, {
            relative = "editor",
            row = 1,
            col = col,
            width = width,
            height = height,
            border = "single",
            title = " Codex IDE ",
        })
        M.win = { win = win }
    end

    apply_buffer_keymaps(maps)

    M.refresh()
end

thread.on_change(function()
    M.refresh()
end)

return M
