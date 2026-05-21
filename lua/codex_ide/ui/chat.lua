local thread = require("codex_ide.thread")
local config = require("codex_ide.config")
local context = require("codex_ide.context")
local hl = require("codex_ide.highlights")
local project = require("codex_ide.project")
local TuiBridge = require("codex_ide.ui.tui_bridge")

local input_left_padding = 4
local input_box_height = 3
local window_horizontal_margin = 1
local markdown_block_left_padding = 2
local markdown_block_inner_padding = 2
local user_block_left_padding = 4
local user_block_inner_padding = 6
local source_path = debug.getinfo(1, "S").source:sub(2)
local plugin_root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(source_path))))
local feed_namespace = vim.api.nvim_create_namespace("codex_chat_feed")
local input_namespace = vim.api.nvim_create_namespace("codex_chat_input")
local scroll_chat_viewport
local move_cursor_to_input
local boxed_item_types = {
    plan = true,
    reasoning = true,
    commandExecution = true,
    fileChange = true,
    mcpToolCall = true,
    dynamicToolCall = true,
    collabAgentToolCall = true,
    webSearch = true,
    imageView = true,
    imageGeneration = true,
    enteredReviewMode = true,
    exitedReviewMode = true,
    contextCompaction = true,
    hookPrompt = true,
}

---@class CodexChatUi
---@field win any
---@field buf integer|nil
local M = {
    win = nil,
    buf = nil,
    project_root = nil,
    line_highlights = {},
    cursor_locking = false,
    scroll_locking = false,
    scroll_autocmd = nil,
    resize_autocmd = nil,
    edit_autocmd = nil,
    style_autocmd = nil,
    last_scroll_top = nil,
    rendering = false,
    protected_lines = nil,
    input_line = nil,
    bootstrapping = false,
    bootstrap_error = nil,
    hydrating_thread_id = nil,
    bridge = nil,
    terminal_job_id = nil,
    tui_snapshot = nil,
    completion_project_root = nil,
    completion_items = nil,
}

---@return table|nil
--- Resolve the snacks.nvim module when available for chat UI rendering.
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

---@param window CodexChatWindowConfig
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

---@param win integer
---@param window CodexChatWindowConfig
---@param position string
--- Reapply configured chat dimensions after editor or chat-window size changes.
local function apply_window_geometry(win, window, position)
    if not vim.api.nvim_win_is_valid(win) then
        return
    end

    local width = resolve_size(window.width, vim.o.columns, 0.3)
    local height = resolve_size(window.height, vim.o.lines - 4, 0.8)
    if position == "float" then
        local geometry = fallback_geometry(window, width, height)
        vim.api.nvim_win_set_config(win, {
            relative = "editor",
            row = geometry.row,
            col = geometry.col,
            width = geometry.width,
            height = geometry.height,
        })
        return
    end

    if position == "top" or position == "bottom" then
        vim.api.nvim_win_set_height(win, height)
        return
    end

    vim.api.nvim_win_set_width(win, width)
end

---@param win integer
---@param style CodexChatWindowStyleConfig|false
local function apply_window_style(win, style)
    if not vim.api.nvim_win_is_valid(win) then
        return
    end

    local window_highlights = hl.winhighlight(style)
    local statusline_highlights = ("StatusLine:%s,StatusLineNC:%s"):format(
        "CodexChatInput",
        "CodexChatInput"
    )
    if window_highlights and window_highlights ~= "" then
        vim.wo[win].winhighlight = ("%s,%s"):format(window_highlights, statusline_highlights)
    else
        vim.wo[win].winhighlight = statusline_highlights
    end

    if style and style.winblend then
        vim.wo[win].winblend = style.winblend
    end
end

---@param win integer
--- Apply chat-local display options that make feed text wrap inside the chat surface.
local function apply_chat_window_options(win)
    if not vim.api.nvim_win_is_valid(win) then
        return
    end

    vim.wo[win].wrap = true
    vim.wo[win].linebreak = true
    vim.wo[win].breakindent = true
    vim.wo[win].virtualedit = "onemore"
    vim.wo[win].cursorline = false
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].foldcolumn = "0"
    vim.wo[win].statuscolumn = ""
    vim.wo[win].statusline = " "
    vim.wo[win].winbar = " "
end

---@param win integer
--- Remove chat-local chrome from a window once it stops showing the chat buffer.
local function reset_chat_window_style(win)
    if not vim.api.nvim_win_is_valid(win) then
        return
    end

    vim.wo[win].winhighlight = ""
    vim.wo[win].winblend = 0
    vim.wo[win].statusline = ""
    vim.wo[win].winbar = ""
end

---@return CodexChatKeymapsConfig|false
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
    -- Forward thread interruption for current project and bubble callback errors.
    thread.interrupt({ project_root = M.project_root }, function(err)
        if err then
            vim.notify(err.message or vim.inspect(err), vim.log.levels.WARN, { title = "codex-ide.nvim" })
        end

        if callback then
            callback(err)
        end
    end)
end

---@param maps CodexChatKeymapsConfig|false
---@return table<string, string|function>
local function snacks_keys(maps)
    local keys = {}
    if maps == false then
        return keys
    end

    if maps.close then
        keys[maps.close] = "close"
    end

    -- Build a key->action map for all configured send keys.
    each_key(maps.send, function(lhs)
        -- Register a key that pushes current input into the thread.
        keys[lhs] = function()
            M.submit_input()
        end
    end)

    if maps.interrupt then
        -- Register a key that interrupts active generation in the current project.
        keys[maps.interrupt] = function()
            interrupt()
        end
    end

    return keys
end

---@param window CodexChatWindowConfig
---@param position string
---@param maps CodexChatKeymapsConfig|false
---@return table
--- Build Snacks window options for the explicitly floating chat window.
local function snacks_window_options(window, position, maps)
    return {
        buf = M.buf,
        position = position,
        width = window.width,
        height = window.height,
        border = window.border,
        enter = window.enter,
        keys = snacks_keys(maps),
        wo = {
            wrap = true,
            linebreak = true,
            breakindent = true,
            virtualedit = "onemore",
            cursorline = false,
            number = false,
            relativenumber = false,
            foldcolumn = "0",
            statuscolumn = "",
            statusline = " ",
            winbar = " ",
        },
    }
end

---@param window CodexChatWindowConfig
---@param position string
---@return {win: integer}
--- Open anchored chat positions as normal Neovim splits for IDE-style side panels.
local function open_split_window(window, position)
    local previous_win = vim.api.nvim_get_current_win()

    if position == "right" then
        vim.cmd("botright vertical split")
    elseif position == "top" then
        vim.cmd("topleft split")
    elseif position == "bottom" then
        vim.cmd("botright split")
    else
        vim.cmd("topleft vertical split")
    end

    local win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, M.buf)

    apply_window_geometry(win, window, position)

    if window.enter == false and vim.api.nvim_win_is_valid(previous_win) then
        vim.api.nvim_set_current_win(previous_win)
    end

    return { win = win }
end

