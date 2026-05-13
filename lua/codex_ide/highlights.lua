---@alias CodexIdeHighlightColorSource string|integer

---@class CodexIdeHighlightColorRef
---@field from CodexIdeHighlightColorSource|CodexIdeHighlightColorSource[]
---@field attr? "fg"|"bg"|"sp"
---@field adjust? number

---@alias CodexIdeHighlightColor string|integer|CodexIdeHighlightColorRef|CodexIdeHighlightColor[]

---@class CodexIdeHighlightSpec
---@field link? string
---@field fg? CodexIdeHighlightColor|false
---@field bg? CodexIdeHighlightColor|false
---@field sp? CodexIdeHighlightColor|false
---@field bold? boolean
---@field italic? boolean
---@field underline? boolean
---@field undercurl? boolean
---@field reverse? boolean
---@field strikethrough? boolean
---@field default? boolean
---@field force? boolean

---@class CodexIdeHighlights
---@field groups CodexIdeHighlightGroups
---@field specs table<string, CodexIdeHighlightSpec>
local M = {}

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

M.specs = {
    [M.groups.chat_normal] = {
        fg = { from = "Normal", attr = "fg" },
        bg = { from = "Normal", attr = "bg" },
    },
    [M.groups.chat_input] = {
        bg = { from = { "NormalFloat", "Normal" }, attr = "bg", adjust = -0.16 },
    },
    [M.groups.chat_input_text] = {
        fg = { from = "Normal", attr = "fg" },
        bg = { from = { "NormalFloat", "Normal" }, attr = "bg", adjust = -0.16 },
    },
    [M.groups.chat_input_placeholder] = {
        fg = { from = "Comment", attr = "fg" },
        bg = { from = { "NormalFloat", "Normal" }, attr = "bg", adjust = -0.16 },
    },
    [M.groups.chat_user_message] = {
        link = "Normal",
    },
    [M.groups.chat_user_message_title] = {
        link = "Normal",
    },
    [M.groups.chat_item] = {
        bg = { from = { "NormalFloat", "Normal" }, attr = "bg", adjust = 0.08 },
    },
    [M.groups.chat_item_title] = {
        fg = { from = "Title", attr = "fg" },
        bg = { from = { "NormalFloat", "Normal" }, attr = "bg", adjust = 0.08 },
        bold = true,
    },
    [M.groups.chat_item_muted] = {
        fg = { from = "Comment", attr = "fg" },
        bg = { from = { "NormalFloat", "Normal" }, attr = "bg", adjust = 0.08 },
    },
    [M.groups.float_border] = {
        link = "FloatBorder",
    },
    [M.groups.float_title] = {
        link = "FloatTitle",
    },
}

local COLOR_CHANNEL_MAX = 255
local RGB_SHIFT_RED = 16
local RGB_SHIFT_GREEN = 8
local HIGHLIGHT_COPY_KEYS = {
    "blend",
    "bold",
    "italic",
    "underline",
    "undercurl",
    "reverse",
    "strikethrough",
    "default",
    "force",
}

---@param name string
---@return table
--- Read one existing highlight group without following links.
local function get_hl(name)
    if type(name) ~= "string" or name == "" then
        return {}
    end

    local ok, value = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
    if ok then
        return value
    end

    return {}
end

---@param name string
---@return boolean
--- Check whether a highlight group name belongs to codex-ide.nvim.
local function is_codex_group(name)
    return type(name) == "string" and vim.startswith(name, "CodexIde")
end

---@param spec CodexIdeHighlightSpec
---@return CodexIdeHighlightSpec
--- Copy one highlight spec so configured overlays never mutate defaults.
local function copy_spec(spec)
    return vim.tbl_extend("force", {}, spec)
end

---@param value string|integer?
---@return integer?
--- Convert a numeric or #rrggbb color into its integer representation.
local function color_number(value)
    if type(value) == "number" then
        return value
    end
    if type(value) ~= "string" or not value:match("^#%x%x%x%x%x%x$") then
        return nil
    end

    return tonumber(value:sub(2), 16)
end

---@param value any
---@return string|integer?
--- Return literal colors while filtering out highlight-group names.
local function color_literal(value)
    if type(value) == "number" then
        return value
    end
    if type(value) == "string" and color_number(value) then
        return value
    end

    return nil
end

---@param channel integer
---@param adjust number
---@return integer
--- Lighten or darken one RGB channel by a relative amount.
local function adjust_channel(channel, adjust)
    if adjust < 0 then
        return math.max(math.floor(channel * (1 + adjust) + 0.5), 0)
    end

    return math.min(math.floor(channel + (COLOR_CHANNEL_MAX - channel) * adjust + 0.5), COLOR_CHANNEL_MAX)
end

---@param value string|integer?
---@param adjust? number
---@return string|integer?
--- Apply a relative adjustment to a resolved color literal.
local function adjusted_color(value, adjust)
    if type(adjust) ~= "number" or adjust == 0 then
        return value
    end

    local color = color_number(value)
    if not color then
        return value
    end

    local red = math.floor(color / 2 ^ RGB_SHIFT_RED) % (COLOR_CHANNEL_MAX + 1)
    local green = math.floor(color / 2 ^ RGB_SHIFT_GREEN) % (COLOR_CHANNEL_MAX + 1)
    local blue = color % (COLOR_CHANNEL_MAX + 1)
    return adjust_channel(red, adjust) * 2 ^ RGB_SHIFT_RED
        + adjust_channel(green, adjust) * 2 ^ RGB_SHIFT_GREEN
        + adjust_channel(blue, adjust)
