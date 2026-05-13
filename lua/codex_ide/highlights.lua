---@class CodexIdeHighlightGroups
---@field chat_normal string
---@field chat_input string
---@field chat_input_text string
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
    chat_input_text = "CodexIdeChatInputText",
    chat_input_placeholder = "CodexIdeChatInputPlaceholder",
    chat_user_message = "CodexIdeChatUserMessage",
    chat_user_message_title = "CodexIdeChatUserMessageTitle",
    chat_item = "CodexIdeChatItem",
    chat_item_title = "CodexIdeChatItemTitle",
    chat_item_muted = "CodexIdeChatItemMuted",
    float_border = "CodexIdeFloatBorder",
    float_title = "CodexIdeFloatTitle",
}

---@type table<string, boolean>
local owned_groups = {}

for _, group in pairs(M.groups) do
    owned_groups[group] = true
end

---@param group string
---@param definition table
--- Define one plugin-owned highlight group and reject accidental foreign targets.
local function set_group(group, definition)
    assert(owned_groups[group], ("attempted to define non-Codex highlight group: %s"):format(group))
    vim.api.nvim_set_hl(0, group, definition)
end

---@param group string
---@param background string|false|nil
---@param fallback string
--- Define a background highlight or fall back to a linked editor group.
local function define_background(group, background, fallback)
    if background == false or background == nil then
        set_group(group, { link = fallback })
        return
    end

    set_group(group, { bg = background })
end

---@param style CodexIdeChatWindowStyleConfig|false
---@param background string|false|nil
---@param foreground string|false|nil
---@param fallback string
---@param bold? boolean
---@return table
--- Build a complete highlight definition using configured colors or a fallback link.
local function text_definition(style, background, foreground, fallback, bold)
    if not style or background == false then
        return { link = fallback }
    end

    local definition = {}
    if background ~= nil then
        definition.bg = background
    end
    if foreground ~= false then
        definition.fg = foreground
    end
    if bold then
        definition.bold = true
    end

    if not next(definition) then
        return { link = fallback }
    end

    return definition
end

---@param style CodexIdeChatWindowStyleConfig|false
--- Define every plugin-owned highlight group from configured chat style or fallbacks.
function M.define(style)
    define_background(M.groups.chat_normal, style and style.background, "Normal")
    define_background(M.groups.chat_input, style and style.input_background, "Normal")
    define_background(M.groups.chat_input_text, style and style.input_background, "Normal")
    set_group(M.groups.chat_input_placeholder, text_definition(
        style,
        style and style.input_background,
        style and style.input_placeholder,
        "Comment"
    ))

    set_group(M.groups.chat_user_message, { link = "Normal" })
    set_group(M.groups.chat_user_message_title, { link = "Normal" })

    define_background(M.groups.chat_item, style and style.item_background, "NormalFloat")
    set_group(M.groups.chat_item_title, text_definition(
        style,
        style and style.item_background,
        style and style.item_title,
        "Title",
        true
    ))
    set_group(M.groups.chat_item_muted, text_definition(
        style,
        style and style.item_background,
        style and style.item_muted,
        "Comment"
    ))

    set_group(M.groups.float_border, { link = "FloatBorder" })
    set_group(M.groups.float_title, { link = "FloatTitle" })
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

M.define(nil)

return M