---@param window CodexChatWindowConfig
---@param position string
---@param maps CodexChatKeymapsConfig|false
---@return any
--- Open the chat surface, using splits for anchored positions and floats only on request.
local function open_chat_window(window, position, maps)
    if position ~= "float" then
        return open_split_window(window, position)
    end

    local Snacks = snacks()
    if Snacks then
        return Snacks.win(snacks_window_options(window, position, maps))
    end

    local width = resolve_size(window.width, vim.o.columns, 0.3)
    local height = resolve_size(window.height, vim.o.lines - 4, 0.8)
    local geometry = fallback_geometry(window, width, height)
    local win = vim.api.nvim_open_win(M.buf, window.enter ~= false, {
        relative = "editor",
        row = geometry.row,
        col = geometry.col,
        width = geometry.width,
        height = geometry.height,
        border = window.border,
    })

    return { win = win }
end

--- Reapply chat geometry and buffer rendering after the editor grid changes size.
local function resize_chat_window()
    if not M.win or not M.win.win or not vim.api.nvim_win_is_valid(M.win.win) then
        return
    end

    local window = config.get().chat_window
    local position = normalized_position(window.position)
    apply_window_geometry(M.win.win, window, position)
    M.refresh()
end

---@param maps CodexChatKeymapsConfig|false
local function apply_buffer_keymaps(maps)
    if maps == false then
        return
    end

    if maps.close then
        -- Register a normal-mode key to close the active chat window.
        vim.keymap.set("n", maps.close, function()
            M.close()
        end, { buffer = M.buf, nowait = true })
    end

    -- Map both normal and insert mode bindings for each send key.
    each_key(maps.send, function(lhs)
        -- Map send key to submit buffered prompt from normal mode.
        vim.keymap.set("n", lhs, function()
            M.submit_input()
        end, { buffer = M.buf, nowait = true })

        -- Map send key to submit prompt while still in insert mode.
        vim.keymap.set("i", lhs, function()
            M.submit_input()
        end, { buffer = M.buf, nowait = true })
    end)

    if maps.interrupt then
        -- Register an interrupt key while chat is focused.
        vim.keymap.set("n", maps.interrupt, function()
            interrupt()
        end, { buffer = M.buf, nowait = true })
    end

    vim.keymap.set({ "i", "n" }, "<ScrollWheelUp>", function()
        scroll_chat_viewport(-3)
    end, { buffer = M.buf, nowait = true })
    vim.keymap.set({ "i", "n" }, "<ScrollWheelDown>", function()
        scroll_chat_viewport(3)
    end, { buffer = M.buf, nowait = true })
    vim.keymap.set("i", "<C-y>", function()
        scroll_chat_viewport(-1)
    end, { buffer = M.buf, nowait = true })
    vim.keymap.set("i", "<C-e>", function()
        scroll_chat_viewport(1)
    end, { buffer = M.buf, nowait = true })
end