end

---@param value CodexIdeHighlightColor|false|nil
---@param attr "fg"|"bg"|"sp"
---@return string|integer?
--- Resolve literal, linked, fallback-list, and adjusted highlight colors.
local function resolve_color(value, attr)
    if value == false or value == nil then
        return nil
    end

    local literal = color_literal(value)
    if literal ~= nil then
        return literal
    end

    if type(value) ~= "table" then
        return nil
    end

    if value.from == nil then
        for _, candidate in ipairs(value) do
            local resolved = resolve_color(candidate, attr)
            if resolved ~= nil then
                return resolved
            end
        end
        return nil
    end

    local source_attr = value.attr or attr

    ---@param source any
    ---@return string|integer?
    local function resolve_source(source)
        local source_literal = color_literal(source)
        if source_literal ~= nil then
            return adjusted_color(source_literal, value.adjust)
        end

        local source_value = type(source) == "string" and get_hl(source)[source_attr] or nil
        if source_value ~= nil then
            return adjusted_color(source_value, value.adjust)
        end

        return nil
    end

    if vim.islist(value.from) then
        for _, source in ipairs(value.from) do
            local resolved = resolve_source(source)
            if resolved ~= nil then
                return resolved
            end
        end
        return nil
    end

    return resolve_source(value.from)
end

---@param spec CodexIdeHighlightSpec
---@return vim.api.keyset.highlight
--- Convert a Codex highlight spec into the Neovim set_hl shape.
local function resolve_spec(spec)
    local resolved = {}
    if type(spec) ~= "table" then
        return resolved
    end

    if spec.link then
        resolved.link = spec.link
    end

    resolved.fg = resolve_color(spec.fg, "fg")
    resolved.bg = resolve_color(spec.bg, "bg")
    resolved.sp = resolve_color(spec.sp, "sp")

    for _, key in ipairs(HIGHLIGHT_COPY_KEYS) do
        if spec[key] ~= nil then
            resolved[key] = spec[key]
        end
    end

    return resolved
end

---@return table<string, CodexIdeHighlightSpec>
--- Copy every built-in Codex highlight definition.
local function copy_groups()
    local groups = {}
    for name, spec in pairs(M.specs) do
        groups[name] = copy_spec(spec)
    end

    return groups
end

---@param spec CodexIdeHighlightSpec
---@param background CodexIdeHighlightColor|false|nil
---@return CodexIdeHighlightSpec
--- Apply a configured background to a copied Codex highlight spec.
local function with_background(spec, background)
    local copy = copy_spec(spec)
    if background ~= false and background ~= nil then
        copy.link = nil
        copy.bg = background
    end

    return copy
end

---@param spec CodexIdeHighlightSpec
---@param background CodexIdeHighlightColor|false|nil
---@param foreground CodexIdeHighlightColor|false|nil
---@param bold? boolean
---@return CodexIdeHighlightSpec
--- Apply configured text styling to a copied Codex highlight spec.
local function with_text_style(spec, background, foreground, bold)
    local copy = with_background(spec, background)
    if foreground ~= false and foreground ~= nil then
        copy.link = nil
        copy.fg = foreground
    end
    if bold then
        copy.link = nil
        copy.bold = true
    end

    return copy
end

---@param groups table<string, CodexIdeHighlightSpec>
---@param name string
---@param spec CodexIdeHighlightSpec
--- Replace one copied Codex highlight definition by its concrete group name.
local function set_spec(groups, name, spec)
    assert(is_codex_group(name), ("attempted to define non-Codex highlight group: %s"):format(name))
    groups[name] = spec
end

---@param style CodexIdeChatWindowStyleConfig|false
---@return table<string, CodexIdeHighlightSpec>
--- Build the Codex highlight table from built-in names plus user style.
local function groups_for_style(style)
    local groups = copy_groups()
    if not style then
        return groups
    end

    set_spec(groups, M.groups.chat_normal, with_background(groups[M.groups.chat_normal], style.background))
    set_spec(groups, M.groups.chat_input, with_background(groups[M.groups.chat_input], style.input_background))
    set_spec(groups, M.groups.chat_input_text, with_background(groups[M.groups.chat_input_text], style.input_background))
    set_spec(
        groups,
        M.groups.chat_input_placeholder,
        with_text_style(groups[M.groups.chat_input_placeholder], style.input_background, style.input_placeholder)
    )
    set_spec(groups, M.groups.chat_item, with_background(groups[M.groups.chat_item], style.item_background))
    set_spec(
        groups,
        M.groups.chat_item_title,
        with_text_style(groups[M.groups.chat_item_title], style.item_background, style.item_title, true)
    )
    set_spec(
        groups,
        M.groups.chat_item_muted,
        with_text_style(groups[M.groups.chat_item_muted], style.item_background, style.item_muted)
    )

    return groups
end

---@param style CodexIdeChatWindowStyleConfig|false
--- Define every Codex highlight group by its concrete group name.
function M.define(style)
    for name, spec in pairs(groups_for_style(style)) do
        assert(is_codex_group(name), ("attempted to define non-Codex highlight group: %s"):format(name))
        vim.api.nvim_set_hl(0, name, resolve_spec(spec))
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

M.define(nil)

return M
