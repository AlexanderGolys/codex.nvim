---@class CodexIdeHighlightGroups
---@field chat_normal string
---@field chat_input string
---@field chat_input_placeholder string
---@field chat_user_message string
---@field chat_user_message_title string
---@field chat_item string
---@field chat_item_title string
---@field chat_item_muted string
---@field float_border string
---@field float_title string

---@class CodexIdeHighlights
---@field groups CodexIdeHighlightGroups
local M = {}

M.groups = {
    chat_normal = "CodexIdeChatNormal",
    chat_input = "CodexIdeChatInput",
    chat_input_placeholder = "CodexIdeChatInputPlaceholder",
    chat_user_message = "CodexIdeChatUserMessage",
    chat_user_message_title = "CodexIdeChatUserMessageTitle",
    chat_item = "CodexIdeChatItem",
    chat_item_title = "CodexIdeChatItemTitle",
    chat_item_muted = "CodexIdeChatItemMuted",
    float_border = "FloatBorder",
    float_title = "FloatTitle",
}

---@param style CodexIdeChatWindowStyleConfig|false
--- Define plugin-owned highlight groups from the configured chat style.
function M.define(style)
    if not style then
        return
    end

    if style.background ~= false then
        vim.api.nvim_set_hl(0, M.groups.chat_normal, { bg = style.background })
    end

    if style.input_background and style.input_background ~= false then
        vim.api.nvim_set_hl(0, M.groups.chat_input, { bg = style.input_background })
        vim.api.nvim_set_hl(0, M.groups.chat_input_placeholder, {
            bg = style.input_background,
            fg = style.input_placeholder ~= false and style.input_placeholder or nil,
        })
    end

    if style.user_message_background and style.user_message_background ~= false then
        vim.api.nvim_set_hl(0, M.groups.chat_user_message, { bg = style.user_message_background })
        vim.api.nvim_set_hl(0, M.groups.chat_user_message_title, {
            bg = style.user_message_background,
            fg = style.item_title ~= false and style.item_title or nil,
            bold = true,
        })
    end

    if style.item_background and style.item_background ~= false then
        vim.api.nvim_set_hl(0, M.groups.chat_item, { bg = style.item_background })
        vim.api.nvim_set_hl(0, M.groups.chat_item_title, {
            bg = style.item_background,
            fg = style.item_title ~= false and style.item_title or nil,
            bold = true,
        })
        vim.api.nvim_set_hl(0, M.groups.chat_item_muted, {
            bg = style.item_background,
            fg = style.item_muted ~= false and style.item_muted or nil,
        })
    end
end

---@param style CodexIdeChatWindowStyleConfig|false
---@return string|nil
--- Build a sorted winhighlight option value from configured window mappings.
function M.winhighlight(style)
    if not style or style.winhighlight == false then
        return nil
    end

    local parts = {}
    for from, to in pairs(style.winhighlight or {}) do
        table.insert(parts, ("%s:%s"):format(from, to))
    end

    table.sort(parts)
    return table.concat(parts, ",")
end

return M
