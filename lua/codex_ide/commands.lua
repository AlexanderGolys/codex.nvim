local M = {}
local did_setup = false

--- Show a Vim notification for an error in one consistent style.
local function notify_error(err)
    vim.notify(err.message or vim.inspect(err), vim.log.levels.ERROR, { title = "codex-ide.nvim" })
end

--- Convert a global leader key string to a localleader alias for consistency.
---@param lhs string
---@return string|nil
local function localleader_alias(lhs)
    if type(lhs) ~= "string" then
        return nil
    end

    if not vim.startswith(lhs, "<leader>") then
        return nil
    end

    return "<localleader>" .. lhs:sub(#"<leader>" + 1)
end

---@param value any
---@return string|nil
--- Return a non-empty string field while ignoring JSON null/userdata values.
local function string_field(value)
    if type(value) ~= "string" or value == "" then
        return nil
    end

    return value
end

---@param item table
---@return string
--- Build the display label used for Codex thread picker rows.
local function thread_picker_label(item)
    return string_field(item.name)
        or string_field(item.preview)
        or string_field(item.id)
        or "Untitled thread"
end

---@param callback fun(): nil
local function with_context_error(callback)
    local ok, err = pcall(callback)
    if not ok then
        notify_error({ message = err })
    end
end

---@param prompt string
---@param project_root string
---@return CodexItemRecord[]
local function prompt_items(prompt, project_root)
    return require("codex_ide.context").prompt_file_reference_items({
        prompt = prompt,
        project_root = project_root,
    }).items
end

---@param root table
---@param project_root string
---@param items CodexItemRecord[]
---@param on_success fun(): nil
local function start_context_turn(root, project_root, items, on_success)
    root.thread().start_turn(items, { project_root = project_root }, function(err)
        if err then
            notify_error(err)
            return
        end

        root.chat().open()
        on_success()
    end)
end

--- Register plugin commands and keymaps once for user workflows.
---@param root table
function M.setup(root)
    if did_setup then
        return
    end

    did_setup = true

    -- Resolve project root at call time so commands follow buffer context.
    local function current_project_root()
        return require("codex_ide.project").current_project()
    end

    -- Start the app-server and report initialization result or error.
    vim.api.nvim_create_user_command("CodexStart", function()
        -- Surface startup failures in UI and print server identity on success.
        root.start(function(err, result)
            if err then
                vim.notify(err.message or vim.inspect(err), vim.log.levels.ERROR, { title = "codex-ide.nvim" })
                return
            end

            vim.notify(
                ("Codex app-server initialized: %s"):format(result.userAgent or "ok"),
                vim.log.levels.INFO,
                { title = "codex-ide.nvim" }
            )
        end)
    end, { desc = "Start and initialize the Codex app-server" })

    -- Stop the running app-server.
    vim.api.nvim_create_user_command("CodexStop", function()
        root.stop()
        vim.notify("Codex app-server stopped",
            vim.log.levels.INFO,
            { title = "codex-ide.nvim" })
    end, { desc = "Stop the Codex app-server" })

    -- Inspect the current app-server status in a popup log.
    vim.api.nvim_create_user_command("CodexStatus", function()
        vim.notify(vim.inspect(root.status()),
            vim.log.levels.INFO,
            { title = "codex-ide.nvim" })
    end, { desc = "Show Codex app-server client status" })

    -- Open a state snapshot panel for debugging app/client/chat state.
    vim.api.nvim_create_user_command("CodexDebug", function()
        root.debug().open(root)
    end, { desc = "Open the Codex debug state panel" })

    -- Open the raw thread history panel for deeper state inspection.
    vim.api.nvim_create_user_command("CodexDebugHistory", function()
        root.debug().open_history(root)
    end, { desc = "Open the Codex raw history panel" })

    -- Toggle the chat panel.
    vim.api.nvim_create_user_command("CodexToggle", function()
        root.chat().toggle()
    end, { desc = "Toggle the Codex chat surface" })

    -- Compatibility alias: open the chat without toggling it closed.
    vim.api.nvim_create_user_command("CodexChat", function()
        root.chat().open()
    end, { desc = "Open the Codex chat surface" })

    local keymaps = require("codex_ide.config").get().keymaps

    if keymaps ~= false and keymaps.toggle_chat then
        local mappings = { keymaps.toggle_chat }
        local alias = localleader_alias(keymaps.toggle_chat)
        if alias then
            table.insert(mappings, alias)
        end

        for _, lhs in ipairs(mappings) do
            vim.keymap.set("n", lhs, "<cmd>CodexToggle<CR>", { desc = "Toggle Codex chat", silent = true })
            vim.keymap.set("i", lhs, "<Esc><cmd>CodexToggle<CR>", { desc = "Toggle Codex chat", silent = true })
            vim.keymap.set("t", lhs, "<C-\\><C-n><cmd>CodexToggle<CR>", { desc = "Toggle Codex chat", silent = true })
        end
    end

    -- Create and select a new thread; optionally send initial text.
    vim.api.nvim_create_user_command("CodexNew", function(command)
        local project_root = current_project_root()
        root.thread().set_current_project(project_root)
        -- Start the new thread, report failure, then optionally seed the first turn.
        root.thread().start_thread({ project_root = project_root }, function(err)
            if err then
                notify_error(err)
                return
            end

            root.chat().open()
            if command.args and command.args ~= "" then
                with_context_error(function()
                    root.thread().start_turn(prompt_items(command.args, project_root), { project_root = project_root })
                end)
            end
        end)
    end, {
        nargs = "*",
        desc = "Start a new Codex thread, optionally with an initial prompt",
    })

    -- Send text to current thread, or open composer when no inline text is supplied.
    vim.api.nvim_create_user_command("CodexSend", function(command)
        local project_root = current_project_root()
        root.thread().set_current_project(project_root)
        if not command.args or command.args == "" then
            root.chat().open()
            root.chat().send()
            return
        end

        root.chat().open()
        -- Start the turn directly and surface errors.
        with_context_error(function()
            root.thread().start_turn(prompt_items(command.args, project_root), { project_root = project_root }, function(err)
                if err then
                    notify_error(err)
                end
            end)
        end)
    end, {
        nargs = "*",
        desc = "Send a prompt to the current Codex thread",
    })

    -- Attach the current file as text context and optionally add a prompt.
    vim.api.nvim_create_user_command("CodexAttachFile", function(command)
        with_context_error(function()
            local project_root = current_project_root()
            root.thread().set_current_project(project_root)
            local context = require("codex_ide.context").current_file_items({
                prompt = command.args,
            })

            start_context_turn(root, project_root, context.items, function()
                vim.notify(
                    ("Attached file: %s"):format(vim.fn.fnamemodify(context.path, ":~:.")),
                    vim.log.levels.INFO,
                    { title = "codex-ide.nvim" }
                )
            end)
        end)
    end, {
        nargs = "*",
        desc = "Attach the current file to Codex, optionally with a prompt",
    })

    -- Attach a line range as text context and optionally add a prompt.
    vim.api.nvim_create_user_command("CodexAttachSelection", function(command)
        with_context_error(function()
            local project_root = current_project_root()
            root.thread().set_current_project(project_root)
            local context = require("codex_ide.context").selection_items({
                prompt = command.args,
                range = {
                    start_line = command.line1,
                    end_line = command.line2,
                },
            })

            start_context_turn(root, project_root, context.items, function()
                vim.notify(
                    ("Attached selection: %s:%d-%d"):format(
                        vim.fn.fnamemodify(context.path, ":~:."),
                        context.start_line,
                        context.end_line
                    ),
                    vim.log.levels.INFO,
                    { title = "codex-ide.nvim" }
                )
            end)
        end)
    end, {
        nargs = "*",
        range = true,
        desc = "Attach the selected line range to Codex, optionally with a prompt",
    })

    -- Interrupt currently active turn for the active project context.
    vim.api.nvim_create_user_command("CodexInterrupt", function()
        -- Forward interrupt request and return errors directly.
        root.thread().interrupt({ project_root = current_project_root() }, function(err)
            if err then
                notify_error(err)
            end
        end)
    end, { desc = "Interrupt the active Codex turn" })

    -- List threads and resume one via picker selection.
    vim.api.nvim_create_user_command("CodexThreads", function()
        local project_root = current_project_root()
        root.thread().set_current_project(project_root)
        -- Fetch and present available threads for the current project context.
        root.thread().list_threads({ project_root = project_root }, function(err, result)
            if err then
                notify_error(err)
                return
            end

            local threads = result.data or {}
            if #threads == 0 then
                vim.notify("No Codex threads found", vim.log.levels.INFO, { title = "codex-ide.nvim" })
                return
            end

            vim.ui.select(threads, {
                prompt = "Codex threads",
                -- Render picker rows using preferred thread label fields.
                -- Render a stable thread label for picker rows.
                format_item = function(item)
                    return thread_picker_label(item)
                end,
                -- Resume the selected thread after explicit picker choice.
            }, function(item)
                if not item then
                    return
                end

                -- Resume chosen thread and open hydrated UI.
                -- Resume picked thread and read it into local state.
                -- Load the selected thread then open chat with current conversation loaded.
                root.thread().resume_thread(item.id, { project_root = project_root }, function(resume_err)
                    if resume_err then
                        notify_error(resume_err)
                        return
                    end

                    root.thread().read_thread(item.id, { project_root = project_root })
                    root.chat().open()
                end)
            end)
        end)
    end, { desc = "Pick and resume a Codex thread" })

    -- Read an existing thread id (or current thread) into local state + UI.
    vim.api.nvim_create_user_command("CodexRead", function(command)
        local project_root = current_project_root()
        root.thread().set_current_project(project_root)
        local current_state = root.thread().state.project_current[project_root] or {}
        local thread_id = command.args ~= "" and command.args or current_state.thread_id
        if not thread_id then
            notify_error({ message = "no thread id provided and no current thread is open" })
            return
        end

        -- Load full thread history and open chat on success.
        root.thread().read_thread(thread_id, { project_root = project_root }, function(err)
            if err then
                notify_error(err)
                return
            end

            root.chat().open()
        end)
    end, {
        nargs = "?",
        desc = "Read the current or specified Codex thread with turns",
    })
end

return M
