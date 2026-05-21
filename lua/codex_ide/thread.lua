local config = require("codex_ide.config")
local project = require("codex_ide.project")
local uv = vim.uv or vim.loop

---@class CodexProjectRootLike
---@field uri string|nil
---@field href string|nil
---@field path string|nil

---@class CodexProjectThreadState
---@field thread_id string|nil
---@field turn_id string|nil

---@class CodexThreadRecord
---@field id string
---@field cwd string|CodexProjectRootLike|nil
---@field projectRoot string|CodexProjectRootLike|nil
---@field turns CodexTurnRecord[]|nil
---@field updatedAt string|nil
---@field lastActivityAt string|nil
---@field startedAt string|nil
---@field name string|nil
---@field preview string|nil
---@field status string|nil

---@class CodexTurnRecord
---@field id string
---@field items CodexItemRecord[]|nil
---@field startedAt string|nil

---@class CodexItemRecord
---@field id string
---@field type string|nil
---@field threadId string|nil
---@field turnId string|nil
---@field text string|nil

---@class CodexItemSeed
---@field type string|nil
---@field threadId string|nil
---@field turnId string|nil
---@field text string|nil

---@class CodexTokenUsage
---@field total integer|nil
---@field input integer|nil
---@field output integer|nil

---@class CodexError
---@field message string|nil

---@class CodexThreadResponse
---@field result CodexThreadResponse|nil
---@field data CodexThreadResponse|CodexThreadRecord[]|nil
---@field payload CodexThreadResponse|nil
---@field thread CodexThreadRecord|nil
---@field turn CodexTurnRecord|nil
---@field id string|nil
---@field threadId string|nil
---@field thread_id string|nil

---@class CodexThreadListResult
---@field data CodexThreadRecord[]|nil

---@class CodexThreadTurnsListResult
---@field data CodexTurnRecord[]|nil
---@field nextCursor string|nil
---@field backwardsCursor string|nil

---@param result CodexThreadTurnsListResult|nil
---@return CodexThreadTurnsListResult|nil
--- Preserve cursor fields on turn-list responses instead of collapsing the page payload.
local function result_turns_list(result)
    if type(result) ~= "table" then
        return nil
    end

    if type(result.result) == "table" then
        return result.result
    end

    return result
end

---@class CodexThreadStartParams
---@field project_root string|CodexProjectRootLike|nil
---@field cwd string|nil

---@class CodexThreadOpts
---@field project_root string|CodexProjectRootLike|nil

---@class CodexThreadListParams
---@field project_root string|CodexProjectRootLike|nil
---@field archived boolean|nil
---@field cwd string|string[]|nil
---@field limit integer|nil

---@class CodexTurnStartOpts
---@field project_root string|CodexProjectRootLike|nil

---@class CodexThreadStartedParams
---@field thread CodexThreadRecord|nil
---@field threadId string|nil

---@class CodexThreadStatusParams
---@field threadId string
---@field status string

---@class CodexThreadTokenUsageParams
---@field threadId string
---@field tokenUsage CodexTokenUsage

---@class CodexTurnParams
---@field threadId string
---@field turn CodexTurnRecord|nil

---@class CodexTurnDiffParams
---@field turnId string
---@field diff string

---@class CodexItemParams
---@field threadId string
---@field turnId string
---@field item CodexItemRecord

---@class CodexItemDeltaParams
---@field threadId string
---@field turnId string
---@field itemId string
---@field delta string|nil

---@class CodexWarningParams
---@field message string|nil

---@alias CodexThreadByProject {[string]: CodexProjectThreadState}
---@alias CodexThreadProjectMap {[string]: string}
---@alias CodexThreadMap {[string]: CodexThreadRecord}
---@alias CodexTurnMap {[string]: {[string]: CodexTurnRecord}}
---@alias CodexItemMap {[string]: CodexItemRecord}
---@alias CodexTokenUsageMap {[string]: CodexTokenUsage}
---@alias CodexDiffMap {[string]: string}

