# Repository Guidelines


## General guidelines
- After adding new feature describe the new capabilities in README.md
- When making a long term plan, update the roadmap layed down in PLAN.md
- Do not change AGENTS.md without explicit request to update the guidlines or add some new ones 
- Don't update README.md unless new feature is being added 


## Product Mission

This repository is for a new standalone Neovim Codex IDE client.

It is not a continuation of the original `clodex.nvim` product model. The old project grew around:

- long-lived terminal sessions
- prompt queues
- project registry/workflow managemen<F12>t

This repository has a different mission:

- mirror the official Codex IDE extensions as closely as practical
- use the same Codex-facing concepts and interface shape where possible
- make Neovim act like a real Codex IDE client
- accept a basic initial chat UI if needed, so long as the architecture is correct

## Core Product Principles

- Treat the official Codex IDE extension as the main product reference.
- Treat `codex app-server` and its generated schemas as the primary API surface
  available to this plugin. Check app-server protocol docs/schemas before
  designing transport, context, turn, review, approval, or submission behavior.
- Use the Codex CLI/TUI and official IDE extensions as behavior references, but
  do not design new features around CLI wrapping when app-server exposes the
  needed capability.
- Use Codex-native concepts such as `thread`, `turn`, `item`, `review`, and `approval`.
- Avoid wrapper-era terminology like `workspace` unless it is clearly just a local UI helper.
- Build native Neovim IDE behaviors first:
  - thread/history management
  - file/selection/context attachment
  - review/diff entry points
- Chat quality matters, but chat polish is not the first milestone.
- Preserve Codex product identity instead of inventing a mostly unrelated agent workflow system.

## Dependency Policy

### Required infrastructure

- `snacks.nvim` is a required dependency and the primary UI foundation.

Use `snacks.nvim` for:

- pickers
- floating panels/windows
- layout and interaction scaffolding
- related generic Neovim UI primitives

### Do not rewrite solved UI problems

Avoid rebuilding generic infrastructure such as:

- picker UIs
- generic floating-window frameworks
- basic notification plumbing
- generic layout coordination

### Keep these concerns project-owned

Do not let dependencies define the product model for:

- Codex transport/client integration
- thread/turn/item/review/approval state
- context attachment semantics
- top-level IDE workflow

## Architecture Notes

- Start from a fresh architecture instead of adapting the existing `clodex.nvim` structure.
- Prefer small focused modules with clear boundaries.
- Keep transport/client logic separate from UI adapters.
- Keep `snacks` usage concentrated in UI-facing modules where practical.
- Design so the chat surface can evolve later without forcing a rewrite of the rest of the client.
- Keep user-facing defaults, including chat keymaps and chat window geometry/style, in `codex_ide.config` so UI modules consume configured behavior instead of hardcoding shortcuts, layout, or highlights.
- Keep plugin highlight group names and definitions centralized in `codex_ide.highlights`; UI modules should consume the exported groups instead of hardcoding highlight names.
- Treat `clodex.nvim` as a separate unrelated plugin. Do not copy, reference, or reuse Clodex terminal/session/winbar/title behavior in Codex chat; add Codex chat chrome such as titles or winbars only when it is explicitly requested for this project.


## Style Guidelines
- keep strong type system, avoid using the bare "tables" type
- to every newly written function add an explanation of what it's doing and what's its intended usecase above the declaration
- Use 4-space indentation.
- Prefer short functions with early returns.
- Use trailing commas in multiline tables.
- Prefer direct string formatting with `string.format` or `:format`.
- Export one focused table per file.
- Stateful modules should use class-like tables with `__index` and explicit `.new(...)` constructors.
- Add LuaLS annotations for public classes, config shapes, method params, and returns.
- Use `snake_case` for functions and fields.
- Keep public entrypoints thin and move behavior into domain modules.
- Do not introduce wrapper-shaped public APIs unless they represent meaningful domain behavior.
- To every written function add documentation for typechecking and the comment describing what it does and what is it's purpose, unless it's obvious from the function name so that you could copy the name to achieve similar effect. 
- Keep the codebase as object-oriented as possible
- Don't put or mix helper functions with public API
- Try to write as simple and short code as possible
- Don't try to make the functions work with every possible combination of illegal input. 
    If some input is illegal, it's better to just throw the error immediately and inspect what went wrong that this stage has been reached, 
    don't make these types of bugs invisible by adding some early return. 


