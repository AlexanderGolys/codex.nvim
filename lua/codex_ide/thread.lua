local config = require("codex_ide.config")
local uv = vim.uv or vim.loop

---@class CodexIdeThreadState
---@field current_thread_id string|nil
---@field current_turn_id string|nil
---@field threads table<string, table>
---@field turns table<string, table<string, table>>
---@field items table<string, table>
---@field token_usage table<string, table>
---@field diff_by_turn table<string, string>
---@field warnings string[]
---@field errors table[]

local M = {}

---@type CodexIdeClient|nil
M.client = nil

---@type CodexIdeThreadState
M.state = {
    current_thread_id = nil,
    current_turn_id = nil,
    threads = {},
    turns = {},
    items = {},
    token_usage = {},
    diff_by_turn = {},
    warnings = {},
    errors = {},
}

---@type function[]
M.listeners = {}

---@param client CodexIdeClient
function M.setup(client)
    if M.client == client then
        return
    end

    M.client = client
    M:_register_notifications()
end

---@param listener fun(state: CodexIdeThreadState)
function M.on_change(listener)
    table.insert(M.listeners, listener)
end

function M:_emit()
    for _, listener in ipairs(M.listeners) do
        listener(M.state)
    end
end

---@param thread table
function M:_upsert_thread(thread)
    if not thread or not thread.id then
        return
    end

    M.state.threads[thread.id] = vim.tbl_deep_extend("force", M.state.threads[thread.id] or {}, thread)
    M.state.turns[thread.id] = M.state.turns[thread.id] or {}

    for _, turn in ipairs(thread.turns or {}) do
        M:_upsert_turn(thread.id, turn)
    end
end

---@param thread_id string
---@param turn table
function M:_upsert_turn(thread_id, turn)
    if not thread_id or not turn or not turn.id then
        return
    end

    M.state.turns[thread_id] = M.state.turns[thread_id] or {}
    M.state.turns[thread_id][turn.id] = vim.tbl_deep_extend("force", M.state.turns[thread_id][turn.id] or {}, turn)

    for _, item in ipairs(turn.items or {}) do
        M:_upsert_item(thread_id, turn.id, item)
    end
end

---@param thread_id string
---@param turn_id string
---@param item table
function M:_upsert_item(thread_id, turn_id, item)
    if not item or not item.id then
        return
    end

    item.threadId = item.threadId or thread_id
    item.turnId = item.turnId or turn_id
    M.state.items[item.id] = vim.tbl_deep_extend("force", M.state.items[item.id] or {}, item)

    local turn = M.state.turns[thread_id] and M.state.turns[thread_id][turn_id]
    if not turn then
        return
    end

    turn.items = turn.items or {}
    for index, existing in ipairs(turn.items) do
        if existing.id == item.id then
            turn.items[index] = M.state.items[item.id]
            return
        end
    end

    table.insert(turn.items, M.state.items[item.id])
end

---@param item_id string
---@param item_type string
---@param fields? table
---@return table
function M:_ensure_item(item_id, item_type, fields)
    local item = M.state.items[item_id]
    if item then
        return item
    end

    item = vim.tbl_extend("force", {
        id = item_id,
        type = item_type,
    }, fields or {})
    M.state.items[item_id] = item
    return item
end

function M:_register_notifications()
    local client = M.client
    if not client then
        return
    end

    client:on_notification("thread/started", function(params)
        M:_upsert_thread(params.thread)
        M.state.current_thread_id = params.thread and params.thread.id or M.state.current_thread_id
        M:_emit()
    end)

    client:on_notification("thread/status/changed", function(params)
        local thread = M.state.threads[params.threadId]
        if thread then
            thread.status = params.status
        end
        M:_emit()
    end)

    client:on_notification("thread/tokenUsage/updated", function(params)
        M.state.token_usage[params.threadId] = params.tokenUsage
        M:_emit()
    end)

    client:on_notification("turn/started", function(params)
        M.state.current_thread_id = params.threadId
        M.state.current_turn_id = params.turn and params.turn.id or M.state.current_turn_id
        M:_upsert_turn(params.threadId, params.turn)
        M:_emit()
    end)

    client:on_notification("turn/completed", function(params)
        M:_upsert_turn(params.threadId, params.turn)
        if params.turn and params.turn.id == M.state.current_turn_id then
            M.state.current_turn_id = nil
        end
        M:_emit()
    end)

    client:on_notification("turn/diff/updated", function(params)
        M.state.diff_by_turn[params.turnId] = params.diff
        M:_emit()
    end)

    client:on_notification("item/started", function(params)
        M:_upsert_item(params.threadId, params.turnId, params.item)
        M:_emit()
    end)

    client:on_notification("item/completed", function(params)
        M:_upsert_item(params.threadId, params.turnId, params.item)
        M:_emit()
    end)

    client:on_notification("item/agentMessage/delta", function(params)
        local item = M:_ensure_item(params.itemId, "agentMessage", { text = "" })
        item.text = (item.text or "") .. (params.delta or "")
        M:_upsert_item(params.threadId, params.turnId, item)
        M:_emit()
    end)

    client:on_notification("item/plan/delta", function(params)
        local item = M:_ensure_item(params.itemId, "plan", { text = "" })
        item.text = (item.text or "") .. (params.delta or "")
        M:_upsert_item(params.threadId, params.turnId, item)
        M:_emit()
    end)

    client:on_notification("warning", function(params)
        table.insert(M.state.warnings, params.message or vim.inspect(params))
        M:_emit()
    end)

    client:on_notification("error", function(params)
        table.insert(M.state.errors, params)
        M:_emit()
    end)
