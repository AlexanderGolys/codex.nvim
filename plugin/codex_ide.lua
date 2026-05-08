if vim.g.loaded_codex_ide == 1 then
    return
end

vim.g.loaded_codex_ide = 1

require("codex_ide").setup()
