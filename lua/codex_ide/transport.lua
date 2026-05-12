local config = require("codex_ide.config")

---@class CodexIdeJsonRpcRequest
---@field jsonrpc? string
---@field id integer|string
---@field method string
---@field params? table

---@class CodexIdeJsonRpcResponse
---@field jsonrpc? string
---@field id integer|string
---@field result? any
---@field error? table

---@class CodexIdeTransport
---@field job_id integer|nil
---@field next_id integer
---@field pending table<integer|string, {resolve:function, reject:function}>
---@field notification_handlers table<string, function[]>
---@field request_handlers table<string, function>
---@field stdout_tail string
---@field stderr_tail string
local Transport = {}
Transport.__index = Transport
Transport.ASYNC = {}

---@return CodexIdeTransport
--- Create a fresh transport object with all protocol state initialized.
function Transport.new()
    return setmetatable({
        job_id = nil,
        next_id = 1,
        pending = {},
        notification_handlers = {},
        request_handlers = {},
        stdout_tail = "",
        stderr_tail = "",
    }, Transport)
end

---@return boolean
function Transport:is_running()
    return self.job_id ~= nil
end

---@param message string
---@param level? integer
--- Queue a user notification if notifications are enabled.
function Transport:_notify(message, level)
    if not config.get().notify then
        return
    end

    -- Dispatch to main thread because transport callbacks may originate from job events.
    vim.schedule(function()
        vim.notify(message, level or vim.log.levels.INFO, { title = "codex-ide.nvim" })
    end)
end

---@param callback fun()
--- Start the app-server job and route stdout/stderr/exit events into handlers.
function Transport:start(callback)
    if self.job_id then
        if callback then
            callback()
        end
        return
    end

    local opts = config.get()
    local command = vim.list_extend({ opts.codex_cmd }, opts.app_server_args)

    self.job_id = vim.fn.jobstart(command, {
        stdin = "pipe",
        stdout_buffered = false,
        stderr_buffered = false,
        -- Append and parse incremental stdout chunks into JSON-RPC lines.
        on_stdout = function(_, data)
            self:_on_stream_data("stdout", data)
        end,
        -- Surface stderr chunks as warning notifications.
        on_stderr = function(_, data)
            self:_on_stream_data("stderr", data)
        end,
        -- Convert process exit into pending-request failures and optional warning.
        on_exit = function(_, code)
            self:_on_exit(code)
        end,
    })

    if self.job_id <= 0 then
        local job_id = self.job_id
        self.job_id = nil
        error(("failed to start codex app-server: %s"):format(job_id))
    end

    if callback then
        callback()
    end
end

--- Stop the child app-server and reset the running state.
function Transport:stop()
    if not self.job_id then
        return
    end

    vim.fn.jobstop(self.job_id)
    self.job_id = nil
end

---@param method string
---@param handler function
function Transport:on_notification(method, handler)
    self.notification_handlers[method] = self.notification_handlers[method] or {}
    table.insert(self.notification_handlers[method], handler)
end

---@param method string
---@param handler fun(params: table, message: CodexIdeJsonRpcRequest, transport: CodexIdeTransport): any
function Transport:on_request(method, handler)
    self.request_handlers[method] = handler
end

---@param method string
--- Send a one-way request to the server; no reply is expected.
---@param params? table
function Transport:notify(method, params)
    self:_send({
        jsonrpc = "2.0",
        method = method,
        params = params or {},
    })
end

---@param method string
---@param params? table
---@param callback? fun(err: table|nil, result: any)
---@return integer|string
function Transport:request(method, params, callback)
    local id = self.next_id
    self.next_id = self.next_id + 1

    if callback then
        self.pending[id] = {
            -- Resolve pending request callbacks when a matching result arrives.
            resolve = function(result)
                callback(nil, result)
            end,
            -- Reject pending request callbacks when server returns an error.
            reject = function(err)
                callback(err, nil)
            end,
        }
    end

    self:_send({
        jsonrpc = "2.0",
        id = id,
        method = method,
        params = params or {},
    })

    return id
