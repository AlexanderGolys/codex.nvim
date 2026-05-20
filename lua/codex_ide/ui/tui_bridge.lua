local uv = vim.uv or vim.loop

---@class CodexTuiBridge
---@field server uv_tcp_t|nil
---@field client uv_tcp_t|nil
---@field port integer|nil
---@field seq integer
---@field pending table[]
---@field on_event fun(event: table)|nil
local Bridge = {}
Bridge.__index = Bridge

---@param opts? {on_event: fun(event: table)|nil}
---@return CodexTuiBridge
function Bridge.new(opts)
    opts = opts or {}
    return setmetatable({
        server = nil,
        client = nil,
        port = nil,
        seq = 0,
        pending = {},
        on_event = opts.on_event,
    }, Bridge)
end

---@return string|nil
function Bridge:start()
    local server = uv.new_tcp()
    if not server then
        return "failed to create TUI bridge server"
    end

    local bind_ok, bind_err = server:bind("127.0.0.1", 0)
    if not bind_ok then
        server:close()
        return bind_err or "failed to bind TUI bridge server"
    end

    local address = server:getsockname()
    self.server = server
    self.port = address and address.port or nil

    if not self.port then
        self:close()
        return "failed to resolve TUI bridge port"
    end

    local listen_ok, listen_err = server:listen(1, function(err)
        if err then
            vim.schedule(function()
                vim.notify(err, vim.log.levels.ERROR, { title = "codex-ide.nvim" })
            end)
            return
        end

        local client = uv.new_tcp()
        if not client then
            return
        end

        server:accept(client)
        self.client = client
        self:read_start()
        self:flush()
    end)

    if not listen_ok then
        self:close()
        return listen_err or "failed to listen on TUI bridge server"
    end

    return nil
end

function Bridge:read_start()
    local buffer = ""
    self.client:read_start(function(err, chunk)
        if err then
            vim.schedule(function()
                vim.notify(err, vim.log.levels.ERROR, { title = "codex-ide.nvim" })
            end)
            return
        end

        if not chunk then
            return
        end

        buffer = buffer .. chunk
        while true do
            local newline = buffer:find("\n", 1, true)
            if not newline then
                break
            end

            local line = buffer:sub(1, newline - 1)
            buffer = buffer:sub(newline + 1)
            self:handle_line(line)
        end
    end)
end

---@param line string
function Bridge:handle_line(line)
    if line == "" then
        return
    end

    local ok, event = pcall(vim.json.decode, line)
    if not ok then
        vim.schedule(function()
            vim.notify(("invalid TUI bridge event: %s"):format(event), vim.log.levels.WARN, {
                title = "codex-ide.nvim",
            })
        end)
        return
    end

    if self.on_event then
        vim.schedule(function()
            self.on_event(event)
        end)
    end
end

---@param kind string
---@param payload table
function Bridge:send(kind, payload)
    self.seq = self.seq + 1
    local line = vim.json.encode({
        v = 1,
        seq = self.seq,
        kind = kind,
        payload = payload or {},
    }) .. "\n"

    if not self.client or self.client:is_closing() then
        table.insert(self.pending, line)
        return
    end

    self.client:write(line)
end

function Bridge:flush()
    if not self.client or self.client:is_closing() then
        return
    end

    for _, line in ipairs(self.pending) do
        self.client:write(line)
    end
    self.pending = {}
end

function Bridge:close()
    if self.client and not self.client:is_closing() then
        self.client:read_stop()
        self.client:close()
    end
    if self.server and not self.server:is_closing() then
        self.server:close()
    end
    self.client = nil
    self.server = nil
    self.pending = {}
end

return Bridge