---@class CodexThreadState
---@field current_project_root string|nil
---@field current_thread_id string|nil
---@field current_turn_id string|nil
---@field project_current CodexThreadByProject
---@field thread_project CodexThreadProjectMap
---@field threads CodexThreadMap
---@field turns CodexTurnMap
---@field items CodexItemMap
---@field token_usage CodexTokenUsageMap
---@field diff_by_turn CodexDiffMap
---@field warnings string[]
---@field errors CodexError[]

local M = {}

---@type CodexClient|nil
M.client = nil

---@type CodexThreadState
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

---@param value any
---@return any
local function sanitize_protocol_value(value)
    if value == vim.NIL then
        return nil
    end

    if type(value) ~= "table" then
        return value
    end

    local sanitized = {}
    for key, child in pairs(value) do
        local sanitized_child = sanitize_protocol_value(child)
        if sanitized_child ~= nil then
            sanitized[key] = sanitized_child
        end
    end

    return sanitized
end

--- Extract a usable project root path from a user-supplied object.
---@param project_root string|CodexProjectRootLike|nil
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

--- Normalize a project root string to an absolute normalized path when possible.
---@param project_root string|CodexProjectRootLike|nil
---@return string
local function normalize_project_root(project_root)
    local coerced = coerce_project_root(project_root)
    local resolved = coerced and vim.fs.normalize(coerced) or project.current_project()
    return resolved or ""
end

--- Pull the transport payload out of a wrapped response shape.
---@param result CodexThreadResponse|nil
---@return CodexThreadResponse|nil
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

--- Get the thread object from a response regardless of wrapper layout.
---@param result CodexThreadResponse|nil
---@return CodexThreadRecord|nil
local function result_thread(result)
    local payload = result_payload(result)
    if not payload then
        return nil
    end

    if type(payload.thread) == "table" then
        return payload.thread
    end

    if type(payload.id) == "string" then
        ---@cast payload CodexThreadRecord
        return payload
    end

    return nil
end

--- Get a thread id from any recent thread response variant.
---@param result CodexThreadResponse|nil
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

--- Convert an RPC error into a stable message for bootstrap diagnostics.
---@param method string
---@param err CodexError|string|nil
---@return string
local function describe_rpc_error(method, err)
    if type(err) == "string" then
        return ("%s failed: %s"):format(method, err)
    end

    if type(err) == "table" then
        return ("%s failed: %s"):format(method, err.message or vim.inspect(err))
    end

    return ("%s failed"):format(method)
end

---@param err CodexError|string|nil
---@return boolean
local function is_unmaterialized_thread_error(err)
    local message = type(err) == "table" and err.message or err
    if type(message) ~= "string" then
        return false
    end

    return message:find("not materialized yet", 1, true) ~= nil
        or message:find("before first user message", 1, true) ~= nil
end

--- Return a bootstrapable thread and a useful error when selection cannot be derived.
---@param root string
---@param result CodexThreadResponse|nil
---@param fallback_thread_id string|nil
---@return CodexThreadRecord|nil
---@return CodexError|nil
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

--- Pick and persist the selected thread for a project context.
---@param root string
---@param thread_obj CodexThreadRecord|nil
---@param fallback_thread_id string|nil
---@return CodexThreadRecord|nil
ensure_selected_thread = function(root, thread_obj, fallback_thread_id)
    local thread_id = (thread_obj and thread_obj.id) or fallback_thread_id
    if not thread_id then
        return nil
    end

    if thread_obj then
        M._upsert_thread(thread_obj)
    else
        M._upsert_thread({ id = thread_id })
    end

    M._set_project_current(root, thread_id, nil)

    local mapped_root = M._thread_project_root(thread_id)
    if mapped_root ~= "" and mapped_root ~= root then
        M._set_project_current(mapped_root, thread_id, nil)
    end

    M._emit()
    return M.state.threads[thread_id]
end

--- Public wrapper around project-root normalization for callers.
---@param project_root string|CodexProjectRootLike|nil
---@return string
function M.normalize_project_root(project_root)
    return normalize_project_root(project_root)
end

