local thread = require("codex_ide.thread")
local config = require("codex_ide.config")

local input_left_padding = 4
local input_box_height = 3
local input_namespace = vim.api.nvim_create_namespace("codex_ide_chat_input")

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

---@param position string|nil
---@return string
local function normalized_position(position)
    if position == "floating" then
        return "float"
    end

    return position or "left"
end

---@param value number|nil
---@param total integer
---@param fallback number
---@return integer
local function resolve_size(value, total, fallback)
    local size = value or fallback
    if size > 0 and size <= 1 then
        return math.max(math.floor(total * size), 1)
    end

    return math.max(math.floor(size), 1)
end

---@param window CodexIdeChatWindowConfig
---@param width integer
---@param height integer
---@return table
local function fallback_geometry(window, width, height)
    local position = normalized_position(window.position)
    if position == "right" then
        return { row = 1, col = vim.o.columns - width, width = width, height = height }
    end

    if position == "top" then
        return { row = 1, col = 0, width = vim.o.columns, height = height }
    end

    if position == "bottom" then
        return { row = vim.o.lines - height - 2, col = 0, width = vim.o.columns, height = height }
    end

    if position == "float" then
        return {
            row = math.max(math.floor((vim.o.lines - height) / 2), 0),
            col = math.max(math.floor((vim.o.columns - width) / 2), 0),
            width = width,
            height = height,
        }
    end

    return { row = 1, col = 0, width = width, height = height }
end

---@param style CodexIdeChatWindowStyleConfig|false
local function define_style_highlights(style)
    if not style then
        return
    end

    if style.background ~= false then
        vim.api.nvim_set_hl(0, "CodexIdeChatNormal", { bg = style.background })
    end

    if style.input_background and style.input_background ~= false then
        vim.api.nvim_set_hl(0, "CodexIdeChatInput", { bg = style.input_background })
        vim.api.nvim_set_hl(0, "CodexIdeChatInputPlaceholder", {
            bg = style.input_background,
            fg = style.input_placeholder ~= false and style.input_placeholder or nil,
        })
    end
end

---@param style CodexIdeChatWindowStyleConfig|false
---@return string|nil
local function winhighlight(style)
    if not style or style.winhighlight == false then
        return nil
    end

    local parts = {}
    for from, to in pairs(style.winhighlight or {}) do
        table.insert(parts, ("%s:%s"):format(from, to))
    end

    table.sort(parts)
    return table.concat(parts, ",")
end

---@param win integer
---@param style CodexIdeChatWindowStyleConfig|false
local function apply_window_style(win, style)
    if not style or not vim.api.nvim_win_is_valid(win) then
        return
    end

    local highlights = winhighlight(style)
    if highlights and highlights ~= "" then
        vim.wo[win].winhighlight = highlights
    end

    if style.winblend then
        vim.wo[win].winblend = style.winblend
    end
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
            M.submit_input()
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

    if maps.close then
        vim.keymap.set("n", maps.close, function()
            M.close()
        end, { buffer = M.buf, nowait = true })
    end

    each_key(maps.send, function(lhs)
        vim.keymap.set("n", lhs, function()
            M.submit_input()
        end, { buffer = M.buf, nowait = true })

        vim.keymap.set("i", lhs, function()
            M.submit_input()
        end, { buffer = M.buf, nowait = true })
    end)

    if maps.interrupt then
        vim.keymap.set("n", maps.interrupt, function()
            interrupt()
        end, { buffer = M.buf, nowait = true })
    end
end

