local thread = require("codex_ide.thread")
local config = require("codex_ide.config")
local context = require("codex_ide.context")
local project = require("codex_ide.project")
local TuiBridge = require("codex_ide.ui.tui_bridge")

local source_path = debug.getinfo(1, "S").source:sub(2)
local plugin_root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(source_path))))
local refresh_tui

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
---@field win table|nil
---@field buf integer|nil
---@field project_root string|nil
---@field bootstrapping boolean
---@field bootstrap_error string|nil
---@field hydrating_thread_id string|nil
---@field bridge CodexTuiBridge|nil
---@field terminal_job_id integer|nil
---@field tui_snapshot table|nil
---@field completion_project_root string|nil
---@field completion_items table[]|nil
local M = {
    win = nil,
    buf = nil,
    project_root = nil,
    bootstrapping = false,
    bootstrap_error = nil,
    hydrating_thread_id = nil,
    bridge = nil,
    terminal_job_id = nil,
    tui_snapshot = nil,
    completion_project_root = nil,
    completion_items = nil,
}

thread.on_change(function()
    M.refresh()
end)

---@param position string|nil
---@return "left"|"right"|"top"|"bottom"|"float"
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
local function apply_terminal_window_options(win)
    if not vim.api.nvim_win_is_valid(win) then
        return
    end

    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].foldcolumn = "0"
    vim.wo[win].statuscolumn = ""
    vim.wo[win].winbar = " "
end

---@param callback? fun(err: table|nil)
local function interrupt(callback)
    thread.interrupt({ project_root = M.project_root }, function(err)
        if err then
            vim.notify(err.message or vim.inspect(err), vim.log.levels.WARN, { title = "codex-ide.nvim" })
        end

        if callback then
            callback(err)
        end
    end)
end

---@param window CodexChatWindowConfig
---@param position string
---@return {win: integer}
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
---@return table
local function open_chat_window(window, position)
    if position ~= "float" then
        return open_split_window(window, position)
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
        return #lines > 0 and lines or { "No reasoning summary yet." }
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
        thread = current and (non_empty_text(current.name) or non_empty_text(current.preview) or display_value(current.id)) or nil,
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
        intent = "send",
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

---@param thread_obj CodexThreadRecord
---@return string
local function tui_thread_label(thread_obj)
    return non_empty_text(thread_obj.name) or non_empty_text(thread_obj.id) or "Untitled thread"
end

---@param thread_obj CodexThreadRecord
---@return string|nil
local function tui_thread_description(thread_obj)
    return non_empty_text(thread_obj.preview)
        or non_empty_text(thread_obj.updatedAt)
        or non_empty_text(thread_obj.lastActivityAt)
        or non_empty_text(thread_obj.startedAt)
end

---@param thread_obj CodexThreadRecord
---@param is_current boolean
---@return string|nil
local function tui_thread_status(thread_obj, is_current)
    if is_current then
        return "current"
    end

    local status = present_value(thread_obj.status)
    if type(status) == "table" then
        return non_empty_text(status.type) or non_empty_text(status.state) or nil
    end

    return non_empty_text(status)
end

---@param items table[]
---@param seen table<string, boolean>
---@param thread_obj CodexThreadRecord|nil
---@param current_id string|nil
---@return boolean
local function append_tui_thread_picker_item(items, seen, thread_obj, current_id)
    local thread_id = thread_obj and non_empty_text(thread_obj.id) or nil
    if not thread_id or seen[thread_id] then
        return false
    end

    local is_current = current_id == thread_id
    table.insert(items, {
        label = tui_thread_label(thread_obj),
        description = tui_thread_description(thread_obj),
        status = tui_thread_status(thread_obj, is_current),
        value = {
            type = "thread",
            thread_id = thread_id,
        },
    })
    seen[thread_id] = true
    return is_current
end

---@param message string
local function send_tui_notice(message)
    if M.bridge then
        M.bridge:send("notice", { message = message })
    end
end

local function open_tui_thread_picker()
    local project_root = M.project_root or project.current_project()
    thread.set_current_project(project_root)
    thread.list_threads({ project_root = project_root }, function(err, result)
        if err then
            send_tui_notice(err.message or vim.inspect(err))
            return
        end

        local current = thread.current_thread(project_root)
        local current_id = current and non_empty_text(current.id) or nil
        local selected = 0
        local items = {}
        local seen = {}
        for _, thread_obj in ipairs(result.data or {}) do
            if append_tui_thread_picker_item(items, seen, thread_obj, current_id) then
                selected = #items - 1
            end
        end

        if append_tui_thread_picker_item(items, seen, current, current_id) then
            selected = #items - 1
        end

        if #items == 0 then
            send_tui_notice("No Codex threads found")
            return
        end

        if M.bridge then
            M.bridge:send("picker_open", {
                id = "threads",
                title = "threads",
                items = items,
                selected = selected,
            })
        end
    end)
end