--- Ensure per-project thread/turn state exists before it is accessed.
---@param project_root string|CodexProjectRootLike|nil
---@return CodexProjectThreadState
function M._ensure_project_state(project_root)
    local root = normalize_project_root(project_root)
    M.state.project_current[root] = M.state.project_current[root] or {
        thread_id = nil,
        turn_id = nil,
    }
    return M.state.project_current[root]
end

--- Set global current project selection and trigger listeners on change.
---@param project_root string|CodexProjectRootLike|nil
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
    M._emit()
end

--- Update current thread/turn for one project and mirror global state if active.
---@param project_root string|CodexProjectRootLike|nil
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

--- Remember which project a thread belongs to so thread/turn lookups can resolve.
---@param thread CodexThreadRecord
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

--- Resolve the canonical project root associated with a thread id.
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

--- Bind a configured client and install server notification handlers.
---@param client CodexClient
function M.setup(client)
    if M.client == client then
        return
    end

    M.client = client
    M._register_notifications()
end

--- Register a callback for local thread-state updates.
---@param listener fun(state: CodexThreadState)
function M.on_change(listener)
    table.insert(M.listeners, listener)
end

--- Emit the current thread state to all registered listeners.
function M._emit()
    for _, listener in ipairs(M.listeners) do
        listener(M.state)
    end
end

--- Insert or merge a thread object into local state.
---@param thread CodexThreadRecord
function M._upsert_thread(thread)
    if not thread or not thread.id then
        return
    end

    thread = sanitize_protocol_value(thread)
    if not thread.id then
        return
    end

    M._remember_thread_project(thread)
    M.state.threads[thread.id] = vim.tbl_deep_extend("force", M.state.threads[thread.id] or {}, thread)
    M.state.turns[thread.id] = M.state.turns[thread.id] or {}

    for _, turn in ipairs(thread.turns or {}) do
        M._upsert_turn(thread.id, turn)
    end
end

--- Insert or merge a turn into local thread state and attach child items.
---@param thread_id string
---@param turn CodexTurnRecord|nil
function M._upsert_turn(thread_id, turn)
    if not thread_id or not turn or not turn.id then
        return
    end

    turn = sanitize_protocol_value(turn)
    if not turn.id then
        return
    end

    M.state.turns[thread_id] = M.state.turns[thread_id] or {}
    M.state.turns[thread_id][turn.id] = vim.tbl_deep_extend("force", M.state.turns[thread_id][turn.id] or {}, turn)

    for _, item in ipairs(turn.items or {}) do
        M._upsert_item(thread_id, turn.id, item)
    end
end

--- Insert or update an item and keep turn item ordering intact.
---@param thread_id string
---@param turn_id string
---@param item CodexItemRecord|nil
function M._upsert_item(thread_id, turn_id, item)
    if not item or not item.id then
        return
    end

    item = sanitize_protocol_value(item)
    if not item.id then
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

--- Return an existing item from cache or create a base record for streaming updates.
---@param item_id string
---@param item_type string
---@param fields? CodexItemSeed
---@return CodexItemRecord
function M._ensure_item(item_id, item_type, fields)
    local item = M.state.items[item_id]
    if item then
        return item
    end

    item = vim.tbl_extend("force", {
        id = item_id,
        type = item_type,
    }, sanitize_protocol_value(fields) or {})
    M.state.items[item_id] = item
    return item
end

