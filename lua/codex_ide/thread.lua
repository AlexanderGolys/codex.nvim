local config = require("codex_ide.config")
local project = require("codex_ide.project")
local uv = vim.uv or vim.loop

---@class CodexIdeThreadState
---@field current_project_root string|nil
---@field current_thread_id string|nil
---@field current_turn_id string|nil
---@field project_current table<string, {thread_id:string|nil, turn_id:string|nil}>
---@field thread_project table<string, string>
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
    current_project_root = nil,
    current_thread_id = nil,
    current_turn_id = nil,
    project_current = {},
    thread_project = {},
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

---@param project_root any
---@return string|nil
local function coerce_project_root(project_root)
    if type(project_root) == "string" then
        if project_root == "" then
            return nil
        end
        return project_root
    end

    if type(project_root) ~= "table" then
        return nil
    end

    local uri = project_root.uri or project_root.href
    if type(uri) == "string" and vim.startswith(uri, "file://") then
        local ok, path = pcall(vim.uri_to_fname, uri)
        if ok and type(path) == "string" and path ~= "" then
            return path
        end
    end

    local path = project_root.path
    if type(path) == "string" and path ~= "" then
        return path
    end

    return nil
end

---@param project_root any
---@return string
local function normalize_project_root(project_root)
    local coerced = coerce_project_root(project_root)
    local resolved = coerced and vim.fs.normalize(coerced) or project.current_project()
    return resolved or ""
end

---@param result table|nil
---@return table|nil
local function result_payload(result)
    if type(result) ~= "table" then
        return nil
    end

    if type(result.result) == "table" then
        return result.result
    end

    if type(result.data) == "table" then
        return result.data
    end

    if type(result.payload) == "table" then
        return result.payload
    end

    return result
end

---@param result table|nil
---@return table|nil
local function result_thread(result)
    local payload = result_payload(result)
    if not payload then
        return nil
    end

    if type(payload.thread) == "table" then
        return payload.thread
    end

    if type(payload.id) == "string" then
        return payload
    end

    return nil
end

---@param result table|nil
---@return string|nil
local function result_thread_id(result)
    local payload = result_payload(result)
    local thread_obj = result_thread(result)
    return (thread_obj and thread_obj.id)
        or (payload and payload.threadId)
        or (payload and payload.thread_id)
        or nil
end

local ensure_selected_thread

---@param result table|nil
---@param fallback_thread_id string|nil
---@return table|nil
---@return table|nil
local function selected_thread_or_error(root, result, fallback_thread_id)
    local thread_obj = ensure_selected_thread(
        root,
        result_thread(result) or M.current_thread(root),
        result_thread_id(result) or fallback_thread_id
    )

    if thread_obj then
        return thread_obj, nil
    end

    return nil, {
        message = ("thread bootstrap did not select a thread from response: %s"):format(vim.inspect(result)),
    }
end

---@param root string
---@param thread_obj table|nil
---@param fallback_thread_id string|nil
---@return table|nil
ensure_selected_thread = function(root, thread_obj, fallback_thread_id)
    local thread_id = (thread_obj and thread_obj.id) or fallback_thread_id
    if not thread_id then
        return nil
    end

    if thread_obj then
        M:_upsert_thread(thread_obj)
    else
        M:_upsert_thread({ id = thread_id })
    end

    M:_set_project_current(root, thread_id, nil)

    local mapped_root = M:_thread_project_root(thread_id)
    if mapped_root ~= "" and mapped_root ~= root then
        M:_set_project_current(mapped_root, thread_id, nil)
    end

    M:_emit()
    return M.state.threads[thread_id]
end

---@param project_root string|nil
---@return string
function M.normalize_project_root(project_root)
    return normalize_project_root(project_root)
end

---@param project_root string|nil
---@return {thread_id:string|nil, turn_id:string|nil}
function M._ensure_project_state(project_root)
    local root = normalize_project_root(project_root)
    M.state.project_current[root] = M.state.project_current[root] or {
        thread_id = nil,
        turn_id = nil,
    }
    return M.state.project_current[root]
end

---@param project_root string|nil
function M.set_current_project(project_root)
    local root = normalize_project_root(project_root)
    local state = M._ensure_project_state(root)
    local unchanged = M.state.current_project_root == root
        and M.state.current_thread_id == state.thread_id
        and M.state.current_turn_id == state.turn_id
    M.state.current_project_root = root
    M.state.current_thread_id = state.thread_id
    M.state.current_turn_id = state.turn_id
    if unchanged then
        return
    end
    M:_emit()
end

---@param project_root string|nil
---@param thread_id string|nil
---@param turn_id string|nil
function M._set_project_current(project_root, thread_id, turn_id)
    local root = normalize_project_root(project_root)
    local state = M._ensure_project_state(root)
    state.thread_id = thread_id
    state.turn_id = turn_id
    if M.state.current_project_root == root then
        M.state.current_thread_id = thread_id
        M.state.current_turn_id = turn_id
    end
end

