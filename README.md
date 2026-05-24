# codex-ide.nvim

`codex-ide.nvim` is a new standalone Neovim plugin aimed at becoming the closest practical equivalent of the official Codex IDE extensions for VS Code-compatible editors, but adapted to Neovim.

This project is intentionally **not** a continuation of `clodex.nvim`'s original product shape. `clodex.nvim` grew around terminal/session orchestration, prompt queues, and project-local workflow management. This new plugin has a different center:

- reproduce the official Codex IDE extension model as closely as practical
- use Codex-native concepts such as `thread`, `turn`, `item`, `review`, and `approval`
- make Neovim act like a real Codex IDE client
- keep Neovim-side Lua focused on Codex state, context, and terminal TUI hosting

## Product Intent

The goal is to build a real Codex IDE client for Neovim, not just a smarter terminal wrapper.

That means the plugin should eventually provide:

- native editor actions for attaching current file, visual selection, diagnostics, and other context
- native review/diff entry points
- native approval-related flows where practical
- alignment with the official Codex IDE extension's commands, settings, and overall model

The conversation/chat surface is important, but not the first architectural priority. The first priority is matching the same Codex-facing interface family and interaction model that the official extensions use.

## What This Should Realize

Based on the design discussion that led to this repo, this project should realize the following:

1. Neovim should become a first-class Codex client.
2. The official Codex IDE extension for VS Code should be treated as the main reference implementation and product spec.
3. The Rust/Ratatui TUI should own chat presentation, picker overlays, settings panels, and debug visibility.
4. Lua should remain the Codex/app-server host adapter and Neovim integration layer, not a parallel UI renderer.
5. Codex-specific state and workflow should remain project-owned:
   - Codex transport/client integration
   - thread/turn/item/review/approval model
   - context attachment semantics
   - high-level workflow coordination
6. Chat polish belongs in the Rust TUI, with Lua translating Codex state into the generic TUI protocol.
7. The plugin should stay close enough to OpenAI's IDE-extension vision that it would be recognizable as a serious Neovim Codex IDE effort.

## Architectural Direction

This repo should be developed around these principles:

- Follow the official Codex IDE extension definition as closely as possible.
- Prefer Codex-native concepts over wrapper-era terminology such as `workspace`.
- Build a fresh architecture instead of forcing the old `clodex.nvim` structure to evolve into something it was not designed to be.
- Keep Lua UI-free except for hosting the terminal buffer/window that runs the Rust TUI.

## Dependency Philosophy

Dependencies are welcome when they reduce protocol, job, or editor-integration plumbing.

Good dependency targets:

- terminal presentation helpers
- notifications
- protocol/job/plumbing helpers

Areas that should stay owned by this project:

- Codex-facing model and semantics
- thread, turn, item, review, and approval state
- editor-to-Codex context attachment behavior
- high-level IDE workflow

## Configuration

Call `setup` with only the options you want to override:

```lua
require("codex_ide").setup({
    codex_cmd = "codex",
    tui_cmd = { "cargo", "run", "--quiet", "-p", "codex-ide-tui", "--", "--embedded" },
    notify = true,
    thread_list_limit = 50,
    project = {
        -- Optional custom resolver. Return an absolute root path.
        -- resolver = function(bufnr) ... end,
        root_markers = { ".git" },
    },
    integrations = {
        lualine = false,
    },
    chat_window = {
        position = "left",
        width = 0.3,
        height = 1.0,
        border = "single",
        enter = true,
        input_placeholder = "Message Codex",
    },
    keymaps = {
        toggle_chat = "<leader>kk",
    },
})
```

`chat_window.position` accepts `"left"`, `"right"`, `"top"`, `"bottom"`, `"float"`, or `"floating"`. Width and height may be fractions of the editor size or absolute cell counts, and visible chat windows reapply those dimensions when Neovim or the chat split is resized. Anchored positions open as real Neovim splits, while `"float"` and `"floating"` use a floating window.

Statusline plugins can skip the embedded TUI terminal through the stable `codex-ide-tui` filetype. For lualine, wrap setup options with the integration helper:

```lua
require("lualine").setup(require("codex_ide").lualine().extend_config({
    options = {
        -- existing lualine options
    },
}))
```

