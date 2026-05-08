local M = {}
local did_setup = false

local function notify_error(err)
    vim.notify(err.message or vim.inspect(err), vim.log.levels.ERROR, { title = "codex-ide.nvim" })
end

---@param root table
function M.setup(root)
    if did_setup then
        return
    end

    did_setup = true

    vim.api.nvim_create_user_command("CodexStart", function()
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

    vim.api.nvim_create_user_command("CodexStop", function()
        root.stop()
        vim.notify("Codex app-server stopped", vim.log.levels.INFO, { title = "codex-ide.nvim" })
    end, { desc = "Stop the Codex app-server" })

    vim.api.nvim_create_user_command("CodexStatus", function()
        vim.notify(vim.inspect(root.status()), vim.log.levels.INFO, { title = "codex-ide.nvim" })
    end, { desc = "Show Codex app-server client status" })

    vim.api.nvim_create_user_command("CodexChat", function()
        root.chat().open()
    end, { desc = "Open the Codex chat surface" })

    local keymaps = require("codex_ide.config").get().keymaps
    if keymaps ~= false and keymaps.toggle_chat then
        vim.keymap.set("n", keymaps.toggle_chat, function()
            root.chat().toggle()
        end, { desc = "Toggle Codex chat" })
    end

    vim.api.nvim_create_user_command("CodexNew", function(command)
        root.thread().start_thread({}, function(err)
            if err then
                notify_error(err)
                return
            end

            root.chat().open()
            if command.args and command.args ~= "" then
                root.thread().start_turn(command.args)
            end
        end)
    end, {
        nargs = "*",
        desc = "Start a new Codex thread, optionally with an initial prompt",
    })

    vim.api.nvim_create_user_command("CodexSend", function(command)
        if not command.args or command.args == "" then
            root.chat().open()
            root.chat().send()
            return
        end

        root.chat().open()
        root.thread().start_turn(command.args, nil, function(err)
            if err then
                notify_error(err)
            end
        end)
    end, {
        nargs = "*",
        desc = "Send a prompt to the current Codex thread",
    })

    vim.api.nvim_create_user_command("CodexInterrupt", function()
        root.thread().interrupt(function(err)
            if err then
                notify_error(err)
            end
        end)
    end, { desc = "Interrupt the active Codex turn" })

    vim.api.nvim_create_user_command("CodexThreads", function()
        root.thread().list_threads({}, function(err, result)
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
                format_item = function(item)
                    return item.name or item.preview or item.id
                end,
            }, function(item)
                if not item then
                    return
                end

                root.thread().resume_thread(item.id, function(resume_err)
                    if resume_err then
                        notify_error(resume_err)
                        return
                    end

                    root.thread().read_thread(item.id)
                    root.chat().open()
                end)
            end)
        end)
    end, { desc = "Pick and resume a Codex thread" })

    vim.api.nvim_create_user_command("CodexRead", function(command)
        local thread_id = command.args ~= "" and command.args or root.thread().state.current_thread_id
        if not thread_id then
            notify_error({ message = "no thread id provided and no current thread is open" })
            return
        end

        root.thread().read_thread(thread_id, function(err)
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
