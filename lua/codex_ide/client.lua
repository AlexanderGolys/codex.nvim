local config = require("codex_ide.config")
local Transport = require("codex_ide.transport")

---@class CodexIdeClient
---@field transport CodexIdeTransport
---@field initialized boolean
---@field user_agent string|nil
---@field codex_home string|nil
---@field platform_family string|nil
---@field notification_handlers table<string, function[]>
--- Protocol client wrapper around the JSON-RPC transport.
local Client = {}
Client.__index = Client

--- Build a fresh client bound to a new transport instance.
---@return CodexIdeClient
function Client.new()
    local self = setmetatable({
        transport = Transport.new(),
        initialized = false,
        user_agent = nil,
        codex_home = nil,
        platform_family = nil,
        notification_handlers = {},
    }, Client)

    return self
end

--- Start transport and initialize the protocol.
---@param callback? fun(err: table|nil, result: table|nil)
function Client:start(callback)
    if self.initialized then
        if callback then
            callback(nil, self:status())
        end
        return
    end

    -- Start transport first, then run initialization once the pipe is ready.
    self.transport:start(function()
        self:initialize(callback)
    end)
end

--- Stop transport and clear initialization state.
function Client:stop()
    self.transport:stop()
    self.initialized = false
end

--- Check if transport process is running.
---@return boolean
function Client:is_running()
    return self.transport:is_running()
end

--- Send the `initialize` request and cache identity metadata.
---@param callback? fun(err: table|nil, result: table|nil)
function Client:initialize(callback)
    if self.initialized then
        if callback then
            callback(nil, self:status())
        end
        return
    end

    local opts = config.get()

    -- Send initialize request and cache identity metadata from server result.
    self:request("initialize", {
        clientInfo = {
            name = opts.client_name,
            title = opts.client_title,
            version = opts.version,
        },
        capabilities = {
            experimentalApi = opts.experimental_api,
        },
    -- Start initialize call and process async initialize reply.
    }, function(err, result)
        -- Capture initialize result, promote metadata, and notify server-side readiness.
        if err then
            if callback then
                callback(err, nil)
            end
            return
        end

        self.initialized = true
        self.user_agent = result and result.userAgent or nil
        self.codex_home = result and result.codexHome or nil
        self.platform_family = result and result.platformFamily or nil
        self.transport:notify("initialized", {})

        if callback then
            callback(nil, result)
        end
    end)
end

--- Ensure transport and protocol are initialized before proceeding.
---@param callback fun(err: table|nil)
function Client:ensure_started(callback)
    if self.initialized then
        callback(nil)
        return
    end

    -- Start on-demand before running callback.
    self:start(function(err)
        callback(err)
    end)
end

--- Send a JSON-RPC request.
---@param method string
---@param params? table
---@param callback? fun(err: table|nil, result: any)
---@return integer|string
function Client:request(method, params, callback)
    return self.transport:request(method, params, callback)
end

--- Send a JSON-RPC notification.
---@param method string
---@param params? table
function Client:notify(method, params)
    self.transport:notify(method, params)
end

--- Register a handler for server push notifications.
---@param method string
---@param handler function
function Client:on_notification(method, handler)
    self.transport:on_notification(method, handler)
end

--- Register a handler for server requests that expect a response.
---@param method string
---@param handler fun(params: table, message: CodexIdeJsonRpcRequest, transport: CodexIdeTransport): any
function Client:on_request(method, handler)
    self.transport:on_request(method, handler)
end

--- Return a compact status object for debug and UI.
function Client:status()
    return {
        running = self:is_running(),
        initialized = self.initialized,
        user_agent = self.user_agent,
        codex_home = self.codex_home,
        platform_family = self.platform_family,
    }
end

return Client