If lualine is configured before `codex-ide.nvim` loads, call `require("codex_ide").lualine().apply()` after both plugins are available to reapply the current lualine config with Codex chat disabled for winbar and, when lualine is not using global statusline mode, statusline.
Alternatively, set `integrations.lualine = true` in `codex_ide.setup(...)` when lualine is already loaded before Codex IDE setup runs.

Set `keymaps = false` or `keymaps.toggle_chat = false` to disable the default outer toggle mapping. `keymaps.toggle_chat` is registered in normal, insert, and terminal mode so the same mapping can toggle chat from editor and terminal contexts.

## Generic Chat TUI Frontend

The repository includes an experimental provider-neutral terminal chat frontend in `crates/codex-ide-tui`. It is a Rust/Ratatui UI process, not a Codex CLI wrapper and not a Codex app-server backend. The same app can start in standalone fullscreen mode or embedded mode. Standalone mode owns the alternate screen; embedded mode uses a fixed Ratatui viewport sized to the host terminal buffer. A host such as the current Lua Codex adapter is responsible for backend semantics.

`:CodexChat` and `:CodexToggle` launch the embedded Ratatui frontend in a Neovim terminal split using the configured chat geometry. The Lua host adapter starts a local bridge, sends visible thread state into the TUI, and routes submit, interrupt, and close intents back to Codex app-server. Override `tui_cmd` if you install or build the TUI binary somewhere else.

Run the frontend in standalone demo mode:

```sh
cargo run -p codex-ide-tui
```

Run the same frontend with embedded behavior:

```sh
cargo run -p codex-ide-tui -- --embedded
```

When driven by a host, the TUI connects to a newline-delimited JSON bridge using `CODEX_IDE_BRIDGE_HOST`, `CODEX_IDE_BRIDGE_PORT`, and optional `CODEX_IDE_BRIDGE_TOKEN`. The protocol carries generic UI events such as `entry_append`, `entry_patch`, `status_set`, `composer_set`, `queue_patch`, and `picker_open`; user intent flows back as `submit`, `steer`, `queue_add`, `interrupt`, `pick`, and `close`.

When the terminal is wide enough, the TUI shows a compact debug panel in the upper-right corner with the thread label, conversation/run state, host mode, composer mode, model, project, context, entry counts, and queue size known to the frontend. Press `?` in the TUI to open the keymap reference overlay; press `Esc` or `?` again to close it.

Press `Ctrl-O` to open runtime settings. The settings picker only shows values that can be changed while the app is running. `Message margin` is a non-negative number adjusted with Left/Right arrows; launch-only settings such as embedded/fullscreen terminal mode are not shown there.

Use `:CodexAttachFile [prompt]` to send the current file as text context to the active thread. Use a ranged `:CodexAttachSelection [prompt]` to send selected lines as text context, for example from visual mode with `:'<,'>CodexAttachSelection explain this`. In the chat TUI, type `@` plus part of a project file path and press Tab to accept a static file completion; submitted `@path` references are expanded into file context before `turn/start`. `:CodexSend` uses the same `@path` expansion. These flows keep file context as ordinary `turn/start` text input rather than app/plugin mentions.

Project detection defaults to: current buffer LSP root, then git root, then configured `project.root_markers`, then process `cwd` as a final fallback. Thread context is project-scoped, so one Neovim instance can keep separate active Codex threads for multiple projects at once.
Thread project-root normalization is now resolved through an internal helper in `codex_ide.thread`, so chat open and thread setup remain stable even if external module state mutates exported function fields at runtime.
Opening chat creates the terminal TUI immediately, then ensures a selected thread in the background: it reuses the current project thread when present, otherwise resumes the newest matching project thread, falls back to a global thread when no project root is available, and creates a new thread only when none of those exist. While bootstrap is pending, the TUI shows a preparing state and blocks sending; if bootstrap fails, the window stays open with the thread/list or thread/start error visible.
Thread root metadata from the backend is normalized defensively, including `file://` URI-shaped objects, so resumed-thread selection does not crash on non-string `cwd` payloads.
Thread bootstrap uses the app-server `cwd` filter for project thread lookup and tolerates backend payload variants for both start and resume paths, including embedded `thread` objects, id-only `threadId` responses, `thread_id` responses, `result`/`data`/`payload` wrappers, and direct thread objects. The bootstrapped thread is re-selected for the active project root before chat continues; if no thread id can be derived, the thread layer reports the backend response shape instead of letting chat continue with no selected thread. Sending the first chat message resolves the active thread id defensively before calling `turn/start`.
Internal thread-state helpers are documented and called as module-level dot functions, which keeps LuaLS annotations aligned with the actual helper signatures and avoids treating the module table as a hidden method argument. The thread layer uses concrete LuaLS classes for thread records, turn records, item records, partial item seeds, and backend response wrappers so editor diagnostics can distinguish cached state from transport payloads.