---@param value table
local function resume_tui_thread(value)
    local thread_id = non_empty_text(value.thread_id or value.id)
    if not thread_id then
        send_tui_notice("Thread picker selection did not include a thread id")
        return
    end

    local project_root = M.project_root or project.current_project()
    thread.resume_thread(thread_id, { project_root = project_root }, function(resume_err)
        if resume_err then
            send_tui_notice(resume_err.message or vim.inspect(resume_err))
            return
        end

        thread.read_thread(thread_id, { project_root = project_root }, function(read_err)
            if read_err then
                send_tui_notice(read_err.message or vim.inspect(read_err))
                return
            end

            M.tui_snapshot = nil
            refresh_tui(true)
        end)
    end)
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

            local append_text = nil
            local text = entry.text
            if type(previous_entry.text) == "string" and type(entry.text) == "string" then
                local prefix = entry.text:sub(1, #previous_entry.text)
                if prefix == previous_entry.text then
                    append_text = entry.text:sub(#previous_entry.text + 1)
                    text = nil
                end
            end

            M.bridge:send("entry_patch", {
                id = entry.id,
                title = entry.title,
                status = entry.status,
                text = text,
                append_text = append_text,
                streaming = entry.streaming,
            })
        end
    end
end

---@param force_reset? boolean
function refresh_tui(force_reset)
    if not M.bridge then
        return
    end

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

--- Refresh the terminal TUI from current thread state.
function M.refresh()
    refresh_tui()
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

--- Close visible chat window, bridge, terminal job, and backing buffer.
function M.close()
    if M.bridge then
        M.bridge:close()
        M.bridge = nil
    end
    if M.terminal_job_id then
        pcall(vim.fn.jobstop, M.terminal_job_id)
        M.terminal_job_id = nil
    end
    M.tui_snapshot = nil

    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        pcall(vim.api.nvim_win_close, M.win.win, true)
    end

    M.win = nil
    if M.buf and vim.api.nvim_buf_is_valid(M.buf) then
        pcall(vim.api.nvim_buf_delete, M.buf, { force = true })
    end
    M.buf = nil
end

--- Toggle the chat window open/hidden.
function M.toggle()
    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        M.hide()
        return
    end

    M.open()
end

---@param prompt? string
function M.send(prompt)
    if not prompt or prompt == "" then
        return
    end

    if not thread.current_thread(M.project_root) then
        vim.notify("Codex thread is not ready yet", vim.log.levels.WARN, { title = "codex-ide.nvim" })
        return
    end

    local input = prompt
    local ok, expanded = pcall(context.prompt_file_reference_items, {
        prompt = prompt,
        project_root = M.project_root,
    })
    if not ok then
        vim.notify(expanded, vim.log.levels.ERROR, { title = "codex-ide.nvim" })
        return
    end
    if expanded and expanded.items and #expanded.items > 0 then
        input = expanded.items
    end

    thread.start_turn(input, { project_root = M.project_root }, function(err)
        if err then
            vim.notify(err.message or vim.inspect(err), vim.log.levels.ERROR, { title = "codex-ide.nvim" })
        end
    end)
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

    if kind == "action" then
        if payload.name == "thread_picker" then
            open_tui_thread_picker()
            return
        end

        send_tui_notice(("Unknown TUI action: %s"):format(display_value(payload.name)))
        return
    end

    if kind == "pick" then
        if payload.picker_id == "threads" then
            resume_tui_thread(payload.value or {})
            return
        end

        send_tui_notice(("Unknown TUI picker: %s"):format(display_value(payload.picker_id)))
        return
    end

    if kind == "close" then
        M.close()
        return
    end

    if kind == "steer" or kind == "queue_add" then
        send_tui_notice(("%s is not wired in the Codex Lua adapter yet."):format(kind))
    end
end

---@return string[]
local function tui_command()
    return config.get().tui_cmd
end

---@param command string[]
---@return string|nil
local function validate_tui_command(command)
    if type(command) ~= "table" or #command == 0 then
        return "codex-ide.nvim tui_cmd must be a non-empty command list"
    end

    return nil
end

---@param window CodexChatWindowConfig
---@param position string
local function reopen_running_tui(window, position)
    M.win = open_chat_window(window, position)
    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        apply_window_geometry(M.win.win, window, position)
        apply_terminal_window_options(M.win.win)
    end
    if window.enter ~= false then
        vim.cmd("startinsert")
    end
    refresh_tui()
end

---@param project_root string
---@return boolean
local function open_tui(project_root)
    local window = config.get().chat_window
    local position = normalized_position(window.position)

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
        reopen_running_tui(window, position)
        return true
    end

    local command = tui_command()
    local command_err = validate_tui_command(command)
    if command_err then
        vim.notify(command_err, vim.log.levels.ERROR, { title = "codex-ide.nvim" })
        return false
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

    M.win = open_chat_window(window, position)
    if M.win and M.win.win and vim.api.nvim_win_is_valid(M.win.win) then
        apply_window_geometry(M.win.win, window, position)
        apply_terminal_window_options(M.win.win)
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

--- Open the terminal TUI for the current project and bootstrap a thread if needed.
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
end

---@param project_root string
function M._bootstrap_thread(project_root)
    M.bootstrapping = true
    M.bootstrap_error = nil
    M.refresh()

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
        M.refresh()
        M._hydrate_current_thread(project_root)
    end)
end

return M