--- Register handlers for all transport notification types we care about.
function M._register_notifications()
    local client = M.client
    if not client then
        return
    end

    -- Refresh local state when the backend notifies a new thread start.
    ---@param params CodexThreadStartedParams
    client:on_notification("thread/started", function(params)
        local thread_obj = params.thread
        local thread_id = (thread_obj and thread_obj.id) or params.threadId
        if thread_obj then
            M._upsert_thread(thread_obj)
        elseif thread_id then
            M._upsert_thread({ id = thread_id })
        end
        local root = M._thread_project_root(thread_id)
        M._set_project_current(root, thread_id, M.state.current_turn_id)
        M._emit()
    end)

    -- Keep local thread status in sync when model-side status changes.
    ---@param params CodexThreadStatusParams
    client:on_notification("thread/status/changed", function(params)
        local thread_obj = M.state.threads[params.threadId]
        if thread_obj then
            thread_obj.status = sanitize_protocol_value(params.status)
        end
        M._emit()
    end)

    -- Update token usage counters for status and context rendering.
    ---@param params CodexThreadTokenUsageParams
    client:on_notification("thread/tokenUsage/updated", function(params)
        M.state.token_usage[params.threadId] = sanitize_protocol_value(params.tokenUsage)
        M._emit()
    end)

    -- Track the active turn when a new turn starts.
    ---@param params CodexTurnParams
    client:on_notification("turn/started", function(params)
        local root = M._thread_project_root(params.threadId)
        local turn_id = params.turn and params.turn.id or nil
        M._set_project_current(root, params.threadId, turn_id)
        M._upsert_turn(params.threadId, params.turn)
        M._emit()
    end)

    -- Clear active turn when a turn completes.
    ---@param params CodexTurnParams
    client:on_notification("turn/completed", function(params)
        M._upsert_turn(params.threadId, params.turn)
        local root = M._thread_project_root(params.threadId)
        local state = M._ensure_project_state(root)
        if params.turn and params.turn.id == state.turn_id then
            M._set_project_current(root, params.threadId, nil)
        end
        M._emit()
    end)

    -- Store diffs keyed by turn for review/diff surfaces.
    ---@param params CodexTurnDiffParams
    client:on_notification("turn/diff/updated", function(params)
        M.state.diff_by_turn[params.turnId] = params.diff
        M._emit()
    end)

    -- Seed item cache as soon as an item starts.
    ---@param params CodexItemParams
    client:on_notification("item/started", function(params)
        M._upsert_item(params.threadId, params.turnId, params.item)
        M._emit()
    end)

    -- Refresh completed items with their final payload.
    ---@param params CodexItemParams
    client:on_notification("item/completed", function(params)
        M._upsert_item(params.threadId, params.turnId, params.item)
        M._emit()
    end)

    -- Append incremental agent message deltas to the active buffer item.
    ---@param params CodexItemDeltaParams
    client:on_notification("item/agentMessage/delta", function(params)
        local item = M._ensure_item(params.itemId, "agentMessage", { text = "" })
        item.text = (item.text or "") .. (sanitize_protocol_value(params.delta) or "")
        M._upsert_item(params.threadId, params.turnId, item)
        M._emit()
    end)

    -- Append incremental plan deltas while plan generation streams.
    ---@param params CodexItemDeltaParams
    client:on_notification("item/plan/delta", function(params)
        local item = M._ensure_item(params.itemId, "plan", { text = "" })
        item.text = (item.text or "") .. (sanitize_protocol_value(params.delta) or "")
        M._upsert_item(params.threadId, params.turnId, item)
        M._emit()
    end)

    -- Capture server warnings for surface rendering and troubleshooting.
    ---@param params CodexWarningParams
    client:on_notification("warning", function(params)
        params = sanitize_protocol_value(params) or {}
        table.insert(M.state.warnings, params.message or vim.inspect(params))
        M._emit()
    end)

    -- Capture server errors for surface rendering and troubleshooting.
    ---@param params CodexError
    client:on_notification("error", function(params)
        table.insert(M.state.errors, sanitize_protocol_value(params) or {})
        M._emit()
    end)
end

--- Ensure underlying transport/client is running and ready for RPC.
---@param callback fun(err: CodexError|nil)
function M._ensure_client(callback)
    if not M.client then
        callback({ message = "codex client is not configured" })
        return
    end

    M.client:ensure_started(callback)
end

--- Start a new thread, normalize project context, and persist bootstrap response.
---@param params? CodexThreadStartParams
---@param callback? fun(err: CodexError|nil, result: CodexThreadResponse|nil)
function M.start_thread(params, callback)
    params = params or {}
    local root = normalize_project_root(params.project_root)
    M.set_current_project(root)

    -- Ensure transport is started before sending thread/start request.
    M._ensure_client(function(err)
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

        -- Handle create-thread response, update cache/state, then return result.
        M.client:request("thread/start", request, function(request_err, result)
            if not request_err and result then
                local thread_obj = result_thread(result)
                local thread_id = result_thread_id(result)
                if thread_obj then
                    M._upsert_thread(thread_obj)
                elseif thread_id then
                    M._upsert_thread({ id = thread_id })
                end

                if thread_id then
                    M._set_project_current(root, thread_id, nil)
                end
                M._emit()
            end

            if callback then
                callback(request_err, result)
            end
        end)
    end)