---@return {line:integer,min_col:integer,max_col:integer}|nil
--- Resolve start/end coordinates for the one-line input composer.
local function input_line_bounds()
    if not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then
        return nil
    end

    local line_count = vim.api.nvim_buf_line_count(M.buf)
    local line = math.max(line_count - 1, 1)
    local text = vim.api.nvim_buf_get_lines(M.buf, line - 1, line, false)[1] or ""
    local input = text:gsub("%s+$", "")
    local padding = (" "):rep(input_left_padding)
    if vim.startswith(input, padding) then
        input = input:sub(#padding + 1)
    end

    return {
        line = line,
        min_col = input_left_padding,
        max_col = math.max(input_left_padding + #input, input_left_padding),
    }
end

---@param win integer
---@return boolean
--- Check that the cached chat window still displays the chat buffer.
local function chat_window_shows_buffer(win)
    return M.buf ~= nil and vim.api.nvim_buf_is_valid(M.buf) and vim.api.nvim_win_get_buf(win) == M.buf
end

---@param win integer
---@param input string
---@param rendered_line_count integer
--- Move the cursor to the rendered composer line after resize/render races settle.
local function place_cursor_on_input_line(win, input, rendered_line_count)
    if not chat_window_shows_buffer(win) then
        return
    end

    local line_count = vim.api.nvim_buf_line_count(M.buf)
    local target_line = math.max(1, math.min(rendered_line_count - 1, line_count))
    local target_col = input_left_padding + #input
    pcall(vim.api.nvim_win_set_cursor, win, { target_line, target_col })
end

---@param win integer
---@return integer
---@return integer
local function visible_line_range(win)
    return unpack(vim.api.nvim_win_call(win, function()
        return { vim.fn.line("w0"), vim.fn.line("w$") }
    end))
end

---@return integer
---@return integer
local function input_box_bounds()
    local line_count = vim.api.nvim_buf_line_count(M.buf)
    return math.max(line_count - input_box_height + 1, 1), line_count
end

---@param win integer
---@param input_line integer
---@param input_bottom integer
--- Ask Neovim to place the input box lower border on the last visible row.
local function anchor_input_box_bottom(win, input_line, input_bottom)
    vim.api.nvim_win_call(win, function()
        vim.api.nvim_win_set_cursor(win, { input_bottom, 0 })
        vim.cmd("normal! zb")
        vim.api.nvim_win_set_cursor(win, { input_line, input_left_padding })
    end)
end

---@param delta integer
--- Scroll chat history without moving the insert cursor out of the composer.
scroll_chat_viewport = function(delta)
    if not M.win or not M.win.win or not vim.api.nvim_win_is_valid(M.win.win) then
        return
    end

    local next_topline = nil
    vim.api.nvim_win_call(M.win.win, function()
        local view = vim.fn.winsaveview()
        local height = vim.api.nvim_win_get_height(M.win.win)
        local input_bottom = select(2, input_box_bounds())
        local max_topline = math.max(input_bottom - height + 1, 1)
        view.topline = math.max(1, math.min(view.topline + delta, max_topline))
        next_topline = view.topline
        vim.fn.winrestview(view)
    end)
    move_cursor_to_input()
    if next_topline then
        vim.api.nvim_win_call(M.win.win, function()
            local view = vim.fn.winsaveview()
            view.topline = next_topline
            vim.fn.winrestview(view)
        end)
    end
    M.last_scroll_top = select(1, visible_line_range(M.win.win))
end

--- Keep downward scrolling from moving past the fully visible input box.
local function clamp_scroll_to_input()
    if M.scroll_locking then
        return
    end

    if not M.win or not M.win.win or not vim.api.nvim_win_is_valid(M.win.win) then
        return
    end

    M.scroll_locking = true
    local win = M.win.win
    if not chat_window_shows_buffer(win) then
        M.scroll_locking = false
        return
    end

    local top, bottom = visible_line_range(win)
    local input_bottom = select(2, input_box_bounds())
    local previous_top = M.last_scroll_top

    if previous_top and top < previous_top then
        M.last_scroll_top = top
        M.scroll_locking = false
        return
    end

    if previous_top and top > previous_top and bottom >= input_bottom then
        anchor_input_box_bottom(win, math.max(input_bottom - 1, 1), input_bottom)
        top = visible_line_range(win)
    end
    M.last_scroll_top = top
    M.scroll_locking = false
end

--- Keep the cursor constrained to the prompt input line during typing modes.
move_cursor_to_input = function()
    if M.cursor_locking then
        return
    end

    if not M.win or not M.win.win or not vim.api.nvim_win_is_valid(M.win.win) then
        return
    end
    if not chat_window_shows_buffer(M.win.win) then
        return
    end

    local bounds = input_line_bounds()
    if not bounds then
        return
    end

    local cursor = vim.api.nvim_win_get_cursor(M.win.win)
    local clamped_line = bounds.line
    local clamped_col = math.max(bounds.min_col, math.min(cursor[2], bounds.max_col))
    if cursor[1] == clamped_line and cursor[2] == clamped_col then
        return
    end

    M.cursor_locking = true
    vim.api.nvim_win_set_cursor(M.win.win, { clamped_line, clamped_col })
    M.cursor_locking = false
end

--- Keep the cursor constrained to the prompt input line during typing modes.
local function clamp_cursor_to_input()
    local mode = vim.api.nvim_get_mode().mode
    if mode ~= "i" and mode ~= "ic" and mode ~= "ix" then
        return
    end

    move_cursor_to_input()
end

--- Focus the chat composer and enter insert mode when the chat window is active.
local function enter_input_mode()
    if not M.win or not M.win.win or vim.api.nvim_get_current_win() ~= M.win.win then
        return
    end

    vim.schedule(function()
        if not M.win or not M.win.win or vim.api.nvim_get_current_win() ~= M.win.win then
            return
        end

        move_cursor_to_input()
        local mode = vim.api.nvim_get_mode().mode
        if mode ~= "i" and mode ~= "ic" and mode ~= "ix" then
            vim.cmd("startinsert")
        end
    end)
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
        return (line:sub(#padding + 1):gsub("%s+$", ""))
    end

    return (line:gsub("%s+$", ""))
end

---@param line integer|nil
---@return string|nil
--- Read prompt text from a specific rendered input line.
local function input_at_line(line)
    if not line or not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then
        return nil
    end

    local text = vim.api.nvim_buf_get_lines(M.buf, line - 1, line, false)[1]
    if not text then
        return nil
    end

    local padding = (" "):rep(input_left_padding)
    if vim.startswith(text, padding) then
        return (text:sub(#padding + 1):gsub("%s+$", ""))
    end

    return (text:gsub("%s+$", ""))
end

---@return integer|nil
local function window_height()
    if not M.win or not M.win.win or not vim.api.nvim_win_is_valid(M.win.win) then
        return nil
    end

    return vim.api.nvim_win_get_height(M.win.win)
end

---@return integer|nil
--- Return the current chat window width when the chat window is visible.
local function window_width()
    if not M.win or not M.win.win or not vim.api.nvim_win_is_valid(M.win.win) then
        return nil
    end

    return vim.api.nvim_win_get_width(M.win.win)
end

---@param line string
---@return string
--- Remove right-side padding before recalculating a highlighted row width.
local function trim_line_padding(line)
    local trimmed = line:gsub("%s+$", "")
    return trimmed
end

---@param line string
---@return string
--- Remove renderer-owned side margin before recalculating chrome for a fresh width.
local function trim_line_margin(line)
    local margin = (" "):rep(window_horizontal_margin)
    if margin ~= "" and vim.startswith(line, margin) then
        return line:sub(#margin + 1)
    end

    return line
end

---@param line string
---@param width integer
---@return string
--- Pad a rendered chrome line so highlighted rows keep a right-side margin.
local function pad_line_to_width(line, width)
    local target_width = math.max(width - window_horizontal_margin, 0)
    local content = trim_line_padding(line)
    local display_width = vim.fn.strdisplaywidth(content)
    if display_width >= target_width then
        return content
    end

    return content .. (" "):rep(target_width - display_width)
end

---@return "chat_footer"|false
local function status_mode()
    local status = config.get().chat_window.status
    if status == false then
        return false
    end

    return (status and status.mode) or "chat_footer"
end

---@param token_usage table|nil
---@return string
local function context_size(token_usage)
    if type(token_usage) ~= "table" then
        return "n/a"
    end

    local total = token_usage.total
        or token_usage.totalTokens
        or token_usage.total_tokens
        or token_usage.tokens
    if type(total) == "number" then
        return tostring(total)
    end

    local prompt = token_usage.promptTokens or token_usage.inputTokens or token_usage.input_tokens
    local completion = token_usage.completionTokens or token_usage.outputTokens or token_usage.output_tokens
    if type(prompt) == "number" or type(completion) == "number" then
        return tostring((prompt or 0) + (completion or 0))
    end

    return "n/a"
end

---@param value any
---@return any|nil
local function present_value(value)
    if value == nil or value == vim.NIL then
        return nil
    end

    return value
end

---@param value any
---@return string
local function display_value(value)
    value = present_value(value)
    if value == nil then
        return ""
    end

    if type(value) == "string" then
        return value
    end

    if type(value) == "number" or type(value) == "boolean" then
        return tostring(value)
    end

    return vim.inspect(value)
end

---@param value any
---@return string|nil
local function non_empty_text(value)
    local text = display_value(value)
    if text == "" then
        return nil
    end

    return text
end

---@param value any
---@return string[]
local function split_display_lines(value)
    return vim.split(display_value(value), "\n", { plain = true })
end

---@param current table|nil
---@return string
local function current_model(current)
    if not current then
        return "unknown"
    end

    local status = type(current.status) == "table" and current.status or nil
    local model = current.model
        or current.modelId
        or current.modelSlug
        or (status and (status.model or status.modelId))
    local model_text = non_empty_text(model)
    if model_text then
        return model_text
    end

    local turns = thread.current_turns(M.project_root)
    for turn_index = #turns, 1, -1 do
        for item_index = #(turns[turn_index].items or {}), 1, -1 do
            local item = turns[turn_index].items[item_index]
            model_text = item and non_empty_text(item.model) or nil
            if model_text then
                return model_text
            end
        end
    end

    return "unknown"
end

---@param current table|nil
---@return string
local function status_text(current)
    local cwd = M.project_root or project.current_project()
    local thread_id = current and current.id or thread.state.current_thread_id
    local usage = thread_id and thread.state.token_usage[thread_id] or nil
    return ("model: %s | cwd: %s | context: %s"):format(current_model(current), display_value(cwd), context_size(usage))
end

---@param lines string[]
---@param highlights table<integer, string|nil>
local function insert_top_padding(lines, highlights)
    for line = #lines, 1, -1 do
        highlights[line + 1] = highlights[line]
    end
    highlights[1] = nil
    table.insert(lines, 1, "")
end

---@param lines string[]
--- Give feed text a one-cell inset from the chat window edge.
local function apply_feed_text_margin(lines)
    local margin = (" "):rep(window_horizontal_margin)
    for index, line in ipairs(lines) do
        lines[index] = margin .. trim_line_margin(trim_line_padding(line))
    end
end

---@param lines string[]
---@param highlights table<integer, string|nil>
local function append_bottom_input(lines, highlights)
    local height = window_height()
    if height then
        local body_height = math.max(height - input_box_height, 0)
        while #lines < body_height do
            insert_top_padding(lines, highlights)
        end
    else
        table.insert(lines, "")
    end

    table.insert(lines, (" "):rep(window_width() or 0))
    table.insert(lines, (" "):rep(input_left_padding))
    table.insert(lines, (" "):rep(window_width() or 0))
end

---@param lines string[]
---@param highlights table<integer, string|nil>
--- Pad highlighted feed and input rows so their backgrounds stop before the right edge.
local function pad_chrome_lines(lines, highlights)
    local width = window_width()
    if not width then
        return
    end

    for line in pairs(highlights) do
        if line <= #lines then
            lines[line] = pad_line_to_width(lines[line], width)
        end
    end
end

---@param lines string[]
---@param highlights table<integer, string|nil>
---@param text string
---@param highlight? string
local function push_line(lines, highlights, text, highlight)
    for _, line in ipairs(vim.split(tostring(text or ""), "\n", { plain = true })) do
        local sanitized = line:gsub("\r$", "")
        table.insert(lines, sanitized)
        highlights[#lines] = highlight
    end
end

---@param lines string[]
---@param highlights table<integer, string|nil>
---@return string[]
---@return table<integer, string|nil>
local function sanitize_buffer_lines(lines, highlights)
    local sanitized_lines = {}
    local sanitized_highlights = {}

    for index, line in ipairs(lines) do
        local highlight = highlights[index]
        for _, segment in ipairs(vim.split(tostring(line or ""), "\n", { plain = true })) do
            local sanitized = segment:gsub("\r$", "")
            table.insert(sanitized_lines, sanitized)
            sanitized_highlights[#sanitized_lines] = highlight
        end
    end

    return sanitized_lines, sanitized_highlights
end

---@param lines string[]
--- Remember the last protected chat render so history edits can be reverted.
local function remember_protected_render(lines)
    M.protected_lines = vim.deepcopy(lines)
    M.input_line = math.max(#lines - 1, 1)
end

---@return boolean
--- Check whether anything outside the prompt text line changed.
local function protected_region_changed()
    if not M.protected_lines or not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then
        return false
    end

    local current = vim.api.nvim_buf_get_lines(M.buf, 0, -1, false)
    if #current ~= #M.protected_lines then
        return true
    end

    for index, line in ipairs(M.protected_lines) do
        if index ~= M.input_line and current[index] ~= line then
            return true
        end
    end

    return false
end

local apply_input_highlights

---@param input string
---@return string
--- Render the editable prompt text back into the fixed input-box row.
local function input_box_line(input)
    local text = (" "):rep(input_left_padding) .. input
    local width = window_width()
    if not width then
        return text
    end

    local display_width = vim.fn.strdisplaywidth(text)
    if display_width >= width then
        return text
    end

    return text .. (" "):rep(width - display_width)
end

---@param input string
--- Keep user edits inside the prompt row without letting them reshape the box.
local function normalize_input_line(input)
    if not M.buf or not M.input_line or not vim.api.nvim_buf_is_valid(M.buf) then
        return
    end

    local desired = input_box_line(input)
    local current = vim.api.nvim_buf_get_lines(M.buf, M.input_line - 1, M.input_line, false)[1]
    if current == desired then
        return
    end

    M.rendering = true
    vim.api.nvim_buf_set_lines(M.buf, M.input_line - 1, M.input_line, false, { desired })
    M.rendering = false
end

--- Restore protected chat content when edits touch anything outside the input line.
local function restore_protected_regions()
    if M.rendering then
        return
    end

    local input = input_at_line(M.input_line) or current_input()
    if protected_region_changed() then
        M.refresh(input)
        return
    end

    normalize_input_line(input)
    apply_input_highlights(input)
    clamp_cursor_to_input()
    if M.protected_lines and M.input_line then
        M.protected_lines[M.input_line] = vim.api.nvim_buf_get_lines(M.buf, M.input_line - 1, M.input_line, false)[1]
    end
end

---@param item table
---@return string
local function item_title(item)
    local status = non_empty_text(item.status) or "unknown"

    if item.type == "plan" then
        return "Plan"
    end

    if item.type == "reasoning" then
        return "Reasoning"
    end

    if item.type == "commandExecution" then
        return ("Command [%s]"):format(status)
    end

    if item.type == "fileChange" then
        return ("File change [%s]"):format(status)
    end

    if item.type == "mcpToolCall" then
        return ("MCP tool [%s]"):format(status)
    end

    if item.type == "dynamicToolCall" then
        return ("Tool [%s]"):format(status)
    end

    if item.type == "collabAgentToolCall" then
        return ("Agent tool [%s]"):format(status)
    end

    if item.type == "webSearch" then
        return "Web search"
    end

    if item.type == "imageView" then
        return "Image viewed"
    end

    if item.type == "imageGeneration" then
        return ("Image generation [%s]"):format(status)
    end

    if item.type == "enteredReviewMode" then
        return "Entered review mode"
    end

    if item.type == "exitedReviewMode" then
        return "Exited review mode"
    end

    if item.type == "contextCompaction" then
        return "Context compacted"
    end

    if item.type == "hookPrompt" then
        return "Hook prompt"
    end

    return non_empty_text(item.type) or "Item"
end

---@param item table
---@return string[]
local function user_message_lines(item)
    local chunks = {}
    local content_items = type(item.content) == "table" and item.content or {}
    for _, content in ipairs(content_items) do
        if type(content) == "table" then
            local text = non_empty_text(content.text)
            local path = non_empty_text(content.path)
            if text then
                table.insert(chunks, text)
            elseif path then
                table.insert(chunks, ("@%s"):format(path))
            end
        else
            local text = non_empty_text(content)
            if text then
                table.insert(chunks, text)
            end
        end
    end

    local text = table.concat(chunks, " ")
    if text == "" then
        return { "(empty message)" }
    end

    return vim.split(text, "\n", { plain = true })
end

---@param item table
---@return string[]
local function boxed_item_lines(item)
    if item.type == "plan" then
        return split_display_lines(item.text)
    end

    if item.type == "reasoning" then
        local content = present_value(item.summary) or present_value(item.content)
        if type(content) == "string" then
            return split_display_lines(content)
        end
        if type(content) ~= "table" then
            local text = non_empty_text(content)
            return text and { text } or { "No reasoning summary yet." }
        end

        local lines = {}
        for _, entry in ipairs(content) do
            local text = non_empty_text(entry)
            if text then
                table.insert(lines, text)
            end
        end
        if #lines == 0 then
            return { "No reasoning summary yet." }
        end
        return lines
    end

    if item.type == "commandExecution" then
        local lines = { display_value(item.command) }
        local cwd = non_empty_text(item.cwd)
        if cwd then
            table.insert(lines, ("cwd: %s"):format(cwd))
        end
        local exit_code = present_value(item.exitCode)
        if exit_code ~= nil then
            table.insert(lines, ("exit: %s"):format(display_value(exit_code)))
        end
        local output = non_empty_text(item.aggregatedOutput)
        if output then
            vim.list_extend(lines, split_display_lines(output))
        end
        return lines
    end

    if item.type == "fileChange" then
        local changes = type(item.changes) == "table" and item.changes or {}
        return { ("%d file update(s)"):format(#changes) }
    end

    if item.type == "mcpToolCall" then
        local result = present_value(item.error)
        if result == nil then
            result = item.result
        end
        return {
            ("%s/%s"):format(
                non_empty_text(item.server) or "server",
                non_empty_text(item.tool) or "tool"
            ),
            display_value(item.arguments),
            display_value(result),
        }
    end

    if item.type == "dynamicToolCall" then
        local namespace = non_empty_text(item.namespace)
        return {
            ("%s%s"):format(
                namespace and (namespace .. "/") or "",
                non_empty_text(item.tool) or "tool"
            ),
            display_value(item.arguments),
        }
    end

    if item.type == "collabAgentToolCall" then
        local model = non_empty_text(item.model)
        return {
            non_empty_text(item.tool) or "agent tool",
            display_value(item.prompt),
            model and ("model: %s"):format(model) or "",
        }
    end

    if item.type == "webSearch" then
        return { display_value(item.query) }
    end

    if item.type == "imageView" then
        return { display_value(item.path) }
    end

    if item.type == "imageGeneration" then
        return {
            display_value(present_value(item.savedPath) or item.result),
            display_value(item.revisedPrompt),
        }
    end

    if item.type == "enteredReviewMode" or item.type == "exitedReviewMode" then
        return { display_value(item.review) }
    end

    if item.type == "contextCompaction" then
        return { "Older context was compacted." }
    end

    if item.type == "hookPrompt" then
        local lines = {}
        local fragments = type(item.fragments) == "table" and item.fragments or {}
        for _, fragment in ipairs(fragments) do
            table.insert(lines, display_value(fragment))
        end
        return lines
    end

    return { display_value(item.id) }
end

---@param lines string[]
---@param highlights table<integer, string|nil>
---@param title string|nil
---@param content string[]
---@param highlight string
---@param title_highlight? string
---@param content_highlight? string
---@param left_padding integer
---@param inner_padding integer
--- Append a highlighted block while preserving the caller's Markdown/plain-text padding choice.
local function push_box_with_padding(
    lines,
    highlights,
    title,
    content,
    highlight,
    title_highlight,
    content_highlight,
    left_padding,
    inner_padding
)
    local left = (" "):rep(left_padding)
    local inner = (" "):rep(inner_padding)
    push_line(lines, highlights, left, highlight)
    if title and title ~= "" then
        push_line(lines, highlights, ("%s%s"):format(left, title), title_highlight or highlight)
    end
    for _, line in ipairs(content) do
        push_line(lines, highlights, ("%s%s"):format(inner, line), content_highlight or highlight)
    end
    push_line(lines, highlights, left, highlight)
end

---@param lines string[]
---@param highlights table<integer, string|nil>
---@param title string|nil
---@param content string[]
---@param highlight string
---@param title_highlight? string
---@param content_highlight? string
--- Append a boxed item whose content still participates in Markdown rendering.
local function push_markdown_box(lines, highlights, title, content, highlight, title_highlight, content_highlight)
    push_box_with_padding(
        lines,
        highlights,
        title,
        content,
        highlight,
        title_highlight,
        content_highlight,
        markdown_block_left_padding,
        markdown_block_inner_padding
    )
end

---@param lines string[]
---@param highlights table<integer, string|nil>
---@param content string[]
--- Append a user message as plain text by using Markdown's indented-code region.
local function push_plain_user_box(lines, highlights, content)
    push_box_with_padding(
        lines,
        highlights,
        nil,
        content,
        "CodexChatUserMessage",
        "CodexChatUserMessageTitle",
        nil,
        user_block_left_padding,
        user_block_inner_padding
    )
end

---@param lines string[]
---@param highlights table<integer, string|nil>
local function apply_feed_highlights(lines, highlights)
    if not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then
        return
    end

    vim.api.nvim_buf_clear_namespace(M.buf, feed_namespace, 0, -1)
    for line, highlight in pairs(highlights) do
        if highlight and line <= #lines then
            vim.api.nvim_buf_set_extmark(
                M.buf,
                feed_namespace,
                line - 1,
                window_horizontal_margin,
                {
                    hl_group = highlight,
                    hl_eol = true,
                    end_col = math.max(#lines[line], window_horizontal_margin),
                }
            )
        end
    end
end

---@param input string
apply_input_highlights = function(input)
    if not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then
        return
    end

    vim.api.nvim_buf_clear_namespace(M.buf, input_namespace, 0, -1)

    local line_count = vim.api.nvim_buf_line_count(M.buf)
    local start_line = math.max(line_count - input_box_height, 0)
    for line = start_line, line_count - 1 do
        local text = vim.api.nvim_buf_get_lines(M.buf, line, line + 1, false)[1] or ""
        vim.api.nvim_buf_set_extmark(
            M.buf,
            input_namespace,
            line,
            0,
            {
                hl_group = "CodexChatInput",
                hl_eol = true,
                end_col = math.max(#text, 0),
            }
        )
    end

    if input ~= "" then
        vim.api.nvim_buf_set_extmark(M.buf, input_namespace, start_line + 1, input_left_padding, {
            hl_group = "CodexChatInputText",
            end_col = input_left_padding + #input,
        })
        return
    end

    local placeholder = config.get().chat_window.input_placeholder or ""
    if placeholder == "" then
        return
    end

    local text = vim.api.nvim_buf_get_lines(M.buf, start_line + 1, start_line + 2, false)[1] or ""
    local extmark_col = math.max(0, math.min(input_left_padding, #text))
    vim.api.nvim_buf_set_extmark(M.buf, input_namespace, start_line + 1, extmark_col, {
        virt_text = { { placeholder, "CodexChatInputPlaceholder" } },
        virt_text_pos = "overlay",
        hl_mode = "combine",
    })
end

---@param item table
---@param lines string[]
---@param highlights table<integer, string|nil>
local function format_item(item, lines, highlights)
    if item.type == "userMessage" then
        push_plain_user_box(lines, highlights, user_message_lines(item))
        return
    end

    if item.type == "agentMessage" then
        local agent_lines = split_display_lines(item.text)
        for _, line in ipairs(agent_lines) do
            push_line(lines, highlights, line)
        end
        return
    end

    local content_highlight = boxed_item_types[item.type] and "CodexChatItem" or "CodexChatItemMuted"
    push_markdown_box(
        lines,
        highlights,
        item_title(item),
        boxed_item_lines(item),
        "CodexChatItem",
        "CodexChatItemTitle",
        content_highlight
    )
end

---@param item table
---@return table
local function tui_entry_for_item(item)
    if item.type == "userMessage" then
        return {
            id = display_value(item.id),
            kind = "message",
            role = "user",
            text = table.concat(user_message_lines(item), "\n"),
            streaming = false,
        }
    end

    if item.type == "agentMessage" then
        return {
            id = display_value(item.id),
            kind = "message",
            role = "assistant",
            text = display_value(item.text),
            streaming = false,
        }
    end

    return {
        id = display_value(item.id),
        kind = boxed_item_types[item.type] and "activity" or "notice",
        title = item_title(item),
        status = non_empty_text(item.status),
        text = table.concat(boxed_item_lines(item), "\n"),
        streaming = false,
    }
end

---@return table[]
local function tui_entries()
    local entries = {}
    local current = thread.current_thread(M.project_root)

    if current then
        local status = present_value(current.status)
        local status_label = nil
        if type(status) == "table" then
            status_label = non_empty_text(status.type) or vim.inspect(status)
        else
            status_label = non_empty_text(status)
        end

        table.insert(entries, {
            id = "thread-" .. display_value(current.id),
            kind = "divider",
            title = non_empty_text(current.name) or non_empty_text(current.preview) or display_value(current.id),
            status = status_label,
            text = "",
            streaming = false,
        })

        for _, turn in ipairs(thread.current_turns(M.project_root)) do
            for _, item in ipairs(turn.items or {}) do
                if non_empty_text(item.id) then
                    table.insert(entries, tui_entry_for_item(item))
                end
            end
        end
    else
        local message = "Preparing thread..."
        if M.bootstrap_error then
            message = ("Thread bootstrap failed: %s"):format(M.bootstrap_error)
        end

        table.insert(entries, {
            id = "bootstrap",
            kind = "notice",
            role = "system",
            title = "Codex IDE",
            text = message,
            streaming = M.bootstrapping,
        })
    end

    for index, warning in ipairs(thread.state.warnings) do
        table.insert(entries, {
            id = "warning-" .. index,
            kind = "notice",
            role = "system",
            title = "Warning",
            text = display_value(warning),
            streaming = false,
        })
    end

    for index, err in ipairs(thread.state.errors) do
        table.insert(entries, {
            id = "error-" .. index,
            kind = "notice",
            role = "system",
            title = "Error",
            text = type(err) == "table" and (non_empty_text(err.message) or display_value(err))
                or display_value(err),
            streaming = false,
        })
    end

    return entries
end

---@return table
local function tui_status()
    local current = thread.current_thread(M.project_root)
    local thread_id = current and current.id or thread.state.current_thread_id
    local usage = thread_id and thread.state.token_usage[thread_id] or nil
    local run_state = "idle"
    if M.bootstrap_error then
        run_state = "error"
    elseif M.bootstrapping then
        run_state = "preparing"
    elseif thread.state.current_turn_id then
        run_state = "running"
    end

    return {
        provider = "codex",
        mode = "chat",
        state = run_state,
        model = current_model(current),
        safety = "app-server",
        context = context_size(usage),
        project = vim.fn.fnamemodify(M.project_root or project.current_project() or "", ":t"),
    }
end

---@return table
local function tui_composer()
    local current = thread.current_thread(M.project_root)
    return {
        enabled = current ~= nil and not M.bootstrapping,
        placeholder = config.get().chat_window.input_placeholder or "Message Codex",
        mode = "send",
        modes = { "send", "steer", "queue" },
    }
end

---@param project_root string|nil
---@return table[]
local function tui_completions(project_root)
    project_root = project_root or project.current_project()
    if M.completion_project_root ~= project_root then
        local items = {}
        for _, file in ipairs(context.project_files(project_root)) do
            table.insert(items, {
                label = file.path,
                detail = "file",
                insert_text = file.path,
                value = {
                    type = "file",
                    path = file.path,
                },
            })
        end
        M.completion_project_root = project_root
        M.completion_items = items
    end

    return M.completion_items or {}
end

---@return table
local function tui_reset_payload()
    return {
        entries = tui_entries(),
        status = tui_status(),
        composer = tui_composer(),
        queue = {},
        completions = tui_completions(M.project_root),
    }
end

---@return boolean
local function tui_is_running()
    return M.bridge ~= nil
        and M.terminal_job_id ~= nil
        and M.buf ~= nil
        and vim.api.nvim_buf_is_valid(M.buf)
end

---@param entries table[]
---@return table<string, table>
---@return string[]
local function index_tui_entries(entries)
    local by_id = {}
    local order = {}
    for _, entry in ipairs(entries) do
        if entry.id then
            by_id[entry.id] = entry
            table.insert(order, entry.id)
        end
    end
    return by_id, order
end

---@param prefix string[]
---@param values string[]
---@return boolean
local function starts_with_order(prefix, values)
    if #prefix > #values then
        return false
    end

    for index, value in ipairs(prefix) do
        if values[index] ~= value then
            return false
        end
    end

    return true
end

---@param current table
---@param previous table
local function patch_tui_entries(current, previous)
    local current_by_id, current_order = index_tui_entries(current.entries)
    local previous_by_id, previous_order = index_tui_entries(previous.entries)

    if not starts_with_order(previous_order, current_order) then
        M.bridge:send("reset", current)
        return
    end

    for id in pairs(previous_by_id) do
        if not current_by_id[id] then
            M.bridge:send("reset", current)
            return
        end
    end

    for _, entry in ipairs(current.entries) do
        local previous_entry = previous_by_id[entry.id]
        if not previous_entry then
            M.bridge:send("entry_append", entry)
        elseif not vim.deep_equal(entry, previous_entry) then
            if
                previous_entry.kind ~= entry.kind
                or previous_entry.role ~= entry.role
                or (previous_entry.title and not entry.title)
                or (previous_entry.status and not entry.status)
            then
                M.bridge:send("reset", current)
                return
            end

            M.bridge:send("entry_patch", {
                id = entry.id,
                title = entry.title,
                status = entry.status,
                text = entry.text,
                streaming = entry.streaming,
            })
        end
    end
end

---@param force_reset? boolean
local function refresh_tui(force_reset)
    if M.bridge then
        local payload = tui_reset_payload()
        if force_reset or not M.tui_snapshot then
            M.bridge:send("reset", payload)
        else
            patch_tui_entries(payload, M.tui_snapshot)
            if not vim.deep_equal(payload.status, M.tui_snapshot.status) then
                M.bridge:send("status_set", payload.status)
            end
            if not vim.deep_equal(payload.composer, M.tui_snapshot.composer) then
                M.bridge:send("composer_set", payload.composer)
            end
            if not vim.deep_equal(payload.completions, M.tui_snapshot.completions) then
                M.bridge:send("completions_set", payload.completions)
            end
            if not vim.deep_equal(payload.queue, M.tui_snapshot.queue) then
                M.bridge:send("queue_set", payload.queue)
            end
        end
        M.tui_snapshot = vim.deepcopy(payload)
    end
end

---@return string[]
---@return string[]
--- Build chat feed lines and highlight map from current thread state.
function M.render_lines()
    local lines = {}
    local highlights = {}
    local current = thread.current_thread(M.project_root)

    if current then
        table.insert(
            lines,
            ("Thread: %s"):format(
                non_empty_text(current.name) or non_empty_text(current.preview) or display_value(current.id)
            )
        )
        local status = type(current.status) == "table" and non_empty_text(current.status.type)
            or non_empty_text(current.status)
        table.insert(lines, ("Status: %s"):format(status or "unknown"))
        if status_mode() == "chat_footer" then
            table.insert(lines, status_text(current))
        end
        table.insert(lines, "")

        for _, turn in ipairs(thread.current_turns(M.project_root)) do
            for _, item in ipairs(turn.items or {}) do
                format_item(item, lines, highlights)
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
    else
        local status = "Preparing thread..."
        if M.bootstrap_error then
            status = ("Thread bootstrap failed: %s"):format(M.bootstrap_error)
        end
        lines = {
            "Codex IDE",
            "",
            status,
        }
    end

    apply_feed_text_margin(lines)
    append_bottom_input(lines, highlights)
    M.line_highlights = highlights

    return lines
end

---@param input_override? string
--- Rebuild the chat buffer and reposition cursor/input highlights.
function M.refresh(input_override)
    if M.bridge then
        refresh_tui()
        return
    end

    if not M.buf or not vim.api.nvim_buf_is_valid(M.buf) then
        return
    end

    local input = input_override or current_input()
    local lines = M.render_lines()
    lines[math.max(#lines - 1, 1)] = input_box_line(input)
    lines, M.line_highlights = sanitize_buffer_lines(lines, M.line_highlights)
    pad_chrome_lines(lines, M.line_highlights)

    M.rendering = true
    vim.bo[M.buf].modifiable = true
    vim.api.nvim_buf_set_lines(M.buf, 0, -1, false, lines)
    remember_protected_render(lines)
    apply_feed_highlights(lines, M.line_highlights)
    apply_input_highlights(input)
    M.rendering = false

    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        apply_chat_window_options(M.win.win)
        place_cursor_on_input_line(M.win.win, input, #lines)
        clamp_scroll_to_input()
    end
end

--- Hide the visible chat window while keeping the backing buffer/process alive.
function M.hide()
    if not M.win or not M.win.win or not vim.api.nvim_win_is_valid(M.win.win) then
        M.win = nil
        return
    end

    local ok = pcall(vim.api.nvim_win_hide, M.win.win)
    if ok then
        M.win = nil
    end
end

--- Close visible chat window and clear cached window handle.
function M.close()
    if M.bridge then
        M.bridge:close()
        M.bridge = nil
    end
    if M.terminal_job_id then
        pcall(vim.fn.jobstop, M.terminal_job_id)
        M.terminal_job_id = nil
    end
    if M.scroll_autocmd then
        pcall(vim.api.nvim_del_autocmd, M.scroll_autocmd)
        M.scroll_autocmd = nil
    end
    if M.edit_autocmd then
        pcall(vim.api.nvim_del_autocmd, M.edit_autocmd)
        M.edit_autocmd = nil
    end
    if M.resize_autocmd then
        pcall(vim.api.nvim_del_autocmd, M.resize_autocmd)
        M.resize_autocmd = nil
    end
    if M.style_autocmd then
        pcall(vim.api.nvim_del_autocmd, M.style_autocmd)
        M.style_autocmd = nil
    end
    M.last_scroll_top = nil
    M.protected_lines = nil
    M.input_line = nil
    M.tui_snapshot = nil

    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        vim.api.nvim_win_close(M.win.win, true)
    end

    M.win = nil
    if M.buf and vim.api.nvim_buf_is_valid(M.buf) then
        pcall(vim.api.nvim_buf_delete, M.buf, { force = true })
    end
    M.buf = nil
end

--- Submit the visible prompt line as user input and refresh the UI.
function M.submit_input()
    local input = vim.trim(current_input())
    if input == "" then
        return
    end

    if not thread.current_thread(M.project_root) then
        vim.notify("Codex thread is not ready yet", vim.log.levels.WARN, { title = "codex-ide.nvim" })
        M.refresh()
        return
    end

    local last_line = vim.api.nvim_buf_line_count(M.buf)
    vim.api.nvim_buf_set_lines(M.buf, last_line - 2, last_line - 1, false, { input_box_line("") })
    M.send(input)
    M.refresh()
end

--- Toggle the chat window open/closed.
function M.toggle()
    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        M.hide()
        return
    end

    M.open()
end

---@param prompt? string
function M.send(prompt)
    -- Send an explicit or resolved prompt as a turn request.
    local function do_send(value)
        if not value or value == "" then
            return
        end

        if not thread.current_thread(M.project_root) then
            vim.notify("Codex thread is not ready yet", vim.log.levels.WARN, { title = "codex-ide.nvim" })
            return
        end

        local input = value
        local ok, expanded = pcall(context.prompt_file_reference_items, {
            prompt = value,
            project_root = M.project_root,
        })
        if not ok then
            vim.notify(expanded, vim.log.levels.ERROR, { title = "codex-ide.nvim" })
            return
        end
        if expanded and expanded.items and #expanded.items > 0 then
            input = expanded.items
        end

        -- Forward prompt string into thread state and report RPC failures.
        thread.start_turn(input, { project_root = M.project_root }, function(err)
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

---@param event table
local function handle_tui_event(event)
    local kind = event.kind
    local payload = event.payload or {}

    if kind == "hello" then
        refresh_tui(true)
        return
    end

    if kind == "submit" then
        M.send(payload.text)
        return
    end

    if kind == "interrupt" then
        interrupt()
        return
    end

    if kind == "close" then
        M.close()
        return
    end

    if kind == "steer" or kind == "queue_add" then
        M.bridge:send("notice", {
            message = ("%s is not wired in the Codex Lua adapter yet."):format(kind),
        })
    end
end

---@return string[]
local function tui_command()
    return config.get().tui_cmd
end

---@param project_root string
---@return boolean
local function open_tui(project_root)
    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        if M.bridge and M.terminal_job_id then
            vim.api.nvim_set_current_win(M.win.win)
            refresh_tui()
            return true
        end

        pcall(vim.api.nvim_win_close, M.win.win, true)
        M.win = nil
        M.tui_snapshot = nil
    end

    if tui_is_running() then
        local maps = chat_keymaps()
        local window = config.get().chat_window
        local position = normalized_position(window.position)
        M.win = open_chat_window(window, position, maps)
        if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
            apply_window_geometry(M.win.win, window, position)
            apply_chat_window_options(M.win.win)
        end
        if window.enter ~= false then
            vim.cmd("startinsert")
        end
        refresh_tui()
        return true
    end

    local bridge = TuiBridge.new({ on_event = handle_tui_event })
    local bridge_err = bridge:start()
    if bridge_err then
        vim.notify(bridge_err, vim.log.levels.ERROR, { title = "codex-ide.nvim" })
        return false
    end

    M.bridge = bridge
    M.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[M.buf].bufhidden = "hide"
    vim.bo[M.buf].filetype = "codex-ide-tui"

    local maps = chat_keymaps()
    local window = config.get().chat_window
    local position = normalized_position(window.position)
    M.win = open_chat_window(window, position, maps)

    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        apply_window_geometry(M.win.win, window, position)
        vim.wo[M.win.win].number = false
        vim.wo[M.win.win].relativenumber = false
        vim.wo[M.win.win].foldcolumn = "0"
        vim.wo[M.win.win].statuscolumn = ""
    end

    local command = tui_command()
    if type(command) ~= "table" or #command == 0 then
        bridge:close()
        M.bridge = nil
        vim.notify("codex-ide.nvim tui_cmd must be a non-empty command list", vim.log.levels.ERROR, {
            title = "codex-ide.nvim",
        })
        return false
    end

    local env = {
        CODEX_IDE_BRIDGE_HOST = "127.0.0.1",
        CODEX_IDE_BRIDGE_PORT = tostring(bridge.port),
    }

    local previous_win = vim.api.nvim_get_current_win()
    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        vim.api.nvim_set_current_win(M.win.win)
    end

    M.terminal_job_id = vim.fn.termopen(command, {
        env = env,
        cwd = plugin_root,
        on_exit = function(_, code)
            vim.schedule(function()
                if M.bridge then
                    M.bridge:close()
                    M.bridge = nil
                end
                M.terminal_job_id = nil
                M.tui_snapshot = nil
                if code ~= 0 then
                    vim.notify(("Codex TUI exited with code %s"):format(code), vim.log.levels.WARN, {
                        title = "codex-ide.nvim",
                    })
                end
            end)
        end,
    })

    if window.enter == false and vim.api.nvim_win_is_valid(previous_win) then
        vim.api.nvim_set_current_win(previous_win)
    end

    if M.terminal_job_id <= 0 then
        bridge:close()
        M.bridge = nil
        vim.notify("failed to start Codex TUI terminal job", vim.log.levels.ERROR, { title = "codex-ide.nvim" })
        return false
    end

    if window.enter ~= false then
        vim.cmd("startinsert")
    end
    refresh_tui(true)

    if not thread.current_thread(project_root) and not M.bootstrapping then
        M._bootstrap_thread(project_root)
    elseif thread.current_thread(project_root) then
        M._hydrate_current_thread(project_root)
    end

    return true
end

---@param project_root string
--- Load all turns for the selected thread so the chat buffer contains history.
function M._hydrate_current_thread(project_root)
    local current = thread.current_thread(project_root)
    if not current or not current.id or M.hydrating_thread_id == current.id then
        return
    end

    M.hydrating_thread_id = current.id
    thread.read_thread(current.id, { project_root = project_root }, function(err)
        if M.hydrating_thread_id == current.id then
            M.hydrating_thread_id = nil
        end
        if err then
            vim.notify(err.message or vim.inspect(err), vim.log.levels.WARN, { title = "codex-ide.nvim" })
            return
        end

        M.refresh()
    end)
end

--- Open the chat panel for the current project and bootstrap thread if needed.
function M.open()
    local project_root = project.current_project()
    M.project_root = project_root
    thread.set_current_project(project_root)

    local current = thread.current_thread(project_root)
    if not current then
        M.bootstrap_error = nil
    end

    if open_tui(project_root) then
        return
    end

    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        vim.api.nvim_set_current_win(M.win.win)
        local window = config.get().chat_window
        local position = normalized_position(window.position)
        apply_window_geometry(M.win.win, window, position)
        apply_chat_window_options(M.win.win)
        M.refresh()
        if not current and not M.bootstrapping then
            M._bootstrap_thread(project_root)
        elseif current then
            M._hydrate_current_thread(project_root)
        end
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
    hl.define(window.style)

    M.win = open_chat_window(window, position, maps)

    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        apply_window_style(M.win.win, window.style)
        apply_chat_window_options(M.win.win)

        vim.api.nvim_create_autocmd({ "CursorMovedI", "InsertEnter", "ModeChanged" }, {
            buffer = M.buf,
            -- Teleport insert-mode entry and movement back into the input box.
            callback = clamp_cursor_to_input,
        })
        vim.api.nvim_create_autocmd("WinEnter", {
            buffer = M.buf,
            -- Return focus directly to the composer when re-entering chat.
            callback = enter_input_mode,
        })

        if M.scroll_autocmd then
            pcall(vim.api.nvim_del_autocmd, M.scroll_autocmd)
        end
        M.scroll_autocmd = vim.api.nvim_create_autocmd("WinScrolled", {
            -- Snap the chat viewport back when scrolling exposes the full input box.
            callback = clamp_scroll_to_input,
        })
        if M.resize_autocmd then
            pcall(vim.api.nvim_del_autocmd, M.resize_autocmd)
        end
        M.resize_autocmd = vim.api.nvim_create_autocmd({ "VimResized", "WinResized" }, {
            -- Keep fractional chat dimensions aligned with editor and split resizing.
            callback = resize_chat_window,
        })
        M.edit_autocmd = vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
            buffer = M.buf,
            -- Revert edits outside the prompt input line.
            callback = restore_protected_regions,
        })
        if M.style_autocmd then
            pcall(vim.api.nvim_del_autocmd, M.style_autocmd)
        end
        M.style_autocmd = vim.api.nvim_create_autocmd("BufWinLeave", {
            buffer = M.buf,
            once = true,
            callback = function()
                local chat_win = M.win and M.win.win
                M.win = nil
                M.style_autocmd = nil
                vim.schedule(function()
                    if chat_win and vim.api.nvim_win_is_valid(chat_win) and vim.api.nvim_win_get_buf(chat_win) ~= M.buf then
                        reset_chat_window_style(chat_win)
                    end
                end)
            end,
        })
    end

    apply_buffer_keymaps(maps)

    M.refresh()

    if not current and not M.bootstrapping then
        M._bootstrap_thread(project_root)
    elseif current then
        M._hydrate_current_thread(project_root)
    end
end

--- Start or resume a project thread after the visible chat shell is open.
---@param project_root string
function M._bootstrap_thread(project_root)
    M.bootstrapping = true
    M.bootstrap_error = nil
    M.refresh()

    -- Resolve/create a thread asynchronously, then refresh the already-open shell.
    thread.ensure_chat_thread(project_root, function(err, result)
        M.bootstrapping = false
        if err then
            M.bootstrap_error = err.message or vim.inspect(err)
            vim.notify(M.bootstrap_error, vim.log.levels.ERROR, { title = "codex-ide.nvim" })
            M.refresh()
            return
        end

        if not (result and result.thread) and not thread.current_thread(project_root) then
            M.bootstrap_error = "Codex thread was not selected after bootstrap"
            vim.notify(M.bootstrap_error, vim.log.levels.ERROR, {
                title = "codex-ide.nvim",
            })
            M.refresh()
            return
        end

        M.bootstrap_error = nil
        M._hydrate_current_thread(project_root)
        M.refresh()
    end)
end

-- Keep render state synchronized when thread cache updates.
thread.on_change(function()
    M.refresh()
end)

return M
