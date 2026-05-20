local project = require("codex_ide.project")

local M = {}

---@class CodexContextRange
---@field start_line integer
---@field end_line integer

---@class CodexContextBuildOpts
---@field bufnr integer|nil
---@field prompt string|nil
---@field range CodexContextRange|nil

---@class CodexContextResult
---@field items CodexItemRecord[]
---@field path string
---@field start_line integer|nil
---@field end_line integer|nil

---@param bufnr integer|nil
---@return integer
local function normalize_bufnr(bufnr)
    if type(bufnr) == "number" and bufnr > 0 and vim.api.nvim_buf_is_valid(bufnr) then
        return bufnr
    end

    return vim.api.nvim_get_current_buf()
end

---@param bufnr integer
---@return string
local function buffer_path(bufnr)
    local name = vim.api.nvim_buf_get_name(bufnr)
    if name == "" then
        error("current buffer has no file path")
    end

    return vim.fs.normalize(name)
end

---@param bufnr integer
---@return string
local function buffer_language(bufnr)
    local filetype = vim.bo[bufnr].filetype
    if filetype and filetype ~= "" then
        return filetype
    end

    return "text"
end

---@param path string
---@param bufnr integer
---@return string
local function display_path(path, bufnr)
    local root = project.current_project(bufnr)
    if root ~= "" then
        local relative = vim.fs.relpath(root, path)
        if relative and relative ~= "" then
            return relative
        end
    end

    return path
end

---@param path string
---@param language string
---@param lines string[]
---@param range CodexContextRange|nil
---@return string
local function context_text(path, language, lines, range)
    local header = range
        and ("Attached selection from `%s` lines %d-%d:"):format(path, range.start_line, range.end_line)
        or ("Attached file `%s`:"):format(path)
    local fence = language:gsub("[`%s]", "")
    if fence == "" then
        fence = "text"
    end

    return table.concat({
        header,
        "",
        ("```%s"):format(fence),
        table.concat(lines, "\n"),
        "```",
    }, "\n")
end

---@param prompt string|nil
---@return CodexItemRecord|nil
local function prompt_item(prompt)
    local text = vim.trim(prompt or "")
    if text == "" then
        return nil
    end

    return { type = "text", text = text }
end

---@param opts CodexContextBuildOpts|nil
---@return CodexContextResult
function M.current_file_items(opts)
    opts = opts or {}
    local bufnr = normalize_bufnr(opts.bufnr)
    local path = buffer_path(bufnr)
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local item = {
        type = "text",
        text = context_text(display_path(path, bufnr), buffer_language(bufnr), lines, nil),
    }
    local items = { item }
    local prompt = prompt_item(opts.prompt)
    if prompt then
        table.insert(items, prompt)
    end

    return {
        items = items,
        path = path,
    }
end

---@param opts CodexContextBuildOpts|nil
---@return CodexContextResult
function M.selection_items(opts)
    opts = opts or {}
    local bufnr = normalize_bufnr(opts.bufnr)
    local range = opts.range
    if not range then
        error("selection range is required")
    end

    local line_count = vim.api.nvim_buf_line_count(bufnr)
    local start_line = math.max(1, math.min(range.start_line, line_count))
    local end_line = math.max(1, math.min(range.end_line, line_count))
    if start_line > end_line then
        start_line, end_line = end_line, start_line
    end

    local path = buffer_path(bufnr)
    local normalized_range = {
        start_line = start_line,
        end_line = end_line,
    }
    local lines = vim.api.nvim_buf_get_lines(bufnr, start_line - 1, end_line, false)
    local item = {
        type = "text",
        text = context_text(display_path(path, bufnr), buffer_language(bufnr), lines, normalized_range),
    }
    local items = { item }
    local prompt = prompt_item(opts.prompt)
    if prompt then
        table.insert(items, prompt)
    end

    return {
        items = items,
        path = path,
        start_line = start_line,
        end_line = end_line,
    }
end

return M
