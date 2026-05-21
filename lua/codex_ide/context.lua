local project = require("codex_ide.project")

local M = {}

---@class CodexContextRange
---@field start_line integer
---@field end_line integer

---@class CodexContextBuildOpts
---@field bufnr integer|nil
---@field prompt string|nil
---@field range CodexContextRange|nil
---@field path string|nil
---@field project_root string|nil

---@class CodexProjectFile
---@field path string
---@field basename string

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
---@return string
local function file_language(path)
    local filetype = vim.filetype.match({ filename = path })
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
---@param root string|nil
---@return string
local function project_display_path(path, root)
    if root and root ~= "" then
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

---@param path string
---@param display string
---@return CodexItemRecord
local function file_context_item(path, display)
    if vim.fn.filereadable(path) ~= 1 then
        error(("file is not readable: %s"):format(path))
    end

    local lines = vim.fn.readfile(path, "b")
    local text = table.concat(lines, "\n")
    if text:find("\0", 1, true) then
        error(("file appears to be binary: %s"):format(path))
    end

    return {
        type = "text",
        text = context_text(display, file_language(path), lines, nil),
    }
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

---@param root string
---@return string[]
local function git_project_files(root)
    local result = vim.fn.systemlist({ "git", "-C", root, "ls-files", "--cached", "--others", "--exclude-standard" })
    if vim.v.shell_error ~= 0 then
        return {}
    end

    local files = {}
    for _, path in ipairs(result) do
        if type(path) == "string" and path ~= "" then
            table.insert(files, path)
        end
    end
    return files
end

---@param root string
---@param dir string
---@param files string[]
local function scan_files(root, dir, files)
    local handle = vim.uv.fs_scandir(dir)
    if not handle then
        return
    end

    while true do
        local name, kind = vim.uv.fs_scandir_next(handle)
        if not name then
            break
        end
        if name ~= ".git" then
            local path = dir .. "/" .. name
            if kind == "file" then
                local relative = vim.fs.relpath(root, path)
                if relative and relative ~= "" then
                    table.insert(files, relative)
                end
            elseif kind == "directory" then
                scan_files(root, path, files)
            end
        end
    end
end

---@param path string
---@return string
local function normalize_reference(path)
    path = path:gsub("^%./", "")
    return path
end

---@param path string
---@return boolean
local function is_absolute(path)
    return path:sub(1, 1) == "/" or path:match("^%a:[/\\]") ~= nil
end

---@param files CodexProjectFile[]
---@return table<string, CodexProjectFile>
---@return table<string, CodexProjectFile|false>
local function file_indexes(files)
    local by_path = {}
    local by_basename = {}
    for _, file in ipairs(files) do
        by_path[file.path] = file
        if by_basename[file.basename] then
            by_basename[file.basename] = false
        else
            by_basename[file.basename] = file
        end
    end
    return by_path, by_basename
end

---@param prompt string
---@return string[]
local function prompt_references(prompt)
    local seen = {}
    local references = {}
    for token in prompt:gmatch("@([%w%._%-%+/]+)") do
        local reference = normalize_reference(token)
        if reference ~= "" and not seen[reference] then
            seen[reference] = true
            table.insert(references, reference)
        end
    end
    return references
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

---@param opts CodexContextBuildOpts
---@return CodexContextResult
function M.file_items(opts)
    opts = opts or {}
    if type(opts.path) ~= "string" or opts.path == "" then
        error("file path is required")
    end

    local root = opts.project_root or project.current_project()
    local path = opts.path
    if not is_absolute(path) then
        if root == "" then
            error(("cannot resolve relative file without project root: %s"):format(path))
        end
        path = root .. "/" .. normalize_reference(path)
    end

    path = vim.fs.normalize(path)
    local item = file_context_item(path, project_display_path(path, root))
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

---@param root string|nil
---@return CodexProjectFile[]
function M.project_files(root)
    root = root or project.current_project()
    if root == "" then
        return {}
    end

    local paths = git_project_files(root)
    if #paths == 0 then
        scan_files(root, root, paths)
    end

    table.sort(paths)

    local files = {}
    local seen = {}
    for _, path in ipairs(paths) do
        local normalized = normalize_reference(path)
        local absolute = vim.fs.normalize(root .. "/" .. normalized)
        if not seen[normalized] and vim.fn.filereadable(absolute) == 1 then
            seen[normalized] = true
            table.insert(files, {
                path = normalized,
                basename = vim.fs.basename(normalized),
            })
        end
    end

    return files
end

---@param opts CodexContextBuildOpts
---@return CodexContextResult
function M.prompt_file_reference_items(opts)
    opts = opts or {}
    local prompt = vim.trim(opts.prompt or "")
    local root = opts.project_root or project.current_project()
    local files = M.project_files(root)
    local by_path, by_basename = file_indexes(files)
    local items = {}
    local first_path = nil

    for _, reference in ipairs(prompt_references(prompt)) do
        local file = by_path[reference] or by_basename[reference]
        if file then
            local absolute = vim.fs.normalize(root .. "/" .. file.path)
            table.insert(items, file_context_item(absolute, file.path))
            first_path = first_path or absolute
        end
    end

    local prompt_record = prompt_item(prompt)
    if prompt_record then
        table.insert(items, prompt_record)
    end

    return {
        items = items,
        path = first_path or "",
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
