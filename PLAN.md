# Codex IDE Neovim Implementation Plan

## Summary

Build `codex-ide.nvim` as a real Neovim Codex IDE client by integrating with
`codex app-server`, not by wrapping the terminal UI or calling the raw OpenAI API
directly.

The app-server protocol is the closest available interface to the official IDE
extension model. It exposes JSON-RPC methods and notifications for Codex-native
concepts such as threads, turns, items, reviews, approvals, filesystem access,
account state, model selection, and streaming updates.

The first version should prioritize the Codex-facing architecture and basic
end-to-end IDE flows. Chat polish can come later.

## Key Decisions

- Use `codex app-server --listen stdio://` as the primary runtime integration.
- Implement the plugin core in Lua and keep Neovim as the main runtime.
- Use generated app-server JSON schemas as the protocol source of truth.
- Treat the official IDE extensions and Codex CLI/TUI as product and behavior
  references, but keep app-server as the API foundation used by this plugin.
- Use `snacks.nvim` as the required UI foundation for pickers, floating panels,
  notifications, and layout primitives.
- Do not build v1 around the Python Codex SDK. It is useful as a reference, but
  the documented SDK is experimental and expects a local Codex repository checkout.
- Do not build v1 around the TypeScript SDK either. It can serve as a reference
  or future test harness, but requiring Node for the plugin core would add an
  unnecessary second runtime.
- Treat Agents SDK concepts as background only. The important ideas are tools,
  MCP, handoffs, guardrails, sessions, streaming events, tracing, and human
  approval flows, but this plugin should mirror Codex app-server concepts first.

## Feature Plan

### Phase 1: Protocol Foundation - Done

- Done: spawn and stop `codex app-server --listen stdio://`.
- Done: send `initialize` with `clientInfo.name = "codex_nvim"`.
- Done: implement newline-delimited JSON-RPC over stdio.
- Done: implement request/response correlation.
- Done: dispatch server notifications by method name.
- Done: detect server-to-client requests and return `method not found` for
  unimplemented handlers.
- Done: add LuaLS annotations for key transport/client protocol shapes.
- Done: add basic lifecycle commands:
  - `:CodexStart`
  - `:CodexStop`
  - `:CodexStatus`

### Phase 2: Minimal Local IDE Client - Done

- Done: implement thread APIs:
  - `thread/start`
  - `thread/resume`
  - `thread/list`
  - `thread/read`
- Done: implement turn APIs:
  - `turn/start`
  - `turn/interrupt`
- Done: render basic streaming conversation output from app-server events.
- Done: track important notifications:
  - `thread/*`
  - `turn/*`
  - `item/*`
  - `error`
  - `warning`
  - token usage and status updates
- Done: build a basic `snacks.nvim` chat/sidebar surface.
- Done: add commands:
  - `:CodexChat`
  - `:CodexNew [prompt]`
  - `:CodexSend [prompt]`
  - `:CodexThreads`
  - `:CodexRead [thread_id]`
  - `:CodexInterrupt`
- Verified: app-server initialization, thread creation, thread listing, and a
  real `turn/start` smoke test that streamed state back into Neovim.

### Phase 3: IDE Parity Basics - Next

- Improve commands that mirror official IDE extension intent:
  - refine open Codex panel behavior
  - refine start new chat/thread behavior
  - refine resume thread behavior
  - attach current file
  - attach visual selection
  - implement selected TODO
  - review current changes
- Add model selection through `model/list`.
- Add reasoning effort controls.
- Add approval mode controls.
- Replace the temporary `vim.ui.select` thread picker with a proper
  `snacks.nvim` picker/history surface.
- Add persistent user config for default model, effort, approval mode, and
  sandbox/permission preferences.
- Add basic status metadata in the chat surface: model, cwd, active turn,
  thread id, and token usage.
- Improve the chat feed renderer:
  - separate turns with user-message blocks
  - keep normal `agentMessage` text unboxed
  - render non-text activity as boxed feed items, including reasoning, plans,
    commands, file changes, MCP/dynamic tools, web search, images, review mode,
    context compaction, and hook prompts
  - reuse boxed styling later for synthetic plugin/system events such as auth,
    app-server disconnects, model switches, approvals, and MCP server status

### Phase 4: Review, Diff, And Approvals - Remaining

- Implement `review/start`.
- Render `turn/diff/updated` and file-change events.
- Handle approval server requests for:
  - command execution
  - file changes
  - permission changes
  - MCP elicitation
  - tool user input
- Route approve and deny actions through native Neovim UI.
- Use the transport `ASYNC` sentinel for approval requests that require user
  interaction before responding to app-server.

### Phase 5: IDE Context Provider - Remaining

- Treat CLI "IDE data" as editor-provided context: current file, current
  selection, open files, active editor metadata, and similar context used by
  `/ide` or auto-context.
- Implement explicit context attachments for:
  - current file
  - visual selection
  - open tabs
  - diagnostics
  - project metadata
- Use structured `/ide`-style Markdown for editor state that should be visible
  as context around a prompt.
- Use path-in-text attachment for file references where matching CLI behavior is
  useful.
- Treat app-server `mention` input as a tool-target feature for apps, plugins,
  and skills, not as the default file-context mechanism.
