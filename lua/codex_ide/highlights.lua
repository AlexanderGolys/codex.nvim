---@alias CodexHighlightColorSource string|integer

---@class CodexHighlightColorRef
---@field from CodexHighlightColorSource|CodexHighlightColorSource[]
---@field attr? "fg"|"bg"|"sp"
---@field adjust? number

---@alias CodexHighlightColor string|integer|CodexHighlightColorRef|CodexHighlightColor[]

---@class CodexHighlightSpec
---@field link? string
---@field fg? CodexHighlightColor|false
---@field bg? CodexHighlightColor|false
---@field sp? CodexHighlightColor|false
---@field bold? boolean
---@field italic? boolean
---@field underline? boolean
---@field undercurl? boolean
---@field reverse? boolean
---@field strikethrough? boolean
---@field default? boolean
---@field force? boolean

---@class CodexHighlights
---@field specs table<string, CodexHighlightSpec>
local M = {}

local NORMAL_FG = { from = "Normal", attr = "fg" }
local NORMAL_BG = { from = "Normal", attr = "bg" }
local COMMENT_FG = { from = "Comment", attr = "fg" }
local TITLE_FG = { from = "Title", attr = "fg" }
local CHAT_INPUT_BG = { from = { "NormalFloat", "Normal" }, attr = "bg", adjust = -0.16 }
local CHAT_ITEM_BG = { from = { "NormalFloat", "Normal" }, attr = "bg", adjust = 0.08 }

M.specs = {
    CodexChatNormal = {
        fg = NORMAL_FG,
        bg = NORMAL_BG,
    },
    CodexChatInput = {
        bg = CHAT_INPUT_BG,
    },
    CodexChatInputText = {
        fg = NORMAL_FG,
        bg = CHAT_INPUT_BG,
    },
    CodexChatInputPlaceholder = {
        fg = COMMENT_FG,
        bg = CHAT_INPUT_BG,
    },
    CodexChatUserMessage = {
        link = "Normal",
    },
    CodexChatUserMessageTitle = {
        link = "Normal",
    },
    CodexChatItem = {
        bg = CHAT_ITEM_BG,
    },
    CodexChatItemTitle = {
        fg = TITLE_FG,
        bg = CHAT_ITEM_BG,
        bold = true,
    },
    CodexChatItemMuted = {
        fg = COMMENT_FG,
        bg = CHAT_ITEM_BG,
    },
    CodexFloatBorder = {
        link = "FloatBorder",
    },
    CodexFloatTitle = {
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
    return type(name) == "string" and vim.startswith(name, "Codex")
end

---@param spec CodexHighlightSpec
---@return CodexHighlightSpec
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

---@param value CodexHighlightColor|false|nil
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

---@param spec CodexHighlightSpec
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

---@return table<string, CodexHighlightSpec>
--- Copy every built-in Codex highlight definition.
local function copy_groups()
    local groups = {}
    for name, spec in pairs(M.specs) do
        groups[name] = copy_spec(spec)
    end

    return groups
end

---@param spec CodexHighlightSpec
---@param background CodexHighlightColor|false|nil
---@return CodexHighlightSpec
--- Apply a configured background to a copied Codex highlight spec.
local function with_background(spec, background)
    local copy = copy_spec(spec)
    if background ~= false and background ~= nil then
        copy.link = nil
        copy.bg = background
    end

    return copy
end

---@param spec CodexHighlightSpec
---@param background CodexHighlightColor|false|nil
---@param foreground CodexHighlightColor|false|nil
---@param bold? boolean
---@return CodexHighlightSpec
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

---@param groups table<string, CodexHighlightSpec>
---@param name string
---@param spec CodexHighlightSpec
--- Replace one copied Codex highlight definition by its concrete group name.
local function set_spec(groups, name, spec)
    assert(is_codex_group(name), ("attempted to define non-Codex highlight group: %s"):format(name))
    groups[name] = spec
end

---@param style CodexChatWindowStyleConfig|false
---@return table<string, CodexHighlightSpec>
--- Build the Codex highlight table from built-in names plus user style.
local function groups_for_style(style)
    local groups = copy_groups()
    if not style then
        return groups
    end

    set_spec(groups, "CodexChatNormal", with_background(groups.CodexChatNormal, style.background))
    set_spec(groups, "CodexChatInput", with_background(groups.CodexChatInput, style.input_background))
    set_spec(groups, "CodexChatInputText", with_background(groups.CodexChatInputText, style.input_background))
    set_spec(
        groups,
        "CodexChatInputPlaceholder",
        with_text_style(groups.CodexChatInputPlaceholder, style.input_background, style.input_placeholder)
    )
    set_spec(groups, "CodexChatItem", with_background(groups.CodexChatItem, style.item_background))
    set_spec(
        groups,
        "CodexChatItemTitle",
        with_text_style(groups.CodexChatItemTitle, style.item_background, style.item_title, true)
    )
    set_spec(
        groups,
        "CodexChatItemMuted",
        with_text_style(groups.CodexChatItemMuted, style.item_background, style.item_muted)
    )

    return groups
end

---@param style CodexChatWindowStyleConfig|false
--- Define every Codex highlight group by its concrete group name.
function M.define(style)
    for name, spec in pairs(groups_for_style(style)) do
        assert(is_codex_group(name), ("attempted to define non-Codex highlight group: %s"):format(name))
        vim.api.nvim_set_hl(0, name, resolve_spec(spec))
    end
end

---@param style CodexChatWindowStyleConfig|false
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