---@param thread table
function M._remember_thread_project(thread)
    if not thread or not thread.id then
        return
    end

    local thread_root = thread.cwd or thread.projectRoot
    if thread_root and thread_root ~= "" then
        M.state.thread_project[thread.id] = normalize_project_root(thread_root)
    elseif not M.state.thread_project[thread.id] and M.state.current_project_root then
        M.state.thread_project[thread.id] = M.state.current_project_root
    end
end

---@param thread_id string|nil
---@return string
function M._thread_project_root(thread_id)
    if not thread_id then
        return normalize_project_root(nil)
    end

    local mapped = M.state.thread_project[thread_id]
    if mapped and mapped ~= "" then
        return mapped
    end

    local thread_obj = M.state.threads[thread_id]
    if thread_obj then
        M._remember_thread_project(thread_obj)
        local remembered = M.state.thread_project[thread_id]
        if remembered and remembered ~= "" then
            return remembered
        end
    end

    return normalize_project_root(nil)
end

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

    M._remember_thread_project(thread)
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
        local thread_obj = params.thread
        local thread_id = (thread_obj and thread_obj.id) or params.threadId
        if thread_obj then
            M:_upsert_thread(thread_obj)
        elseif thread_id then
            M:_upsert_thread({ id = thread_id })
        end
        local root = M:_thread_project_root(thread_id)
        M:_set_project_current(root, thread_id, M.state.current_turn_id)
        M:_emit()
    end)

    client:on_notification("thread/status/changed", function(params)
        local thread_obj = M.state.threads[params.threadId]
        if thread_obj then
            thread_obj.status = params.status
        end
        M:_emit()
    end)

    client:on_notification("thread/tokenUsage/updated", function(params)
        M.state.token_usage[params.threadId] = params.tokenUsage
        M:_emit()
    end)

    client:on_notification("turn/started", function(params)
        local root = M:_thread_project_root(params.threadId)
        local turn_id = params.turn and params.turn.id or nil
        M:_set_project_current(root, params.threadId, turn_id)
        M:_upsert_turn(params.threadId, params.turn)
        M:_emit()
    end)

    client:on_notification("turn/completed", function(params)
        M:_upsert_turn(params.threadId, params.turn)
        local root = M:_thread_project_root(params.threadId)
        local state = M:_ensure_project_state(root)
        if params.turn and params.turn.id == state.turn_id then
            M:_set_project_current(root, params.threadId, nil)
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
    params = params or {}
    local root = normalize_project_root(params.project_root)
    M.set_current_project(root)

    M:_ensure_client(function(err)
        if err then
            if callback then
                callback(err, nil)
            end
            return
        end

        local request = vim.tbl_extend("force", {
            cwd = root ~= "" and root or uv.cwd(),
        }, params or {})
        request.project_root = nil

        M.client:request("thread/start", request, function(request_err, result)
            if not request_err and result then
                local thread_obj = result_thread(result)
                local thread_id = result_thread_id(result)
                if thread_obj then
                    M:_upsert_thread(thread_obj)
                elseif thread_id then
                    M:_upsert_thread({ id = thread_id })
                end

                if thread_id then
                    M:_set_project_current(root, thread_id, nil)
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
---@param opts? table
---@param callback? fun(err: table|nil, result: table|nil)
function M.resume_thread(thread_id, opts, callback)
    if type(opts) == "function" then
        callback = opts
        opts = {}
    end
    opts = opts or {}
    local root = normalize_project_root(opts.project_root)
    M.set_current_project(root)

    M:_ensure_client(function(err)
        if err then
            if callback then
                callback(err, nil)
            end
            return
        end

        M.client:request("thread/resume", { threadId = thread_id }, function(request_err, result)
            if not request_err then
                local thread_obj = result_thread(result)
                local resolved_thread_id = result_thread_id(result) or thread_id
                if thread_obj then
                    M:_upsert_thread(thread_obj)
                elseif resolved_thread_id then
                    M:_upsert_thread({ id = resolved_thread_id })
                end

                if resolved_thread_id then
                    local mapped_root = M:_thread_project_root(resolved_thread_id)
                    -- Keep the explicit caller root authoritative for current context.
                    if root ~= "" then
                        M:_set_project_current(root, resolved_thread_id, nil)
                        if mapped_root ~= "" and mapped_root ~= root then
                            M:_set_project_current(mapped_root, resolved_thread_id, nil)
                        end
                    else
                        M:_set_project_current(mapped_root, resolved_thread_id, nil)
                    end
                end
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
    params = params or {}
    local root = normalize_project_root(params.project_root)
    M.set_current_project(root)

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
        }, params)
        request.project_root = nil

        M.client:request("thread/list", request, function(request_err, result)
            if not request_err and result then
                local filtered = {}
                for _, thread_obj in ipairs(result.data or {}) do
                    M:_upsert_thread(thread_obj)
                    if M:_thread_project_root(thread_obj.id) == root then
                        table.insert(filtered, thread_obj)
                    end
                end
                result.data = filtered
                M:_emit()
            end

            if callback then
                callback(request_err, result)
            end
        end)
    end)
end

---@param thread_obj table
---@return string
local function inferred_thread_root(thread_obj)
    local thread_root = thread_obj and (thread_obj.cwd or thread_obj.projectRoot) or nil
    if not thread_root or thread_root == "" then
        return ""
    end

    return normalize_project_root(thread_root)
end

---@param thread_obj table
---@return string
local function thread_sort_key(thread_obj)
    return tostring(
        thread_obj.updatedAt
            or thread_obj.lastActivityAt
            or thread_obj.startedAt
            or thread_obj.id
            or ""
    )
end

---@param root string
---@param callback fun(err: table|nil, result: table|nil)
function M.ensure_chat_thread(root, callback)
    M.set_current_project(root)

    local current = M.current_thread(root)
    if current then
        callback(nil, { thread = current, source = "current" })
        return
    end

    M:_ensure_client(function(err)
        if err then
            callback(err, nil)
            return
        end

        M.client:request("thread/list", {
            archived = false,
            limit = config.get().thread_list_limit,
        }, function(request_err, result)
            if request_err then
                callback(request_err, nil)
                return
            end

            local threads = result and result.data or {}
            for _, thread_obj in ipairs(threads) do
                M:_upsert_thread(thread_obj)
            end

            table.sort(threads, function(left, right)
                return thread_sort_key(left) > thread_sort_key(right)
            end)

            local project_candidate = nil
            local global_candidate = nil
            for _, thread_obj in ipairs(threads) do
                local thread_root = inferred_thread_root(thread_obj)
                if root ~= "" and not project_candidate and thread_root == root then
                    project_candidate = thread_obj
                end
                if not global_candidate and thread_root == "" then
                    global_candidate = thread_obj
                end
            end

            local candidate = project_candidate
            if not candidate and root == "" then
                candidate = global_candidate
            end

            if candidate and candidate.id then
                M.resume_thread(candidate.id, { project_root = root }, function(resume_err, resume_result)
                    if resume_err then
                        callback(resume_err, nil)
                        return
                    end

                    local thread_obj, select_err = selected_thread_or_error(root, resume_result, candidate.id)
                    if select_err then
                        callback(select_err, nil)
                        return
                    end

                    callback(nil, {
                        thread = thread_obj,
                        source = root == "" and "global" or "project",
                    })
                end)
                return
            end

            M.start_thread({ project_root = root }, function(start_err, start_result)
                if start_err then
                    callback(start_err, nil)
                    return
                end

                local thread_obj, select_err = selected_thread_or_error(root, start_result, nil)
                if select_err then
                    callback(select_err, nil)
                    return
                end

                callback(nil, {
                    thread = thread_obj,
                    source = "new",
                })
            end)
        end)
    end)
end

---@param thread_id string
---@param opts? table
---@param callback? fun(err: table|nil, result: table|nil)
function M.read_thread(thread_id, opts, callback)
    if type(opts) == "function" then
        callback = opts
        opts = {}
    end
    opts = opts or {}
    local root = normalize_project_root(opts.project_root)
    M.set_current_project(root)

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
                local mapped_root = M:_thread_project_root(result.thread.id)
                if root ~= "" then
                    M:_set_project_current(root, result.thread.id, nil)
                    if mapped_root ~= "" and mapped_root ~= root then
                        M:_set_project_current(mapped_root, result.thread.id, nil)
                    end
                else
                    M:_set_project_current(mapped_root, result.thread.id, nil)
                end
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
    local root = normalize_project_root(opts.project_root)
    M.set_current_project(root)

    local function send(thread_id)
        local items = type(input) == "string" and { { type = "text", text = input } } or input
        local request = vim.tbl_extend("force", opts, {
            threadId = thread_id,
            input = items,
        })
        request.project_root = nil

        M.client:request("turn/start", request, function(request_err, result)
            if not request_err and result and result.turn then
                M:_set_project_current(root, thread_id, result.turn.id)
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

        local current_state = M._ensure_project_state(root)
        if current_state.thread_id then
            send(current_state.thread_id)
            return
        end

        M.start_thread({ project_root = root }, function(start_err, result)
            if start_err then
                if callback then
                    callback(start_err, nil)
                end
                return
            end

            local thread_id = result_thread_id(result)
            if not thread_id then
                local current = M.current_thread(root)
                thread_id = current and current.id or nil
            end
            if not thread_id then
                if callback then
                    callback({ message = "thread/start did not return a thread id" }, nil)
                end
                return
            end

            send(thread_id)
        end)
    end)
end

---@param opts? table
---@param callback? fun(err: table|nil, result: table|nil)
function M.interrupt(opts, callback)
    if type(opts) == "function" then
        callback = opts
        opts = {}
    end
    opts = opts or {}

    local root = normalize_project_root(opts.project_root)
    local state = M._ensure_project_state(root)
    local thread_id = state.thread_id
    local turn_id = state.turn_id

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

---@param project_root? string
---@return table|nil
function M.current_thread(project_root)
    local root = normalize_project_root(project_root or M.state.current_project_root)
    local state = M._ensure_project_state(root)
    return state.thread_id and M.state.threads[state.thread_id] or nil
end

---@param project_root? string
---@return table[]
function M.current_turns(project_root)
    local current = M.current_thread(project_root)
    local thread_id = current and current.id or nil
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