## Suggested Module Shape

Favor domain modules such as:

- `config`
- `transport`
- `thread`
- `review`
- `approval`
- `context`
- `ui`
- `commands`
- `util`

These names are examples, not a rigid directory contract, but the architecture should stay close to this separation.

## Implementation Priorities

1. Inspect the official VS Code Codex extension package and document:
   - commands
   - settings
   - views
   - runtime interface
   - core model concepts
2. Define the Neovim architecture around the same Codex-facing concepts.
3. Implement the transport/client layer.
4. Build native IDE surfaces with `snacks.nvim`.
5. Add a basic conversation UI.
6. Revisit the chat layer later for quality.

## Project Context To Preserve

These are key conclusions from the planning discussion and should not be forgotten:

- This project is trying to follow OpenAI’s Codex IDE extension vision, not just build a useful personal wrapper.
- `codex app-server` is the API foundation for this plugin. The SDKs are
  secondary references, while the CLI/TUI and official IDE extension are product
  behavior references.
- Context should be treated as thread history plus structured next-turn or
  same-turn input, not as one editable context file.
- The context roadmap should include current file, selection, open tabs,
  diagnostics, project metadata, `/ide`-style structured Markdown, path-in-text
  references, app/plugin/skill mentions, active-turn steering, and raw history
  injection.
- Background notes such as "btw, remember..." are a distinct submission mode
  worth prototyping because they should influence current work without forcing a
  direct reply.
- A plugin can still count as a real IDE integration even if the live chat surface is imperfect at first.
- The main risk is not using dependencies; the main risk is letting dependencies define the product semantics.
- `snacks.nvim` is preferred over `telescope.nvim` here because this project needs a broad IDE-like UI foundation, not just a picker.
- Rewriting generic picker infrastructure would be wasted effort.
- Chat/composer UX is hard enough that it should not be allowed to distort the rest of the architecture prematurely.

## Current Detailed Plan

### Summary

Create a new standalone Neovim plugin that aims to be the closest practical equivalent of the official Codex IDE extensions, with the official VS Code extension used as the primary product and interface reference.

Core decisions already chosen:

- new repo/project, not a continuation of `clodex.nvim`
- `snacks.nvim` as the required UI foundation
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

- Use `snacks.nvim` as the main required dependency for:
  - pickers
  - floating panels/windows
  - layout and interaction scaffolding
  - related generic UI building blocks
- Do not add Telescope as a base dependency unless a concrete missing capability later forces it.

#### Ownership boundaries

Own internally:

- Codex transport/client integration
- thread/turn/review/approval model
- context attachment semantics
- high-level workflow and state coordination

Depend on `snacks.nvim` for:

- picker/select UI
- float/panel primitives
- general editor UX infrastructure

#### Chat strategy

- Implement a minimal native chat/conversation surface first.
- Do not let chat quality block the rest of the architecture.
- Revisit the chat layer at the end, once the Codex-facing integration is correct.
- Hybrid or terminal-backed chat remains an end-stage option only if needed.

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
5. Build native IDE surfaces with `snacks.nvim`:
   - thread picker/history
   - context attach actions
   - review/diff entry points
   - status/metadata surfaces
6. Add a basic conversation UI sufficient for end-to-end use.
7. Revisit and redesign the chat UX once the rest of the system is correct.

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
- Validate that `snacks.nvim` cleanly supports the required UI surfaces without introducing extra UI dependencies.

### Assumptions

- The official VS Code extension is the best available reference for what this plugin should become.
- `snacks.nvim` is the correct required UI dependency because the plugin needs a broad UI foundation, not just a picker.
- Rewriting generic picker/window infrastructure would be wasted effort.
- Chat quality matters, but getting the Codex-facing interface and product shape right matters more in the first implementation phase.