end

---@param id integer|string
---@param result? any
function Transport:respond(id, result)
    self:_send({
        jsonrpc = "2.0",
        id = id,
        result = result or {},
    })
end

---@param id integer|string
---@param code integer
---@param message string
function Transport:respond_error(id, code, message)
    self:_send({
        jsonrpc = "2.0",
        id = id,
        error = {
            code = code,
            message = message,
        },
    })
end

---@param message table
function Transport:_send(message)
    if not self.job_id then
        error("codex app-server is not running")
    end

    local encoded = vim.json.encode(message)
    vim.fn.chansend(self.job_id, encoded .. "\n")
end

---@param stream "stdout"|"stderr"
---@param data string[]
--- Parse streamed output fragments while preserving split-line continuity.
function Transport:_on_stream_data(stream, data)
    if not data or vim.tbl_isempty(data) then
        return
    end

    local tail_key = stream == "stdout" and "stdout_tail" or "stderr_tail"
    local chunks = data
    chunks[1] = self[tail_key] .. chunks[1]

    if chunks[#chunks] == "" then
        self[tail_key] = ""
        table.remove(chunks)
    else
        self[tail_key] = chunks[#chunks]
        table.remove(chunks)
    end

    for _, line in ipairs(chunks) do
        if line ~= "" then
            if stream == "stdout" then
                self:_handle_line(line)
            else
                self:_notify(line, vim.log.levels.WARN)
            end
        end
    end
end

---@param line string
function Transport:_handle_line(line)
    local ok, message = pcall(vim.json.decode, line)
    if not ok then
        self:_notify(("failed to decode app-server message: %s"):format(line), vim.log.levels.ERROR)
        return
    end

    if message.id and (message.result ~= nil or message.error ~= nil) then
        self:_handle_response(message)
        return
    end

    if message.id and message.method then
        self:_handle_server_request(message)
        return
    end

    if message.method then
        self:_handle_notification(message)
    end
end

---@param message CodexIdeJsonRpcResponse
--- Dispatch a single server response to its pending callback.
function Transport:_handle_response(message)
    local pending = self.pending[message.id]
    if not pending then
        return
    end

    self.pending[message.id] = nil
    -- Run callbacks on the UI loop so handler code can safely touch editor state.
    vim.schedule(function()
        if message.error then
            pending.reject(message.error)
            return
        end

        pending.resolve(message.result)
    end)
end

---@param message CodexIdeJsonRpcRequest
--- Dispatch a server request to a registered handler and return its result.
function Transport:_handle_server_request(message)
    local handler = self.request_handlers[message.method]
    if not handler then
        self:respond_error(message.id, -32601, ("method not found: %s"):format(message.method))
        return
    end

    -- Run response resolution on UI thread where callback consumers expect safety.
    vim.schedule(function()
        -- Keep request handling non-blocking on the main thread and support async handlers.
        local ok, result = pcall(handler, message.params or {}, message, self)
        if ok and result == Transport.ASYNC then
            return
        end

        if ok then
            self:respond(message.id, result or {})
            return
        end

        self:respond_error(message.id, -32603, tostring(result))
    end)
end

---@param message table
--- Execute all registered notification handlers for a message method.
function Transport:_handle_notification(message)
    local handlers = self.notification_handlers[message.method] or {}
    for _, handler in ipairs(handlers) do
        -- Defer each notification handler to keep parsing loop lightweight.
        vim.schedule(function()
            handler(message.params or {}, message)
        end)
    end
end

---@param code integer
--- Clear all pending requests and report exit state when the child process ends.
function Transport:_on_exit(code)
    local pending = self.pending
    self.job_id = nil
    self.pending = {}

    -- Run pending request rejections and optional exit notice after process shutdown.
    vim.schedule(function()
        for _, request in pairs(pending) do
            request.reject({ code = -32000, message = "codex app-server exited" })
        end

        if code ~= 0 then
            self:_notify(("codex app-server exited with code %d"):format(code), vim.log.levels.WARN)
        end
    end)
end

return Transport
