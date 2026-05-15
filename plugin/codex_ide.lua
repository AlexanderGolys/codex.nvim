if vim.g.loaded_codex == 1 then
    return
end

vim.g.loaded_codex = 1

require("codex_ide").setup()