end

--- Resume an existing thread by id and keep caller project as authoritative.
---@param thread_id string
---@param opts? CodexThreadOpts|fun(err: CodexError|nil, result: CodexThreadResponse|nil)
---@param callback? fun(err: CodexError|nil, result: CodexThreadResponse|nil)
function M.resume_thread(thread_id, opts, callback)
    if type(opts) == "function" then
        callback = opts
        opts = {}
    end
    opts = opts or {}
    local root = normalize_project_root(opts.project_root)
    M.set_current_project(root)

    -- Ensure transport is ready before sending thread/resume request.
    M._ensure_client(function(err)
        if err then
            if callback then
                callback(err, nil)
            end
            return
        end

        -- Resume thread in backend and reconcile local project/thread mappings.
        M.client:request("thread/resume", { threadId = thread_id }, function(request_err, result)
            if not request_err then
                local thread_obj = result_thread(result)
                local resolved_thread_id = result_thread_id(result) or thread_id
                if thread_obj then
                    M._upsert_thread(thread_obj)
                elseif resolved_thread_id then
                    M._upsert_thread({ id = resolved_thread_id })
                end

                if resolved_thread_id then
                    local mapped_root = M._thread_project_root(resolved_thread_id)
                    -- Keep the explicit caller root authoritative for current context.
                    if root ~= "" then
                        M._set_project_current(root, resolved_thread_id, nil)
                        if mapped_root ~= "" and mapped_root ~= root then
                            M._set_project_current(mapped_root, resolved_thread_id, nil)
                        end
                    else
                        M._set_project_current(mapped_root, resolved_thread_id, nil)
                    end
                end
                M._emit()
            end

            if callback then
                callback(request_err, result)
            end
        end)
    end)
end

--- List recent threads for an optional project filter.
---@param params? CodexThreadListParams
---@param callback? fun(err: CodexError|nil, result: CodexThreadListResult|nil)
function M.list_threads(params, callback)
    params = params or {}
    local root = normalize_project_root(params.project_root)
    M.set_current_project(root)

    -- Ensure transport is ready before querying thread list.
    M._ensure_client(function(err)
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

        -- Request a filtered thread list and keep the local cache in sync.
        M.client:request("thread/list", request, function(request_err, result)
            if not request_err and result then
                local filtered = {}
                for _, thread_obj in ipairs(result.data or {}) do
                    M._upsert_thread(thread_obj)
                    if M._thread_project_root(thread_obj.id) == root then
                        table.insert(filtered, thread_obj)
                    end
                end
                result.data = filtered
                M._emit()
            end

            if callback then
                callback(request_err, result)
            end
        end)
    end)
end

--- Infer the likely project root backing a thread using known metadata fields.
---@param thread_obj CodexThreadRecord
---@return string
local function inferred_thread_root(thread_obj)
    local thread_root = thread_obj and (thread_obj.cwd or thread_obj.projectRoot) or nil
    if not thread_root or thread_root == "" then
        return ""
    end

    return normalize_project_root(thread_root)
end

--- Produce a descending sort key for threads from activity timestamps.
---@param thread_obj CodexThreadRecord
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

