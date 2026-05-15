local config = require("codex_ide.config")
local Snacks = require("snacks")
local uv = vim.uv or vim.loop

local M = {}

--- Normalize an input buffer handle, falling back to the current buffer.
---@param bufnr integer|nil
---@return integer
local function normalize_bufnr(bufnr)
    if type(bufnr) == "number" and bufnr > 0 then
        return bufnr
    end

    return vim.api.nvim_get_current_buf()
end

--- Ask active LSP clients for a workspace root for this buffer.
---@param bufnr integer
---@return string|nil
local function lsp_root(bufnr)
    local clients = vim.lsp.get_clients({ bufnr = bufnr })
    for _, client in ipairs(clients) do
        for _, folder in ipairs(client.workspace_folders or {}) do
            if folder.name and folder.name ~= "" then
                return folder.name
            end
        end

        if client.config and client.config.root_dir and client.config.root_dir ~= "" then
            return client.config.root_dir
        end
    end

    return nil
end

--- Resolve a git root path from buffer filename or current working directory.
---@param bufnr integer
---@return string|nil
local function git_root(bufnr)
    local file = vim.api.nvim_buf_get_name(bufnr)
    local start = file ~= "" and vim.fs.dirname(file) or uv.cwd()
    if not start then
        return nil
    end

    local root = Snacks.git.get_root(start) or vim.fs.root(start, ".git")
    if root and root ~= "" then
        return root
    end

    return nil
end

--- Resolve a marker-based project root using configured file markers.
---@param bufnr integer
---@return string|nil
local function marker_root(bufnr)
    local markers = config.get().project.root_markers or {}
    if #markers == 0 then
        return nil
    end

    local file = vim.api.nvim_buf_get_name(bufnr)
    local start = file ~= "" and vim.fs.dirname(file) or uv.cwd()
    if not start then
        return nil
    end

    local root = vim.fs.root(start, markers)
    if root and root ~= "" then
        return root
    end

    return nil
end

--- Normalize a root path, returning nil for empty/invalid inputs.
---@param path string|nil
---@return string|nil
local function normalize_path(path)
    if not path or path == "" then
        return nil
    end

    local normalized = vim.fs.normalize(path)
    if normalized == "" then
        return nil
    end

    return normalized
end

--- Resolve the project root for a buffer using configured/custom fallbacks.
---@param bufnr integer|nil
---@return string|nil
function M.resolve(bufnr)
    local opts = config.get().project or {}
    if type(opts.resolver) == "function" then
        return normalize_path(opts.resolver(bufnr))
    end

    local target = normalize_bufnr(bufnr)
    return normalize_path(lsp_root(target))
        or normalize_path(git_root(target))
        or normalize_path(marker_root(target))
        or normalize_path(uv.cwd())
end

--- Return current project root or empty string for callers that prefer string.
---@param bufnr integer|nil
---@return string
function M.current_project(bufnr)
    return M.resolve(bufnr) or ""
end

--- Return a short human-readable project name from a resolved root path.
---@param project_root string|nil
---@return string
function M.display_name(project_root)
    if not project_root or project_root == "" then
        return "(unknown project)"
    end

    local tail = vim.fs.basename(project_root)
    if tail and tail ~= "" then
        return tail
    end

    return project_root
end

return M