---@return string
local function current_input()
    if not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then
        return ""
    end

    local input_line = math.max(vim.api.nvim_buf_line_count(M.buf) - 1, 1)
    local line = vim.api.nvim_buf_get_lines(M.buf, input_line - 1, input_line, false)[1] or ""
    local padding = (" "):rep(input_left_padding)

    if vim.startswith(line, padding) then
        return line:sub(#padding + 1)
    end

    return line
end

---@return integer|nil
local function window_height()
    if not M.win or not M.win.win or not vim.api.nvim_win_is_valid(M.win.win) then
        return nil
    end

    return vim.api.nvim_win_get_height(M.win.win)
end

---@param lines string[]
local function append_bottom_input(lines)
    local height = window_height()
    if height then
        local body_height = math.max(height - input_box_height, 0)
        while #lines < body_height do
            table.insert(lines, 1, "")
        end
    else
        table.insert(lines, "")
    end

    table.insert(lines, "")
    table.insert(lines, (" "):rep(input_left_padding))
    table.insert(lines, "")
end

---@param input string
local function apply_input_highlights(input)
    if not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then
        return
    end

    vim.api.nvim_buf_clear_namespace(M.buf, input_namespace, 0, -1)

    local line_count = vim.api.nvim_buf_line_count(M.buf)
    local start_line = math.max(line_count - input_box_height, 0)
    for line = start_line, line_count - 1 do
        vim.api.nvim_buf_set_extmark(M.buf, input_namespace, line, 0, {
            line_hl_group = "CodexIdeChatInput",
        })
    end

    if input ~= "" then
        return
    end

    local placeholder = config.get().chat_window.input_placeholder or ""
    if placeholder == "" then
        return
    end

    vim.api.nvim_buf_set_extmark(M.buf, input_namespace, start_line + 1, input_left_padding, {
        virt_text = { { placeholder, "CodexIdeChatInputPlaceholder" } },
        virt_text_pos = "overlay",
        hl_mode = "combine",
    })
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
        lines = {
            "Codex IDE",
            "",
            "No thread is open.",
            "Use :CodexNew {prompt} to start.",
        }
    else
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
    end

    append_bottom_input(lines)

    return lines
end

function M.refresh()
    if not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then
        return
    end

    local input = current_input()
    local lines = M.render_lines()
    lines[math.max(#lines - 1, 1)] = (" "):rep(input_left_padding) .. input

    vim.bo[M.buf].modifiable = true
    vim.api.nvim_buf_set_lines(M.buf, 0, -1, false, lines)
    apply_input_highlights(input)

    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        vim.wo[M.win.win].virtualedit = "onemore"
        vim.api.nvim_win_set_cursor(M.win.win, { math.max(#lines - 1, 1), input_left_padding + #input })
    end
end

function M.close()
    if not M.win or not M.win.win or not vim.api.nvim_win_is_valid(M.win.win) then
        M.win = nil
        return
    end

    vim.api.nvim_win_close(M.win.win, true)
    M.win = nil
end

function M.submit_input()
    local input = vim.trim(current_input())
    if input == "" then
        return
    end

    local last_line = vim.api.nvim_buf_line_count(M.buf)
    vim.api.nvim_buf_set_lines(M.buf, last_line - 2, last_line - 1, false, { (" "):rep(input_left_padding) })
    M.send(input)
    M.refresh()
end

function M.toggle()
    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        M.close()
        return
    end

    M.open()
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

    M.submit_input()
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
    vim.bo[M.buf].modifiable = true

    local maps = chat_keymaps()
    local window = config.get().chat_window
    local position = normalized_position(window.position)
    define_style_highlights(window.style)

    local Snacks = snacks()
    if Snacks then
        M.win = Snacks.win({
            buf = M.buf,
            title = window.title,
            title_pos = "center",
            position = position,
            width = window.width,
            height = window.height,
            border = window.border,
            enter = window.enter,
            keys = snacks_keys(maps),
        })
    else
        local width = resolve_size(window.width, vim.o.columns, 0.3)
        local height = resolve_size(window.height, vim.o.lines - 4, 0.8)
        local geometry = fallback_geometry(window, width, height)
        local win = vim.api.nvim_open_win(M.buf, true, {
            relative = "editor",
            row = geometry.row,
            col = geometry.col,
            width = geometry.width,
            height = geometry.height,
            border = window.border,
            title = window.title,
        })
        M.win = { win = win }
    end

    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        apply_window_style(M.win.win, window.style)
        vim.wo[M.win.win].wrap = true
        vim.wo[M.win.win].linebreak = true
        vim.wo[M.win.win].breakindent = true
        vim.wo[M.win.win].virtualedit = "onemore"
    end

    apply_buffer_keymaps(maps)

    M.refresh()
end

thread.on_change(function()
    M.refresh()
end)

return M