--- Ensure a usable thread is selected for chat, resuming or creating as needed.
---@param root string
---@param callback fun(err: CodexError|nil, result: CodexThreadResponse|nil)
function M.ensure_chat_thread(root, callback)
    M.set_current_project(root)

    local current = M.current_thread(root)
    if current then
        callback(nil, { thread = current, source = "current" })
        return
    end

    -- Ensure transport is ready before selecting/creating chat thread.
    M._ensure_client(function(err)
        if err then
            callback(err, nil)
            return
        end

        --- Start a new thread and include list failure details if creation also fails.
        ---@param list_err CodexError|nil
        local function create_thread(list_err)
            -- Create a fallback thread when no candidate can be resumed.
            -- Start a fresh thread and select it for the chat bootstrap path.
            M.start_thread({ project_root = root }, function(start_err, start_result)
                if start_err then
                    local message = describe_rpc_error("thread/start", start_err)
                    if list_err then
                        message = ("%s; %s"):format(describe_rpc_error("thread/list", list_err), message)
                    end
                    callback({ message = message }, nil)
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
        end

        local request = {
            archived = false,
            limit = config.get().thread_list_limit,
        }
        if root ~= "" then
            request.cwd = root
        end

        -- Load candidates and pick a resume target before falling back to create.
        -- Fetch candidate threads and rank by most recent activity.
        M.client:request(
            "thread/list",
            request,
            -- Handle thread/list response and continue chat-thread bootstrap flow.
            function(request_err, result)
                -- Process candidate list response and continue bootstrap decision.
                if request_err then
                    create_thread(request_err)
                    return
                end

                local threads = result and result.data or {}
                for _, thread_obj in ipairs(threads) do
                    M._upsert_thread(thread_obj)
                end

                -- Prefer most recently active threads when scanning candidates.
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
                    -- Use candidate thread and report bootstrap selection errors if required.
                    -- Resume candidate thread and verify bootstrap selection.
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

                -- No suitable candidate, so create and use a new thread.
                create_thread(nil)
        end)
    end)
end

--- Fetch full thread data and turns to hydrate local state.
---@param thread_id string
---@param opts? CodexThreadOpts|fun(err: CodexError|nil, result: CodexThreadResponse|nil)
---@param callback? fun(err: CodexError|nil, result: CodexThreadResponse|nil)
function M.read_thread(thread_id, opts, callback)
    if type(opts) == "function" then
        callback = opts
        opts = {}
    end
    opts = opts or {}
    local root = normalize_project_root(opts.project_root)
    M.set_current_project(root)

    -- Ensure transport is ready before reading thread history.
    M._ensure_client(function(err)
        if err then
            if callback then
                callback(err, nil)
            end
            return
        end

        -- Fetch thread metadata, then page persisted turn history into local cache.
        M.client:request("thread/read", { threadId = thread_id }, function(request_err, result)
            local thread_obj = result_thread(result)
            if not request_err and thread_obj then
                M._upsert_thread(thread_obj)
                local mapped_root = M._thread_project_root(thread_obj.id)
                if root ~= "" then
                    M._set_project_current(root, thread_obj.id, nil)
                    if mapped_root ~= "" and mapped_root ~= root then
                        M._set_project_current(mapped_root, thread_obj.id, nil)
                    end
                else
                    M._set_project_current(mapped_root, thread_obj.id, nil)
                end

                local thread_id_for_history = thread_obj.id or result_thread_id(result) or thread_id
                if thread_id_for_history then
                    M.list_thread_turns(thread_id_for_history, { project_root = root }, function(list_err, list_result)
                        if is_unmaterialized_thread_error(list_err) then
                            list_err = nil
                            list_result = { data = {} }
                        end

                        if not list_err and list_result and type(list_result.data) == "table" then
                            local stored_thread = M.state.threads[thread_id_for_history]
                            if stored_thread then
                                stored_thread.turns = vim.deepcopy(list_result.data)
                            end
                        end

                        M._emit()

                        if callback then
                            if list_err then
                                callback(list_err, nil)
                            else
                                callback(request_err, result)
                            end
                        end
                    end)
                    return
                end

                M._emit()
            end

            if callback then
                callback(request_err, result)
            end
        end)
    end)
end

--- Page through the full persisted turn history for a thread and merge it into local cache.
---@param thread_id string
---@param opts? CodexThreadOpts|fun(err: CodexError|nil, result: CodexThreadTurnsListResult|nil)
---@param callback? fun(err: CodexError|nil, result: CodexThreadTurnsListResult|nil)
function M.list_thread_turns(thread_id, opts, callback)
    if type(opts) == "function" then
        callback = opts
        opts = {}
    end
    opts = opts or {}

    local root = normalize_project_root(opts.project_root)
    M.set_current_project(root)

    -- Ensure transport is ready before paging the thread history.
    M._ensure_client(function(err)
        if err then
            if callback then
                callback(err, nil)
            end
            return
        end

        local accumulated = {}
        local seen_turns = {}

        local function load_page(cursor)
            local request = {
                threadId = thread_id,
                itemsView = "full",
                sortDirection = "asc",
            }
            if cursor and cursor ~= "" then
                request.cursor = cursor
            end

            -- Request one page of turn history and continue until the server reports exhaustion.
            M.client:request("thread/turns/list", request, function(request_err, result)
                if request_err then
                    if is_unmaterialized_thread_error(request_err) then
                        if callback then
                            callback(nil, { data = {} })
                        end
                        return
                    end

                    if callback then
                        callback(request_err, nil)
                    end
                    return
                end

                local payload = result_turns_list(result)
                if type(payload) ~= "table" then
                    if callback then
                        callback(nil, { data = accumulated })
                    end
                    return
                end

                for _, turn in ipairs(payload.data or {}) do
                    if turn and turn.id and not seen_turns[turn.id] then
                        seen_turns[turn.id] = true
                        table.insert(accumulated, turn)
                    end
                    M._upsert_turn(thread_id, turn)
                end

                M._emit()

                local next_cursor = payload.nextCursor
                if type(next_cursor) == "string" and next_cursor ~= "" then
                    load_page(next_cursor)
                    return
                end

                if callback then
                    callback(nil, {
                        data = accumulated,
                        nextCursor = payload.nextCursor,
                        backwardsCursor = payload.backwardsCursor,
                    })
                end
            end)
        end

        load_page(nil)
    end)
end

--- Start a turn in the current thread, creating one first when none exists.
---@param input string|CodexItemRecord[]
---@param opts? CodexTurnStartOpts
---@param callback? fun(err: CodexError|nil, result: CodexThreadResponse|nil)
function M.start_turn(input, opts, callback)
    opts = opts or {}
    local root = normalize_project_root(opts.project_root)
    M.set_current_project(root)

    -- Send the start-turn request after resolving a thread id.
    local function send(thread_id)
        local items = type(input) == "string" and { { type = "text", text = input } } or input
        local request = vim.tbl_extend("force", opts, {
            threadId = thread_id,
            input = items,
        })
        request.project_root = nil
        if root ~= "" and not request.cwd then
            request.cwd = root
        end

        -- Send the request and sync local state with the returned turn.
        -- Kick off a turn request for the prepared thread.
        M.client:request("turn/start", request, function(request_err, result)
            if not request_err and result and result.turn then
                M._set_project_current(root, thread_id, result.turn.id)
                M._upsert_turn(thread_id, result.turn)
                M._emit()
            end

            if callback then
                callback(request_err, result)
            end
        end)
    end

    -- Ensure transport is ready before creating a missing thread or sending the first turn.
    M._ensure_client(function(err)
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

        -- Need a thread first; start one then continue with the original input.
        -- Create missing thread first so we can safely send the first turn.
        -- Create the thread and retry start-turn once id is available.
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

--- Request interruption of the current active turn if one exists.
---@param opts? CodexThreadOpts|fun(err: CodexError|nil, result: CodexThreadResponse|nil)
---@param callback? fun(err: CodexError|nil, result: CodexThreadResponse|nil)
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

    -- Forward a turn/interrupt request for the current thread-turn pair.
    M.client:request("turn/interrupt", {
        threadId = thread_id,
        turnId = turn_id,
    }, callback)
end

--- Return currently selected thread for the requested or current project.
---@param project_root? string
---@return CodexThreadRecord|nil
function M.current_thread(project_root)
    local root = normalize_project_root(project_root or M.state.current_project_root)
    local state = M._ensure_project_state(root)
    return state.thread_id and M.state.threads[state.thread_id] or nil
end

--- Return turns for the active thread ordered from oldest to newest.
---@param project_root? string
---@return CodexTurnRecord[]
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

    -- Keep visible history sorted oldest-first for predictable chat rendering.
    table.sort(turns, function(left, right)
        return tostring(left.startedAt or left.id) < tostring(right.startedAt or right.id)
    end)

    return turns
end

return M