The old native Markdown chat renderer, Lua debug panels, and Lua thread picker have been removed. `lua/codex_ide/ui/chat.lua` now hosts the terminal TUI, maps Codex thread/item state into generic bridge payloads, routes TUI submit/interrupt/picker/close events back to the app-server adapter, and keeps terminal hide/reopen behavior in Lua.

## Detailed Implementation Plan

### Summary

Create a new standalone Neovim plugin that aims to be the closest practical equivalent of the official Codex IDE extensions, with the official VS Code extension used as the primary product and interface reference.

Core decisions already chosen:

- new repo/project, not a continuation of `clodex.nvim`
- Rust/Ratatui as the chat UI foundation
- follow the official Codex IDE extension model as closely as possible
- prioritize matching the same Codex-facing interfaces and concepts
- defer “great chat UX” until later; initial chat can be basic if the architecture is correct

### Product Direction

The plugin should be a real Codex IDE client for Neovim, not a smarter terminal wrapper.

That means v1 should focus on:

- Codex-native concepts such as `thread`, `turn`, `item`, `review`, and `approval`
- native Neovim actions for attaching context from files and selections
- thread/history/status management from Neovim UI
- review/diff/approval entry points from Neovim
- preserving Codex product identity and alignment with the official IDE vision

Temporary acceptable compromise:

- the conversation/chat surface may be basic at first
- chat polish is a later milestone, not the architectural driver

### Architecture

#### Foundation

- Start from a fresh architecture centered on Codex IDE parity.
- Do not center the design on old `clodex` concepts like queue workspaces or custom project/session wrappers.
- Use the official VS Code extension package as the canonical implementation reference before major design decisions are finalized.

#### UI

- Keep chat, picker overlays, runtime settings, and debug visibility in the Rust/Ratatui TUI.
- Keep Lua UI-free except for creating the Neovim terminal buffer/window that hosts the TUI.

#### Ownership boundaries

Own internally:

- Codex transport/client integration
- thread/turn/review/approval model
- context attachment semantics
- high-level workflow and state coordination

#### Chat strategy

- Use the embedded Rust/Ratatui TUI as the chat/conversation surface.
- Keep Lua as the host adapter that translates Codex state and intents across the bridge.

### Implementation Order

1. Create the new repo and plugin skeleton.
2. Inspect the official VS Code Codex extension package and document:
   - commands
   - settings
   - views
   - runtime interface
   - core model concepts
3. Define the Neovim architecture around the same Codex-facing model.
4. Implement the transport/client layer.
5. Build editor actions for context attachment, review/diff entry points, and approval flows.
6. Expand the Rust TUI protocol for thread/history, status, review, and approval controls.

### Test Plan

- Produce an “official extension parity memo” from package inspection.
- Produce a Codex interface map documenting the client-side concepts the plugin mirrors.
- Validate these end-to-end flows:
  - create/open thread
  - attach current file
  - attach visual selection
  - continue conversation
  - inspect review/diff flow
  - handle approval-related flow
- Validate that Lua remains a host adapter and that interactive UI surfaces stay in the Rust TUI.

### Assumptions

- The official VS Code extension is the best available reference for what this plugin should become.
- Rust/Ratatui is the correct home for chat UI, picker overlays, settings, and debug views.
- Chat quality matters, but getting the Codex-facing interface and product shape right matters more in the first implementation phase.