- Later investigate the CLI local IDE context IPC path so the standalone Codex
  TUI can request context from Neovim as well.

### Phase 6: Context And Submission Modes - Planned

- Keep normal chat prompts on `turn/start`.
- Add active-turn steering through `turn/steer` for messages that should affect
  the currently running turn without creating a new turn boundary.
- Prototype background notes for "btw, remember..." input that should be taken
  into account without inviting a direct reply.
- Compare both active-turn note transports before committing to final UX:
  - `turn/steer` with an explicit background-note wrapper
  - `thread/inject_items` with raw synthetic Responses history
- Use `thread/inject_items` for persistent synthetic history only when that
  persistence is intentional and visible in the feature design.
- Add composer-level modes later so users can choose between ordinary prompt,
  steer, background note, file/context attachment, and review-oriented input
  without relying on separate commands forever.
- Start with a proof-of-concept command such as `:CodexNote ...`, but treat it
  as a proving slice for richer message/context modes rather than the final UI.
- Make context payloads previewable before sending, especially file, selection,
  diagnostics, and synthetic note payloads.

## Current Status

The repository now has a working Phase 1 and Phase 2 implementation.

Implemented files:

- `lua/codex_ide/config.lua`
- `lua/codex_ide/transport.lua`
- `lua/codex_ide/client.lua`
- `lua/codex_ide/thread.lua`
- `lua/codex_ide/ui/chat.lua`
- `lua/codex_ide/commands.lua`
- `lua/codex_ide/init.lua`
- `plugin/codex_ide.lua`

Documentation files:

- `PLAN.md`
- `COMMUNICATION.md`

The current plugin can:

- start and initialize app-server
- create a Codex thread
- list existing threads
- resume/read a thread
- send a prompt as a turn
- receive streamed assistant deltas
- track thread/turn/item state
- open a basic chat window
- interrupt an active turn

## What We Need Next

- Context attachment module:
  - current file as a Codex input item
  - visual selection as a Codex input item
  - open tabs and active editor metadata
  - diagnostics context
  - stable formatting for file path, range, and selected text
- Submission modes:
  - `turn/steer` helper
  - `thread/inject_items` helper
  - proof-of-concept `:CodexNote ...`
  - background-note wrapper text
  - preview for generated context/note payloads
- Picker module:
  - proper `snacks.nvim` thread picker
  - model picker from `model/list`
  - approval mode picker
  - reasoning effort picker
- UI improvements:
  - better chat buffer rendering
  - active model/cwd/thread metadata
  - active turn indicator
  - token usage display
  - clearer warning/error rendering
- Approval module:
  - map app-server approval request methods
  - show native approval UI
  - respond with app-server-compatible approval payloads
- Review module:
  - start review from current thread
  - target current git changes
  - render review results and diffs
- Tests:
  - lightweight Lua tests for JSON-RPC routing
  - state update tests for item deltas
  - command smoke tests
  - context payload construction tests

## Initial Module Shape

- Done: `lua/codex_ide/config.lua`: user config and defaults.
- Done: `lua/codex_ide/transport.lua`: app-server process and JSON-RPC transport.
- Done: `lua/codex_ide/client.lua`: app-server method wrappers and event dispatch.
- Done: `lua/codex_ide/thread.lua`: thread state and thread operations.
- Remaining: `lua/codex_ide/context.lua`: current file and visual selection attachment.
- Remaining: `lua/codex_ide/review.lua`: review entry points.
- Remaining: `lua/codex_ide/approval.lua`: approval request handling.
- Remaining: `lua/codex_ide/ui/init.lua`: UI coordination.
- Done: `lua/codex_ide/ui/chat.lua`: basic conversation surface.
- Remaining: `lua/codex_ide/ui/pickers.lua`: snacks-backed pickers.
- Done: `lua/codex_ide/commands.lua`: user commands.
- Done: `plugin/codex_ide.lua`: thin plugin entrypoint.

## Test Plan

- Done: verify app-server startup and `initialize`.
- Generate schemas with:

```sh
codex app-server generate-json-schema --experimental --out /tmp/codex-schema
```

- Smoke-test implementation flows:
  - Done: create a thread
  - Done: send a prompt
  - Done: stream assistant response
  - Done: list threads
  - Partial: resume/read a thread
  - Remaining: attach current file
  - Remaining: attach visual selection
  - Done: interrupt a turn
  - Remaining: start review
  - Remaining: answer an approval request
- Add Lua unit tests for:
  - JSON-RPC framing
  - request correlation
  - notification dispatch
  - context attachment payload construction

## Assumptions

- `codex app-server` is the correct foundation because it is the Codex interface
  exposed for IDE and app integrations.
- Generated app-server schemas should be checked before adding or changing
  protocol payloads.
- The official IDE extension and CLI/TUI should guide product behavior, but the
  plugin should not fall back to CLI wrapping when app-server exposes the needed
  capability.
- `snacks.nvim` remains the required UI dependency.
- v1 should prioritize local Codex IDE parity over cloud delegation.
- Cloud tasks, image generation polish, realtime voice, and full CLI `/ide` IPC
  compatibility are later features.