end

---@param callback fun(err: table|nil)
function M:_ensure_client(callback)
    if not M.client then
        callback({ message = "codex client is not configured" })
        return
    end

    M.client:ensure_started(callback)
end

---@param params? table
---@param callback? fun(err: table|nil, result: table|nil)
function M.start_thread(params, callback)
    M:_ensure_client(function(err)
        if err then
            if callback then
                callback(err, nil)
            end
            return
        end

        local request = vim.tbl_extend("force", {
            cwd = uv.cwd(),
        }, params or {})

        M.client:request("thread/start", request, function(request_err, result)
            if not request_err and result and result.thread then
                M:_upsert_thread(result.thread)
                M.state.current_thread_id = result.thread.id
                M:_emit()
            end

            if callback then
                callback(request_err, result)
            end
        end)
    end)
end

---@param thread_id string
---@param callback? fun(err: table|nil, result: table|nil)
function M.resume_thread(thread_id, callback)
    M:_ensure_client(function(err)
        if err then
            if callback then
                callback(err, nil)
            end
            return
        end

        M.client:request("thread/resume", { threadId = thread_id }, function(request_err, result)
            if not request_err and result and result.thread then
                M:_upsert_thread(result.thread)
                M.state.current_thread_id = result.thread.id
                M:_emit()
            end

            if callback then
                callback(request_err, result)
            end
        end)
    end)
end

---@param params? table
---@param callback? fun(err: table|nil, result: table|nil)
function M.list_threads(params, callback)
    M:_ensure_client(function(err)
        if err then
            if callback then
                callback(err, nil)
            end
            return
        end

        local request = vim.tbl_extend("force", {
            archived = false,
            limit = config.get().thread_list_limit,
        }, params or {})

        M.client:request("thread/list", request, function(request_err, result)
            if not request_err and result then
                for _, thread in ipairs(result.data or {}) do
                    M:_upsert_thread(thread)
                end
                M:_emit()
            end

            if callback then
                callback(request_err, result)
            end
        end)
    end)
end

---@param thread_id string
---@param callback? fun(err: table|nil, result: table|nil)
function M.read_thread(thread_id, callback)
    M:_ensure_client(function(err)
        if err then
            if callback then
                callback(err, nil)
            end
            return
        end

        M.client:request("thread/read", { threadId = thread_id, includeTurns = true }, function(request_err, result)
            if not request_err and result and result.thread then
                M:_upsert_thread(result.thread)
                M.state.current_thread_id = result.thread.id
                M:_emit()
            end

            if callback then
                callback(request_err, result)
            end
        end)
    end)
end

---@param input string|table[]
---@param opts? table
---@param callback? fun(err: table|nil, result: table|nil)
function M.start_turn(input, opts, callback)
    opts = opts or {}

    local function send(thread_id)
        local items = type(input) == "string" and { { type = "text", text = input } } or input
        local request = vim.tbl_extend("force", opts, {
            threadId = thread_id,
            input = items,
        })

        M.client:request("turn/start", request, function(request_err, result)
            if not request_err and result and result.turn then
                M.state.current_turn_id = result.turn.id
                M:_upsert_turn(thread_id, result.turn)
                M:_emit()
            end

            if callback then
                callback(request_err, result)
            end
        end)
    end

    M:_ensure_client(function(err)
        if err then
            if callback then
                callback(err, nil)
            end
            return
        end

        if M.state.current_thread_id then
            send(M.state.current_thread_id)
            return
        end

        M.start_thread({}, function(start_err, result)
            if start_err then
                if callback then
                    callback(start_err, nil)
                end
                return
            end

            send(result.thread.id)
        end)
    end)
end

---@param callback? fun(err: table|nil, result: table|nil)
function M.interrupt(callback)
    local thread_id = M.state.current_thread_id
    local turn_id = M.state.current_turn_id

    if not thread_id or not turn_id then
        if callback then
            callback({ message = "no active turn to interrupt" }, nil)
        end
        return
    end

    M.client:request("turn/interrupt", {
        threadId = thread_id,
        turnId = turn_id,
    }, callback)
end

---@return table|nil
function M.current_thread()
    return M.state.current_thread_id and M.state.threads[M.state.current_thread_id] or nil
end

---@return table[]
function M.current_turns()
    local thread_id = M.state.current_thread_id
    if not thread_id then
        return {}
    end

    local turns = {}
    for _, turn in pairs(M.state.turns[thread_id] or {}) do
        table.insert(turns, turn)
    end

    table.sort(turns, function(left, right)
        return tostring(left.startedAt or left.id) < tostring(right.startedAt or right.id)
    end)

    return turns
end

return M
